# frozen_string_literal: true
# rbs_inline: enabled

require "test_helper"
require "agent_guide_test_helper"
require "rake"

class AgentGuideVerifyStepTest < ActiveSupport::TestCase
  include AgentGuideTestHelper

  ROOT = File.expand_path("../..", __dir__)
  PROOF_CLAIMS = {
    "quickstart" => "exactly one buyer",
    "at_least_once" => "the same `context.id`",
    "fencing" => "SQLite only"
  }.freeze
  LINK = /(?<!!)\[[^\]]*\]\(([^)\s]+)\)/

  # @rbs () -> String
  def proofs
    agent_guide_verify_step[/^- `bundle exec rake .*/m] || flunk("docs/agents.md step 9 lists no rake proofs")
  end

  # @rbs (String) -> String
  def proof(task)
    proofs.split(/^- /).find { |item| item.start_with?("`bundle exec rake #{task}`") } || flunk("docs/agents.md step 9 does not list rake #{task}")
  end

  # @rbs () -> Rake::Application
  def rakefile_tasks
    application = Rake::Application.new
    previous = Rake.application
    Rake.application = application
    Dir.chdir(ROOT) { load File.join(ROOT, "Rakefile") }
    application
  ensure
    Rake.application = previous
  end

  # @rbs (String) -> String
  def slug(heading)
    heading.downcase.gsub(/[^a-z0-9 -]/, "").tr(" ", "-")
  end

  # @rbs (String) -> Hash[String, String]
  def sections(path)
    prose = File.read(path).gsub(/^ *```.*?^ *```$/m, "")
    prose.split(/^(?=#+ )/).filter_map do |section|
      heading = section[/\A#+ (.+)$/, 1]
      [ slug(heading), section ] if heading
    end.to_h
  end

  test "check 2 shows the base class from the development guide and says why it is needed" do
    development = File.read(File.join(ROOT, "docs/development.md"))
    base_class = development[/^Use an actor-specific base class:\n\n(```ruby\n.*?^```\n)/m, 1] || flunk("docs/development.md has no base class snippet")

    assert_equal ruby_block(base_class), ruby_block(agent_guide_check(2))
    assert_includes agent_guide_check(2).squish, "Rails transactional tests keep the connection in an outer transaction"
    assert_includes agent_guide_check(2), "`SolidObjects::SyncInsideTransaction`"
  end

  test "check 3 says that time travel does not move the database clock and names the now keyword" do
    assert_includes agent_guide_check(3).squish,
      "Rails time travel does not move the database clock that reminder claims use, so pass an explicit test instant to `run_due_reminders(now:)`."
  end

  test "step 9 names each proof task and the Rakefile defines it" do
    named = agent_guide_verify_step.scan(/`bundle exec rake (\w+)`/).flatten.uniq
    application = rakefile_tasks

    assert_equal PROOF_CLAIMS.keys.sort, named.sort
    named.each do |task|
      refute_nil application.lookup(task), "the Rakefile does not define #{task}"
    end
  end

  test "each proof links to a section that exists and repeats a claim of that section" do
    PROOF_CLAIMS.each do |task, claim|
      links = proof(task).scan(LINK).flatten

      refute_empty links, "rake #{task} has no link"
      assert_includes proof(task).squish, claim, "rake #{task} does not say #{claim}"
      links.each do |link|
        path, anchor = link.split("#", 2)
        target = File.expand_path(path, File.dirname(AGENT_GUIDE))

        assert File.exist?(target), "rake #{task} links to missing #{path}"
        section = sections(target)[anchor] || flunk("rake #{task} links to missing section #{link}")
        assert_includes section.squish, claim, "#{link} does not say #{claim}"
      end
    end
  end

  test "step 9 keeps the host application tests link" do
    assert_includes agent_guide_verify_step, "(development.md#host-application-tests)"
    assert sections(File.join(ROOT, "docs/development.md")).key?("host-application-tests")
  end

  test "the proofs do not claim exactly once" do
    refute_match(/exactly[ -]once/i, agent_guide_verify_step)
  end
end
