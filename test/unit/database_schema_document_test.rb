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

  private

  def assert_sections_match_created_tables
    created = created_tables
    documented = documented_tables

    undocumented = created - documented
    assert_empty undocumented, "#{PAGE} has no section for #{undocumented.join(", ")}"

    unknown = documented - created
    assert_empty unknown, "#{PAGE} has a section for #{unknown.join(", ")}, but no migration creates it"
  end

  def created_tables
    recorder = TableRecorder.new
    SolidObjects::SchemaBootstrap.migrations.each do |migration_class|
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
