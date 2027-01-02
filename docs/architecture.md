# Solid Objects Architecture

## Purpose

Solid Objects ports the Cloudflare Durable Objects programming model to Rails.
It is a database-backed virtual actor runtime for MySQL, PostgreSQL, and
SQLite. A virtual actor is a logical object addressed by type and ID whose
in-memory activation is created on demand, processes one mailbox turn at a
time, persists JSON state, and can disappear when idle without losing its
identity or state. This gem ports the programming model. It does not port
Cloudflare's serverless runtime, global placement, storage API, or platform
guarantees.

The runtime contract is:

> Messages for one actor are durably enqueued and processed sequentially, at least once, by at most one valid activation lease holder at a time.

This is not an exactly-once system. Different actor identities can execute concurrently.

## Boundaries

Solid Objects owns:

- Actor type registration and logical references
- Durable mailbox ordering
- Actor state serialization and version migration
- Activation leasing and fencing
- Message retries and dead letters
- Effects, reminders, and broadcast outboxes
- Worker process registration and supervision
- Rails instrumentation and optional realtime integration

The host application owns:

- Authentication and authorization policy
- Actor class definitions
- Effect handler implementation and idempotency
- Deployment compatibility of actor code and state
- Database capacity, backups, and monitoring
- Action Cable production adapter and topology

## Database coordination adapters

Solid Objects supports PostgreSQL 14+, MySQL 8.0.16+ with InnoDB, and SQLite 3.35+. MySQL 8.0.0 through 8.0.15 parse CHECK constraints without enforcing them. Aurora MySQL 3 reports a MySQL 8.0-compatible version and enforces those constraints.
MySQL is reached through either the `mysql2` or `trilogy` client. Adapter names
are client names rather than protocol names, so every decision that depends on
the database resolves through `DatabaseAdapter.family` rather than matching an
adapter name in place.

One adapter capability object is selected from the Active Record connection. It supplies claim locking and database-time expressions. Unsupported adapter families fail when first used. Minimum server-version and storage-engine checks are documented operating requirements; automatic boot-time enforcement and classified contention retries remain hardening work.

PostgreSQL is the high-concurrency reference backend. MySQL uses the same row-lock claiming shape but requires careful indexed scans to avoid excessive next-key locks. SQLite is correct for the same public contract but is operationally suited to development and modest single-host workloads because every write transaction serializes at the database-file level.

Adapter-specific implementation is not permitted to weaken fencing. A stale owner must fail the same conditional commit on every backend.

## Components

### Actor registry

The registry maps a stable persisted actor type string to a Ruby actor class. Registration rejects duplicate names and invalid classes. Runtime dispatch never constantizes a database value.

### Actor reference

A reference contains actor type and normalized actor ID. It is cheap,
serializable as data, and does not imply an active Ruby object. Declared
message, query, and attribute methods use synchronous caller-assisted
invocation. `sync(...)` configures a caller-assisted invocation before its
operation is selected, while `async(...)` configures durable enqueue and
returns its message reference after the operation is selected.
`destroy` is a reserved synchronous reference operation. Every path authorizes
through the client.

### Client and mailbox

The client finds or creates the actor instance and atomically allocates a sequence. It inserts one durable message-history row and one ready-membership row. It validates operations and JSON payloads before writing and enforces idempotency-key uniqueness, payload limits, and the per-actor mailbox cap. It also authorizes and coordinates actor destruction. Distributed rate limiting and global admission control are not implemented and are not planned here.

Message execution state is table membership, not a status column. The durable message remains for results, retention, and diagnostics. Only live work occupies `ready_messages` or `claimed_messages`, so completed history cannot inflate the polling index.

### Activation lease

An activation lease is stored on the actor instance:

- Owner process UUID
- Unique activation token
- Database-time expiration
- Monotonic generation

Acquisition and renewal are short database writes. A fresh activation token
distinguishes concurrent activations owned by the same process. Generation is
the monotonic fencing token used by every state commit.

### Activation

An activation is an in-memory actor object, its state, its current lease, and last-used time. It processes the earliest nonterminal sequence represented in the ready or claimed membership tables. It can drain a bounded number of messages before yielding.

### Worker

A worker:

1. Registers and starts heartbeating.
2. Selects candidate actors with due work.
3. Claims an activation through the configured database coordination adapter.
4. Loads and migrates state.
5. Runs one message turn outside a database transaction.
6. Commits state, completion, result, and outboxes in a short fenced transaction.
7. Renews the lease when necessary.
8. Yields after configured message or duration limits.
9. Keeps or releases the activation according to idle policy.
10. Stops claiming during graceful shutdown and releases owned leases after turns finish.

### Supervisor

The supervisor starts configured worker, effect, reminder, and broadcast thread roles and coordinates graceful shutdown. It does not yet replace a failed role or periodically prune stale process records; operators run the cleanup command separately. Database leases and fencing, rather than thread supervision, provide correctness.

### Effect worker

An effect worker claims due effect rows through the database coordination adapter, invokes a registered handler outside a database transaction, then records success or retryable failure. The handler receives the effect UUID as its idempotency key. Optional outcome messages are normal actor mailbox messages and receive the effect ID, originally staged arguments, and result or error.

### Reminder scheduler

The scheduler claims due reminder definitions, locks the source actor instance,
then enqueues the ordinary actor message and advances or completes the reminder
in one transaction. A unique occurrence key prevents two schedulers from
producing two mailbox rows for the same reminder occurrence. Locking the source
instance first prevents a claimed reminder from recreating a destroyed actor.

