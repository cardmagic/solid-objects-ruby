# frozen_string_literal: true

require "test_helper"

class StateMigrationTest < ActiveSupport::TestCase
  class VersionedActor < SolidObjects::Actor
    actor_type "versioned"
    state_version 3

    migrate_state from: 1, to: 2 do |state|
      state["currency"] = "USD"
      state
    end

    migrate_state from: 2, to: 3 do |state|
      state["locale"] = "en-US"
      state
    end
  end

  test "runs every published migration step in order" do
    migrated = VersionedActor.definition.migrate_state(1, { "total" => 100 })

    assert_equal(
      { "total" => 100, "currency" => "USD", "locale" => "en-US" },
      migrated
    )
  end

  test "refuses stored state newer than the running code" do
    error = assert_raises(SolidObjects::StateMigrationError) do
      VersionedActor.definition.migrate_state(4, {})
    end

    assert_match(/newer than code version 3/, error.message)
  end

  test "refuses a missing historical migration step" do
    actor_class = Class.new(SolidObjects::Actor) do
      actor_type "incomplete-migrations"
      state_version 3

      migrate_state from: 2, to: 3 do |state|
        state
      end
    end

    assert_raises(SolidObjects::StateMigrationError) do
      actor_class.definition.migrate_state(1, {})
    end
  end

  test "rejects a state version that is not a positive integer" do
    [ 1.5, Float::INFINITY, "2" ].each do |invalid_version|
      error = assert_raises(SolidObjects::InvalidActor) do
        Class.new(SolidObjects::Actor) do
          state_version invalid_version
        end
      end

      assert_match(/state version must be a positive integer/, error.message)
    end
  end

  test "rejects zero and negative state versions" do
    [ 0, -1 ].each do |invalid_version|
      error = assert_raises(SolidObjects::InvalidActor) do
        Class.new(SolidObjects::Actor) do
          state_version invalid_version
        end
      end

      assert_match(/state version must be a positive integer/, error.message)
    end
  end

  test "accepts a positive integer state version and runs its migrations" do
    actor_class = Class.new(SolidObjects::Actor) do
      state_version 2

      migrate_state from: 1, to: 2 do |state|
        state["currency"] = "USD"
        state
      end
    end

    assert_equal 2, actor_class.definition.state_version
    assert_equal(
      { "total" => 1, "currency" => "USD" },
      actor_class.definition.migrate_state(1, { "total" => 1 })
    )
  end
end
