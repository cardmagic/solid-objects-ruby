# frozen_string_literal: true
# rbs_inline: enabled

require "database_test_helper"

class EffectOutboxConstraintsTest < ActiveSupport::TestCase
  MIGRATION_FILE = "20261231000000_add_solid_objects_effect_checks.rb"

  # CHECK violations raise ActiveRecord::CheckViolation on Rails 8.1 (every
  # adapter) and the adapter-wrapped ActiveRecord::StatementInvalid on Rails
  # 7.1 through 8.0. CheckViolation subclasses StatementInvalid, so the tests
  # assert the class the whole supported range shares.

  class OutboxContractActor < SolidObjects::Actor
    actor_type "effect-outbox-contract"

    # @rbs () -> SolidObjects::effect_handle
    def start_contract_delivery
      emit :contract_delivery, payload: "contract"
    end

    # Sinks for the recovery contract check: the test asserts the retired
    # effect state, and these messages are never delivered.
    # @rbs (effect_id: String, arguments: untyped) -> nil
    def contract_retired(effect_id:, arguments:)
      nil
    end

    # @rbs (effect_id: String, arguments: untyped) -> nil
    def contract_checked(effect_id:, arguments:)
      nil
    end
  end

  setup do
    SolidObjects.register_actor("effect-outbox-contract", OutboxContractActor)
    SolidObjects.configuration.retry_delay = ->(_attempt) { 0 }
  end

  test "rejects completing an effect without completed_at" do
    effect = create_effect(status: "pending")

    assert_raises(ActiveRecord::StatementInvalid) { effect.update!(status: "completed") }
    assert_equal "pending", effect.reload.status

    assert_raises(ActiveRecord::StatementInvalid) { create_effect(status: "completed") }

    effect.update!(status: "completed", completed_at: Time.current)
    assert_equal "completed", effect.reload.status
    assert_not_nil effect.completed_at
  end

  test "accepts pending, processing, dead, and completed effects with valid data" do
    process = create_process
    pending = create_effect(status: "pending")
    ownerless = create_effect(status: "processing", claimed_at: Time.current)
    claimed = create_effect(status: "processing", claimed_by: process.id, claimed_at: Time.current)
    dead = create_effect(status: "dead")
    completed = create_effect(status: "completed", completed_at: Time.current)

    assert_equal "pending", pending.reload.status
    # fk_so_effects_process nullifies claimed_by when its process is deleted,
    # so a processing effect with no owner is a legal state the schema must
    # keep accepting.
    assert_equal "processing", ownerless.reload.status
    assert_nil ownerless.claimed_by
    assert_equal "processing", claimed.reload.status
    assert_equal "dead", dead.reload.status
    assert_equal "completed", completed.reload.status
    assert_not_nil completed.completed_at
  end

  test "normal effect delivery still completes the effect" do
    SolidObjects.register_effect(:contract_delivery) { { "delivered" => true } }
    worker = SolidObjects::Worker.new
    effect_executor = SolidObjects::EffectExecutor.new

    OutboxContractActor.ref("contract-delivery").async.start_contract_delivery
    worker.run_until_idle
    assert effect_executor.run_once

    effect = SolidObjects::Effect.find_by!(name: "contract_delivery")
    assert_equal "completed", effect.status
    assert_not_nil effect.completed_at
  ensure
    effect_executor&.stop
    worker&.stop
  end

  test "recovery retirement still completes the effect" do
    instance = create_instance
    message = create_message(instance)
    effect = create_effect(message:, status: "processing", claimed_at: Time.current)
    SolidObjects::EffectRecovery.create!(
      effect_id: effect.effect_id,
      instance:,
      recovery_operation: "contract_retired",
      status_operation: "contract_checked"
    )

    coordinator = SolidObjects::EffectRecoveryCoordinator.new
    SolidObjects.database_adapter.transaction do
      locked = SolidObjects::Instance.lock.find(effect.instance_id)
      coordinator.check(
        instance: locked,
        intents: [ SolidObjects::Actor::EffectRecoveryIntent.new(effect_id: effect.effect_id, request_id: "contract-check-1") ]
      )
    end

    effect.reload
    assert_equal "completed", effect.status
    assert_not_nil effect.completed_at
    assert_not_nil SolidObjects::EffectRecovery.find(effect.effect_id).retired_at
  end

  test "deleting a process nullifies claimed_by on its processing effect" do
    process = create_process
    effect = create_effect(status: "processing", claimed_by: process.id, claimed_at: Time.current)

    process.delete

    effect.reload
    assert_nil effect.claimed_by
    assert_equal "processing", effect.status
  end

  test "rollback removes only the new constraint and reapplying restores it" do
    migration = migrations.fetch(migration_index)
    apply(migration, SolidObjects::Record.connection, :down)

    begin
      effect = create_effect(status: "pending")
      effect.update!(status: "completed")
      assert_equal "completed", effect.reload.status

      assert_raises(ActiveRecord::StatementInvalid) { create_effect(status: "invalid") }
      assert_raises(ActiveRecord::StatementInvalid) { create_effect(status: "pending", attempt_count: -1) }
      assert_raises(ActiveRecord::StatementInvalid) { create_effect(status: "pending", max_attempts: 0) }
    ensure
      SolidObjects::Effect.where(status: "completed", completed_at: nil).delete_all
      apply(migration, SolidObjects::Record.connection, :up)
    end

    effect = create_effect(status: "pending")
    assert_raises(ActiveRecord::StatementInvalid) { effect.update!(status: "completed") }
  end

  test "guard reports violating rows and refuses to apply" do
    migration = migrations.fetch(migration_index)
    apply(migration, SolidObjects::Record.connection, :down)

    begin
      first = create_effect(status: "completed")
      second = create_effect(status: "completed")

      error = assert_raises(RuntimeError) { apply(migration, SolidObjects::Record.connection, :up) }
      assert_match(/Cannot add chk_so_effects_completed_at: 2 row\(s\)/, error.message)
      assert_equal "completed", first.reload.status
      assert_nil first.completed_at
      assert_equal "completed", second.reload.status
      assert_nil second.completed_at

      first.update!(completed_at: Time.current)
      second.update!(completed_at: Time.current)
      apply(migration, SolidObjects::Record.connection, :up)
    ensure
      SolidObjects::Effect.where(status: "completed", completed_at: nil).delete_all
      unless completed_at_check_present?
        apply(migration, SolidObjects::Record.connection, :up)
      end
    end

    assert_raises(ActiveRecord::StatementInvalid) { create_effect(status: "completed") }
  end

  test "refuses MySQL servers that parse CHECK constraints without enforcing them" do
    migration = migrations.fetch(migration_index)
    connection = mysql_connection_stub(version: "8.0.15")

    error = assert_raises(RuntimeError) { apply(migration, connection, :up) }
    assert_match(/MySQL 8\.0\.15/, error.message)
    assert_match(/8\.0\.16/, error.message)
    assert_equal 1, connection.version_queries
    refute connection.constraint_added
  end

  test "reads a two-component MySQL version as major.minor" do
    migration = migrations.fetch(migration_index)
    connection = mysql_connection_stub(version: "8.1")

    apply(migration, connection, :up)
    assert connection.constraint_added
  end

  test "accepts Aurora MySQL 3 even when VERSION reports an Aurora release" do
    migration = migrations.fetch(migration_index)
    connection = mysql_connection_stub(version: "8.0.mysql_aurora.3.05.2")

    apply(migration, connection, :up)
    assert connection.constraint_added
  end

  test "refuses Aurora MySQL 2" do
    migration = migrations.fetch(migration_index)
    connection = mysql_connection_stub(version: "5.7.mysql_aurora.2.11.2")

    error = assert_raises(RuntimeError) { apply(migration, connection, :up) }
    assert_match(/5\.7\.mysql_aurora\.2\.11\.2/, error.message)
    refute connection.constraint_added
  end

  private

  # @rbs () -> Array[singleton(ActiveRecord::Migration)]
  def migrations
    @migrations ||= SolidObjects::SchemaBootstrap.migrations
  end

  # @rbs () -> Integer
  def migration_index
    index = migrations.index do |migration|
      migration.instance_method(:up).source_location.first.end_with?(MIGRATION_FILE)
    end
    assert index, "#{MIGRATION_FILE} is not in db/migrate"
    index
  end

  # @rbs (singleton(ActiveRecord::Migration), untyped, Symbol) -> void
  def apply(migration_class, target, direction)
    migration = migration_class.new
    migration.define_singleton_method(:connection) { target }
    migration.migrate(direction)
  end

  # @rbs () -> bool
  def completed_at_check_present?
    SolidObjects::Record.connection.check_constraints(SolidObjects.table_name(:effects)).any? do |constraint|
      constraint.name == "chk_so_effects_completed_at"
    end
  end

  # @rbs (version: String) -> untyped
  def mysql_connection_stub(version:)
    Class.new do
      attr_reader :constraint_added

      define_method(:adapter_name) { "Mysql2" }
      define_method(:select_value) do |sql|
        @version_queries = (@version_queries || 0) + 1 if sql.match?(/VERSION/i)
        return version if sql.match?(/VERSION/i)

        0
      end
      define_method(:version_queries) { @version_queries || 0 }
      define_method(:add_check_constraint) { |*| @constraint_added = true }
      define_method(:remove_check_constraint) { |*| nil }
    end.new
  end

  # @rbs () -> SolidObjects::Process
  def create_process
    SolidObjects::ProcessRegistry.new.register(kind: "effect")
  end

  # @rbs () -> SolidObjects::Instance
  def create_instance
    SolidObjects::Instance.create!(actor_type: "effect-outbox-contract", actor_id: SecureRandom.uuid)
  end

  # The Mailbox owns the per-instance next_message_sequence counter, so test
  # messages go through it instead of a direct create the counter never sees.
  # @rbs (SolidObjects::Instance) -> SolidObjects::Message
  def create_message(instance)
    SolidObjects.database_adapter.transaction do
      SolidObjects::Mailbox.new.enqueue_in_transaction(
        reference: SolidObjects::Reference.new(actor_type: instance.actor_type, actor_id: instance.actor_id),
        operation: "start_contract_delivery",
        arguments: {},
        delivery_mode: "async",
        idempotency_key: SecureRandom.uuid
      )
    end
  end

  # @rbs (status: String, ?completed_at: Time?, ?claimed_by: String?, ?claimed_at: Time?, ?attempt_count: Integer, ?max_attempts: Integer, ?message: SolidObjects::Message?) -> SolidObjects::Effect
  def create_effect(status:, completed_at: nil, claimed_by: nil, claimed_at: nil, attempt_count: 0, max_attempts: 3, message: nil)
    message ||= create_message(create_instance)
    SolidObjects::Effect.create!(
      message:,
      instance: message.instance,
      effect_id: SecureRandom.uuid,
      name: "contract_effect",
      arguments: {},
      status:,
      max_attempts:,
      available_at: Time.current,
      completed_at:,
      claimed_by:,
      claimed_at:,
      attempt_count:
    )
  end
end
