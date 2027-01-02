# Operations guide

## Installation verification

Run the installation doctor after generating the initializer and migrating:

```bash
bin/rails solid_objects:doctor
```

It validates runtime configuration, required tables and columns, neutral policy
posture, live runtime roles, and a real workerless synchronous actor round-trip.
Engine migration timestamps are rewritten when copied into a host application,
so the schema check compares the required shape instead of a fixed timestamp.
Warnings such as an all-deny neutral policy do not fail the command because a
context-aware production policy may correctly deny the probe.

The round-trip probe runs on its own dedicated caller process rather than the
shared application caller process, and removes that record together with its
temporary actor when it finishes. Running the doctor inside a process that
already serves synchronous calls therefore leaves the application caller
process, its activations, and its claimed messages untouched, including when an
application call overlaps the probe. A database busy enough to block cleanup
reports a failed or warned check rather than raising out of the command.

## Installing and upgrading

Solid Objects keeps actor state, message arguments, results, and the remembered
idempotency keys in JSON columns. Active Support encodes and decodes every one
of them. The `json` gem 3.x works only with Active Support 8.1.4 or newer:

- Active Support 7.1, 7.2, and 8.0 raise
  `ArgumentError: unknown keyword: quirks_mode` when they encode or decode.
- Active Support 8.1.3.1 and earlier 8.1 releases raise
  `ArgumentError: wrong number of arguments (given 2, expected 1)` when they
  decode.

The failure is in Active Support rather than in Solid Objects, and it reaches
every JSON column in a Rails application. Upgrade Rails to 8.1.4 or newer. On
an older Rails release, pin the 2.x series of `json`:

```ruby
gem "json", "~> 2"
```

`bin/rails solid_objects:doctor` reports this problem as a failure of its
`json` check, and the boot prints a warning that starts with
`[solid_objects]`. Both decode one JSON document with Active Support. They do
not compare version numbers.

Review [CHANGELOG.md](../CHANGELOG.md) for compatibility and deployment-order
notes, then update the gem:

```bash
bundle update solid_objects
```

If the `Gemfile` pins an exact version, update that constraint first and run
`bundle install`. Commit both `Gemfile.lock` and the copied Solid Objects
migrations.

Copy only migrations that the newer gem has added, migrate, and verify the
installation:

```bash
bin/rails solid_objects:install:migrations
bin/rails db:migrate
bin/rails solid_objects:doctor
```

The migration task skips engine migrations already present in the application
and gives new migrations host-specific timestamps. Inspect the resulting
`db/migrate/*.solid_objects.rb` files before applying them. Do not rerun
`generate solid_objects:install` during an upgrade because that also attempts
to regenerate the application initializer.

When Solid Objects uses a separate database configuration named `actors`, copy
and run migrations through that database's configured migration path:

```bash
DATABASE=actors bin/rails solid_objects:install:migrations
bin/rails db:migrate:actors
bin/rails solid_objects:doctor
```

For production, back up the actor database and run new migrations before
starting application or Solid Objects worker processes that require the new
schema. Restart the web and Solid Objects worker fleet after the bundle and
schema are current. For releases that change actor state versions, also follow
the [state migration and rolling-deployment guide](state-migrations.md);
Rails schema migrations and actor state migrations are separate concerns.

### Host application tooling

