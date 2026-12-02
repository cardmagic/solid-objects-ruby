# frozen_string_literal: true

require "database_test_helper"

# The migration drops six plain indexes that a unique index already covers and
# indexes dead_letters.retried_message_id. These tests run against the database
# under test, so every adapter in CI applies it, reverts it, and applies it again.
class IndexRefinementMigrationTest < ActiveSupport::TestCase
  MIGRATION_FILE = "20261202000000_refine_solid_objects_indexes.rb"
  RETRIED_MESSAGE_INDEX = "idx_so_dead_letters_retried_message"

  DROPPED_INDEXES = {
    "index_solid_objects_ready_messages_on_message_id" => { table: :ready_messages, columns: %w[message_id], unique: false },
    "index_solid_objects_claimed_messages_on_message_id" => { table: :claimed_messages, columns: %w[message_id], unique: false },
    "index_solid_objects_dead_letters_on_message_id" => { table: :dead_letters, columns: %w[message_id], unique: false },
    "index_solid_objects_broadcasts_on_message_id" => { table: :broadcasts, columns: %w[message_id], unique: false },
    "index_solid_objects_ready_messages_on_instance_id" => { table: :ready_messages, columns: %w[instance_id], unique: false },
    "index_solid_objects_claimed_messages_on_instance_id" => { table: :claimed_messages, columns: %w[instance_id], unique: false }
  }.freeze

  KEPT_INDEXES = {
    "idx_so_ready_message" => { table: :ready_messages, columns: %w[message_id], unique: true },
    "idx_so_claimed_message" => { table: :claimed_messages, columns: %w[message_id], unique: true },
    "idx_so_dead_letters_message" => { table: :dead_letters, columns: %w[message_id], unique: true },
    "idx_so_broadcasts_observable" => { table: :broadcasts, columns: %w[message_id observable_name], unique: true },
    "idx_so_ready_instance_sequence" => { table: :ready_messages, columns: %w[instance_id sequence], unique: true },
    "idx_so_claimed_instance" => { table: :claimed_messages, columns: %w[instance_id], unique: true },
    "index_solid_objects_effects_on_message_id" => { table: :effects, columns: %w[message_id], unique: false },
    "index_solid_objects_dead_letters_on_instance_id" => { table: :dead_letters, columns: %w[instance_id], unique: false }
  }.freeze

  test "an installed schema has the refined index set" do
    assert_refined_index_set
  end

  test "reverts to the earlier index set and applies again on the database under test" do
    installed = index_snapshot
    run_migration(:down)
    reverted = true

    assert_equal index_listing(reverted_snapshot(installed)), index_listing(index_snapshot)
    run_migration(:up)
    reverted = false

    assert_equal index_listing(installed), index_listing(index_snapshot)
    assert_refined_index_set
  ensure
    run_migration(:up) if reverted
  end

  test "every MySQL foreign key keeps a covering index after the drops" do
    skip "MySQL requires an index for each foreign key" unless database_family == :mysql

    assert_empty uncovered_foreign_keys
  end

  private

  def connection
    ActiveRecord::Base.connection
  end

  def assert_refined_index_set
    snapshot = index_snapshot

    DROPPED_INDEXES.each_key { |name| assert_not snapshot.key?(name), "#{name} is still present" }
    KEPT_INDEXES.each { |name, definition| assert_equal expected_index(definition), snapshot[name], name }
    retried_message_indexes = snapshot.values.select do |index|
      index[:table] == SolidObjects.table_name(:dead_letters) && index[:columns] == %w[retried_message_id]
    end
    assert_equal 1, retried_message_indexes.size, "dead_letters.retried_message_id needs exactly one index"
  end

  def expected_index(definition)
    definition.merge(table: SolidObjects.table_name(definition.fetch(:table)))
  end

  def reverted_snapshot(installed)
    restored = DROPPED_INDEXES.transform_values { |definition| expected_index(definition) }
    installed.except(RETRIED_MESSAGE_INDEX).merge(restored)
  end

  def index_snapshot
    solid_objects_tables.flat_map do |table|
      connection.indexes(table).map do |index|
        [ index.name, { table:, columns: Array(index.columns), unique: index.unique } ]
      end
    end.to_h
  end

  def index_listing(snapshot)
    snapshot.sort.map do |name, index|
      "#{index[:table]} #{name} (#{index[:columns].join(", ")}) unique=#{index[:unique]}"
    end.join("\n")
  end

  def uncovered_foreign_keys
    solid_objects_tables.flat_map do |table|
      index_columns = connection.indexes(table).map { |index| Array(index.columns) }
      index_columns << Array(connection.primary_key(table))
      foreign_key_columns = connection.foreign_keys(table).map { |foreign_key| Array(foreign_key.column) }
      uncovered = foreign_key_columns.reject do |columns|
        index_columns.any? { |candidate| candidate.first(columns.length) == columns }
      end
      uncovered.map { |columns| "#{table}.#{columns.join(",")}" }
    end
  end

  def solid_objects_tables
    prefix = SolidObjects.configuration.table_name_prefix
    connection.tables.select { |table| table.start_with?(prefix) }.sort
  end

  def run_migration(direction)
    migration_class = SolidObjects::SchemaBootstrap.migrations.find do |migration|
      migration.instance_method(:up).source_location.first.end_with?(MIGRATION_FILE)
    end
    assert migration_class, "#{MIGRATION_FILE} is not in db/migrate"
    migration_class.new.migrate(direction)
  end
end
