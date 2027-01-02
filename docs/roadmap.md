# Roadmap

## Implemented and tested

- Portable telemetry with a shared JSON schema, metric samples, isolated observer
  callbacks, bounded authorized actor diagnostics, and matching timeout wait
  reasons and activation metadata. Both test suites check the attribute keys of
  each core SQL event against `compatibility/telemetry-events.json`. See
  [observability](observability.md).

- Rails engine, install generator, migration, and CLI
- A no-edit first run: the `solid_objects:ticket_demo` generator writes the
  README `TicketSale` actor, demo-only grants for `TicketSale` messages and
  queries, and a task that prints checked hold results on a new event. In CI,
  `bundle exec rake quickstart` runs the generator once and then the task two times
  in a new `rails new --minimal` SQLite application with the built gem. It does not
  check PostgreSQL, MySQL, or Rails versions other than the one `rails new`
  resolves.
- A stable public API from version 1.0, with the limits in
  [versioning](versioning.md)
- A turn that calls `schedule` and then calls no operation on the result fails
  with `ScheduleWithoutOperation`, which is not retried, matching JavaScript.
  Before 1.0 such a call stored no reminder and gave no error. The projection
  guard counts such a call in an observable as staged work, so that turn fails
  with `QueryMutatedState`.
- A `json` check in `solid_objects:doctor` and a warning during the boot, for
  the `json` gem 3.x on an Active Support release that cannot decode with it.
  The check decodes one document and does not compare version numbers. This
  surface is Rails-only.
- Explicit actor registry, references, JSON state, and state migrations
- Queries, observable projections, and personalized payloads reject state mutation
  and staged durable work with `QueryMutatedState`, matching JavaScript. Query
  and observable violations fail terminally; a payload violation is confined to
  that payload. Shared JSON fixtures preserve reserved property names as ordinary
  data in both runtimes.
- Fluent direct synchronous RPC, configured `sync`, and durable `async`
- Durable message history plus ready/claimed membership tables
- Concurrent sequence allocation and actor creation. An enqueue finds the
  instance row with an unlocked read, then locks that row by its primary key.
  A steady-state enqueue writes no instance row, and issues 10 statements
  instead of 12. Concurrent creation causes no deadlock on SQLite, PostgreSQL,
  or MySQL. MySQL needs a shared read after a duplicate key, because it uses
  repeatable read. The tests count statements, and do not measure latency.
  Concurrent enqueues with one idempotency key return the one message on all
  three adapters. The exception is a call inside a caller transaction on
  MySQL: its retry reads the same snapshot, so it can raise
  `ActiveRecord::RecordNotUnique`. No second message is stored.
- Activation leases, renewal between turns as well as in the renewal thread,
  unique activation tokens, generations, and
  fenced commits. Interrupted first attempts recover immediately; repeated
  interruptions use durable retry delays from total claim attempts minus one,
  preserving mailbox order and progress for other actors. Lease loss emits
  `activation.lost` with the message ID and attempt, including losses while
  saving a handler failure or rejection. There is no hard retry cap;
  applications needing one must impose a stopping policy. `bundle exec rake
  fencing` runs two `solid_objects start` processes on one SQLite file. It
  pauses the first process past its lease with `SIGSTOP`, and checks that its
  late commit raises `LostActivation` and that the actor state shows one
  committed application of each message. It does not measure PostgreSQL or
  MySQL timing.
- Bounded activation passes, idle cache, hot-actor yield, and process records
- An opt-in idle supervisor. `solid_objects start --idle` or
  `allow_idle_supervisor` lets a process start with all four role counts at
  zero and stay up until `INT` or `TERM`. Child-process tests on SQLite check
  that it claims no due message, reminder, effect, or broadcast, that it still
  runs retention and redrive, and that it exits with status 0. They do not run
  on PostgreSQL or MySQL.
- At-least-once retries, terminal domain rejection, strict poison ordering,
  dead letters, and tail retry
- Transactional effects with success/failure actor messages carrying the
  originally staged arguments for callback correlation
- Stable `emit` handles and opted-in abandoned effect retirement coordinated
  with effect claims, with atomic recovery/status mailbox notifications and
  per-effect extending heartbeat timeouts and heartbeats throughout long-running
  effect handlers. See [effect recovery](effect-recovery.md)
  for the SQL lock protocol, retention boundary, and external idempotency limit.
- Public RBS effect success/failure envelopes and error records, checked against
  the runtime constructors and a packaged consumer with strict Steep diagnostics
