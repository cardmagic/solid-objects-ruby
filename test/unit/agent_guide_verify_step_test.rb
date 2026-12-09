# frozen_string_literal: true
# rbs_inline: enabled

require "test_helper"
require "rake"

class AgentGuideVerifyStepTest < ActiveSupport::TestCase
  ROOT = File.expand_path("../..", __dir__)
  GUIDE = File.join(ROOT, "docs/agents.md")
  PROOF_TASKS = %w[quickstart at_least_once fencing].freeze
  LINK = /(?<!!)\[[^\]]*\]\(([^)\s]+)\)/

  # @rbs () -> String
  def verify_step
    File.read(GUIDE)[/^## 9\. Verify the implementation\n(.*?)(?=^## )/m, 1] || flunk("docs/agents.md has no ## 9. Verify the implementation section")
  end

  # @rbs (Integer) -> String
  def check(number)
    verify_step[/^#{number}\. (.*?)(?=^#{number + 1}\. )/m, 1] || flunk("docs/agents.md step 9 has no check #{number}")
  end

  # @rbs (String) -> String
  def ruby_block(markdown)
    code = markdown[/^ *```ruby\n(.*?)^ *```$/m, 1] || flunk("no Ruby block in:\n#{markdown}")
    indentation = code[/\A */]
    code.gsub(/^#{indentation}/, "")
  end

  # @rbs () -> String
  def proofs
    verify_step[/^- `bundle exec rake .*/m] || flunk("docs/agents.md step 9 lists no rake proofs")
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

  # @rbs (String) -> Array[String]
  def anchors(path)
    File.read(path).scan(/^#+ (.+)$/).flatten.map { |heading| heading.downcase.gsub(/[^a-z0-9 -]/, "").tr(" ", "-") }
  end

  test "check 2 shows the base class from the development guide and says why it is needed" do
    development = File.read(File.join(ROOT, "docs/development.md"))
    base_class = development[/^Use an actor-specific base class:\n\n(```ruby\n.*?^```\n)/m, 1] || flunk("docs/development.md has no base class snippet")

    assert_equal ruby_block(base_class), ruby_block(check(2))
    assert_includes check(2).squish, "Rails transactional tests keep the connection in an outer transaction"
    assert_includes check(2), "`SolidObjects::SyncInsideTransaction`"
  end

  test "check 3 says that time travel does not move the database clock" do
    assert_includes check(3).squish, "Rails time travel does not move the database clock that reminder claims use"
  end

  test "step 9 names each proof task and the Rakefile defines it" do
    named = verify_step.scan(/`bundle exec rake (\w+)`/).flatten.uniq
    application = rakefile_tasks

    assert_equal PROOF_TASKS.sort, named.sort
    named.each do |task|
      refute_nil application.lookup(task), "the Rakefile does not define #{task}"
    end
  end

  test "each proof links to a section that exists" do
    PROOF_TASKS.each do |task|
      links = proof(task).scan(LINK).flatten

      refute_empty links, "rake #{task} has no link"
      links.each do |link|
        path, anchor = link.split("#", 2)
        target = File.expand_path(path, File.dirname(GUIDE))

        assert File.exist?(target), "rake #{task} links to missing #{path}"
        assert_includes anchors(target), anchor, "rake #{task} links to missing section #{link}"
      end
    end
  end

  test "step 9 keeps the host application tests link" do
    assert_includes verify_step, "(development.md#host-application-tests)"
    assert_includes anchors(File.join(ROOT, "docs/development.md")), "host-application-tests"
  end

  test "the proofs do not claim more than their sources" do
    assert_includes proof("fencing"), "SQLite only"
    refute_match(/exactly[ -]once/i, verify_step)
  end
end
