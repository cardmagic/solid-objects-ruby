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
#
# MySQL 8.0.0 through 8.0.15 parse CHECK constraints and then ignore them, so
# this migration refuses those servers. Enforcement starts at MySQL 8.0.16.
# Aurora MySQL 3 reports VERSION() as 8.0.mysql_aurora.<aurora-release> and
# enforces CHECK constraints, so that leading 8.0 is accepted.
class AddSolidObjectsEffectChecks < ActiveRecord::Migration[7.1]
  COMPLETED_AT_CHECK = "status <> 'completed' OR completed_at IS NOT NULL"
  COMPLETED_AT_CHECK_NAME = "chk_so_effects_completed_at"
  MYSQL_CHECK_ENFORCEMENT_VERSION = Gem::Version.new("8.0.16")
  AURORA_MYSQL_CHECK_VERSION = Gem::Version.new("8.0")

  # @rbs () -> void
  def up
    refuse_mysql_without_check_enforcement

    # Count violating rows first so the failure names a count and asks the
    # operator to repair them. The count needs a connection that answers
    # queries; non-queryable connection stubs (the schema-documentation
    # recorder) skip the guard and still add the constraint.
    violations = completed_without_timestamp_count
    if violations.positive?
      raise "Cannot add #{COMPLETED_AT_CHECK_NAME}: #{violations} row(s) in #{table(:effects)} " \
            "are completed without completed_at. Fix those rows so every completed effect " \
            "records completed_at, then run the migration again. This migration does not " \
            "rewrite or delete data."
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

  # @rbs () -> Integer
  def completed_without_timestamp_count
    return 0 unless connection.respond_to?(:select_value)

    connection.select_value(
      "SELECT COUNT(*) FROM #{table(:effects)} WHERE status = 'completed' AND completed_at IS NULL"
    ).to_i
  end

  # @rbs () -> void
  def refuse_mysql_without_check_enforcement
    return unless mysql_connection?
    return if mysql_enforces_check_constraints?

    raise "Cannot add #{COMPLETED_AT_CHECK_NAME}: MySQL #{mysql_version_string} parses CHECK constraints " \
          "but does not enforce them. Upgrade to MySQL 8.0.16 or newer, then run the migration again."
  end

  # @rbs () -> bool
  def mysql_connection?
    connection.respond_to?(:adapter_name) && connection.adapter_name.to_s.match?(/mysql|trilogy/i)
  end

  # @rbs () -> bool
  def mysql_enforces_check_constraints?
    raw = mysql_version_string
    return aurora_enforces_check_constraints?(raw) if raw.match?(/aurora/i)

    parse_mysql_version(raw) >= MYSQL_CHECK_ENFORCEMENT_VERSION
  end

  # Aurora MySQL 3 is MySQL 8.0 compatible and enforces CHECK constraints.
  # Its VERSION() string appends the Aurora release after mysql_aurora, so the
  # community 8.0.16 patch number is not present.
  # @rbs (String) -> bool
  def aurora_enforces_check_constraints?(raw)
    leading = raw[/\A\d+\.\d+/]
    return false unless leading

    Gem::Version.new(leading) >= AURORA_MYSQL_CHECK_VERSION
  end

  # @rbs () -> String
  def mysql_version_string
    raw = if connection.respond_to?(:select_value)
      connection.select_value("SELECT VERSION()")
    elsif connection.respond_to?(:database_version)
      connection.database_version
    end
    raw.to_s
  end

  # Rails MySQL adapters have reported database_version as a dotted string and
  # as a packed integer such as 80015. SELECT VERSION() is a dotted string,
  # sometimes with a distribution suffix. The match is anchored so a later
  # dotted number, such as an Aurora release, is not read as the MySQL version.
  # @rbs (untyped) -> Gem::Version
  def parse_mysql_version(raw)
    text = raw.to_s
    dotted = text[/\A\d+\.\d+\.\d+/]
    return Gem::Version.new(dotted) if dotted

    packed = text.to_i
    Gem::Version.new("#{packed / 10_000}.#{(packed / 100) % 100}.#{packed % 100}")
  end
end
