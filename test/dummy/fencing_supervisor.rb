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
paused = false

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
    Process.kill("STOP", Process.pid)
  end
end
