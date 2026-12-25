# Correctness and delivery semantics

## Contract

Messages for one actor are durably enqueued and processed sequentially, at
least once, by at most one valid activation lease holder at a time. Different
actor identities may execute concurrently.

Exactly-once execution is not provided.

## Ordering

Enqueue locks the actor instance, allocates `next_message_sequence`, and inserts
the durable message and ready membership in one transaction. Unique indexes on
instance/sequence and actor identity/sequence enforce the final invariant.

The activation always claims the lowest live sequence for its actor. A
retryable failure returns that message to ready membership, so it blocks later
messages until success or dead-lettering.

## Ownership and fencing

Claiming an actor writes a process UUID, a unique activation token,
database-time expiration, and a monotonically increasing generation. The token
separates concurrent activations in one process; the generation fences every
older activation. Every successful or failed message finalization locks the
instance and checks:

- owner UUID matches;
- activation token matches;
- generation matches;
- expiration is still in the future according to database time; and
- claimed-message membership names the same owner and generation.

A stale worker can continue running Ruby code, but it cannot commit state,
completion, or outboxes.

### Observe fencing with two supervisors on SQLite

Run this recipe on a new clone. It needs SQLite only:

```bash
bundle install
bundle exec rake fencing
```

The result line ends with `0 failures, 0 errors, 0 skips`. The test
is `test/integration/two_supervisor_fencing_test.rb`, and the default
`bundle exec rake test` runs it too. It uses the Rails application in
`test/dummy` and a new SQLite file in a temporary directory. The test does
these steps:

1. `test/dummy/enqueue_fencing_counter.rb` installs the schema and enqueues
   three `increment` messages for one `FencingCounterActor` with `async`.
2. The first `bundle exec solid_objects start` process starts. Its
   `--environment` file, `test/dummy/fencing_supervisor.rb`, sends `SIGSTOP`
   to its own process when its first turn starts. The worker thread holds no
   transaction at that point. `SIGSTOP` stops every thread, so lease renewal
   and the process heartbeat stop too. A slow handler is not sufficient,
   because the renewal thread keeps the lease alive while the process runs.
3. The second `solid_objects start` process starts on the same file. When the
   first lease expires, the second process takes over the actor and completes
   all three messages.
4. The test sends `SIGCONT` to the first process. Its handler returns and it
   tries to commit late. The commit raises `SolidObjects::LostActivation`, and
   the process reports `solid_objects.activation.lost`.
5. The test stops both processes with `SIGTERM` and reads the SQLite file.

The test asserts these results:

| Check | Expected result |
| --- | --- |
| Persisted actor state | `{"count" => 3}` at state revision 3, which the second process wrote |
| Message attempts by sequence | 2 for message 1, 1 for message 2, 1 for message 3 |
| Message completion | Each message has `completed_at` and no error |
| `activation.lost` in the first process | Message 1, attempt 1 |
| `message.completed` in the first process | None |
| `message.completed` in the second process | Each message one time |
| `process.pruned` in either process | None |
| Ready, claimed, and dead-lettered rows | None |

If you remove every fence check from `Lease#fenced_transaction` and from the
claimed-message check in `Executor`, the late commit succeeds. Then the test
fails with `Expected: {"count" => 3}` and `Actual: {"count" => 1}`.

The recipe changes these settings so that a pause can outlive a lease in a few
seconds. Production values differ. Do not copy these values to production.

| Setting | Recipe value | Default | Reason |
| --- | ---: | ---: | --- |
| `lease_duration` | 8 seconds | 30 seconds | The pause outlives the lease quickly. |
| `lease_renewal_interval` | 5 seconds | 10 seconds | Spaced past the drain-start to pause window so no renewal transaction is in flight when the supervisor pauses; must stay below the lease duration. |
| SQLite `timeout` in `database.yml` | 500 ms | 5000 ms in a Rails app | A writer stops its wait for the file lock and retries long before its own lease can expire. |
| `--workers`, `--effect-workers`, `--broadcast-workers`, `--reminder-schedulers` | 1, 0, 0, 0 | 1, 1, 1, 1 | Fewer threads can hold the SQLite write lock when `SIGSTOP` arrives. |

