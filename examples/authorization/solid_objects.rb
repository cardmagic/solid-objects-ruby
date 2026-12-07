# rbs_inline: enabled

SolidObjects.configure do |configuration|
  service_policy = lambda do |actor_type:, actor_id:, operation:, authorization_context:, **|
    principal = authorization_context
    return false unless principal.is_a?(ServicePrincipal)
    return false unless actor_type == "LedgerAccount"

    principal.may?(operation) && principal.owns_account?(actor_id)
  end

  configuration.authorize_message = service_policy
  configuration.authorize_query = service_policy
end