### Broadcast worker

The broadcast worker claims committed observable-change rows, renders
idempotent scalar Turbo replacements with component invalidation metadata,
broadcasts to a signed actor stream, and records delivery. It never renders
personalized component HTML. On reconnect, and on a request-time component
render, Solid Objects reads the current actor state.

### Process registry

Every runtime role has a UUID process row containing kind, hostname, PID, start and heartbeat times, metadata, and shutdown state. Heartbeats run independently from work loops.

## Actor definition model

```ruby
class OrderActor < SolidObjects::Actor
  actor_type "orders"

  attribute :status, default: "draft"

  def submit
    self.status = "submitted"
  end

  observable :status
end
```

`attribute` creates actor instance readers and writers and an ordered read query.
Public instance methods declared on the actor are messages. Declare helpers as
private or protected. Messages and queries are exposed as methods on a
reference through the same synchronous caller-assisted path. Returned state
snapshots are deeply frozen. Use `async` for durable fire-and-forget delivery
and configured `sync` when a committed call needs a non-default timeout,
idempotency key, or authorization context. The explicit `message` DSL remains
available for declarations defined dynamically.

`reference.snapshot` is the explicit unordered read path. It invokes query
authorization, reads the most recently committed instance state without
creating a message or activation, applies required state migrations in memory,
and returns deeply frozen declared attributes. It can race with an in-flight
turn. `SolidObjects.mutable_copy` creates an independent mutable JSON value.

`message` and `query` both execute as durable mailbox turns. Queries and
observables must not mutate state or stage effects, recovery checks, commit
actions, reminders, or outbound messages. Violations raise `QueryMutatedState`
and fail the message without retrying or committing its work. Individual snapshot
projections enforce the same rule. An observable is a named projection used by
server rendering and realtime updates. Its durable broadcast row stores only an empty invalidation marker by
default. `broadcast: :value` explicitly opts into storing and sharing the
projected value.

Lifecycle hooks are deterministic local hooks:

- `on_activate` runs after state load and migration. State changes made there are included with the next successful message commit, not persisted on activation alone.
- `on_deactivate` runs only on graceful local deactivation. Its state changes are not persisted and it must not be used for durable work. Explicit destruction does not run lifecycle hooks.

Durable application cleanup belongs in messages, reminders, or effects.
Handlers, observable blocks, lifecycle hooks, and state migrations all execute
with application Active Record writes prevented.

## Enqueue and sequence allocation

Enqueue uses one transaction:

1. Resolve actor class from the registry.
2. Validate authorization, operation, actor ID, arguments, and size.
3. `INSERT ... ON CONFLICT` the actor instance if missing.
4. Lock the instance row.
5. Enforce the mailbox limit.
6. Read and increment `next_message_sequence`.
7. Insert the durable message with that sequence.
8. Insert its ready-membership row.
9. Commit.
10. Emit instrumentation and a non-durable wake-up hint.

The increment and insert roll back together. The unique index on `(actor_type, actor_id, sequence)` is the final invariant. Concurrent first access is resolved by the unique actor identity index and retrying the instance lookup.

Committed concurrent enqueues have one database-defined sequence order. No order is promised between transactions that have not committed.

## Actor destruction

`ActorClass.ref(actor_id).destroy` is a synchronous, idempotent runtime
operation. It is forbidden from actor context and has a separate
`authorize_destroy` policy that runs before actor existence is revealed.

Destruction uses one transaction:

1. Resolve the actor type through the registry.
2. Authorize the actor type and ID.
3. Lock the actor instance by logical identity.
4. Return `false` if it does not exist.
5. Delete the instance.
6. Let foreign-key cascades delete message history, ready and claimed
   memberships, dead letters, reminders, effects, and broadcasts.
7. Commit, emit `solid_objects.actor.destroyed`, and wake local waiters.

The instance primary key is the actor-incarnation boundary. A worker holding an
old lease can continue running Ruby code, but its fenced transaction cannot
find the deleted instance and raises `LostActivation`. If the same logical
identity is referenced later, enqueue creates a new instance with default
state, state version, sequence 1, and a new primary key. An enqueue that loses
the instance between lookup and locking retries against the new incarnation.

A claimed reminder locks the source instance before enqueueing its occurrence,
so it either commits before destruction and is deleted by the cascade, or
observes the missing instance and does nothing. An already-running external
effect, actor-to-actor delivery, or broadcast may have crossed the database
boundary before destruction; it cannot be recalled. Its completion sees the
deleted outbox row and cannot enqueue a callback or recreate the source actor.

## Candidate selection and fairness

An actor is eligible when:

- Its activation is unowned or expired.
- Its earliest ready message is due and no earlier claimed message exists.
- It is not administratively paused.

Candidate discovery is a read-only grouped scan of the narrow ready and claimed membership tables, ordered by each actor's earliest due or stale claimed work. For each candidate, PostgreSQL and MySQL attempt a primary-key instance-row lock with `FOR UPDATE SKIP LOCKED`, then recheck lease eligibility under that lock. This avoids MySQL next-key locking across a broad joined scan. SQLite performs the same short claim through Active Record's immediate write transaction and serializes writers at the database level.

When an activation exhausts its pass budget, the worker releases its lease and sets its already-due ready memberships to the current database time. Their durable message availability is unchanged. Actors that have been waiting longer therefore precede the yielded hot actor on the next grouped scan.

Within one activation pass, the worker stops after either:

