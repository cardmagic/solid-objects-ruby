# frozen_string_literal: true
# rbs_inline: enabled

require "database_test_helper"
require "rake"
require "solid_objects/doctor"
require "solid_objects/test_helper"
require "tmpdir"
require_relative "../../lib/generators/solid_objects/install_generator"
require_relative "../../lib/generators/solid_objects/ticket_demo_generator"

load File.expand_path("../../examples/quickstart/app/actors/ticket_sale.rb", __dir__)

class TicketDemoGeneratorTest < ActiveSupport::TestCase
  include SolidObjects::TestHelper

  ROOT = File.expand_path("../..", __dir__)
  ACTOR = "app/actors/ticket_sale.rb"
  GRANTS = "config/initializers/solid_objects_ticket_demo.rb"
  TASK = "lib/tasks/solid_objects_ticket_demo.rake"
  INITIALIZER = "config/initializers/solid_objects.rb"
  DENY_ALL_WARNING = "all five policies denied a neutral context; review the generated initializer before use"
  ACTOR_ARGUMENTS = { actor_id: "concert", operation: "hold", arguments: {}, authorization_context: nil }.freeze
  DELAYED_WORK_CHECK = <<~RUBY
    assert_equal 1, run_due_reminders(now: 11.minutes.from_now)
    assert_equal 1, drain_solid_objects(roles: [ :actors ])
  RUBY

  test "writes the README TicketSale actor, demo-only grants, and the demo task" do
    in_demo_application do |directory|
      assert_equal loaded_actor_source, File.read(File.join(directory, ACTOR))
      assert_match(/^# Demo only\./, File.read(File.join(directory, GRANTS)))
      assert_match(/^# Demo only\./, File.read(File.join(directory, TASK)))
    end
  end

  test "leaves the generated initializer deny-all" do
    in_demo_application do |directory|
      initializer = File.read(File.join(directory, INITIALIZER))

      assert_equal 6, initializer.scan("= ->(**) { false }").length
      refute_includes initializer, "TicketSale"
    end
  end

  test "the demo grants allow TicketSale messages and queries and nothing else" do
    in_demo_application do |directory|
      load_initializers(directory, INITIALIZER, GRANTS)
      configuration = SolidObjects.configuration

      assert configuration.authorize_message.call(actor_type: "TicketSale", **ACTOR_ARGUMENTS)
      assert configuration.authorize_query.call(actor_type: "TicketSale", **ACTOR_ARGUMENTS)
      refute configuration.authorize_message.call(actor_type: "ShoppingCart", **ACTOR_ARGUMENTS)
      refute configuration.authorize_query.call(actor_type: "ShoppingCart", **ACTOR_ARGUMENTS)
      refute configuration.authorize_destroy.call(actor_type: "TicketSale", actor_id: "concert", authorization_context: nil)
      refute configuration.authorize_subscription.call(actor_type: "TicketSale", actor_id: "concert", authorization_context: nil)
      refute configuration.authorize_administration.call(action: "doctor", resource: "runtime", resource_id: nil, authorization_context: nil)
      refute configuration.authorize_transmission.call(envelope: {}, authorization_context: nil)
    end
  end

  test "the demo grants keep the application policy for every other actor type" do
    in_demo_application do |directory|
      load_initializers(directory, INITIALIZER)
      SolidObjects.configuration.authorize_message = ->(actor_type:, **) { actor_type == "ShoppingCart" }
      load_initializers(directory, GRANTS)

      assert SolidObjects.configuration.authorize_message.call(actor_type: "ShoppingCart", **ACTOR_ARGUMENTS)
      assert SolidObjects.configuration.authorize_message.call(actor_type: "TicketSale", **ACTOR_ARGUMENTS)
      refute SolidObjects.configuration.authorize_message.call(actor_type: "GameRoom", **ACTOR_ARGUMENTS)
    end
  end

  test "the doctor keeps the deny-all warning with and without the demo grants" do
    in_demo_application do |directory|
      load_initializers(directory, INITIALIZER)
      without_grants = SolidObjects::Doctor.new.call.check(:authorization)
      load_initializers(directory, GRANTS)
      with_grants = SolidObjects::Doctor.new.call.check(:authorization)

      [ without_grants, with_grants ].each do |check|
        assert_equal :warn, check.status
        assert_equal DENY_ALL_WARNING, check.message
      end
    end
  end

  test "without the demo grants the generated initializer denies TicketSale" do
    in_demo_application do |directory|
      load_initializers(directory, INITIALIZER)

      assert_raises(SolidObjects::Unauthorized) { TicketSale.ref("concert").hold(buyer: "ada") }
    end
  end

  test "the demo task prints a checked hold on a new event at each run" do
    in_demo_application do |directory|
      load_initializers(directory, INITIALIZER, GRANTS)

      runs = 2.times.map { run_demo_task(directory) }

      events = runs.map { |output| output[/^Event: (ticket-demo-\h+)\./, 1] }
      assert_equal 2, events.compact.uniq.length, runs.join("\n")
      runs.each do |output|
        assert_includes output, %(PASS ada   => {"held" => true, "available" => 0})
        assert_includes output, %(PASS grace => {"held" => false, "available" => 0})
        assert_includes output, "PASS available => 0"
        assert_includes output, "Each run uses a new event"
        assert_includes output.squish, "bin/rails solid_objects:doctor still warns that all five policies denied a neutral context. That is expected."
        refute_includes output, "FAIL"
      end
      events.each do |event|
        state = TicketSale.ref(event).snapshot.to_h
        assert_equal 0, state.fetch("available")
        assert_equal [ "ada" ], state.fetch("holds").keys
      end
    end
  end

  test "the README and the agent guide show the result lines that the demo task prints" do
    in_demo_application do |directory|
      load_initializers(directory, INITIALIZER, GRANTS)
      results = run_demo_task(directory).lines.grep(/^PASS /).join

      [ "README.md", "docs/agents.md" ].each do |path|
        assert_includes File.read(File.join(ROOT, path)), "```text\n#{results}```", "#{path} shows other results"
      end
    end
  end

  test "the delayed-work lines of the agent guide release a ticket hold" do
    in_demo_application do |directory|
      assert_equal loaded_actor_source, File.read(File.join(directory, ACTOR)), "the loaded TicketSale is not the generated actor"
      load_initializers(directory, INITIALIZER, GRANTS)
      sale = TicketSale.ref("concert")
      sale.hold(buyer: "ada")
      assert_equal 0, sale.available
      guide_lines = agent_guide_delayed_work_check

      assert_equal DELAYED_WORK_CHECK, guide_lines, "docs/agents.md step 9 check 3 shows other lines"
      instance_eval(guide_lines, "docs/agents.md")

      state = sale.snapshot.to_h
      assert_equal 1, state.fetch("available")
      assert_empty state.fetch("holds")
    end
  end

  test "the demo task fails and names the mismatch when the actor gives an unexpected result" do
    in_demo_application do |directory|
      load_initializers(directory, INITIALIZER, GRANTS)
      TicketSale.ref("ticket-demo-taken").hold(buyer: "someone-else")
      error = nil

      output, error_output = with_event_suffix("taken") do
        capture_io { error = assert_raises(SystemExit) { invoke_demo_task(directory) } }
      end

      refute error.success?
      assert_includes output, %(FAIL ada   => {"held" => false, "available" => 0}; expected {"held" => true, "available" => 0})
      assert_includes error_output, "Solid Objects ticket demo failed"
    end
  end

  private

  # @rbs () { (String) -> void } -> void
  def in_demo_application
    Dir.mktmpdir("solid-objects-ticket-demo") do |directory|
      install = SolidObjects::Generators::InstallGenerator.new
      install.destination_root = directory
      demo = SolidObjects::Generators::TicketDemoGenerator.new
      demo.destination_root = directory
      capture_io do
        install.copy_initializer
        demo.invoke_all
      end

      yield directory
    end
  end

  # @rbs (String, *String) -> void
  def load_initializers(directory, *paths)
    paths.each { |path| load File.join(directory, path) }
  end

  # @rbs () -> String
  def loaded_actor_source
    File.read(File.join(ROOT, "examples/quickstart", ACTOR)).delete_prefix("# rbs_inline: enabled\n\n")
  end

  # @rbs () -> String
  def agent_guide_delayed_work_check
    guide = File.read(File.join(ROOT, "docs/agents.md"))
    verify = guide[/^## 9\. Verify the implementation\n(.*?)(?=^## )/m, 1] || flunk("docs/agents.md has no ## 9. Verify the implementation section")
    check = verify[/^3\. (.*?)(?=^4\. )/m, 1] || flunk("docs/agents.md step 9 has no check 3")
    code = check[/^ *```ruby\n(.*?)^ *```$/m, 1] || flunk("docs/agents.md step 9 check 3 has no Ruby block")
    code.gsub(/^ {3}/, "")
  end

  # @rbs (String) -> String
  def run_demo_task(directory)
    output, _error_output = capture_io { invoke_demo_task(directory) }
    output
  end

  # @rbs [T] (String) { () -> T } -> T
  def with_event_suffix(suffix)
    SecureRandom.define_singleton_method(:hex) { |*| suffix }
    yield
  ensure
    SecureRandom.singleton_class.send(:remove_method, :hex)
  end

  # @rbs (String) -> void
  def invoke_demo_task(directory)
    application = Rake::Application.new
    previous = Rake.application
    Rake.application = application
    Rake::Task.define_task(:environment)
    load File.join(directory, TASK)
    application["solid_objects:ticket_demo"].invoke
  ensure
    Rake.application = previous
  end
end
