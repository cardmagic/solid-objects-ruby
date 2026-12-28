# frozen_string_literal: true

require "test_helper"
require "json"
require "sqlite3"
require "tmpdir"

class TwoSupervisorFencingTest < ActiveSupport::TestCase
  DUMMY_ROOT = File.expand_path("../dummy", __dir__)
  ACTOR_ID = "fencing-recipe"
  MESSAGE_COUNT = 3
  WAIT_SECONDS = 20
  SHUTDOWN_SECONDS = 15
  PAUSE_IN_FIRST_TURN = { "SOLID_OBJECTS_FENCING_PAUSE" => "1" }.freeze

  test "a supervisor paused past its lease cannot commit after a second supervisor takes over" do
    Dir.mktmpdir("solid_objects_fencing_") do |directory|
      database = File.join(directory, "fencing.sqlite3")
      supervisors = []
      begin
        enqueue(directory, database)

        first = start_supervisor(directory, database, "first", extra_environment: PAUSE_IN_FIRST_TURN)
        supervisors << first
        wait_until("the first supervisor did not stop itself in its first turn", supervisors) { stopped?(first) }

        second = start_supervisor(directory, database, "second")
        supervisors << second
        wait_until("the second supervisor did not complete every message", supervisors) do
          completed_message_count(database) == MESSAGE_COUNT
        end

        resume(first)
        wait_until("the first supervisor did not finish its paused turn", supervisors) do
          events(first, "solid_objects.activation.lost", "solid_objects.message.completed").any?
        end

        supervisors.each { |supervisor| assert stop(supervisor), log(supervisor) }

        instance = read_instance(database)
        assert_equal({ "count" => MESSAGE_COUNT }, JSON.parse(instance.fetch("state")),
          "the persisted state is the state the second supervisor wrote")
        assert_equal MESSAGE_COUNT, instance.fetch("state_revision")

        messages = read_messages(database)
        assert_equal [ [ 1, 2 ], [ 2, 1 ], [ 3, 1 ] ],
          messages.map { |message| [ message.fetch("sequence"), message.fetch("attempt_count") ] },
          "the paused turn runs a second time, and every later message runs once"
        assert messages.all? { |message| message.fetch("completed_at") && message.fetch("error").nil? },
          "every message completed without an error"
        assert_equal [ 0, 0, 0 ], leftover_counts(database),
          "no ready, claimed, or dead-lettered message remains"

        assert_equal [ [ messages.first.fetch("id"), 1 ] ],
          events(first, "solid_objects.activation.lost").map { |event| event.values_at("message_id", "attempt") },
          "the late commit of attempt 1 in the first supervisor raised LostActivation"
        assert_empty events(first, "solid_objects.message.completed"),
          "the first supervisor committed no message"
        assert_equal messages.map { |message| message.fetch("id") },
          events(second, "solid_objects.message.completed").map { |event| event.fetch("message_id") }.sort,
          "the second supervisor completed each message once"
        assert_empty supervisors.flat_map { |supervisor| events(supervisor, "solid_objects.process.pruned") },
          "the takeover came from lease expiry, so no supervisor pruned the paused process"
      ensure
        supervisors.each { |supervisor| terminate(supervisor) }
      end
    end
  end

  test "cleanup stops a supervisor that is still paused without the full shutdown wait" do
    Dir.mktmpdir("solid_objects_fencing_cleanup_") do |directory|
      log_path = File.join(directory, "paused.log")
      pid = Process.spawn(
        Gem.ruby, "-e", 'trap("TERM") { exit }; Process.kill("STOP", Process.pid); sleep',
        out: [ log_path, "w" ], err: [ :child, :out ]
      )
      paused = { name: "paused", pid:, events: File.join(directory, "paused.events"), log: log_path, status: nil, stopped: false }
      begin
        wait_until("the child did not stop itself", [ paused ]) { stopped?(paused) }

        started_at = monotonic_now
        assert stop(paused), "a paused supervisor did not stop cleanly after SIGCONT and SIGTERM"
        assert_operator monotonic_now - started_at, :<, SHUTDOWN_SECONDS / 3.0,
          "cleanup waited the full shutdown period for a paused supervisor that had already exited"
      ensure
        terminate(paused)
      end
    end
  end

  private

  def environment(database)
    {
      "BUNDLE_GEMFILE" => bundle_gemfile,
      "RAILS_ENV" => "test",
      "SOLID_OBJECTS_DUMMY_DATABASE" => database,
      "SOLID_OBJECTS_DUMMY_BUSY_TIMEOUT" => "500"
    }
  end

  def enqueue(directory, database)
    log_path = File.join(directory, "enqueue.log")
    pid = Process.spawn(
      environment(database),
      Gem.ruby, "enqueue_fencing_counter.rb", ACTOR_ID, MESSAGE_COUNT.to_s,
      chdir: DUMMY_ROOT, out: [ log_path, "w" ], err: [ :child, :out ]
    )
    _pid, status = Process.wait2(pid)
    assert status.success?, File.read(log_path)
  end

  def start_supervisor(directory, database, name, extra_environment: {})
    events_path = File.join(directory, "#{name}.events")
    log_path = File.join(directory, "#{name}.log")
    release_path = File.join(directory, "#{name}.release")
    supervisor_environment = environment(database).merge(
      {
        "SOLID_OBJECTS_FENCING_EVENTS" => events_path,
        "SOLID_OBJECTS_FENCING_PAUSE" => nil,
        "SOLID_OBJECTS_FENCING_RELEASE" => release_path
      },
      extra_environment
    )
    pid = Process.spawn(
      supervisor_environment,
      "bundle", "exec", "solid_objects", "start",
      "--environment", File.join(DUMMY_ROOT, "fencing_supervisor.rb"),
      "--workers", "1",
      "--effect-workers", "0",
      "--broadcast-workers", "0",
      "--reminder-schedulers", "0",
      chdir: DUMMY_ROOT, out: [ log_path, "w" ], err: [ :child, :out ]
    )
    { name:, pid:, events: events_path, log: log_path, release: release_path, status: nil, stopped: false }
  end

  def wait_until(failure, supervisors)
    deadline = monotonic_now + WAIT_SECONDS
    until yield
      supervisors.each { |supervisor| refute exited?(supervisor), "#{failure}: #{log(supervisor)}" }
      flunk("#{failure} within #{WAIT_SECONDS} seconds:\n#{supervisors.map { |supervisor| log(supervisor) }.join("\n")}") if monotonic_now > deadline

      sleep 0.05
    end
  end

  def stopped?(supervisor)
    return true if supervisor.fetch(:stopped)

    pid, status = Process.wait2(supervisor.fetch(:pid), Process::WNOHANG | Process::WUNTRACED)
    return false unless pid

    supervisor[:status] = status unless status.stopped?
    supervisor[:stopped] = status.stopped?
  end

  def resume(supervisor)
    # The dummy supervisor's pause barrier holds every write transaction in the
    # paused process until its release file exists, so the resumed turn can
    # commit (and lose the fencing race) instead of blocking forever. Pair the
    # release with every SIGCONT, including the one stop sends during cleanup.
    # A supervisor that does not use the pause barrier has no release path.
    File.write(supervisor[:release], "") if supervisor[:release]
    Process.kill("CONT", supervisor.fetch(:pid))
    supervisor[:stopped] = false
  end

  def exited?(supervisor)
    return true if supervisor.fetch(:status)
    return false if supervisor.fetch(:stopped)

    pid, status = Process.wait2(supervisor.fetch(:pid), Process::WNOHANG)
    supervisor[:status] = status if pid
    !pid.nil?
  end

  def stop(supervisor)
    return supervisor.fetch(:status).success? if supervisor.fetch(:status)

    resume(supervisor)
    Process.kill("TERM", supervisor.fetch(:pid))
    deadline = monotonic_now + SHUTDOWN_SECONDS
    sleep 0.05 until exited?(supervisor) || monotonic_now > deadline
    supervisor.fetch(:status)&.success? || false
  end

  def terminate(supervisor)
    return if stop(supervisor) || supervisor.fetch(:status)

    Process.kill("KILL", supervisor.fetch(:pid))
    Process.wait(supervisor.fetch(:pid))
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  end

  def events(supervisor, *names)
    return [] unless File.exist?(supervisor.fetch(:events))

    File.readlines(supervisor.fetch(:events)).map { |line| JSON.parse(line) }
      .select { |event| names.include?(event.fetch("name")) }
  end

  def log(supervisor)
    contents = File.exist?(supervisor.fetch(:log)) ? File.read(supervisor.fetch(:log)) : ""
    "#{supervisor.fetch(:name)} supervisor log:\n#{contents}"
  end

  def completed_message_count(database)
    query(database, "SELECT COUNT(*) AS count FROM solid_objects_messages WHERE completed_at IS NOT NULL")
      .first.fetch("count")
  rescue SQLite3::BusyException
    nil
  end

  def read_messages(database)
    query(
      database,
      "SELECT id, sequence, attempt_count, completed_at, error FROM solid_objects_messages " \
        "WHERE actor_id = ? ORDER BY sequence",
      ACTOR_ID
    )
  end

  def read_instance(database)
    query(
      database,
      "SELECT state, state_revision FROM solid_objects_instances WHERE actor_id = ?",
      ACTOR_ID
    ).first
  end

  def leftover_counts(database)
    %w[solid_objects_ready_messages solid_objects_claimed_messages solid_objects_dead_letters].map do |table|
      query(database, "SELECT COUNT(*) AS count FROM #{table}").first.fetch("count")
    end
  end

  def query(database, sql, *binds)
    connection = SQLite3::Database.new(database, readonly: true, results_as_hash: true)
    connection.busy_timeout = 500
    connection.execute(sql, binds)
  ensure
    connection&.close
  end

  def monotonic_now
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
