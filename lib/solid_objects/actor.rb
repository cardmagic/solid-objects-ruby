# rbs_inline: enabled

module SolidObjects
  class Actor
    EffectIntent = Data.define(:effect_id, :name, :arguments, :success_operation, :failure_operation,
      :recovery_operation, :status_operation, :recovery_timeout)
    EffectRecoveryIntent = Data.define(:effect_id, :request_id)
    CommitActionIntent = Data.define(:name, :arguments)
    # The reminders table holds a name in 191 characters.
    REMINDER_NAME_LIMIT = 191
    REMINDER_KEY_SEPARATOR = ":"

    REMINDER_HANDLE_KEY = "reminder_name"

    ReminderIntent = Data.define(:name, :operation, :at, :arguments, :interval_seconds, :missed_policy)
    ScheduleCall = Data.define(:at, :key)
    UnscheduleIntent = Data.define(:name)
    UnscheduleAllIntent = Data.define(:operation)
    ReminderStatus = Data.define(:name, :operation, :key, :next_run_at, :interval_seconds,
      :missed_policy, :occurrence, :status, :handle, :last_run_at, :error_class)
    MISSED_POLICIES = %w[latest all skip].freeze
    OutboundMessageIntent = Data.define(:actor_type, :actor_id, :operation, :arguments, :available_at, :idempotency_key)

    class << self
      # @rbs (Class) -> void
      def inherited(subclass)
        super
        subclass.instance_variable_set(:@definition, definition.duplicate)
        subclass.instance_variable_set(:@generated_attribute_methods, generated_attribute_methods.dup)
      end

      # @rbs (?String | Symbol) -> String
      def actor_type(value = nil)
        if value
          @actor_type = value.to_s
          SolidObjects.register_actor(@actor_type, self)
        end

        @actor_type ||= default_actor_type
      end

      # @rbs (Symbol | String, ?default: untyped) -> StateDefinition::Attribute
      def attribute(name, default: nil)
        attribute_name = name.to_sym
        ensure_attribute_methods_available!(attribute_name)
        attribute = definition.add_attribute(attribute_name, default:)
        @defining_attribute_methods = true
        begin
          define_method(attribute_name) { state.fetch(attribute_name) }
          define_method(:"#{attribute_name}=") { |value| state.write(attribute_name, value) }
          generated_attribute_methods[attribute_name] = true
          generated_attribute_methods[:"#{attribute_name}="] = true
        ensure
          @defining_attribute_methods = false
        end
        attribute
      end

      # @rbs (Symbol | String) { (*untyped, **untyped) -> untyped } -> ActorDefinition::Handler
      def message(name, &block)
        definition.add_message(name, block)
      end

      # @rbs (Symbol | String) { (*untyped, **untyped) -> untyped } -> ActorDefinition::Handler
      def query(name, &block)
        definition.add_query(name, block)
      end

      # @rbs (Symbol | String, ?broadcast: Symbol) ?{ () -> untyped } -> ActorDefinition::Handler
      def observable(name, broadcast: :invalidation, &block)
        definition.add_observable(name, block, broadcast:)
      end

      # @rbs (Symbol | String) { (untyped, untyped) -> untyped } -> ActorDefinition::Handler
      def broadcast_payload(name, &block)
        raise InvalidActor, "payload broadcasts require a block" unless block

        definition.add_payload_broadcast(name, block)
      end

      # @rbs (?Integer) -> Integer
      def state_version(version = nil)
        definition.set_state_version(version) if version
        definition.state_version
      end

      # @rbs (from: Integer, to: Integer) { (Hash[String, untyped]) -> Hash[String, untyped] } -> ActorDefinition::StateMigration
      def migrate_state(from:, to:, &block)
        definition.add_state_migration(from:, to:, block:)
      end

      # @rbs () { () -> untyped } -> Proc
      def on_activate(&block)
        definition.activation_hooks << block
        block
      end

      # @rbs () { () -> untyped } -> Proc
      def on_deactivate(&block)
        definition.deactivation_hooks << block
        block
      end

      # @rbs (String | Integer) -> Reference
      def ref(actor_id)
        ensure_registered!
        Reference.new(actor_type:, actor_id: actor_id.to_s)
      end

      # @rbs () -> ActorDefinition
      def definition
        (@definition ||= ActorDefinition.new).synchronize_instance_messages(self)
      end

      # @rbs () -> Class
      def ensure_registered!
        SolidObjects.register_actor(actor_type, self)
      end

      private

      # @rbs (Symbol) -> void
      def method_added(name)
        super
        generated_attribute_methods.delete(name) unless @defining_attribute_methods
      end

      # @rbs () -> Hash[Symbol, bool]
      def generated_attribute_methods
        @generated_attribute_methods ||= {}
      end

      # @rbs (Symbol) -> void
      def ensure_attribute_methods_available!(attribute_name)
        conflicting_name = [ attribute_name, :"#{attribute_name}=" ].find do |method_name|
          method_defined?(method_name) ||
            private_method_defined?(method_name) ||
            protected_method_defined?(method_name)
        end
        return unless conflicting_name

        raise InvalidActor, "attribute #{attribute_name.inspect} conflicts with actor method #{conflicting_name}"
      end

      # @rbs () -> String
      def default_actor_type
        raise InvalidActor, "anonymous actor classes must declare actor_type" unless name

        name
      end
    end

    # @rbs @actor_id: String
    # @rbs @state: State
    # @rbs @effect_intents: Array[EffectIntent]
    # @rbs @effect_recovery_intents: Array[EffectRecoveryIntent]
    # @rbs @commit_action_intents: Array[CommitActionIntent]
    # @rbs @reminder_intents: Array[ReminderIntent]
    # @rbs @open_schedule_calls: Array[ScheduleCall]
    # @rbs @outbound_message_intents: Array[OutboundMessageIntent]

    attr_reader :actor_id, :state

    # @rbs (actor_id: String, state: State, ?instance_id: Integer?) -> void
    def initialize(actor_id:, state:, instance_id: nil)
      @actor_id = actor_id
      @state = state
      @instance_id = instance_id
      @effect_intents = []
      @effect_recovery_intents = []
      @commit_action_intents = []
      @reminder_intents = []
      @open_schedule_calls = []
      @outbound_message_intents = []
    end

    # @rbs () -> MessageContext?
    def current_message
      Context.current_message
    end

    # @rbs (Symbol | String, String, ?details: Hash[String | Symbol, untyped]) -> bot
    def reject(code, message, details: {})
      rejection_code = code.to_s
      unless rejection_code.match?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
        raise InvalidRejectionCode,
          "invalid rejection code #{rejection_code.inspect}; expected a letter or underscore followed by letters, digits, or underscores"
      end

      raise Rejected.new(code: rejection_code, message:, details:)
    end

    # @rbs (Symbol | String, ?on_success: Symbol | String?, ?on_failure: Symbol | String?, ?on_recovery: Symbol | String?, ?on_status: Symbol | String?, ?recovery_timeout: Numeric?, **untyped) -> effect_handle
    def emit(name, on_success: nil, on_failure: nil, on_recovery: nil, on_status: nil, recovery_timeout: nil, **arguments)
      validate_effect_callback!(on_success)
      validate_effect_callback!(on_failure)
      validate_effect_callback!(on_recovery)
      validate_effect_callback!(on_status)
      validate_recovery_timeout!(timeout: recovery_timeout, operation: on_recovery)
      effect_id = SecureRandom.uuid
      EffectIntent.new(
        effect_id:,
        name: name.to_s,
        arguments: Serialization.dump(arguments),
        success_operation: on_success&.to_s,
        failure_operation: on_failure&.to_s,
        recovery_operation: on_recovery&.to_s,
        status_operation: on_status&.to_s,
        recovery_timeout: recovery_timeout&.to_f
      ).tap do |intent|
        effect_intents << intent
      end
      { "effect_id" => effect_id }
    end

    # @rbs (effect_handle) -> nil
    def request_effect_recovery(handle)
      unless handle.is_a?(Hash) && handle["effect_id"].is_a?(String) && !handle.fetch("effect_id").empty?
        raise InvalidPayload, "expected an effect handle returned by emit"
      end

      effect_recovery_intents << EffectRecoveryIntent.new(effect_id: handle.fetch("effect_id"), request_id: SecureRandom.uuid)
      nil
    end

    # @rbs () -> OperationDispatcher
    def transmit
      OperationDispatcher.new(
        actor_type: self.class.actor_type,
        handlers: self.class.definition.messages
      ) do |operation, arguments|
        emit(Transmission::EFFECT_NAME, operation: operation.to_s, arguments:)
        nil
      end
    end

    # @rbs (Symbol | String, **untyped) -> nil
    def commit_action(name, **arguments)
      CommitActionIntent.new(
        name: name.to_s,
        arguments: Serialization.dump(arguments)
      ).tap do |intent|
        commit_action_intents << intent
      end
      nil
    end

    # A reminder is identified by its name, and without a key that name is the
    # operation, so one actor holds one alarm per operation. A key gives an actor
    # an alarm per item it is waiting on, which is what an actor holding a queue
    # of scheduled work needs; the key is the caller's own identifier for the
    # item, and scheduling the same key again moves that item's alarm.
    # @rbs (at: Time, ?every: Numeric?, ?missed: Symbol | String, ?key: (String | Symbol | Integer)?) -> OperationDispatcher
    def schedule(at:, every: nil, missed: :latest, key: nil)
      # Active Record stores Time, Date (DateTime is a Date), and
      # ActiveSupport::TimeWithZone as a datetime. Anything else, nil
      # included, would be staged and then fail the commit with a database
      # error after the turn has already done its work. JS refuses an
      # invalid reminder time at the schedule call.
      time_like = (at.is_a?(Time) || at.is_a?(Date)) ||
        (defined?(ActiveSupport::TimeWithZone) && at.is_a?(ActiveSupport::TimeWithZone))
      raise ArgumentError, "reminder time must be a time" unless time_like

      interval_seconds = every&.to_f
      if interval_seconds && !interval_seconds.positive?
        raise ArgumentError, "reminder interval must be positive"
      elsif interval_seconds && !interval_seconds.finite?
        # Infinity passes the positive check, but advancing a reminder by it
        # raises FloatDomainError when the reminder comes due.
        raise ArgumentError, "reminder interval must be finite"
      end
      missed_policy = missed.to_s
      unless MISSED_POLICIES.include?(missed_policy)
        raise ArgumentError, "missed reminder policy must be latest, all, or skip"
      end
      reminder_key = validated_reminder_key(key)
      call = ScheduleCall.new(at:, key: reminder_key)
      open_schedule_calls << call

      OperationDispatcher.new(
        actor_type: self.class.actor_type,
        handlers: self.class.definition.messages
      ) do |operation, arguments|
        open_schedule_calls.delete_if { |open_call| open_call.equal?(call) }
        name = reminder_name(operation:, key: reminder_key)
        reminder_intents << ReminderIntent.new(
          name:,
          operation: operation.to_s,
          at:,
          arguments: Serialization.dump(arguments),
          interval_seconds:,
          missed_policy:
        )
        { REMINDER_HANDLE_KEY => name }
      end
    end

    # @rbs (Symbol | String | reminder_handle, ?key: (String | Symbol | Integer)?) -> nil
    def unschedule(operation_or_handle, key: nil)
      return unschedule_name(handle_name(operation_or_handle, key:)) if operation_or_handle.is_a?(Hash)

      validated_reminder_operation(operation_or_handle)
      unschedule_name(reminder_name(operation: operation_or_handle, key: validated_reminder_key(key)))
    end

    # @rbs (Symbol | String) -> nil
    def unschedule_all(operation)
      reminder_intents << UnscheduleAllIntent.new(operation: validated_reminder_operation(operation))
      nil
    end

    # @rbs (Symbol | String | reminder_handle, ?key: (String | Symbol | Integer)?) -> ReminderStatus?
    def reminder(operation_or_handle, key: nil)
      return reminder_view[handle_name(operation_or_handle, key:)] if operation_or_handle.is_a?(Hash)

      validated_reminder_operation(operation_or_handle)
      reminder_view[reminder_name(operation: operation_or_handle, key: validated_reminder_key(key))]
    end

    # @rbs (Symbol | String) -> Array[ReminderStatus]
    def reminders(operation)
      wanted = validated_reminder_operation(operation)
      reminder_view.each_value.select { |status| status.operation == wanted }
    end

    attr_reader :instance_id

    # @rbs (Symbol | String) -> String
    def validated_reminder_operation(operation)
      name = operation.to_s
      return name if self.class.definition.messages.key?(name.to_sym)

      raise UnknownMessage, "unknown message #{name.inspect} for #{self.class.actor_type}"
    end

    # @rbs (String) -> nil
    def unschedule_name(name)
      reminder_intents << UnscheduleIntent.new(name:)
      nil
    end

    # @rbs (reminder_handle, key: untyped) -> String
    def handle_name(handle, key:)
      raise ArgumentError, "a reminder handle already names its key" unless key.nil?

      name = handle[REMINDER_HANDLE_KEY]
      unless name.is_a?(String) && !name.empty?
        raise InvalidPayload, "expected a reminder handle returned by schedule"
      end

      name
    end

    # The view is the committed schedule with this turn's staged intents applied
    # in order, so a read agrees with what the commit will leave behind. A
    # completed one-shot is not reported, but one this turn schedules again is in
    # the view until the intents are applied, because the commit reuses its row
    # and keeps its run history.
    # @rbs () -> Hash[String, ReminderStatus]
    def reminder_view
      view = reminder_intents.each_with_object(committed_reminders) do |intent, staged|
        apply_reminder_intent(staged, intent)
      end
      view.delete_if { |_name, status| status.status == "completed" }
    end

    # @rbs () -> Hash[String, ReminderStatus]
    def committed_reminders
      return {} unless instance_id

      # Completed rows only matter for names this turn schedules again, and an
      # actor that keys a one-shot per item accumulates them.
      rearmed = reminder_intents.filter_map { |intent| intent.name if intent.is_a?(ReminderIntent) }
      rows = Reminder.where(instance_id:)
      rows.where.not(status: "completed").or(rows.where(name: rearmed)).each_with_object({}) do |row, view|
        view[row.name] = reminder_status(
          name: row.name,
          operation: row.operation,
          next_run_at: row.next_run_at,
          interval_seconds: row.interval_seconds,
          missed_policy: row.missed_policy,
          occurrence: row.occurrence,
          status: row.status,
          last_run_at: row.last_run_at,
          error_class: row.error_class
        )
      end
    end

    # @rbs (Hash[String, ReminderStatus], untyped) -> void
    def apply_reminder_intent(view, intent)
      return view.delete_if { |_name, status| status.operation == intent.operation } if intent.is_a?(UnscheduleAllIntent)
      return view.delete(intent.name) if intent.is_a?(UnscheduleIntent)

      # A replace moves the alarm but keeps its run history, and clears the
      # error that paused it, as the commit will.
      existing = view[intent.name]
      view[intent.name] = reminder_status(
        name: intent.name,
        operation: intent.operation,
        next_run_at: intent.at,
        interval_seconds: intent.interval_seconds,
        missed_policy: intent.missed_policy,
        occurrence: existing&.occurrence || 0,
        status: "scheduled",
        last_run_at: existing&.last_run_at,
        error_class: nil
      )
    end

    # @rbs (name: String, operation: String, next_run_at: Time?, interval_seconds: untyped, missed_policy: String, occurrence: Integer, status: String, last_run_at: Time?, error_class: String?) -> ReminderStatus
    def reminder_status(name:, operation:, next_run_at:, interval_seconds:, missed_policy:, occurrence:, status:, last_run_at:, error_class:)
      ReminderStatus.new(
        name:,
        operation:,
        key: reminder_key_of(name:, operation:),
        next_run_at:,
        interval_seconds: interval_seconds&.to_f,
        missed_policy:,
        occurrence:,
        status:,
        handle: { REMINDER_HANDLE_KEY => name },
        last_run_at:,
        error_class:
      )
    end

    # @rbs (name: String, operation: String) -> String?
    def reminder_key_of(name:, operation:)
      return nil if name == operation

      name.delete_prefix("#{operation}#{REMINDER_KEY_SEPARATOR}")
    end

    # @rbs ((String | Symbol | Integer)?) -> String?
    def validated_reminder_key(key)
      return nil if key.nil?

      reminder_key = key.to_s
      raise ArgumentError, "reminder key must not be empty" if reminder_key.empty?

      reminder_key
    end

    # A keyed name is the operation, a colon, and the key, so an operation
    # holding a colon of its own would make two different schedules produce one
    # name: an unkeyed "deliver:item" and a "deliver" keyed "item" would share a
    # row, and the second would silently take the first one's alarm. Refusing a
    # colon in the operation keeps unkeyed names free of colons, which leaves
    # the two kinds of name disjoint and lets a key hold colons of its own.
    #
    # The length is checked on the composed name rather than the key alone,
    # because a long operation and a short key can exceed the column just as
    # easily as the reverse. Both are refused here rather than at the insert,
    # once the turn is already doing work.
    # @rbs (operation: Symbol | String, key: String?) -> String
    def reminder_name(operation:, key:)
      operation_name = operation.to_s
      if operation_name.include?(REMINDER_KEY_SEPARATOR)
        raise ArgumentError,
          "reminder operation #{operation_name.inspect} must not contain #{REMINDER_KEY_SEPARATOR.inspect}"
      end
      return operation_name if key.nil?

      name = "#{operation_name}#{REMINDER_KEY_SEPARATOR}#{key}"
      if name.length > REMINDER_NAME_LIMIT
        raise ArgumentError,
          "reminder name #{name.length} characters exceeds the #{REMINDER_NAME_LIMIT} the database holds"
      end

      name
    end

    # @rbs (Reference, ?available_at: Time?, ?idempotency_key: String?) -> OperationDispatcher
    def send_to(reference, available_at: nil, idempotency_key: nil)
      actor_class = SolidObjects.registry.fetch(reference.actor_type)
      OperationDispatcher.new(
        actor_type: reference.actor_type,
        handlers: actor_class.definition.messages
      ) do |operation, arguments|
        stage_outbound_message(reference:, operation:, arguments:, available_at:, idempotency_key:)
        nil
      end
    end

    # @rbs (Symbol | String, Hash[String, untyped]) -> untyped
    def invoke(operation, arguments)
      handler = self.class.definition.messages[operation.to_sym] ||
        self.class.definition.queries[operation.to_sym]
      raise UnknownMessage, "unknown operation #{operation.inspect} for #{self.class.actor_type}" unless handler

      guard_application_writes(operation.to_s) do
        instance_exec(**keyword_arguments(arguments), &handler.block)
      end
    end

    # @rbs () -> Hash[String, untyped]
    def observable_values
      return {} if self.class.definition.observables.empty?

      read_projection("observables") do
        self.class.definition.observables.each_with_object({}) do |(name, handler), values|
          values[name.to_s] = Serialization.dump(instance_exec(&handler.block))
        end
      end
    end

    # @rbs (Symbol | String) -> untyped
    def observable_value(name)
      observable_name = name.to_sym
      handler = self.class.definition.observables[observable_name]
      raise UnknownMessage, "unknown observable #{name.inspect}" unless handler

      read_projection("observable.#{observable_name}") do
        Serialization.dump(instance_exec(&handler.block))
      end
    end

    # @rbs () -> void
    def activate
      guard_application_writes("on_activate") do
        self.class.definition.activation_hooks.each { |hook| instance_exec(&hook) }
      end
    end

    # @rbs () -> void
    def deactivate
      guard_application_writes("on_deactivate") do
        self.class.definition.deactivation_hooks.each { |hook| instance_exec(&hook) }
      end
    end

    # @rbs (reference: Reference, operation: Symbol | String, arguments: Hash[Symbol | String, untyped], ?available_at: Time?, idempotency_key: String?) -> OutboundMessageIntent
    def stage_outbound_message(reference:, operation:, arguments:, available_at: nil, idempotency_key: nil)
      OutboundMessageIntent.new(
        actor_type: reference.actor_type,
        actor_id: reference.actor_id,
        operation: operation.to_s,
        arguments: Serialization.dump(arguments),
        available_at:,
        idempotency_key:
      ).tap { |intent| outbound_message_intents << intent }
    end

    # @rbs () -> Array[EffectIntent]
    def drain_effect_intents
      effect_intents.shift(effect_intents.length)
    end

    # @rbs () -> Array[EffectRecoveryIntent]
    def drain_effect_recovery_intents
      effect_recovery_intents.shift(effect_recovery_intents.length)
    end

    # @rbs () -> Array[CommitActionIntent]
    def drain_commit_action_intents
      commit_action_intents.shift(commit_action_intents.length)
    end

    # @rbs () -> Array[ReminderIntent]
    def drain_reminder_intents
      reminder_intents.shift(reminder_intents.length)
    end

    # @rbs () -> Array[OutboundMessageIntent]
    def drain_outbound_message_intents
      outbound_message_intents.shift(outbound_message_intents.length)
    end

    # @rbs () -> void
    def discard_intents
      effect_intents.clear
      effect_recovery_intents.clear
      commit_action_intents.clear
      reminder_intents.clear
      outbound_message_intents.clear
      open_schedule_calls.clear
    end

    # @rbs () -> void
    def ensure_schedule_calls_have_operations!
      call = open_schedule_calls.first
      return unless call

      arguments = [ "at: #{call.at.inspect}", ("key: #{call.key.inspect}" if call.key) ].compact.join(", ")
      raise ScheduleWithoutOperation,
        "schedule(#{arguments}) has no operation after it, so it stores no reminder. " \
        "Call an operation on the result, for example schedule(at: time).expire"
    end

    # @rbs () -> Integer
    def intent_count
      effect_intents.length + effect_recovery_intents.length + commit_action_intents.length +
        reminder_intents.length + outbound_message_intents.length
    end

    # @rbs [Result] (String) { () -> Result } -> Result
    def read_projection(operation)
      state_before = state.to_h
      intents_before = intent_snapshot
      result = guard_application_writes(operation) { yield }
      unless state.to_h == state_before && intent_snapshot == intents_before
        raise QueryMutatedState, "projections must not mutate actor state or stage durable work"
      end

      result
    end

    private

    attr_reader :effect_intents,
      :effect_recovery_intents,
      :commit_action_intents,
      :reminder_intents,
      :outbound_message_intents,
      :open_schedule_calls

    # @rbs () -> Array[Array[Hash[Symbol, Object]]]
    def intent_snapshot
      [
        effect_intents,
        effect_recovery_intents,
        commit_action_intents,
        reminder_intents,
        outbound_message_intents,
        open_schedule_calls
      ].map do |intents|
        intents.map { |intent| intent.to_h.deep_dup }
      end
    end

    # @rbs (String) { () -> untyped } -> untyped
    def guard_application_writes(operation, &block)
      ApplicationWriteGuard.call(
        actor_type: self.class.actor_type,
        actor_id:,
        operation:,
        &block
      )
    end

    # @rbs (Hash[String, untyped]) -> Hash[Symbol, untyped]
    def keyword_arguments(arguments)
      arguments.each_with_object({}) { |(key, value), converted| converted[key.to_sym] = value }
    end

    # @rbs (Symbol | String?) -> void
    def validate_effect_callback!(operation)
      return unless operation
      return if self.class.definition.messages.key?(operation.to_sym)

      raise UnknownMessage, "unknown effect callback operation #{operation.inspect}"
    end

    # @rbs (timeout: Numeric?, operation: String | Symbol?) -> void
    def validate_recovery_timeout!(timeout:, operation:)
      return if timeout.nil?

      unless timeout.is_a?(Numeric) && timeout.real? && timeout.to_f.finite? && timeout.to_f.positive?
        raise ArgumentError, "recovery_timeout must be a positive finite duration in seconds"
      end
      raise ArgumentError, "recovery_timeout requires on_recovery" unless operation
    end
  end
end
