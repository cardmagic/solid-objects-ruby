# rbs_inline: enabled

require "bundler/setup"
require "active_record"
require "solid_objects"

# Boots a standalone runtime against a shared SQLite file, the way the
# demo's parent process and its effect worker child all attach to one
# database.
module EffectRecoveryBoot
  ROOT = File.expand_path("../..", __dir__)

  # @rbs (String database_path) -> void
  def self.call(database_path)
    ActiveRecord::Base.establish_connection(
      adapter: "sqlite3",
      database: database_path,
      pool: 5,
      timeout: 5_000
    )
    ActiveRecord::Migration.verbose = false
    migrate unless ActiveRecord::Base.connection.table_exists?("solid_objects_instances")

    require "solid_objects/database_adapter"
    %w[
      record process instance message ready_message claimed_message
      reminder effect effect_recovery broadcast dead_letter
    ].each { |model| require File.join(ROOT, "app/models/solid_objects", model) }

    # Demo-only authorization: these callbacks allow every message and
    # query for this local demonstration. Replace them with actor-bound
    # policies before an application accepts actor IDs from a caller.
    SolidObjects.configuration.authorize_message = ->(**) { true }
    SolidObjects.configuration.authorize_query = ->(**) { true }
    SolidObjects.configuration.polling_interval = 0.01
    SolidObjects.configuration.process_heartbeat_interval = 0.075
    # process_alive_threshold keeps its default: the demo ages the owner
    # heartbeat explicitly, so the deferred observation never depends on
    # racing a short threshold.
  end

  # @rbs () -> void
  def self.migrate
    require "solid_objects/schema_bootstrap"
    SolidObjects::SchemaBootstrap.install
  end
end
