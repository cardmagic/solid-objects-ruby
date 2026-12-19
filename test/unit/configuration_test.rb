# frozen_string_literal: true

require "test_helper"

class ConfigurationTest < ActiveSupport::TestCase
  test "denies every externally initiated operation by default" do
    configuration = SolidObjects::Configuration.new

    refute configuration.authorize_message.call
    refute configuration.authorize_query.call
    refute configuration.authorize_destroy.call
    refute configuration.authorize_subscription.call
    refute configuration.authorize_administration.call
  end

  test "provides conservative retention defaults" do
    configuration = SolidObjects::Configuration.new

    assert_equal 30.days, configuration.message_retention
    assert_equal({}, configuration.message_retention_by_actor_type)
    assert_equal({}, configuration.instance_retention_by_actor_type)
    assert_equal 7.days, configuration.process_retention
    assert_equal 1_000, configuration.prune_batch_size
  end

  test "starts one of each role and keeps the idle supervisor opt-in off by default" do
    configuration = SolidObjects::Configuration.new

    assert_equal [ 1, 1, 1, 1 ], role_counts(configuration)
    refute configuration.allow_idle_supervisor
    refute configuration.idle_supervisor_allowed?
  end

  test "rejects four zero role counts without the idle supervisor opt-in" do
    configuration = without_roles(SolidObjects::Configuration.new)

    error = assert_raises(ArgumentError) { configuration.validate! }

    assert_equal "at least one runtime component must be configured", error.message
  end

  test "accepts four zero role counts when allow_idle_supervisor is set" do
    configuration = without_roles(SolidObjects::Configuration.new)
    configuration.allow_idle_supervisor = true

    assert_same configuration, configuration.validate!
    assert configuration.idle_supervisor_allowed?
  end

  test "accepts four zero role counts when the command line allows an idle supervisor" do
    configuration = SolidObjects::Configuration.new
    configuration.allow_idle_supervisor_from_command_line
    without_roles(configuration).allow_idle_supervisor = false

    assert_same configuration, configuration.validate!
    assert configuration.idle_supervisor_allowed?
  end

  test "uses the refresh controller as the default component authorization context" do
    configuration = SolidObjects::Configuration.new
    controller = Object.new

    assert_same controller,
      configuration.component_authorization_context.call(controller:)
  end

  test "rejects invalid actor retention overrides" do
    configuration = SolidObjects::Configuration.new
    configuration.message_retention_by_actor_type = { "Counter" => 0.days }

    error = assert_raises(ArgumentError) { configuration.validate! }

    assert_equal "message retention must be positive", error.message
  end

  test "rejects invalid instance retention policies" do
    configuration = SolidObjects::Configuration.new
    configuration.instance_retention_by_actor_type = { "Counter" => 0.days }

    error = assert_raises(ArgumentError) { configuration.validate! }

    assert_equal "instance retention must be positive", error.message
  end

  test "warns about large state well below the hard state limit" do
    configuration = SolidObjects::Configuration.new

    assert_equal 64.kilobytes, configuration.warn_state_bytes
    assert_operator configuration.warn_state_bytes, :<, configuration.max_state_bytes
  end

  test "rejects a soft state threshold above the hard state limit" do
    configuration = SolidObjects::Configuration.new
    configuration.warn_state_bytes = configuration.max_state_bytes + 1

    error = assert_raises(ArgumentError) { configuration.validate! }

    assert_equal "warn_state_bytes must not exceed max_state_bytes", error.message
  end

  test "rejects a non-positive state size warning threshold" do
    configuration = SolidObjects::Configuration.new
    configuration.warn_state_bytes = 0

    error = assert_raises(ArgumentError) { configuration.validate! }

    assert_equal "warn_state_bytes must be positive", error.message
  end

  test "rejects a non-positive idle polling interval" do
    configuration = SolidObjects::Configuration.new
    configuration.idle_polling_interval = 0

    error = assert_raises(ArgumentError) { configuration.validate! }

    assert_equal "idle_polling_interval must be positive", error.message
  end

  test "rejects an infinite supervisor monitor interval" do
    configuration = SolidObjects::Configuration.new
    configuration.supervisor_monitor_interval = Float::INFINITY

    error = assert_raises(ArgumentError) { configuration.validate! }

    assert_equal "supervisor_monitor_interval must be finite", error.message
  end

  test "rejects NaN where a positive duration is required" do
    configuration = SolidObjects::Configuration.new
    configuration.lease_duration = Float::NAN

    error = assert_raises(ArgumentError) { configuration.validate! }

    assert_equal "lease_duration must be finite", error.message
  end

  test "rejects non-finite retention intervals" do
    [ Float::INFINITY, -Float::INFINITY, Float::NAN ].each do |interval|
      configuration = SolidObjects::Configuration.new
      configuration.retention_interval = interval

      error = assert_raises(ArgumentError) { configuration.validate! }

      assert_equal "retention_interval must be finite", error.message
    end
  end

  test "rejects a non-finite redrive batch pause" do
    [ Float::INFINITY, Float::NAN ].each do |pause|
      configuration = SolidObjects::Configuration.new
      configuration.redrive_batch_pause = pause

      error = assert_raises(ArgumentError) { configuration.validate! }

      assert_equal "redrive_batch_pause must be finite", error.message
    end
  end

  test "rejects non-finite worker counts" do
    [ Float::INFINITY, Float::NAN ].each do |count|
      configuration = SolidObjects::Configuration.new
      configuration.worker_count = count

      error = assert_raises(ArgumentError) { configuration.validate! }

      assert_equal "worker_count must be finite", error.message
    end
  end

  test "rejects non-finite actor retention overrides" do
    [ Float::INFINITY, Float::NAN ].each do |retention|
      configuration = SolidObjects::Configuration.new
      configuration.message_retention_by_actor_type = { "Counter" => retention }

      error = assert_raises(ArgumentError) { configuration.validate! }

      assert_equal "message retention must be finite", error.message
    end
  end

  test "rejects non-finite instance retention overrides" do
    [ Float::INFINITY, Float::NAN ].each do |retention|
      configuration = SolidObjects::Configuration.new
      configuration.instance_retention_by_actor_type = { "Counter" => retention }

      error = assert_raises(ArgumentError) { configuration.validate! }

      assert_equal "instance retention must be finite", error.message
    end
  end

  test "rejects an infinite hard state limit" do
    configuration = SolidObjects::Configuration.new
    configuration.max_state_bytes = Float::INFINITY

    error = assert_raises(ArgumentError) { configuration.validate! }

    assert_equal "max_state_bytes must be finite", error.message
  end

  test "accepts finite settings and durations, including zero where allowed" do
    configuration = SolidObjects::Configuration.new
    configuration.retention_interval = 0
    configuration.redrive_batch_pause = 0
    configuration.supervisor_monitor_interval = 1.minute
    configuration.message_retention_by_actor_type = { "Counter" => 1.hour }
    configuration.instance_retention_by_actor_type = { "Counter" => 30.seconds }

    assert_same configuration, configuration.validate!
  end

  private

  def role_counts(configuration)
    [
      configuration.worker_count,
      configuration.effect_worker_count,
      configuration.broadcast_worker_count,
      configuration.reminder_scheduler_count
    ]
  end

  def without_roles(configuration)
    configuration.worker_count = 0
    configuration.effect_worker_count = 0
    configuration.broadcast_worker_count = 0
    configuration.reminder_scheduler_count = 0
    configuration
  end
end
