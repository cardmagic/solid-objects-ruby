# frozen_string_literal: true

require_relative "guide_test_helper"
require "solid_objects/doctor"
require_relative "../../examples/quickstart/app/actors/ticket_sale"

class ReadmeQuickstartTest < ActiveSupport::TestCase
  include SolidObjects::TestHelper

  ROOT = File.expand_path("../..", __dir__)
  PINNED_INSTALL = /\Abundle add solid_objects --version "(\d+\.\d+\.\d+)"\z/
  CONSOLE_CALLS = [
    'sale = TicketSale.ref("concert")',
    'sale.hold(buyer: "ada")',
    'sale.hold(buyer: "grace")',
    "sale.available"
  ].freeze

  setup do
    TicketSale.ensure_registered!
  end

  test "the installation starts from an empty directory and pins one version" do
    commands = fenced_blocks(section("Installation"), "bash").first.lines(chomp: true)

    assert_equal [ "rails new ticket_demo", "cd ticket_demo" ], commands.first(2)
    assert_match PINNED_INSTALL, commands[2]
    assert_equal(
      [ "bin/rails generate solid_objects:install", "bin/rails db:migrate", "bin/rails solid_objects:doctor" ],
      commands.drop(3)
    )
  end

  test "the installation pins a released version" do
    commands = fenced_blocks(section("Installation"), "bash").first.lines(chomp: true)
    version = commands.filter_map { |command| command[PINNED_INSTALL, 1] }.first

    assert_match(/^## #{Regexp.escape(version.to_s)} - \d{4}-\d{2}-\d{2}$/, read("CHANGELOG.md"))
  end

  test "the installation shows the warning the doctor prints for the generated policies" do
    deny = ->(**) { false }
    %i[authorize_message authorize_query authorize_destroy authorize_subscription authorize_administration].each do |policy|
      SolidObjects.configuration.public_send(:"#{policy}=", deny)
    end
    warning = SolidObjects::Doctor.new.call.to_s.lines(chomp: true).find { |line| line.start_with?("WARN authorization:") }

    assert_includes fenced_blocks(section("Installation"), "text"), "#{warning}\n"
  end

  test "the installation tells a reader to check the Rails version that rails new made" do
    minimum = read("docs/operations.md")[/works only with Active Support (\d+\.\d+\.\d+) or newer/, 1]
    installation = prose("Installation")

    assert_includes installation, "`bin/rails --version` shows a version older than #{minimum}"
    assert_includes installation, "(docs/operations.md#installing-and-upgrading)"
  end

  test "the installation names the line the doctor prints for an incompatible json gem" do
    json_compatibility = Struct.new(:problem).new("Active Support cannot decode JSON")
    report = SolidObjects::Doctor.new(json_compatibility:).call.to_s.lines(chomp: true)
    failure = report.find { |line| line.start_with?("FAIL") && line.include?(" json: ") }

    assert_includes prose("Installation"), "the doctor prints `#{failure[/\A\S+ json/]}`"
  end

  test "the console session returns the results the README shows on a first run" do
    session = console_session
    sale = TicketSale.ref("concert")

    assert_equal CONSOLE_CALLS, session.map(&:first)
    assert_equal(
      session.drop(1).map(&:last),
      [ sale.hold(buyer: "ada"), sale.hold(buyer: "grace"), sale.available ]
    )
  end

  test "the same holds on the same database are refused for both buyers" do
    sale = TicketSale.ref("concert")
    [ "ada", "grace" ].each { |buyer| sale.hold(buyer:) }
    refused = { "held" => false, "available" => 0 }

    assert_equal [ refused, refused ], [ "ada", "grace" ].map { |buyer| sale.hold(buyer:) }
    assert_includes prose("An expiring ticket hold"), '`{"held" => false, "available" => 0}` for both buyers'
  end

  test "a repeat hold after the reminder runs gets the ticket again" do
    sale = TicketSale.ref("concert")
    [ "ada", "grace" ].each { |buyer| sale.hold(buyer:) }

    run_due_reminders(now: 11.minutes.from_now)
    drain_solid_objects(roles: [ :actors ])

    assert_equal({ "held" => true, "available" => 0 }, sale.hold(buyer: "ada"))
    assert_includes(
      prose("An expiring ticket hold"),
      "A second run of the same holds on the same database, before the reminder runs, " \
      'returns `{"held" => false, "available" => 0}` for both buyers'
    )
  end

  test "the reminder returns the ticket after it runs" do
    sale = TicketSale.ref("concert")
    sale.hold(buyer: "ada")

    run_due_reminders(now: 11.minutes.from_now)
    drain_solid_objects(roles: [ :actors ])

    assert_equal 1, sale.available
    assert_includes prose("An expiring ticket hold"), "`sale.available` is `1`"
  end

  private

  def read(path)
    File.read(File.join(ROOT, path))
  end

  def section(heading)
    read("README.md")[/^## #{Regexp.escape(heading)}\n(.*?)(?=^## )/m, 1].to_s
  end

  def fenced_blocks(text, language)
    text.scan(/^```#{language}\n(.*?)^```$/m).flatten
  end

  def prose(heading)
    section(heading).gsub(/^```.*?^```$/m, "").split.join(" ")
  end

  def console_session
    block = fenced_blocks(section("An expiring ticket hold"), "ruby").find { |code| code.start_with?(CONSOLE_CALLS.first) }
    block.to_s.lines(chomp: true).slice_before { |line| !line.start_with?("# => ") }.map do |call, result|
      [ call, result && JSON.parse(result.delete_prefix("# => ").gsub(" => ", ": ")) ]
    end
  end
end