- Actor-to-actor asynchronous outbox delivery. Effects and broadcasts use
  portable status rows with polling indexes and database check constraints on
  status, which works on SQLite, PostgreSQL, and MySQL 8.0.16 or newer using
  InnoDB. MySQL 8.0.0 through 8.0.15 parse those constraints without enforcing
  them. Aurora MySQL 3 reports a MySQL 8.0-compatible version and enforces them.
  A future version may add narrow ready/claimed membership tables for very
  large outboxes, as messages already have
- One-shot and recurring reminders with `:latest` or `:all` catch-up, exercised
  through a real `solid_objects start` worker as well as in process. They were
  listed here while broken in that worker: the scheduler reached a constant the
  caller path happened to load, so reminders never fired in production and
  every in-process test still passed
- Reminder cancellation and reading. `schedule` returns a durable handle,
  `unschedule` and `unschedule_all` cancel by name, key, or handle, and
  `reminder` and `reminders` read the schedule. A cancel is an intent, so it
  commits with the state change that decided it. A read applies the intents
  staged so far, so it agrees with what the commit will leave behind. A cancel
  cannot recall an occurrence the scheduler already turned into a message. It
  does pre-empt one the scheduler claimed but has not yet enqueued, and the
  scheduler treats that as ordinary work rather than a failure
- Durable invalidation-only observable broadcasts by default, explicit
  `broadcast: :value` scalar Turbo replacement, keyed ERB components, signed
  component locals, and authorized replace or morph refresh. Default
  observables retain component change detection while storing and broadcasting
  no projected value
- Batched component refreshes: components sharing a signed `batch:` collapse to
  one browser request per revision, served as HTML frames in a JSON envelope
- Personalized state payload broadcasts computed per subscriber under that
  subscriber's authorization context, fenced by actor revision, resolved through
  `payload_authorization_context` so the block and `authorize_query` see the
  same subject a controller render passes, and confined so one failing payload
  cannot reject the subscription or stop its siblings. Each payload uses an
  isolated actor from the same committed snapshot, prevents application database
  writes, and enforces the configured `max_payload_bytes` limit
- Reconciliation read APIs
- Installation doctor, authorization reference, fit guide, and legacy-state
  migration cookbook. The doctor names every column that a migration after the
  first adds, so a half-applied migration fails the schema check rather than
  reaching a worker. A test holds the list to that rule
- Database server verification: each adapter reports its version against a
  tested minimum, MySQL confirms Solid Objects tables use InnoDB, and the
  doctor warns rather than refusing to run on an untested server
- Handler Active Record write isolation, same-database commit actions, ambient
  transaction rejection, adapter lock/query deadlines, bounded SQLite lock
  retries outside those deadlines, structured sync timeout diagnostics, and
  result recovery
- Commit-action enqueue warning: when a commit action enqueues an Active Job
  and the queue does not write the job through the turn's connection, the
  logger records one warning for each commit action and job class. Tests use a
  queue adapter that writes to a second SQLite database or through the shared
  pool, the in-memory Active Job test adapter, and, on Rails 7.2 and later, a
  job deferred with `enqueue_after_transaction_commit`. No test runs Solid
  Queue or a Redis queue against it. An enqueue callback that writes through
  the turn's connection hides the warning
- Bounded message/process pruning, actor-type opt-in instance expiration,
  graceful caller shutdown, committed state snapshots, and an opt-in Minitest
  helper that clears every actor-owned table itself rather than relying on the
  database cascade, which a host application may not enforce, and runs due
  reminders against an explicit test time without moving the database clock
- Supervisor role replacement: a role whose thread dies is restarted until
  shutdown is requested, and dead process records plus expired message and
  process history are pruned on their own intervals without an application
  scheduling its own job
- SQLite, PostgreSQL, and MySQL integration suites, with MySQL run against both
  the `mysql2` and `trilogy` clients because an adapter name, a connection
  collation, and an error code name all differ between them
- Opt-in cross-process wake-up on PostgreSQL through `WakeUpAdapters.for`, with
  a listening connection per waiting thread and release on supervisor shutdown
- Opt-in cross-process wake-up on Redis, the option for MySQL applications,
  measured at 103.8 ms to 5.7 ms at p50; the `redis` gem stays outside this
  gem's dependencies
- Inline RBS generation/validation, Steep, Standard Ruby, Solid Queue's exact
  RuboCop policy, and a warning-free Brakeman scan
- Opt-in actor-specific RBS generation for schedule/transmit keyword arguments
  and effect callback names, using application declarations and checked consumer
  fixtures. Dynamic names remain an explicit escape hatch; complete reference
  typing and actor-specific RBI generation are separate work
