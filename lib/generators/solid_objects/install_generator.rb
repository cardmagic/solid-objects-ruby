# rbs_inline: enabled

require "rails/generators"

module SolidObjects
  module Generators
    class InstallGenerator < Rails::Generators::Base
      AGENTS_FILE = "AGENTS.md" #: String
      AGENTS_POINTER_MARKER = "<!-- solid-objects-agents-pointer -->" #: String
      AGENTS_POINTER_SECTION = <<~SECTION
        ## Solid Objects #{AGENTS_POINTER_MARKER}

        The maintained guidance for coding agents ships with the installed gem.
        Run `bundle show solid_objects` to locate the gem, then read
        `docs/agents.md` inside it.
      SECTION

      source_root File.expand_path("templates", __dir__)

      # @rbs () -> void
      def copy_initializer
        template "solid_objects.rb", "config/initializers/solid_objects.rb"
      end

      # @rbs () -> void
      def copy_migrations
        rake "railties:install:migrations FROM=solid_objects"
      end

      # @rbs () -> void
      def add_agents_pointer
        path = File.join(destination_root, AGENTS_FILE)
        unless File.exist?(path)
          create_file AGENTS_FILE, "# #{AGENTS_FILE}\n\n#{AGENTS_POINTER_SECTION}"
          say "Created #{AGENTS_FILE} with the Solid Objects agent guide pointer."
          return
        end
        # Read and append in binary mode: a host AGENTS.md may contain bytes
        # that are not valid UTF-8, and Thor's text-mode append gsubs the host
        # content, which raises ArgumentError on such bytes. Binary I/O lets
        # arbitrary host content pass through untouched. This write sits
        # outside Thor's action pipeline, so the guard reproduces the runtime
        # behavior append_file had: --pretend changes nothing, and destroy
        # (:revoke) appends nothing.
        existing = File.binread(path)
        if existing.include?(AGENTS_POINTER_MARKER)
          say "#{AGENTS_FILE} already contains the Solid Objects agent guide pointer; nothing changed."
        elsif behavior == :invoke && !options[:pretend]
          File.open(path, "ab") { |file| file.write(appended_agents_section(existing)) }
          say "Appended the Solid Objects agent guide pointer to #{AGENTS_FILE}."
        elsif behavior == :invoke
          say "Would append the Solid Objects agent guide pointer to #{AGENTS_FILE}."
        end
      end

      private

      # @rbs (String) -> String
      def appended_agents_section(existing)
        return AGENTS_POINTER_SECTION if existing.empty?

        line_ending = existing.include?("\r\n") ? "\r\n" : "\n"
        section = AGENTS_POINTER_SECTION.gsub("\n", line_ending)
        separator = if existing.end_with?(line_ending + line_ending)
          ""
        elsif existing.end_with?("\n")
          line_ending
        else
          line_ending + line_ending
        end
        separator + section
      end
    end
  end
end
