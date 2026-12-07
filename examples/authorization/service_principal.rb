# rbs_inline: enabled

ServicePrincipal = Data.define(:tenant, :operations) do
  def may?(operation)
    operations.include?(operation)
  end

  def owns_account?(account_id)
    tenant.accounts.exists?(id: account_id)
  end
end
