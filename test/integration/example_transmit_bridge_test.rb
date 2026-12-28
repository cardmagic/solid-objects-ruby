# frozen_string_literal: true

require "test_helper"
require "json"
require "open3"

class ExampleTransmitBridgeTest < ActiveSupport::TestCase
  DEMO_PATH = File.expand_path("../../examples/transmit_bridge/demo.rb", __dir__)

  test "the demo proves staging, the offline backlog, replay dedup, ordering, and explicit targets" do
    output, error_output, status = Open3.capture3(
      { "BUNDLE_GEMFILE" => bundle_gemfile },
      Gem.ruby,
      DEMO_PATH
    )

    assert status.success?, error_output
    assert_equal expected_summary, JSON.parse(output)
  end

  test "requiring the demo prints nothing" do
    output, error_output, status = Open3.capture3(
      { "BUNDLE_GEMFILE" => bundle_gemfile },
      Gem.ruby,
      "-e",
      "require ARGV[0]",
      DEMO_PATH
    )

    assert status.success?, error_output
    assert_empty output
  end

  private

  def expected_summary
    {
      "staged" => {
        "effect_rows" => [ [ "solid-objects.transmit", "pending" ] ],
        "local_count" => 2,
        "mirror_created" => false,
        "delivered" => []
      },
      "drained" => {
        "delivered" => [
          {
            "actorType" => "demo-counters",
            "actorId" => "alice",
            "operation" => "increment",
            "arguments" => { "amount" => 2 }
          }
        ],
        "mirror" => { "count" => 2, "applied" => [ 2 ] },
        "effect_rows" => [ [ "solid-objects.transmit", "completed" ] ]
      },
      "offline_backlog" => {
        "while_offline" => {
          "local_count" => 8,
          "mirror" => { "count" => 2, "applied" => [ 2 ] },
          "effect_statuses" => { "completed" => 1, "pending" => 3 }
        },
        "after_reconnect" => {
          "mirror" => { "count" => 8, "applied" => [ 2, 1, 2, 3 ] },
          "effect_statuses" => { "completed" => 4 }
        }
      },
      "replay" => {
        "same_envelope_reference" => true,
        "changed_arguments" => {
          "class" => "SolidObjects::IdempotencyConflict",
          "message" => "idempotency key belongs to a different actor invocation"
        },
        "mirror" => { "count" => 8, "applied" => [ 2, 1, 2, 3 ] }
      },
      "ordering" => {
        "mirror" => { "count" => 17, "applied" => [ 2, 1, 2, 3, 4, 5 ] },
        "effect_statuses" => { "completed" => 6 }
      },
      "explicit_target" => {
        "mirror" => { "count" => 7, "applied" => [ 7 ] },
        "alice_mirror" => { "count" => 17, "applied" => [ 2, 1, 2, 3, 4, 5 ] }
      }
    }
  end
end
