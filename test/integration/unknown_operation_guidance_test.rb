# frozen_string_literal: true

require "database_test_helper"

class UnknownOperationGuidanceTest < ActiveSupport::TestCase
  class GuidanceCounterActor < SolidObjects::Actor
    actor_type "guidance-counter"

    attribute :count, default: 0

    def increment(by: 1)
      self.count += by
    end

    def reset
      self.count = 0
    end
  end

  class GuidancePingActor < SolidObjects::Actor
    actor_type "guidance-ping"

    def ping
      :pong
    end
  end

  class GuidanceAttributeActor < SolidObjects::Actor
    actor_type "guidance-attribute"

    attribute :value, default: 1
  end

  COUNTER_GUIDANCE = "available operations: increment, reset; available queries: count"

  test "a misspelled direct call raises UnknownMessage listing operations and queries" do
    error = assert_raises(SolidObjects::UnknownMessage) do
      GuidanceCounterActor.ref("guidance").incremnt
    end

    assert_equal "unknown message :incremnt for guidance-counter; #{COUNTER_GUIDANCE}", error.message
  end

  test "a misspelled keyword call raises the same guidance" do
    error = assert_raises(SolidObjects::UnknownMessage) do
      GuidanceCounterActor.ref("guidance").incremnt(by: 2)
    end

    assert_equal "unknown message :incremnt for guidance-counter; #{COUNTER_GUIDANCE}", error.message
  end

  test "respond_to? still returns false for an undeclared name" do
    assert_equal false, GuidanceCounterActor.ref("guidance").respond_to?(:incremnt)
  end

  test "async rejects an undeclared name with the operation list" do
    error = assert_raises(SolidObjects::UnknownMessage) do
      GuidanceCounterActor.ref("guidance").async.incremnt
    end

    assert_equal "unknown message :incremnt for guidance-counter; #{COUNTER_GUIDANCE}", error.message
  end

  test "sync rejects an undeclared name with the operation list" do
    error = assert_raises(SolidObjects::UnknownMessage) do
      GuidanceCounterActor.ref("guidance").sync.incremnt
    end

    assert_equal "unknown message :incremnt for guidance-counter; #{COUNTER_GUIDANCE}", error.message
  end

  test "async says when the undeclared name is a declared query" do
    error = assert_raises(SolidObjects::UnknownMessage) do
      GuidanceCounterActor.ref("guidance").async.count
    end

    assert_equal(
      "unknown message :count for guidance-counter: :count is a query; read it with reference.count or reference.sync.count",
      error.message
    )
  end

  test "declared operations and queries still dispatch" do
    reference = GuidanceCounterActor.ref("guidance")

    reference.increment(by: 2)
    assert_equal 2, reference.count
    assert_equal 2, reference.sync.count
    assert_kind_of SolidObjects::MessageReference, reference.async.reset
  end

  test "client.async lists operations and queries for an undeclared operation" do
    error = assert_raises(SolidObjects::UnknownMessage) do
      SolidObjects.client.async(
        reference: GuidanceCounterActor.ref("guidance"),
        operation: :incremnt,
        arguments: {}
      )
    end

    assert_equal "unknown operation :incremnt for guidance-counter; #{COUNTER_GUIDANCE}", error.message
  end

  test "client.sync lists operations and queries for an undeclared operation" do
    error = assert_raises(SolidObjects::UnknownMessage) do
      SolidObjects.client.sync(
        reference: GuidanceCounterActor.ref("guidance"),
        operation: :incremnt,
        arguments: {},
        timeout: 5
      )
    end

    assert_equal "unknown operation :incremnt for guidance-counter; #{COUNTER_GUIDANCE}", error.message
  end

  test "client.async says when the operation is a declared query" do
    error = assert_raises(SolidObjects::UnknownMessage) do
      SolidObjects.client.async(
        reference: GuidanceCounterActor.ref("guidance"),
        operation: :count,
        arguments: {}
      )
    end

    assert_equal(
      "unknown operation :count for guidance-counter: :count is a query; read it with reference.count or reference.sync.count",
      error.message
    )
  end

  test "an actor without queries says none" do
    error = assert_raises(SolidObjects::UnknownMessage) do
      GuidancePingActor.ref("guidance").async.nope
    end

    assert_equal "unknown message :nope for guidance-ping; available operations: ping; available queries: none", error.message
  end

  test "an actor without operations says none" do
    error = assert_raises(SolidObjects::UnknownMessage) do
      GuidanceAttributeActor.ref("guidance").async.nope
    end

    assert_equal "unknown message :nope for guidance-attribute; available operations: none; available queries: value", error.message
  end

  test "Ruby protocol names still raise NoMethodError" do
    reference = GuidanceCounterActor.ref("guidance")

    %i[to_ary to_a to_hash to_h to_str to_int to_io to_proc coerce each marshal_dump marshal_load _dump _load].each do |name|
      assert_raises(NoMethodError, "expected #{name} to keep raising NoMethodError") do
        reference.public_send(name)
      end
    end
  end
end
