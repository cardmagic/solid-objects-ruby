# Authorization policies

Solid Objects treats actor identities as identifiers. They are not
capabilities. An actor ID, a message ID, or a signed stream token grants no
permission. All five policies deny by default, so a generated installation
answers nothing until the host application defines its trust boundary.

## Policy reference

| Policy | Gates | Caller context | Risk if opened globally |
| --- | --- | --- | --- |
| `authorize_message` | Direct actor methods, explicit `sync` messages, and public `async` enqueue | Value passed as `authorization_context:`; often a user, service principal, or trusted internal marker | Anyone reaching the call site can mutate any known actor identity |
| `authorize_query` | Attribute reads, declared queries, committed snapshots, scalar observable reads, initial component rendering, and every component refresh dependency | Explicit call context, the context passed to `solid_object`, or the request context resolved for a component refresh | Actor state or personalized projections can leak across users or tenants |
| `authorize_destroy` | `reference.destroy` | Value passed as `authorization_context:` | Complete actor state, mailbox, reminders, and pending outboxes can be deleted |
| `authorize_subscription` | Action Cable subscription to one actor stream | The `ActionCable::Connection` object | Clients can receive future observable updates for other actors |
| `authorize_administration` | Engine administration controllers, every `SolidObjects::Web` page, process inspection/cleanup/pruning, message pruning, dead-letter inspection/retry, and actor diagnostics and observers | Rails controller, a `SolidObjects::Web` request that answers `request`/`session`/`env`, or `{ source: "cli" }` | Operational metadata, arguments, errors, deletion, and retries become exposed or mutable |

Every `MessageReference#status`, `#result`, `#outcome`, and `#wait` call
reauthorizes the stored operation and arguments as a message or query. Supply
`authorization_context:` on each call, including after `find_by`; the reference
does not retain the original caller's context. Internal reminder, effect-callback, and
actor-to-actor deliveries come from
already committed runtime rows and do not re-enter the public client policy.

Actor diagnostics and actor observers call `authorize_administration` with the
resource `actor_diagnostics` and the resource ID `[actor_type, actor_id].to_json`.
`diagnostics` uses the action `:inspect`. `observe` and `on` use the action
`:observe`. The check runs before any queue read or observer registration.

## Realtime authorization contexts

Reactive components cross three Rails execution contexts and authorize at all
three boundaries:

1. `solid_object(..., authorization_context:)` uses the explicit Action View
   render context for initial scalar and component reads.
2. `ActorChannel` passes its authenticated `ActionCable::Connection` to
   `authorize_subscription`.
3. `ComponentsController` resolves a fresh context for the cookie-bearing HTTP
   request and calls `authorize_query` for the component name and every
   dependency.

Configure the refresh resolver when the query policy expects a user or service
principal rather than the engine controller:

```ruby
SolidObjects.configure do |configuration|
  configuration.component_authorization_context = lambda do |controller:|
    Current.user
  end
end
```

Authentication middleware must populate `Current.user` for the refresh
request. Do not copy an Action View object or Cable connection into the signed
token. Those objects are request-specific and the token provides integrity,
not authorization.

Component partials receive the resolved value as the
`authorization_context` local, allowing two authorized viewers to render
different projections. Responses use `Cache-Control: private, no-store`.
Durable outbox rows and shared Cable messages never contain component HTML.
The stream token also signs explicitly value-broadcast scalar observable
targets rendered into that specific scope. Default component dependencies send
invalidation metadata but not their state value to the browser.

Keyed components sign their `component_key` and declared JSON-compatible
locals into the component token. Initial rendering and every refresh pass those
values to `authorize_query` as `arguments`; unkeyed components without locals
retain an empty arguments hash. This lets a policy authorize a projection such
as one seat or player:

```ruby
configuration.authorize_query = lambda do |actor_type:, actor_id:, operation:, arguments:, authorization_context:|
  user = authorization_context
  player_id = arguments["player_id"]

  actor_type == "PlaymatRoom" &&
    user.present? &&
    user.can_view_room?(actor_id) &&
    (player_id.nil? || user.can_view_player?(player_id))
end
```

The values are signed but not encrypted. They are present in server-rendered
HTML and the Cable subscription identifier, so they must not contain secrets
or sensitive state. A valid signature proves that the server issued the
registration; it does not prove the current user may still read it. Always
reauthorize against the current request context.

## A tenant-aware policy

Pass the authenticated user as the call context:

```ruby
cart = ShoppingCart.ref(Current.user.id)
cart.add_item(
  product_id: "shirt-123",
  authorization_context: Current.user
)
```

Authorize only the matching user and actor type:

```ruby
SolidObjects.configure do |configuration|
  owns_actor = lambda do |actor_type:, actor_id:, authorization_context:, **|
    user = authorization_context

    actor_type == "ShoppingCart" &&
      user.present? &&
      actor_id == user.id.to_s
  end

  configuration.authorize_message = owns_actor
  configuration.authorize_query = owns_actor
  configuration.authorize_destroy = owns_actor

  configuration.authorize_subscription = lambda do |actor_type:, actor_id:, authorization_context:|
    connection = authorization_context

    actor_type == "ShoppingCart" &&
      connection.current_user.present? &&
      actor_id == connection.current_user.id.to_s
  end

  configuration.authorize_administration = lambda do |authorization_context:, **|
    context = authorization_context
    user = context.respond_to?(:current_user) ? context.current_user : nil

    user&.administrator?
  end
end
```

