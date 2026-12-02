# frozen_string_literal: true

require "database_test_helper"
require "tmpdir"

class ReminderRunHistoryMigrationScratch < ActiveRecord::Base
  self.abstract_class = true
end

# The skip policy and the run history arrive in a migration of their own, so
# an installation that already has the earlier schema must be able to apply it
# without losing the reminders it already holds.
class ReminderRunHistoryMigrationTest < ActiveSupport::TestCase
  MIGRATION_FILE = "20261130000000_add_solid_objects_reminder_run_history.rb"

  test "upgrades an installed schema and keeps its latest and all reminders" do
    Dir.mktmpdir do |directory|
      ReminderRunHistoryMigrationScratch.establish_connection(
        adapter: "sqlite3",
        database: File.join(directory, "upgrade.sqlite3")
      )
      connection = ReminderRunHistoryMigrationScratch.connection
      migrations = SolidObjects::SchemaBootstrap.migrations
      index = migrations.index { |migration| migration.instance_method(:up).source_location.first.end_with?(MIGRATION_FILE) }
      assert index, "#{MIGRATION_FILE} is not in db/migrate"
      migrations.first(index).each { |migration| apply(migration, connection) }
      instance_id = insert_instance(connection)
      insert_reminder(connection, instance_id, "latest")
      insert_reminder(connection, instance_id, "all")
      assert_raises(ActiveRecord::StatementInvalid) { insert_reminder(connection, instance_id, "skip") }

      apply(migrations.fetch(index), connection)

      reminders = SolidObjects.table_name(:reminders)
      assert_equal [ %w[all all], %w[latest latest] ],
        connection.select_rows("SELECT name, missed_policy FROM #{reminders} ORDER BY name")
      assert_equal [ [ nil, nil ] ] * 2,
        connection.select_rows("SELECT last_run_at, error_class FROM #{reminders}")
      insert_reminder(connection, instance_id, "skip")
      assert_raises(ActiveRecord::StatementInvalid) { insert_reminder(connection, instance_id, "never") }
    ensure
      ReminderRunHistoryMigrationScratch.remove_connection
    end
  end

  private

  def apply(migration_class, connection)
    migration = migration_class.new
    migration.define_singleton_method(:connection) { connection }
    migration.migrate(:up)
  end

  def insert_instance(connection)
    connection.insert(<<~SQL)
      INSERT INTO #{SolidObjects.table_name(:instances)}
        (actor_type, actor_id, state, state_version, created_at, updated_at)
      VALUES ('upgrade', 'one', '{}', 1, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
    SQL
  end

  def insert_reminder(connection, instance_id, policy)
    connection.insert(<<~SQL)
      INSERT INTO #{SolidObjects.table_name(:reminders)}
        (instance_id, actor_type, actor_id, name, operation, arguments, next_run_at,
         interval_seconds, missed_policy, created_at, updated_at)
      VALUES (#{instance_id}, 'upgrade', 'one', '#{policy}', 'tick', '{}', CURRENT_TIMESTAMP,
        60, '#{policy}', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
    SQL
  end
end
