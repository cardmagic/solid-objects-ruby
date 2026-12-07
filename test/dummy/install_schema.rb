# frozen_string_literal: true
# rbs_inline: enabled

ENV["RAILS_ENV"] = "test"

require_relative "config/environment"
require "solid_objects/schema_bootstrap"

ActiveRecord::Migration.verbose = false
SolidObjects::SchemaBootstrap.install
