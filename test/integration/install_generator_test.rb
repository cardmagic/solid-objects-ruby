# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require_relative "../../lib/generators/solid_objects/install_generator"

class InstallGeneratorTest < ActiveSupport::TestCase
  test "generates an inert initializer with onboarding guidance" do
    Dir.mktmpdir do |directory|
      generator = SolidObjects::Generators::InstallGenerator.new
      generator.destination_root = directory

      capture_io { generator.copy_initializer }

      initializer = File.read(
        File.join(directory, "config/initializers/solid_objects.rb")
      )
      assert_includes initializer, "fresh installation is intentionally"
      assert_includes initializer, "authorization_context"
      assert_includes initializer, "docs/authorization.md"
      assert_includes initializer, "bin/rails solid_objects:doctor"
      assert_includes initializer, "instance_retention_by_actor_type"
      assert_includes initializer, "authorization_context[:source] == \"cli\""
      assert_includes initializer, "component_authorization_context"
      refute_includes initializer, "component_authorization_context = lambda"
      assert_includes initializer, "configuration.authorize_transmission = ->(**) { false }"
      assert_equal 6, initializer.scan("= ->(**) { false }").length
    end
  end

  test "creates AGENTS.md with the agent guide pointer when the app has none" do
    Dir.mktmpdir do |directory|
      generator = SolidObjects::Generators::InstallGenerator.new
      generator.destination_root = directory

      capture_io { generator.add_agents_pointer }

      agents = File.read(File.join(directory, "AGENTS.md"))
      assert_includes agents, "# AGENTS.md"
      assert_includes agents, "## Solid Objects"
      assert_includes agents, "docs/agents.md"
      assert_includes agents, "bundle show solid_objects"
    end
  end

  test "appends the agent guide pointer to an existing AGENTS.md and preserves its content" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "AGENTS.md")
      original = <<~GUIDE
        # My App
        Some existing guidance.
      GUIDE
      File.write(path, original)

      generator = SolidObjects::Generators::InstallGenerator.new
      generator.destination_root = directory

      capture_io { generator.add_agents_pointer }

      agents = File.read(path)
      assert_includes agents, original
      assert_includes agents, "## Solid Objects"
      assert_operator agents.index("## Solid Objects"), :>, agents.index("Some existing guidance.")
    end
  end

  test "adds the agent guide pointer once when the install generator runs twice" do
    Dir.mktmpdir do |directory|
      generator = SolidObjects::Generators::InstallGenerator.new
      generator.destination_root = directory

      capture_io { generator.add_agents_pointer }
      capture_io { generator.add_agents_pointer }

      agents = File.read(File.join(directory, "AGENTS.md"))
      assert_equal 1, agents.scan("## Solid Objects").length
    end
  end

  test "appends the pointer when the file mentions the locate command but lacks the marker" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "AGENTS.md")
      File.write(path, "# My App\n\nRun `bundle show solid_objects` to find the gem.\n")

      generator = SolidObjects::Generators::InstallGenerator.new
      generator.destination_root = directory

      capture_io { generator.add_agents_pointer }

      agents = File.read(path)
      assert_includes agents, "Run `bundle show solid_objects` to find the gem."
      assert_includes agents, "## Solid Objects"
      assert_equal 1, agents.scan("## Solid Objects").length
    end
  end

  test "appends the pointer to an empty AGENTS.md" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "AGENTS.md")
      File.write(path, "")

      generator = SolidObjects::Generators::InstallGenerator.new
      generator.destination_root = directory

      capture_io { generator.add_agents_pointer }

      agents = File.read(path)
      assert_equal SolidObjects::Generators::InstallGenerator::AGENTS_POINTER_SECTION, agents
    end
  end

  test "separates the pointer with one blank line when the file has no trailing newline" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "AGENTS.md")
      File.write(path, "# My App\nSome existing guidance.")

      generator = SolidObjects::Generators::InstallGenerator.new
      generator.destination_root = directory

      capture_io { generator.add_agents_pointer }

      agents = File.read(path)
      assert_includes agents, "Some existing guidance.\n\n## Solid Objects"
    end
  end

  test "separates the pointer with one blank line when the file ends with a blank line" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "AGENTS.md")
      File.write(path, "# My App\nSome existing guidance.\n\n")

      generator = SolidObjects::Generators::InstallGenerator.new
      generator.destination_root = directory

      capture_io { generator.add_agents_pointer }

      agents = File.read(path)
      assert_includes agents, "Some existing guidance.\n\n## Solid Objects"
    end
  end

  test "appends the pointer to an AGENTS.md with CRLF line endings" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "AGENTS.md")
      File.write(path, "# My App\r\nSome existing guidance.\r\n")

      generator = SolidObjects::Generators::InstallGenerator.new
      generator.destination_root = directory

      capture_io { generator.add_agents_pointer }

      agents = File.read(path)
      assert_includes agents, "# My App\r\nSome existing guidance.\r\n"
      assert_includes agents, "Some existing guidance.\r\n\r\n## Solid Objects"
      assert_includes agents, "The maintained guidance for coding agents ships with the installed gem.\r\n"
      assert_equal 1, agents.scan("## Solid Objects").length
    end
  end

  test "appends the pointer to an AGENTS.md with invalid UTF-8 bytes and preserves them" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "AGENTS.md")
      broken = +"# My App\nbroken bytes: \xC3\x28 here\n"
      broken.force_encoding(Encoding::BINARY)
      File.binwrite(path, broken)

      generator = SolidObjects::Generators::InstallGenerator.new
      generator.destination_root = directory

      capture_io { generator.add_agents_pointer }

      agents = File.binread(path)
      assert_includes agents, broken
      assert_includes agents, "## Solid Objects"
      assert_operator agents.index("## Solid Objects"), :>, agents.index("broken bytes")
      assert_equal 1, agents.scan("## Solid Objects").length
    end
  end

  test "adds the pointer once when an invalid-UTF-8 AGENTS.md is installed twice" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "AGENTS.md")
      broken = +"# My App\nbroken bytes: \xC3\x28 here\n"
      broken.force_encoding(Encoding::BINARY)
      File.binwrite(path, broken)

      generator = SolidObjects::Generators::InstallGenerator.new
      generator.destination_root = directory

      capture_io { generator.add_agents_pointer }
      capture_io { generator.add_agents_pointer }

      agents = File.binread(path)
      assert_includes agents, broken
      assert_equal 1, agents.scan("## Solid Objects").length
    end
  end

  test "leaves an existing AGENTS.md unchanged in pretend mode" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "AGENTS.md")
      original = "# My App\nSome existing guidance.\n"
      File.write(path, original)

      generator = SolidObjects::Generators::InstallGenerator.new([], { pretend: true })
      generator.destination_root = directory

      stdout, = capture_io { generator.add_agents_pointer }

      assert_equal original.b, File.binread(path)
      assert_includes stdout, "Would append the Solid Objects agent guide pointer"
    end
  end

  test "leaves an existing AGENTS.md unchanged when the install generator is revoked" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "AGENTS.md")
      original = "# My App\nSome existing guidance.\n"
      File.write(path, original)

      generator = SolidObjects::Generators::InstallGenerator.new([], {}, { behavior: :revoke })
      generator.destination_root = directory

      capture_io { generator.add_agents_pointer }

      assert_equal original.b, File.binread(path)
    end
  end

  test "leaves an appended AGENTS.md unchanged when the generator runs again" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "AGENTS.md")
      File.write(path, "# My App\nSome existing guidance.\n")

      generator = SolidObjects::Generators::InstallGenerator.new
      generator.destination_root = directory

      capture_io { generator.add_agents_pointer }
      capture_io { generator.add_agents_pointer }

      agents = File.read(path)
      assert_includes agents, "# My App\nSome existing guidance.\n"
      assert_equal 1, agents.scan("## Solid Objects").length
    end
  end
end
