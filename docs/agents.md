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
- SQLite 3.35 or newer, PostgreSQL 14 or newer, or MySQL 8.0.16 or newer with
  InnoDB. MySQL 8.0.0 through 8.0.15 parse CHECK constraints without enforcing
  them. Aurora MySQL 3 reports a MySQL 8.0-compatible version and enforces
  those constraints.
- No Redis and no separate actor service.

To select the database for processes on one host or on more than one host,
read [Choose a database layout](operations.md#choose-a-database-layout).

## 4. Install

From an empty directory, create the application first:

```bash
rails new ticket_demo
cd ticket_demo
```

If the Rails application already exists, skip those two commands and start at
`bundle add solid_objects`.

`rails new` uses SQLite by default. If `bin/rails --version` prints a version
older than 8.1.4, read
[Installing and upgrading](operations.md#installing-and-upgrading) before you
continue.

```bash
bundle add solid_objects
bin/rails generate solid_objects:install
bin/rails db:migrate
bin/rails generate solid_objects:ticket_demo
bin/rails solid_objects:ticket_demo
```

The `solid_objects:ticket_demo` generator is in solid_objects 1.2.2 and later.
If `bin/rails generate solid_objects:ticket_demo` prints `Could not find
generator`, the installed gem is older than 1.2.2. Skip the two demo commands,
and do steps 5 and 6 by hand.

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

When a policy denies a call in a controller, [answer 403](authorization.md#answer-a-denied-call-in-a-controller).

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

### Send a message to another actor

Use `send_to` in actor code to send a message to another actor. This
`PurchaseOrder` actor sends `reserve` to one `StockItem` actor for each item.
Put each class in its own file in `app/actors/`:

```ruby
class PurchaseOrder < SolidObjects::Actor
  attribute :items, default: -> { {} }

  def place(items:)
    items.each do |sku, quantity|
      reject(:invalid_quantity, "Order at least one #{sku}") unless quantity.positive?

      send_to(StockItem.ref(sku)).reserve(order_id: actor_id, quantity:)
    end
    self.items = items
  end
end
```

```ruby
class StockItem < SolidObjects::Actor
  attribute :reservations, default: -> { {} }

  def reserve(order_id:, quantity:)
    self.reservations = reservations.merge(order_id => quantity)
  end

  query :reserved do
    reservations.values.sum
  end
end
```

- `send_to(StockItem.ref(sku)).reserve(...)` stages the delivery and returns
  `nil`. The order does not wait for the stock item.
- The source turn commits the staged message with its state. Then the runtime
  process from [step 7](#7-run-the-runtime-process) delivers the message.
- If the source turn rolls back, the staged message is not sent. Here, `reject`
  for a later item rolls back the turn, so no `StockItem` gets a reservation.
- There are no transactions across actor identities. See
  [step 11](#11-guarantees-to-state-correctly). The stock item commits its own
  turn. `reserve` stores one entry for each `order_id`, so it can run again.

[Architecture](architecture.md#effects-and-actor-to-actor-delivery) describes
the outbox that holds the staged message.

### Avoid these mistakes

| Mistake | Correct form |
| --- | --- |
| `schedule(at: deadline)` with no operation after it | `schedule(at: deadline, key: buyer).expire(buyer:)`. A `schedule` call with no operation after it fails the turn with `SolidObjects::ScheduleWithoutOperation` |
| `Other.ref(id).operation(...)` or `Other.ref(id).sync.operation(...)` inside an actor | `send_to(Other.ref(id)).operation(...)`. A synchronous call to another actor from actor code fails the turn with `SolidObjects::ActorCallCycle` |
| `reject "room full"` | `reject(:room_full, "The room is full")` |
| `id` inside an actor | `actor_id`. An actor has no `id` method |
| A guessed cancel method, such as `cancel_reminder` | `unschedule(:expire, key: buyer)`. `unschedule_all(:expire)` cancels every key of one operation |
| `register_effect(:name) { \|context, arguments\| ... }` | `register_effect(:name) { \|arguments, context\| ... }`. The arguments come first |

[Reminders](reminders.md) and the [architecture guide](architecture.md) give
the full actor API.

## 7. Run the runtime process

A direct call, such as `TicketSale.ref("event-42").hold(buyer: "ada")`, runs in
the caller. It needs no worker. These features need the runtime process:

- Reminders from `schedule`.
- `async` calls.
- Effects from `emit` and their callbacks.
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
   example that only one hold succeeded. Use this base class:

   ```ruby
   require "solid_objects/test_helper"

   class SolidObjectsTestCase < ActiveSupport::TestCase
     include SolidObjects::TestHelper
   end
   ```

   Rails transactional tests keep the connection in an outer transaction, and
   a synchronous actor call in that transaction raises
   `SolidObjects::SyncInsideTransaction`.
3. Use `run_due_reminders(now:)` and `drain_solid_objects` to test delayed
   work without sleeps. The `hold` from step 6 schedules `expire` 10 minutes
   later. After a hold, these two lines run that reminder and release the
   ticket:

   ```ruby
   assert_equal 1, run_due_reminders(now: 11.minutes.from_now)
   assert_equal 1, drain_solid_objects(roles: [ :actors ])
   ```

   Rails time travel does not move the database clock that reminder claims
   use, so pass an explicit test instant to `run_due_reminders(now:)`.
4. Start `bundle exec solid_objects start`, schedule a short reminder, and stop
   the process. Start it again after the deadline and confirm that the reminder
   ran.
5. Confirm that each effect handler deduplicates with `context.id`.
6. Confirm that production policies do not grant access to every caller.

[Host application tests](development.md#host-application-tests) describes the
test helper.

The Solid Objects repository has three runnable proofs. Run them in a clone of
that repository, not in your application:

- `bundle exec rake quickstart` installs the built gem into a new Rails
  application. It proves that concurrent holds on one event leave exactly one
  buyer with the only ticket, that the durable state in SQL agrees, and that a
  reminder that is due while the runtime is stopped runs after a restart. See
  [What the check proves](../examples/quickstart/README.md#what-the-check-proves).
- `bundle exec rake at_least_once` crashes an effect worker after the sink
  write. It shows that the effect runs again with the same `context.id`, and
  that a guard on `context.id` absorbs the repeat. See
  [Handler idempotency](correctness.md#handler-idempotency).
- `bundle exec rake fencing` runs on SQLite only. It shows that a supervisor
  that pauses past its lease cannot commit late. See
  [Observe fencing with two supervisors on SQLite](correctness.md#observe-fencing-with-two-supervisors-on-sqlite).

## 10. Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| `SolidObjects::Unauthorized` | A policy denied the call. Write the policy, and pass `authorization_context:` |
| A reminder or `async` call does not run | The runtime process is not running. Start `bundle exec solid_objects start` |
| `SolidObjects::SyncInsideTransaction` | The call ran inside an open transaction. Call the actor outside the transaction. In tests, include `SolidObjects::TestHelper` |
| `SolidObjects::SyncTimeout` | The call did not finish in time. The message is still durable. Use its `message_reference` to wait for the result |
| `SolidObjects::IdempotencyConflict` | The actor already has a message with this `idempotency_key:`, but with a different operation, different arguments, or a different call form (`async` or `sync`). To retry, repeat the same operation, arguments, and call form on the same actor. For a distinct request, use a new `idempotency_key:`. Each actor has its own keys, so the same key on another actor adds a separate message and does not raise this error |
| `SolidObjects::ApplicationWriteForbidden` | A handler wrote a model directly. Use `commit_action` or `emit` |
| `SolidObjects::ActorCallCycle`, with the message "actors cannot synchronously wait for another actor" | Actor code called another actor synchronously, with a direct call or `sync`. Use `send_to(Other.ref(id)).operation(...)`, as step 6 shows |
| `SolidObjects::Rejected` | The actor called `reject`. This is a business result, not a retry |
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
