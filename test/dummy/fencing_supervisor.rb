# frozen_string_literal: true
# rbs_inline: enabled

ENV["RAILS_ENV"] = "test"

require_relative "config/environment"
require "json"

SolidObjects.configure do |configuration|
  configuration.lease_duration = 2.0
  configuration.lease_renewal_interval = 0.25
  configuration.process_heartbeat_interval = 0.25
  configuration.process_alive_threshold = 2.0
end

events_path = ENV.fetch("SOLID_OBJECTS_FENCING_EVENTS")
pause = ENV.key?("SOLID_OBJECTS_FENCING_PAUSE")
paused = false

%w[solid_objects.message.started solid_objects.message.completed solid_objects.activation.lost].each do |name|
  ActiveSupport::Notifications.subscribe(name) do |event|
    line = JSON.generate(
      name:,
      pid: Process.pid,
      message_id: event.payload.fetch(:message_id),
      attempt: event.payload.fetch(:attempt)
    )
    File.open(events_path, "a") { |file| file.puts(line) }
    next unless pause && !paused && name == "solid_objects.message.started"

    paused = true
    Process.kill("STOP", Process.pid)
  end
end
