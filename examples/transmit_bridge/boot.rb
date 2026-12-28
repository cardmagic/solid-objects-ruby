# rbs_inline: enabled

require "bundler/setup"
require "active_record"
require "solid_objects"

# Boots a standalone runtime against a temporary SQLite file, the way the
# transmit bridge demo needs one database for the counter actor, the mirror
# actor, and the registered transmit delivery block.
module TransmitBridgeBoot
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
    # Zero retry delay keeps effect retries immediate, so the offline
    # backlog and the fail-once ordering phase need no fixed sleeps.
    SolidObjects.configuration.retry_delay = ->(_attempt) { 0 }
    SolidObjects.configuration.polling_interval = 0.01
  end

  # @rbs () -> void
  def self.migrate
    require "solid_objects/schema_bootstrap"
    SolidObjects::SchemaBootstrap.install
  end
end
