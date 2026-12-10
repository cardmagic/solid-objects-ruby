# frozen_string_literal: true
# rbs_inline: enabled

ENV["RAILS_ENV"] = "test"

require_relative "config/environment"
require "solid_objects/schema_bootstrap"

ActiveRecord::Migration.verbose = false
SolidObjects::SchemaBootstrap.install

expired_at = SolidObjects.configuration.message_retention.ago - 1.day
now = Time.current

instance = SolidObjects::Instance.create!(
  actor_type: "CliWorkerActor",
  actor_id: "housekeeping",
  state: {},
  state_version: 1,
  next_message_sequence: 3
)

# @rbs (SolidObjects::Instance, Integer, ActiveSupport::TimeWithZone) -> SolidObjects::Message
def completed_message(instance, sequence, completed_at)
  SolidObjects::Message.create!(
    instance:,
    actor_type: instance.actor_type,
    actor_id: instance.actor_id,
    operation: "complete",
    delivery_mode: "async",
    arguments: {},
    sequence:,
    max_attempts: 1,
    attempt_count: 1,
    request_id: SecureRandom.uuid,
    enqueued_at: completed_at,
    completed_at:,
    created_at: completed_at,
    updated_at: completed_at
  )
end

completed_message(instance, 1, expired_at)
SolidObjects::Effect.create!(
  message: completed_message(instance, 2, now),
  instance:,
  effect_id: SecureRandom.uuid,
  name: "dead_effect",
  arguments: {},
  status: "dead",
  attempt_count: 1,
  max_attempts: 1,
  available_at: now
)

SolidObjects.configuration.authorize_administration = ->(**) { true }
SolidObjects.dead_letters.effects.redrive(authorization_context: "operator")
