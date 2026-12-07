# rbs_inline: enabled
# frozen_string_literal: true

require "database_test_helper"
require "solid_objects/doctor"
require "tmpdir"
require_relative "../../lib/generators/solid_objects/install_generator"

class GeneratedInitializerPoliciesTest < ActiveSupport::TestCase
  ROOT = File.expand_path("../..", __dir__)
  INITIALIZER = "config/initializers/solid_objects.rb"
  POLICY_LINE = /^\s*configuration\.authorize_\w+ =/
  DENY = "= ->(**) { false }"
  EXAMPLE_START = /^\s*# service_policy = lambda/
  EXAMPLE_END = /^\s*# configuration\.authorize_query = service_policy$/
  DENY_ALL_WARNING = "all five policies denied a neutral context; review the generated initializer before use"
  OWNED_CALL = {
    actor_type: "LedgerAccount",
    actor_id: "101",
    operation: "close_statement",
    arguments: {}
  }.freeze

  Accounts = Data.define(:ids) do
    # @rbs (id: String) -> bool
    def exists?(id:) = ids.include?(id)
  end
  Tenant = Data.define(:accounts)

  setup do
    load File.join(ROOT, "examples/authorization/service_principal.rb") unless defined?(::ServicePrincipal)
  end

  test "every policy line that the generated initializer sets denies" do
    in_generated_application do |directory|
      policy_lines = File.read(File.join(directory, INITIALIZER)).lines.grep(POLICY_LINE).map(&:strip)

      policy_lines.each do |line|
        assert line.end_with?(DENY), "the generated initializer allows a call: #{line}"
      end
      assert_equal 6, policy_lines.length
    end
  end

  test "the loaded initializer denies an owned call for every policy" do
    in_generated_application do |directory|
      load File.join(directory, INITIALIZER)
      configuration = SolidObjects.configuration

      refute configuration.authorize_message.call(**OWNED_CALL, authorization_context: principal)
      refute configuration.authorize_query.call(**OWNED_CALL, authorization_context: principal)
      refute configuration.authorize_destroy.call(actor_type: "LedgerAccount", actor_id: "101", authorization_context: principal)
      refute configuration.authorize_subscription.call(actor_type: "LedgerAccount", actor_id: "101", authorization_context: principal)
      refute configuration.authorize_administration.call(action: "doctor", resource: "runtime", resource_id: nil, authorization_context: { source: "cli" })
      refute configuration.authorize_transmission.call(envelope: {}, authorization_context: principal)
    end
  end

  test "the commented message and query example binds the actor to the principal" do
    in_generated_application do |directory|
      load File.join(directory, INITIALIZER)
      load_commented_example(directory)
      configuration = SolidObjects.configuration

      [ configuration.authorize_message, configuration.authorize_query ].each do |policy|
        assert policy.call(**OWNED_CALL, authorization_context: principal)
        refute policy.call(**OWNED_CALL, actor_id: "201", authorization_context: principal)
        refute policy.call(**OWNED_CALL, actor_type: "ShoppingCart", authorization_context: principal)
        refute policy.call(**OWNED_CALL, operation: "apply", authorization_context: principal)
        refute policy.call(**OWNED_CALL, authorization_context: nil)
        refute policy.call(**OWNED_CALL, authorization_context: "close_statement_job")
      end
      refute configuration.authorize_destroy.call(actor_type: "LedgerAccount", actor_id: "101", authorization_context: principal)
    end
  end

  test "the doctor prints the deny-all warning word for word for an untouched initializer" do
    in_generated_application do |directory|
      load File.join(directory, INITIALIZER)

      check = SolidObjects::Doctor.new.call.check(:authorization)

      assert_equal :warn, check.status
      assert_equal DENY_ALL_WARNING, check.message
    end
  end

  private

  # @rbs () -> untyped
  def principal
    ::ServicePrincipal.new(
      tenant: Tenant.new(accounts: Accounts.new(ids: [ "101", "102" ])),
      operations: [ "close_statement" ]
    )
  end

  # @rbs () { (String) -> void } -> void
  def in_generated_application
    Dir.mktmpdir("solid-objects-install") do |directory|
      generator = SolidObjects::Generators::InstallGenerator.new
      generator.destination_root = directory
      capture_io { generator.copy_initializer }

      yield directory
    end
  end

  # @rbs (String) -> void
  def load_commented_example(directory)
    lines = File.read(File.join(directory, INITIALIZER)).lines
    first = lines.index { |line| line.match?(EXAMPLE_START) } || flunk("the generated initializer has no commented service_policy example")
    last = lines.index { |line| line.match?(EXAMPLE_END) } || flunk("the commented example does not set authorize_query")
    code = lines[first..last].map { |line| line.sub(/^\s*# ?/, "") }.join
    path = File.join(directory, "uncommented_policy.rb")
    File.write(path, "SolidObjects.configure do |configuration|\n#{code}end\n")

    load path
  end
end
