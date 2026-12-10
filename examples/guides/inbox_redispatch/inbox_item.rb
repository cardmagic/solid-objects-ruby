# rbs_inline: enabled

class InboxItem < ApplicationRecord
  OPERATIONS = { [ "CustomerBalance", "record_payment" ] => CustomerBalance }.freeze

  scope :pending, -> { where(dispatched_at: nil) }

  def self.store_and_dispatch!(actor_type:, actor_id:, operation:, arguments:, authorization_context:)
    item = create!(actor_type:, actor_id:, operation:, arguments:)
    item.dispatch(authorization_context:)
    item
  end

  def self.redispatch_pending(authorization_context:, batch_size: 100)
    pending.find_each(batch_size:) { |item| item.dispatch(authorization_context:) }
  end

  def dispatch(authorization_context:)
    OPERATIONS.fetch([ actor_type, operation ]).ref(actor_id)
      .async(idempotency_key: "inbox:#{id}", authorization_context:)
      .public_send(operation, **arguments.symbolize_keys)
    update!(dispatched_at: Time.current)
  end
end