RBS/Steep applications can generate
[actor-specific dispatch signatures](development.md#actor-specific-dispatch-signatures)
for reminders, transmit calls, and effect callback names. This is optional development
tooling; generated signatures do not change runtime dispatch. The generator does
not supply equivalent Sorbet/Tapioca actor-specific types.

Installed engine migrations are copied as
`db/migrate/*_create_solid_objects_tables.solid_objects.rb`. If the host enables
`Rails/CreateTableWithTimestamps`, exclude engine-owned migrations rather than
editing their intentionally specialized hot tables:

```yaml
Rails/CreateTableWithTimestamps:
  Exclude:
    - "db/migrate/*.solid_objects.rb"
```

Solid Objects ships inline RBS signatures, not RBI files. Sorbet applications
can generate the gem RBI with:

```bash
bundle exec tapioca gem solid_objects
```

### Running an extension in the same process

An extension gem can register its own long-running component, and
`solid_objects start` runs it beside the built-in roles. The component joins the
same supervision, the same replacement after a crash, and the same shutdown
timeout, so an operator deploys and monitors one process instead of two:

```ruby
SolidObjects.configure do |configuration|
  configuration.register_component { MyExtension::FlushEngine.new }
end
```

Pass `count:` for more than one instance. The block runs once for each instance,
and again when the supervisor replaces a crashed one, so no two components share
an object.

A registered component answers four methods, the contract the built-in roles
already keep:

| Method | Purpose |
| --- | --- |
| `run` | Runs the loop. The supervisor calls it in its own thread |
| `request_shutdown` | Asks the loop to finish. It must make `run` return |
| `stopped?` | Reports whether the component already finished |
| `stop` | Forces cleanup when the shutdown timeout expires first |

The supervisor checks that contract when it builds the component, and a missing
method raises `ArgumentError` as the supervisor starts, rather than hanging a
shutdown later. Registration itself never calls the block, so a component is
free to need a database connection that the application does not have while it
boots.

## Choose a database layout

Select the database from the hosts that run the processes. The web process and
`bundle exec solid_objects start` are two processes that use one database. Each
row names the pages that state its claim.

| Layout | Use | Source |
| --- | --- | --- |
| All processes on one host, with one SQLite file | SQLite. It is correct for the same public contract, and it is best for development and modest single-host workloads. The web process and `solid_objects start` can share the file on that host. | [Compatibility and maturity](virtual-actors.md#compatibility-and-maturity), [Database coordination adapters](architecture.md#database-coordination-adapters), [Run the runtime process](agents.md#7-run-the-runtime-process), [Observe fencing with two supervisors on SQLite](correctness.md#observe-fencing-with-two-supervisors-on-sqlite) |
| Processes on more than one host, or a SQLite file on a network filesystem | PostgreSQL 14 or newer, or MySQL 8.0.16 or newer with InnoDB. PostgreSQL is the high-concurrency reference backend. Rails opens a SQLite database in write-ahead logging (WAL) mode. All processes that use a WAL database must be on the same host, and WAL does not work over a network filesystem. | [Compatibility and maturity](virtual-actors.md#compatibility-and-maturity), [Database coordination adapters](architecture.md#database-coordination-adapters), [SQLite write-ahead logging](https://sqlite.org/wal.html) |

## Runtime

Start all configured roles:

```bash
bundle exec solid_objects start
```

The generator and the migrations prepare the database and start nothing. A
process claims ready messages only after this command starts its roles, so an
application that serves web requests alone leaves every `async` message ready.
The message is durable and waits for the first process that runs the roles. A
direct call or an explicit `sync` needs no running role, because the caller's
own path executes it.

The engine loads the host application's `app/actors` directories in every
process that boots the application, and the command repeats that load before
starting any runtime role, even when Rails eager loading is disabled. Actors in
the conventional directory do not need initializer references. The targeted
loader participates in Rails preparation callbacks so a development reload can
replace a registered actor class without loading unrelated application code.

An actor registers itself as its class loads, and a web process resolves
actors by name for Cable subscriptions and component renders. Solid Objects
loads the actors in every process, so a freshly booted web process can serve a
live card for an actor that no request in that process has rendered yet.

Worker and outbox counts can be overridden on the command line:

```bash
bundle exec solid_objects start \
  --workers 4 \
  --effect-workers 2 \
  --broadcast-workers 2 \
  --reminder-schedulers 1
```

### Run a process with no roles

A process manager such as Foreman stops all processes in a `Procfile` when one
process exits. In some environments, the Solid Objects process has no role to
run. For example, an environment sets all four role counts to zero. Use the
idle opt-in so that this process starts and stays up until it gets a signal.

The opt-in does not stop a role. It only permits all four role counts to be
zero. When a count is above zero, the process runs that role as usual. The
opt-in has two forms. Select the form from the location of the zero counts:

- When the configuration sets the four counts to zero, set
  `configuration.allow_idle_supervisor = true` in the same initializer. Each
  process that boots the application runs the boot check, for example the web
  server, the console, and the doctor. Without this setting, each of these
  processes raises at boot.
- When only the count options of `solid_objects start` set the four counts to
  zero, add `--idle` to that command. `--idle` changes only the
  `solid_objects start` process. It records the opt-in before that process
  boots the application, so its boot check passes. An initializer that sets
  `allow_idle_supervisor` to `false` does not cancel `--idle`.

This initializer gives one `Procfile` for all environments. An environment
that sets `SOLID_OBJECTS_ROLE_COUNT=0` gets an idle process:

```ruby
SolidObjects.configure do |configuration|
  role_count = Integer(ENV.fetch("SOLID_OBJECTS_ROLE_COUNT", "1"))
  configuration.worker_count = role_count
  configuration.effect_worker_count = role_count
  configuration.broadcast_worker_count = role_count
  configuration.reminder_scheduler_count = role_count
  configuration.allow_idle_supervisor = true
end
```

```procfile
web: bin/rails server
solid_objects: bundle exec solid_objects start
```

This `Procfile` entry always gives an idle process, and the configuration can
keep its counts above zero:

```procfile
solid_objects: bundle exec solid_objects start --idle --workers 0 --effect-workers 0 --broadcast-workers 0 --reminder-schedulers 0
```

An idle process has these properties:

- It claims no message, effect, reminder, or broadcast, even when work is due.
  A process with roles on the same database claims and runs that work as usual.
- It still runs retention pruning and redrive advancement, as every supervisor
  does. It also releases the claims of dead processes, as every supervisor
  does.
- It registers no process record, so `solid_objects status` does not show it.
- On `INT` or `TERM`, `stop` waits in turn for the monitor, retention, and
  redrive threads. Each wait can last the full `shutdown_timeout`, so
  stopping can take about three times `shutdown_timeout`. The process then
  exits with status 0.

Without the opt-in, all four role counts at zero in the configuration still
raise `ArgumentError` with the message "at least one runtime component must be
configured" at boot. Without the opt-in, a `start` command with all four count
options at zero exits at once, as in earlier releases.

Inspect process records and clean stale ownership:

```bash
bundle exec solid_objects status
bundle exec solid_objects cleanup
```

Process inspection, cleanup, dead-letter inspection, and retry all require an
administration policy that authorizes the CLI context:

```bash
bundle exec solid_objects prune_messages
bundle exec solid_objects prune_instances
bundle exec solid_objects prune_processes
bundle exec solid_objects dead_letters
bundle exec solid_objects retry_dead_letter 123
```

`solid_objects snapshot` prints one actor's committed state as JSON, the
command-line counterpart of `reference.snapshot`:

```bash
bundle exec solid_objects snapshot ORDER_CART 42
```

It resolves the actor type through the application's registry and reads the
state through the deny-by-default `authorize_query` policy, so a host that
has not enabled queries exits non-zero with a denial naming `authorize_query`
and prints no state. An actor with no stored instance prints its initial state
without creating an instance or message; flag-like actor IDs work after `--`
(`bundle exec solid_objects snapshot ORDER_CART -- --shard`), and
`--environment`/`-e` selects the Rails environment to boot.

## Configuration

Configure Solid Objects in `config/initializers/solid_objects.rb`:

```ruby
SolidObjects.configure do |configuration|
  configuration.worker_count = 4
  configuration.lease_duration = 30.seconds
  configuration.lease_renewal_interval = 10.seconds
  configuration.max_messages_per_activation_pass = 50
  configuration.max_activation_duration = 5.seconds
end
```

| Setting | Default |
| --- | ---: |
| `polling_interval` | 0.1 seconds |
| `idle_polling_interval` | 1 second |
| `sync_polling_interval` | 0.05 seconds |
| `lease_duration` | 30 seconds |
| `lease_renewal_interval` | 10 seconds |
| `idle_deactivation_timeout` | 30 seconds |
| `max_messages_per_activation_pass` | 50 |
| `max_activation_duration` | 5 seconds |
| `max_mailbox_length` | 10,000 |
| `warn_state_bytes` | 64 KB |
| `max_attempts` | 5 |
| `process_heartbeat_interval` | 15 seconds |
| `process_alive_threshold` | 60 seconds |
| `message_retention` | 30 days |
| `message_retention_by_actor_type` | `{}` |
| `instance_retention_by_actor_type` | `{}`; instances never expire unless listed |
| `process_retention` | 7 days |
| `prune_batch_size` | 1,000 |
| `retained_idempotency_keys` | 64 |
| `retained_idempotency_keys_bytes` | 16 KB |
| `worker_count` | 1 |
| `effect_worker_count` | 1 |
| `broadcast_worker_count` | 1 |
| `reminder_scheduler_count` | 1 |
| `allow_idle_supervisor` | `false`; see [Run a process with no roles](#run-a-process-with-no-roles) |

Payload, state, and result byte limits; retry delay; table prefix; logging;
wake-up; broadcast; database; and authorization adapters are also configurable.
Invalid lease intervals, component counts, and size limits fail fast at boot.

`max_state_bytes` defaults to 5 MB, which is a limit rather than an operating
point. A turn copies the whole state, encodes it, and writes the row, so
committed throughput falls long before that limit: measured on SQLite, about 28
times between 13 KB and 1 MB of state. See `docs/benchmarks.md` for the curve.
`warn_state_bytes` is the soft threshold, and it must not exceed
`max_state_bytes`. Each commit above it reports `solid_objects.state.large` and
nothing else changes, so an application that already keeps a large state keeps
working while its operator learns the cost.

Keep lease duration comfortably above renewal interval and expected database
pause time. A handler can exceed the pass-duration budget because Ruby code is
not safely preempted; alert on message duration and isolate untrusted work.

## Polling and wake-up adapters

`polling_interval` is the fast interval after work or a wake-up. Consecutive
empty actor, effect, reminder, and broadcast passes double that role's wait up
to `idle_polling_interval`, which defaults to one second. Actor workers clamp
the ceiling to `lease_renewal_interval` while they may hold cached activations.
Set the fast and idle values equal for a fixed cadence.

Solid Objects selects a wake-up adapter on first use. `wake_up_adapter` defaults
to `:automatic`, which prefers `SOLID_OBJECTS_REDIS_URL`, then PostgreSQL
notifications, then polling. `SolidObjects.wake_up.capability` and the
`wake_up` doctor check report what was installed, whether it crosses processes,
its measured floor, and why.

The in-process signal interrupts waits only in the current Ruby process. When a
live process record shows that the database is shared across processes and the
installed adapter does not cross them, the runtime logs
`solid_objects.polling_only_cross_process_wake_up` once. Newly committed work
can then wait up to the current idle polling interval.

On PostgreSQL, selection proves the path first: it listens on a probe channel,
notifies it from a second connection, and waits for the notification. A probe
that does not arrive logs `solid_objects.wake_up.pooled_session` once and falls
back to polling, because `LISTEN` does not survive a transaction pooler such as
PgBouncer. A requested adapter that the environment cannot provide, such as
`:postgresql` on MySQL or `:redis` without `SOLID_OBJECTS_REDIS_URL`, logs
`solid_objects.wake_up.unavailable` once and polls rather than claim a
cross-process wake-up that cannot happen. Only an unknown name is refused, and
`configure` refuses it at boot.

The warning excludes process rows with the current hostname and PID. It can
therefore appear during a rolling deployment or restart overlap when an older
and newer process briefly share the database. A process that stopped without
graceful cleanup remains live until its heartbeat exceeds
`process_alive_threshold`; inspect `SolidObjects.administration.processes` to
distinguish a live overlap from a stale row without opening a second SQLite
connection.

Each role exposes `current_polling_interval`.
`solid_objects.polling.interval_changed` reports the role, reason, previous
interval, and current interval. The polling-only warning is also emitted as
`solid_objects.polling.only_cross_process_wake_up` instrumentation. Custom
adapters should return `true` for a notification and `false` for a timeout; an
older adapter that returns `nil` remains compatible and keeps the fast cadence.

## Dead letters, retry, and redrive

A message that exhausts its attempts becomes a dead letter. An effect or a
broadcast that exhausts its attempts stays in its own table with
`status = 'dead'`. All three are read and retried through one receiver, which
carries the kind:

```ruby
SolidObjects.dead_letters.all(authorization_context: current_admin)
SolidObjects.dead_letters.all(
  actor_type: "ShoppingCart",
  actor_id: "42",
  authorization_context: current_admin
)
SolidObjects.dead_letters.retry(dead_letter_id, authorization_context: current_admin)

SolidObjects.dead_letters.effects.all(authorization_context: current_admin)
SolidObjects.dead_letters.effects.retry(effect_id, authorization_context: current_admin)
SolidObjects.dead_letters.broadcasts.retry(broadcast_id, authorization_context: current_admin)
```

`SolidObjects.dead_letters.all` takes the optional `actor_type:` and
`actor_id:` filters, so one failing actor can be triaged without loading
every dead letter. The `effects` and `broadcasts` scopes take the same two
filters on `all`. With no filters the result is unchanged.

An effect or broadcast retry returns the row to pending with a zero attempt
count, no claim, and immediate availability. It keeps the stable id, so a
handler that deduplicates on `effect_id` still sees the same key. An effect is
at-least-once by contract, so a retried effect can run twice.

Retry acts only on a dead row. A row that is pending, processing, or completed
comes back unchanged, so pressing a button twice cannot double-enqueue and
cannot take a row away from a worker that holds it.

An incident produces dead rows in the hundreds, so a scope also answers
`redrive`:

```ruby
task = SolidObjects.dead_letters.effects.redrive(
  actor_type: "payments",
  failed_after: 6.hours.ago,
  limit: 5_000,
  authorization_context: current_admin
)

task.id         # => "redrive_..."
task.status     # => "running"
task.moved      # => 412
task.remaining  # => 4_588

task.cancel(authorization_context: current_admin)
```

`redrive` returns at once. The task is durable, and the supervisor advances one
bounded batch per pass, so a redrive of thousands of rows never holds a
transaction longer than one batch. `redrive_batch_size` defaults to 100 and
`redrive_batch_pause` to 0.05 seconds.

A redrive moves the rows that were already dead when it started. A row that
fails again lands back in the same scope, and without that bound a task whose
handler is still broken would move it forever.

A redrive is idempotent over its scope and its filters. Starting the same one
while it runs returns the running task rather than a second one, which a
dashboard button an operator can press twice needs. A different scope or a
different filter starts its own task, and the same scope can be redriven again
once the first task finishes.

Read tasks back with `SolidObjects.redrives`:

```ruby
SolidObjects.redrives.find(task.id, authorization_context: current_admin)
SolidObjects.redrives.all(status: :running, authorization_context: current_admin)
```

A running task reports what is left to move rather than a stored estimate,
because rows die and are retried while it runs.

Retry, redrive, and cancel each go through `authorize_administration` under
their own resource name: `dead_letters`, `effect_dead_letters`,
`broadcast_dead_letters`, and `redrives`. Every retry and every task transition
writes one row to `solid_objects_administration_events`, holding the action, the
kind, the subject, the identity, and when it happened. The identity comes from
`administration_identity`, which receives the authorization context the caller
passed and defaults to its `to_s`.

An event records an authorized press, not a state transition. Pressing retry
twice writes two rows, because an operator did two things and a log that shows
one cannot answer who pressed what. The row the event names carries the outcome.
A refused caller writes nothing, and a retry that raises after the lookup writes
nothing, because the event shares the transaction with the work. The redrive
transitions are different: `redrive.start`, `redrive.finish`, and
`redrive.cancel` are written only when the task actually changes.

Automatic redrive on a schedule is deliberately absent. A dead row means a
person decided something, and these APIs give that person an alternative to an
`UPDATE` against a runtime table.

## Pause and resume an instance

An operator can hold one actor instance without deleting it or rewriting
tables. `SolidObjects.administration.pause` and `.resume` are the audited,
programmatic counterparts of the dashboard's pause and resume buttons:

```ruby
SolidObjects.administration.pause(actor_type: "ShoppingCart", actor_id: "42",
  authorization_context: current_admin)
# => { actor_type: "ShoppingCart", actor_id: "42", paused: true, changed: true }

SolidObjects.administration.resume(actor_type: "ShoppingCart", actor_id: "42",
  authorization_context: current_admin)
```

Pause is an operator brake and not a stop. While an instance is paused,
activation stops claiming its messages, so `async` work and the messages that
due reminders stage stay in the mailbox until the instance is resumed. A pass
already in flight finishes its turn, and a synchronous caller waiting on a
paused instance times out rather than being answered. Resume clears the paused
state and signals the wake-up adapter after the commit, so held messages are
picked up promptly and drain in sequence order.

Both calls go through the deny-by-default `authorize_administration` policy
with actions `"pause"` and `"resume"` on the `"instances"` resource, the same
actions and resources the dashboard's pause and resume routes declare. A
refused caller raises `SolidObjects::Unauthorized` and changes nothing.

A pause or resume that changes the instance writes one `instance.pause` or
`instance.resume` row to `solid_objects_administration_events`, holding the
identity from `administration_identity`, so who pressed what is recorded.
Pausing an instance that is already paused, or resuming one that is not
paused, changes nothing, writes no event, and reports `changed: false`. An
unknown instance raises `SolidObjects::UnknownInstance`. The actor ID is
normalized to a string the way references are, so
`pause(actor_type: "worker", actor_id: 7)` addresses the same instance as
`pause(actor_type: "worker", actor_id: "7")`.

## Graceful shutdown

The supervisor requests shutdown, stops new claims, lets active loops return,
releases cached actor leases, and marks process rows stopped. A hard kill is
safe: claimed messages become recoverable when the lease or process heartbeat
is stale.

Automatic replacement of failed runtime threads and periodic cleanup inside the
supervisor are not implemented yet. Run the cleanup command from a scheduled
operational task until that roadmap item lands.

## Reconciliation

Self-scheduling actors need a daily or similarly low-frequency reconciliation
job because an application-level alarm can be lost. The reconciler reads state
but sends every repair through `async`.

Use:

- `Instance.states_for(actor_type:, actor_ids:)`;
- `Instance.active(actor_type:)`;
- `Instance.without_pending_work(quiet_for:)`;
- `Instance.orphaned(actor_type:, owner:)`.

Spread large repairs with `available_at:`. Report at least bootstrapped,
reconfigured, revived, suspended, and orphaned counts. A nonzero revived count
shows that alarms are lost.

Never bulk-update actor state. That bypasses lease ownership and fencing.

## Actor destruction

Delete an actor only through its authorized reference:

```ruby
Counter.ref("global").destroy(authorization_context: Current.user)
```

Do not delete `solid_objects_instances` directly. The public operation locks
the identity, invalidates stale activations through the deleted incarnation
key, cascades through all actor-owned rows, emits
`solid_objects.actor.destroyed`, and wakes local waiters.

Destruction removes pending outboxes but cannot recall external I/O,
actor-to-actor delivery, or a broadcast that already started. Confirm
downstream idempotency and application retention requirements before deleting
an actor. Reusing the same actor type and ID creates a fresh incarnation.

## Monitoring

Alert on:

- oldest ready-message age;
- ready and claimed membership counts;
- mailbox-full rejections;
- actor turn duration and failures;
- committed state above `warn_state_bytes`;
- lost-activation rate;
- dead-letter creation;
- actor destruction rate;
- stale process heartbeats;
- effect and broadcast retry/dead counts;
- due-reminder lag;
- reconciliation drift;
- database lock waits, deadlocks, and SQLite busy errors.

## Instrumentation and logging

Active Support notifications use the `solid_objects.` prefix. Core events
include message enqueue/start/completion/failure/rejection, activation
claim/start/renew/release/deactivation failure, sync timeout/enqueue timeout/
transaction rejection, commit-action start/completion/failure, effect and
broadcast enqueue/completion, reminder enqueue, actor destruction/expiration,
retention pruning, process cleanup, and supervisor lifecycle.

`solid_objects.subscription.rejected` reports a rejected Cable subscription.
A rejection closes the socket and leaves the page holding a stale card, and
the browser cannot say which of the conditions applied. The event carries the
`reason`, the actor identity, and the `error_class` where an exception caused
it. The reason is one of `unregistered_actor_type`, `invalid_stream_token`,
`invalid_component_token`, `malformed_component_registration`,
`missing_subscription_parameter`, or `unauthorized`. Exception messages are
excluded, because a component or payload failure can carry actor state.

`solid_objects.reminder.replaced` reports a `schedule` call that moved an alarm
already armed under the same name on the same actor, carrying the actor
identity, reminder `name`, `previous_run_at`, and `next_run_at`. Reminders are
keyed by actor and name, so re-arming a name is an update rather than a second
alarm. That is deliberate, and it is silent: an actor that arms one reminder
per queued item keeps only the last, and the earlier wake-up never happens.
Watch this event if your actors schedule from a loop or from a handler that can
run more than once. Rescheduling to the same time reports nothing.

`solid_objects.state.large` reports a committed turn whose state exceeded
`warn_state_bytes`. The payload carries the actor identity, the `byte_count`
the commit wrote, and the `threshold_bytes` it passed. It never carries the
state. The event reports after the commit, so a turn that rolled back reports
nothing. Every commit above the threshold reports, including a synchronous
query and a turn that changed nothing, so a hot actor reports once per message.
Aggregate by actor rather than alert on each event, and watch the reported size
rather than the event rate: a state that grows without a bound is what this
event exists to find. `solid-objects-js` emits the same event under the same
name and payload.

`solid_objects.instrumentation.failed` reports a subscriber that raised while
the runtime reported a committed turn. The payload carries the
`instrumentation_event` that failed and the `error_class`. The turn itself is
unaffected, because it already committed. Watch this event to find a broken
subscriber, which would otherwise be silent.

`solid_objects.component.refreshed` covers every authorized component refresh
request. Its payload carries the actor identity, `component_name`,
`component_key`, declared `dependencies`, `refresh_method`, the rendered
`instance_id` and `revision`, and an `outcome` of `rendered`, `conflict`,
`unauthorized`, `unknown_component`, or `invalid_token`. Use it to watch
refresh rate per key, authorization denials, superseded requests, and render
duration. A rejected token reports only the outcome, since no signed identity
was recovered.

Payloads contain stable runtime identifiers, actor identity, sequence,
attempts, ownership generations, and safe exception summaries where relevant.
Arguments, component locals, actor state, results, and outbox payloads are
excluded. The bundled log subscriber turns the same notifications into
structured logger hashes.

## Retention and backups

Every actor call creates a durable message-history row, including queries and
attribute reads. The default retention policy keeps terminal message history
for 30 days and stopped process records for 7 days:

`reference.snapshot` is the explicit exception: it performs an authorized
current-state read without mailbox ordering or a message row.

```ruby
SolidObjects.configure do |configuration|
  configuration.message_retention = 30.days
  configuration.message_retention_by_actor_type = {
    "AuditActor" => 365.days,
    "EphemeralCounter" => 1.day
  }
  configuration.instance_retention_by_actor_type = {
    "EphemeralCounter" => 30.days
  }
  configuration.process_retention = 7.days
  configuration.prune_batch_size = 1_000
  configuration.retained_idempotency_keys = 64
  configuration.retained_idempotency_keys_bytes = 16.kilobytes
end
```

Both pruning commands are dry-run previews by default:

```bash
bundle exec solid_objects prune_messages
bundle exec solid_objects prune_instances
bundle exec solid_objects prune_processes
```

After reviewing the counts, execute bounded deletion:

```bash
bundle exec solid_objects prune_messages --execute
bundle exec solid_objects prune_instances --execute
bundle exec solid_objects prune_processes --execute
```

Message pruning keeps ready and claimed work, dead letters and their retry
links, messages with unfinished effects, and messages with undelivered
broadcasts. Deleting eligible history cascades to completed effects, delivered
broadcasts, and other message-owned rows. Choose a cutoff longer than every
`sync` timeout because a caller whose result row disappears can no longer
observe it.

`find_by` reads the same rows, so a lookup answers only while the message it
names survives retention. A lookup by idempotency key still tells the two cases
apart after pruning, because the actor remembers the keys of its own last
`retained_idempotency_keys` finished turns: it raises `MessagePruned` for a key
the actor remembers and answers `nil` for a key no caller ever sent. The actor
remembers the operation and original arguments beside each key, so the pruned answer runs the same
authorization the surviving row would. Raise
`retained_idempotency_keys` above the default of 64 when an actor finishes more
keyed turns than that inside the window in which a caller may retry. A lookup
by request id answers `nil` in both cases, so a caller that must tell them apart
sends its own idempotency key.

Remembered arguments count toward the serialized memory limit and remain until
the entry is evicted or the instance is removed. Entries from older versions
that lack arguments return absence after pruning because their original
authorization cannot be reproduced.

`retained_idempotency_keys_bytes` bounds the serialized memory as well, because
an idempotency key has no length limit on every adapter and the memory outlives
the message row. An actor drops its oldest keys until the list fits, so a key
long enough to fill the limit by itself is never remembered and its lookup
answers `nil` rather than raising.

Actor expiration is disabled by default. `prune_instances` considers only
actor types listed in `instance_retention_by_actor_type`, excludes active or
paused actors, and preserves ready/claimed mailbox work, scheduled reminders,
unfinished or dead outboxes, and dead letters. It locks and rechecks every
candidate before cascading deletion. Preview counts first, then schedule
`--execute` only after the application has accepted the loss of dormant state
and completed history.

Use authorized `reference.destroy` when deletion is an explicit application
operation rather than a retention policy.

Run stale-process `cleanup` before `prune_processes`. Normal caller processes
mark their registrations stopped at exit; hard kills remain recoverable through
heartbeat cleanup.

Back up actor tables with the same consistency guarantees as application data.
Restoring only instances without their mailboxes/outboxes, or vice versa, can
violate application expectations.

## Interrupted-message recovery

An interrupted first claimed attempt recovers immediately. Recovery after
persisted attempts 2, 3, 4, ... calls `retry_delay` with 1, 2, 3, ... . The
callback returns seconds; defaults grow from 1 to 2 to 4 seconds up to 60 seconds.
This uses total claim attempts, including earlier handler failures, not a
separate lease-loss counter. The delay is stored in ready-message availability
when a stale claim is recovered, survives worker replacement, and keeps later
messages behind that message. Other actors can still run. Custom delays,
including zero, remain authoritative.

Lease loss alone does not create a dead letter, even with `max_attempts: 1`.
Handler failures still use the full attempt count for `max_attempts` and
`retry_delay`. An always-losing message remains pending indefinitely. Observe
`activation.lost` (message ID and total attempt count) and impose an application
stopping policy if a hard bound is required. Calling `request_shutdown` from
instrumentation stops the worker before its next pass. Ruby uses a separate
renewal thread and waits after lost turns; it does not have the JavaScript
microtask starvation pattern. A handler must still return before its worker
can finish shutting down.