- Compatibility CI across the supported span: Ruby 3.3, 3.4, and 4.0 against
  Rails 7.1, 7.2, 8.0, and 8.1, pinned through `RAILS_VERSION` so the advertised
  range is verified rather than assumed. The compatibility job runs SQLite only;
  the PostgreSQL and MySQL jobs run on the newest Rails, so adapter behavior on
  Rails 7.1 and 7.2 is unmeasured against those servers. Rails 7.0 is out of
  range because its SQLite adapter requires `sqlite3 ~> 1.4`, and this gem needs
  the busy-handler control that arrived in `sqlite3` 2.x
- The transmit family, both sides. `SolidObjects::Transmission.receive` is
  the ingest: envelope validation, actor type resolution with a per-call
  `resolve_actor_type:` escape hatch, and an internal idempotent enqueue
  keyed `transmit:<effectId>`. `Actor#transmit` and
  `SolidObjects.register_transmit` are the staging side: a transactional
  `solid-objects.transmit` effect and a drain that delivers every
  undelivered sibling for the actor up to the claimed effect's mailbox
  sequence, oldest first, so per-actor order survives a failed delivery.
  The wire contract is pinned by golden fixtures in
  `compatibility/transmit-envelopes.json`. The engine mounts
  `POST /solid_objects/transmit` behind a deny-by-default
  `authorize_transmission` policy with a configurable actor type resolver.
  Bidirectional replication as a declared surface, with echo suppression,
  is not implemented
- A JavaScript suite covering every browser module, run in CI with Node's test
  runner and jsdom, plus a browser suite running the same modules against real
  Chromium and a real Turbo build, with every GitHub Actions reference pinned to
  a commit SHA. The browser suite covers the reconnect burst: convergence of
  batched and unbatched components, an inert replay of an applied revision,
  cancellation of the request left in flight by the drop, incarnation ordering
  after a destroy and recreate, and payload delivery exactly once per revision
- Authorized message-reference reads recheck the original operation and arguments,
  return immutable JSON results for every delivery mode, and raise terminal errors
  from `result` while `outcome` exposes them as data.
- Result lookup by request ID and by idempotency key, authorized with the hook
  the original call ran and against the stored operation and arguments. An
  actor remembers the idempotency keys of its own last `retained_idempotency_keys`
  finished turns, written in the instance row the executor updates anyway, so a
  lookup by key raises `MessagePruned` for a message that retention removed and
  answers `nil` for a message that never existed. A lookup by request ID cannot
  make that distinction, because the runtime generates a request ID and no
  actor remembers one. Pruned lookups retain the original arguments for authorization
  within the byte limit; older entries without arguments answer `nil`

## Partially implemented

- Wake-up strategy: in-process signaling, durable polling, injection, and
  cross-process adapters for PostgreSQL and Redis are implemented and tested.
  Selection is automatic. `config.wake_up_adapter` defaults to `:automatic` and
  prefers a configured Redis URL, then PostgreSQL notifications, then polling,
  so an application that configures nothing no longer polls on PostgreSQL. An
  adapter removes the one-second floor, measured before adaptive polling at
  103.7 ms to 2.9 ms at p50 on PostgreSQL and 103.8 ms to 5.7 ms on Redis. Each
  carries a cost that selection now states rather than hides: the PostgreSQL
  adapter opens a connection per waiting thread outside the pool and adds one
  `NOTIFY` per enqueue, and Redis is not a dependency of this gem.
  `LISTEN` does not survive a transaction-pooling proxy such as PgBouncer, so
  selection listens, sends one `NOTIFY` from a second connection, and waits for
  it to arrive. A probe that does not deliver falls back to polling and warns
  once, as does a requested adapter the environment cannot provide, so a
  downgrade is recorded rather than hidden.
  `SolidObjects.wake_up.capability` reports the adapter, whether it crosses
  processes, its floor, and why, and the doctor shows the same record.
  MySQL still polls. It has no notification channel, and no MySQL notifier has
  been measured against polling on the same hardware, so none is shipped.
