# frozen_string_literal: true

require "database_test_helper"
require "tmpdir"

class RedundantIndexScratch < ActiveRecord::Base
  self.abstract_class = true
end

class RedundantIndexFresh < ActiveRecord::Base
  self.abstract_class = true
end

# A plain index whose leading columns already lead a unique index on the same
# table is a second b-tree for one access path, and every write maintains both.
class RedundantIndexSchemaTest < ActiveSupport::TestCase
  MIGRATION_FILE = "20261202000000_drop_redundant_solid_objects_indexes.rb"

  # Known duplicates that a possible follow-up may drop. They are allowlisted
  # rather than dropped, and the test fails if one disappears so the list
  # cannot go stale.
  ALLOWLIST = {
    "index_solid_objects_messages_on_instance_id" => "idx_so_messages_instance_sequence",
    "index_solid_objects_reminders_on_instance_id" => "idx_so_reminders_name"
  }.freeze

  DROPPED = {
    "ready_messages" => %w[message_id instance_id],
    "claimed_messages" => %w[message_id instance_id],
    "dead_letters" => %w[message_id],
    "broadcasts" => %w[message_id]
  }.freeze

  KEPT_UNIQUE = %w[
    idx_so_ready_message idx_so_claimed_message idx_so_dead_letters_message
    idx_so_broadcasts_observable idx_so_ready_instance_sequence idx_so_claimed_instance
  ].freeze

  test "no plain index repeats the leading columns of a unique index" do
    offenders = redundant_indexes(connection).reject { |index| ALLOWLIST.key?(index.name) }

    assert_empty offenders.map(&:name)
  end

  test "every allowlisted index still exists" do
    names = all_indexes(connection).map(&:name)

    assert_empty ALLOWLIST.keys - names
  end

  test "two unique indexes sharing a leading column are not redundant" do
    names = indexes_of(connection, :messages).map(&:name)

    assert_includes names, "idx_so_messages_instance_sequence"
    assert_includes names, "idx_so_messages_idempotency"
    refute_includes redundant_indexes(connection).map(&:name), "idx_so_messages_idempotency"
  end

  test "the detector flags a plain index covered by a unique index" do
    Dir.mktmpdir do |directory|
      RedundantIndexScratch.establish_connection(adapter: "sqlite3", database: File.join(directory, "d.sqlite3"))
      scratch = RedundantIndexScratch.connection
      scratch.create_table(:things) do |table|
        table.integer :a
        table.integer :b
      end
      scratch.add_index :things, :a, name: "plain_a"
      scratch.add_index :things, [ :a, :b ], unique: true, name: "unique_ab"

      assert_equal [ "plain_a" ], redundant_indexes(scratch, tables: [ "things" ]).map(&:name)
    ensure
      RedundantIndexScratch.remove_connection
    end
  end

  test "the six covered indexes are gone, their unique indexes and the two required plain indexes stay" do
    assert_final_index_set(connection)
  end

  test "dead_letters.retried_message_id has exactly one index" do
    assert_equal 1, retried_message_indexes(connection).size
  end

  test "every message and instance foreign key still has a covering index" do
    assert_empty uncovered_foreign_keys(connection, columns: %w[message_id instance_id])
  end

  # MySQL refuses a foreign key without a covering index, and creates one for
  # a key that has none. SQLite and PostgreSQL leave a few keys (the claimed_by
  # columns) unindexed outside this change, so the full check is MySQL's.
  test "on MySQL every foreign key has a covering index" do
    skip "only MySQL requires foreign key coverage" unless database_family == :mysql

    assert_empty uncovered_foreign_keys(connection)
  end

  test "down restores the six indexes and removes the added one, and up reapplies" do
    migration_class = migrations.fetch(migration_index)
    apply(migration_class, connection, :down)
    begin
      DROPPED.each do |table, columns|
        columns.each { |column| assert_includes index_names(connection, table), plain_name(table, column) }
      end
      assert_empty uncovered_foreign_keys(connection, columns: %w[message_id instance_id])
    ensure
      apply(migration_class, connection, :up)
    end
    assert_final_index_set(connection)
  end

  test "an upgrade of an installed schema ends in the same index set as a fresh install" do
    Dir.mktmpdir do |directory|
      RedundantIndexScratch.establish_connection(adapter: "sqlite3", database: File.join(directory, "u.sqlite3"))
      scratch = RedundantIndexScratch.connection
      migrations.first(migration_index).each { |migration| apply(migration, scratch, :up) }
      DROPPED.each do |table, columns|
        columns.each { |column| assert_includes index_names(scratch, table), plain_name(table, column) }
      end
      assert_empty retried_message_indexes(scratch)

      apply(migrations.fetch(migration_index), scratch, :up)

      assert_final_index_set(scratch)
      assert_equal signature(fresh_sqlite_install(directory)), signature(scratch)
    ensure
      RedundantIndexScratch.remove_connection
      RedundantIndexFresh.remove_connection
    end
  end

  private

  def connection
    SolidObjects::Record.connection
  end

  def migrations
    @migrations ||= SolidObjects::SchemaBootstrap.migrations
  end

  def migration_index
    index = migrations.index { |migration| migration.instance_method(:up).source_location.first.end_with?(MIGRATION_FILE) }
    assert index, "#{MIGRATION_FILE} is not in db/migrate"
    index
  end

  def apply(migration_class, target, direction)
    migration = migration_class.new
    migration.define_singleton_method(:connection) { target }
    migration.migrate(direction)
  end

  def table_names(target)
    prefix = SolidObjects.table_name("")
    target.tables.select { |name| name.start_with?(prefix) }
  end

  def indexes_of(target, table)
    target.indexes(SolidObjects.table_name(table))
  end

  def index_names(target, table)
    indexes_of(target, table).map(&:name)
  end

  def all_indexes(target, tables: table_names(target))
    tables.flat_map { |table| target.indexes(table) }
  end

  def plain_name(table, column)
    "index_#{SolidObjects.table_name(table)}_on_#{column}"
  end

  def redundant_indexes(target, tables: table_names(target))
    tables.flat_map do |table|
      indexes = target.indexes(table)
      uniques = indexes.select(&:unique)
      indexes.reject(&:unique).select do |index|
        uniques.any? { |unique| unique.columns.first(index.columns.size) == index.columns }
      end
    end
  end

  def retried_message_indexes(target)
    indexes_of(target, :dead_letters).select { |index| index.columns == [ "retried_message_id" ] }
  end

  def uncovered_foreign_keys(target, columns: nil)
    table_names(target).flat_map do |table|
      indexes = target.indexes(table)
      keys = target.foreign_keys(table)
      keys = keys.select { |foreign_key| columns.include?(foreign_key.column) } if columns
      keys.reject do |foreign_key|
        key_columns = Array(foreign_key.column)
        indexes.any? { |index| index.columns.first(key_columns.size) == key_columns }
      end.map { |foreign_key| "#{table}.#{foreign_key.column}" }
    end
  end

  def assert_final_index_set(target)
    DROPPED.each do |table, columns|
      columns.each { |column| refute_includes index_names(target, table), plain_name(table, column) }
    end
    names = all_indexes(target).map(&:name)
    KEPT_UNIQUE.each { |name| assert_includes names, name }
    assert_includes names, plain_name(:effects, :message_id)
    assert_includes names, plain_name(:dead_letters, :instance_id)
    assert_equal 1, retried_message_indexes(target).size
    assert_empty uncovered_foreign_keys(target, columns: %w[message_id instance_id])
  end

  # Both sides are SQLite: a MySQL database adds indexes for foreign keys that
  # SQLite does not, so the live connection is not comparable with a scratch one.
  def fresh_sqlite_install(directory)
    RedundantIndexFresh.establish_connection(adapter: "sqlite3", database: File.join(directory, "f.sqlite3"))
    fresh = RedundantIndexFresh.connection
    SolidObjects::SchemaBootstrap.install(connection: fresh)
    fresh
  end

  def signature(target)
    all_indexes(target).map { |index| [ index.table, index.columns, index.unique ] }.sort_by(&:inspect)
  end
end
