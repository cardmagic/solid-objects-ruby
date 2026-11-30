# rbs_inline: enabled

require "solid_objects/polling_backoff"

module SolidObjects
  class ReminderScheduler
    # @rbs @process_registry: ProcessRegistry
    # @rbs @database_adapter: DatabaseAdapter
    # @rbs @stopped: bool
    # @rbs @shutdown_requested: bool
    # @rbs @polling_backoff: PollingBackoff

    # @rbs (?process_registry: ProcessRegistry, ?database_adapter: DatabaseAdapter) -> void
    def initialize(
      process_registry: ProcessRegistry.new,
      database_adapter: SolidObjects.database_adapter
    )
      @process_registry = process_registry
      @database_adapter = database_adapter
      process_registry.register(kind: "reminder")
      @stopped = false
      @shutdown_requested = false
      @polling_backoff = PollingBackoff.new(
        minimum_interval: SolidObjects.configuration.polling_interval,
        maximum_interval: SolidObjects.configuration.idle_polling_interval,
        on_change: ->(transition) do
          SolidObjects.instrument(
            :"polling.interval_changed",
            role: "reminders",
            **transition
          )
        end
      )
    end

    # @rbs (?now: Time?) -> bool
    def run_once(now: nil)
      return false if stopped?

      now = normalize_test_time(now)
      process_registry.heartbeat
      reminder = claim_next(now:)
      return false unless reminder

      enqueue(reminder, now:).present?
    rescue
      release(reminder) if reminder
      raise
    end

    # @rbs () -> void
    def stop
      return if stopped?

      @stopped = true
      process_registry.start_draining
      process_registry.stop
    end

    # @rbs () -> void
    def run
      ProcessRegistry.warn_if_polling_is_only_cross_process_wake_up

      until shutdown_requested?
        wake_up = SolidObjects.wake_up
        watch = wake_up.respond_to?(:watch) ? wake_up.watch : wake_up
        worked = run_once
        if worked
          polling_backoff.reset(:work)
          next
        end

        notified = watch.wait(timeout: current_polling_interval)
        if notified == false
          polling_backoff.record_idle
        else
          polling_backoff.reset(:wake_up)
        end
      end
    ensure
      stop
    end

    # @rbs () -> void
    def request_shutdown
      @shutdown_requested = true
      SolidObjects.wake_up.signal
    end

    # @rbs () -> bool
    def stopped?
      @stopped
    end

    # @rbs () -> bool
    def shutdown_requested?
      @shutdown_requested
    end

    # @rbs () -> Float
    def current_polling_interval
      polling_backoff.current_interval
    end

    private

    attr_reader :process_registry, :database_adapter, :polling_backoff

    # @rbs (now: Time?) -> Reminder?
    def claim_next(now:)
      database_adapter.transaction do
        database_now = database_adapter.database_now
        due_at = now || database_now
        stale_at = database_now - SolidObjects.configuration.process_alive_threshold
        relation = Reminder
          .where(status: "scheduled", next_run_at: ..due_at)
          .where("claimed_by IS NULL OR claimed_at <= ?", stale_at)
          .order(:next_run_at, :id)
        reminder = database_adapter.lock_candidates(relation).first
        next unless reminder

        reminder.update!(
          claimed_by: process_registry.process_record.id,
          claimed_at: database_now
        )
        reminder
      end
    end

    # Returns the enqueued message, :skipped when a skip reminder dropped a
    # missed window, :paused when its operation is unknown, or nil when the
    # reminder or its actor is gone. Anything but nil is scheduler work.
    # @rbs (Reminder, now: Time?) -> (MessageReference | :skipped | :paused)?
    def enqueue(reminder, now:)
      actor_class = SolidObjects.registry.fetch(reminder.actor_type)
      unless actor_class.definition.messages.key?(reminder.operation.to_sym)
        return pause(reminder, UnknownMessage.new("unknown reminder operation #{reminder.operation.inspect}"))
      end

      mailbox = Mailbox.new(database_adapter:)
      message = database_adapter.transaction do
        instance = Instance.lock.find_by(id: reminder.instance_id)
        next unless instance

        locked_reminder = Reminder.lock.find_by(id: reminder.id)
        next unless locked_reminder
        verify_claim!(locked_reminder)
        schedule_now = now || database_adapter.database_now
        next skip_missed_window(locked_reminder, schedule_now) if missed_window?(locked_reminder, schedule_now)

        message = mailbox.enqueue_in_transaction(
          reference: Reference.new(actor_type: instance.actor_type, actor_id: instance.actor_id),
          operation: locked_reminder.operation,
          arguments: locked_reminder.arguments,
          delivery_mode: "internal",
          idempotency_key: "reminder:#{locked_reminder.id}:#{locked_reminder.occurrence}",
          actor_class:
        )
        recurring = locked_reminder.interval_seconds.present?
        locked_reminder.update!(
          status: recurring ? "scheduled" : "completed",
          occurrence: locked_reminder.occurrence + 1,
          last_run_at: schedule_now,
          next_run_at: recurring ? next_run_at(locked_reminder, schedule_now) : locked_reminder.next_run_at,
          claimed_by: nil,
          claimed_at: nil
        )
        message
      end
      return message unless message.is_a?(Message)

      mailbox.announce(message)
      SolidObjects.instrument(
        :"reminder.enqueued",
        instance_id: reminder.instance_id,
        message_id: message.id,
        attempt: message.attempt_count,
        lateness_milliseconds: [ (((now || database_adapter.database_now) - reminder.next_run_at) * 1000).round, 0 ].max,
        reminder_id: reminder.id,
        actor_type: reminder.actor_type,
        actor_id: reminder.actor_id,
        operation: reminder.operation,
        occurrence: reminder.occurrence
      )
      MessageReference.from_message(message)
    end

    # A skip reminder runs an occurrence that is late inside its own slot, but
    # once a later aligned time has also passed, every occurrence up to now is
    # missed: none is enqueued, and the reminder waits for the next aligned
    # time after now. One-shots have no next time, so they always fire.
    # @rbs (Reminder, Time) -> bool
    def missed_window?(reminder, now)
      return false unless reminder.missed_policy == "skip" && reminder.interval_seconds.present?

      now >= reminder.next_run_at + reminder.interval_seconds.to_f
    end

    # @rbs (Reminder, Time) -> :skipped
    def skip_missed_window(reminder, now)
      reminder.update!(next_run_at: next_run_at(reminder, now), claimed_by: nil, claimed_at: nil)
      :skipped
    end

    # A reminder whose operation is unknown cannot become a message, so it is
    # paused with the error recorded rather than left scheduled, where every
    # scheduler pass would claim it and fail again. Only a new schedule of the
    # same name arms it again.
    # @rbs (Reminder, StandardError) -> (:paused | nil)
    def pause(reminder, error)
      database_adapter.transaction do
        locked_reminder = Reminder.lock.find_by(id: reminder.id)
        next unless locked_reminder
        verify_claim!(locked_reminder)

        locked_reminder.update!(status: "paused", error_class: error.class.name, claimed_by: nil, claimed_at: nil)
        :paused
      end
    end

    # @rbs (Reminder) -> void
    def release(reminder)
      Reminder
        .where(id: reminder.id, claimed_by: process_registry.process_record.id)
        .update_all(claimed_by: nil, claimed_at: nil)
    end

    # @rbs (Reminder) -> void
    def verify_claim!(reminder)
      return if reminder.claimed_by == process_registry.process_record.id

      raise LostActivation, "reminder claim changed"
    end

    # latest and skip advance to the first aligned time after now; all advances
    # one interval, even into the past, so each missed occurrence is enqueued.
    # @rbs (Reminder, Time) -> Time
    def next_run_at(reminder, now)
      interval = reminder.interval_seconds.to_f
      next_run = reminder.next_run_at + interval
      return next_run if reminder.missed_policy == "all" || next_run > now

      missed_intervals = ((now - next_run) / interval).floor + 1
      next_run + (missed_intervals * interval)
    end

    # @rbs (Time?) -> Time?
    def normalize_test_time(now)
      return unless now

      time = now.to_time
      return time if time.to_f.finite?

      raise ArgumentError
    rescue ArgumentError, NoMethodError, RangeError
      raise ArgumentError, "reminder test time must be a valid time"
    end
  end
end