The recipe keeps `process_heartbeat_interval` (15 seconds) and
`process_alive_threshold` (60 seconds) at their defaults on purpose. The
supervisor monitor runs process cleanup when it starts, and then every
`dead_process_cleanup_interval`. That cleanup frees each actor of a process
whose heartbeat is older than `process_alive_threshold`. With a short
threshold, a second process that boots slowly can free the actor through
cleanup before the lease expires. With the default threshold, the takeover
depends on lease expiry only: the second process takes the actor when
`activation_expires_at` is in the past. The test asserts that no process
reports `solid_objects.process.pruned`.

The test has no fixed sleep. Each step waits up to 20 seconds for a condition
that it can see, and a failure prints the log of each process. A run takes
about 12 seconds. The recipe spaces the first lease renewal (5 seconds) past
the drain-start to `message.started` window (milliseconds), so no renewal
transaction is in flight when `SIGSTOP` arrives and the paused process never
holds the SQLite write lock during the takeover. Without that spacing a
renewal transaction could be in flight when `SIGSTOP` arrives; the stopped
process would hold the write lock until it resumed, and the takeover wait
would fail with `database is locked`. The test then stops every process and
deletes the temporary directory.

The recipe proves fencing on SQLite with two real supervisor processes. It
does not prove the same timing on PostgreSQL or MySQL. It does not prove
exactly-once execution. The paused handler ran its Ruby code, so message 1 ran
two times and committed one time.

To copy the recipe into an application, copy the test,
`fencing_supervisor.rb`, and `enqueue_fencing_counter.rb`. Then make these
changes:

- Change the `require_relative` in both scripts to load your
  `config/environment.rb`.
- Set `DUMMY_ROOT` in the test to your application root.
- Replace `bundle_gemfile` in the test with the path of your `Gemfile`. That
  helper is private to this repository's `test/test_helper.rb`.
- Make your test `database.yml` read the database path from
  `SOLID_OBJECTS_DUMMY_DATABASE` and `timeout` from
  `SOLID_OBJECTS_DUMMY_BUSY_TIMEOUT`, as `test/dummy/config/database.yml`
  does. Without that, the processes do not use the temporary SQLite file.
- Use one of your actors and its expected state in place of
  `FencingCounterActor`.
- Run your migrations in place of `SolidObjects::SchemaBootstrap`. The
  enqueue script uses that helper, but it is not public API.

The other parts use public behavior: `solid_objects start --environment`,
`SolidObjects.configure`, the `solid_objects.*` Active Support notifications,
`async`, and the tables in [the database schema](database-schema.md).

## Destruction

`reference.destroy` locks and deletes the actor instance in one transaction.
Cascading foreign keys delete its message history, ready and claimed
memberships, dead letters, reminders, effects, and broadcasts. The operation
returns `true` when it deletes an incarnation and `false` when no incarnation
exists.

The deleted instance primary key is also the fencing boundary. An activation
that was executing before destruction raises `LostActivation` when it attempts
to commit because its instance no longer exists. Reusing the logical actor
type and ID creates a fresh incarnation with a different primary key, default
state, and sequence 1; an old lease cannot address or commit into it.

An enqueue racing with destruction is ordered by the instance lock. Work that
commits first is deleted; work that observes the deletion retries against a new
incarnation. A claimed reminder cannot resurrect an old incarnation because
reminder delivery locks the source instance and atomically advances the
reminder with its mailbox insert.

Destruction removes pending and claimed outbox records, but it cannot recall
external I/O, actor-to-actor delivery, or a broadcast that began before the
delete. A stale outbox completion cannot record success, enqueue an actor
callback, or recreate the source actor. Applications must still make external
effect handlers idempotent.

Destruction is synchronous, forbidden from actor context, authorized by
`authorize_destroy`, and does not run `on_deactivate`.

