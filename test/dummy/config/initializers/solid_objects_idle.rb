# frozen_string_literal: true
# rbs_inline: enabled

if ENV["SOLID_OBJECTS_DUMMY_EVENTS"]
  ActiveSupport::Notifications.subscribe(/\Asolid_objects\./) do |event|
    File.open(ENV.fetch("SOLID_OBJECTS_DUMMY_EVENTS"), "a") { |file| file.puts(event.name) }
  end
end

if ENV["SOLID_OBJECTS_DUMMY_ALLOW_ADMINISTRATION"]
  SolidObjects.configure do |configuration|
    configuration.authorize_administration = ->(**) { true }
  end
end

if ENV["SOLID_OBJECTS_DUMMY_NO_ROLES"]
  SolidObjects.configure do |configuration|
    configuration.worker_count = 0
    configuration.effect_worker_count = 0
    configuration.broadcast_worker_count = 0
    configuration.reminder_scheduler_count = 0
    configuration.allow_idle_supervisor = ENV.key?("SOLID_OBJECTS_DUMMY_ALLOW_IDLE")
  end
end
