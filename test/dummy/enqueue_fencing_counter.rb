# frozen_string_literal: true
# rbs_inline: enabled

ENV["RAILS_ENV"] = "test"

require_relative "config/environment"
require "solid_objects/schema_bootstrap"

actor_id, message_count = ARGV
raise ArgumentError, "usage: enqueue_fencing_counter.rb ACTOR_ID MESSAGE_COUNT" unless message_count

ActiveRecord::Migration.verbose = false
SolidObjects::SchemaBootstrap.install
SolidObjects.configuration.authorize_message = ->(**) { true }

Integer(message_count).times { FencingCounterActor.ref(actor_id.to_s).async.increment }
