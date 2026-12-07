# Database schema

The default prefix is `solid_objects_`. It is configurable before models and
migrations load. No partial indexes are used. The table names below omit the
prefix.

## Tables

### `instances`

One row per `(actor_type, actor_id)`. Stores JSON state, state version,
monotonic state revision, next-message sequence, activation
owner/token/expiration/generation, pause state, and lifecycle timestamps. The
owner/token pairing is constrained so one process row cannot make two
concurrent activations appear identical.

`state_revision` advances to the successful message sequence in the same
fenced transaction as state and outboxes. Reactive components compare
`(instance_id, state_revision)` so pruned message history cannot make revisions
regress and destroy-and-recreate produces a new incarnation.

`completed_idempotency_keys` is a JSON list of the idempotency keys of the
actor's last finished turns. Each entry holds the key, the operation, and the
original arguments. `retained_idempotency_keys` (default 64) and
`retained_idempotency_keys_bytes` (default 16 KB) limit the list, and the actor
drops its oldest entries first. After retention deletes a message row,
`reference.find_by(idempotency_key:)` reads this list to tell a pruned message
apart from a key that no caller sent.

Deleting an instance is the actor-incarnation boundary. Foreign keys cascade
the delete through messages, ready and claimed memberships, reminders, effects,
effect recoveries, broadcasts, and dead letters. Reusing the logical identity
creates a new instance primary key with fresh state and message sequence.

Indexes:

- unique identity: enforces one logical actor;
- lease expiration/last claim/ID: operational lease scans and cleanup;
- owner: dead-process cleanup;
- last used/ID: retention and reconciliation.

Instance expiration is disabled unless its actor type has an explicit
retention policy. The pruner uses the last-used index for candidate discovery,
then locks and rechecks that the actor has no owner, mailbox membership,
scheduled reminder, unresolved outbox, or dead letter before deletion.

### `messages`

Durable immutable invocation identity, selected operation, delivery mode, and
arguments plus sequence, attempt count, request/idempotency IDs, result/error,
requested availability, and execution timestamps. A terminal domain rejection stores a structured
code/message/details document and rejection time. The table intentionally has
no status column.

Indexes:

- unique instance/sequence and actor identity/sequence: mailbox order;
- unique request ID: synchronous result lookup;
- unique instance/idempotency key: deduplicated enqueue;
- completion/ID: bounded retention cleanup;
- rejection/ID: bounded rejection inspection and cleanup.

### `ready_messages`

Small hot membership table for due or future work. A row exists only while its
message is ready.

Indexes:

- unique message ID;
- unique instance/sequence;
- availability/instance/sequence polling index.

### `claimed_messages`

Small hot membership table for one message currently owned by an activation.
It records process UUID, unique activation token, activation generation, and
claim time.

Indexes:

- unique message ID;
- unique instance ID, enforcing at most one claimed turn for an actor;
- process/claim time for crash cleanup.

### `reminders`

Durable one-shot or recurring alarm definitions. Unique instance/name makes
rescheduling an actor-owned reminder deterministic, which also means a second
`schedule` under the same name moves that alarm rather than adding one. Status/next-run/ID drives
the due scan. Claim ownership references the process registry. Constraints
limit:

- `interval_seconds` to null for a one-shot reminder, or a positive value;
- `missed_policy` to `latest` (the default), `all`, or `skip`;
- `status` to `scheduled`, `paused`, or `completed`;
- `occurrence` to zero or more.

The missed-work policy applies when a recurring reminder comes due late.
`latest` enqueues one occurrence for the missed ones. `all` enqueues each missed
occurrence. `skip` enqueues none once a later scheduled time has also passed.
[Reminders](reminders.md) describes each policy.

`occurrence` counts how many times the scheduler enqueued the reminder.
`last_run_at` is the scheduler time of the last enqueue, or null before the
first one. `error_class` names the error that paused the reminder, such as an
unknown operation, or is null. A new `schedule` under the same name keeps
`occurrence` and `last_run_at` and clears `error_class`.

### `effects`

Transactional external-effect outbox. It stores stable effect UUID, arguments,
optional actor outcome operations, attempts, claim ownership, result/error, and
completion time. Claim ownership references the process registry.
Status/availability/ID drives delivery; completion/ID drives cleanup.

### `effect_recoveries`