- `max_messages_per_activation_pass`
- `max_activation_duration`
- No due earliest message
- Lease loss
- Shutdown request

The actor can be cached until `idle_deactivation_timeout`, and the worker continues renewing its lease while it is cached. The initial cache has no separate capacity limit; bounded cache eviction is a hardening milestone. Idle release runs the nondurable deactivation hook and conditionally releases the lease.

## Message execution

Before actor code:

1. Renew if the lease would expire before the next renewal window.
2. Load the earliest nonterminal mailbox sequence.
3. Atomically move its ready membership to claimed membership for the current owner, activation token, and generation and increment the durable attempt counter.
4. Set the actor's current message context.
5. Snapshot state and observable values.

Actor code then executes with no open database transaction and no pinned connection. It can:

- Read and mutate its in-memory state for a message
- Read state for a query
- Read application records
- Stage same-database commit actions
- Stage effects
- Stage reminders
- Stage asynchronous actor messages

It cannot:

- Call another actor directly or with `sync` from actor context
- Perform a synchronous actor-to-actor wait
- Assume execution happens once
- Commit actor state directly
- Write application records directly
- Perform external I/O that must be atomic with actor state

Rails write prevention turns a direct Active Record write into
`ApplicationWriteForbidden` before it reaches the database. Handler and
observable failures become nonretryable message failures. Activation and
migration failures happen before the message is claimed. A deactivation-hook
failure is instrumented and logged, but cannot replace an already committed
result or prevent best-effort lease release. After actor code, the executor
validates state and staged data as JSON and computes changed observables.

## Fenced commit

Successful completion uses one database transaction:

1. Lock the instance row.
2. Verify owner, activation token, generation, and an unexpired lease using database time.
3. Lock the durable message and verify its claimed membership belongs to that owner, activation token, and generation.
4. Execute registered same-database commit actions.
5. Update native JSON state and state version.
6. Advance the actor state revision to the completed message sequence.
7. Store the completion timestamp and result on the durable message and delete claimed membership.
8. Insert staged effects.
9. Insert or update staged reminders.
10. Insert staged actor-message outbox rows.
11. Insert changed-observable broadcast rows.
12. Update actor last-used time.
13. Commit.

Any lease or message predicate failure raises `LostActivation` and rolls back every item. The stale worker discards its in-memory activation.

The state version can advance because of state migration even when the message itself makes no state change.

Active Record may raise from an application `after_commit` callback while the
transaction call unwinds, after SQL has committed. The adapter retains the
actual transaction object and checks its fully committed state before any
deadline conversion or SQLite retry. Reaching the end of the block, releasing
a savepoint, or observing an in-memory message update is not proof of SQL
commitment. A failing `before_commit` callback follows the rollback path.

An internal `CommittedTransactionError` carries the original error through
executor, SQLite retry, and coordination rescue handlers. The synchronous
invocation and worker boundaries re-raise the original exception with its
original backtrace and cause. The wrapper prevents a callback's `Rejected`,
`LostActivation`, or database error from being mistaken for a pre-commit
outcome. It is not a durable message error or a new delivery mechanism.

After commitment, actor state, application writes, message completion/result,
and outboxes remain durable. The executor preserves the committed activation
state and does not retry, reject, or dead-letter that turn. Caller assistance
still deactivates and releases its lease during cleanup; cached worker state
can process later messages. A worker running its continuous loop exposes the
error and runs its existing shutdown cleanup.

## Failure path

Before commitment, actor and commit-action exceptions roll back all in-memory changes by restoring the pre-turn state. A separate short transaction conditionally owned by the current generation:

- Stores a sanitized error
- Deletes claimed membership
- Reinserts ready membership with retry availability using backoff
- Or creates a dead letter without reinserting ready membership

If the lease was lost, even failure finalization is abandoned. The new activation recovers the stale claimed membership.

The default ordering policy is strict:

- A retryable failed message blocks later messages.
- After it exceeds the retry limit and becomes dead, the next sequence may run.
- Operators can inspect and retry a dead letter.
- Retrying creates a new message at the tail; it does not rewrite history or jump ahead.

## Crash scenarios

### Worker dies before starting actor code

The activation lease eventually expires. A new worker advances the generation, recovers the earliest stale claimed membership, and executes it.

### Worker dies during actor code

No actor transaction was open. Its computed state is lost. After lease expiry, another worker executes the message again with the previously committed state.

### Worker dies during commit before the database commits

The database rolls back the transaction. The message executes again after lease recovery.

### Worker dies after commit but before local acknowledgement

The completed message and new state are already durable. The replacement activation skips the completed sequence. The original actor code is not rerun for that message.

### Worker pauses, lease expires, and another worker commits

The replacement has a higher generation. When the paused worker resumes, its conditional commit fails and all of its state and outbox changes roll back.

### Effect worker dies after external success but before recording success

The effect can be delivered again. The stable effect ID is the idempotency key. This is why effect handlers must be idempotent.

## Synchronous invocation

A direct actor method or explicit `sync` call durably enqueues a normal mailbox
message, then tries to claim that actor for the caller process. If successful,
it drains earlier messages and the target through the same activation and
executor used by workers. If another process owns the actor, the caller waits
for the row to become completed, rejected, dead-lettered, destroyed, or timed
out. Every wait re-queries durable rows. The implemented wake-up interface
provides generation-aware same-process signaling, adaptive bounded polling,
PostgreSQL `LISTEN/NOTIFY`, and optional Redis Pub/Sub.

