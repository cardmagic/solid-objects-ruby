# rbs_inline: enabled

require "rails/generators"

module SolidObjects
  module Generators
    class TicketDemoGenerator < Rails::Generators::Base
      ACTOR_SOURCE = File.expand_path("../../../examples/quickstart/app/actors/ticket_sale.rb", __dir__) #: String

      source_root File.expand_path("templates", __dir__)

      # @rbs () -> void
      def copy_actor
        create_file "app/actors/ticket_sale.rb", File.read(ACTOR_SOURCE).delete_prefix("# rbs_inline: enabled\n\n")
      end

      # @rbs () -> void
      def copy_demo_grants
        template "solid_objects_ticket_demo.rb.tt", "config/initializers/solid_objects_ticket_demo.rb"
      end

      # @rbs () -> void
      def copy_demo_task
        copy_file "solid_objects_ticket_demo.rake", "lib/tasks/solid_objects_ticket_demo.rake"
      end

      # @rbs () -> void
      def show_next_step
        say "Demo only. Run bin/rails solid_objects:ticket_demo to hold a ticket and check the result."
      end
    end
  end
end
