# rbs_inline: enabled
# frozen_string_literal: true

require "database_test_helper"

class ServicePrincipalJobTest < ActiveSupport::TestCase
  ROOT = File.expand_path("../..", __dir__)
  JOB = "examples/authorization/close_statement_job.rb"

  class ApplicationJob
  end

  class LedgerAccount < SolidObjects::Actor
    actor_type "LedgerAccount"
    attribute :balance_cents, default: 0
    attribute :statement_balance_cents, default: nil

    # @rbs () -> Integer
    def close_statement
      self.statement_balance_cents = balance_cents
    end
  end

  Accounts = Data.define(:ids) do
    # @rbs (id: String) -> bool
    def exists?(id:) = ids.include?(id)
  end

  Tenant = Data.define(:accounts) do
    # @rbs (Integer) -> untyped
    def self.find(id)
      { 1 => new(accounts: Accounts.new(ids: [ "101" ])), 2 => new(accounts: Accounts.new(ids: [ "201" ])) }.fetch(id)
    end
  end

  load File.join(ROOT, "examples/authorization/service_principal.rb") unless defined?(::ServicePrincipal)
  module_eval(File.read(File.join(ROOT, JOB)), File.join(ROOT, JOB))

  setup do
    LedgerAccount.ensure_registered!
    load File.join(ROOT, "examples/authorization/solid_objects.rb")
  end

  test "the documented job closes the statement of an account that its tenant owns" do
    CloseStatementJob.new.perform(tenant_id: 1, account_id: "101")

    assert SolidObjects::Instance.exists?(actor_type: "LedgerAccount", actor_id: "101")
  end

  test "the documented job cannot close the statement of another tenant's account" do
    assert_raises(SolidObjects::Unauthorized) do
      CloseStatementJob.new.perform(tenant_id: 1, account_id: "201")
    end
    refute SolidObjects::Instance.exists?(actor_type: "LedgerAccount", actor_id: "201")
  end
end