The normal path does not wait for a worker polling interval because the caller
assists execution immediately. End-to-end latency still includes earlier
mailbox work, handler execution, and database commits. When another process
owns the actor, a healthy cross-process wake-up adapter targets p99 coordination
overhead at or below 100 milliseconds; polling fallback can pay up to
`sync_polling_interval` between observations.

Caller timeout:

- Raises `SolidObjects::SyncTimeout`.
- Reports durable message, blocker, and activation-owner diagnostics.
- Exposes a `message_reference` that can reauthorize and wait again.
- Does not cancel or delete the message.
- Does not prevent later execution.
- Leaves the result available until retention cleanup.

The configured timeout begins before durable enqueue. PostgreSQL transaction
lock and statement timeouts, MySQL execution and InnoDB lock-wait timeouts, and
SQLite busy timeout bound database contention. MySQL rounds lock waits up to
its one-second minimum. If enqueue cannot commit, `SyncEnqueueTimeout` is
raised and no durable result exists. Once Ruby handler code starts, it is not
safely preempted and may outlive the caller budget.

The durable row remains after a normal wait timeout and can be recovered with
`error.message_reference.wait`. Bounded retention commands are implemented;
public request-ID lookup is not. A sync call made with an already-open
transaction on the Solid Objects connection raises `SyncInsideTransaction`
before enqueue. This avoids savepoint enlistment, lock retention until the
outer commit, and callers timing out on work they indirectly block.

`async` performs the same durable enqueue without caller assistance or result
waiting and immediately returns a `MessageReference`. Runtime workers process
it normally.

A caller that loses that reference rebuilds one. `SolidObjects.client.find_by`
answers a request id, which is unique across the table, and
`reference.find_by` answers an idempotency key, which is unique per instance.
Each lookup runs the authorization hook the original call ran, against the
stored operation and arguments, and answers `nil` for an absent row, an
unregistered actor, and a refused caller alike, so it cannot be used to ask
whether a request id exists. `MessageReference#outcome` reports the status, the
result, the persisted error, the rejection, and the attempt count. Every delivery
mode stores its JSON result, including background messages. Result serialization
and `max_result_bytes` apply before commit; a result that cannot be stored fails
the turn. Return `nil` explicitly from operations that need no result.

`status`, `result`, and `outcome` reauthorize the stored operation on every read.
Pass `authorization_context:` each time; references retain identity rather than
caller permissions. `result` raises `Rejected` or `MessageFailed` for terminal
errors and returns a deeply frozen successful value. `outcome` reports terminal
errors as data.

An actor remembers the idempotency keys of its own finished turns. The executor
already writes the instance row in the transaction that completes, rejects, or
kills a turn, so the memory rides on a write that happens anyway. This is the
Orleans answer: a grain keeps its deduplication history in grain state rather
than in a separate tombstone table, which needs no second store, no second
write, and no separate retention. `reference.find_by(idempotency_key:)` raises
`MessagePruned` for a key the actor remembers and whose message retention
removed, and answers `nil` for a key no caller ever sent, so a client can tell
a lost result from a request that never arrived. An actor remembers the operation and original arguments beside each key, so
the pruned answer runs the same hook against the same operation and arguments that a lookup
of the surviving row would, and a caller the policy refuses reads `nil` whether
the message is pruned or never existed. Gating it on `snapshot` instead would
tell a caller who may read state, but not the operation, that the operation had
run.
Remembered arguments count toward the serialized memory limit and remain until
the entry is evicted or the instance is removed. Entries from older versions
that lack arguments return absence after pruning because their original
authorization cannot be reproduced.

`retained_idempotency_keys` bounds the memory and defaults to 64 keys for each
actor, and `retained_idempotency_keys_bytes` bounds its serialized size at 16 KB,
because an idempotency key has no length limit on every adapter and the memory
outlives the message row. An actor drops its oldest keys until the list fits. Only a lookup by idempotency key can make the distinction. A request id
is generated by the runtime rather than by the caller, so no actor remembers
one, and `client.find_by(request_id:)` answers `nil` in both cases.

An executing caller receives an inline after-commit callback error even though
the turn committed. An independently waiting caller observes the durable
result and may return before that callback raises in the worker. Completed
history is not changed retroactively; callback failures must be observed in
the executing process. Later Rails callbacks may not run after one raises.

## Domain rejection

Before commitment, actor code can call `reject` for a validation or business-rule outcome that
must not retry. The executor restores pre-turn state, discards staged intents,
stores the structured rejection, completes the claimed membership, and
continues with the next sequence in one fenced transaction. Synchronous callers
receive `SolidObjects::Rejected`. A rejection is neither an exception retry nor
a dead letter.

## Effects and actor-to-actor delivery

`emit` creates a staged effect:

