# rbs_inline: enabled

# An executable proof for the durable bridge between a host application and
# an actor: a local operation commits on its own and stages a
# `solid-objects.transmit` effect instead of calling the receiver inline,
# the registered delivery block hands each staged envelope to
# `SolidObjects::Transmission.receive`, an offline backlog drains in
# per-actor order once delivery returns, replays of a delivered envelope
# are deduplicated by the mailbox idempotency key (a changed replay raises
# `SolidObjects::IdempotencyConflict`), a delivery that fails once holds
# back the later envelope for the same actor, and an explicit emit target
# routes a transmission to a different actor. Run with:
#
#   bundle exec ruby examples/transmit_bridge/demo.rb
#
# The integration test requires this file in a child process and asserts
# it prints nothing, so every executable line sits behind the script guard.

if __FILE__ == $PROGRAM_NAME
  require_relative "boot"
  require "fileutils"
  require "json"
  require "tmpdir"

  # The host-side counter: every local operation commits right away, and
  # `transmit.increment` stages a durable transmit effect for the delivery
  # block instead of calling the receiver inline.
  class DemoCounter < SolidObjects::Actor
    actor_type "demo-counters"

    attribute :count, default: 0

    def increment(amount: 1)
      self.count += amount
      transmit.increment(amount:)
      nil
    end

    # An explicit emit names the target actor, so this transmission is
    # routed to the mirror instance "mirror-1" instead of the sender's
    # default peer.
    def increment_mirror(amount: 1)
      emit "solid-objects.transmit",
        operation: "increment",
        arguments: { amount: },
        actorType: "demo-mirrors",
        actorId: "mirror-1"
      nil
    end
  end

  # The receiver the demo's delivery block feeds. It applies every
  # delivered envelope exactly once, because the mailbox deduplicates by
  # the envelope's effect id.
  class DemoMirror < SolidObjects::Actor
    actor_type "demo-mirrors"

    attribute :count, default: 0
    attribute :applied, default: -> { [] }

    def increment(amount: 1)
      self.count += amount
      applied << amount
      nil
    end
  end

  # @rbs (String message) -> void
  def prove(message)
    raise "proof failed: #{message}" unless yield
  end

  # @rbs () -> Hash[String, untyped]
  def counter_state
    SolidObjects::Instance
      .find_by!(actor_type: "demo-counters", actor_id: "alice")
      .state
  end

  # @rbs (String actor_id) -> Hash[String, untyped]
  def mirror_state(actor_id)
    SolidObjects::Instance
      .find_by!(actor_type: "demo-mirrors", actor_id:)
      .state
  end

  # @rbs () -> void
  def drain
    worker = SolidObjects::Worker.new
    begin
      worker.run_until_idle
    ensure
      worker.stop
    end
  end

  # @rbs (SolidObjects::EffectExecutor executor, ?max_passes: Integer) -> void
  def drain_effects(executor, max_passes: 50)
    max_passes.times do
      break if SolidObjects::Effect.where(status: %w[pending processing]).none?

      executor.run_once
    end
  end

  directory = Dir.mktmpdir("solid_objects_transmit_bridge_")
  executor = nil
  begin
    database_path = File.join(directory, "state.sqlite3")
    TransmitBridgeBoot.call(database_path)
    executor = SolidObjects::EffectExecutor.new

    # Delivery state stands in for the host application's remote peer:
    # flipping :online simulates the network going down, and
    # :fail_once_amount injects exactly one delivery failure.
    delivery = { online: true, fail_once_amount: nil, delivered: [] }

    # Internal delivery enqueues through the mailbox's internal delivery
    # mode, which skips message authorization, so the host application
    # authenticates the sender before ingest (its HTTP boundary is where
    # an authorize_transmission policy applies). This block only routes
    # envelopes the host has already accepted.
    SolidObjects.register_transmit do |envelope|
      raise "delivery offline" unless delivery[:online]

      if envelope.dig("arguments", "amount") == delivery[:fail_once_amount]
        delivery[:fail_once_amount] = nil
        raise "transient delivery failure"
      end

      delivery[:delivered] << envelope
      SolidObjects::Transmission.receive(
        envelope,
        resolve_actor_type: ->(_actor_type) { "demo-mirrors" }
      )
    end

    reference = DemoCounter.ref("alice")

    # The local operation commits and stages the transmit effect; nothing
    # crosses the bridge until the effect runs.
    reference.async.increment(amount: 2)
    drain
    staged_effect_rows = SolidObjects::Effect.order(:id).pluck(:name, :status)
    staged_local_count = counter_state.fetch("count")
    staged_mirror_created = !SolidObjects::Instance
      .find_by(actor_type: "demo-mirrors", actor_id: "alice")
      .nil?
    staged_delivered = delivery[:delivered].dup
    prove("the local increment commits on its own") { staged_local_count == 2 }
    prove("the transmit effect waits pending instead of delivering inline") do
      staged_effect_rows == [ [ "solid-objects.transmit", "pending" ] ]
    end
    prove("the receiver actor does not exist yet") { !staged_mirror_created }
    prove("nothing has been delivered yet") { staged_delivered.empty? }

    # Draining effects runs the registered delivery block; the receiver
    # applies the envelope when actors drain again.
    drain_effects(executor)
    drain
    drained_delivered = delivery[:delivered].map { |envelope| envelope.except("effectId") }
    drained_mirror = mirror_state("alice")
    drained_effect_rows = SolidObjects::Effect.order(:id).pluck(:name, :status)
    prove("the effect delivers one envelope for the staged operation") do
      drained_delivered == [
        {
          "actorType" => "demo-counters",
          "actorId" => "alice",
          "operation" => "increment",
          "arguments" => { "amount" => 2 }
        }
      ]
    end
    prove("the receiver applies the delivered increment once") do
      drained_mirror == { "count" => 2, "applied" => [ 2 ] }
    end
    prove("the effect completes after delivery") do
      drained_effect_rows == [ [ "solid-objects.transmit", "completed" ] ]
    end

    # With delivery offline, local calls keep committing and staging while
    # the effects queue up. Three failed attempts stay below the retry
    # ceiling, so no effect goes dead.
    delivery[:online] = false
    [ 1, 2, 3 ].each { |amount| reference.async.increment(amount:) }
    drain
    3.times { executor.run_once }
    drain
    offline_local_count = counter_state.fetch("count")
    offline_mirror = mirror_state("alice")
    offline_effect_statuses = SolidObjects::Effect.group(:status).count
    prove("local increments keep committing while delivery is offline") do
      offline_local_count == 8
    end
    prove("the receiver has not seen the offline backlog") do
      offline_mirror == { "count" => 2, "applied" => [ 2 ] }
    end
    prove("the backlog queues as pending transmit effects") do
      offline_effect_statuses == { "completed" => 1, "pending" => 3 }
    end

    # Back online, the backlog drains in per-actor order: the receiver
    # sees the earlier staged 2 first, then 1, 2, 3.
    delivery[:online] = true
    drain_effects(executor)
    drain
    reconnected_mirror = mirror_state("alice")
    reconnected_effect_statuses = SolidObjects::Effect.group(:status).count
    prove("the offline backlog drains in order once delivery returns") do
      reconnected_mirror == { "count" => 8, "applied" => [ 2, 1, 2, 3 ] }
    end
    prove("every staged effect completes") do
      reconnected_effect_statuses == { "completed" => 4 }
    end

    # Redelivering the same envelope is deduplicated by the mailbox
    # idempotency key, so the receiver applies it once; a replay with
    # changed arguments is a conflict the receiver never sees.
    last_envelope = delivery[:delivered].last
    replay_reference = SolidObjects::Transmission.receive(
      last_envelope,
      resolve_actor_type: ->(_actor_type) { "demo-mirrors" }
    )
    drain
    replayed_mirror = mirror_state("alice")
    prove("a replay returns a message reference") do
      replay_reference.is_a?(SolidObjects::MessageReference)
    end
    prove("replaying the same envelope does not apply it again") do
      replayed_mirror == { "count" => 8, "applied" => [ 2, 1, 2, 3 ] }
    end

    changed_envelope = last_envelope.merge("arguments" => { "amount" => 99 })
    conflict = begin
      SolidObjects::Transmission.receive(
        changed_envelope,
        resolve_actor_type: ->(_actor_type) { "demo-mirrors" }
      )
      nil
    rescue SolidObjects::IdempotencyConflict => error
      error
    end
    prove("a changed replay raises IdempotencyConflict") do
      conflict.is_a?(SolidObjects::IdempotencyConflict)
    end
    replay_mirror = mirror_state("alice")
    prove("the rejected replay leaves the receiver unchanged") do
      replay_mirror == { "count" => 8, "applied" => [ 2, 1, 2, 3 ] }
    end

    # Delivery is at-least-once: the same envelope may be handed over
    # twice and the receiver drops the duplicate, so this proof asserts
    # receiver state, not delivery counts. A delivery that fails once
    # holds back the later envelope for the same actor, so the receiver
    # applies 4 before 5 even though the retry crosses the failure.
    delivery[:fail_once_amount] = 4
    reference.async.increment(amount: 4)
    reference.async.increment(amount: 5)
    drain
    drain_effects(executor)
    drain
    ordering_mirror = mirror_state("alice")
    ordering_effect_statuses = SolidObjects::Effect.group(:status).count
    prove("the receiver applies the retried envelope before the later one") do
      ordering_mirror == { "count" => 17, "applied" => [ 2, 1, 2, 3, 4, 5 ] }
    end
    prove("no effect died while retrying the failed delivery") do
      ordering_effect_statuses == { "completed" => 6 }
    end

    # An explicit emit target routes the transmission to a different
    # actor instance than the sender's default peer.
    reference.async.increment_mirror(amount: 7)
    drain
    drain_effects(executor)
    drain
    explicit_mirror = mirror_state("mirror-1")
    alice_mirror = mirror_state("alice")
    prove("an explicit emit target routes the transmission elsewhere") do
      explicit_mirror == { "count" => 7, "applied" => [ 7 ] }
    end
    prove("the default receiver stays unchanged") do
      alice_mirror == { "count" => 17, "applied" => [ 2, 1, 2, 3, 4, 5 ] }
    end

    puts JSON.generate(
      "staged" => {
        "effect_rows" => staged_effect_rows,
        "local_count" => staged_local_count,
        "mirror_created" => staged_mirror_created,
        "delivered" => staged_delivered
      },
      "drained" => {
        "delivered" => drained_delivered,
        "mirror" => drained_mirror,
        "effect_rows" => drained_effect_rows
      },
      "offline_backlog" => {
        "while_offline" => {
          "local_count" => offline_local_count,
          "mirror" => offline_mirror,
          "effect_statuses" => offline_effect_statuses
        },
        "after_reconnect" => {
          "mirror" => reconnected_mirror,
          "effect_statuses" => reconnected_effect_statuses
        }
      },
      "replay" => {
        "same_envelope_reference" => replay_reference.is_a?(SolidObjects::MessageReference),
        "changed_arguments" => {
          "class" => conflict.class.name,
          "message" => conflict.message
        },
        "mirror" => replay_mirror
      },
      "ordering" => {
        "mirror" => ordering_mirror,
        "effect_statuses" => ordering_effect_statuses
      },
      "explicit_target" => {
        "mirror" => explicit_mirror,
        "alice_mirror" => alice_mirror
      }
    )
  ensure
    executor&.stop
    FileUtils.remove_entry(directory) if directory
  end
end
