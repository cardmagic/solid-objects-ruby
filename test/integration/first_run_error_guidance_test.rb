# frozen_string_literal: true

require "database_test_helper"
require "open3"
require "tmpdir"

class FirstRunErrorGuidanceTest < ActiveSupport::TestCase
  class GuidanceCounterActor < SolidObjects::Actor
    actor_type "first-run-guidance-counter"

    attribute :count, default: 0

    def increment(by: 1)
      self.count += by
    end
  end

  test "a denied message call names authorize_message" do
    SolidObjects.configuration.authorize_message = ->(**) { false }

    error = assert_raises(SolidObjects::Unauthorized) do
      GuidanceCounterActor.ref("denied-message").increment
    end

    assert_equal(
      "actor invocation is not authorized: authorize_message denied the call; " \
        "authorization denies by default, so set configuration.authorize_message in SolidObjects.configure",
      error.message
    )
  end

  test "a denied async message call names authorize_message" do
    SolidObjects.configuration.authorize_message = ->(**) { false }

    error = assert_raises(SolidObjects::Unauthorized) do
      GuidanceCounterActor.ref("denied-async").async.increment
    end

    assert_equal(
      "actor invocation is not authorized: authorize_message denied the call; " \
        "authorization denies by default, so set configuration.authorize_message in SolidObjects.configure",
      error.message
    )
  end

  test "a denied query names authorize_query" do
    SolidObjects.configuration.authorize_query = ->(**) { false }

    error = assert_raises(SolidObjects::Unauthorized) do
      GuidanceCounterActor.ref("denied-query").count
    end

    assert_equal(
      "actor invocation is not authorized: authorize_query denied the call; " \
        "authorization denies by default, so set configuration.authorize_query in SolidObjects.configure",
      error.message
    )
  end

  test "a denied snapshot names authorize_query" do
    SolidObjects.configuration.authorize_query = ->(**) { false }

    error = assert_raises(SolidObjects::Unauthorized) do
      GuidanceCounterActor.ref("denied-snapshot").snapshot
    end

    assert_equal(
      "actor invocation is not authorized: authorize_query denied the call; " \
        "authorization denies by default, so set configuration.authorize_query in SolidObjects.configure",
      error.message
    )
  end

  test "a denied destroy names authorize_destroy and leaves the instance alone" do
    reference = GuidanceCounterActor.ref("denied-destroy")
    reference.increment

    SolidObjects.configuration.authorize_destroy = ->(**) { false }

    error = assert_raises(SolidObjects::Unauthorized) { reference.destroy }

    assert_equal(
      "actor destruction is not authorized: authorize_destroy denied the call; " \
        "authorization denies by default, so set configuration.authorize_destroy in SolidObjects.configure",
      error.message
    )
    assert_equal 1, reference.count, "a denied destroy must not touch the instance"
  end

  test "denied diagnostics name authorize_administration" do
    # Administration is deny-by-default, so a fresh installation lands here.
    error = assert_raises(SolidObjects::Unauthorized) do
      GuidanceCounterActor.ref("denied-diagnostics").diagnostics
    end

    assert_equal(
      "actor diagnostics are not authorized: authorize_administration denied the call; " \
        "authorization denies by default, so set configuration.authorize_administration in SolidObjects.configure",
      error.message
    )
  end

  test "the same deny proc on several callbacks still names each call site" do
    deny = ->(**) { false }
    SolidObjects.configuration.authorize_message = deny
    SolidObjects.configuration.authorize_query = deny

    message_error = assert_raises(SolidObjects::Unauthorized) do
      GuidanceCounterActor.ref("shared-deny").increment
    end
    assert_includes message_error.message, "authorize_message denied the call"

    query_error = assert_raises(SolidObjects::Unauthorized) do
      GuidanceCounterActor.ref("shared-deny").count
    end
    assert_includes query_error.message, "authorize_query denied the call"
  end

  test "allowed calls still work" do
    reference = GuidanceCounterActor.ref("allowed")

    reference.increment(by: 2)
    assert_equal 2, reference.count
    assert_kind_of SolidObjects::MessageReference, reference.async.increment

    SolidObjects.configuration.authorize_administration = ->(**) { true }
    assert_equal "first-run-guidance-counter", reference.diagnostics.fetch("actorType")
  end

  test "an unknown actor type explains how to register it" do
    error = assert_raises(SolidObjects::UnknownActorType) do
      SolidObjects.registry.fetch("probe-countr")
    end

    assert_equal(
      "unknown actor type \"probe-countr\": in a Rails app put the actor class in app/actors/, " \
        "or register it with SolidObjects.register_actor(\"probe-countr\", actor_class)",
      error.message
    )
  end

  test "the unknown actor type message does not list other registered types" do
    GuidanceCounterActor.ensure_registered!

    error = assert_raises(SolidObjects::UnknownActorType) do
      SolidObjects.registry.fetch("probe-countr")
    end

    refute_includes error.message, "first-run-guidance-counter"
  end

  test "the CLI reports a missing Rails environment with next steps" do
    Dir.mktmpdir("solid-objects-first-run") do |directory|
      _output, error_output, status = Open3.capture3(
        { "BUNDLE_GEMFILE" => bundle_gemfile },
        "bundle", "exec", "solid_objects", "status",
        chdir: directory
      )

      refute status.success?, "a missing environment must exit non-zero"
      assert_includes error_output, "solid_objects: Rails environment not found at"
      assert_includes error_output, "run solid_objects from the Rails application root"
      assert_includes error_output, "--environment"
      refute_match(/lib\/solid_objects\/cli\.rb:\d+/, error_output,
        "a missing environment is a first-run failure, not a crash")
    end
  end

  test "the CLI reports an unknown actor type without a backtrace" do
    Dir.mktmpdir("solid-objects-first-run") do |directory|
      dummy_root = File.expand_path("../dummy", __dir__)
      environment = {
        "BUNDLE_GEMFILE" => bundle_gemfile,
        "RAILS_ENV" => "test",
        "SOLID_OBJECTS_DUMMY_DATABASE" => File.join(directory, "dummy.sqlite3"),
        "SOLID_OBJECTS_DUMMY_ALLOW_ADMINISTRATION" => "1"
      }
      _prepare_output, prepare_error, prepare_status = Open3.capture3(
        environment,
        Gem.ruby,
        File.join(dummy_root, "prepare_cli_worker.rb"),
        chdir: dummy_root
      )
      assert prepare_status.success?, prepare_error

      _output, error_output, status = Open3.capture3(
        environment,
        "bundle", "exec", "solid_objects", "inspect", "No-Such-Actor", "d1",
        chdir: dummy_root
      )

      refute status.success?, "an unknown actor type must exit non-zero"
      assert_includes error_output, "solid_objects: unknown actor type \"No-Such-Actor\""
      assert_includes error_output, "app/actors/"
      assert_includes error_output, "SolidObjects.register_actor"
      refute_match(/lib\/solid_objects\/actor_registry\.rb:\d+/, error_output,
        "an unknown actor type is a first-run failure, not a crash")
    end
  end

  test "--version and -v still print the version" do
    Dir.mktmpdir("solid-objects-first-run") do |directory|
      executable = File.expand_path("../../exe/solid_objects", __dir__)

      [ [ "--version" ], [ "-v" ] ].each do |args|
        output, error_output, status = Open3.capture3(
          { "BUNDLE_GEMFILE" => bundle_gemfile },
          Gem.ruby, executable, *args,
          chdir: directory
        )

        assert status.success?, error_output
        assert_equal SolidObjects::VERSION, output.strip
      end
    end
  end

  private

  def bundle_gemfile
    File.expand_path("../../Gemfile", __dir__)
  end
end