- Realtime: scalar and dependency-driven keyed ERB component replacement or
  morphing, personalized refresh authorization, revision fencing, coalescing,
  reconnect convergence, batched refreshes, and personalized state payloads are
  implemented; application-directed Turbo append intents are not. Batch
  coalescing happens in the browser rather than the broadcast executor, so one
  commit still sends one Action Cable message per changed observable even
  though it costs one browser request. Reconnect convergence previously
  bypassed batching entirely, issuing one request per stale component at the
  moment a restart reconnects every client at once; it now shares the batching
  the live invalidation path uses. Payload delivery over Action Cable was
  untested end to end, which is how a raising payload block came to reject the
  subscription; it is now covered and confined, and the payload authorization
  context is resolved through `payload_authorization_context` rather than
  handing the block a raw Cable connection. Actor registration in a web process
  was assumed rather than arranged: an actor registered only as a side effect
  of its class loading, and only the worker CLI loaded the host's `app/actors`,
  so a lazily loading web process rejected subscriptions for actors it could
  serve until some earlier request happened to load the class. The engine now
  loads them in every process, and a rejected subscription reports which
  condition caused it instead of closing the socket silently.
- Backpressure: mailbox/payload/state/result caps and fair yields exist;
  distributed per-actor rate limits, global admission control, and
  cache-capacity eviction are not planned here. They are hot, request-path, and
  loss-tolerant, so one durable ordered message per check is the wrong shape,
  which [fit](fit.md) already says. Solid Objects Pro answers them with grouped
  and ephemeral operations. The
  state cap is a limit rather than an operating point. `max_state_bytes`
  defaults to 5 MB, and committed throughput measured on SQLite falls about 53
  times between an empty state and 1 MB of state, which `docs/benchmarks.md`
  records. A soft `warn_state_bytes` threshold, 64 KB by default, now
  reports each commit above it as `solid_objects.state.large`. The hard default
  stays at 5 MB, because lowering it would break an application whose actors
  already exceed a lower value; a major release can lower it from the measured
  curve.
- Administration: `SolidObjects::Web` is a mountable Rack dashboard covering
  instances, mailbox, reminders, effects, broadcasts, dead letters, and
  processes, with actor-type and actor-id filtering, status filters, paging, a
  polled stats endpoint, Chart.js charts, and extension registration. The chart
  library is fetched from a CDN with a subresource integrity hash, which a
  deployment without outbound network access must replace with a vendored copy
  or turn off. Every route declares its
  own administration policy and a route declared without one raises at load
  time, so the deny-by-default posture is enforced by construction rather than
  by remembering to add a check. It changes only five things: an idempotent
  dead letter retry, a redrive, instance pause/resume, confirmed instance
  destruction, and re-arming paused reminders. Retry covers all three kinds.
  `SolidObjects.dead_letters` keeps
  its message meaning and answers `effects` and `broadcasts`, so a dead
  effect or broadcast returns to pending through an API rather than an
  operator's `UPDATE`, and a dead transmit effect is no longer a lost replay.
  `SolidObjects.reminders` lists reminders and re-arms a paused one through
  the same policy, so a reminder the scheduler paused for an operation the
  actor no longer declares returns to scheduled through an API rather than an
  operator's `UPDATE`. `redrive` moves a whole scope as a durable task that
  is idempotent over its filters, cancellable, and advanced in bounded
  batches by the supervisor. Every retry, task transition, reminder resume,
  and instance pause or resume that changes its row writes one row to
  `solid_objects_administration_events`, so who pressed what is recorded.
  A confirmed instance destruction writes no administration event row: it
  runs through `SolidObjects.client`, which instruments `actor.destroyed`
  instead. Pause is an operator brake and not a stop, since a pass already in
  flight finishes its turn and a synchronous caller waiting on a paused
  instance times out. `SolidObjects.administration.pause` and `.resume` apply
  the same brake to one actor through the same `pause` and `resume` actions on
  the `instances` resource, and a no-op pause or resume writes no event. The
  dashboard does not yet surface the scopes, redrive, or
  reminder administration; the API does. The page cost was
  reasoned about rather than measured: the summary bar issues a fixed set of
  indexed aggregate queries per page, which is why `HEAD /` exists for uptime
  monitors, but no dashboard latency has been benchmarked against a large
  table.

## Next milestones

1. Broaden deadlock retry classification.
2. Add Turbo append intents. The renderer already emits the `append` action for
   batch refreshes and payload delivery, so what remains is letting an
   application direct one.
3. Expand security scanning beyond the Brakeman scan, such as dependency
   auditing and secret scanning.
4. Benchmark all workloads under documented hardware/database settings and
   publish adapter-specific adoption measurements. Throughput, synchronous
   latency, query counts, and the three reactive delivery paths are measured on
   SQLite; adapter-specific and end-to-end browser measurements are not.

Version 1.0 freezes the public API under [semantic versioning](versioning.md).
It does not complete these hardening milestones. [Versioning](versioning.md)
states what version 1.0 does not claim.