Recovery settings for an effect that an actor emits with `on_recovery:` or
`on_status:`. The runtime adds one row in the same transaction as the effect
row. The primary key is the effect UUID. A row stores the instance reference,
the recovery and status operation names, an optional `recovery_timeout` in
seconds, and `retired_at`.

The runtime retires a processing effect that has a recovery operation when its
claim owner is gone, or when the owner's last heartbeat is older than the
larger of `process_alive_threshold` and `recovery_timeout`. Retirement marks the effect
completed, sets `retired_at`, and enqueues the recovery operation to the actor.
Process deregistration does not return an effect that has a recovery operation
to `pending`. A status check from the actor enqueues the status operation with
the observed outcome.

A constraint keeps `recovery_timeout` null or positive. The instance reference
has an index. The table has no foreign key to `effects`, so retention that
deletes an effect keeps its recovery row until the instance is deleted.

### `broadcasts`

Durable observable-change outbox. The unique message/observable key prevents
duplicate rows for one actor turn. Rows contain `{}` for the default
invalidation-only observable, or the observable JSON value after an explicit
`broadcast: :value` opt-in, plus message/instance references used to derive
invalidation metadata, never personalized rendered HTML. Claim and delivery
indexes support retries and cleanup.

### `dead_letters`

Permanent message failures with original identity/arguments, attempts,
exception summary, bounded backtrace, failure times, and optional retried
message ID.

### `redrives`

One row for each bulk redrive of dead effects or dead broadcasts. The string
primary key starts with `redrive_`. A row stores the kind (`effect` or
`broadcast`), the JSON filters, the status, the count of rows moved, an
optional move limit, the identity of the caller that started it, and start and
finish times.

The supervisor advances each running redrive in batches of
`redrive_batch_size`. A redrive revives only rows that failed before it
started. It ends when no matching row is left or when it reaches its move
limit.

While a redrive runs, `active_scope` holds its kind and a digest of its
filters. A unique index on `active_scope` allows one running redrive for each
kind and filter set, so a second start with the same filters returns the
running redrive. Completion or cancellation sets `active_scope` to null, and
the unique index allows any number of null values.

Constraints limit `status` to `running`, `completed`, or `cancelled`, keep
`moved` zero or more, and keep `move_limit` null or positive.
Status/start/ID orders the scan for running redrives.

### `administration_events`

Audit trail of administration actions. The runtime adds one row for each
dead-letter retry (`dead_letter.retry`) and when a redrive starts, finishes, or
is cancelled (`redrive.start`, `redrive.finish`, `redrive.cancel`). A row
stores the action, the kind (`message`, `effect`, or `broadcast`), the subject
ID, the redrive filters, the identity of the caller, and `occurred_at`. The
identity is the value that `administration_identity` returns, cut to 255
bytes, or null.

The runtime only adds rows. No retention task deletes them.

Indexes:

- occurred at/ID: audit reads in time order;
- kind/subject ID: the history of one dead letter or redrive.

### `processes`

Worker/effect/reminder/broadcast process UUID, kind, hostname, PID, start and
heartbeat times, metadata, graceful shutdown state, and stop times.

## JSON types

PostgreSQL uses JSONB. MySQL uses native JSON. SQLite uses Active Record's JSON
type. Ruby `Marshal` is never used.

## Why membership tables

Completed messages remain useful history, but they never occupy the polling
index. Moving a message between ready and claimed tables makes executable state
physical table membership. The hot indexes stay proportional to live work,
avoid backend-specific partial indexes, and are portable across all supported
databases.

## Cascading destruction

The public `reference.destroy` operation locks the instance row before deleting
it. Eight tables are actor-owned. Each one has a foreign key to `instances`
with cascading deletion:

- `messages`, `reminders`, and `effect_recoveries` reference only the
  instance;
- `ready_messages`, `claimed_messages`, `effects`, `broadcasts`, and
  `dead_letters` also reference their message row, which cascades the delete
  too.

No application-side bulk delete can leave an executable orphan.

Three tables are not actor-owned, and deleting an instance does not change
them:

- `processes` rows remain available for worker lifecycle accounting;
- `redrives` rows describe bulk redrives across actors;
- `administration_events` rows keep the audit trail.

Activation-owner foreign keys use
restrictive deletion so the owner/token check remains enforceable on MySQL;
runtime deregistration clears leases and claims before a process row can be
pruned.
