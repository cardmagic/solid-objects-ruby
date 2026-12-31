# frozen_string_literal: true

require "database_test_helper"
require "open3"
require "solid_objects/cli"
require "tmpdir"

class CLISendTest < ActiveSupport::TestCase
  class SendTargetActor < SolidObjects::Actor
    actor_type "cli-send"

    attribute :records, default: -> { {} }

    def record(buyer:)
      self.records = records.merge(buyer => true)
    end
  end

  setup do
    # SolidObjects.reset! in the superclass setup replaces the registry, so
    # re-register the actor the same way Actor#ref does lazily.
    SendTargetActor.ensure_registered!
    SolidObjects.configuration.authorize_message = ->(**) { true }
  end

  test "send enqueues one operation with JSON arguments without running it" do
    command = cli_command
    command.options = { args: '{"buyer":"ada"}' }

    output, = capture_io do
      command.send_message("cli-send", "s1", "record")
    end

    payload = JSON.parse(output)
    assert_equal "cli-send", payload.fetch("actor_type")
    assert_equal "s1", payload.fetch("actor_id")
    assert_equal "record", payload.fetch("operation")
    assert_kind_of Integer, payload.fetch("message_id")
    assert_match(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/, payload.fetch("request_id"))

    message = SolidObjects::Message.order(:id).last
    assert_equal "async", message.delivery_mode
    assert_equal({ "buyer" => "ada" }, message.arguments)
    assert message.ready?
    refute message.completed?

    instance = SolidObjects::Instance.find_by!(actor_type: "cli-send", actor_id: "s1")
    assert_equal({}, instance.state, "the CLI process must not run the operation")
  end

  test "send defaults the operation arguments to an empty object" do
    command = cli_command
    command.options = {}

    capture_io { command.send_message("cli-send", "s2", "record") }

    assert_equal({}, SolidObjects::Message.order(:id).last.arguments)
  end

  test "send reuses the original message for a repeated idempotency key" do
    command = cli_command
    command.options = { args: '{"buyer":"ada"}', idempotency_key: "send-1" }

    first, = capture_io { command.send_message("cli-send", "s3", "record") }
    second, = capture_io { command.send_message("cli-send", "s3", "record") }

    assert_equal JSON.parse(first).fetch("message_id"),
      JSON.parse(second).fetch("message_id")
    assert_equal 1, SolidObjects::Message.count
  end

  test "send raises an idempotency conflict when a key is reused with different arguments" do
    command = cli_command
    command.options = { args: '{"buyer":"ada"}', idempotency_key: "send-2" }
    capture_io { command.send_message("cli-send", "s4", "record") }

    command.options = { args: '{"buyer":"bob"}', idempotency_key: "send-2" }
    assert_raises(SolidObjects::IdempotencyConflict) do
      capture_io { command.send_message("cli-send", "s4", "record") }
    end

    assert_equal 1, SolidObjects::Message.count
  end

  test "send raises under the default-deny message policy" do
    SolidObjects.configuration.authorize_message = ->(**) { false }

    error = assert_raises(SolidObjects::Unauthorized) do
      capture_io { cli_command.send_message("cli-send", "s5", "record") }
    end
    assert_match(/authorize_message/, error.message)
    assert_equal 0, SolidObjects::Message.count
    assert_equal 0, SolidObjects::Instance.count
  end

  test "send fails clearly on invalid JSON arguments" do
    command = cli_command
    command.options = { args: "{not json" }

    error = assert_raises(ArgumentError) do
      capture_io { command.send_message("cli-send", "s6", "record") }
    end
    assert_match(/--args must be valid JSON/, error.message)
    assert_equal 0, SolidObjects::Message.count
  end

  test "send fails on arguments that are not a JSON object" do
    [ "[1]", "null", '"ada"', "42" ].each do |raw|
      command = cli_command
      command.options = { args: raw }

      error = assert_raises(ArgumentError) do
        capture_io { command.send_message("cli-send", "s7", "record") }
      end
      assert_match(/--args must be a JSON object/, error.message)
    end

    assert_equal 0, SolidObjects::Message.count
  end

  test "send raises for an unknown actor type" do
    assert_raises(SolidObjects::UnknownActorType) do
      capture_io { cli_command.send_message("no-such-actor", "s8", "record") }
    end
  end

  test "send raises for an unknown operation" do
    assert_raises(SolidObjects::UnknownMessage) do
      capture_io { cli_command.send_message("cli-send", "s9", "no_such_operation") }
    end
  end

  test "the CLI instance still answers the default send" do
    assert_equal 7, SolidObjects::CLI.new.send(:numeric_option, :workers, 7)
  end

  test "help documents the send command" do
    executable = File.expand_path("../../exe/solid_objects", __dir__)

    output, error_output, status = Open3.capture3(Gem.ruby, executable, "help")

    assert status.success?, error_output
    assert_includes output, "solid_objects send"
  end

  test "the shipped binary reports the deny-by-default message policy" do
    Dir.mktmpdir("solid-objects-cli") do |directory|
      dummy_root = File.expand_path("../dummy", __dir__)
      _output, error_output, status = Open3.capture3(
        {
          "BUNDLE_GEMFILE" => bundle_gemfile,
          "RAILS_ENV" => "test",
          "SOLID_OBJECTS_DUMMY_DATABASE" => File.join(directory, "dummy.sqlite3")
        },
        "bundle", "exec", "solid_objects", "send", "CliWorkerActor", "only-in-app", "complete",
        "--args", '{"detail":"ok"}',
        chdir: dummy_root
      )

      refute status.success?, "a denied command must exit non-zero"
      assert_match(/authorize_message/, error_output,
        "the message should name the setting that grants access")
      refute_match(/lib\/solid_objects\/cli\.rb:\d+/, error_output,
        "a policy decision is not a crash and should not print a backtrace")
    end
  end

  def cli_command
    command = SolidObjects::CLI.new
    command.define_singleton_method(:boot_application) { nil }
    command
  end
end
