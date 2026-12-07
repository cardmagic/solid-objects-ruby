# frozen_string_literal: true
# rbs_inline: enabled

ENV["RAILS_ENV"] = "test"

require "rake"

Rake::TaskManager.record_task_metadata = true
load File.expand_path("Rakefile", __dir__)

tasks_path = File.expand_path("../../lib/tasks", __dir__)
Rake::Task.tasks.each do |task|
  next unless task.locations.any? { |location| location.start_with?(tasks_path) }

  puts "#{task.name} #{task.actions.size}"
end
