# rbs_inline: enabled

module SolidObjects
  class InstancePruner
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
      expired_relations.sum { |relation| without_pending_work(relation).count }
    end

    # @rbs () -> Integer
    def prune
      expired_relations.sum { |relation| prune_relation(relation) }.tap do |count|
        SolidObjects.instrument(:"instances.pruned", count:)
      end
    end

    private

    attr_reader :now, :batch_size

    # @rbs () -> Array[ActiveRecord::Relation[Instance]]
    def expired_relations
      SolidObjects.configuration.instance_retention_by_actor_type.map do |actor_type, retention|
        cutoff = now - retention
        Instance
          .where(activation_owner_id: nil, paused_at: nil)
          .where(actor_type: actor_type.to_s)
          .where("last_used_at < ? OR (last_used_at IS NULL AND created_at < ?)", cutoff, cutoff)
      end
    end

    # @rbs (ActiveRecord::Relation[Instance]) -> ActiveRecord::Relation[Instance]
    def without_pending_work(relation)
      pending_work.reduce(relation) do |candidates, work|
        candidates.where.not(id: work.select(:instance_id))
      end
    end

    # @rbs (Integer) -> bool
    def pending_work?(instance_id)
      pending_work.any? { |work| work.where(instance_id:).exists? }
    end

    # @rbs () -> Array[ActiveRecord::Relation[ReadyMessage | ClaimedMessage | Reminder | Effect | Broadcast | DeadLetter]]
    def pending_work
      [
        ReadyMessage.all,
        ClaimedMessage.all,
        Reminder.where(status: "scheduled"),
        Effect.where.not(status: "completed"),
        Broadcast.where.not(status: "delivered"),
        DeadLetter.all
      ]
    end

    # @rbs (ActiveRecord::Relation[Instance]) -> Integer
    def prune_relation(relation)
      deleted = 0
      candidates = without_pending_work(relation)

      loop do
        instance_ids = candidates.limit(batch_size).pluck(:id)
        break if instance_ids.empty?

        instance_ids.each do |instance_id|
          deleted += prune_instance(instance_id, relation)
        end
      end

      deleted
    end

    # @rbs (Integer, ActiveRecord::Relation[Instance]) -> Integer
    def prune_instance(instance_id, relation)
      expired_actor = SolidObjects.database_adapter.transaction do
        instance = Instance.lock.find_by(id: instance_id)
        next unless instance
        next unless relation.where(id: instance_id).exists?
        next if pending_work?(instance_id)

        identity = {
          instance_id:,
          actor_type: instance.actor_type,
          actor_id: instance.actor_id
        }
        instance.delete
        identity
      end
      return 0 unless expired_actor

      SolidObjects.instrument(:"actor.expired", **expired_actor)
      1
    end
  end
end
