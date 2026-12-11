# frozen_string_literal: true

require_relative "guide_test_helper"
require_relative "../../examples/agents/purchase_order"
require_relative "../../examples/agents/stock_item"

class ActorMessagesGuideTest < ActiveSupport::TestCase
  include SolidObjects::TestHelper

  class WaitingPurchaseOrder < SolidObjects::Actor
    actor_type "agent-guide-waiting-purchase-order"

    def place(items:)
      items.each do |sku, quantity|
        StockItem.ref(sku).reserve(order_id: actor_id, quantity:)
      end
    end
  end

  setup do
    PurchaseOrder.ensure_registered!
    StockItem.ensure_registered!
    WaitingPurchaseOrder.ensure_registered!
  end

  test "each stock item receives its reservation after the order turn commits" do
    PurchaseOrder.ref("order-1").place(items: { "shirt" => 2, "hat" => 1 })

    assert_equal 0, StockItem.ref("shirt").reserved
    drain_solid_objects(roles: [ :effects, :actors ])

    assert_equal 2, StockItem.ref("shirt").reserved
    assert_equal 1, StockItem.ref("hat").reserved
  end

  test "an order turn that rolls back sends no reservation" do
    error = assert_raises(SolidObjects::Rejected) do
      PurchaseOrder.ref("order-2").place(items: { "shirt" => 2, "hat" => 0 })
    end
    drain_solid_objects(roles: [ :effects, :actors ])

    assert_equal "invalid_quantity", error.code
    assert_equal 0, StockItem.ref("shirt").reserved
  end

  test "a synchronous call from actor code to another actor fails with ActorCallCycle" do
    SolidObjects.configuration.max_attempts = 1

    error = assert_raises(SolidObjects::MessageFailed) do
      WaitingPurchaseOrder.ref("order-3").place(items: { "shirt" => 2 })
    end
    drain_solid_objects(roles: [ :effects, :actors ])

    assert_equal "SolidObjects::ActorCallCycle", error.details.fetch("class")
    assert_equal "actors cannot synchronously wait for another actor", error.details.fetch("message")
    assert_equal 0, StockItem.ref("shirt").reserved
  end
end
