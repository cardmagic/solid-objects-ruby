# frozen_string_literal: true

require_relative "guide_test_helper"
require_relative "../../examples/guides/inbox_redispatch/customer_balance"
require_relative "../../examples/guides/inbox_redispatch/inbox_item"

module InboxItemFaults
  class ProcessStopped < StandardError; end

  class << self
    attr_accessor :stop_point, :before_dispatch

    def reset
      self.stop_point = nil
      self.before_dispatch = nil
    end
  end

  def dispatch(...)
    raise ProcessStopped, "the process stopped after the store" if InboxItemFaults.stop_point == :after_store

    InboxItemFaults.before_dispatch&.call
    super
  end

  def update!(attributes)
    if InboxItemFaults.stop_point == :after_dispatch && attributes.key?(:dispatched_at)
      raise ProcessStopped, "the process stopped after the dispatch"
    end

    super
  end
end

InboxItem.prepend(InboxItemFaults)

class InboxRedispatchGuideTest < ActiveSupport::TestCase
  include SolidObjects::TestHelper
  include GuideTestSupport

  INBOX_DISPATCHER = Data.define(:name).new(name: "inbox-dispatcher")

  setup do
    GuideSchema.reset
    InboxItemFaults.reset
    CustomerBalance.ensure_registered!
    SolidObjects.configuration.authorize_message = lambda do |actor_type:, operation:, authorization_context:, **|
      authorization_context == INBOX_DISPATCHER && actor_type == "CustomerBalance" && operation.to_s == "record_payment"
    end
  end

  teardown do
    InboxItemFaults.reset
  end

  test "a crash after the store leaves pending rows that the loop dispatches once each" do
    InboxItemFaults.stop_point = :after_store
    items = [ [ "customer-1", "payment-1", 1_500 ], [ "customer-2", "payment-2", 2_500 ] ].map do |actor_id, payment_id, amount_cents|
      assert_raises(InboxItemFaults::ProcessStopped) { store_payment(actor_id:, payment_id:, amount_cents:) }
      InboxItem.find_by!(actor_id:)
    end
    InboxItemFaults.stop_point = nil

    assert_equal 2, InboxItem.pending.count
    assert_equal 0, SolidObjects::Message.count

    InboxItem.redispatch_pending(authorization_context: INBOX_DISPATCHER)

    assert_equal 2, SolidObjects::Message.count
    items.each do |item|
      messages = SolidObjects::Message.where(idempotency_key: "inbox:#{item.id}").to_a
      assert_equal 1, messages.length
      assert_equal [ "CustomerBalance", item.actor_id, "record_payment", item.arguments ],
        [ messages.first.actor_type, messages.first.actor_id, messages.first.operation, messages.first.arguments ]
      assert_not_nil item.reload.dispatched_at
    end
    assert_equal 0, InboxItem.pending.count
  end

  test "a crash after the dispatch and before the mark applies the item once" do
    InboxItemFaults.stop_point = :after_dispatch
    assert_raises(InboxItemFaults::ProcessStopped) { store_payment(actor_id: "customer-3", payment_id: "payment-3", amount_cents: 700) }
    InboxItemFaults.stop_point = nil
    item = InboxItem.sole
    assert_nil item.dispatched_at
    drain_solid_objects(roles: [ :actors ])

    InboxItem.redispatch_pending(authorization_context: INBOX_DISPATCHER)
    drain_solid_objects(roles: [ :actors ])

    balance = CustomerBalance.ref("customer-3").snapshot
    assert_equal [ 700, 1, "payment-3" ], [ balance.balance_cents, balance.payment_count, balance.last_payment_id ]
    assert_equal 1, SolidObjects::Message.where(actor_id: "customer-3").count
    assert_equal 1, SolidObjects::Message.where(idempotency_key: "inbox:#{item.id}").count
    assert_not_nil item.reload.dispatched_at
  end

  test "the loop run twice, and again after the marks are lost, adds no second message" do
    items = 3.times.map { |index| store_row(actor_id: "customer-#{index}", payment_id: "payment-#{index}", amount_cents: 100) }

    2.times { InboxItem.redispatch_pending(authorization_context: INBOX_DISPATCHER, batch_size: 2) }
    InboxItem.update_all(dispatched_at: nil)
    InboxItem.redispatch_pending(authorization_context: INBOX_DISPATCHER, batch_size: 2)
    drain_solid_objects(roles: [ :actors ])

    assert_equal [ 1, 1, 1 ], items.map { |item| CustomerBalance.ref(item.actor_id).snapshot.payment_count }
    assert_equal 3, SolidObjects::Message.count
    items.each do |item|
      assert_equal 1, SolidObjects::Message.where(idempotency_key: "inbox:#{item.id}").count
    end
    assert_equal 0, InboxItem.pending.count
  end

  test "two loops that dispatch the same rows at the same time add no second message" do
    items = 4.times.map { |index| store_row(actor_id: "customer-#{index % 2}", payment_id: "payment-#{index}", amount_cents: 100) }
    lockstep = Concurrent::CyclicBarrier.new(2)
    InboxItemFaults.before_dispatch = -> { lockstep.wait(10) || raise("the other loop did not reach the same row") }

    concurrently(2) { InboxItem.redispatch_pending(authorization_context: INBOX_DISPATCHER) }
    InboxItemFaults.before_dispatch = nil
    drain_solid_objects(roles: [ :actors ])

    assert_equal [ 2, 2 ], [ "customer-0", "customer-1" ].map { |actor_id| CustomerBalance.ref(actor_id).snapshot.payment_count }
    assert_equal 4, SolidObjects::Message.count
    items.each do |item|
      assert_equal 1, SolidObjects::Message.where(idempotency_key: "inbox:#{item.id}").count
    end
    assert_equal 0, InboxItem.pending.count
  end

  test "a row still pending after message retention gets a second message" do
    InboxItemFaults.stop_point = :after_dispatch
    assert_raises(InboxItemFaults::ProcessStopped) { store_payment(actor_id: "customer-late", payment_id: "payment-late", amount_cents: 900) }
    InboxItemFaults.stop_point = nil
    item = InboxItem.sole
    drain_solid_objects(roles: [ :actors ])
    pruned = SolidObjects::MessagePruner.new(now: (SolidObjects.configuration.message_retention + 1.day).from_now).prune
    assert_equal 1, pruned
    balance = CustomerBalance.ref("customer-late")
    assert_raises(SolidObjects::MessagePruned) { balance.find_by(idempotency_key: "inbox:#{item.id}", authorization_context: INBOX_DISPATCHER) }

    InboxItem.redispatch_pending(authorization_context: INBOX_DISPATCHER)
    drain_solid_objects(roles: [ :actors ])

    assert_equal 2, balance.snapshot.payment_count
    assert_equal 1_800, balance.snapshot.balance_cents
  end

  test "a row that names an operation outside the list is not dispatched" do
    item = InboxItem.create!(actor_type: "CustomerBalance", actor_id: "customer-4", operation: "destroy", arguments: {})

    assert_raises(KeyError) { InboxItem.redispatch_pending(authorization_context: INBOX_DISPATCHER) }

    assert_equal 0, SolidObjects::Message.count
    assert_nil item.reload.dispatched_at
  end

  private

  def store_payment(actor_id:, payment_id:, amount_cents:)
    InboxItem.store_and_dispatch!(
      actor_type: "CustomerBalance",
      actor_id:,
      operation: "record_payment",
      arguments: { "payment_id" => payment_id, "amount_cents" => amount_cents },
      authorization_context: INBOX_DISPATCHER
    )
  end

  def store_row(actor_id:, payment_id:, amount_cents:)
    InboxItem.create!(
      actor_type: "CustomerBalance",
      actor_id:,
      operation: "record_payment",
      arguments: { "payment_id" => payment_id, "amount_cents" => amount_cents }
    )
  end
end