The policy receives normalized actor type and ID strings, operation and
arguments where relevant, and the context supplied by the caller. Avoid
authorizing from arguments alone; bind the actor identity to the authenticated
principal and tenant.

## Answer a denied call in a controller

When a policy denies a call, the call raises `SolidObjects::Unauthorized`. The
gem does not rescue this error in the host application. Without a rescue,
Rails answers 500. Add a `rescue_from` to `ApplicationController` and answer
403:

```ruby
class ApplicationController < ActionController::Base
  protect_from_forgery with: :exception

  rescue_from SolidObjects::Unauthorized do
    head :forbidden
  end
end
```

The component refresh and transmission endpoints of the engine also answer a
denied call with 403. For example, a component refresh that `authorize_query`
denies gets 403.

The example application in `examples/application/` has this controller. Its
`ChatRoomsController` takes the room ID from `params[:id]`. When the signed-in
user names a room that the policy denies, the request answers 403, and the
room does not change. Its `CartController` takes the cart ID from the
signed-in user, so a request cannot name the cart of a different user.

## A service or background-job policy

A background job or a service is also a caller. Give it a principal object that
the server makes from a trusted record. Do not pass a service name or another
bare string as the context. The caller chooses the actor ID. A policy that
decides on a service name or on the actor type alone lets that caller act on
every actor whose ID it knows.

This example uses `LedgerAccount` from the
[ordered jobs guide](guides/ordered-jobs.md). A job closes the statement of one
account. The principal knows its tenant and the operations that it may send.
Put this class in `app/models/service_principal.rb`:

```ruby
ServicePrincipal = Data.define(:tenant, :operations) do
  def may?(operation)
    operations.include?(operation)
  end

  def owns_account?(account_id)
    tenant.accounts.exists?(id: account_id)
  end
end
```

`Tenant` and its `accounts` association are examples of your application.

The policy checks the context class, the actor type, the operation, and the
tenant that owns the actor ID:

```ruby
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
```

The job makes the principal from the tenant and passes it with
`sync(authorization_context:)`:

```ruby
class CloseStatementJob < ApplicationJob
  def perform(tenant_id:, account_id:)
    principal = ServicePrincipal.new(
      tenant: Tenant.find(tenant_id),
      operations: [ "close_statement" ]
    )

    LedgerAccount.ref(account_id).sync(authorization_context: principal).close_statement
  end
end
```

Enqueue the job with the tenant of the signed-in user. Only server code sets
`tenant_id`. The account ID can come from the request, because the policy
checks it against the tenant:

```ruby
CloseStatementJob.perform_later(
  tenant_id: Current.user.tenant_id,
  account_id: params[:account_id]
)
```

A principal cannot act on an account that it does not own. When a different
tenant owns the account, the policy denies the call, and the call raises
`SolidObjects::Unauthorized`:

```ruby
principal = ServicePrincipal.new(tenant: Tenant.find(1), operations: [ "close_statement" ])
other_account_id = Tenant.find(2).accounts.first.id.to_s

LedgerAccount.ref(other_account_id).sync(authorization_context: principal).close_statement
# raises SolidObjects::Unauthorized
```

The policy also denies a `nil` context, a string context such as
`"close_statement_job"`, a different actor type, and an operation that the
principal did not get.

This policy replaces the generated `authorize_message` and `authorize_query`,
so it denies every user. When users call actors too, write one policy that
sends a `ServicePrincipal` context to `service_policy` and every other context
to the user policy.

## Server-side-only pilots

Allowing `authorize_message` and `authorize_query` unconditionally can be a
reasonable short-lived pilot only when every call site is trusted server code,
actor IDs cannot come from an unauthorized request, and the feature is not
exposed through Action Cable or administration routes.

Keep `authorize_destroy`, `authorize_subscription`, and
`authorize_administration` denied until each feature has an explicit policy.
Replace unconditional policies before exposing actor IDs to controllers, API
clients, MCP tools, jobs carrying user input, or browser subscriptions.

For commands executed only on hosts where shell access is already the
authenticated administration boundary, the generated initializer shows an
optional CLI-scoped policy:

```ruby
configuration.authorize_administration = lambda do |authorization_context:, **|
  authorization_context.is_a?(Hash) &&
    authorization_context[:source] == "cli"
end
```

That policy also denies every `SolidObjects::Web` page, which is the correct
result for a host whose only administration boundary is shell access. A policy
that opens the dashboard should separate reading from writing, because
`action` distinguishes them: `index` and `show` read, while `pause`, `resume`,
and `retry` change the runtime. The [dashboard guide](dashboard.md) lists the
action and resource of every page.

Run `bin/rails solid_objects:doctor` after configuration. Its neutral policy
probe is deliberately conservative: a context-aware policy may correctly warn
because it denies a `nil` context.
