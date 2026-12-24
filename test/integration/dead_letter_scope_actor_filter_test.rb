# frozen_string_literal: true

require "database_test_helper"

class DeadLetterScopeActorFilterTest < ActiveSupport::TestCase
  class ScopeFilterAlphaActor < SolidObjects::Actor
    actor_type "scope-filter-alpha"

    attribute :count, default: 0
    observable :count

    def place
      emit :scope_filter_charge, order_id: "order-1"
    end

    def touch
      self.count += 1
    end
  end

  class ScopeFilterBetaActor < SolidObjects::Actor
    actor_type "scope-filter-beta"

    attribute :count, default: 0
    observable :count

    def place
      emit :scope_filter_charge, order_id: "order-2"
    end

    def touch
      self.count += 1
    end
  end

  setup do
    SolidObjects.configuration.retry_delay = ->(_attempt) { 0 }
    SolidObjects.configuration.max_attempts = 1
    SolidObjects.configuration.authorize_administration = ->(**) { true }
    SolidObjects.configuration.broadcast_adapter = ->(_payload) { raise "transport down" }
  end

  test "lists every dead effect and broadcast when no actor filter is given" do
    create_dead_rows

    effects = SolidObjects.dead_letters.effects.all(authorization_context: "operator")
    broadcasts = SolidObjects.dead_letters.broadcasts.all(authorization_context: "operator")

    assert_equal expected_actors, pairs(effects)
    assert_equal expected_actors, pairs(broadcasts)
  end

  test "filters dead effects by actor type" do
    create_dead_rows

    effects = SolidObjects.dead_letters.effects.all(
      actor_type: "scope-filter-alpha",
      authorization_context: "operator"
    )

    assert_equal [ [ "scope-filter-alpha", "a1" ], [ "scope-filter-alpha", "a2" ] ], pairs(effects)
  end

  test "filters dead broadcasts by actor type" do
    create_dead_rows

    broadcasts = SolidObjects.dead_letters.broadcasts.all(
      actor_type: "scope-filter-alpha",
      authorization_context: "operator"
    )

    assert_equal [ [ "scope-filter-alpha", "a1" ], [ "scope-filter-alpha", "a2" ] ], pairs(broadcasts)
  end

  test "filters dead effects by actor type and actor id" do
    create_dead_rows

    effects = SolidObjects.dead_letters.effects.all(
      actor_type: "scope-filter-alpha",
      actor_id: "a1",
      authorization_context: "operator"
    )

    assert_equal [ [ "scope-filter-alpha", "a1" ] ], pairs(effects)
  end

  test "filters dead broadcasts by actor type and actor id" do
    create_dead_rows

    broadcasts = SolidObjects.dead_letters.broadcasts.all(
      actor_type: "scope-filter-beta",
      actor_id: "b1",
      authorization_context: "operator"
    )

    assert_equal [ [ "scope-filter-beta", "b1" ] ], pairs(broadcasts)
  end

  test "filters dead effects by actor id alone" do
    create_dead_rows

    effects = SolidObjects.dead_letters.effects.all(
      actor_id: "a2",
      authorization_context: "operator"
    )

    assert_equal [ [ "scope-filter-alpha", "a2" ] ], pairs(effects)
  end

  test "filters dead broadcasts by actor id alone" do
    create_dead_rows

    broadcasts = SolidObjects.dead_letters.broadcasts.all(
      actor_id: "b1",
      authorization_context: "operator"
    )

    assert_equal [ [ "scope-filter-beta", "b1" ] ], pairs(broadcasts)
  end

  test "keeps the listing order when an actor filter narrows the rows" do
    create_dead_rows

    all_effects = SolidObjects.dead_letters.effects.all(authorization_context: "operator")
    alpha_effects = SolidObjects.dead_letters.effects.all(
      actor_type: "scope-filter-alpha",
      authorization_context: "operator"
    )

    assert_equal all_effects.select { |row| row.actor_type == "scope-filter-alpha" }, alpha_effects
  end

  test "still requires administration authorization with actor filters" do
    create_dead_rows
    SolidObjects.configuration.authorize_administration = ->(**) { false }

    assert_raises(SolidObjects::Unauthorized) do
      SolidObjects.dead_letters.effects.all(
        actor_type: "scope-filter-alpha",
        authorization_context: "operator"
      )
    end
    assert_raises(SolidObjects::Unauthorized) do
      SolidObjects.dead_letters.broadcasts.all(
        actor_id: "b1",
        authorization_context: "operator"
      )
    end
  end

  private

  def create_dead_rows
    ScopeFilterAlphaActor.ref("a1").async.place
    ScopeFilterAlphaActor.ref("a2").async.place
    ScopeFilterBetaActor.ref("b1").async.place
    ScopeFilterAlphaActor.ref("a1").async.touch
    ScopeFilterAlphaActor.ref("a2").async.touch
    ScopeFilterBetaActor.ref("b1").async.touch
    run_actors
    SolidObjects.register_effect(:scope_filter_charge) { raise "charge declined" }
    run_effects
    run_broadcasts
  end

  def expected_actors
    [
      [ "scope-filter-alpha", "a1" ],
      [ "scope-filter-alpha", "a2" ],
      [ "scope-filter-beta", "b1" ]
    ]
  end

  def pairs(rows)
    rows.map { |row| [ row.actor_type, row.actor_id ] }.sort
  end

  def run_actors
    worker = SolidObjects::Worker.new
    worker.run_until_idle
  ensure
    worker&.stop
  end

  def run_effects
    executor = SolidObjects::EffectExecutor.new
    executor.run_once while SolidObjects::Effect.exists?(status: "pending")
  ensure
    executor&.stop
  end

  def run_broadcasts
    executor = SolidObjects::BroadcastExecutor.new
    executor.run_once while SolidObjects::Broadcast.exists?(status: "pending")
  ensure
    executor&.stop
  end
end
