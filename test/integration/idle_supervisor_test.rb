# frozen_string_literal: true

require "test_helper"
require "json"
require "open3"
require "sqlite3"
require "tmpdir"

class IdleSupervisorTest < ActiveSupport::TestCase
  DUMMY_ROOT = File.expand_path("../dummy", __dir__)
  BOOT_SECONDS = 30
  IDLE_SECONDS = 3
  SHUTDOWN_TIMEOUT = SolidObjects::Configuration.new.shutdown_timeout
  NO_ROLES = { "SOLID_OBJECTS_DUMMY_NO_ROLES" => "1" }.freeze
  ZERO_ROLE_OPTIONS = %w[--workers 0 --effect-workers 0 --broadcast-workers 0 --reminder-schedulers 0].freeze
  WORK_TABLES = %w[
    instances messages ready_messages claimed_messages reminders effects broadcasts dead_letters processes
  ].freeze

  test "start --idle stays up with no roles and exits with status 0 on TERM" do
    with_database do |directory, database|
      install_schema(database)
      idle = start_process(directory, database, "idle", "--idle", extra_environment: NO_ROLES)
      wait_until_started(idle)

      assert_still_running(idle)
      assert_status_lists_no_process(database)
      assert_stops_cleanly(idle, "TERM")
    end
  end

  test "start --idle exits with status 0 on INT" do
    with_database do |directory, database|
      install_schema(database)
      idle = start_process(directory, database, "idle", "--idle", extra_environment: NO_ROLES)
      wait_until_started(idle)

      assert_still_running(idle)
      assert_stops_cleanly(idle, "INT")
    end
  end

  test "allow_idle_supervisor boots the app with four zero role counts and claims no due work" do
    with_database do |directory, database|
      run_script(database, "prepare_idle_work.rb")
      before = snapshot(database)
      idle = start_process(
        directory, database, "idle",
        extra_environment: NO_ROLES.merge("SOLID_OBJECTS_DUMMY_ALLOW_IDLE" => "1")
      )
      wait_until_started(idle)

      assert_still_running(idle)
      assert_stops_cleanly(idle, "TERM")
      assert_equal before, snapshot(database), "the idle process changed a message, reminder, effect, or broadcast"
      assert_empty events(idle).grep(/\Asolid_objects\.(message|effect|broadcast|reminder)\./)
    end
  end

  test "four zero role counts without the idle opt-in still fail at boot" do
    with_database do |directory, database|
      install_schema(database)
      process = start_process(directory, database, "rejected", extra_environment: NO_ROLES)

      status = wait_for_exit(process, BOOT_SECONDS)

      refute status.success?, log(process)
      assert_includes log(process), "at least one runtime component must be configured (ArgumentError)"
    end
  end

  test "an idle process still runs retention pruning and redrive advancement" do
    with_database do |directory, database|
      run_script(database, "prepare_idle_housekeeping.rb")
      idle = start_process(directory, database, "idle", "--idle", extra_environment: NO_ROLES)

      wait_until("the idle process did not prune the expired message or finish the redrive", idle) do
        query(database, "SELECT status FROM solid_objects_redrives").map { |row| row.fetch("status") } == [ "completed" ] &&
          query(database, "SELECT sequence FROM solid_objects_messages").map { |row| row.fetch("sequence") } == [ 2 ]
      end
      assert_equal [ "pending" ], query(database, "SELECT status FROM solid_objects_effects").map { |row| row.fetch("status") }
      assert_stops_cleanly(idle, "TERM")
    end
  end

  test "an idle process beside a process with roles does not disturb its claims" do
    with_database do |directory, database|
      run_script(database, "enqueue_fencing_counter.rb", "beside-idle", "5")
      idle = start_process(directory, database, "idle", "--idle", *ZERO_ROLE_OPTIONS)
      wait_until_started(idle)
      assert_still_running(idle)
      assert_equal 5, query(database, "SELECT COUNT(*) AS count FROM solid_objects_ready_messages").first.fetch("count")
      worker = start_process(
        directory, database, "worker",
        "--environment", File.join(DUMMY_ROOT, "fencing_supervisor.rb"),
        "--workers", "1", "--effect-workers", "0", "--broadcast-workers", "0", "--reminder-schedulers", "0",
        extra_environment: { "SOLID_OBJECTS_FENCING_EVENTS" => File.join(directory, "worker.fencing") }
      )

      wait_until("the worker did not complete every message", idle, worker) do
        query(database, "SELECT COUNT(*) AS count FROM solid_objects_messages WHERE completed_at IS NOT NULL")
          .first.fetch("count") == 5
      end

      assert_equal [ 1 ] * 5, query(database, "SELECT attempt_count FROM solid_objects_messages ORDER BY sequence")
        .map { |row| row.fetch("attempt_count") }, "each message ran once"
      assert_equal({ "count" => 5 }, JSON.parse(query(database, "SELECT state FROM solid_objects_instances").first.fetch("state")))
      assert_empty events(idle).grep(/\Asolid_objects\.message\./), "the idle process touched a message"
      assert_stops_cleanly(worker, "TERM")
      assert_stops_cleanly(idle, "TERM")
    end
  end

  private

  def with_database
    Dir.mktmpdir("solid_objects_idle_") do |directory|
      @processes = []
      yield directory, File.join(directory, "idle.sqlite3")
    ensure
      @processes.each { |process| terminate(process) }
    end
  end

  def environment(database, extra_environment = {})
    {
      "BUNDLE_GEMFILE" => bundle_gemfile,
      "RAILS_ENV" => "test",
      "SOLID_OBJECTS_DUMMY_DATABASE" => database,
      "SOLID_OBJECTS_DUMMY_BUSY_TIMEOUT" => "500"
    }.merge(extra_environment)
  end

  def install_schema(database)
    run_script(database, "install_schema.rb")
  end

  def run_script(database, script, *arguments)
    output, status = Open3.capture2e(environment(database), Gem.ruby, script, *arguments, chdir: DUMMY_ROOT)
    assert status.success?, output
  end

  def start_process(directory, database, name, *arguments, extra_environment: {})
    events_path = File.join(directory, "#{name}.events")
    log_path = File.join(directory, "#{name}.log")
    pid = Process.spawn(
      environment(database, extra_environment.merge("SOLID_OBJECTS_DUMMY_EVENTS" => events_path)),
      "bundle", "exec", "solid_objects", "start", *arguments,
      chdir: DUMMY_ROOT, out: [ log_path, "w" ], err: [ :child, :out ]
    )
    { name:, pid:, events: events_path, log: log_path, status: nil }.tap { |process| @processes << process }
  end

  def wait_until_started(process)
    wait_until("the #{process.fetch(:name)} process did not start", process) do
      events(process).include?("solid_objects.supervisor.started")
    end
  end

  def wait_until(failure, *processes)
    deadline = monotonic_now + BOOT_SECONDS
    until yield
      processes.each { |process| refute exited?(process), "#{failure}: #{log(process)}" }
      flunk("#{failure} within #{BOOT_SECONDS} seconds:\n#{processes.map { |process| log(process) }.join("\n")}") if monotonic_now > deadline

      sleep 0.05
    end
  end

  def assert_still_running(process)
    deadline = monotonic_now + IDLE_SECONDS
    sleep 0.1 until exited?(process) || monotonic_now > deadline
    refute exited?(process), "the idle process exited without a signal:\n#{log(process)}"
  end

  def assert_stops_cleanly(process, signal)
    Process.kill(signal, process.fetch(:pid))
    started_at = monotonic_now
    status = wait_for_exit(process, SHUTDOWN_TIMEOUT)
    elapsed = monotonic_now - started_at

    assert status, "the process did not exit within #{SHUTDOWN_TIMEOUT} seconds of #{signal}:\n#{log(process)}"
    assert status.success?, "the process exited with #{status.inspect} after #{signal}:\n#{log(process)}"
    assert_operator elapsed, :<, SHUTDOWN_TIMEOUT
  end

  def assert_status_lists_no_process(database)
    output, error_output, status = Open3.capture3(
      environment(database, "SOLID_OBJECTS_DUMMY_ALLOW_ADMINISTRATION" => "1"),
      "bundle", "exec", "solid_objects", "status",
      chdir: DUMMY_ROOT
    )

    assert status.success?, error_output
    assert_equal [], JSON.parse(output), "an idle process registers no process record"
  end

  def wait_for_exit(process, timeout)
    deadline = monotonic_now + timeout
    sleep 0.05 until exited?(process) || monotonic_now > deadline
    process.fetch(:status)
  end

  def exited?(process)
    return true if process.fetch(:status)

    pid, status = Process.wait2(process.fetch(:pid), Process::WNOHANG)
    process[:status] = status if pid
    !pid.nil?
  end

  def terminate(process)
    return if exited?(process)

    Process.kill("KILL", process.fetch(:pid))
    Process.wait(process.fetch(:pid))
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  end

  def events(process)
    return [] unless File.exist?(process.fetch(:events))

    File.readlines(process.fetch(:events), chomp: true)
  end

  def log(process)
    contents = File.exist?(process.fetch(:log)) ? File.read(process.fetch(:log)) : ""
    "#{process.fetch(:name)} process log:\n#{contents}"
  end

  def snapshot(database)
    WORK_TABLES.to_h do |table|
      [ table, query(database, "SELECT * FROM solid_objects_#{table}").sort_by(&:inspect) ]
    end
  end

  def query(database, sql)
    connection = SQLite3::Database.new(database, readonly: true, results_as_hash: true)
    connection.busy_timeout = 500
    connection.execute(sql)
  ensure
    connection&.close
  end

  def monotonic_now
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
