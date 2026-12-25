# frozen_string_literal: true

require "database_test_helper"

class ActorDiagnosticsBreakdownTest < ActiveSupport::TestCase
  class BreakdownActor < SolidObjects::Actor
    actor_type "diagnostics-breakdown"
    attribute :count, default: 0

    def increment
      self.count += 1
    end
  end

  setup do
    SolidObjects.configuration.authorize_administration = ->(**) { true }
  end

  test "claimed reports only claimed messages and their oldest age" do
    reference = BreakdownActor.ref("claimed-only")
    message = enqueue_message(reference)
    claim_message!(message, claimed_at: 5.minutes.ago)

    summary = reference.diagnostics

    claimed = summary.fetch("claimed")
    assert_equal 1, claimed.fetch("sampled")
    assert_equal false, claimed.fetch("truncated")
    # The database clock floors to whole seconds, so allow a small delta.
    assert_in_delta 300_000, claimed.fetch("oldestAgeMilliseconds"), 2_000

    mailbox = summary.fetch("mailbox")
    assert_equal 1, mailbox.fetch("sampled")
    assert_in_delta 300_000, mailbox.fetch("oldestAgeMilliseconds"), 2_000
  end

  test "mailbox still counts ready and claimed messages together" do
    reference = BreakdownActor.ref("mailbox-combined")
    claimed_message = enqueue_message(reference)
    enqueue_message(reference)
    claim_message!(claimed_message, claimed_at: Time.current)

    summary = reference.diagnostics

    mailbox = summary.fetch("mailbox")
    assert_equal 2, mailbox.fetch("sampled")
    assert_equal false, mailbox.fetch("truncated")
    # The claimed summary counts only the claimed message, not the pair.
    assert_equal 1, summary.fetch("claimed").fetch("sampled")
  end

  test "outboxBreakdown counts each kind and status on its own" do
    reference = BreakdownActor.ref("outbox-breakdown")
    message = enqueue_message(reference)
    create_effect!(message, status: "pending")
    create_effect!(message, status: "pending")
    create_effect!(message, status: "processing")
    create_broadcast!(message, status: "pending", observable_name: "count")
    create_broadcast!(message, status: "processing", observable_name: "total")

    summary = reference.diagnostics
    breakdown = summary.fetch("outboxBreakdown")

    effects = breakdown.fetch("effects")
    assert_equal 2, effects.fetch("pending").fetch("sampled")
    assert_equal false, effects.fetch("pending").fetch("truncated")
    assert_equal 1, effects.fetch("processing").fetch("sampled")

    broadcasts = breakdown.fetch("broadcasts")
    assert_equal 1, broadcasts.fetch("pending").fetch("sampled")
    assert_equal 1, broadcasts.fetch("processing").fetch("sampled")

    # The combined outbox still counts all four buckets together.
    outbox = summary.fetch("outbox")
    assert_equal 5, outbox.fetch("sampled")
    assert_equal false, outbox.fetch("truncated")
  end

  test "limit truncates each breakdown summary and keeps the combined caps" do
    reference = BreakdownActor.ref("breakdown-limit")
    claimed_message = enqueue_message(reference)
    enqueue_message(reference)
    claim_message!(claimed_message, claimed_at: 2.minutes.ago)
    create_effect!(claimed_message, status: "pending")
    create_effect!(claimed_message, status: "pending")
    create_broadcast!(claimed_message, status: "pending", observable_name: "count")
    create_broadcast!(claimed_message, status: "pending", observable_name: "total")

    summary = reference.diagnostics(limit: 1)

    effects = summary.fetch("outboxBreakdown").fetch("effects")
    assert_equal 1, effects.fetch("pending").fetch("sampled")
    assert_equal true, effects.fetch("pending").fetch("truncated")
    assert_equal 0, effects.fetch("processing").fetch("sampled")
    assert_equal false, effects.fetch("processing").fetch("truncated")

    broadcasts = summary.fetch("outboxBreakdown").fetch("broadcasts")
    assert_equal 1, broadcasts.fetch("pending").fetch("sampled")
    assert_equal true, broadcasts.fetch("pending").fetch("truncated")

    assert_equal 1, summary.fetch("outbox").fetch("sampled")
    assert_equal true, summary.fetch("outbox").fetch("truncated")

    # The schema allows one claimed message per instance, so the claimed
    # summary stays bounded but never truncates at limit: 1.
    claimed = summary.fetch("claimed")
    assert_equal 1, claimed.fetch("sampled")
    assert_equal false, claimed.fetch("truncated")
    assert_in_delta 120_000, claimed.fetch("oldestAgeMilliseconds"), 2_000

    mailbox = summary.fetch("mailbox")
    assert_equal 1, mailbox.fetch("sampled")
    assert_equal true, mailbox.fetch("truncated")
  end

  test "diagnostics stay frozen and administration stays denied by default" do
    SolidObjects.configuration.authorize_administration = ->(**) { false }
    denied = BreakdownActor.ref("denied-breakdown")
    assert_raises(SolidObjects::Unauthorized) { denied.diagnostics }

    SolidObjects.configuration.authorize_administration = ->(**) { true }
    summary = BreakdownActor.ref("frozen-breakdown").diagnostics
    assert summary.frozen?
    assert summary.fetch("claimed").frozen?
    breakdown = summary.fetch("outboxBreakdown")
    assert breakdown.frozen?
    assert breakdown.fetch("effects").fetch("pending").frozen?
    assert breakdown.fetch("broadcasts").fetch("processing").frozen?
  end

  private

  def enqueue_message(reference)
    message_reference = reference.async.increment
    SolidObjects::Message.find(message_reference.id)
  end

  # Mirrors the runtime claim path: the ready membership row is replaced by a
  # claimed membership row owned by a worker process.
  def claim_message!(message, claimed_at:)
    SolidObjects::Record.transaction do
      SolidObjects::ReadyMessage.where(message_id: message.id).destroy_all
      SolidObjects::ClaimedMessage.create!(
        message:,
        instance: message.instance,
        process_id: create_process.id,
        activation_token: SecureRandom.uuid,
        activation_generation: 1,
        claimed_at:
      )
    end
  end

  def create_effect!(message, status:)
    SolidObjects::Effect.create!(
      message:,
      instance: message.instance,
      effect_id: SecureRandom.uuid,
      name: "breakdown-effect",
      arguments: {},
      status:,
      max_attempts: 5,
      available_at: 1.hour.ago
    )
  end

  def create_broadcast!(message, status:, observable_name: "count")
    SolidObjects::Broadcast.create!(
      message:,
      instance: message.instance,
      broadcast_id: SecureRandom.uuid,
      observable_name:,
      value: { "count" => 1 },
      state_version: 1,
      activation_generation: 1,
      status:,
      available_at: 1.hour.ago
    )
  end

  def create_process
    SolidObjects::Process.create!(
      id: SecureRandom.uuid,
      kind: "worker",
      hostname: "test-host",
      pid: ::Process.pid,
      started_at: Time.current,
      last_heartbeat_at: Time.current,
      metadata: {}
    )
  end
end
