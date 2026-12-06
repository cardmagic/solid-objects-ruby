# rbs_inline: enabled
# frozen_string_literal: true

require "database_test_helper"
require "json"
require "solid_objects/doctor"
require "solid_objects/test_helper"
require_relative "../../examples/quickstart/app/actors/ticket_sale"

class ReadmeQuickstartTest < ActiveSupport::TestCase
  include SolidObjects::TestHelper

  ROOT = File.expand_path("../..", __dir__)
  ACTOR_PATH = File.join(ROOT, "examples/quickstart/app/actors/ticket_sale.rb")
  INITIALIZER_TEMPLATE = File.join(ROOT, "lib/generators/solid_objects/templates/solid_objects.rb")
  GENERATED_POLICIES = %i[
    authorize_message
    authorize_query
    authorize_destroy
    authorize_subscription
    authorize_administration
    authorize_transmission
  ].freeze
  DEMO_GRANTS = %i[authorize_message authorize_query].freeze
  FIT_CHECK = /when to use|use solid objects when|choose solid objects|choose when|good fit|bad fit/i
  RACE_CLAIM = /\b(?:concurrent\w*|races?|racing)\b|at the same time/i
  DASHES = [ "–", "—" ].freeze
  CONSOLE_SESSION = <<~MARKDOWN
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

  setup do
    TicketSale.ensure_registered!
  end

  # @rbs () -> String
  def readme
    File.read(File.join(ROOT, "README.md"))
  end

  # @rbs (String) -> String
  def section(heading)
    readme[/^## #{Regexp.escape(heading)}\n(.*?)(?=^## |\z)/m, 1] || flunk("README.md has no ## #{heading} section")
  end

  # @rbs (String) -> String
  def prose(heading)
    section(heading).gsub(/^```.*?^```$/m, "").squish
  end

  # @rbs () -> String
  def documented_console_session
    section("An expiring ticket hold").scan(/^```ruby\n.*?^```$/m).find { |block| block.include?("TicketSale.ref(") } ||
      flunk("README.md has no TicketSale console session")
  end

  # @rbs () -> Array[Hash[String, bool | Integer] | Integer]
  def documented_results
    documented_console_session.scan(/^# => (.+)$/).flatten.map { |result| JSON.parse(result.gsub(" => ", ": ")) }
  end

  # @rbs (String) -> Array[String]
  def heading_anchors(markdown)
    occurrences = {}
    markdown.gsub(/^```.*?^```$/m, "").scan(/^\#{1,6} (.+)$/).flatten.map do |heading|
      base = heading.downcase.gsub(/[^\p{Word}\- ]/, "").tr(" ", "-")
      anchor = base
      anchor = "#{base}-#{occurrences[base] += 1}" while occurrences.key?(anchor)
      occurrences[anchor] = 0
      anchor
    end
  end

  test "the installation section starts from an empty directory and pins a released version" do
    installation = section("Installation")
    version = installation[/^bundle add solid_objects --version "([^"]+)"$/, 1]

    refute_nil version, "the installation section does not pin a solid_objects version"
    assert_includes installation, <<~MARKDOWN
      From an empty directory:

      ```bash
      rails new ticket_demo
      cd ticket_demo
      bundle add solid_objects --version "#{version}"
      bin/rails generate solid_objects:install
      bin/rails db:migrate
      bin/rails solid_objects:doctor
      ```
    MARKDOWN
    assert_match(/^## #{Regexp.escape(version)} - \d{4}-\d{2}-\d{2}$/, File.read(File.join(ROOT, "CHANGELOG.md")))
    assert_operator Gem::Version.new(version), :<=, Gem::Version.new(SolidObjects::VERSION)
  end

  test "the installation section names the prerequisites of the walkthrough" do
    installation = prose("Installation")

    assert_includes installation, "Ruby 3.3 or newer"
    assert_includes installation, "Rails 7.1 or newer"
    assert_includes installation, "SQLite 3.35 or newer"
    assert_includes installation, "the `rails` command"
    assert_includes installation, "`rails new` uses SQLite by default"
  end

  test "the installation section sends older Rails applications to the upgrade guide before the commands" do
    installation = prose("Installation")
    upgrade_link = "[Installing and upgrading](docs/operations.md#installing-and-upgrading)"

    assert_includes installation, "A new Rails application resolves Rails 8.1.4 or newer, which works with the `json` gem."
    assert_includes installation, "If `rails --version` shows an older version, or for an older Rails application, read #{upgrade_link}"
    assert_operator section("Installation").index(upgrade_link), :<, section("Installation").index("```bash\nrails new ticket_demo\n"),
      "the reader runs the install commands before the Rails version caveat"
    assert_includes File.read(File.join(ROOT, "docs/operations.md")), "\n## Installing and upgrading\n"
  end

  test "the installation section shows the warning that the doctor prints for the generated initializer" do
    load INITIALIZER_TEMPLATE

    warning = SolidObjects::Doctor.new.call.to_s.lines.map(&:chomp).find do |line|
      line.start_with?("WARN authorization:")
    end

    refute_nil warning, "the doctor printed no authorization warning for the generated policies"
    assert_includes section("Installation"), "```text\n#{warning}\n```"
    assert_includes prose("Installation"), "`config/initializers/solid_objects.rb`"
  end

  test "the installation section grants only messages and queries for the local demo" do
    installation = section("Installation")

    assert_includes installation, <<~MARKDOWN
      ```ruby
      SolidObjects.configure do |configuration|
        configuration.authorize_message = ->(**) { true }
        configuration.authorize_query = ->(**) { true }
      end
      ```
    MARKDOWN
    (GENERATED_POLICIES - DEMO_GRANTS).each do |policy|
      refute_includes installation, "configuration.#{policy} = ->(**) { true }"
    end
    assert_includes prose("Installation"), "Do not change the other generated policies."
    assert_includes prose("Installation"),
      "Production policies must bind actor IDs and operations to the authenticated user or tenant."
  end

  test "the ticket hold section shows the exact quickstart actor" do
    actor = File.read(ACTOR_PATH).delete_prefix("# rbs_inline: enabled\n\n")

    assert_includes section("An expiring ticket hold"), "```ruby\n#{actor}```"
  end

  test "the ticket hold section walks through a console session instead of a controller" do
    ticket_hold = section("An expiring ticket hold")

    assert_includes ticket_hold, "```bash\nbin/rails console\n```"
    assert_includes ticket_hold, CONSOLE_SESSION
    assert_includes ticket_hold, "```bash\nbundle exec solid_objects start\n```"
    assert_operator ticket_hold.index("bundle exec solid_objects start"), :<, ticket_hold.index("In a second terminal"),
      "the console step asks for a second terminal before the runtime starts in the first one"
    assert_operator ticket_hold.index("In a second terminal"), :<, ticket_hold.index("bin/rails console")
    refute_includes ticket_hold, "params.require"
    refute_includes ticket_hold, "current_user"
  end

  test "the ticket hold section explains the first-run results" do
    ticket_hold = prose("An expiring ticket hold")

    assert_includes ticket_hold, "first run on a fresh database or a new `ticket_demo` app"
    assert_includes ticket_hold, "one after the other, so ada always gets the ticket"
    assert_includes ticket_hold, '`{"held" => false, "available" => 0}` for both buyers'
    assert_includes ticket_hold, "the keys are strings"
    refute_match RACE_CLAIM, ticket_hold
  end

  test "the race pattern finds a concurrency claim and ignores names that contain race" do
    [ "Concurrent calls commit one at a time.", "The buyers race.", "Two races", "calls at the same time" ].each do |text|
      assert_match RACE_CLAIM, text
    end
    [ "grace does not get the ticket.", "a stack trace", "embrace the reminder" ].each do |text|
      refute_match RACE_CLAIM, text
    end
  end

  test "the ticket hold section describes the restart without a ten-minute wait" do
    ticket_hold = prose("An expiring ticket hold")

    assert_includes ticket_hold, "ten-minute reminder"
    assert_includes ticket_hold, "Stop the runtime before the deadline and restart it afterwards."
    assert_includes ticket_hold, "After the reminder runs, `sale.available` is `1`."
  end

  test "the console session returns the documented first-run results" do
    sale = TicketSale.ref("concert")

    assert_equal documented_results, [ sale.hold(buyer: "ada"), sale.hold(buyer: "grace"), sale.available ]
  end

  test "the same holds on the same database refuse both buyers before the reminder runs" do
    sale = TicketSale.ref("concert")
    sale.hold(buyer: "ada")
    sale.hold(buyer: "grace")

    refusal = { "held" => false, "available" => 0 }
    assert_equal [ refusal, refusal ], [ sale.hold(buyer: "ada"), sale.hold(buyer: "grace") ]
  end

  test "the reminder returns the ticket after the deadline" do
    sale = TicketSale.ref("concert")
    sale.hold(buyer: "ada")

    assert_equal 0, run_due_reminders(now: 9.minutes.from_now)
    assert_equal 1, run_due_reminders(now: 11.minutes.from_now)
    drain_solid_objects(roles: [ :actors ])
    assert_equal 1, sale.available
  end

  test "the edited sections contain no fit-check copy and no long dashes" do
    [ "Installation", "An expiring ticket hold" ].each do |heading|
      refute_match FIT_CHECK, section(heading), "## #{heading} contains fit-check copy"
      DASHES.each do |dash|
        refute_includes section(heading), dash, "## #{heading} contains #{dash.unpack1("U").to_s(16)}"
      end
    end
  end

  test "the anchor helper follows GitHub for Unicode, repeated, and fenced headings" do
    markdown = <<~MARKDOWN
      ## Café guide

      ## Guides

      ```markdown
      ## Not a heading
      ```

      ### Guides
    MARKDOWN

    assert_equal [ "café-guide", "guides", "guides-1" ], heading_anchors(markdown)
  end

  test "each Contents entry resolves to a README heading" do
    anchors = heading_anchors(readme)
    contents = section("Contents").scan(/^- \[[^\]]+\]\(#([^)]+)\)$/).flatten

    refute_empty contents
    contents.each do |anchor|
      assert_includes anchors, anchor, "the Contents entry ##{anchor} has no heading"
    end
  end
end
