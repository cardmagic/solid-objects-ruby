# rbs_inline: enabled

class AddSolidObjectsReminderRunHistory < ActiveRecord::Migration[7.1]
  # @rbs () -> void
  def up
    add_column reminders_table, :last_run_at, :datetime, precision: 6
    add_column reminders_table, :error_class, :string, limit: 191
    remove_check_constraint reminders_table, name: "chk_so_reminders_missed"
    add_check_constraint reminders_table,
      "missed_policy IN ('latest', 'all', 'skip')",
      name: "chk_so_reminders_missed"
  end

  # @rbs () -> void
  def down
    remove_check_constraint reminders_table, name: "chk_so_reminders_missed"
    add_check_constraint reminders_table,
      "missed_policy IN ('latest', 'all')",
      name: "chk_so_reminders_missed"
    remove_column reminders_table, :error_class
    remove_column reminders_table, :last_run_at
  end

  private

  # @rbs () -> String
  def reminders_table
    SolidObjects.table_name(:reminders)
  end
end
