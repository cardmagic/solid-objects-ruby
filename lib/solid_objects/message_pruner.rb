# rbs_inline: enabled

module SolidObjects
  class MessagePruner
    # @rbs @now: Time
    # @rbs @batch_size: Integer

    # @rbs (?now: Time, ?batch_size: Integer) -> void
    def initialize(
      now: SolidObjects.database_adapter.database_now,
      batch_size: SolidObjects.configuration.prune_batch_size
    )
      @now = now
      @batch_size = batch_size
    end

    # @rbs () -> Integer
    def preview
      policy_relations.sum(&:count)
    end

    # @rbs () -> Integer
    def prune
      policy_relations.sum { |relation| prune_relation(relation) }.tap do |count|
        SolidObjects.instrument(:"messages.pruned", count:)
      end
    end

    private

    attr_reader :now, :batch_size

    # @rbs () -> Array[ActiveRecord::Relation[Message]]
    def policy_relations
      overrides = retention_overrides
      relations = overrides.map do |actor_type, retention|
        prunable.where(actor_type:, completed_at: ...retention_cutoff(retention))
      end
      default_relation = prunable.where(completed_at: ...retention_cutoff(default_retention))
      default_relation = default_relation.where.not(actor_type: overrides.keys) if overrides.any?
      relations << default_relation
    end

    # Messages with no live reference. Each guard is a correlated NOT EXISTS
    # rather than NOT IN: the planner can answer it with an index probe on the
    # referencing table's message_id, even when the guard filters on a
    # non-indexed column such as status, and a NULL in the referencing column
    # cannot make the whole predicate unknown.
    #
    # @rbs () -> ActiveRecord::Relation[Message]
    def prunable
      reference_guards.reduce(Message.all) do |messages, (references, column)|
        messages.where.not(
          references.where(references.arel_table[column].eq(Message.arel_table[:id])).select(1).arel.exists
        )
      end
    end

    # Rows that keep a message alive, and the column that points at it.
    #
    # @rbs () -> Array[[ActiveRecord::Relation[untyped], Symbol]]
    def reference_guards
      [
        [ ReadyMessage.all, :message_id ],
        [ ClaimedMessage.all, :message_id ],
        [ DeadLetter.all, :message_id ],
        [ DeadLetter.where.not(retried_message_id: nil), :retried_message_id ],
        [ Effect.where.not(status: "completed"), :message_id ],
        [ Broadcast.where.not(status: "delivered"), :message_id ]
      ]
    end

    # Pages by primary key so each batch resumes after the previous one instead
    # of re-walking rows that are still protected. A short page is the last one.
    #
    # @rbs (ActiveRecord::Relation[Message]) -> Integer
    def prune_relation(relation)
      deleted = 0
      last_id = 0

      loop do
        message_ids = relation.where(id: (last_id + 1)..).order(:id).limit(batch_size).pluck(:id)
        break if message_ids.empty?

        deleted += Message.where(id: message_ids).delete_all
        break if message_ids.size < batch_size

        last_id = message_ids.last
      end

      deleted
    end

    # @rbs () -> Numeric
    def default_retention
      SolidObjects.configuration.message_retention
    end

    # @rbs () -> Hash[String, Numeric]
    def retention_overrides
      SolidObjects.configuration.message_retention_by_actor_type
        .to_h { |actor_type, retention| [ actor_type.to_s, retention ] }
    end

    # @rbs (Numeric) -> Time
    def retention_cutoff(retention)
      now - retention
    end
  end
end
