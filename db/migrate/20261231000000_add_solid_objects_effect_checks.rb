# rbs_inline: enabled

# A completed effect is the runtime's receipt that the effect reached its
# final outcome, so completed_at is part of that receipt: the effect executor
# stamps it when a delivery completes, and the recovery coordinator stamps it
# when it retires an effect. The CHECK makes the database enforce the pairing
# so a hand-written or buggy write cannot leave a completed effect behind
# without its completion time.
#
# Rows completed without completed_at would block the migration. The
# migration counts them, reports the count, and asks the operator to fix
# those rows; it never rewrites or deletes data.
class AddSolidObjectsEffectChecks < ActiveRecord::Migration[7.1]
  COMPLETED_AT_CHECK = "status <> 'completed' OR completed_at IS NOT NULL"
  COMPLETED_AT_CHECK_NAME = "chk_so_effects_completed_at"

  # @rbs () -> void
  def up
    # Count violating rows first so the failure names a count and asks the
    # operator to repair them. The count needs a connection that answers
    # queries; non-queryable connection stubs (the schema-documentation
    # recorder) skip the guard and still add the constraint.
    if connection.respond_to?(:select_value)
      violations = connection.select_value(
        "SELECT COUNT(*) FROM #{table(:effects)} WHERE status = 'completed' AND completed_at IS NULL"
      ).to_i

      if violations.positive?
        raise "Cannot add #{COMPLETED_AT_CHECK_NAME}: #{violations} row(s) in #{table(:effects)} " \
              "are completed without completed_at. Fix those rows so every completed effect " \
              "records completed_at, then run the migration again. This migration does not " \
              "rewrite or delete data."
      end
    end

    add_check_constraint table(:effects), COMPLETED_AT_CHECK, name: COMPLETED_AT_CHECK_NAME
  end

  # @rbs () -> void
  def down
    remove_check_constraint table(:effects), name: COMPLETED_AT_CHECK_NAME
  end

  private

  # @rbs (Symbol) -> String
  def table(name)
    SolidObjects.table_name(name)
  end
end
