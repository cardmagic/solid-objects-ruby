# frozen_string_literal: true

require "database_test_helper"

# A plain index whose columns already lead a unique index on the same table is
# a second b-tree for one access path. Every insert and delete maintains both,
# and every query that can use the plain index can use the unique one instead.
class RedundantIndexTest < ActiveSupport::TestCase
  # These two plain indexes are known duplicates of a unique index. They are
  # left for a possible follow-up, so this list must name each one exactly.
  ALLOWED_REDUNDANT_INDEXES = %w[
    index_solid_objects_messages_on_instance_id
    index_solid_objects_reminders_on_instance_id
  ].freeze

  test "no plain index repeats the leading columns of a unique index" do
    assert_empty redundant_index_names - ALLOWED_REDUNDANT_INDEXES,
      "drop the plain index and let the unique index serve its queries"
  end

  test "every allowed redundant index still exists and is still redundant" do
    assert_empty ALLOWED_REDUNDANT_INDEXES - redundant_index_names,
      "remove the entry from ALLOWED_REDUNDANT_INDEXES"
  end

  test "two unique indexes that share a leading column are not redundant" do
    unique_indexes = connection.indexes(SolidObjects.table_name(:messages)).select(&:unique)
    leading_columns = unique_indexes.to_h { |index| [ index.name, index.columns.first ] }

    assert_equal "instance_id", leading_columns.fetch("idx_so_messages_instance_sequence")
    assert_equal "instance_id", leading_columns.fetch("idx_so_messages_idempotency")
    assert_not_includes redundant_index_names, "idx_so_messages_instance_sequence"
    assert_not_includes redundant_index_names, "idx_so_messages_idempotency"
  end

  private

  def connection
    ActiveRecord::Base.connection
  end

  def redundant_index_names
    solid_objects_tables.flat_map { |table| redundant_indexes(connection.indexes(table)) }.map(&:name).sort
  end

  def redundant_indexes(indexes)
    unique_indexes = indexes.select(&:unique)
    indexes.reject(&:unique).select do |index|
      columns = Array(index.columns)
      unique_indexes.any? { |unique_index| Array(unique_index.columns).first(columns.length) == columns }
    end
  end

  def solid_objects_tables
    prefix = SolidObjects.configuration.table_name_prefix
    connection.tables.select { |table| table.start_with?(prefix) }
  end
end
