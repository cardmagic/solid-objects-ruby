# frozen_string_literal: true

require "test_helper"
require "solid_objects/schema_bootstrap"

class DatabaseSchemaDocumentTest < ActiveSupport::TestCase
  ROOT = File.expand_path("../..", __dir__)
  PAGE = "docs/database-schema.md"

  class TableRecorder
    attr_reader :tables

    def initialize
      @tables = []
    end

    def adapter_name
      "SQLite"
    end

    def create_table(name, **)
      tables << name.to_s
    end

    def drop_table(*names, **)
      names.each { |name| tables.delete(name.to_s) }
    end

    def rename_table(name, new_name, **)
      tables[tables.index(name.to_s)] = new_name.to_s
    end

    def respond_to_missing?(*)
      true
    end

    def method_missing(*)
      nil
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
        drop_table SolidObjects.table_name(:temporary_rows), SolidObjects.table_name(:spare_rows)
        create_table SolidObjects.table_name(:old_rows)
        rename_table SolidObjects.table_name(:old_rows), SolidObjects.table_name(:new_rows)
      end
    end

    assert_equal [ "new_rows" ], created_tables([ later_migration ])
  end

  private

  def assert_sections_match_created_tables
    created = created_tables
    documented = documented_tables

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

  def documented_tables
    page = File.read(File.join(ROOT, PAGE))
    tables_section = page[/^## Tables\n(.*?)(?=^## )/m, 1].to_s
    tables_section.scan(/^### `([a-z_]+)`$/).flatten
  end
end
