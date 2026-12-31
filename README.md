# Solid Objects for Rails

[![CI](https://github.com/cardmagic/solid-objects-ruby/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/cardmagic/solid-objects-ruby/actions/workflows/ci.yml)
[![Gem version](https://img.shields.io/gem/v/solid_objects)](https://rubygems.org/gems/solid_objects)
[![Gem downloads](https://img.shields.io/gem/dt/solid_objects)](https://rubygems.org/gems/solid_objects)
[![License: MIT](https://img.shields.io/github/license/cardmagic/solid-objects-ruby)](https://github.com/cardmagic/solid-objects-ruby/blob/main/MIT-LICENSE)
[![OpenSSF Scorecard](https://api.securityscorecards.dev/projects/github.com/cardmagic/solid-objects-ruby/badge)](https://scorecard.dev/viewer/?uri=github.com/cardmagic/solid-objects-ruby)

**Open Source Durable Objects in your Rails app.**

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

Solid Objects is a SQL-backed virtual actor library for Ruby on Rails, with
durable state, ordered operations, and automatic activation. Each actor has a
stable identity, and its state lives in the SQL database that your app already
uses. [Virtual actors in Ruby on Rails](docs/virtual-actors.md) explains the
model.

**Correctness evidence.** Delivery is at least once, not exactly once. See the
[race-condition guide](docs/guides/race-conditions.md), the
[concurrent-process and restart-recovery checks](examples/quickstart/README.md#what-the-check-proves),
and the [SQLite fencing check](docs/correctness.md#observe-fencing-with-two-supervisors-on-sqlite).
External effects still require idempotency.

**Status.** Version 1.0: the public API follows semantic versioning and does
not break before 2.0. [Versioning](docs/versioning.md) gives the limits of the
promise.

**Production use.** One first-party application with more than 100,000 users
runs it in production. That is a count of users, not a measure of load. The
[benchmarks](docs/benchmarks.md) are development measurements.

**It is not** Solid Queue, SolidJS, or the `service_actor` gem, and it is not
affiliated with Rails or Cloudflare.

## Contents

- [Installation](#installation)
- [An expiring ticket hold](#an-expiring-ticket-hold)
- [Why this exists](#why-this-exists)
- [Good uses](#good-uses)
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
bundle add solid_objects --version "1.2.2"
bin/rails generate solid_objects:install
bin/rails db:migrate
bin/rails generate solid_objects:ticket_demo
bin/rails solid_objects:ticket_demo
```

`rails new` uses SQLite by default. A new Rails application from a current
`rails` command resolves Rails 8.1.4 or newer, which works with the `json`
gem. An older `rails` command creates an application on that older Rails
version. If `bin/rails --version` prints a version older than 8.1.4, read
[Installing and upgrading](docs/operations.md#installing-and-upgrading)
before you continue.

The install generator writes `config/initializers/solid_objects.rb` and copies
the migrations. The migrations add the Solid Objects tables to the
application's existing database. All authorization policies in that
initializer deny by default.

The `solid_objects:ticket_demo` generator adds these three demo-only
files:

- `app/actors/ticket_sale.rb` holds the `TicketSale` actor shown below.
- `config/initializers/solid_objects_ticket_demo.rb` grants messages and
  queries to `TicketSale` only. Every other actor type and every other policy
  still denies.
- `lib/tasks/solid_objects_ticket_demo.rake` defines
  `bin/rails solid_objects:ticket_demo`.

You edit no file.

The task holds the one ticket of a new event for ada and then for grace. It
checks each result and prints it:

```text
PASS ada   => {"held" => true, "available" => 0}
PASS grace => {"held" => false, "available" => 0}
PASS available => 0
```

Each run uses a new event, so a second run prints the same result. A result
that does not match prints `FAIL` and the task exits with an error.

Run the doctor:

```bash
bin/rails solid_objects:doctor
```

The doctor still reports a warning:

```text
WARN authorization: all five policies denied a neutral context; review the generated initializer before use
```

That is expected. The doctor checks a neutral actor, not `TicketSale`, and
the generated initializer still denies every policy. Delete
`config/initializers/solid_objects_ticket_demo.rb` and every policy denies
again. Production policies must bind actor IDs and operations to the
authenticated user or tenant.

### Install the Claude Code plugin

This repository also ships a Claude Code plugin that bundles the
[solid-objects agent skill](skills/solid-objects/SKILL.md), so Claude Code can
follow the [guide for coding agents](docs/agents.md) while it works in your
application. Inside Claude Code, install the plugin from this repository:

```text
/plugin install solid-objects --marketplace cardmagic/solid-objects-ruby
```

The first install adds this repository as a marketplace. The plugin adds the
skill to Claude Code and changes no files in your application.

## An expiring ticket hold

The demo generator wrote this ordinary Ruby class to
`app/actors/ticket_sale.rb`. Without the demo generator, put it there
yourself:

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

Without the demo grants, the generated initializer denies the calls below. For
a local test, allow messages and queries in
`config/initializers/solid_objects.rb`:

```ruby
SolidObjects.configure do |configuration|
  configuration.authorize_message = ->(**) { true }
  configuration.authorize_query = ->(**) { true }
end
```

Demo only. These two grants allow every call to every actor type. Replace them
with an [actor-bound policy](docs/authorization.md) before the app accepts
actor IDs from a caller. Do not change the other generated policies.

A direct call needs no worker, but the reminder does. From the new
application, start the runtime:

```bash
bundle exec solid_objects start
```

In a second terminal, from the new application:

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
app. The console calls run one after the other, so ada always gets the ticket.
Until the reminder releases that hold, the same holds on the same database
return `{"held" => false, "available" => 0}` for both buyers. A synchronous
call returns the committed result as JSON data, so the keys are strings. The
same `TicketSale.ref(...).hold(...)` call works from a controller, a job, or
anywhere else in the Rails app.

The successful call stores the hold and its ten-minute reminder with the state
change. You do not have to wait for the reminder. To see it survive a restart,
stop the `bundle exec solid_objects start` process before the deadline and
restart it afterwards. The reminder is still in the Rails database and runs
when the process returns. After the reminder runs, `sale.available` is `1`.

## Why this exists

The handwritten Rails version usually starts with `with_lock`. Then it gains an
`expires_at` column, a cron job, an Active Job retry policy, and an Action Cable
broadcast that must agree with the write. A small invariant has spread across callbacks and scheduled cleanup.

This is complicated, hard to test, fragile and unnecessary.

Solid Objects keeps the identity, state, ordered calls, retries, reminders, and
staged consequences together inside the Rails application. It uses SQLite,
PostgreSQL, or MySQL. Redis and a separate actor service are not required.

## Good uses

- **Concurrency.** Separate processes hold tickets for one event at the same time. Calls on one actor run one at a time, so the holds never take more tickets than exist. Proof: the [race-conditions guide](docs/guides/race-conditions.md), step 9 of the clean-install quickstart check in [What the check proves](examples/quickstart/README.md#what-the-check-proves) (eight separate processes), which the CI `quickstart` job runs, and [`test/guides/race_conditions_test.rb`](test/guides/race_conditions_test.rb) (ten concurrent threads).
- **Restart recovery.** A reminder that is due while the runtime is stopped runs after the runtime starts again, and it releases the hold one time. Proof: steps 10 and 11 of the clean-install quickstart check in [What the check proves](examples/quickstart/README.md#what-the-check-proves). `bundle exec rake quickstart` runs that check, and the CI `quickstart` job runs it.
- **Fencing.** A supervisor paused past its lease resumes after a second supervisor completed its messages. Its late commit raises `SolidObjects::LostActivation`, and each message commits one time. Proof: [Observe fencing with two supervisors on SQLite](docs/correctness.md#observe-fencing-with-two-supervisors-on-sqlite), run with `bundle exec rake fencing`. SQLite only.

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
- [Keep turn-based room state through restarts](docs/guides/turn-based-rooms.md)
- [One actor per chat](docs/guides/one-actor-per-chat.md)
- [Re-dispatch stored inbox rows after a crash](docs/guides/inbox-redispatch.md)

## Read more

- [Five-minute Rails guide](https://solidobjects.dev/5min/rails)
- [Virtual actors in Ruby on Rails](docs/virtual-actors.md)
- [Guide for coding agents](docs/agents.md)
- [Comparisons with Solid Queue and GoodJob](docs/comparisons.md)
- [Operations and recovery](docs/operations.md)
- [Observability and diagnostics](docs/observability.md)
- [Reminders](docs/reminders.md)
- [Reactive ERB](docs/realtime.md)
- [Detailed architecture](docs/architecture.md)
- [Maintenance and continuity](docs/maintenance.md)
- [The transmit family](docs/transmission.md)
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
