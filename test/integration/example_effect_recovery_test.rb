# frozen_string_literal: true

require "test_helper"
require "json"
require "open3"

# The demo under test runs as its own process against a fresh SQLite file,
# so this test asserts on its exit status and summary output instead of
# loading it in the test process.
class ExampleEffectRecoveryTest < ActiveSupport::TestCase
  DEMO_PATH = File.expand_path("../../examples/effect_recovery/demo.rb", __dir__)

  test "the demo proves deferred, retired, and already_retired and prints one summary" do
    output, error_output, status = Open3.capture3(
      { "BUNDLE_GEMFILE" => bundle_gemfile },
      Gem.ruby, DEMO_PATH
    )

    assert status.success?, error_output
    assert_equal expected_summary, JSON.parse(output)
  end

  test "requiring the demo prints nothing" do
    output, error_output, status = Open3.capture3(
      { "BUNDLE_GEMFILE" => bundle_gemfile },
      Gem.ruby, "-e", "require ARGV[0]", DEMO_PATH
    )

    assert status.success?, error_output
    assert_empty output
  end

  private

  def expected_summary
    {
      "signaled" => true,
      "termsig" => Signal.list.fetch("KILL"),
      "effect_rows" => {
        "staged" => [ [ "pending", 0 ] ],
        "killed" => [ [ "processing", 1 ] ],
        "deferred" => [ [ "processing", 1 ] ],
        "retired" => [ [ "completed", 1 ] ],
        "later" => [ [ "completed", 1 ] ]
      },
      "notifications" => [
        { "kind" => "status", "outcome" => "deferred" },
        { "kind" => "recovery", "outcome" => "retired", "arguments" => { "revision" => 1 } },
        { "kind" => "status", "outcome" => "retired" },
        { "kind" => "status", "outcome" => "already_retired" }
      ]
    }
  end
end
