# rbs_inline: enabled
# frozen_string_literal: true

require "database_test_helper"
require "solid_objects/doctor"

class ReadmeQuickstartTest < ActiveSupport::TestCase
  ROOT = File.expand_path("../..", __dir__)
  FIT_CHECK = /when to use|use solid objects when|choose solid objects when/i
  CONTROLLER_HELPERS = /\bparams\b|\bcurrent_user\b|\brender\b/
  DEMO_GENERATOR = "solid_objects:ticket_demo"
  PINNED_RELEASE_NOTE = "The commands below pin a release that does not have the `solid_objects:ticket_demo` generator yet. " \
    "The next release adds it. Until then, `bin/rails generate solid_objects:ticket_demo` prints `Could not find generator`. " \
    "Stop after `bin/rails db:migrate` and follow [An expiring ticket hold](#an-expiring-ticket-hold), " \
    "which adds the actor and the grants by hand."
  MISSING_GENERATOR_NOTE = "The `solid_objects:ticket_demo` generator is in solid_objects 1.2.2 and later. " \
    "If `bin/rails generate solid_objects:ticket_demo` prints `Could not find generator`, the installed gem is older than 1.2.2."
  STALE_GENERATOR_NOTE = "does not have the demo generator yet"

  # @rbs () -> String
  def readme
    File.read(File.join(ROOT, "README.md"))
  end

  # @rbs () -> String
  def pinned_version
    installation[/bundle add solid_objects --version "([^"]+)"/, 1] || flunk("the installation does not pin a solid_objects version")
  end

  # @rbs () -> String
  def pinned_and_older_releases
    File.read(File.join(ROOT, "CHANGELOG.md"))[/^## #{Regexp.escape(pinned_version)} - .*/m].to_s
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

  # @rbs () -> String
  def agent_guide_install
    guide = File.read(File.join(ROOT, "docs/agents.md"))
    guide[/^## 4\. Install\n(.*?)(?=^## )/m, 1] || flunk("docs/agents.md has no ## 4. Install section")
  end

  test "the installation starts from an empty directory and pins a released version" do
    version = pinned_version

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

  test "the installation says that the pinned release lacks the demo generator exactly while it does" do
    prose = installation.squish
    pinned_release_has_generator = pinned_and_older_releases.include?(DEMO_GENERATOR)
    note_position = prose.index(PINNED_RELEASE_NOTE)

    assert_equal !pinned_release_has_generator, !note_position.nil?,
      "the README pins #{pinned_version}; the note must be present only while that release lacks #{DEMO_GENERATOR}"
    return if note_position.nil?

    assert_operator note_position, :<, prose.index("```bash rails new ticket_demo").to_i,
      "the note must come before the commands that it qualifies"
  end

  test "the agent guide and the quickstart recipe name the first release with the demo generator and the fallback for older gems" do
    guide = File.read(File.join(ROOT, "docs/agents.md")).squish
    recipe = File.read(File.join(ROOT, "examples/quickstart/README.md")).squish

    assert_includes guide, "#{MISSING_GENERATOR_NOTE} Skip the two demo commands, and do steps 5 and 6 by hand."
    assert_includes recipe, "#{MISSING_GENERATOR_NOTE} Skip this section, and do steps 3 and 4."
    refute_includes guide, STALE_GENERATOR_NOTE
    refute_includes recipe, STALE_GENERATOR_NOTE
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

  test "the agent guide creates the application from an empty directory before it adds the gem" do
    install = agent_guide_install
    rails_new = install.index("\nrails new ticket_demo\n")
    change_directory = install.index("\ncd ticket_demo\n")
    bundle_add = install.index("\nbundle add solid_objects\n")

    refute_nil rails_new, "step 4 does not run rails new ticket_demo"
    refute_nil change_directory, "step 4 does not run cd ticket_demo"
    refute_nil bundle_add, "step 4 does not run bundle add solid_objects"
    assert_operator rails_new, :<, change_directory, "rails new ticket_demo must come before cd ticket_demo"
    assert_operator change_directory, :<, bundle_add, "cd ticket_demo must come before bundle add solid_objects"
  end

  test "the agent guide says when to skip rails new and what to read for an older rails command" do
    prose = agent_guide_install.squish

    assert_includes prose, "From an empty directory, create the application first:"
    assert_includes prose, "If the Rails application already exists, skip those two commands and start at `bundle add solid_objects`."
    assert_includes prose, "`rails new` uses SQLite by default."
    assert_includes prose, "If `bin/rails --version` prints a version older than 8.1.4, read [Installing and upgrading](operations.md#installing-and-upgrading) before you continue."
    assert_includes File.read(File.join(ROOT, "docs/operations.md")), "\n## Installing and upgrading\n"
  end

  test "the agent guide installs with the demo generator before it asks for a policy" do
    install = agent_guide_install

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
