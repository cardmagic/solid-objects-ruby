# frozen_string_literal: true

require "database_test_helper"

class DeadLetterActorFilterTest < ActiveSupport::TestCase
  class FilterAlphaActor < SolidObjects::Actor
    actor_type "filter-alpha"

    def run
      raise "poison message"
    end
  end

  class FilterBetaActor < SolidObjects::Actor
    actor_type "filter-beta"

    def run
      raise "poison message"
    end
  end

  setup do
    SolidObjects.configuration.max_attempts = 1
    SolidObjects.configuration.retry_delay = ->(_attempt) { 0 }
    SolidObjects.configuration.authorize_administration = ->(**) { true }
  end

  test "returns every dead letter when no filter is given" do
    create_dead_letters

    letters = SolidObjects.dead_letters.all(authorization_context: "operator")

    assert_equal [ [ "filter-alpha", "a1" ], [ "filter-alpha", "a2" ], [ "filter-beta", "b1" ] ], pairs(letters)
  end

  test "filters dead letters by actor type" do
    create_dead_letters

    letters = SolidObjects.dead_letters.all(
      actor_type: "filter-alpha",
      authorization_context: "operator"
    )

    assert_equal [ [ "filter-alpha", "a1" ], [ "filter-alpha", "a2" ] ], pairs(letters)
  end

  test "filters dead letters by actor type and actor id" do
    create_dead_letters

    letters = SolidObjects.dead_letters.all(
      actor_type: "filter-alpha",
      actor_id: "a1",
      authorization_context: "operator"
    )

    assert_equal [ [ "filter-alpha", "a1" ] ], pairs(letters)
  end

  test "filters dead letters by actor id alone" do
    create_dead_letters

    letters = SolidObjects.dead_letters.all(actor_id: "b1", authorization_context: "operator")

    assert_equal [ [ "filter-beta", "b1" ] ], pairs(letters)
  end

  test "still requires administration authorization with filters" do
    create_dead_letters
    SolidObjects.configuration.authorize_administration = ->(**) { false }

    assert_raises(SolidObjects::Unauthorized) do
      SolidObjects.dead_letters.all(
        actor_type: "filter-alpha",
        actor_id: "a1",
        authorization_context: "operator"
      )
    end
  end

  private

  def create_dead_letters
    FilterAlphaActor.ref("a1").async.run
    FilterAlphaActor.ref("a2").async.run
    FilterBetaActor.ref("b1").async.run
    worker = SolidObjects::Worker.new
    worker.run_until_idle
  ensure
    worker&.stop
  end

  def pairs(letters)
    letters.map { |letter| [ letter.actor_type, letter.actor_id ] }.sort
  end
end
