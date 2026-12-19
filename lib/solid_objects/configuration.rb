# rbs_inline: enabled

module SolidObjects
  class Configuration
    # @rbs @table_name_prefix: String
    # @rbs @polling_interval: Float
    # @rbs @idle_polling_interval: Float
    # @rbs @sync_polling_interval: Float
    # @rbs @lease_duration: Float
    # @rbs @lease_renewal_interval: Float
    # @rbs @idle_deactivation_timeout: Float
    # @rbs @max_messages_per_activation_pass: Integer
    # @rbs @max_activation_duration: Float
    # @rbs @max_mailbox_length: Integer
    # @rbs @claim_scan_limit: Integer
    # @rbs @max_payload_bytes: Integer
    # @rbs @max_state_bytes: Integer
    # @rbs @warn_state_bytes: Integer
    # @rbs @max_result_bytes: Integer
    # @rbs @max_attempts: Integer
    # @rbs @retry_delay: Proc
    # @rbs @lock_retry_attempts: Integer
    # @rbs @process_heartbeat_interval: Float
    # @rbs @process_alive_threshold: Float
    # @rbs @shutdown_timeout: Float
    # @rbs @supervisor_monitor_interval: Float
    # @rbs @retention_interval: Float
    # @rbs @dead_process_cleanup_interval: Float
    # @rbs @message_retention: Numeric
    # @rbs @message_retention_by_actor_type: Hash[String, Numeric]
    # @rbs @instance_retention_by_actor_type: Hash[String, Numeric]
    # @rbs @process_retention: Numeric
    # @rbs @prune_batch_size: Integer
    # @rbs @retained_idempotency_keys: Integer
    # @rbs @retained_idempotency_keys_bytes: Integer
    # @rbs @redrive_batch_size: Integer
    # @rbs @redrive_batch_pause: Float
    # @rbs @worker_count: Integer
    # @rbs @effect_worker_count: Integer
    # @rbs @broadcast_worker_count: Integer
    # @rbs @reminder_scheduler_count: Integer
    # @rbs @allow_idle_supervisor: bool
    # @rbs @idle_supervisor_allowed_by_command_line: bool
    # @rbs @connects_to: Hash[Symbol, untyped]?
    # @rbs @instrumentation: event_observer?
    # @rbs @logger: untyped
    # @rbs @stream_signing_secret: String?
    # @rbs @broadcast_adapter: Proc?
    # @rbs @wake_up_adapter: untyped
    # @rbs @component_path_resolver: Proc?
    # @rbs @component_authorization_context: Proc
    # @rbs @payload_authorization_context: Proc
    # @rbs @authorize_message: Proc
    # @rbs @authorize_query: Proc
    # @rbs @authorize_destroy: Proc
    # @rbs @authorize_subscription: Proc
    # @rbs @authorize_administration: Proc
    # @rbs @authorize_transmission: Proc
    # @rbs @administration_identity: Proc
    # @rbs @transmission_actor_type_resolver: Proc

    attr_accessor :table_name_prefix,
      :polling_interval,
      :idle_polling_interval,
      :sync_polling_interval,
      :lease_duration,
      :lease_renewal_interval,
      :idle_deactivation_timeout,
      :max_messages_per_activation_pass,
      :max_activation_duration,
      :max_mailbox_length,
      :claim_scan_limit,
      :max_payload_bytes,
      :max_state_bytes,
      :warn_state_bytes,
      :max_result_bytes,
      :max_attempts,
      :retry_delay,
      :lock_retry_attempts,
      :process_heartbeat_interval,
      :process_alive_threshold,
      :shutdown_timeout,
      :supervisor_monitor_interval,
      :retention_interval,
      :dead_process_cleanup_interval,
      :message_retention,
      :message_retention_by_actor_type,
      :instance_retention_by_actor_type,
      :process_retention,
      :prune_batch_size,
      :retained_idempotency_keys,
      :retained_idempotency_keys_bytes,
      :redrive_batch_size,
      :redrive_batch_pause,
      :worker_count,
      :effect_worker_count,
      :broadcast_worker_count,
      :reminder_scheduler_count,
      :connects_to,
      :logger,
      :stream_signing_secret,
      :broadcast_adapter,
      :wake_up_adapter,
      :component_path_resolver,
      :component_authorization_context,
      :payload_authorization_context,
      :authorize_message,
      :authorize_query,
      :authorize_destroy,
      :authorize_subscription,
      :authorize_administration,
      :authorize_transmission,
      :administration_identity,
      :transmission_actor_type_resolver

    attr_accessor :instrumentation #: event_observer?
    attr_accessor :allow_idle_supervisor #: bool

    # @rbs @additional_components: Array[untyped]
    attr_reader :additional_components

    # @rbs () -> void
    def initialize
      @table_name_prefix = "solid_objects_"
      @polling_interval = 0.1
      @idle_polling_interval = 1.0
      @sync_polling_interval = 0.05
      @lease_duration = 30.0
      @lease_renewal_interval = 10.0
      @idle_deactivation_timeout = 30.0
      @max_messages_per_activation_pass = 50
      @max_activation_duration = 5.0
      @max_mailbox_length = 10_000
      @claim_scan_limit = 100
      @max_payload_bytes = 1.megabyte
      @max_state_bytes = 5.megabytes
      @warn_state_bytes = 64.kilobytes
      @max_result_bytes = 1.megabyte
      @max_attempts = 5
      @retry_delay = ->(attempt) { [ 2**(attempt - 1), 60 ].min.to_f }
      @lock_retry_attempts = 10
      @supervisor_monitor_interval = 1.0
      @dead_process_cleanup_interval = 60.0
      @retention_interval = 3600.0
      @process_heartbeat_interval = 15.0
      @process_alive_threshold = 60.0
      @shutdown_timeout = 15.0
      @message_retention = 30.days
      @message_retention_by_actor_type = {}
      @instance_retention_by_actor_type = {}
      @process_retention = 7.days
      @prune_batch_size = 1_000
      @retained_idempotency_keys = 64
      @retained_idempotency_keys_bytes = 16.kilobytes
      @redrive_batch_size = 100
      @redrive_batch_pause = 0.05
      @worker_count = 1
      @effect_worker_count = 1
      @broadcast_worker_count = 1
      @reminder_scheduler_count = 1
      @allow_idle_supervisor = false
      @idle_supervisor_allowed_by_command_line = false
      @connects_to = nil
      @stream_signing_secret = nil
      @broadcast_adapter = nil
      @wake_up_adapter = :automatic
      @component_path_resolver = nil
      @component_authorization_context = ->(controller:) { controller }
      @payload_authorization_context = ->(connection:) { connection }
      @instrumentation = nil
      @logger = if defined?(Rails) && Rails.respond_to?(:logger) && Rails.logger
        Rails.logger
      else
        Logger.new($stdout)
      end
      @authorize_message = ->(**) { false }
      @authorize_query = ->(**) { false }
      @authorize_destroy = ->(**) { false }
      @authorize_subscription = ->(**) { false }
      @authorize_administration = ->(**) { false }
      @authorize_transmission = ->(**) { false }
      @administration_identity = ->(authorization_context) { authorization_context.to_s }
      @transmission_actor_type_resolver = ->(actor_type) { actor_type }
      @additional_components = []
    end

    # Registers a long running component that the supervisor runs beside its own
    # workers. An extension gem uses this to share one process, rather than ask
    # an operator to run and monitor a second one.
    #
    # The block must return an object that answers `run`, `request_shutdown`,
    # `stopped?`, and `stop`, which is the contract the built in components
    # already keep. The supervisor calls the block once for each supervisor it
    # builds, and again when it replaces a crashed component, so two
    # supervisors never share one component instance.
    #
    # @rbs (?count: Integer) { () -> untyped } -> void
    def register_component(count: 1, &factory)
      raise ArgumentError, "register_component requires a block" unless factory
      raise ArgumentError, "count must be positive" unless count.positive?

      count.times { @additional_components << factory }
    end

    # The supervisor checks the contract here rather than at registration,
    # because a component often needs a database connection to exist, and
    # registration happens while the application boots.
    # @rbs () -> Array[untyped]
    def build_additional_components
      additional_components.map { |factory| factory.call.tap { |component| validate_component!(component) } }
    end

    # A component that misses part of the contract would hang the supervisor at
    # shutdown, or crash the moment it starts. The build fails instead, where
    # the caller can read the reason.
    # @rbs (untyped) -> void
    def validate_component!(component)
      %i[run request_shutdown stopped? stop].each do |method_name|
        next if component.respond_to?(method_name)

        raise ArgumentError, "a registered component must respond to #{method_name}"
      end
    end

    # @rbs () -> void
    def allow_idle_supervisor_from_command_line
      @idle_supervisor_allowed_by_command_line = true
    end

    # @rbs () -> bool
    def idle_supervisor_allowed?
      allow_idle_supervisor || @idle_supervisor_allowed_by_command_line
    end

    # @rbs () -> self
    def validate!
      unless table_name_prefix.match?(/\A[a-z][a-z0-9_]*\z/)
        raise ArgumentError, "table_name_prefix must contain lowercase letters, digits, and underscores"
      end

      validate_finite_numeric_settings!

      if retention_interval.negative?
        raise ArgumentError, "retention_interval must not be negative"
      end

      unless supervisor_monitor_interval.positive?
        raise ArgumentError, "supervisor_monitor_interval must be positive"
      end

      unless lease_duration > lease_renewal_interval
        raise ArgumentError, "lease_duration must be greater than lease_renewal_interval"
      end

      component_counts.each do |name, value|
        raise ArgumentError, "#{name} must not be negative" if value.negative?
      end
      if component_counts.values.sum.zero? && !idle_supervisor_allowed?
        raise ArgumentError, "at least one runtime component must be configured"
      end

      positive_values.each do |name, value|
        raise ArgumentError, "#{name} must be positive" unless value.positive?
      end
      if redrive_batch_pause.negative?
        raise ArgumentError, "redrive_batch_pause must not be negative"
      end
      if warn_state_bytes > max_state_bytes
        raise ArgumentError, "warn_state_bytes must not exceed max_state_bytes"
      end
      message_retention_by_actor_type.each do |actor_type, retention|
        raise ArgumentError, "actor type cannot be empty" if actor_type.to_s.empty?
        raise ArgumentError, "message retention must be positive" unless retention.positive?
      end
      instance_retention_by_actor_type.each do |actor_type, retention|
        raise ArgumentError, "actor type cannot be empty" if actor_type.to_s.empty?
        raise ArgumentError, "instance retention must be positive" unless retention.positive?
      end
      validate_wake_up_adapter!
      unless component_path_resolver.nil? || component_path_resolver.respond_to?(:call)
        raise ArgumentError, "component_path_resolver must respond to call"
      end
      unless component_authorization_context.respond_to?(:call)
        raise ArgumentError, "component_authorization_context must respond to call"
      end
      unless payload_authorization_context.respond_to?(:call)
        raise ArgumentError, "payload_authorization_context must respond to call"
      end
      unless administration_identity.respond_to?(:call)
        raise ArgumentError, "administration_identity must respond to call"
      end

      self
    end

    private

    # Float::INFINITY passes every positive? and negative? check, and
    # Float::NAN passes every negative? check while the positive? checks
    # catch it only with a misleading "must be positive" message. Either
    # way a non-finite setting reaches timers, sleeps, or Time arithmetic,
    # where it crashes or silently misbehaves instead of failing here at
    # boot. Reject non-finite values before any sign check runs.
    # @rbs () -> void
    def validate_finite_numeric_settings!
      {
        retention_interval:,
        supervisor_monitor_interval:,
        redrive_batch_pause:,
        **component_counts,
        **positive_values
      }.each do |name, value|
        raise ArgumentError, "#{name} must be finite" unless value.finite?
      end
      message_retention_by_actor_type.each do |_actor_type, retention|
        raise ArgumentError, "message retention must be finite" unless retention.finite?
      end
      instance_retention_by_actor_type.each do |_actor_type, retention|
        raise ArgumentError, "instance retention must be finite" unless retention.finite?
      end
    end

    # @rbs () -> void
    def validate_wake_up_adapter!
      return if wake_up_adapter.nil?
      return validate_wake_up_object! unless wake_up_adapter.is_a?(Symbol)
      return if WakeUpAdapters::NAMES.include?(wake_up_adapter)

      raise ArgumentError,
        "unknown wake_up_adapter #{wake_up_adapter.inspect}, " \
        "expected one of #{WakeUpAdapters::NAMES.join(", ")} or an adapter"
    end

    # @rbs () -> void
    def validate_wake_up_object!
      %i[signal wait].each do |method_name|
        next if wake_up_adapter.respond_to?(method_name)

        raise ArgumentError, "wake_up_adapter must respond to #{method_name}"
      end
    end

    # @rbs () -> Hash[Symbol, Numeric]
    def positive_values
      {
        polling_interval:,
        idle_polling_interval:,
        sync_polling_interval:,
        lease_duration:,
        lease_renewal_interval:,
        max_messages_per_activation_pass:,
        max_activation_duration:,
        max_mailbox_length:,
        claim_scan_limit:,
        max_payload_bytes:,
        max_state_bytes:,
        warn_state_bytes:,
        max_result_bytes:,
        max_attempts:,
        process_heartbeat_interval:,
        process_alive_threshold:,
        shutdown_timeout:,
        message_retention:,
        process_retention:,
        prune_batch_size:,
        retained_idempotency_keys:,
        retained_idempotency_keys_bytes:,
        redrive_batch_size:
      }
    end

    # @rbs () -> Hash[Symbol, Integer]
    def component_counts
      {
        worker_count:,
        effect_worker_count:,
        broadcast_worker_count:,
        reminder_scheduler_count:
      }
    end
  end
end
