# rbs_inline: enabled

module SolidObjects
  class Diagnostics
    # @rbs @reference: Reference
    # @rbs (Reference) -> void
    def initialize(reference)
      @reference = reference
    end

    # @rbs (?limit: Integer, ?authorization_context: untyped) -> actor_diagnostics
    def summary(limit: 100, authorization_context: nil)
      authorize!(:inspect, authorization_context:)
      raise ArgumentError, "diagnostic limit must be an integer between 1 and 100" unless limit.is_a?(Integer) && limit.between?(1, 100)

      instance = Instance.find_by(actor_type: reference.actor_type, actor_id: reference.actor_id)
      now = SolidObjects.database_adapter.database_now
      instance_id = instance&.id
      ready = ReadyMessage.where(instance_id:).order(:available_at).limit(limit + 1).pluck(:available_at)
      claimed = ClaimedMessage.where(instance_id:).order(:claimed_at).limit(limit + 1).pluck(:claimed_at)
      pending_effects = Effect.where(instance_id:, status: "pending").order(:available_at).limit(limit + 1).pluck(:available_at)
      processing_effects = Effect.where(instance_id:, status: "processing").order(:available_at).limit(limit + 1).pluck(:available_at)
      pending_broadcasts = Broadcast.where(instance_id:, status: "pending").order(:available_at).limit(limit + 1).pluck(:available_at)
      processing_broadcasts = Broadcast.where(instance_id:, status: "processing").order(:available_at).limit(limit + 1).pluck(:available_at)
      reminders = Reminder.where(instance_id:, status: %w[scheduled paused]).order(:next_run_at).limit(limit + 1).pluck(:next_run_at)
      retries = ReadyMessage.joins(:message).where(instance_id:).where.not(Message.table_name => { error: nil }).order(:available_at).limit(limit + 1).pluck(:available_at)
      recovery_messages = Message.where(instance_id:, delivery_mode: "internal").where("idempotency_key LIKE ?", "effect:%:recovery").select(:id)
      recovery_failures = DeadLetter.where(instance_id:, message_id: recovery_messages).order(:last_failed_at).limit(limit + 1).pluck(:last_failed_at)
      result = {
        "actorType" => reference.actor_type,
        "actorId" => reference.actor_id,
        "incarnation" => instance_id&.to_s,
        "revision" => instance&.state_revision&.to_s,
        "adapter" => DatabaseAdapter.family(Record.connection).to_s,
        "occurredAt" => now.utc.iso8601(3),
        "limit" => limit,
        "mailbox" => summarize(ready + claimed, now:, limit:),
        "claimed" => summarize(claimed, now:, limit:),
        "outbox" => summarize(pending_effects + processing_effects + pending_broadcasts + processing_broadcasts, now:, limit:),
        "outboxBreakdown" => {
          "effects" => {
            "pending" => summarize(pending_effects, now:, limit:),
            "processing" => summarize(processing_effects, now:, limit:)
          },
          "broadcasts" => {
            "pending" => summarize(pending_broadcasts, now:, limit:),
            "processing" => summarize(processing_broadcasts, now:, limit:)
          }
        },
        "reminders" => summarize(reminders, now:, limit:),
        "retries" => summarize(retries, now:, limit:),
        "recoveryFailures" => summarize(recovery_failures, now:, limit:)
      }
      SolidObjects.instrument(:"mailbox.depth", actor_type: reference.actor_type, actor_id: reference.actor_id, instance_id:, count: result.fetch("mailbox").fetch("sampled"), truncated: result.fetch("mailbox").fetch("truncated"), depth: result.fetch("mailbox").fetch("truncated") ? nil : result.fetch("mailbox").fetch("sampled"))
      Serialization.readonly_copy(result)
    end

    # @rbs (?authorization_context: untyped) { (portable_event) -> void } -> Proc
    def observe(authorization_context: nil, &block)
      raise ArgumentError, "an actor observer requires a block" unless block

      authorize!(:observe, authorization_context:)
      SolidObjects.observer_registry.subscribe do |notification|
        payload = notification.payload
        next unless payload[:actor_type] == reference.actor_type && payload[:actor_id] == reference.actor_id

        Telemetry.deliver(block, Telemetry.event(notification.name.delete_prefix("solid_objects.").to_sym, payload))
      end
    end

    private

    attr_reader :reference #: Reference

    # @rbs (Symbol, ?authorization_context: untyped) -> void
    def authorize!(action, authorization_context: nil)
      allowed = SolidObjects.configuration.authorize_administration.call(
        action:,
        resource: "actor_diagnostics",
        resource_id: [ reference.actor_type, reference.actor_id ].to_json,
        authorization_context:
      )
      unless allowed
        raise Unauthorized, "actor diagnostics are not authorized: authorize_administration denied the call; " \
          "authorization denies by default, so set configuration.authorize_administration in SolidObjects.configure"
      end
    end

    # @rbs (Array[Time?], now: Time, limit: Integer) -> diagnostic_summary
    def summarize(timestamps, now:, limit:)
      oldest = timestamps.compact.min
      {
        "sampled" => [ timestamps.length, limit ].min,
        "truncated" => timestamps.length > limit,
        "oldestAgeMilliseconds" => oldest ? [ ((now - oldest) * 1000).round, 0 ].max : nil
      }
    end
  end
end