## Crash matrix

| Failure point | Durable outcome |
| --- | --- |
| Before message claim | Ready membership remains. |
| After claim, before handler | Claimed membership is recovered after lease loss. |
| During handler | In-memory work is lost and the message can run again. |
| During fenced commit | The database commits every state/message/outbox write or none. |
| After fenced commit | The message is complete; there is no separate acknowledgement to lose. |
| During external effect | The stable effect ID is reused, but the provider call can repeat. |
| During broadcast delivery | The durable row retries; reconnect refresh repairs client staleness. |

## Handler idempotency

Ordered execution does not prevent repeated execution. A message such as
`launch` still needs a durable guard:

```ruby
def launch
  return if status == "launched"

  self.status = "launched"
  emit :launch_vehicle, launch_id: actor_id
end
```

The guard prevents a repeated state transition. The effect consumer still
deduplicates with `context.id`.

This clause is observable, not decorative. `bundle exec rake at_least_once`
crashes an effect worker between the external sink write and the
acknowledgement, restarts one after the liveness threshold, and shows the sink
reading 2 with deduplication off. Both deliveries carry the same `context.id`
at attempts 1 and 2. A guard on that id absorbs the same duplicate and the
sink reads 1. The actor state commits exactly once in both runs. The source is
`examples/at_least_once/`; solid-objects-js runs the same proof with
`pnpm run test:at-least-once`.

## Atomic boundaries

The following are atomic:

- actor creation, sequence allocation, durable message, and ready membership;
- activation owner, expiration, and generation acquisition;
- ready-to-claimed membership move and attempt increment;
- state, state version, message result/completion, claimed deletion, effects,
  same-database commit actions, reminders, outbound actor messages, observable
  broadcasts, and the monotonic actor state revision;
- failed-attempt record plus ready reinsertion or dead letter;
- effect completion plus its optional actor outcome message;
- reminder occurrence enqueue plus reminder advancement; and
- actor destruction plus cascading removal of all actor-owned rows.

Actor Ruby code and external I/O are never inside the actor-state transaction.
Rails write prevention rejects direct Active Record writes while handlers,
observables, lifecycle hooks, or state migrations run. A registered commit
action is the only application-record write path inside the fenced commit, and
it is available only when Solid Objects and `ActiveRecord::Base` share one
connection pool. Commit actions must contain only bounded database work.
External I/O belongs in the effect outbox.

### Errors after SQL commit

Active Record `after_commit` callbacks registered by commit actions run after
SQL commitment. If one raises, the application writes, actor state, message
result/completion, and claimed-membership deletion remain committed. The
executor does not restore the pre-turn snapshot, retry the business action,
reject the message, or create a dead letter. A `before_commit` callback can
still roll back everything even after the fenced transaction block finishes.

The executing synchronous caller or `Worker#run_once` receives the original
callback exception, including its identity, backtrace, and cause. This also
applies when the callback raises `Rejected`, `LostActivation`, or a database
deadline/lock error: its class does not change a committed turn into a failed
one. Synchronous cleanup releases the activation; a worker retains the
committed state until normal deactivation or shutdown, so later messages can
continue from that state.

A separate waiting caller can observe the durable result before the callback
finishes. There is no retroactive failure delivery or durable callback-error
result. Inspect and report errors in the executing process. Rails may skip
later callbacks when one raises; these callbacks are not a durable delivery
mechanism. Use an idempotent effect for work that needs independent retries.

## Reactive components

A successful fenced turn advances `instances.state_revision` to that message's
per-actor sequence and inserts changed-observable broadcast rows in the same
transaction. A rollback, retryable handler failure, or lost activation advances
neither. Component HTML is not durable and is never placed on the shared actor
stream.

Each component token signs the actor identity, conventional component name,
explicit dependencies, initial instance ID and revision, and same-origin
refresh path. The signature detects modification but grants no access. Initial
rendering invokes query authorization, Cable separately invokes subscription
authorization, and the cookie-bearing refresh request invokes query
authorization again for the component name and every dependency.

