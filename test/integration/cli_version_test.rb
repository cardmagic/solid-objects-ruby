# frozen_string_literal: true

require "test_helper"
require "open3"
require "tmpdir"

class CLIVersionTest < ActiveSupport::TestCase
  # A version check is how people and scripts confirm which gem is installed,
  # and it has to work outside any Rails application directory. Running the
  # executable from an empty directory proves the flags never reach the
  # command dispatch that boots an application.
  test "--version prints the gem version and exits successfully" do
    Dir.mktmpdir("solid-objects-cli-version") do |directory|
      output, error_output, status = run_version_command([ "--version" ], directory)

      assert status.success?, error_output
      assert_equal SolidObjects::VERSION, output.strip
      refute_thor_error output, error_output
    end
  end

  test "-v prints the gem version and exits successfully" do
    Dir.mktmpdir("solid-objects-cli-version") do |directory|
      output, error_output, status = run_version_command([ "-v" ], directory)

      assert status.success?, error_output
      assert_equal SolidObjects::VERSION, output.strip
      refute_thor_error output, error_output
    end
  end

  private

  def run_version_command(args, directory)
    executable = File.expand_path("../../exe/solid_objects", __dir__)

    Open3.capture3(
      { "BUNDLE_GEMFILE" => bundle_gemfile },
      Gem.ruby, executable, *args,
      chdir: directory
    )
  end

  def refute_thor_error(output, error_output)
    combined = [ output, error_output ].join("\n")

    refute_match(/Could not find command/, combined,
      "the version flags must not fall through to Thor's command dispatch")
    refute_match(/Deprecation warning/, combined,
      "the version flags must not trigger Thor's deprecation warnings")
  end
end