Typed applications can generate [actor-specific RBS signatures](development.md#actor-specific-dispatch-signatures)
to check callback names and staged `schedule`/`transmit` calls without changing
their Ruby syntax. Effect and commit-action registry names remain independent.

```ruby
emit(
  :charge_payment,
  payment_id:,
  amount_cents: total_cents,
  on_success: :payment_charged,
  on_failure: :payment_failed
)
```

An effect handler receives JSON arguments plus an effect context. Outcome messages include effect ID and a safe result or error summary.

Actor code sends to another actor through a staged outbox:

```ruby
send_to(InventoryActor.ref("sku-123")).reserve(order_id: id, quantity: 2)
```

The source actor commit never waits for the target. The outbox worker allocates the target's sequence after source commit. There is no global order across actors.

## Registering effect and commit-action handlers

Register an effect handler during application boot. The stable effect ID is the
idempotency key for the provider call:

```ruby
SolidObjects.register_effect(:charge_payment) do |arguments, context|
  Payments.charge(
    idempotency_key: context.id,
    payment_id: arguments.fetch("payment_id"),
    amount_cents: arguments.fetch("amount_cents")
  )
end
```

A success callback receives `effect_id:`, the originally staged `arguments:`,
and `result:`. A failure callback receives `effect_id:`, `arguments:`, and
`error:`, so an actor can correlate concurrent effects without storing a
separate callback ledger.

### Typing your on_failure handler

The gem ships `SolidObjects::effect_error`,
`SolidObjects::effect_failure_payload[Arguments]`, and
`SolidObjects::effect_success_payload[Arguments, Result]` as public RBS aliases.
They describe the existing string-keyed hashes; they are not Ruby wrapper classes.
See [signature loading](development.md#public-effect-payload-signatures) for Steep setup.

For an actor with `generation` and `status` attributes, declare the callback keywords
in the application's RBS:

```rbs
class ChatRun < SolidObjects::Actor
  type run_arguments = { "generation" => Integer }
  def fail_turn: (effect_id: String, arguments: run_arguments, error: SolidObjects::effect_error) -> void
end
```

```ruby
def fail_turn(effect_id:, arguments:, error:)
  return unless arguments["generation"] == generation

  self.status = "failed"
end
```

Record access with `arguments["generation"]` retains its declared `Integer` type.
The callback receives top-level keywords, while nested arguments and error keys
remain strings. The failure envelope requires `"effect_id"`, `"arguments"`, and
`"error"`; the success envelope replaces `"error"` with `"result"`. Empty original
arguments remain `{}`, and a success result may be `nil` or any supported JSON value.
Ruby errors contain `"class"` (`String?`, including anonymous exception classes),
`"message"` (`String`, limited to 8,192 bytes), and `"backtrace"` (`Array[String]`,
limited to 50 entries and possibly empty).

Applications supply the generic argument/result types to describe their serialized
JSON values. These aliases do not infer or validate independently registered effect
handlers. Their type parameters are deliberately unconstrained: Ruby serialization
accepts and normalizes values such as symbols, and RBS cannot express that conversion
as a generic bound. The constructors and consumer fixtures are checked with strict
Steep diagnostics. JavaScript exposes equivalent contracts with its existing
camelCase ID and `{ name, message }` error shape in
[solid-objects-js#47](https://github.com/cardmagic/solid-objects-js/issues/47).

A commit action is registered the same way and runs inside the short fenced
transaction:

```ruby
SolidObjects.register_commit_action(:complete_attempt) do |arguments, context|
  AssessmentAttempt.find(arguments.fetch("attempt_id")).update!(
    score: arguments.fetch("score"),
    actor_message_id: context.message_id
  )
end
```

Commit actions require Solid Objects and `ActiveRecord::Base` to share one
connection pool, and may be invoked again after a database rollback, so keep
them deterministic, bounded, and database-only. When Solid Objects uses a
separate actor database, use `emit` and an idempotent effect consumer instead;
two databases cannot share one transaction.

An Active Job enqueue is database-only work only when the queue writes the job
row through the turn's connection. A `SomeJob.perform_later` call in a commit
action is not database-only when the Active Job backend stores jobs in another
database, in Redis, or in memory. Rails 8 configures Solid Queue on a separate
database by default. That job row commits or rolls back on its own: a turn that
rolls back and runs again can leave the job queued, and a turn that commits can
lose the job. Use `emit` with an idempotent effect consumer for that work.

When a commit action enqueues a job and the queue does not write it through the
turn's connection, Solid Objects logs a warning through
`SolidObjects.configuration.logger`. The warning names the commit action and
the job class, and it appears once for each pair in a process. It does not stop
the turn or the enqueue. A job that Rails defers with
`enqueue_after_transaction_commit` is reported too: Rails sends it to the queue
after the turn commits, so a process that stops after the commit can lose it.

The check counts every write through the turn's connection while Active Job
enqueues the job. A `before_enqueue` or `around_enqueue` callback that writes an
application record through that connection hides the warning, although the job
row is still outside the turn's transaction.


## Reminders

A reminder record contains actor identity, a reminder name, target message, JSON arguments, next run time, optional interval, status, and occurrence counter.

```ruby
schedule(at: 30.minutes.from_now).expire
```

Reminders are keyed by `(actor, reminder name)`, enforced by a unique index on `(instance_id, name)`. `schedule` is therefore an upsert: scheduling a name that is already armed moves that alarm instead of adding another, so re-arming is safe from a handler that may run more than once. An actor needing several pending items should arm one alarm for the earliest and drain everything due when it fires, rather than one alarm per item; the [reminders guide](reminders.md#one-alarm-for-a-whole-queue) shows that pattern. A move that changes `next_run_at` emits `solid_objects.reminder.replaced`, because the replacement is otherwise indistinguishable from a first schedule.

When due, the scheduler locks the source instance and creates a normal mailbox
row with an idempotency key derived from reminder ID and occurrence. The
mailbox insert and reminder advancement commit atomically. The mailbox provides
sequential processing and ordinary retry behavior.

Solid Objects persists each occurrence by its mailbox row. Unlike Orleans reminders, an outage does not intentionally discard a due occurrence unless the reminder opts into `:skip`. Recurring catch-up is configurable:

- `:latest` enqueues the current occurrence and advances beyond the current time.
- `:all` enqueues one occurrence per scheduler pass and advances one interval, allowing bounded catch-up through ordinary scheduler work.
- `:skip` enqueues an occurrence only while no later aligned time has passed. Otherwise it enqueues nothing and advances beyond the current time, dropping the missed occurrences.

### Schedule reconciliation

Durable reminders are alarms, and an alarm can be lost at the application level even while the database and actor state remain healthy. A reminder callback may dead-letter, a handler may fail to schedule its successor, or a signup/configuration path may never enqueue the first message. Unlike a periodic full sweep, a self-scheduling actor can then remain silently inert forever.

Applications with self-scheduling actors should run a lower-frequency reconciliation job. The reconciler may read actor state and report drift, but it never writes actor state directly. Every repair is a normal authorized `async` invocation, so the actor decides whether the transition is still necessary and all ordering, lease, fencing, and audit rules remain intact.

`SolidObjects::Instance` exposes batchable read relations:

- `.active(actor_type:)`
- `.without_pending_work(quiet_for:)`, excluding actors with ready messages, claimed messages, or scheduled reminders
- `.orphaned(actor_type:, owner:)`, comparing actor IDs with the owner relation's primary key

The expected drift categories are actors with a lost alarm, missing actors for live owners, configuration drift, and actors whose owners were deleted. Suspended actors should be reported rather than automatically resumed unless the application defines a separate, deliberately slower recovery policy. Reconciliation metrics are the primary diagnostic: revived actors should be treated as evidence of lost alarms, while persistent bootstrap, reconfiguration, or orphan counts point to lifecycle bugs.

Bulk repair updates to `solid_objects_instances` are forbidden. They bypass activation ownership and fencing and can overwrite a concurrently committed actor state. Direct reads are observational; writes go through actor messages.

Large repairs use `async(available_at: ...).repair(...)` to spread work over an application-defined dispatch window. The durable message records the requested availability and ready membership drives the hot polling query. This prevents reconciliation from flooding mailboxes and starving normal traffic.

## Realtime integration

`solid_object` performs an authorized state read for initial rendering and
emits:

- A stable scope DOM ID derived from actor type and a SHA-256 digest of actor ID
- One Turbo Cable subscription element for the actor
- Stable child target IDs for values and components
- A signed actor token used by the channel subscription
- Signed component registrations containing a conventional component name,
  optional string or integer key, JSON locals, explicit observable
  dependencies, refresh strategy, the initial actor incarnation/revision, and
  a same-origin engine refresh path

```erb
<%= solid_object @room do |room| %>
  Present: <%= room.presence %>
  <% @players.each do |player| %>
    <%= room.component :player,
      key: player.id,
      observes: :players,
      locals: { player_id: player.id },
      refresh: :morph %>
  <% end %>
<% end %>
```

The signed token proves integrity, not authorization. `ActorChannel#subscribed` verifies the token, resolves the registered actor type, invokes `authorize_subscription`, and only then streams.

Scalar observable calls remain direct escaped Turbo replacements. A reactive
component resolves only `actors/<actor_class>/_<component>`, receives its
declared observables and signed locals as frozen Ruby values, and cannot read
raw state or a dependency it did not declare. Repeated component names use a
keyed digest in the DOM identity, subscription revision map, and duplicate
check. A static initial-only component can still use a server-selected
explicit partial; a reactive component cannot.

Broadcast replacements happen after the actor transaction commits because only
a committed broadcast outbox row can be delivered. Multiple scalar values and
components share the same Action Cable connection and one actor subscription.
One outbox row still exists per changed observable.

The shared stream contains invalidation metadata and scalar HTML only for the
scalar targets signed into that scope's stream token. Component-only
dependencies do not send their values to the browser, and the stream never
contains personalized component HTML. For each subscription, `ActorChannel`
matches the changed observable to registered component dependencies. It
coalesces multiple dependencies at the same message sequence and drops older
revision pairs independently for every component name and key pair. A default
component invalidation replaces its stable target with a Turbo Frame whose
source is the signed engine endpoint. A morph invalidation appends a temporary
gem-owned refresh element carrying the same signed URL.

The browser then makes an ordinary cookie-bearing HTTP request. The engine
controller derives a request-specific context through
`component_authorization_context`, calls `authorize_query` for the component
name and every declared dependency with the signed key and locals as
authorization arguments, renders the host partial from a new committed
snapshot, and returns `private, no-store` HTML. Subscribers to the same actor
can therefore receive different HTML without sharing it through Cable or the
database.

Each channel subscription transmits current scalar replacements and compares
each component's signed initial revision against the latest committed
`(instance_id, state_revision)` pair, including after reconnect. Missing a
broadcast therefore creates temporary staleness, not permanent divergence.
The instance primary key distinguishes destroy-and-recreate incarnations.
Replace refreshes detach an older in-flight frame. Morph refreshes abort a
superseded fetch for the same target, re-read the current DOM target after the
response arrives, compare monotonic revision pairs, and apply authorized HTML
through Turbo's scoped morph operation only when it is newer.

## Authorization

Configuration provides five explicit policies:

- `authorize_message`
- `authorize_query`
- `authorize_destroy`
- `authorize_subscription`
- `authorize_administration`

Each receives a request context, actor type, actor ID, and relevant operation
details. A host can set request context using an isolated execution-state
carrier. Internal runtime deliveries carry a system context that is separately
recognizable.

No controller, channel, or administrative command treats an actor ID, message ID, request ID, or signed stream name as authorization.

Initial component rendering, Cable subscription, and request-time component
refresh deliberately use different authorization contexts. Signed component
tokens constrain actor identity, component convention, optional key and
locals, dependencies, refresh method, revision, and same-origin refresh path
but never grant access. Keys and locals are browser-visible integrity-protected
inputs, not encrypted capabilities.

Actor IDs are bounded UTF-8 strings and never become constant names, SQL identifiers, file paths, or raw stream names.

## Serialization

The default JSON serializer accepts:

- `nil`
- booleans
- finite numbers
- UTF-8 strings
- arrays
- objects with string or symbol keys that normalize uniquely to strings

It rejects arbitrary Ruby objects, non-finite floats, duplicate keys after normalization, excessive nesting, and values over configured byte limits.

Separate size limits exist for:

- Actor ID
- Message arguments
- Message results
- Actor state
- Effect arguments and results
- Reminder arguments
- Error backtraces

The initial release has one strict JSON serializer and no arbitrary object coercion. Versioned serializer extension points are roadmap work. Unsafe `Marshal` is not used.

## State migration and rolling deployment

An actor defines:

```ruby
state_version 2

migrate_state from: 1, to: 2 do |state|
  state["currency"] ||= "USD"
  state
end
```

Activation applies each step in order. Missing steps, cycles, non-JSON output, or stored versions newer than code fail activation.
Migration code is subject to the same application-write guard as handlers.

Refusing newer stored state is a runtime invariant, not an operator recommendation. The worker does not invoke lifecycle hooks or message code when `stored_state_version > actor_class.state_version`.

Rolling deployment rules:

1. Additive code that reads old and new state can roll normally.
2. A new worker may migrate and persist state only if old workers can still read that representation.
3. If old code cannot read new state, drain old workers before enabling the migration.
4. A worker seeing a newer state version fails fast rather than guessing.
5. Actor message and observable names removed in a release must remain accepted until old queued messages and broadcast rows are drained or migrated.
6. Additive, backward-readable representation changes need no version bump.
7. Destructive changes use expand/contract releases.
8. Published actor migration steps are never squashed because dormant actors can retain old state indefinitely.

Process metadata exposes runtime and application version so operators can find mixed fleets.

## Backpressure

### Maximum mailbox length

Enqueue counts unfinished rows under the locked actor instance and rejects with `MailboxFull` above the configured limit. System outcome messages may have a reserved allowance to avoid deadlocking workflows.

### Per-actor rate limits

This runtime supplies the mailbox cap. Distributed token buckets and time-window counters are not planned here, because a request-path limiter is hot and loss-tolerant while every invocation writes one permanent message row. Solid Objects Pro answers that shape with grouped and ephemeral operations, which [fit](fit.md) describes.

### Global enqueue limits

Global admission hooks are not implemented and are not planned here, for the same reason as per-actor rate limits. A strict global counter would also be a contention hotspot. Reject on database health or application policy in front of the actor instead.

### Payload size

Serialization validates byte size before enqueue and before commit. The configured database remains the final storage boundary.

### Slow messages

Instrumentation records execution duration. Lease renewal prevents ordinary long turns from being stolen. The pass-duration budget is checked between messages and does not preempt a running handler. Ruby code cannot be safely preempted in-process; hard termination requires process isolation.

### Hot actors and fairness

Bounded messages and activation duration force a yield. Candidate order prefers the actor whose executable membership has waited longest, and yielded due memberships move behind already-waiting work. Per-actor sequentiality means one hot actor has a natural single-actor throughput ceiling.

### Poison messages

Backoff and a retry limit prevent tight loops. The poison message blocks its actor until dead-lettered, then later messages continue.

### Handler redelivery

Ordered processing does not prevent repeated execution. A handler can run, lose its lease before commit, and run again. Logical transitions must guard on durable state:

```ruby
def launch
  return if status == "launched"

  self.status = "launched"
  emit :launch_vehicle, launch_id: actor_id
end
```

The guard makes the state transition repeatable. The outbox commits atomically with state, and the external consumer still deduplicates by the stable effect ID.

## Deactivation

An activation becomes idle when it has no due earliest message and no turn in flight. It can remain cached for the configured idle timeout while its lease is renewed. It is released when the idle timeout is reached or the pass budget forces a fairness yield. Separate cache-pressure eviction is not implemented.

Graceful release conditionally clears owner and expiration only if the generation still matches. Expired leases need no explicit cleanup before another worker claims them.

`on_deactivate` is best effort and nondurable. It may not run on crash and cannot be the source of a correctness requirement.
A failing hook is logged and instrumented as
`solid_objects.activation.deactivation_failed`; lease release is still
attempted and a committed synchronous result is preserved.

## Retention

Terminal messages and stopped process rows have configurable bounded pruning.
Actor instances never expire by default. Types listed in
`instance_retention_by_actor_type` become eligible after their idle cutoff only
when they are unowned, unpaused, and have no ready/claimed work, scheduled
reminder, unfinished or dead outbox, or dead letter. The pruner locks and
rechecks each candidate before cascading deletion. All pruning commands
preview by default and require administration authorization.

## Advisory locks

PostgreSQL session-level advisory locks and MySQL named locks are not used for activations because they:

- Pin a database connection
- Couple actor lifetime to one session
- Do not persist a fencing generation
- Consume backend lock-manager resources

PostgreSQL transaction-level advisory locks may be used for optional singleton maintenance tasks, but portable row or write transactions and unique constraints are preferred when a durable record already exists.

## Transaction map

| Operation | One transaction |
| --- | --- |
| Create actor and allocate message sequence | Instance insert/lock, sequence increment, durable message and ready-membership inserts |
| Claim activation | Backend claim transaction, generation increment, owner and expiry |
| Claim next message | Move ready membership to claimed membership conditioned on lease |
| Successful message commit | Fenced state and monotonic revision, durable message result, claimed-membership deletion, effects, reminders, actor outbox, broadcasts |
| Failed message attempt | Conditional error, claimed deletion, ready reinsertion or dead letter |
| Renew or release lease | Conditional instance update |
| Destroy actor | Instance identity lock and cascading delete of state, mailbox, reminders, and outboxes |
| Deliver reminder occurrence | Source instance lock, mailbox enqueue, and reminder advance, with a stable occurrence idempotency key |
| Claim outbox batch | Backend claim transaction and delivery ownership |
| Record outbox outcome | Success or retry/dead status |

Actor code and external network effects are never executed inside these transactions.

## Database-dependent implementations

The semantic guarantees are common, but their coordination implementations differ:

| Capability | PostgreSQL | MySQL InnoDB | SQLite |
| --- | --- | --- | --- |
| Concurrent claim | `FOR UPDATE SKIP LOCKED` | `FOR UPDATE SKIP LOCKED` | Serialized `BEGIN IMMEDIATE` |
| JSON state | JSONB | JSON | Rails JSON type |
| Executable-work indexes | Ready/claimed membership tables | Ready/claimed membership tables | Ready/claimed membership tables |
| Write isolation | Row locks and MVCC | InnoDB row/next-key locks and MVCC | One writer, serializable writes |
| Sync contention deadline | Transaction lock and statement timeouts | Execution timeout and one-second-granularity InnoDB lock timeout | Busy timeout |
| Lease clock | Database current time | Database current time | Database current time |

All backends use unique identity and sequence constraints, short transactions, and conditional owner/generation/expiry fencing. Passing one backend's suite is not evidence for another.

## Answers to required correctness questions

1. **How is a per-actor sequence allocated safely?** The instance row is created uniquely, locked in the enqueue transaction, incremented, and the message inserted under a unique actor/sequence index.
2. **How is one valid activation guaranteed?** Claim atomically changes owner, creates a unique activation token, and increments generation on one locked instance row. Only the matching unexpired owner/token/generation can commit.
3. **How are stale writes rejected?** Every commit verifies owner, activation token, generation, and database-time expiration.
4. **What if a worker dies during execution?** No actor transaction remains open. After lease expiry, a new generation retries the uncommitted message.
5. **What if it dies after commit but before acknowledgement?** Completion and state are already durable, so the new activation skips that message.
6. **How are external effects retry-safe?** Effects are inserted atomically into an outbox and use a stable effect ID for handler idempotency.
7. **How are messages ordered?** Explicit per-actor sequence, earliest unfinished first.
8. **Can failed messages block later messages?** Yes, while retryable. Dead-lettering unblocks later messages.
9. **How are poison messages handled?** Bounded retries, backoff, dead letter, operator inspection and tail retry.
10. **How are hot actors prevented from monopolizing workers?** Message and duration budgets plus earliest-waiting membership scheduling and hot-actor yield.
11. **How are actors deactivated?** Idle cache timeout or eviction, best-effort hook, conditional lease release.
12. **How are leases renewed?** Conditional database update by instance, owner, generation, and unexpired lease.
13. **How does graceful shutdown work?** Stop claims, finish current turn within timeout, release cached leases, stop heartbeat, mark process stopped.
14. **How does synchronous invocation work across processes?** The caller first tries to claim and execute the actor locally. If another process owns it, a wake-up adapter prompts a durable result query and bounded polling remains the fallback.
15. **What happens after caller timeout?** A committed message continues and its eventual result can be recovered with the timeout's authorized message reference, or with `find_by` from the request id or the idempotency key when that reference is gone. An enqueue timeout leaves no message. Running Ruby code is not preempted.
16. **How are results cleaned up?** `prune_messages` deletes eligible terminal history in bounded batches after global or per-actor retention. It previews by default and preserves live work, dead letters, retry links, and unfinished outboxes.
17. **How are large mailboxes managed?** The implemented controls are the per-actor mailbox cap, payload caps, and fair activation yields. Rate and global admission controls are not planned here; Solid Objects Pro answers that shape.
18. **How are completed messages pruned?** Operators schedule the dry-run-reviewed `prune_messages --execute` command. Solid Objects does not run deletion automatically.
19. **How are state migrations performed?** Explicit one-step actor migrations on activation, persisted only with a successful fenced commit.
20. **What happens during rolling deploys?** Newer state can make old workers incompatible; deploys must preserve backward readability or drain old workers.
21. **How are subscriptions authorized?** Verify signed identity, resolve registered type, invoke host authorization, then stream.
22. **How are lost broadcasts recovered?** Current-state scalar replacement and authorized component refresh after reconnect; durable outbox retries server delivery.
23. **How are actor-to-actor cycles handled?** Synchronous actor waits are rejected; asynchronous request/result messages avoid call-stack cycles.
24. **Which operations are transactional?** The transaction map above lists every atomic boundary. Actor code and external I/O are outside; registered same-pool commit actions execute inside the fenced state/message transaction.
25. **Which guarantees depend on PostgreSQL?** None of the public semantics are PostgreSQL-only. PostgreSQL and MySQL depend on row-lock claiming; SQLite depends on serialized write transactions. Each backend's guarantee depends on its adapter-specific integration tests.