The actor stream token separately signs the explicitly value-broadcast scalar
observable targets rendered into its scope. A default component dependency
carries only its name and revision over Cable, not its serialized value.

Cable compares `(instance_id, state_revision)` pairs, coalesces dependencies
changed by the same turn, and ignores an older pair after a newer one. A new
invalidation advances each keyed component registration independently. Replace
refreshes replace the whole Turbo Frame generation, so a response owned by the
detached older frame cannot overwrite the current frame. Morph refreshes abort
a superseded request for the same target and compare the response revision
with the current DOM revision immediately before applying Turbo's scoped
morph. Reconnect compares every component's signed initial pair with the
current instance row and requests the latest committed snapshot when stale.

Component keys, JSON locals, dependencies, and refresh strategy are covered by
the signed registration. Keys and locals are visible to the browser and are
passed back to `authorize_query` on every render; integrity never substitutes
for request-specific authorization.

## Synchronous invocation

A direct reference method or explicit `sync` call durably enqueues an ordinary
mailbox message. The caller then attempts to claim that actor and execute
through the same activation, lease renewal, fencing, and executor code used by
a worker. It drains earlier messages first and returns only the committed
result. A worker may win the activation instead; the caller then observes the
durable result through wake-up hints with bounded polling as fallback.

Timeout raises `SolidObjects::SyncTimeout` but does not cancel the message.
The exception reports actor identity, message ID and sequence, durable status,
an earlier mailbox blocker, and activation-owner metadata without exposing
arguments. Its `message_reference` can reauthorize and wait for the eventual
result. Adapter lock/query deadlines cover the durable enqueue, caller-process
registration and heartbeat, activation coordination, and result observation.
SQLite retries busy coordination operations only within the original call
deadline and reports `waiting_on=database_contention` when the database cannot
be inspected at timeout. To keep those retries in Ruby, the SQLite adapter
suspends the connection's busy wait for the duration of each deadline-bound
transaction and restores it afterwards. Restoration reinstalls the Ruby busy
handler Rails configures from the sqlite3 `timeout` setting, which
`PRAGMA busy_timeout` neither reports nor preserves, so a synchronous call
leaves the connection's lock waiting behaviour exactly as it found it for
later writers inside and outside Solid Objects.

The adapter suspends the busy wait only when it can identify how to restore
it. When a future Active Record release stops exposing the configured
timeout, the adapter leaves the connection untouched: synchronous deadlines
lose their tight bound and wait as long as the configured busy wait allows,
rather than stripping lock waiting from a pooled connection the rest of the
application shares. A test asserts the timeout stays discoverable so the
looser bound cannot be adopted silently. If enqueue cannot commit, `SyncEnqueueTimeout` is
raised and no message reference exists. MySQL lock waits have one-second InnoDB
granularity. Ruby handlers that already started are not preempted.

A synchronous call made while the Solid Objects connection already has an open
transaction raises `SolidObjects::SyncInsideTransaction` before the message is
enqueued.
Destroying the actor while a synchronous caller waits removes its message,
wakes the caller, and raises `SolidObjects::ActorDestroyed`.

`async` performs only the durable enqueue and immediately returns a
`MessageReference`.

## Domain rejection

`reject` before commitment is a terminal domain outcome, not an infrastructure failure. It rolls
back in-memory state and staged intents, stores a structured rejection on the
message, removes claimed membership, and lets the next sequence run. It is
never retried or dead-lettered. The synchronous caller receives
`SolidObjects::Rejected`; asynchronous callers can inspect the message status.

## Database dependencies

PostgreSQL and MySQL use primary-key `FOR UPDATE SKIP LOCKED` attempts after a
read-only grouped scan of the narrow membership tables. SQLite relies on Active
Record's immediate write transactions and its one-writer serialization.

All three rely on transactional tables, foreign keys, unique constraints,
database time, and JSON-compatible columns. MySQL requires InnoDB.
