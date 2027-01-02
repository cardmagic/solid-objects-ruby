# frozen_string_literal: true

require "test_helper"
require "solid_objects/schema_bootstrap"

class DatabaseSchemaDocumentTest < ActiveSupport::TestCase
  ROOT = File.expand_path("../..", __dir__)
  PAGE = "docs/database-schema.md"

  class UnrecordedTableChange < StandardError; end

  class TableRecorder
    attr_reader :tables

    def initialize
      @tables = []
    end

    def adapter_name
      "SQLite"
    end

    def select_value(_sql)
      0
    end

    def create_table(name, **)
      tables << name.to_s
    end

    def drop_table(*names, **)
      names.each { |name| tables.delete(name.to_s) }
    end

    def rename_table(name, new_name, **)
      index = tables.index(name.to_s)
      raise UnrecordedTableChange, "cannot rename #{name}, because no earlier migration creates it" unless index

      tables[index] = new_name.to_s
    end

    def respond_to_missing?(name, *)
      ActiveRecord::ConnectionAdapters::SchemaStatements.method_defined?(name) || super
    end

    def method_missing(name, *arguments)
      return super unless respond_to_missing?(name)
      return unless name.end_with?("_table")

      raise UnrecordedTableChange, "TableRecorder does not record #{name}(#{arguments.map(&:inspect).join(", ")})"
    end
  end

  test "the page has one section for each table under the default prefix" do
    assert_sections_match_created_tables
  end

  test "the page has one section for each table under a configured prefix" do
    SolidObjects.configuration.table_name_prefix = "custom_objects_"

    assert_sections_match_created_tables
  end

  test "a table that a later migration drops or renames is not a created table" do
    later_migration = Class.new(ActiveRecord::Migration[7.1]) do
      def change
        create_table SolidObjects.table_name(:temporary_rows)
        create_table SolidObjects.table_name(:spare_rows)
        drop_table SolidObjects.table_name(:temporary_rows)
        drop_table SolidObjects.table_name(:spare_rows)
        create_table SolidObjects.table_name(:old_rows)
        rename_table SolidObjects.table_name(:old_rows), SolidObjects.table_name(:new_rows)
      end
    end

    assert_equal [ "new_rows" ], created_tables([ later_migration ])
  end

  test "a table that a migration creates in up is a created table" do
    later_migration = Class.new(ActiveRecord::Migration[7.1]) do
      def up
        create_table SolidObjects.table_name(:upward_rows)
      end
    end

    assert_equal [ "upward_rows" ], created_tables([ later_migration ])
  end

  test "a table call that the recorder does not record fails and names the tables" do
    later_migration = Class.new(ActiveRecord::Migration[7.1]) do
      def change
        create_join_table SolidObjects.table_name(:instances), SolidObjects.table_name(:tags)
      end
    end

    error = assert_raises(UnrecordedTableChange) { created_tables([ later_migration ]) }
    assert_includes error.message, "create_join_table"
    assert_includes error.message, SolidObjects.table_name(:tags)
  end

  test "a rename of a table that no migration creates fails and names the table" do
    later_migration = Class.new(ActiveRecord::Migration[7.1]) do
      def change
        rename_table SolidObjects.table_name(:unknown_rows), SolidObjects.table_name(:new_rows)
      end
    end

    error = assert_raises(UnrecordedTableChange) { created_tables([ later_migration ]) }
    assert_includes error.message, SolidObjects.table_name(:unknown_rows)
  end

  test "a created table with no section fails and names the table" do
    page = page_text.sub("### `redrives`\n", "")

    error = assert_raises(Minitest::Assertion) { assert_sections_match_created_tables(page:) }
    assert_includes error.message, "has no section for redrives"
  end

  test "a section for a table that no migration creates fails and names the table" do
    page = page_text.sub("## Tables\n", "## Tables\n\n### `phantom_rows`\n")

    error = assert_raises(Minitest::Assertion) { assert_sections_match_created_tables(page:) }
    assert_includes error.message, "has a section for phantom_rows"
  end

  private

  def assert_sections_match_created_tables(page: page_text)
    created = created_tables
    documented = documented_tables(page)

    undocumented = created - documented
    assert_empty undocumented, "#{PAGE} has no section for #{undocumented.join(", ")}"

    unknown = documented - created
    assert_empty unknown, "#{PAGE} has a section for #{unknown.join(", ")}, but no migration creates it"
  end

  def created_tables(migration_classes = SolidObjects::SchemaBootstrap.migrations)
    recorder = TableRecorder.new
    migration_classes.each do |migration_class|
      migration = migration_class.new
      migration.suppress_messages { migration.exec_migration(recorder, :up) }
    end
    prefix = SolidObjects.configuration.table_name_prefix
    recorder.tables.map { |name| name.delete_prefix(prefix) }
  end

  def page_text
    File.read(File.join(ROOT, PAGE))
  end

  def documented_tables(page)
    tables_section = page[/^## Tables\n(.*?)(?=^## )/m, 1].to_s
    tables_section.scan(/^### `([a-z_]+)`$/).flatten
  end
end
