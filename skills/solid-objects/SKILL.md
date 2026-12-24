---
name: solid-objects
description: SQL-backed virtual actor library for Ruby on Rails. Use when one identity needs durable state, ordered updates, delayed work that survives restarts, or an application row and an outside call that must not drift apart. Runs inside the app and its SQLite, PostgreSQL, or MySQL database. No separate service to operate.
---

# Solid Objects

Solid Objects adds virtual actors to a Rails application. Each actor has a
stable identity, durable JSON state, ordered per-identity mailboxes, fenced
activation, durable reminders, and transactional effects, all stored in the
application's own SQLite, PostgreSQL, or MySQL database. There is no separate
actor service to operate. The [agent guide](../../docs/agents.md) walks an
agent through installing, authorizing, defining, running, and verifying an
actor.

## When it fits

Use Solid Objects when one identifiable thing must remember state, handle
competing requests in order, or wake up later:

- Expiring ticket holds and reservations
- Multiplayer games and shared rooms
- Shopping carts and checkout recovery
- Low-rate quotas and account limits
- Session expiration
- Job leases and workflows
- Connected devices
- Collaborative documents

The [README](../../README.md) walks through an
[expiring ticket hold](../../README.md#an-expiring-ticket-hold).

## Requirements

- Ruby 3.3+
- Rails 7.1+
- SQLite, PostgreSQL, or MySQL

The `json` gem 3.x works only with Active Support 8.1.4 or newer. On Rails
7.1, 7.2, 8.0, or 8.1 before 8.1.4, pin `gem "json", "~> 2"`.

## Install

```bash
bundle add solid_objects
bin/rails generate solid_objects:install
bin/rails db:migrate
bin/rails solid_objects:doctor
```

The generator writes `config/initializers/solid_objects.rb` and copies the
migrations. Every generated authorization policy denies by default.

## Authorize

Production policies must bind the actor type and ID to the authenticated user
or tenant, and callers pass `authorization_context:`. See the
[authorization guide](../../docs/authorization.md).

## Join the application's own transaction

Actor handlers may read application records but cannot write them directly.
Use `commit_action` for a bounded same-database write. It runs inside the
turn's database transaction, so the actor state, staged effects, reminders,
and commit actions commit together. Register the action with
`SolidObjects.register_commit_action(:record_order)`. See
[make external effects idempotent](../../docs/agents.md#8-make-external-effects-idempotent)
and the [transactional outbox guide](../../docs/guides/transactional-outbox.md).

## Stage outside calls

Use `emit` for external I/O. Delivery is at least once, so effect handlers
registered with `SolidObjects.register_effect` must use `context.id` as the
idempotency key. [Effect recovery](../../docs/effect-recovery.md) retires
abandoned work with stable `emit` handles and `on_recovery`.

## Run the background process

`async` calls, reminders, effects, and broadcasts need the runtime process.
See [run the runtime process](../../docs/agents.md#7-run-the-runtime-process):

```bash
bundle exec solid_objects start
```

Direct synchronous calls do not need it. Pending work remains in SQL while
the process is down. See [Operations](../../docs/operations.md#runtime).

## Crash recovery and fencing

A supervisor paused past its lease resumes after a second supervisor
completed its messages. Its late commit raises `SolidObjects::LostActivation`
and each message commits one time:
[observe fencing with two supervisors on SQLite](../../docs/correctness.md#observe-fencing-with-two-supervisors-on-sqlite).
Messages that fail past their retry budget land in dead letters:
[dead letters, retry, and redrive](../../docs/operations.md#dead-letters-retry-and-redrive).

## Verify

Before reporting the work complete, follow
[verify the implementation](../../docs/agents.md#9-verify-the-implementation):

1. `bin/rails solid_objects:doctor` reports no failed check.
2. Concurrent calls to one identity leave the expected final state; see the
   [race-conditions guide](../../docs/guides/race-conditions.md).
3. A reminder survives a stopped `bundle exec solid_objects start` process
   and runs after it restarts.
4. Each effect handler deduplicates with `context.id`.
5. Production authorization policies bind the actor ID to the authenticated
   user or tenant.

## Limits

- Delivery is at least once, not exactly once. A handler can begin again
  after a crash or lease loss.
- Calls are durably ordered per identity. Different identities may run
  concurrently. One hot identity is intentionally sequential.
- There are no transactions across actor identities.
- Fencing prevents stale activations from committing, but it cannot stop
  their code from continuing to run.
- Ruby without Rails is unsupported. Solid Objects is a Rails engine.
- Version 1.0 promises a stable public API. [Versioning](../../docs/versioning.md)
  states the limits of that promise.