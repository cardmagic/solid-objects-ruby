# frozen_string_literal: true

require "database_test_helper"
require "portable_telemetry_assertions"

class ProcessLifecycleTest < ActiveSupport::TestCase
  include PortableTelemetryAssertions

  class RecoveryActor < SolidObjects::Actor
    actor_type "process-recovery"

    attribute :runs, default: 0

    def run
      self.runs += 1
    end
  end

  test "recovers a claimed message after its worker heartbeat expires" do
    events = []
    SolidObjects.configuration.instrumentation = ->(event) { events << event }
    message_reference = RecoveryActor.ref("one").async.run
    message = SolidObjects::Message.find(message_reference.id)
    instance = message.instance
    dead_process = create_process(last_heartbeat_at: 2.minutes.ago)
    lease = SolidObjects::Lease.acquire(
      instance_id: instance.id,
      owner_id: dead_process.id
    )
    ready_message = SolidObjects::ReadyMessage.find_by!(message:)
    ready_message.destroy!
    message.update!(attempt_count: 1, started_at: Time.current)
    SolidObjects::ClaimedMessage.create!(
      message:,
      instance:,
      process_id: dead_process.id,
      activation_token: lease.activation_token,
      activation_generation: lease.generation,
      claimed_at: Time.current
    )

    assert_equal 1, SolidObjects::ProcessRegistry.cleanup_dead
    assert_nil instance.reload.activation_owner_id

    worker = SolidObjects::Worker.new
    worker.run_until_idle

    assert_equal({ "runs" => 1 }, instance.reload.state)
    assert events.any? { |event| event.fetch("name") == "solid_objects.recovery.reclaimed" && event.fetch("attempt") == 2 }
    assert_portable_events(events, %w[recovery.reclaimed])
    assert_equal 2, message.reload.attempt_count
    assert message.completed?
  ensure
    worker&.stop
  end

  test "stop releases cached activations and records graceful shutdown" do
    RecoveryActor.ref("one").async.run
    worker = SolidObjects::Worker.new

    worker.run_until_idle
    instance = SolidObjects::Instance.find_by!(actor_type: "process-recovery")
    process_record = instance.activation_owner
    assert process_record

    worker.stop

    assert_nil instance.reload.activation_owner_id
    assert_nil instance.activation_token
    assert_equal "stopped", process_record.reload.shutdown_state
    assert process_record.shutdown_requested_at
    assert process_record.stopped_at
  end

  test "process deregistration releases owned coordination records" do
    process_registry = SolidObjects::ProcessRegistry.new
    process_record = process_registry.register
    instance = SolidObjects::Instance.create!(
      actor_type: "process-recovery",
      actor_id: "owned"
    )
    SolidObjects::Lease.acquire(
      instance_id: instance.id,
      owner_id: process_record.id
    )

    process_registry.stop

    assert_nil instance.reload.activation_owner_id
    assert_nil instance.activation_token
    assert_equal "stopped", process_record.reload.shutdown_state
  end

  test "SQLite releases the rows of a stopped process through its owner indexes" do
    skip "requires a SQLite query plan" unless database_family == :sqlite

    connection = SolidObjects::Record.connection
    owned_tables = [ SolidObjects::Instance.table_name, SolidObjects::Effect.table_name ]
    with_index(connection, SolidObjects::Effect.table_name, :claimed_by) do
      restoring_sqlite_statistics(connection) do
        message = SolidObjects::Message.find(RecoveryActor.ref("owner-index").async.run.id)
        insert_unowned_instances_and_effects(message)
        connection.execute("ANALYZE")
        process_registry = SolidObjects::ProcessRegistry.new
        process_record = process_registry.register
        SolidObjects::Lease.acquire(instance_id: message.instance_id, owner_id: process_record.id)
        effect = create_claimed_effect(message, process_record)

        plan = owned_table_plans(connection, owned_tables) { process_registry.stop }

        assert_empty plan.grep(/\ASCAN (#{owned_tables.join("|")})\b/), plan.join("\n")
        assert_nil message.instance.reload.activation_owner_id
        assert_equal "pending", effect.reload.status
        assert_nil effect.claimed_by
      end
    end
  end

  test "caller process stops its registration on graceful shutdown" do
    caller_process = SolidObjects.caller_process
    process_record = caller_process.process_registry.process_record

    assert caller_process.stop
    assert_equal "stopped", process_record.reload.shutdown_state
    refute caller_process.stop
  end

  private

  def with_index(connection, table_name, column)
    name = "test_#{table_name}_#{column}"
    connection.add_index(table_name, column, name:) unless connection.index_exists?(table_name, column)
    yield
  ensure
    connection.remove_index(table_name, column, name:, if_exists: true)
  end

  def insert_unowned_instances_and_effects(message)
    now = Time.current
    SolidObjects::Instance.insert_all!(Array.new(2_000) { |index|
      { actor_type: "process-recovery", actor_id: "unowned-#{index}", state: {}, created_at: now, updated_at: now }
    })
    SolidObjects::Effect.insert_all!(Array.new(2_000) {
      {
        message_id: message.id, instance_id: message.instance_id, effect_id: SecureRandom.uuid, name: "work",
        arguments: {}, status: "completed", max_attempts: 1, available_at: now, completed_at: now,
        created_at: now, updated_at: now
      }
    })
  end

  def create_claimed_effect(message, process_record)
    SolidObjects::Effect.create!(
      message:,
      instance: message.instance,
      effect_id: SecureRandom.uuid,
      name: "work",
      arguments: {},
      status: "processing",
      max_attempts: 1,
      available_at: Time.current,
      claimed_by: process_record.id,
      claimed_at: Time.current
    )
  end

  def owned_table_plans(connection, table_names)
    statements = []
    subscriber = lambda do |*, payload|
      sql = payload[:sql].to_s
      next unless sql.match?(/\A(SELECT|UPDATE)\b/) && table_names.any? { |table_name| sql.include?(%("#{table_name}")) }

      statements << [ sql, payload[:binds] ]
    end
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { yield }
    refute_empty statements, "no statement on #{table_names.join(", ")} was captured"
    statements.flat_map do |sql, binds|
      connection.select_all("EXPLAIN QUERY PLAN #{sql}", "EXPLAIN", binds).rows.map(&:last)
    end
  end

  def create_process(last_heartbeat_at:)
    SolidObjects::Process.create!(
      id: SecureRandom.uuid,
      kind: "worker",
      hostname: "test-host",
      pid: ::Process.pid,
      started_at: 2.minutes.ago,
      last_heartbeat_at:,
      metadata: {}
    )
  end
end
