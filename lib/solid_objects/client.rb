# rbs_inline: enabled

require "solid_objects/mailbox"
require "solid_objects/synchronous_invocation"

module SolidObjects
  class Client
    # @rbs @mailbox: Mailbox

    # @rbs (?mailbox: Mailbox) -> void
    def initialize(mailbox: Mailbox.new)
      @mailbox = mailbox
    end

    # @rbs (reference: Reference, operation: Symbol | String, arguments: Hash[Symbol | String, untyped], ?available_at: Time?, ?idempotency_key: String?, ?authorization_context: untyped) -> MessageReference
    def async(reference:, operation:, arguments:, available_at: nil, idempotency_key: nil, authorization_context: nil)
      actor_class = SolidObjects.registry.fetch(reference.actor_type)
      operation_symbol = operation.to_sym
      definition = actor_class.definition
      unless definition.messages.key?(operation_symbol)
        raise UnknownMessage, OperationDispatcher.unknown_operation_message(
          prefix: "unknown operation",
          name: operation_symbol,
          actor_type: reference.actor_type,
          messages: definition.messages,
          queries: definition.queries
        )
      end

      authorize!(
        hook: SolidObjects.configuration.authorize_message,
        callback: "authorize_message",
        reference:,
        operation:,
        arguments:,
        authorization_context:
      )
      mailbox.enqueue(
        reference:,
        operation:,
        arguments:,
        delivery_mode: "async",
        available_at:,
        idempotency_key:
      )
    end

    # @rbs (reference: Reference, operation: Symbol | String, arguments: Hash[Symbol | String, untyped], timeout: Numeric, ?idempotency_key: String?, ?authorization_context: untyped) -> untyped
    def sync(reference:, operation:, arguments:, timeout:, idempotency_key: nil, authorization_context: nil)
      actor_class = SolidObjects.registry.fetch(reference.actor_type)
      operation_symbol = operation.to_sym
      definition = actor_class.definition
      query = definition.queries.key?(operation_symbol)
      actor_message = definition.messages.key?(operation_symbol)
      unless query || actor_message
        raise UnknownMessage, OperationDispatcher.unknown_operation_message(
          prefix: "unknown operation",
          name: operation_symbol,
          actor_type: reference.actor_type,
          messages: definition.messages,
          queries: definition.queries
        )
      end

      authorize!(
        hook: query ? SolidObjects.configuration.authorize_query : SolidObjects.configuration.authorize_message,
        callback: query ? "authorize_query" : "authorize_message",
        reference:,
        operation:,
        arguments:,
        authorization_context:
      )
      reject_sync_inside_transaction!(reference, operation)
      validate_timeout!(timeout)
      SyncDeadline.with(timeout:) do
        message_reference = enqueue_sync(
          reference:,
          operation:,
          arguments:,
          idempotency_key:,
          timeout:
        )
        SynchronousInvocation.new.call(message_reference, timeout:)
      end
    end

    # @rbs (MessageReference, timeout: Numeric, ?authorization_context: untyped) -> untyped
    def wait(message_reference, timeout:, authorization_context: nil)
      validate_timeout!(timeout)
      SyncDeadline.with(timeout:) do
        message = SolidObjects.database_adapter.with_lock_retry do
          Message.find(message_reference.id)
        end
        validate_message_reference!(message_reference, message)
        reference = Reference.new(
          actor_type: message.actor_type,
          actor_id: message.actor_id
        )
        actor_class = SolidObjects.registry.fetch(reference.actor_type)
        definition = actor_class.definition
        query = definition.queries.key?(message.operation.to_sym)
        actor_message = definition.messages.key?(message.operation.to_sym)
        unless query || actor_message
          raise UnknownMessage, OperationDispatcher.unknown_operation_message(
            prefix: "unknown operation",
            name: message.operation,
            actor_type: reference.actor_type,
            messages: definition.messages,
            queries: definition.queries
          )
        end
        authorize!(
          hook: query ? SolidObjects.configuration.authorize_query : SolidObjects.configuration.authorize_message,
          callback: query ? "authorize_query" : "authorize_message",
          reference:,
          operation: message.operation,
          arguments: message.arguments,
          authorization_context:
        )
        reject_sync_inside_transaction!(reference, message.operation)
        SynchronousInvocation.new.call(message_reference, timeout:)
      end
    rescue DatabaseDeadlineExceeded
      raise SyncDiagnostics.new.database_contention_for(message_reference, timeout:)
    end

    # @rbs (MessageReference, ?authorization_context: untyped) -> Message
    def read_message(message_reference, authorization_context: nil)
      Message.uncached do
        message = Message.includes(:ready_message, :claimed_message, :dead_letter).find(message_reference.id)
        validate_message_reference!(message_reference, message)
        raise Unauthorized, "message result is not authorized" unless authorized_to_read?(message, authorization_context:)

        message
      end
    rescue ActiveRecord::RecordNotFound, ActorDestroyed
      raise Unauthorized, "message result is not authorized"
    end

    # @rbs (?reference: Reference?, ?request_id: String?, ?idempotency_key: String?, ?authorization_context: untyped) -> MessageReference?
    def find_by(reference: nil, request_id: nil, idempotency_key: nil, authorization_context: nil)
      unless [ request_id, idempotency_key ].compact.one?
        raise ArgumentError, "find_by expects exactly one of request_id: or idempotency_key:"
      end
      if idempotency_key && reference.nil?
        raise ArgumentError, "find_by with idempotency_key: requires reference:"
      end

      if request_id
        return readable_message(
          Message.uncached { Message.find_by(request_id:) },
          authorization_context:
        )
      end

      instance = Instance.find_by(
        actor_type: reference.actor_type,
        actor_id: reference.actor_id
      )
      return nil unless instance

      message = Message.uncached { Message.find_by(instance_id: instance.id, idempotency_key:) }
      return readable_message(message, authorization_context:) if message

      remembered = Array(instance.completed_idempotency_keys)
        .find { |entry| entry["key"] == idempotency_key }
      return nil unless remembered && remembered["arguments"].is_a?(Hash)
      return nil unless authorized_to_invoke?(
        actor_type: reference.actor_type,
        actor_id: reference.actor_id,
        operation: remembered["operation"],
        arguments: remembered["arguments"],
        authorization_context:
      )

      raise MessagePruned, idempotency_key
    end

    # @rbs (Reference, ?authorization_context: untyped) -> StateSnapshot
    def snapshot(reference, authorization_context: nil)
      SolidObjects.registry.fetch(reference.actor_type)
      authorize!(
        hook: SolidObjects.configuration.authorize_query,
        callback: "authorize_query",
        reference:,
        operation: "__snapshot__",
        arguments: {},
        authorization_context:
      )
      StateSnapshot.new(reference)
    end

    # @rbs (Reference, ?authorization_context: untyped) -> bool
    def destroy(reference, authorization_context: nil)
      raise ActorCallCycle, "actors cannot synchronously destroy another actor" if Context.current_actor

      SolidObjects.registry.fetch(reference.actor_type)
      authorize_destroy!(reference, authorization_context:)
      instance_id = SolidObjects.database_adapter.transaction do
        instance = Instance.lock.find_by(
          actor_type: reference.actor_type,
          actor_id: reference.actor_id
        )
        next unless instance

        instance_id = instance.id
        instance.delete
        instance_id
      end
      return false unless instance_id

      SolidObjects.instrument(
        :"actor.destroyed",
        instance_id:,
        actor_type: reference.actor_type,
        actor_id: reference.actor_id
      )
      SolidObjects.wake_up.signal
      true
    end

    private

    attr_reader :mailbox

    # @rbs (reference: Reference, operation: Symbol | String, arguments: Hash[Symbol | String, untyped], idempotency_key: String?, timeout: Numeric) -> MessageReference
    def enqueue_sync(reference:, operation:, arguments:, idempotency_key:, timeout:)
      mailbox.enqueue(
        reference:,
        operation:,
        arguments:,
        delivery_mode: "sync",
        idempotency_key:
      )
    rescue DatabaseDeadlineExceeded
      SolidObjects.instrument(
        :"sync.enqueue_timeout",
        actor_type: reference.actor_type,
        actor_id: reference.actor_id,
        operation: operation.to_s,
        timeout_milliseconds: (timeout * 1000).round
      )
      raise SyncEnqueueTimeout.new(
        timeout:,
        actor_type: reference.actor_type,
        actor_id: reference.actor_id,
        operation: operation.to_s
      )
    end

    # @rbs (Message?, authorization_context: untyped) -> MessageReference?
    def readable_message(message, authorization_context:)
      return nil unless message
      return nil unless authorized_to_read?(message, authorization_context:)

      MessageReference.from_message(message)
    end

    # @rbs (Message, authorization_context: untyped) -> bool
    def authorized_to_read?(message, authorization_context:)
      authorized_to_invoke?(
        actor_type: message.actor_type,
        actor_id: message.actor_id,
        operation: message.operation,
        arguments: message.arguments,
        authorization_context:
      )
    end

    # @rbs (actor_type: String, actor_id: String, operation: String, arguments: Hash[String, untyped], authorization_context: untyped) -> bool
    def authorized_to_invoke?(actor_type:, actor_id:, operation:, arguments:, authorization_context:)
      actor_class = SolidObjects.registry.fetch(actor_type)
      operation_symbol = operation.to_sym
      query = actor_class.definition.queries.key?(operation_symbol)
      return false unless query || actor_class.definition.messages.key?(operation_symbol)

      hook = if query
        SolidObjects.configuration.authorize_query
      else
        SolidObjects.configuration.authorize_message
      end
      hook.call(
        actor_type:,
        actor_id:,
        operation: operation.to_s,
        arguments:,
        authorization_context:
      )
    rescue UnknownActorType
      false
    end

    # @rbs (MessageReference, Message) -> void
    def validate_message_reference!(message_reference, message)
      valid = message_reference.request_id == message.request_id &&
        message_reference.actor_type == message.actor_type &&
        message_reference.actor_id == message.actor_id &&
        message_reference.sequence == message.sequence
      return if valid

      raise ActorDestroyed, "message reference no longer identifies this invocation"
    end

    # @rbs (Reference, Symbol | String) -> void
    def reject_sync_inside_transaction!(reference, operation)
      return unless SolidObjects::Record.connection.transaction_open?

      SolidObjects.instrument(
        :"sync.transaction_rejected",
        actor_type: reference.actor_type,
        actor_id: reference.actor_id,
        operation: operation.to_s
      )
      raise SyncInsideTransaction.new(
        actor_type: reference.actor_type,
        actor_id: reference.actor_id,
        operation: operation.to_s
      )
    end

    # The sync deadline is built from timeout.to_f, so validate that
    # projection: Float::NAN reads as already expired and blows up the
    # enqueue rescue's (timeout * 1000).round with FloatDomainError,
    # Float::INFINITY never expires and can hang a synchronous call forever,
    # a negative timeout reports a timeout instead of rejecting the argument,
    # and integers too large for Float convert to Infinity. Require a real,
    # finite, non-negative number of seconds, matching the JS
    # timeoutMilliseconds validation.
    # @rbs (untyped) -> void
    def validate_timeout!(timeout)
      seconds = timeout.to_f if timeout.is_a?(Numeric) && timeout.real?

      return if seconds.is_a?(Float) && seconds.finite? && seconds >= 0

      raise ArgumentError, "timeout must be a non-negative finite number of seconds"
    end

    # @rbs (hook: Proc, callback: String, reference: Reference, operation: Symbol | String, arguments: Hash[Symbol | String, untyped], authorization_context: untyped) -> void
    def authorize!(hook:, callback:, reference:, operation:, arguments:, authorization_context:)
      authorized = hook.call(
        actor_type: reference.actor_type,
        actor_id: reference.actor_id,
        operation: operation.to_s,
        arguments:,
        authorization_context:
      )
      return if authorized

      raise Unauthorized, "actor invocation is not authorized: #{callback} denied the call; authorization denies by default, so set configuration.#{callback} in SolidObjects.configure"
    end

    # @rbs (Reference, authorization_context: untyped) -> void
    def authorize_destroy!(reference, authorization_context:)
      authorized = SolidObjects.configuration.authorize_destroy.call(
        actor_type: reference.actor_type,
        actor_id: reference.actor_id,
        authorization_context:
      )
      return if authorized

      raise Unauthorized, "actor destruction is not authorized: authorize_destroy denied the call; authorization denies by default, so set configuration.authorize_destroy in SolidObjects.configure"
    end
  end
end
