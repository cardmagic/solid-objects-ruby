# rbs_inline: enabled

class CloseStatementJob < ApplicationJob
  def perform(tenant_id:, account_id:)
    principal = ServicePrincipal.new(
      tenant: Tenant.find(tenant_id),
      operations: [ "close_statement" ]
    )

    LedgerAccount.ref(account_id).sync(authorization_context: principal).close_statement
  end
end
