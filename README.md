# Solid Objects for Rails

[![CI](https://github.com/cardmagic/solid-objects-ruby/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/cardmagic/solid-objects-ruby/actions/workflows/ci.yml)
[![gem](https://img.shields.io/gem/v/solid_objects)](https://rubygems.org/gems/solid_objects)

**Open Source Durable Objects in your Rails app.**

Solid Objects is a SQL-backed virtual actor library for Ruby on Rails, with
durable state, ordered operations, and automatic activation. Each actor has a
stable identity, and its state lives in the SQL database that your app already
uses. [Virtual actors in Ruby on Rails](docs/virtual-actors.md) explains the
model and when to use it.

**Status.** Version 1.0: the public API follows semantic versioning and does
not break before 2.0. [Versioning](docs/versioning.md) gives the limits of the
promise.

**Production use.** One first-party application with more than 100,000 users
runs it in production. That is a count of users, not a measure of load. The
[benchmarks](docs/benchmarks.md) are development measurements.

**It is not** Solid Queue, SolidJS, or the `service_actor` gem, and it is not
affiliated with Rails or Cloudflare.

In a shopping cart, paying twice at the same time is a big problem. The payment provider might time out, and your Rails site could be restarting before recovery finishes.

To deal with this safely, you often need logic scattered between 7-10 files like database row locks, Redis locks, delayed jobs, retries, and cleanup code to keep that process straight. They are not all large, but they must agree about the same payment state and failure rules. That coordination is the difficult part.

With Solid Objects, one actor in one file owns each shopping cart's full state and recovery work. Method calls on that object run one at a time, state lives in your existing SQL database, and scheduled recovery resume after restarts.

Solid Object Rails Actors elegantly fit anything where one identifiable thing must remember state, handle competing requests in order, or wake up later:

- Ticket holds and reservations
- Multiplayer games and shared rooms
- Shopping carts and checkout recovery
- Low-rate quotas and account limits
- Session expiration
- Job leases and workflows
- Connected devices
- Collaborative documents

And so much more.


## Contents

- [Installation](#installation)
- [An expiring ticket hold](#an-expiring-ticket-hold)
- [Why this exists](#why-this-exists)
- [Good uses](#good-uses)
- [When a transaction is better](#when-a-transaction-is-better)
- [Guarantees and boundaries](#guarantees-and-boundaries)
- [Guides](#guides)
- [Read more](#read-more)
- [Status and license](#status-and-license)

## Installation

Solid Objects requires Ruby 3.3 or newer and Rails 7.1 or newer. This
walkthrough also needs SQLite 3.35 or newer and the `rails` command. Coding
agents should follow the [agent guide](docs/agents.md), which gives each step
in order.

From an empty directory:

```bash
rails new ticket_demo
cd ticket_demo
bundle add solid_objects --version "1.2.0"
bin/rails generate solid_objects:install
bin/rails db:migrate
bin/rails solid_objects:doctor
```

`rails new` uses SQLite by default. The `rails` command makes an application
for its own Rails version. With a current `rails` command, a new Rails
application resolves Rails 8.1.4 or newer, which works with the `json` gem. If
`bin/rails --version` shows a version older than 8.1.4, or the doctor prints
`FAIL json`, read
[Installing and upgrading](docs/operations.md#installing-and-upgrading)
before you continue.

The generator writes `config/initializers/solid_objects.rb` and copies the
migrations, which add the Solid Objects tables to the application's existing
database. All authorization policies deny by default. The doctor reports this
condition as a warning:

```text
WARN authorization: all five policies denied a neutral context; review the generated initializer before use
```

For the local example below, allow messages and queries in the generated
initializer:

```ruby
SolidObjects.configure do |configuration|
  configuration.authorize_message = ->(**) { true }
  configuration.authorize_query = ->(**) { true }
end
```

Do not change the other generated policies. Those two grants are for local
testing only. Production policies must bind actor IDs and operations to the
authenticated user or tenant.

## An expiring ticket hold

Put this ordinary Ruby class in `app/actors/ticket_sale.rb`:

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

A successful hold stores the hold and its ten-minute reminder with the state
change. The direct call needs no runtime process, but the reminder does. From
the new application, start the runtime:

```bash
bundle exec solid_objects start
```

In a second terminal, from the same application, open a console:

```bash
bin/rails console
```

```ruby
sale = TicketSale.ref("concert")
sale.hold(buyer: "ada")
# => {"held" => true, "available" => 0}
sale.hold(buyer: "grace")
# => {"held" => false, "available" => 0}
sale.available
# => 0
```

Those results are for the first run on a fresh database or a new `ticket_demo`
application. The console calls run one after the other, so ada always gets the
ticket. A second run of the same holds on the same database, before the
reminder runs, returns `{"held" => false, "available" => 0}` for both buyers.
A synchronous call returns the committed result as JSON data, so the keys are
strings. The same `TicketSale.ref(...).hold(...)` call also works from a
controller or a job.

If you stop the runtime before the ten minutes pass and start it again after
they pass, the reminder still runs. The reminder stays in the Rails database,
and the runtime runs it when the process starts again. After the reminder
runs, `sale.available` is `1`.

## Why this exists

The handwritten Rails version usually starts with `with_lock`. Then it gains an
`expires_at` column, a cron job, an Active Job retry policy, and an Action Cable
broadcast that must agree with the write. A small invariant has spread across callbacks and scheduled cleanup.

This is complicated, hard to test, fragile and unnecessary.

Solid Objects keeps the identity, state, ordered calls, retries, reminders, and
staged consequences together inside the Rails application. It uses SQLite,
PostgreSQL, or MySQL. Redis and a separate actor service are not required.

## Good uses

- Multiplayer rooms, chats, and collaborative sessions with ordered changes.
- Carts, reservations, and inventory holds with durable expiry.
- Account, device, assessment, and approval workflows that survive deploys.
- Reactive ERB views that must follow committed actor revisions.

Different identities can run concurrently. One actor ID for the whole application is a bottleneck.

## When a transaction is better

Often. If the entire invariant fits inside one request, use `with_lock`, a
database constraint, or a short transaction. A row lock is usually the clearest answer.

Use Solid Objects when work must happen later, survive a restart, or stay
ordered across several requests or jobs. A plain counter remains one line of
SQL and should be allowed to enjoy that.

## Guarantees and boundaries

- Calls are durably ordered per identity. Different identities may run concurrently.
- Delivery is **at least once**, not exactly once. A handler can begin again after a crash or lease loss.
- One successful turn commits actor state and staged reminders, messages, effects, commit actions, and broadcasts together.
- Fencing prevents stale Ruby code from committing, but it cannot stop that code from continuing to run.
- External effects can repeat and must deduplicate with the stable effect ID or another durable idempotency key.
- [Effect recovery](docs/effect-recovery.md) uses stable `emit` handles and `on_recovery` to retire abandoned work atomically with a durable actor callback.
- Actor handlers may read application records but cannot write them directly. Use `commit_action` for bounded same-database writes and `emit` for external I/O.
- `async`, reminders, effects, and broadcasts need `bundle exec solid_objects start`. Pending work remains in SQL while it is down.
- One hot identity is intentionally sequential. There are no transactions across actor identities.

Exactly once is not hiding in a more advanced configuration. Read the
[correctness contract](docs/correctness.md) before using important data.

## Guides

Each guide starts from a problem, shows the plain Rails fix first, and tests
every claim in [`test/guides/`](test/guides/):

- [Prevent race conditions in Rails](docs/guides/race-conditions.md)
- [Run jobs in order for each customer](docs/guides/ordered-jobs.md)
- [Expiring reservations](docs/guides/expiring-reservations.md)
- [Save state and queue work together](docs/guides/transactional-outbox.md)

## Read more

- [Five-minute Rails guide](https://solidobjects.dev/5min/rails)
- [Virtual actors in Ruby on Rails](docs/virtual-actors.md)
- [Guide for coding agents](docs/agents.md)
- [Choosing Solid Objects](docs/fit.md)
- [Comparisons with Solid Queue and GoodJob](docs/comparisons.md)
- [Operations and recovery](docs/operations.md)
- [Observability and diagnostics](docs/observability.md)
- [Reminders](docs/reminders.md)
- [Reactive ERB](docs/realtime.md)
- [Detailed architecture](docs/architecture.md)
- [Maintenance and continuity](docs/maintenance.md)
- [Detailed documentation](docs/)

The dashboard, benchmarks, migration cookbook, schema, and exhaustive API
explanations remain in `docs/`. The README stops here.

## Status and license

Version 1.0 promises a stable public API. Its correctness core is tested
against SQLite, PostgreSQL, and MySQL. [Versioning](docs/versioning.md) says
what a release can change.

Solid Objects is released under the [MIT License](MIT-LICENSE). It is an
independent project and is not affiliated with, sponsored by, or endorsed by
Cloudflare.
