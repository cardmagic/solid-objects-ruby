# rbs_inline: enabled
# frozen_string_literal: true

require "database_test_helper"
require "solid_objects/doctor"

class ReadmeQuickstartTest < ActiveSupport::TestCase
  ROOT = File.expand_path("../..", __dir__)
  FIT_CHECK = /when to use|use solid objects when|choose solid objects when/i
  CONTROLLER_HELPERS = /\bparams\b|\bcurrent_user\b|\brender\b/

  # @rbs () -> String
  def readme
    File.read(File.join(ROOT, "README.md"))
  end

  # @rbs (String) -> String
  def section(heading)
    readme[/^## #{Regexp.escape(heading)}\n(.*?)(?=^## )/m, 1] || flunk("README has no ## #{heading} section")
  end

  # @rbs () -> String
  def installation
    section("Installation")
  end

  # @rbs () -> String
  def ticket_hold
    section("An expiring ticket hold")
  end

  test "the installation starts from an empty directory and pins a released version" do
    version = installation[/bundle add solid_objects --version "([^"]+)"/, 1]

    refute_nil version, "the installation does not pin a solid_objects version"
    assert_match(/^## #{Regexp.escape(version)} - \d{4}-\d{2}-\d{2}$/, File.read(File.join(ROOT, "CHANGELOG.md")))
    assert_includes installation, <<~MARKDOWN
      ```bash
      rails new ticket_demo
      cd ticket_demo
      bundle add solid_objects --version "#{version}"
      bin/rails generate solid_objects:install
      bin/rails db:migrate
      bin/rails generate solid_objects:ticket_demo
      bin/rails solid_objects:ticket_demo
      ```
    MARKDOWN
  end

  test "the installation names the demo-only files and how to remove the demo grants" do
    prose = installation.squish

    assert_includes prose, "You edit no file."
    assert_includes prose, "`config/initializers/solid_objects_ticket_demo.rb` grants messages and queries to `TicketSale` only."
    assert_includes prose, "Delete `config/initializers/solid_objects_ticket_demo.rb` and every policy denies again."
    assert_includes prose, "Each run uses a new event, so a second run prints the same result."
    assert_includes installation, "```bash\nbin/rails solid_objects:doctor\n```"
  end

  test "the roadmap lists the ticket demo generator and what the quickstart check covers" do
    roadmap = File.read(File.join(ROOT, "docs/roadmap.md")).squish

    assert_includes roadmap, "`solid_objects:ticket_demo` generator"
    assert_includes roadmap, "`bundle exec rake quickstart` runs the generator once and then the task two times"
  end

  test "the agent guide installs with the demo generator before it asks for a policy" do
    guide = File.read(File.join(ROOT, "docs/agents.md"))
    install = guide[/^## 4\. Install\n(.*?)(?=^## )/m, 1] || flunk("docs/agents.md has no ## 4. Install section")

    assert_includes install, <<~MARKDOWN
      ```bash
      bundle add solid_objects
      bin/rails generate solid_objects:install
      bin/rails db:migrate
      bin/rails generate solid_objects:ticket_demo
      bin/rails solid_objects:ticket_demo
      ```
    MARKDOWN
    assert_includes install.squish, "You edit no file."
    refute_match FIT_CHECK, install
  end

  test "the installation names the first-run prerequisites and the older Rails caveat" do
    [ "Ruby 3.3 or newer", "Rails 7.1 or newer", "SQLite 3.35 or newer", "Rails 8.1.4 or newer" ].each do |requirement|
      assert_includes installation.squish, requirement
    end
    assert_includes installation, "(docs/operations.md#installing-and-upgrading)"
    assert_includes File.read(File.join(ROOT, "docs/operations.md")), "\n## Installing and upgrading\n"
  end

  test "the installation tells a reader with an older rails command to check the generated version" do
    prose = installation.squish

    refute_includes prose, "A new Rails application resolves Rails 8.1.4 or newer"
    assert_includes prose, "If `bin/rails --version` prints a version older than 8.1.4, read [Installing and upgrading](docs/operations.md#installing-and-upgrading) before you continue."
  end

  test "the installation shows the warning that the doctor prints for the generated policies" do
    deny = ->(**) { false }
    SolidObjects.configuration.authorize_message = deny
    SolidObjects.configuration.authorize_query = deny
    SolidObjects.configuration.authorize_destroy = deny
    SolidObjects.configuration.authorize_subscription = deny
    SolidObjects.configuration.authorize_administration = deny

    warning = SolidObjects::Doctor.new.call.to_s.lines.find { |line| line.start_with?("WARN authorization:") }

    refute_nil warning, "the doctor printed no authorization warning"
    assert_includes installation, "```text\n#{warning.chomp}\n```"
  end

  test "the walkthrough is a console session with the first-run results" do
    assert_includes ticket_hold, "```bash\nbin/rails console\n```"
    assert_includes ticket_hold, <<~MARKDOWN
      ```ruby
      sale = TicketSale.ref("concert")
      sale.hold(buyer: "ada")
      # => {"held" => true, "available" => 0}
      sale.hold(buyer: "grace")
      # => {"held" => false, "available" => 0}
      sale.available
      # => 0
      ```
    MARKDOWN
    prose = ticket_hold.squish
    assert_includes prose, "first run on a fresh database or a new `ticket_demo` app"
    assert_includes prose, "the keys are strings"
  end

  test "the walkthrough uses no controller helpers and does not call the console check concurrent" do
    refute_match CONTROLLER_HELPERS, ticket_hold
    refute_match(/concurrent/i, ticket_hold)
  end

  test "the walkthrough restarts the runtime and releases the ticket" do
    prose = ticket_hold.squish

    assert_includes ticket_hold, "```bash\nbundle exec solid_objects start\n```"
    assert_includes prose, "ten-minute reminder"
    assert_includes prose, "stop the `bundle exec solid_objects start` process before the deadline and restart it afterwards."
    assert_includes prose, "`sale.available` is `1`"
  end

  test "the edited sections carry no fit-check copy" do
    refute_match FIT_CHECK, installation
    refute_match FIT_CHECK, ticket_hold
  end

  test "every Contents link resolves to a README heading" do
    anchors = readme.scan(/^## (.+)$/).flatten.map { |heading| heading.downcase.gsub(/[^a-z0-9 -]/, "").tr(" ", "-") }
    links = readme[/^## Contents\n(.*?)(?=^## )/m, 1].scan(/\]\(#([^)]+)\)/).flatten

    refute_empty links
    links.each { |link| assert_includes anchors, link, "Contents links to missing ##{link}" }
  end
end
