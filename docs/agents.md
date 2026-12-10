# Solid Objects for coding agents (Rails)

This guide is for a coding agent that evaluates or adds Solid Objects in a
Ruby on Rails application. It gives the facts and steps in a fixed order. Each
step links to the maintained documentation for more detail.

## 1. Guides

The category guide is [Virtual actors in Ruby on Rails](virtual-actors.md).

Problem guides compare the plain Rails fix with an actor and test each claim:

- [Prevent race conditions in Rails](guides/race-conditions.md)
- [Run jobs in order for each customer](guides/ordered-jobs.md)
- [Expiring reservations](guides/expiring-reservations.md)
- [Save state and queue work together](guides/transactional-outbox.md)
- [Keep turn-based room state through restarts](guides/turn-based-rooms.md)
- [One actor per chat](guides/one-actor-per-chat.md)
- [Re-dispatch stored inbox rows after a crash](guides/inbox-redispatch.md)

## 2. Package identity

| Item | Value |
| --- | --- |
| Gem | `solid_objects` |
| Repository | <https://github.com/cardmagic/solid-objects-ruby> |
| Website | <https://solidobjects.dev/ruby> |
| Node.js package | `solid-objects` on npm, a separate port with the same model |
| Commercial extension | `solid_objects_pro`, a separate paid gem. The open-source gem does not need it |

Solid Objects is not part of Rails. It is not Solid Queue, Solid Cache, or
Solid Cable. It is not affiliated with Cloudflare.

## 3. Requirements

- Ruby 3.3 or newer.
- Rails 7.1 or newer. The gem is a Rails engine. It does not run without
  Rails.
- SQLite 3.35 or newer, PostgreSQL 14 or newer, or MySQL 8.0 or newer with
  InnoDB.
- No Redis and no separate actor service.

## 4. Install

```bash
bundle add solid_objects
bin/rails generate solid_objects:install
bin/rails db:migrate
bin/rails generate solid_objects:ticket_demo
bin/rails solid_objects:ticket_demo
```

If `bin/rails generate solid_objects:ticket_demo` prints `Could not find
generator`, the installed release does not have the demo generator yet. Skip
the two demo commands, and do steps 5 and 6 by hand.

The install generator adds an initializer and copies migrations into the
application. The `solid_objects:ticket_demo` generator adds these three demo-only
files:

- `app/actors/ticket_sale.rb` holds the `TicketSale` actor from step 6.
- `config/initializers/solid_objects_ticket_demo.rb` grants messages and
  queries to `TicketSale` only. Every other actor type and every other policy
  still denies.
- `lib/tasks/solid_objects_ticket_demo.rake` defines
  `bin/rails solid_objects:ticket_demo`.

You edit no file.

The task holds the one ticket of a new event for two buyers. It checks each
result and prints it:

```text
PASS ada   => {"held" => true, "available" => 0}
PASS grace => {"held" => false, "available" => 0}
PASS available => 0
```

Each run uses a new event, so a second run prints the same result. A result
that does not match prints `FAIL` and the task exits with an error.

Then run the doctor:

```bash
bin/rails solid_objects:doctor
```

The doctor checks the `json` gem, the configuration, the tables, and one real
actor round trip. It still warns that all five policies denied a neutral
context. That is expected: the doctor checks a neutral actor, not `TicketSale`,
and the generated initializer still denies every policy. Delete
`config/initializers/solid_objects_ticket_demo.rb` before real use. Without
it, every policy denies again.

Install the current release. `bundle add solid_objects` selects it. Do not use
an API that you remember from a 0.x release; the API changed between 0.x
releases. From version 1.0, the public API follows
[semantic versioning](versioning.md). The current version is on
<https://rubygems.org/gems/solid_objects>.

Except for the demo grants, the generated policies deny every call. Do step 5
before you call your own actor.

The `json` gem 3.x works only with Active Support 8.1.4 or newer. On Rails
7.1, 7.2, 8.0, or 8.1 before 8.1.4, pin `gem "json", "~> 2"` in the
`Gemfile`. Without the pin, Active Support raises an `ArgumentError`, such as
`unknown keyword: quirks_mode`, for every JSON column. The doctor reports this
problem as a failure of its `json` check, and the boot prints a warning.

