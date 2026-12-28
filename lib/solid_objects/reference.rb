# rbs_inline: enabled

module SolidObjects
  class Reference
    # @rbs @actor_type: String
    # @rbs @actor_id: String

    attr_reader :actor_type, :actor_id

    # Ruby and the standard library probe conversion and serialization names
    # on any object through method_missing. Those names keep raising
    # NoMethodError so implicit conversion and rescue paths keep working;
    # every other undeclared name gets UnknownMessage guidance instead.
    RUBY_PROBED_METHOD_NAMES = %i[
      to_ary to_a to_hash to_h to_str to_int to_io to_proc coerce
      each marshal_dump marshal_load _dump _load
    ].freeze

    # @rbs (actor_type: String, actor_id: String) -> void
    def initialize(actor_type:, actor_id:)
      raise InvalidActor, "actor ID cannot be empty" if actor_id.empty?

      @actor_type = actor_type
      @actor_id = actor_id
      freeze
    end

    # @rbs (?limit: Integer, ?authorization_context: untyped) -> actor_diagnostics
    def diagnostics(limit: 100, authorization_context: nil)
      Diagnostics.new(self).summary(limit:, authorization_context:)
    end

    # @rbs (?authorization_context: untyped) { (portable_event) -> void } -> Proc
    def observe(authorization_context: nil, &block)
      Diagnostics.new(self).observe(authorization_context:, &block)
    end

    # @rbs (String, ?authorization_context: untyped) { (portable_event) -> void } -> Proc
    def on(name, authorization_context: nil, &block)
      raise ArgumentError, "an actor observer requires a block" unless block

      observe(authorization_context:) do |event|
        block.call(event) if event.fetch("name") == "solid_objects.#{name}"
      end
    end

    # @rbs (?available_at: Time?, ?idempotency_key: String?, ?authorization_context: untyped) -> OperationDispatcher
    def async(available_at: nil, idempotency_key: nil, authorization_context: nil)
      OperationDispatcher.new(
        actor_type:,
        handlers: actor_definition.messages
      ) do |operation, arguments|
        if (actor = Context.current_actor)
          actor.stage_outbound_message(
            reference: self,
            operation:,
            arguments:,
            available_at:,
            idempotency_key:
          )
          next
        end

        SolidObjects.client.async(
          reference: self,
          operation:,
          arguments:,
          available_at:,
          idempotency_key:,
          authorization_context:
        )
      end
    end

    # @rbs (?timeout: Numeric, ?idempotency_key: String?, ?authorization_context: untyped) -> OperationDispatcher
    def sync(timeout: 5.seconds, idempotency_key: nil, authorization_context: nil)
      raise ActorCallCycle, "actors cannot synchronously wait for another actor" if Context.current_actor

      OperationDispatcher.new(
        actor_type:,
        handlers: actor_definition.messages.merge(actor_definition.queries)
      ) do |operation, arguments|
        invoke_synchronously(
          operation,
          arguments,
          timeout:,
          idempotency_key:,
          authorization_context:
        )
      end
    end

    # @rbs (?authorization_context: untyped) -> bool
    def destroy(authorization_context: nil)
      SolidObjects.client.destroy(self, authorization_context:)
    end

    # @rbs (idempotency_key: String, ?authorization_context: untyped) -> MessageReference?
    def find_by(idempotency_key:, authorization_context: nil)
      SolidObjects.client.find_by(reference: self, idempotency_key:, authorization_context:)
    end

    # @rbs (?authorization_context: untyped) -> StateSnapshot
    def snapshot(authorization_context: nil)
      SolidObjects.client.snapshot(self, authorization_context:)
    end

    # @rbs (Symbol, *untyped, **untyped) -> untyped
    def method_missing(name, *arguments, **keywords)
      return super if arguments.any? || block_given?
      if actor_message?(name) || actor_query?(name)
        return invoke_synchronously(
          name,
          keywords,
          timeout: 5.seconds,
          idempotency_key: nil,
          authorization_context: nil
        )
      end

      return super if RUBY_PROBED_METHOD_NAMES.include?(name)

      definition = actor_definition
      raise UnknownMessage, OperationDispatcher.unknown_operation_message(
        prefix: "unknown message",
        name:,
        actor_type:,
        messages: definition.messages,
        queries: definition.queries
      )
    end

    # @rbs (Symbol, bool) -> bool
    def respond_to_missing?(name, include_private = false)
      actor_message?(name) || actor_query?(name) || super
    end

    # @rbs () -> String
    def to_s
      "#{actor_type}(#{actor_id.inspect})"
    end

    private

    # @rbs (Symbol | String, Hash[Symbol, untyped], timeout: Numeric, idempotency_key: String?, authorization_context: untyped) -> untyped
    def invoke_synchronously(operation, arguments, timeout:, idempotency_key:, authorization_context:)
      raise ActorCallCycle, "actors cannot synchronously wait for another actor" if Context.current_actor

      SolidObjects.client.sync(
        reference: self,
        operation:,
        arguments:,
        timeout:,
        idempotency_key:,
        authorization_context:
      )
    end

    # @rbs (Symbol | String) -> bool
    def actor_message?(name)
      actor_definition.messages.key?(name.to_sym)
    end

    # @rbs (Symbol | String) -> bool
    def actor_query?(name)
      actor_definition.queries.key?(name.to_sym)
    end

    # @rbs () -> ActorDefinition
    def actor_definition
      SolidObjects.registry.fetch(actor_type).definition
    end
  end
end
