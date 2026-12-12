# frozen_string_literal: true
# rbs_inline: enabled

require "database_test_helper"
require "agent_guide_test_helper"

class AgentGuideIdempotencyConflictTest < ActiveSupport::TestCase
  include AgentGuideTestHelper

  class CartActor < SolidObjects::Actor
    actor_type "agent-guide-idempotency-carts"

    attribute :items, default: -> { [] }

    # @rbs (product_id: String) -> void
    def add(product_id:)
      items << product_id
    end

    # @rbs (product_id: String) -> void
    def remove(product_id:)
      items.delete(product_id)
    end
  end

  # @rbs () -> String
  def conflict_row
    troubleshooting = File.read(AGENT_GUIDE)[/^## 10\. Troubleshooting\n(.*?)(?=^## )/m, 1] || flunk("docs/agents.md has no ## 10. Troubleshooting section")
    troubleshooting.lines.find { |line| line.start_with?("| `SolidObjects::IdempotencyConflict` |") } || flunk("docs/agents.md step 10 has no SolidObjects::IdempotencyConflict row")
  end

  test "the row names each difference that raises the error" do
    reference = CartActor.ref("alice")
    original = reference.async(idempotency_key: "cart-1").add(product_id: "shirt")

    assert_includes conflict_row, "a different operation, different arguments, or a different call form (`async` or `sync`)"
    assert_raises(SolidObjects::IdempotencyConflict) { reference.async(idempotency_key: "cart-1").remove(product_id: "shirt") }
    assert_raises(SolidObjects::IdempotencyConflict) { reference.async(idempotency_key: "cart-1").add(product_id: "pants") }
    assert_raises(SolidObjects::IdempotencyConflict) { reference.sync(idempotency_key: "cart-1").add(product_id: "shirt") }
    assert_equal [ original.id ], SolidObjects::Message.pluck(:id)
  end

  test "the row gives a retry form that returns the original message" do
    original = CartActor.ref("alice").async(idempotency_key: "cart-1").add(product_id: "shirt")
    retried = CartActor.ref("alice").async(idempotency_key: "cart-1").add(product_id: "shirt")

    assert_includes conflict_row, "To retry, repeat the same operation, arguments, and call form on the same actor"
    assert_equal original.id, retried.id
    assert_equal 1, SolidObjects::Message.count
  end

  test "the row gives a new key as the fix for a distinct request" do
    original = CartActor.ref("alice").async(idempotency_key: "cart-1").add(product_id: "shirt")
    distinct = CartActor.ref("alice").async(idempotency_key: "cart-2").add(product_id: "pants")

    assert_includes conflict_row, "For a distinct request, use a new `idempotency_key:`"
    assert_not_equal original.id, distinct.id
  end

  test "the row says that another actor does not raise the error and gets its own message" do
    original = CartActor.ref("alice").async(idempotency_key: "cart-1").add(product_id: "shirt")
    other = CartActor.ref("bob").async(idempotency_key: "cart-1").add(product_id: "shirt")

    assert_includes conflict_row, "Each actor has its own keys, so the same key on another actor adds a separate message and does not raise this error"
    assert_not_equal original.id, other.id
    assert_equal 2, SolidObjects::Message.count
  end
end