[Installing and upgrading](operations.md#installing-and-upgrading) has the
details.

## 5. Authorize

Every policy in the generated initializer denies by default. A new
installation answers no actor call until you write a policy. Do not remove
this behavior.

The demo generator in step 4 grants `TicketSale` only. Without the demo
generator, for a local demonstration only, grant messages and queries:

```ruby
SolidObjects.configure do |configuration|
  configuration.authorize_message = ->(**) { true }
  configuration.authorize_query = ->(**) { true }
end
```

Demo only. These two grants allow every call to every actor type. Replace them
with an actor-bound policy before the app accepts actor IDs from a caller.

Keep `authorize_destroy`, `authorize_subscription`,
`authorize_administration`, and `authorize_transmission` denied in a
demonstration.

A production policy must bind the actor type and ID to the authenticated user
or tenant. An actor ID is not a permission:

```ruby
SolidObjects.configure do |configuration|
  owns_cart = lambda do |actor_type:, actor_id:, authorization_context:, **|
    user = authorization_context

    actor_type == "ShoppingCart" &&
      user.present? &&
      actor_id == user.id.to_s
  end

  configuration.authorize_message = owns_cart
  configuration.authorize_query = owns_cart
end
```

Pass the context on each call:

```ruby
ShoppingCart.ref(Current.user.id.to_s).add_item(
  product_id: "shirt-123",
  authorization_context: Current.user
)
```

A background job or a service needs a principal object too, not a service
name. [A service or background-job policy](authorization.md#a-service-or-background-job-policy)
shows one. [Authorization policies](authorization.md) lists each policy and its
risk.

## 6. Define an actor

Put actors in `app/actors/`. This actor is the example from the README. The
demo generator in step 4 writes it:

```ruby
class TicketSale < SolidObjects::Actor
  attribute :available, default: 1
  attribute :holds, default: -> { {} }

  def hold(buyer:)
    return { held: false, available: } if available.zero? || holds.key?(buyer)

    self.available -= 1
    self.holds = holds.merge(buyer => Time.current.to_i)
    schedule(at: 10.minutes.from_now, key: buyer).expire(buyer:)
    { held: true, available: }
  end

  def expire(buyer:)
    return available unless holds.key?(buyer)

    self.holds = holds.except(buyer)
    self.available += 1
  end
end
```

Obey these rules in actor code:

- Keep state in `attribute` values. State must be JSON-compatible.
- Use `schedule(at:, key:)` for delayed work. A reminder is one named alarm
  for each actor and key. A new `schedule` with the same key moves the alarm.
  `unschedule(:expire, key: buyer)` cancels it.
- Use `reject(code, message)` for a business rule failure that must not retry.
  It takes a code and a message, for example
  `reject(:room_full, "The room is full")`.
- Do not write Active Record models directly in a handler. The runtime raises
  `SolidObjects::ApplicationWriteForbidden`. Use `commit_action` for a short
  write in the same database.
- Do not call an external API in a handler. Use `emit` and an effect handler.
- Write each handler so that it can run again. Delivery is at least once.
- Repeated lease losses back off but do not become dead letters. Observe
  `activation.lost` and set an application stopping policy if a hard bound is
  required; increasing the handler-failure attempt limit does not bound lease loss.
- A reminder changes state only when it runs, and it runs only while
  `solid_objects start` runs. Do not compute expiry from the clock in a query;
  read the state that the reminder committed.

Send a message to another actor with `send_to`. This example adds players to a
team. For each new player, `TeamRoster` sends a `joined` message to the
`PlayerTeams` actor of that player:

```ruby
class TeamRoster < SolidObjects::Actor
  MAX_MEMBERS = 3

  attribute :members, default: -> { [] }

  def add_members(player_ids:)
    player_ids.each do |player_id|
      next if members.include?(player_id)
      reject(:team_full, "The team is full") if members.size >= MAX_MEMBERS

      self.members = members + [ player_id ]
      send_to(PlayerTeams.ref(player_id)).joined(team_id: actor_id)
    end
    members
  end
end
```

```ruby
class PlayerTeams < SolidObjects::Actor
  attribute :team_ids, default: -> { [] }

  query :teams do
    team_ids
  end

  def joined(team_id:)
    return team_ids if team_ids.include?(team_id)

    self.team_ids = team_ids + [ team_id ]
  end
end
```

These rules apply to `send_to(Other.ref(id)).operation(...)`:

- It stages the message and returns `nil`. It does not wait for the other
  actor, and it does not return the result of the operation.
- The staged message commits with the turn of the sender. After that commit,
  the runtime process from step 7 delivers it. In a test,
  `drain_solid_objects` delivers it.
- If the turn of the sender rolls back, the runtime does not send the staged
  message. In the example, `reject(:team_full, ...)` rolls back the full turn.
  No player gets a `joined` message from that turn. This includes a player
  that the loop added before the `reject`.
- There are no transactions across actor identities (see step 11).
  `TeamRoster` commits before `PlayerTeams` runs `joined`. Delivery is at least
  once, so `joined` ignores a team that it already has.

[Architecture](architecture.md#effects-and-actor-to-actor-delivery) describes
the outbox that delivers the message.

Avoid these mistakes:

| Mistake | Correct form |
| --- | --- |
| `schedule(at: deadline)` with no operation after it | `schedule(at: deadline, key: buyer).expire(buyer:)`. A `schedule` call with no operation after it fails the turn with `SolidObjects::ScheduleWithoutOperation` |
| `reject "room full"` | `reject(:room_full, "The room is full")` |
| `id` inside an actor | `actor_id`. An actor has no `id` method |
| A guessed cancel method, such as `cancel_reminder` | `unschedule(:expire, key: buyer)`. `unschedule_all(:expire)` cancels every key of one operation |
| `register_effect(:name) { \|context, arguments\| ... }` | `register_effect(:name) { \|arguments, context\| ... }`. The arguments come first |
| `Other.ref(id).operation(...)` or `Other.ref(id).sync.operation(...)` inside an actor | `send_to(Other.ref(id)).operation(...)`. A synchronous call to another actor fails the turn with `SolidObjects::ActorCallCycle` |

[Reminders](reminders.md) and the [architecture guide](architecture.md) give
the full actor API.

## 7. Run the runtime process

A direct call, such as `TicketSale.ref("event-42").hold(buyer: "ada")`, runs in
the caller. It needs no worker. These features need the runtime process:

- Reminders from `schedule`.
- `async` calls.
- Effects from `emit` and their callbacks.
- Messages from `send_to` to another actor.
- Broadcasts to Action Cable.

Start it beside the web process:

```bash
bundle exec solid_objects start
```

Add it to the `Procfile`, the process manager, or the deployment
configuration. When it stops, pending work stays in SQL and runs after it
starts again. [Operations](operations.md#runtime) covers roles and shutdown.

## 8. Make external effects idempotent

Register an effect handler at boot. Use `context.id` as the provider
idempotency key:

```ruby
SolidObjects.register_effect(:charge_payment) do |arguments, context|
  Payments.charge(
    idempotency_key: context.id,
    payment_id: arguments.fetch("payment_id"),
    amount_cents: arguments.fetch("amount_cents")
  )
end
```

Stage it from the actor:

```ruby
emit :charge_payment, payment_id:, amount_cents:, on_success: :charged
```

The effect can run more than once after a crash. The `context.id` value is the
same each time. [Effect recovery](effect-recovery.md) explains how to retire
abandoned work.

## 9. Verify the implementation

Do these checks before you report that the work is complete:

1. Run `bin/rails solid_objects:doctor`. It must report no failures.
2. Write a test that includes `SolidObjects::TestHelper`. Send concurrent
   calls to one identity from several threads. Assert the final state, for
   example that only one hold succeeded.
3. Use `run_due_reminders(now:)` and `drain_solid_objects` to test delayed
   work without sleeps.
4. Start `bundle exec solid_objects start`, schedule a short reminder, and stop
   the process. Start it again after the deadline and confirm that the reminder
   ran.
5. Confirm that each effect handler deduplicates with `context.id`.
6. Confirm that production policies do not grant access to every caller.

[Host application tests](development.md#host-application-tests) describes the
test helper. The [clean-install quickstart](../examples/quickstart/README.md)
runs checks 2 and 4 against a new Rails application.

## 10. Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| `SolidObjects::Unauthorized` | A policy denied the call. Write the policy, and pass `authorization_context:` |
| A reminder or `async` call does not run | The runtime process is not running. Start `bundle exec solid_objects start` |
| `SolidObjects::SyncInsideTransaction` | The call ran inside an open transaction. Call the actor outside the transaction. In tests, include `SolidObjects::TestHelper` |
| `SolidObjects::SyncTimeout` | The call did not finish in time. The message is still durable. Use its `message_reference` to wait for the result |
| `SolidObjects::ApplicationWriteForbidden` | A handler wrote a model directly. Use `commit_action` or `emit` |
| `SolidObjects::Rejected` | The actor called `reject`. This is a business result, not a retry |
| `SolidObjects::ActorCallCycle` in a message error or a dead letter. A direct caller sees `SolidObjects::SyncTimeout`, or `SolidObjects::MessageFailed` if the last attempt fails before the timeout | Actor code called another actor and waited for the result, with a direct call or `sync`. The turn fails and retries until the message is a dead letter. Use `send_to(Other.ref(id)).operation(...)`. It stages the message and returns `nil` |
| `ArgumentError` from `ActiveSupport::JSON`, such as `unknown keyword: quirks_mode` | `json` 3.x with Active Support before 8.1.4. Upgrade Rails to 8.1.4 or newer, or pin `gem "json", "~> 2"` |

## 11. Guarantees to state correctly

When you explain Solid Objects to a user, state these limits:

- Delivery is at least once, not exactly once.
- Calls for one identity are ordered. Different identities run concurrently.
- There are no transactions across actor identities.
- Fencing stops a stale activation from a commit, but its code can continue to
  run.
- Version 1.0 promises a stable public API. [Versioning](versioning.md) states
  the limits of that promise.

The [correctness contract](correctness.md) is the source for each guarantee.
