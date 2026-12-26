# rbs_inline: enabled

module SolidObjects
  class Administration
    # @rbs (?authorization_context: untyped) -> Array[Hash[Symbol, untyped]]
    def processes(authorization_context: nil)
      authorize!(authorization_context:)
      now = SolidObjects.database_adapter.database_now
      stale_at = now - SolidObjects.configuration.process_alive_threshold

      Process.order(:kind, :started_at).map do |process_record|
        {
          id: process_record.id,
          kind: process_record.kind,
          hostname: process_record.hostname,
          pid: process_record.pid,
          metadata: Serialization.readonly_copy(process_record.metadata),
          shutdown_state: process_record.shutdown_state,
          shutdown_requested_at: process_record.shutdown_requested_at,
          started_at: process_record.started_at,
          last_heartbeat_at: process_record.last_heartbeat_at,
          stopped_at: process_record.stopped_at,
          stale: process_record.shutdown_state != "stopped" &&
            process_record.last_heartbeat_at <= stale_at
        }.freeze
      end.freeze
    end

    # Pauses one actor instance: activation stops claiming its messages, so
    # queued work and the messages that due reminders stage stay in the
    # mailbox until the instance is resumed. A pass already running is not
    # interrupted. This is the audited counterpart of the dashboard's pause
    # button, for applications, rake tasks, and consoles. Pausing an instance
    # that is already paused changes nothing and reports `changed: false`.
    # @rbs (actor_type: String, actor_id: String | Integer, ?authorization_context: untyped) -> Hash[Symbol, untyped]
    def pause(actor_type:, actor_id:, authorization_context: nil)
      change_paused(actor_type:, actor_id:, action: "pause", authorization_context:)
    end

    # Resumes a paused instance: the held messages run in the order they were
    # enqueued, and the actor workers are woken so they pick the work up
    # promptly. Resuming an instance that is not paused changes nothing and
    # reports `changed: false`.
    # @rbs (actor_type: String, actor_id: String | Integer, ?authorization_context: untyped) -> Hash[Symbol, untyped]
    def resume(actor_type:, actor_id:, authorization_context: nil)
      change_paused(actor_type:, actor_id:, action: "resume", authorization_context:)
    end

    private

    # @rbs (?authorization_context: untyped) -> void
    def authorize!(authorization_context: nil)
      authorized = SolidObjects.configuration.authorize_administration.call(
        action: :inspect,
        resource: "processes",
        resource_id: nil,
        authorization_context:
      )
      return if authorized

      raise Unauthorized, "actor administration is not authorized"
    end

    # @rbs (String, authorization_context: untyped) -> void
    def authorize_instance!(action, authorization_context:)
      authorized = SolidObjects.configuration.authorize_administration.call(
        action:,
        resource: "instances",
        resource_id: nil,
        authorization_context:
      )
      return if authorized

      raise Unauthorized, "actor administration is not authorized"
    end

    # @rbs (actor_type: String, actor_id: String | Integer, action: String, authorization_context: untyped) -> Hash[Symbol, untyped]
    def change_paused(actor_type:, actor_id:, action:, authorization_context:)
      authorize_instance!(action, authorization_context:)
      actor = AdministrationAudit.identity(authorization_context)
      actor_type = actor_type.to_s
      actor_id = actor_id.to_s
      changed = false

      SolidObjects.database_adapter.transaction do
        locked = Instance.lock.find_by(actor_type:, actor_id:)
        raise UnknownInstance, "unknown instance #{actor_type}(#{actor_id})" unless locked

        if action == "pause"
          next if locked.paused_at

          locked.update!(paused_at: SolidObjects.database_adapter.database_now)
        else
          next unless locked.paused_at

          locked.update!(paused_at: nil)
        end

        AdministrationAudit.record(
          action: "instance.#{action}",
          kind: "instance",
          subject_id: locked.id,
          actor:
        )
        changed = true
      end

      SolidObjects.wake_up.signal if changed && action == "resume"

      {
        actor_type:,
        actor_id:,
        paused: action == "pause",
        changed:
      }.freeze
    end
  end
end
