# frozen_string_literal: true
# rbs_inline: enabled

ENV["RAILS_ENV"] = "test"

require_relative "config/environment"
require "solid_objects/schema_bootstrap"

ActiveRecord::Migration.verbose = false
SolidObjects::SchemaBootstrap.install

now = Time.current
instance = SolidObjects::Instance.create!(
  actor_type: "CliWorkerActor",
  actor_id: "due-work",
  state: {},
  state_version: 1
)
message = SolidObjects::Message.create!(
  instance:,
  actor_type: instance.actor_type,
  actor_id: instance.actor_id,
  operation: "complete",
  delivery_mode: "async",
  arguments: {},
  sequence: 1,
  max_attempts: 1,
  request_id: SecureRandom.uuid,
  enqueued_at: now,
  available_at: now
)
SolidObjects::ReadyMessage.create!(message:, instance:, sequence: message.sequence, available_at: now)
SolidObjects::Reminder.create!(
  instance:,
  actor_type: instance.actor_type,
  actor_id: instance.actor_id,
  name: "due_reminder",
  operation: "complete",
  arguments: {},
  next_run_at: 1.minute.ago,
  status: "scheduled"
)
SolidObjects::Effect.create!(
  message:,
  instance:,
  effect_id: SecureRandom.uuid,
  name: "pending_effect",
  arguments: {},
  status: "pending",
  max_attempts: 1,
  available_at: 1.minute.ago
)
SolidObjects::Broadcast.create!(
  message:,
  instance:,
  broadcast_id: SecureRandom.uuid,
  observable_name: "completed",
  value: false,
  state_version: 1,
  activation_generation: 1,
  status: "pending",
  available_at: 1.minute.ago
)
