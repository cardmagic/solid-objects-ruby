# rbs_inline: enabled

module SolidObjects
  # The operator-facing reminders API. It lists what the reminder scheduler
  # stored and re-arms what the scheduler paused, so a reminder held by an
  # operation the actor no longer declares returns through the API instead of
  # an operator's UPDATE. Both calls go through the deny-by-default
  # authorize_administration policy.
  class ReminderManager
    STATUSES = %w[scheduled paused completed].freeze

    # Lists reminders ordered by id, optionally filtered by actor type and
    # status, and returns frozen records.
    # @rbs (?actor_type: String?, ?status: String?, ?limit: Integer?, ?authorization_context: untyped) -> Array[Hash[Symbol, untyped]]
    def all(actor_type: nil, status: nil, limit: 100, authorization_context: nil)
      authorize!(:inspect, authorization_context:)

      relation = Reminder.order(:id)
      relation = relation.where(actor_type:) if actor_type
      relation = relation.where(status: normalized_status!(status)) if status
      relation.limit(limit).map { |reminder| record(reminder) }.freeze
    end

    # Re-arms a paused reminder: it becomes scheduled for run_at or now, its
    # error and claim are cleared, and the change is audited. A scheduled
    # reminder is left untouched; a completed one cannot be resumed. The
    # schedulers are woken after the commit so the reminder runs again.
    # @rbs (Integer, ?run_at: Time?, ?authorization_context: untyped) -> Hash[Symbol, untyped]
    def resume(reminder_id, run_at: nil, authorization_context: nil)
      authorize!(:resume, authorization_context:, reminder_id:)
      actor = AdministrationAudit.identity(authorization_context)
      resumed = false

      reminder = SolidObjects.database_adapter.transaction do
        locked = Reminder.lock.find_by(id: reminder_id)
        raise UnknownReminder, "unknown reminder #{reminder_id}" unless locked

        case locked.status
        when "completed"
          raise ReminderNotPaused, "completed reminder #{reminder_id} cannot be resumed"
        when "scheduled"
          next locked
        end

        locked.update!(
          status: "scheduled",
          next_run_at: run_at || SolidObjects.database_adapter.database_now,
          error_class: nil,
          claimed_by: nil,
          claimed_at: nil
        )
        AdministrationAudit.record(
          action: "reminder.resume",
          kind: "reminder",
          subject_id: locked.id,
          actor:
        )
        resumed = true
        locked
      end

      SolidObjects.wake_up.signal if resumed
      record(reminder)
    end

    private

    # @rbs (String) -> String
    def normalized_status!(status)
      value = status.to_s
      return value if STATUSES.include?(value)

      raise ArgumentError, "unknown reminder status #{status.inspect}"
    end

    # @rbs (Reminder) -> Hash[Symbol, untyped]
    def record(reminder)
      {
        id: reminder.id,
        actor_type: reminder.actor_type,
        actor_id: reminder.actor_id,
        name: reminder.name,
        operation: reminder.operation,
        next_run_at: reminder.next_run_at,
        status: reminder.status,
        error_class: reminder.error_class
      }.freeze
    end

    # @rbs (Symbol, authorization_context: untyped, ?reminder_id: Integer?) -> void
    def authorize!(action, authorization_context:, reminder_id: nil)
      authorized = SolidObjects.configuration.authorize_administration.call(
        action: action.to_s,
        resource: "reminders",
        resource_id: reminder_id,
        authorization_context:
      )
      return if authorized

      raise Unauthorized, "actor administration is not authorized"
    end
  end
end
