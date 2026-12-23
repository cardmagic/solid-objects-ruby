# frozen_string_literal: true

require "database_test_helper"
require "open3"
require "solid_objects/cli"
require "tmpdir"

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

  # The tests above call inspect_actor in-process with a stubbed boot. This one
  # drives the shipped binary so the host-app boot, Thor command resolution,
  # and the --limit flag parsing are covered on the path an operator uses.
  test "the shipped CLI binary dispatches inspect with parsed options" do
    Dir.mktmpdir("solid-objects-cli-inspect") do |directory|
      dummy_root = File.expand_path("../dummy", __dir__)
      environment = {
        "BUNDLE_GEMFILE" => bundle_gemfile,
        "RAILS_ENV" => "test",
        "SOLID_OBJECTS_DUMMY_DATABASE" => File.join(directory, "dummy.sqlite3"),
        "SOLID_OBJECTS_DUMMY_ALLOW_ADMINISTRATION" => "1"
      }
      _output, prepare_error, prepare_status = Open3.capture3(
        environment,
        Gem.ruby,
        File.join(dummy_root, "prepare_cli_worker.rb"),
        chdir: dummy_root
      )
      assert prepare_status.success?, prepare_error

      output, error_output, status = Open3.capture3(
        environment,
        "bundle", "exec", "solid_objects", "inspect",
        "CliWorkerActor", "only-in-app-actors", "--limit", "3",
        chdir: dummy_root
      )

      assert status.success?, error_output
      diagnostics = JSON.parse(output)
      assert_equal "CliWorkerActor", diagnostics.fetch("actorType")
      assert_equal "only-in-app-actors", diagnostics.fetch("actorId")
      assert_equal 3, diagnostics.fetch("limit")
      assert_equal 1, diagnostics.fetch("mailbox").fetch("sampled")
    end
  end

  private

  def cli_command
    command = SolidObjects::CLI.new
    command.define_singleton_method(:boot_application) { nil }
    command
  end
end
