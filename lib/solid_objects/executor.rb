# rbs_inline: enabled

module SolidObjects
  class Executor
    # @rbs @activation: Activation
    # @rbs @message: Message
    # @rbs @started_at: Float
    # @rbs @completion_transaction: untyped

    # @rbs (activation: Activation, message: Message) -> void
    def initialize(activation:, message:)
      @activation = activation
      @message = message
      @started_at = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
    end

    # @rbs () -> bool
    def call
      execute
    rescue LostActivation
      SolidObjects.instrument(:"activation.lost", **instrumentation_payload, duration_milliseconds: elapsed_milliseconds)
      raise
    end

    private

    attr_reader :activation, :message

    # @rbs () -> bool
    def execute
      state_before = actor.state.to_h
      observables_before = actor.observable_values
      message_context = MessageContext.new(
        id: message.id,
        attempt: message.attempt_count,
        enqueued_at: message.enqueued_at,
        idempotency_key: message.idempotency_key,
        request_id: message.request_id
      )

      SolidObjects.instrument(:"recovery.reclaimed", **instrumentation_payload) if message.attempt_count > 1 && message.error.nil?
      SolidObjects.instrument(:"message.started", **instrumentation_payload)
      result = invoke_actor(message_context)
      actor.ensure_schedule_calls_have_operations!
      observable_changes = changed_observables(observables_before, actor.observable_values)
      state_after = actor.state.to_h_with_byte_size
      ensure_query_is_read_only!(state_before, state_after.value)
      complete(
        result,
        observable_changes,
        state_after:,
        state_changed: state_after.value != state_before
      )
      true
    rescue CommittedTransactionError, LostActivation
      raise
    rescue Rejected => rejection
      activation.restore_state(state_before) if state_before
      actor.discard_intents
      reject_message(rejection)
      false
    rescue => error
      activation.restore_state(state_before) if state_before
      actor.discard_intents
      fail_message(error)
      false
    end

    # @rbs () -> Actor
    def actor
      activation.actor
    end

    # @rbs (MessageContext) -> untyped
    def invoke_actor(message_context)
      Context.with(actor:, message: message_context) do
        actor.invoke(message.operation, message.arguments)
      end
    end

    # @rbs (Hash[String, json_value], Hash[String, json_value]) -> void
    def ensure_query_is_read_only!(state_before, state_after)
      return unless actor.class.definition.queries.key?(message.operation.to_sym)

      raise QueryMutatedState, "query #{message.operation.inspect} mutated actor state" if state_after != state_before
      raise QueryMutatedState, "query #{message.operation.inspect} staged durable work" if actor.intent_count.positive?
    end

    # @rbs (Hash[String, untyped], Hash[String, untyped]) -> Hash[String, untyped]
    def changed_observables(before, after)
      after.each_with_object({}) do |(name, value), changes|
        changes[name] = value unless before[name] == value
      end
    end

    # @rbs (untyped, Hash[String, untyped], state_after: Serialization::Dumped, state_changed: bool) -> void
    def complete(result, observable_changes, state_after:, state_changed:)
      ensure_state_fits!(state_after.byte_size)
      serialized_result = Serialization.dump(
        result,
        max_bytes: SolidObjects.configuration.max_result_bytes
      )
      effect_intents = actor.drain_effect_intents
      recovery_intents = actor.drain_effect_recovery_intents
      commit_action_intents = actor.drain_commit_action_intents
      reminder_intents = actor.drain_reminder_intents
      outbound_message_intents = actor.drain_outbound_message_intents
      enqueued_effects = []
      moved_reminders = []

      activation.lease.fenced_transaction do |instance|
        @completion_transaction = Record.connection.current_transaction
        # A busy database makes the adapter retry this whole block, so an
        # attempt that was rolled back must not leave its work in the lists the
        # reporting below reads. Each attempt starts from empty.
        enqueued_effects.clear
        moved_reminders.clear
        claimed_message = matching_claim!
        locked_message = Message.lock.find(message.id)
        execute_commit_actions(commit_action_intents)
        instance.update!(
          state: state_after.value,
          state_version: actor.class.state_version,
          state_revision: locked_message.sequence,
          last_used_at: SolidObjects.database_adapter.database_now,
          completed_idempotency_keys: remembered_keys(instance, locked_message)
        )
        locked_message.update!(
          result: serialized_result,
          error: nil,
          completed_at: SolidObjects.database_adapter.database_now
        )
        enqueued_effects.concat(
          enqueue_effects(message: locked_message, instance:, intents: effect_intents)
        )
        moved_reminders.concat(schedule_reminders(instance, reminder_intents))
        enqueued_effects.concat(
          enqueue_actor_messages(message: locked_message, instance:, intents: outbound_message_intents)
        )
        enqueue_broadcasts(
          message: locked_message,
          instance:,
          observable_changes:,
          state_changed:
        )
        EffectRecoveryCoordinator.new.check(instance:, intents: recovery_intents)
        claimed_message.destroy!
      end

      observable_changes.each_key do |observable_name|
        SolidObjects.instrument_after_commit(
          :"broadcast.enqueued",
          **instrumentation_payload,
          observable_name:
        )
      end
      moved_reminders.each do |moved|
        SolidObjects.instrument_after_commit(:"reminder.replaced", **moved)
      end
      enqueued_effects.each do |effect|
        SolidObjects.instrument_after_commit(
          :"effect.enqueued",
          effect_id: effect.effect_id,
          effect_name: effect.name,
          message_id: effect.message_id,
          actor_type: message.actor_type,
          actor_id: message.actor_id
        )
      end
      SolidObjects.instrument_after_commit(:"recovery.completed", **instrumentation_payload) if recovery_message?
      report_large_state(state_after.byte_size)
      SolidObjects.instrument_after_commit(:"message.completed", **instrumentation_payload, revision: message.sequence, duration_milliseconds: elapsed_milliseconds)
      SolidObjects.wake_up.signal
    rescue CommittedTransactionError
      raise
    rescue => error
      raise unless @completion_transaction&.state&.fully_committed?

      raise CommittedTransactionError.new(error)
    end

    # @rbs (Integer) -> void
    def ensure_state_fits!(byte_size)
      max_bytes = SolidObjects.configuration.max_state_bytes
      return if byte_size <= max_bytes

      raise PayloadTooLarge, "serialized value exceeds #{max_bytes} bytes"
    end

    # @rbs (Integer) -> void
    def report_large_state(byte_count)
      threshold = SolidObjects.configuration.warn_state_bytes
      return if byte_count <= threshold

      SolidObjects.instrument_after_commit(
        :"state.large",
        actor_type: message.actor_type,
        actor_id: message.actor_id,
        byte_count:,
        threshold_bytes: threshold
      )
    end

    # @rbs (Array[Actor::CommitActionIntent]) -> void
    def execute_commit_actions(intents)
      ensure_application_database_is_shared! if intents.any?
      context = CommitActionContext.new(
        message_id: message.id,
        request_id: message.request_id,
        actor_type: message.actor_type,
        actor_id: message.actor_id,
        activation_generation: activation.lease.generation
      )

      intents.each do |intent|
        handler = SolidObjects.commit_action_registry.fetch(intent.name)
        execute_commit_action(intent:, handler:, context:)
      end
    end

    # @rbs (intent: Actor::CommitActionIntent, handler: Proc, context: CommitActionContext) -> untyped
    def execute_commit_action(intent:, handler:, context:)
      payload = {
        **instrumentation_payload,
        commit_action_name: intent.name,
        activation_generation: activation.lease.generation
      }
      SolidObjects.instrument(:"commit_action.started", **payload)
      CommitActionEnqueueWarning.watch(commit_action_name: intent.name, connection: Record.connection) do
        handler.call(intent.arguments, context)
      end.tap do
        SolidObjects.instrument(:"commit_action.completed", **payload)
      end
    rescue => error
      SolidObjects.instrument(
        :"commit_action.failed",
        **payload,
        error_class: error.class.name
      )
      raise
    end

    # @rbs () -> void
    def ensure_application_database_is_shared!
      return if SolidObjects::Record.connection_pool.equal?(ActiveRecord::Base.connection_pool)

      raise CommitActionUnavailable.new(
        actor_type: message.actor_type,
        actor_id: message.actor_id,
        operation: message.operation
      )
    end

    # @rbs (message: Message, instance: Instance, intents: Array[Actor::EffectIntent]) -> Array[Effect]
    def enqueue_effects(message:, instance:, intents:)
      intents.map do |intent|
        effect = Effect.create!(
          message:,
          instance:,
          effect_id: intent.effect_id,
          name: intent.name,
          arguments: intent.arguments,
          success_operation: intent.success_operation,
          failure_operation: intent.failure_operation,
          status: "pending",
          max_attempts: SolidObjects.configuration.max_attempts,
          available_at: SolidObjects.database_adapter.database_now
        )
        if intent.recovery_operation || intent.status_operation
          EffectRecovery.create!(
            effect_id: intent.effect_id,
            instance:,
            recovery_operation: intent.recovery_operation,
            status_operation: intent.status_operation,
            recovery_timeout: intent.recovery_timeout
          )
        end
        effect
      end
    end

    # A reminder is one named alarm per actor, so scheduling a name that is
    # already armed moves it rather than adding a second. Without a key that
    # name is the operation, so an actor arming a reminder per queued item keeps
    # only the last; passing schedule a key gives each item its own name and so
    # its own alarm.
    # Moves are returned rather than reported here, so the report happens after
    # the turn commits. A rolled back turn would otherwise announce an alarm
    # that never moved, which is the opposite of the visibility this event
    # exists to provide.
    # @rbs (Instance, Array[Actor::ReminderIntent]) -> Array[Hash[Symbol, untyped]]
    def schedule_reminders(instance, intents)
      intents.filter_map do |intent|
        next cancel_reminder(instance, intent) unless intent.is_a?(Actor::ReminderIntent)

        reminder = Reminder.find_or_initialize_by(instance:, name: intent.name)
        previous_run_at = reminder.next_run_at
        # A move keeps occurrence and last_run_at, which are the alarm's run
        # history, and clears error_class, which explained a pause the move
        # ends.
        reminder.assign_attributes(
          actor_type: instance.actor_type,
          actor_id: instance.actor_id,
          operation: intent.operation,
          arguments: intent.arguments,
          next_run_at: intent.at,
          interval_seconds: intent.interval_seconds,
          missed_policy: intent.missed_policy,
          status: "scheduled",
          error_class: nil,
          claimed_by: nil,
          claimed_at: nil
        )
        moved = moved_reminder_payload(reminder, previous_run_at)
        reminder.save!
        moved
      end
    end

    # A cancel reports nothing, because a reminder that no longer exists did not
    # move. Deleting the row rather than marking it keeps a later schedule of the
    # same name free of a tombstone.
    # @rbs (Instance, Actor::UnscheduleIntent | Actor::UnscheduleAllIntent) -> nil
    def cancel_reminder(instance, intent)
      scope = Reminder.where(instance:)
      scope = if intent.is_a?(Actor::UnscheduleAllIntent)
        scope.where(operation: intent.operation)
      else
        scope.where(name: intent.name)
      end
      scope.delete_all
      nil
    end

    # Arguments are omitted deliberately: a reminder carries application data
    # and this event exists to be logged.
    # @rbs (Reminder, Time?) -> Hash[Symbol, untyped]?
    def moved_reminder_payload(reminder, previous_run_at)
      return nil unless previous_run_at
      return nil if previous_run_at == reminder.next_run_at

      {
        actor_type: reminder.actor_type,
        actor_id: reminder.actor_id,
        name: reminder.name,
        previous_run_at:,
        next_run_at: reminder.next_run_at
      }
    end

    # @rbs (message: Message, instance: Instance, intents: Array[Actor::OutboundMessageIntent]) -> Array[Effect]
    def enqueue_actor_messages(message:, instance:, intents:)
      intents.map do |intent|
        Effect.create!(
          message:,
          instance:,
          effect_id: SecureRandom.uuid,
          name: EffectExecutor::ACTOR_MESSAGE_EFFECT,
          arguments: {
            "actor_type" => intent.actor_type,
            "actor_id" => intent.actor_id,
            "operation" => intent.operation,
            "arguments" => intent.arguments,
            "available_at" => intent.available_at&.iso8601(6),
            "idempotency_key" => intent.idempotency_key
          },
          status: "pending",
          max_attempts: SolidObjects.configuration.max_attempts,
          available_at: SolidObjects.database_adapter.database_now
        )
      end
    end

    # @rbs (message: Message, instance: Instance, observable_changes: Hash[String, untyped], state_changed: bool) -> void
    def enqueue_broadcasts(message:, instance:, observable_changes:, state_changed:)
      broadcasts = observable_changes
      if broadcasts.empty? && state_changed && payload_broadcasts?
        broadcasts = { PayloadBroadcast::REVISION_OBSERVABLE => {} }
      end

      broadcasts.each do |observable_name, value|
        stored_value = if observable_name != PayloadBroadcast::REVISION_OBSERVABLE &&
            actor.class.definition.broadcasts_observable_value?(observable_name)
          value
        else
          {}
        end
        Broadcast.create!(
          message:,
          instance:,
          broadcast_id: SecureRandom.uuid,
          observable_name:,
          value: stored_value,
          state_version: actor.class.state_version,
          activation_generation: activation.lease.generation,
          status: "pending",
          available_at: SolidObjects.database_adapter.database_now
        )
      end
    end

    # @rbs () -> bool
    def payload_broadcasts?
      actor.class.definition.payload_broadcasts.any?
    end

    # @rbs (Exception) -> void
    def fail_message(error)
      error_details = serialized_error(error)
      dead = false

      activation.lease.fenced_transaction do |instance|
        claimed_message = matching_claim!
        locked_message = Message.lock.find(message.id)
        now = SolidObjects.database_adapter.database_now
        locked_message.update!(error: error_details, last_failed_at: now)
        claimed_message.destroy!

        if error.is_a?(NonRetryableError) ||
            locked_message.attempt_count >= locked_message.max_attempts
          create_dead_letter(message: locked_message, error_details:, now:)
          instance.update!(completed_idempotency_keys: remembered_keys(instance, locked_message)) if locked_message.idempotency_key
          dead = true
        else
          ReadyMessage.create!(
            message: locked_message,
            instance: locked_message.instance,
            sequence: locked_message.sequence,
            available_at: now + SolidObjects.configuration.retry_delay.call(locked_message.attempt_count)
          )
        end
      end

      SolidObjects.instrument_after_commit(
        :"message.failed",
        **instrumentation_payload,
        error_class: error.class.name,
        duration_milliseconds: elapsed_milliseconds,
        retryable: !error.is_a?(NonRetryableError),
        outcome: dead ? "dead" : "retrying",
        dead:
      )
      SolidObjects.instrument_after_commit(:"recovery.failed", **instrumentation_payload) if dead && recovery_message?
      SolidObjects.instrument_after_commit(dead ? :"dead_letter.created" : :"message.retry", **instrumentation_payload)
      SolidObjects.wake_up.signal
    end

    # @rbs (Rejected) -> void
    def reject_message(rejection)
      rejection_data = Serialization.dump(
        {
          "code" => rejection.code,
          "message" => rejection.message.to_s.byteslice(0, 8_192),
          "details" => rejection.details
        },
        max_bytes: SolidObjects.configuration.max_result_bytes
      )

      activation.lease.fenced_transaction do |instance|
        claimed_message = matching_claim!
        locked_message = Message.lock.find(message.id)
        now = SolidObjects.database_adapter.database_now
        instance.update!(
          last_used_at: now,
          completed_idempotency_keys: remembered_keys(instance, locked_message)
        )
        locked_message.update!(
          result: nil,
          rejection: rejection_data,
          error: nil,
          rejected_at: now,
          completed_at: now
        )
        claimed_message.destroy!
      end

      SolidObjects.instrument_after_commit(
        :"message.rejected",
        **instrumentation_payload,
        code: rejection.code,
        duration_milliseconds: elapsed_milliseconds
      )
      SolidObjects.wake_up.signal
    end

    # @rbs () -> ClaimedMessage
    def matching_claim!
      ClaimedMessage.lock.find_by!(
        message_id: message.id,
        process_id: activation.lease.owner_id,
        activation_token: activation.lease.activation_token,
        activation_generation: activation.lease.generation
      )
    rescue ActiveRecord::RecordNotFound
      raise LostActivation, "message claim changed"
    end

    # @rbs (Instance, Message) -> Array[Hash[String, untyped]]
    def remembered_keys(instance, message)
      remembered = Array(instance.completed_idempotency_keys)
      key = message.idempotency_key
      return remembered unless key

      entry = { "key" => key, "operation" => message.operation, "arguments" => message.arguments }
      return remembered if remembered.last == entry

      kept = (remembered.reject { |value| value["key"] == key } + [ entry ])
        .last(SolidObjects.configuration.retained_idempotency_keys)
      limit = SolidObjects.configuration.retained_idempotency_keys_bytes
      kept.shift while kept.any? && kept.to_json.bytesize > limit
      kept
    end

    # @rbs (Exception) -> Hash[String, untyped]
    def serialized_error(error)
      Serialization.dump(
        {
          "class" => error.class.name,
          "message" => error.message.to_s.byteslice(0, 8_192),
          "backtrace" => Array(error.backtrace).first(50)
        }
      )
    end

    # @rbs (message: Message, error_details: Hash[String, untyped], now: Time) -> DeadLetter
    def create_dead_letter(message:, error_details:, now:)
      DeadLetter.create!(
        message:,
        instance: message.instance,
        actor_type: message.actor_type,
        actor_id: message.actor_id,
        operation: message.operation,
        arguments: message.arguments,
        attempts: message.attempt_count,
        exception_class: error_details.fetch("class"),
        exception_message: error_details.fetch("message"),
        backtrace: error_details.fetch("backtrace"),
        first_failed_at: message.last_failed_at || now,
        last_failed_at: now
      )
    end

    # @rbs () -> bool
    def recovery_message?
      message.delivery_mode == "internal" && message.idempotency_key.to_s.start_with?("effect:") && message.idempotency_key.to_s.end_with?(":recovery")
    end

    # @rbs () -> (Integer | Float)
    def elapsed_milliseconds
      ((::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - @started_at) * 1000).round(3)
    end

    # @rbs () -> Hash[Symbol, untyped]
    def instrumentation_payload
      {
        instance_id: message.instance_id,
        message_id: message.id,
        actor_type: message.actor_type,
        actor_id: message.actor_id,
        sequence: message.sequence,
        attempt: message.attempt_count,
        request_id: message.request_id,
        operation: message.operation,
        delivery_mode: message.delivery_mode
      }
    end
  end
end
