# rbs_inline: enabled

module SolidObjects
  class OperationDispatcher
    # @rbs @actor_type: String
    # @rbs @handlers: Hash[Symbol, ActorDefinition::Handler]
    # @rbs @dispatch: Proc

    # @rbs (actor_type: String, handlers: Hash[Symbol, ActorDefinition::Handler]) { (Symbol, Hash[Symbol, untyped]) -> untyped } -> void
    def initialize(actor_type:, handlers:, &dispatch)
      @actor_type = actor_type
      @handlers = handlers.dup.freeze
      @dispatch = dispatch
    end

    # @rbs (Symbol, *untyped, **untyped) -> untyped
    def method_missing(name, *arguments, **keywords, &block)
      raise UnknownMessage, unknown_message_for(name) unless handlers.key?(name)
      if arguments.any? || block
        raise ArgumentError, "actor operations accept keyword arguments only"
      end

      dispatch.call(name, keywords)
    end

    # @rbs (Symbol, bool) -> bool
    def respond_to_missing?(name, include_private = false)
      handlers.key?(name) || super
    end

    private

    attr_reader :actor_type, :handlers, :dispatch

    RESERVED_REFERENCE_METHOD_NAMES = %i[actor_type actor_id async sync destroy snapshot].freeze
    RESERVED_OPERATION_NAMES = (
      public_instance_methods(true) +
      RESERVED_REFERENCE_METHOD_NAMES
    ).map(&:to_sym).uniq.freeze

    # Builds the UnknownMessage guidance for an operation name the actor does
    # not declare. The registry lookup can fail when an actor is unregistered
    # between building a dispatcher and sending through it; that rare case
    # keeps the bare message rather than masking the misspelling behind an
    # UnknownActorType.
    #
    # @rbs (Symbol) -> String
    def unknown_message_for(name)
      definition = SolidObjects.registry.fetch(actor_type).definition

      self.class.unknown_operation_message(
        prefix: "unknown message",
        name:,
        actor_type:,
        messages: definition.messages,
        queries: definition.queries
      )
    rescue UnknownActorType
      "unknown message #{name.inspect} for #{actor_type}"
    end

    class << self
      # @rbs (Symbol | String) -> void
      def validate_operation_name!(name)
        operation_name = name.to_sym
        return unless RESERVED_OPERATION_NAMES.include?(operation_name)

        raise InvalidActor, "#{operation_name.inspect} conflicts with actor dispatch"
      end

      # Builds the guidance every unknown-operation raise site shares, so one
      # misspelled or undeclared name reads the same on a reference, through
      # the async and sync dispatchers, and through SolidObjects.client. A
      # name the actor declares as a query gets the read-it-directly hint;
      # every other name gets the actor's sorted operations and queries.
      #
      # @rbs (prefix: String, name: Symbol | String, actor_type: String, messages: Hash[Symbol, ActorDefinition::Handler], queries: Hash[Symbol, ActorDefinition::Handler]) -> String
      def unknown_operation_message(prefix:, name:, actor_type:, messages:, queries:)
        operation = name.to_sym

        if queries.key?(operation)
          return "#{prefix} #{operation.inspect} for #{actor_type}: " \
            "#{operation.inspect} is a query; read it with reference.#{operation} or reference.sync.#{operation}"
        end

        operations = messages.keys.map(&:to_s).sort
        query_names = queries.keys.map(&:to_s).sort
        operation_list = operations.empty? ? "none" : operations.join(", ")
        query_list = query_names.empty? ? "none" : query_names.join(", ")

        "#{prefix} #{operation.inspect} for #{actor_type}; available operations: #{operation_list}; available queries: #{query_list}"
      end
    end
  end
end
