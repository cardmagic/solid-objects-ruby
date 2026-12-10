# frozen_string_literal: true

require "test_helper"

class GuideDocumentsTest < ActiveSupport::TestCase
  ROOT = File.expand_path("../..", __dir__)
  GUIDES = {
    "docs/guides/race-conditions.md" => [
      "examples/guides/race_conditions/event.rb",
      "examples/guides/race_conditions/event_tickets.rb"
    ],
    "docs/guides/ordered-jobs.md" => [
      "examples/guides/ordered_jobs/account.rb",
      "examples/guides/ordered_jobs/apply_entry_unordered_job.rb",
      "examples/guides/ordered_jobs/apply_entry_job.rb",
      "examples/guides/ordered_jobs/create_ledger_entries.rb",
      "examples/guides/ordered_jobs/solid_objects.rb",
      "examples/guides/ordered_jobs/ledger_account.rb"
    ],
    "docs/guides/expiring-reservations.md" => [
      "examples/guides/expiring_reservations/seat_inventory.rb"
    ],
    "docs/guides/transactional-outbox.md" => [
      "examples/guides/transactional_outbox/order.rb",
      "examples/guides/transactional_outbox/shipment_job.rb",
      "examples/guides/transactional_outbox/outbox_message.rb",
      "examples/guides/transactional_outbox/checkout.rb",
      "examples/guides/transactional_outbox/solid_objects.rb"
    ],
    "docs/guides/turn-based-rooms.md" => [
      "examples/guides/turn_based_rooms/memory_rooms.rb",
      "examples/guides/turn_based_rooms/create_rooms.rb",
      "examples/guides/turn_based_rooms/room.rb",
      "examples/guides/turn_based_rooms/room_turn_sweep_job.rb",
      "examples/compare/game_room/game_room.rb",
      "examples/guides/turn_based_rooms/room_player.rb",
      "examples/guides/turn_based_rooms/solid_objects.rb",
      "examples/guides/turn_based_rooms/room_actions.rb"
    ],
    "docs/guides/one-actor-per-chat.md" => [
      "examples/guides/one_actor_per_chat/create_chat_tables.rb",
      "examples/guides/one_actor_per_chat/chat.rb",
      "examples/guides/one_actor_per_chat/chat_reply.rb",
      "examples/guides/one_actor_per_chat/chat_user.rb",
      "examples/guides/one_actor_per_chat/chat_session.rb",
      "examples/guides/one_actor_per_chat/stand_in_model.rb",
      "examples/guides/one_actor_per_chat/solid_objects.rb",
      "examples/guides/one_actor_per_chat/chat_turn.rb"
    ],
    "docs/guides/inbox-redispatch.md" => [
      "examples/guides/inbox_redispatch/create_inbox_items.rb",
      "examples/guides/inbox_redispatch/customer_balance.rb",
      "examples/guides/inbox_redispatch/inbox_item.rb"
    ]
  }.freeze
  BILLING_SYNC_EXAMPLES = [
    "examples/compare/customer_billing_sync/customer_billing_sync.rb",
    "examples/compare/customer_billing_sync/solid_objects.rb"
  ].freeze
  COMPARISONS = {
    "docs/compare/solid-queue.md" => BILLING_SYNC_EXAMPLES,
    "docs/compare/good-job.md" => BILLING_SYNC_EXAMPLES,
    "docs/compare/temporal.md" => BILLING_SYNC_EXAMPLES + [ "examples/compare/game_room/game_room.rb" ]
  }.freeze
  AGENT_GUIDE = {
    "docs/agents.md" => [
      "examples/agents/team_roster.rb",
      "examples/agents/player_teams.rb"
    ]
  }.freeze
  DOCUMENTS = GUIDES.merge(COMPARISONS).merge(AGENT_GUIDE).merge("docs/comparisons.md" => []).freeze
  DASHES = [ "–", "—" ].freeze
  LINK = /(?<!!)\[[^\]]*\]\(([^)\s]+)\)/

  DOCUMENTS.each do |guide, examples|
    test "#{guide} embeds each tested example file verbatim" do
      source = File.read(File.join(ROOT, guide))

      examples.each do |example|
        code = File.read(File.join(ROOT, example)).delete_prefix("# rbs_inline: enabled\n\n")
        assert_includes source, "```ruby\n#{code}```", "#{guide} does not embed the current #{example}"
      end
    end

    test "#{guide} uses no em dash or en dash" do
      source = File.read(File.join(ROOT, guide))

      DASHES.each do |dash|
        refute_includes source, dash, "#{guide} contains #{dash.unpack1("U").to_s(16)}"
      end
    end

    test "#{guide} links only to files that exist" do
      prose = File.read(File.join(ROOT, guide)).gsub(/^```.*?^```$/m, "")

      prose.scan(LINK).flatten.each do |link|
        next if link.start_with?("http://", "https://", "mailto:", "#")

        target = File.expand_path(link.split("#").first, File.dirname(File.join(ROOT, guide)))
        assert File.exist?(target), "#{guide} links to missing #{link}"
      end
    end
  end

  test "the comparisons page lists every comparison and the README links to it" do
    comparisons = File.read(File.join(ROOT, "docs/comparisons.md"))
    readme = File.read(File.join(ROOT, "README.md"))

    COMPARISONS.each_key do |comparison|
      assert_includes comparisons, "(#{comparison.delete_prefix("docs/")})"
    end
    assert_includes readme, "(docs/comparisons.md)"
  end

  test "the README, the agent guide, and the comparisons page list every guide" do
    readme = File.read(File.join(ROOT, "README.md"))
    agents = File.read(File.join(ROOT, "docs/agents.md"))
    comparisons = File.read(File.join(ROOT, "docs/comparisons.md"))

    GUIDES.each_key do |guide|
      assert_includes readme, "(#{guide})"
      assert_includes agents, "(#{guide.delete_prefix("docs/")})"
      assert_includes comparisons, "(#{guide.delete_prefix("docs/")})"
    end
  end
end
