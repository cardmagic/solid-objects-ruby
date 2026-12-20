# frozen_string_literal: true

require "database_test_helper"

class SyncTimeoutValidationTest < ActiveSupport::TestCase
  class TimeoutActor < SolidObjects::Actor
    actor_type "sync-timeout-validation"

    attribute :value, default: 0

    def increment(amount: 1)
      self.value += amount
    end
  end

  TIMEOUT_ERROR_MESSAGE = /timeout must be a non-negative finite number of seconds/

  test "sync rejects a NaN timeout and enqueues nothing" do
    error = assert_raises(ArgumentError) do
      TimeoutActor.ref("nan").sync(timeout: Float::NAN).increment
    end

    assert_match TIMEOUT_ERROR_MESSAGE, error.message
    assert_empty SolidObjects::Message.where(actor_type: "sync-timeout-validation", actor_id: "nan")
  end

  test "sync rejects an infinite timeout and enqueues nothing" do
    error = assert_raises(ArgumentError) do
      TimeoutActor.ref("infinite").sync(timeout: Float::INFINITY).increment
    end

    assert_match TIMEOUT_ERROR_MESSAGE, error.message
    assert_empty SolidObjects::Message.where(actor_type: "sync-timeout-validation", actor_id: "infinite")
  end

  test "sync rejects a negative timeout and enqueues nothing" do
    error = assert_raises(ArgumentError) do
      TimeoutActor.ref("negative").sync(timeout: -1).increment
    end

    assert_match TIMEOUT_ERROR_MESSAGE, error.message
    assert_empty SolidObjects::Message.where(actor_type: "sync-timeout-validation", actor_id: "negative")
  end

  test "sync rejects a non-numeric timeout and enqueues nothing" do
    error = assert_raises(ArgumentError) do
      TimeoutActor.ref("string").sync(timeout: "5").increment
    end

    assert_match TIMEOUT_ERROR_MESSAGE, error.message
    assert_empty SolidObjects::Message.where(actor_type: "sync-timeout-validation", actor_id: "string")
  end

  test "wait rejects a NaN timeout" do
    message_reference = SolidObjects.client.async(
      reference: TimeoutActor.ref("wait-nan"),
      operation: :increment,
      arguments: { amount: 1 }
    )

    error = assert_raises(ArgumentError) { message_reference.wait(timeout: Float::NAN) }

    assert_match TIMEOUT_ERROR_MESSAGE, error.message
  end

  test "wait rejects an infinite timeout" do
    message_reference = SolidObjects.client.async(
      reference: TimeoutActor.ref("wait-infinite"),
      operation: :increment,
      arguments: { amount: 1 }
    )

    error = assert_raises(ArgumentError) { message_reference.wait(timeout: Float::INFINITY) }

    assert_match TIMEOUT_ERROR_MESSAGE, error.message
  end

  test "wait rejects a negative timeout" do
    message_reference = SolidObjects.client.async(
      reference: TimeoutActor.ref("wait-negative"),
      operation: :increment,
      arguments: { amount: 1 }
    )

    error = assert_raises(ArgumentError) { message_reference.wait(timeout: -1) }

    assert_match TIMEOUT_ERROR_MESSAGE, error.message
  end

  test "sync keeps the default, duration, and zero timeouts" do
    assert_equal 2, TimeoutActor.ref("default").sync.increment(amount: 2)
    assert_equal 3, TimeoutActor.ref("duration").sync(timeout: 5.seconds).increment(amount: 3)

    # Zero stays a valid argument: the deadline expires immediately, exactly
    # as it did before validation existed.
    assert_raises(SolidObjects::SyncEnqueueTimeout) do
      TimeoutActor.ref("zero").sync(timeout: 0).increment(amount: 4)
    end
  end

  test "wait still completes with a valid timeout" do
    message_reference = SolidObjects.client.async(
      reference: TimeoutActor.ref("wait-ok"),
      operation: :increment,
      arguments: { amount: 4 }
    )

    assert_equal 4, message_reference.wait(timeout: 2.0)
  end
end
