# frozen_string_literal: true
# rbs_inline: enabled

require "test_helper"
require "open3"
require "tmpdir"

class RakeTasksTest < ActiveSupport::TestCase
  DUMMY_ROOT = File.expand_path("../dummy", __dir__)
  REPORT_HEADING = "Solid Objects doctor #{SolidObjects::VERSION}"

  test "defines the body of every task in lib/tasks once in a Rails application" do
    output, error_output, status = run_in_dummy(database: ":memory:", command: [ "rake_task_actions_check.rb" ])

    assert status.success?, error_output
    actions = output.lines.to_h do |line|
      name, count = line.split
      [ name, Integer(count) ]
    end
    assert_includes actions.keys, "solid_objects:doctor"
    assert_equal({}, actions.reject { |_name, count| count == 1 },
      "these tasks run their body more than once per call")
  end

  test "bin/rails solid_objects:doctor prints its report once" do
    Dir.mktmpdir("solid-objects-doctor") do |directory|
      database = File.join(directory, "doctor.sqlite3")
      _output, install_error, install_status = run_in_dummy(database:, command: [ "install_schema.rb" ])
      assert install_status.success?, install_error

      output, error_output, status = run_in_dummy(database:, command: [ "bin/rails", "solid_objects:doctor" ])

      assert status.success?, error_output
      assert_equal 1, output.scan(REPORT_HEADING).size, output
    end
  end

  test "bin/rails solid_objects:doctor reports a failure once and exits non-zero" do
    output, error_output, status = run_in_dummy(database: ":memory:", command: [ "bin/rails", "solid_objects:doctor" ])

    refute status.success?, "a failed doctor must exit non-zero"
    assert_equal 1, output.scan(REPORT_HEADING).size, output
    assert_equal 1, error_output.scan("Solid Objects doctor failed").size, error_output
  end

  test "bin/rails -T lists each Solid Objects task once with its description" do
    output, error_output, status = run_in_dummy(database: ":memory:", command: [ "bin/rails", "-T", "solid_objects" ])

    assert status.success?, error_output
    names = output.scan(/(solid_objects:\S+)\s+#/).flatten
    assert_equal names.uniq, names, output
    assert_match(/solid_objects:doctor\s+# Verify the Solid Objects installation$/, output)
  end

  private

  # @rbs (database: String, command: Array[String]) -> [String, String, Process::Status]
  def run_in_dummy(database:, command:)
    environment = {
      "BUNDLE_GEMFILE" => bundle_gemfile,
      "RAILS_ENV" => "test",
      "SOLID_OBJECTS_DUMMY_DATABASE" => database
    }
    Open3.capture3(environment, Gem.ruby, *command, chdir: DUMMY_ROOT)
  end
end
