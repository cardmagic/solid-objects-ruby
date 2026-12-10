# rbs_inline: enabled
# frozen_string_literal: true

require "test_helper"

class AuthorizationExamplesTest < ActiveSupport::TestCase
  ROOT = File.expand_path("../..", __dir__)
  DOCUMENT = "docs/authorization.md"
  PRINCIPAL = "examples/authorization/service_principal.rb"
  POLICY = "examples/authorization/solid_objects.rb"
  JOB = "examples/authorization/close_statement_job.rb"
  CONTROLLER = "examples/application/app/controllers/application_controller.rb"
  POLICIES = %i[authorize_message authorize_query].freeze
  GUIDES = [ "README.md", *Dir.glob("{docs,examples}/**/*.md", base: ROOT) ].freeze
  ALLOW_ALL = "->(**) { true }"
  REPLACE_SENTENCE = "before the app accepts actor IDs from a caller."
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
    load File.join(ROOT, PRINCIPAL) unless defined?(::ServicePrincipal)
    load File.join(ROOT, POLICY)
  end

  test "docs/authorization.md embeds the principal, the policy, the job, and the controller verbatim" do
    document = File.read(File.join(ROOT, DOCUMENT))

    [ PRINCIPAL, POLICY, JOB, CONTROLLER ].each do |example|
      code = File.read(File.join(ROOT, example)).delete_prefix("# rbs_inline: enabled\n\n")
      assert document.include?("```ruby\n#{code}```"), "#{DOCUMENT} does not embed the current #{example}"
    end
  end

  test "allows a principal to act on an account that its tenant owns" do
    POLICIES.each do |policy|
      assert call_policy(policy, authorization_context: principal), "#{policy} denied an owned account"
    end
  end

  test "denies an account that another tenant owns" do
    POLICIES.each do |policy|
      refute call_policy(policy, actor_id: "201", authorization_context: principal), "#{policy} allowed another tenant's account"
    end
  end

  test "denies another actor type with an ID that the tenant owns" do
    POLICIES.each do |policy|
      refute call_policy(policy, actor_type: "ShoppingCart", authorization_context: principal), "#{policy} allowed another actor type"
    end
  end

  test "denies an operation that the principal was not given" do
    POLICIES.each do |policy|
      refute call_policy(policy, operation: "apply", authorization_context: principal), "#{policy} allowed an operation it was not given"
    end
  end

  test "denies a missing context and a bare string context" do
    POLICIES.product([ nil, "close_statement_job", "101" ]).each do |policy, context|
      refute call_policy(policy, authorization_context: context), "#{policy} allowed the context #{context.inspect}"
    end
  end

  test "every documented grant that allows all calls says demo only and when to replace it" do
    labeled = GUIDES.flat_map do |guide|
      text = File.read(File.join(ROOT, guide))
      text.scan(/^```ruby\n(.*?)^```\n\n(.*?)(?:\n\n|\z)/m).filter_map do |code, paragraph|
        next unless code.include?(ALLOW_ALL)

        prose = paragraph.squish
        assert_match(/\ADemo only\./, prose, "#{guide} does not label an allow-all grant as demo only")
        assert_includes prose, REPLACE_SENTENCE, "#{guide} does not say when to replace an allow-all grant"
        guide
      end
    end

    assert_equal [ "README.md", "docs/agents.md", "examples/quickstart/README.md" ], labeled.sort
  end

  private

  # @rbs () -> untyped
  def principal
    ::ServicePrincipal.new(
      tenant: Tenant.new(accounts: Accounts.new(ids: [ "101", "102" ])),
      operations: [ "close_statement" ]
    )
  end

  # @rbs (Symbol, **untyped) -> bool
  def call_policy(policy, **overrides)
    SolidObjects.configuration.public_send(policy).call(**OWNED_CALL.merge(overrides))
  end
end
