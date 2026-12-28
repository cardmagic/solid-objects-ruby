# frozen_string_literal: true
# rbs_inline: enabled

ENV["RAILS_ENV"] = "test"

require_relative "config/environment"
require "json"

SolidObjects.configure do |configuration|
  # The lease is short so a paused supervisor's lease expires quickly and the
  # takeover supervisor can claim within the test's wait budget. Keep the
  # renewal interval far above the drain-start to first-message.started window
  # (milliseconds): SIGSTOP at message.started can land while the renewal
  # thread is inside a renewal transaction, and a stopped process keeps
  # SQLite's write lock until SIGCONT -- which the test only sends after the
  # takeover finished. With the first renewal this far out, no renewal
  # transaction can be in flight when the supervisor pauses itself. Inline
  # drain-loop renewal keeps an active supervisor's lease alive between
  # messages, and Configuration#validate! requires duration > interval.
  configuration.lease_duration = 8.0
  configuration.lease_renewal_interval = 5.0
end

events_path = ENV.fetch("SOLID_OBJECTS_FENCING_EVENTS")
pause = ENV.key?("SOLID_OBJECTS_FENCING_PAUSE")
release_path = ENV["SOLID_OBJECTS_FENCING_RELEASE"]
paused = false

# SIGSTOP freezes every thread where it stands. If the pause lands while any
# thread is inside a SQLite write transaction, the stopped process keeps the
# database write lock until the test sends SIGCONT -- which only happens after
# the takeover supervisor finished, so the second supervisor's first transaction
# exhausts its busy retries and dies with "database is locked". Renewal timing
# alone cannot close this window: the worker's own completion transaction races
# a delayed signal delivery, and the process heartbeat, retention pruning,
# redrive, and monitor-cleanup threads open write transactions of their own.
#
# The pause barrier closes the window for every writer at once. Once the pause
# is armed, every database_adapter.transaction call in this process waits here
# until the test creates the release file. The arming check and the in-flight
# counter share one critical section, so a transaction can never slip in
# between the handler arming the barrier and the drain. The handler arms the
# barrier first and then waits for transactions already in flight to commit,
# so SIGSTOP lands while the process holds no write lock at all.
pause_drain_seconds = 2.0

pause_and_drain = nil
if pause && release_path
  barrier_mutex = Mutex.new
  transactions_in_progress = 0
  pause_armed = false

  pause_barrier = Module.new do
    define_method(:transaction) do |&block|
      loop do
        entered = barrier_mutex.synchronize do
          if pause_armed && !File.exist?(release_path)
            next false
          end
          transactions_in_progress += 1
          true
        end
        break if entered

        sleep 0.01
      end
      begin
        super(&block)
      ensure
        barrier_mutex.synchronize { transactions_in_progress -= 1 }
      end
    end
  end
  SolidObjects.database_adapter.singleton_class.prepend(pause_barrier)

  pause_and_drain = lambda do
    barrier_mutex.synchronize { pause_armed = true }
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + pause_drain_seconds
    while barrier_mutex.synchronize { transactions_in_progress.positive? } &&
        Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      sleep 0.005
    end
  end
end

%w[
  solid_objects.message.started
  solid_objects.message.completed
  solid_objects.activation.lost
  solid_objects.process.pruned
].each do |name|
  ActiveSupport::Notifications.subscribe(name) do |event|
    line = JSON.generate(
      name:,
      pid: Process.pid,
      **event.payload.slice(:message_id, :attempt, :process_id)
    )
    File.open(events_path, "a") { |file| file.puts(line) }
    next unless pause && !paused && name == "solid_objects.message.started"

    paused = true
    pause_and_drain&.call
    Process.kill("STOP", Process.pid)
  end
end
