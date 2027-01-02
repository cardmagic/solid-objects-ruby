# frozen_string_literal: true

require "database_test_helper"
require "json"
require "open3"
require "solid_objects/cli"
require "tmpdir"

class CLISnapshotTest < ActiveSupport::TestCase
  class CLISnapshotTargetActor < SolidObjects::Actor
    actor_type "cli-snapshot"

    attribute :items, default: -> { [] }
    attribute :status, default: "draft"

    def add_item(name:)
      items << { "name" => name }
    end
  end

  setup do
    # SolidObjects.reset! in the superclass setup replaces the registry, so
    # re-register the actor the way Actor#ref does lazily.
    CLISnapshotTargetActor.ensure_registered!
  end

  test "snapshot prints the committed state of only the requested actor" do
    CLISnapshotTargetActor.ref("s1").add_item(name: "Book")
    CLISnapshotTargetActor.ref("s2").add_item(name: "Other")

    stdout, = capture_io { cli_command.snapshot("cli-snapshot", "s1") }

    expected = { "items" => [ { "name" => "Book" } ], "status" => "draft" }
    assert_equal JSON.pretty_generate(expected) + "\n", stdout
  end

  test "snapshot prints initial state for an actor with no stored instance" do
    stdout, = capture_io { cli_command.snapshot("cli-snapshot", "fresh") }

    expected = { "items" => [], "status" => "draft" }
    assert_equal JSON.pretty_generate(expected) + "\n", stdout
    assert_equal 0, SolidObjects::Instance.count
    assert_equal 0, SolidObjects::Message.count
  end

  test "snapshot authorizes as a __snapshot__ query with the cli source" do
    calls = []
    SolidObjects.configuration.authorize_query = ->(**arguments) do
      calls << arguments
      true
    end

    capture_io { cli_command.snapshot("cli-snapshot", "s9") }

    assert_predicate calls, :one?
    call = calls.first
    assert_equal "cli-snapshot", call.fetch(:actor_type)
    assert_equal "s9", call.fetch(:actor_id)
    assert_equal "__snapshot__", call.fetch(:operation)
    assert_equal({}, call.fetch(:arguments))
    assert_equal({ source: "cli" }, call.fetch(:authorization_context))
  end

  test "snapshot exits 1 with the query-policy denial under the default-deny query policy" do
    SolidObjects.configuration.authorize_query = ->(**) { false }

    error = nil
    stdout, stderr = capture_io do
      error = assert_raises(SystemExit) { cli_command.snapshot("cli-snapshot", "s5") }
    end

    assert_equal 1, error.status
    assert_equal "", stdout
    assert_match(/authorize_query/, stderr)
    refute_match(/authorize_administration/, stderr)
    assert_equal 0, SolidObjects::Instance.count
  end

  test "snapshot raises for an unknown actor type" do
    assert_raises(SolidObjects::UnknownActorType) do
      capture_io { cli_command.snapshot("no-such-actor", "s8") }
    end
  end

  test "snapshot exits 1 without printing state for invalid arguments" do
    [
      [],
      [ "cli-snapshot" ],
      [ "cli-snapshot", "s1", "extra" ],
      [ "", "s1" ],
      [ "cli-snapshot", "" ],
      [ "cli-snapshot", "s1", "--limit", "3" ]
    ].each do |arguments|
      error = nil
      stdout, stderr = capture_io do
        error = assert_raises(SystemExit) { cli_command.snapshot(*arguments) }
      end

      assert_equal 1, error.status
      assert_equal "", stdout
      refute_empty stderr
    end
  end

  test "the shipped binary prints the committed state of one actor" do
    Dir.mktmpdir("solid-objects-cli-snapshot") do |directory|
      dummy_root = File.expand_path("../dummy", __dir__)
      prepare_snapshot_worker(dummy_root, directory)
      allow_queries = allow_queries_environment_file(dummy_root, directory)

      stdout, error_output, status = Open3.capture3(
        dummy_environment(directory),
        "bundle", "exec", "solid_objects", "snapshot",
        "CliWorkerActor", "--environment", allow_queries, "--", "--shard",
        chdir: dummy_root
      )

      assert status.success?, error_output
      expected = { "completed" => true }
      assert_equal JSON.pretty_generate(expected) + "\n", stdout
    end
  end

  test "the shipped binary reports the deny-by-default query policy for snapshot" do
    Dir.mktmpdir("solid-objects-cli-snapshot") do |directory|
      dummy_root = File.expand_path("../dummy", __dir__)

      stdout, error_output, status = Open3.capture3(
        dummy_environment(directory),
        "bundle", "exec", "solid_objects", "snapshot", "CliWorkerActor", "only-in-app-actors",
        chdir: dummy_root
      )

      refute status.success?
      assert_equal "", stdout
      assert_match(/authorize_query/, error_output)
      refute_match(/authorize_administration/, error_output)
      refute_match(/lib\/solid_objects\/cli\.rb:\d+/, error_output)
    end
  end

  test "the shipped binary exits 1 for an unknown actor type" do
    Dir.mktmpdir("solid-objects-cli-snapshot") do |directory|
      dummy_root = File.expand_path("../dummy", __dir__)

      stdout, error_output, status = Open3.capture3(
        dummy_environment(directory),
        "bundle", "exec", "solid_objects", "snapshot", "no-such-actor", "s8",
        chdir: dummy_root
      )

      refute status.success?
      assert_equal "", stdout
      assert_match(/unknown actor type/, error_output)
    end
  end

  test "the shipped binary exits 1 with a diagnostic for invalid snapshot arguments" do
    executable = File.expand_path("../../exe/solid_objects", __dir__)

    [
      { arguments: [], match: /exactly two arguments/ },
      { arguments: [ "one" ], match: /exactly two arguments/ },
      { arguments: [ "one", "two", "three" ], match: /exactly two arguments/ },
      { arguments: [ "one", "" ], match: /must not be empty/ },
      { arguments: [ "one", "two", "--limit", "3" ], match: /exactly two arguments/ }
    ].each do |example|
      stdout, stderr, status = Open3.capture3(
        Gem.ruby, executable, "snapshot", *example[:arguments]
      )

      refute status.success?
      assert_equal 1, status.exitstatus
      assert_equal "", stdout
      assert_match(example[:match], stderr)
      refute_match(/lib\/solid_objects\/cli\.rb:\d+/, stderr)
    end
  end

  test "help lists the snapshot command" do
    executable = File.expand_path("../../exe/solid_objects", __dir__)
    stdout, error_output, status = Open3.capture3(Gem.ruby, executable, "help")

    assert status.success?, error_output
    assert_includes stdout, "solid_objects snapshot"
  end

  test "help snapshot describes the command and exits 0" do
    executable = File.expand_path("../../exe/solid_objects", __dir__)
    stdout, error_output, status = Open3.capture3(Gem.ruby, executable, "help", "snapshot")

    assert status.success?, error_output
    assert_includes stdout, "Print one actor's committed state"
  end

  private

  def cli_command
    command = SolidObjects::CLI.new
    command.define_singleton_method(:boot_application) { nil }
    command
  end

  def dummy_environment(directory)
    {
      "BUNDLE_GEMFILE" => bundle_gemfile,
      "RAILS_ENV" => "test",
      "SOLID_OBJECTS_DUMMY_DATABASE" => File.join(directory, "dummy.sqlite3")
    }
  end

  # The dummy app has no actor instance with committed state and does not
  # enable authorize_query from the environment, so prepare one in a
  # temporary database and boot the dummy app through a temporary
  # environment file that allows queries.
  def prepare_snapshot_worker(dummy_root, directory)
    path = File.join(directory, "prepare_snapshot_worker.rb")
    File.write(path, <<~RUBY)
      ENV["RAILS_ENV"] = "test"
      require File.expand_path("config/environment", "#{dummy_root}")
      require "solid_objects/schema_bootstrap"
      SolidObjects::SchemaBootstrap.install
      SolidObjects::Instance.create!(
        actor_type: "CliWorkerActor",
        actor_id: "--shard",
        state: { "completed" => true },
        state_version: 1
      )
    RUBY

    _output, error_output, status = Open3.capture3(
      dummy_environment(directory), Gem.ruby, path, chdir: dummy_root
    )
    assert status.success?, error_output
    path
  end

  def allow_queries_environment_file(dummy_root, directory)
    path = File.join(directory, "allow_queries.rb")
    File.write(path, <<~RUBY)
      require File.expand_path("config/environment", "#{dummy_root}")
      SolidObjects.configuration.authorize_query = ->(**) { true }
    RUBY
    path
  end
end
