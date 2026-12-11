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
  AGENT_GUIDE_EXAMPLES = [
    "examples/agents/purchase_order.rb",
    "examples/agents/stock_item.rb"
  ].freeze
  DOCUMENTS = GUIDES.merge(COMPARISONS).merge(
    "docs/comparisons.md" => [],
    "docs/agents.md" => AGENT_GUIDE_EXAMPLES
  ).freeze
  DASHES = [ "–", "—" ].freeze
  LINK = /(?<!!)\[[^\]]*\]\(([^)\s]+)\)/
  FENCED_CODE = /^[ \t]*```.*?^[ \t]*```[ \t]*$/m
  HEADING = /^ {0,3}\#{1,6}[ \t]+(.+?)(?:[ \t]+#+)?[ \t]*$/
  ANCHOR_PUNCTUATION = /[^\p{L}\p{M}\p{N}\p{Pc}\- ]/
  LINKED_DOCUMENTS = (
    %w[README.md CONTRIBUTING.md AGENTS.md CLAUDE.md CHANGELOG.md] +
    Dir.glob("{docs,examples}/**/*.md", base: ROOT).sort
  ).freeze

  LINKED_DOCUMENTS.each do |document|
    test "#{document} links only to files and headings that exist" do
      broken_links = relative_links(document).reject { |link| link_resolves?(document, link) }

      assert_empty broken_links, "#{document} links to missing #{broken_links.join(", ")}"
    end
  end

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
  end

  test "the comparisons page lists every comparison and the README links to it" do
    comparisons = File.read(File.join(ROOT, "docs/comparisons.md"))
    readme = File.read(File.join(ROOT, "README.md"))

    COMPARISONS.each_key do |comparison|
      assert_includes comparisons, "(#{comparison.delete_prefix("docs/")})"
    end
    assert_includes readme, "(docs/comparisons.md)"
  end

  test "GUIDES names every Markdown file in docs/guides and no other file" do
    guide_files = Dir.glob("docs/guides/*.md", base: ROOT).sort
    unlisted_guides = guide_files - GUIDES.keys
    missing_guides = GUIDES.keys - guide_files

    assert_empty unlisted_guides, "GUIDES does not name these files in docs/guides: #{unlisted_guides.join(", ")}"
    assert_empty missing_guides, "GUIDES names these files that are not in docs/guides: #{missing_guides.join(", ")}"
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

  private

  def relative_links(document)
    prose(File.join(ROOT, document)).scan(LINK).flatten.reject do |link|
      link.start_with?("http://", "https://", "mailto:")
    end
  end

  def link_resolves?(document, link)
    path, fragment = link.split("#", 2)
    source = File.join(ROOT, document)
    target = path.empty? ? source : File.expand_path(path, File.dirname(source))
    return false unless File.exist?(target)
    return true if fragment.nil? || File.extname(target) != ".md"

    heading_anchors(target).include?(fragment)
  end

  def heading_anchors(path)
    occurrences = {}
    prose(path).scan(HEADING).flatten.each do |heading|
      base = github_anchor(heading)
      anchor = base
      while occurrences.key?(anchor)
        occurrences[base] += 1
        anchor = "#{base}-#{occurrences[base]}"
      end
      occurrences[anchor] = 0
    end
    occurrences.keys
  end

  def github_anchor(heading)
    heading.delete("`").downcase.gsub(ANCHOR_PUNCTUATION, "").tr(" ", "-")
  end

  def prose(path)
    File.read(path).gsub(FENCED_CODE, "")
  end
end
