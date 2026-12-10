# rbs_inline: enabled

require "socket"

module SolidObjects
  class ProcessRegistry
    @polling_warning_mutex = Mutex.new
    @polling_warning_emitted = false

    class << self
      # @rbs (?now: Time) -> Integer
      def cleanup_dead(now: SolidObjects.database_adapter.database_now)
        EffectRecoveryCoordinator.new.recover_available
        stale_at = now - SolidObjects.configuration.process_alive_threshold
        dead_processes = Process
          .where.not(shutdown_state: "stopped")
          .where(last_heartbeat_at: ..stale_at)
          .to_a

        dead_processes.each { |process_record| cleanup_process(process_record, now) }
        dead_processes.length
      end

      # @rbs (Process, ?now: Time) -> bool
      def deregister(process_record, now: SolidObjects.database_adapter.database_now)
        SolidObjects.database_adapter.transaction do
          Instance.where(activation_owner_id: process_record.id).update_all(
            activation_owner_id: nil,
            activation_token: nil,
            activation_expires_at: nil
          )
          ClaimedMessage.where(process_id: process_record.id).update_all(
            process_id: nil,
            activation_token: nil
          )
          release_claimed_effects(process_record, now)
          Reminder.where(claimed_by: process_record.id).update_all(
            claimed_by: nil,
            claimed_at: nil
          )
          Broadcast.where(claimed_by: process_record.id).update_all(
            status: "pending",
            claimed_by: nil,
            claimed_at: nil,
            available_at: now
          )
          process_record.update!(
            shutdown_state: "stopped",
            stopped_at: now
          )
        end
        true
      end

      # @rbs () -> void
      def warn_if_polling_is_only_cross_process_wake_up
        wake_up = SolidObjects.wake_up
        return unless wake_up.respond_to?(:capability)
        return if wake_up.capability.crosses_processes

        polling_warning_mutex.synchronize do
          return if polling_warning_emitted?
          return unless another_live_process?

          payload = {
            event: "solid_objects.polling_only_cross_process_wake_up",
            polling_interval: SolidObjects.configuration.polling_interval,
            idle_polling_interval: SolidObjects.configuration.idle_polling_interval
          }
          SolidObjects.configuration.logger.warn(payload)
          SolidObjects.instrument(
            :"polling.only_cross_process_wake_up",
            **payload.except(:event)
          )
          @polling_warning_emitted = true
        end
      end

      # @rbs () -> void
      def reset_polling_warning!
        polling_warning_mutex.synchronize { @polling_warning_emitted = false }
      end

      private

      # @rbs () -> bool
      def another_live_process?
        alive_after = SolidObjects.database_adapter.database_now -
          SolidObjects.configuration.process_alive_threshold
        Process
          .where.not(shutdown_state: "stopped")
          .where(last_heartbeat_at: alive_after..)
          .where("hostname <> ? OR pid <> ?", Socket.gethostname, ::Process.pid)
          .exists?
      end

      # @rbs () -> bool
      def polling_warning_emitted?
        @polling_warning_emitted
      end

      # @rbs () -> Mutex
      def polling_warning_mutex
        @polling_warning_mutex ||= Mutex.new
      end

      # @rbs (Process, Time) -> void
      def release_claimed_effects(process_record, now)
        claimed_effect_ids = Effect.where(claimed_by: process_record.id).pluck(:id)
        return if claimed_effect_ids.empty?

        Effect.where(id: claimed_effect_ids, claimed_by: process_record.id)
          .where.not(effect_id: EffectRecovery.where.not(recovery_operation: nil).select(:effect_id))
          .update_all(
            status: "pending",
            claimed_by: nil,
            claimed_at: nil,
            available_at: now
          )
      end

      # @rbs (Process, Time) -> void
      def cleanup_process(process_record, now)
        deregister(process_record, now:)
        SolidObjects.instrument(
          :"process.pruned",
          process_id: process_record.id,
          process_kind: process_record.kind,
          last_heartbeat_at: process_record.last_heartbeat_at
        )
      end
    end

    # @rbs @process_record: Process?
    # @rbs @last_heartbeat_at: Float?

    attr_reader :process_record

    # @rbs () -> void
    def initialize
      @process_record = nil
      @last_heartbeat_at = nil
    end

    # @rbs (?kind: String, ?metadata: Hash[String | Symbol, untyped]) -> Process
    def register(kind: "worker", metadata: {})
      process_record = SolidObjects.database_adapter.transaction do
        now = SolidObjects.database_adapter.database_now
        Process.create!(
          id: SecureRandom.uuid,
          kind:,
          hostname: Socket.gethostname,
          pid: ::Process.pid,
          started_at: now,
          last_heartbeat_at: now,
          metadata: Serialization.dump(default_metadata.merge(metadata))
        )
      end
      @process_record = process_record
      @last_heartbeat_at = monotonic_now
      process_record
    end

    # @rbs () -> bool
    def heartbeat
      return false unless process_record
      return false if heartbeat_recent?

      updated = SolidObjects.database_adapter.transaction do
        process_record.update(
          last_heartbeat_at: SolidObjects.database_adapter.database_now
        )
      end
      @last_heartbeat_at = monotonic_now if updated
      updated
    end

    # @rbs () -> bool
    def start_draining
      return false unless process_record

      process_record.update(
        shutdown_state: "draining",
        shutdown_requested_at: SolidObjects.database_adapter.database_now
      )
    end

    # @rbs () -> bool
    def stop
      return false unless process_record

      self.class.deregister(process_record)
    end

    private

    # @rbs () -> Hash[Symbol, String]
    def default_metadata
      {
        solid_objects_version: SolidObjects::VERSION,
        ruby_version: RUBY_VERSION
      }
    end

    # @rbs () -> bool
    def heartbeat_recent?
      return false unless @last_heartbeat_at

      monotonic_now - @last_heartbeat_at <
        SolidObjects.configuration.process_heartbeat_interval
    end

    # @rbs () -> Float
    def monotonic_now
      ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
    end
  end
end
