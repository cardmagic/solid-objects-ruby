# frozen_string_literal: true

require "database_test_helper"
require "solid_objects/cli"

class CLIInspectTest < ActiveSupport::TestCase
  class InspectedActor < SolidObjects::Actor
    actor_type "cli-inspect"

    def run
      nil
    end
  end

  setup do
    # SolidObjects.reset! in the superclass setup replaces the registry, so
    # re-register the actor the same way Actor#ref does lazily.
    InspectedActor.ensure_registered!
    SolidObjects.configuration.authorize_administration = ->(**) { true }
  end

  test "inspect prints the diagnostics of one actor with its queued mailbox" do
    InspectedActor.ref("d1").async.run

    output, = capture_io do
      cli_command.inspect_actor("cli-inspect", "d1")
    end

    diagnostics = JSON.parse(output)
    assert_equal "cli-inspect", diagnostics.fetch("actorType")
    assert_equal "d1", diagnostics.fetch("actorId")
    assert_equal 1, diagnostics.fetch("mailbox").fetch("sampled")
    assert_equal false, diagnostics.fetch("mailbox").fetch("truncated")
  end

  test "inspect honors the limit option" do
    InspectedActor.ref("d2").async.run
    InspectedActor.ref("d2").async.run

    command = cli_command
    command.options = { limit: 1 }
    output, = capture_io { command.inspect_actor("cli-inspect", "d2") }

    diagnostics = JSON.parse(output)
    assert_equal 1, diagnostics.fetch("limit")
    assert_equal 1, diagnostics.fetch("mailbox").fetch("sampled")
    assert_equal true, diagnostics.fetch("mailbox").fetch("truncated")
  end

  test "inspect raises for an unknown actor type" do
    assert_raises(SolidObjects::UnknownActorType) do
      cli_command.inspect_actor("no-such-actor", "d1")
    end
  end

  test "inspect raises under the default deny administration policy" do
    SolidObjects.configuration.authorize_administration = ->(**) { false }

    assert_raises(SolidObjects::Unauthorized) do
      cli_command.inspect_actor("cli-inspect", "d1")
    end
  end

  test "a CLI instance still answers the default inspect" do
    # The command maps "inspect" to inspect_actor so that the CLI keeps the
    # Object#inspect behavior instead of shadowing it with the command body.
    assert_match(/\A#<SolidObjects::CLI/, SolidObjects::CLI.new.inspect)
  end

  private

  def cli_command
    command = SolidObjects::CLI.new
    command.define_singleton_method(:boot_application) { nil }
    command
  end
end
