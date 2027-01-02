# Changelog

## Unreleased

- Completed effects now require a completion timestamp: the new
  `add_solid_objects_effect_checks` migration adds the
  `chk_so_effects_completed_at` check constraint to `solid_objects_effects`
  (`status <> 'completed' OR completed_at IS NOT NULL`), so the database
  rejects a completed effect that has no `completed_at`. Install it with
  `bin/rails solid_objects:install:migrations` and run your usual `db:migrate`
  on existing databases; the migration refuses to apply while completed rows
  lack `completed_at` and reports how many, so those rows can be repaired
  first. MySQL 8.0.16 or newer is required, because MySQL 8.0.0 through 8.0.15
  parse CHECK constraints without enforcing them; the migration refuses those
  servers. Aurora MySQL 3 reports `8.0.mysql_aurora.<release>` and is accepted.
  Effect delivery and recovery retirement
  always set `completed_at`, so only hand-written or corrupted rows can
  violate the constraint. Rolling the migration back removes only this
  constraint.

- `solid_objects send` enqueues one operation on a registered actor from the
  command line, the operator counterpart of `SolidObjects.client.async`:
  `bundle exec solid_objects send ORDER_CART 42 approve --args '{"by":"ada"}'`
  parses `--args` as a JSON object (default `{}`), resolves the actor type
  through the application's registry, and enqueues through the normal client,
  so the deny-by-default `authorize_message` policy still decides whether the
  message is stored. The command prints the enqueued message id, actor type
  and id, operation, and request id as JSON, accepts `--idempotency-key` and
  `--environment`/`-e`, fails with a clear message without enqueueing when
  `--args` is not a JSON object, and exits non-zero with the denial message
  when authorization denies the call.
- `solid_objects snapshot` prints one actor's committed state as JSON from
  the command line, the operator counterpart of `reference.snapshot`:
  `bundle exec solid_objects snapshot ORDER_CART 42` resolves the actor type
  through the application's registry and prints the state object itself with
  string keys, two-space indentation, and a trailing newline, without a
  wrapper. The read goes through the deny-by-default `authorize_query` policy
  as a `__snapshot__` query, so a host that has not enabled queries exits
  non-zero with a denial naming `authorize_query` instead of printing state.
  An actor with no stored instance prints its initial state without creating
  an instance or message, the command accepts `--environment`/`-e`, flag-like
  actor IDs work after `--` (`solid_objects snapshot ORDER_CART -- --shard`),
  and missing, extra, or empty arguments exit non-zero without printing state.
- The operator dashboard can destroy an instance from its instance page,
  matching the destroy action of the solid-objects-js dashboard. The
  `Destroy instance` panel posts to `POST /solid_objects/instances/:id/destroy`
  only after a `Confirm destruction` checkbox is checked: an unchecked submit
  re-renders the page with a `Confirm the destruction to destroy this
  instance` error and status 422, and a confirmed post deletes the instance
  row and everything stored against it — messages, reminders, effects,
  broadcasts, and dead letters — then answers 303 to the instances list. The
  route still runs the deny-by-default `authorize_administration` policy
  (action `destroy` on the `instances` resource) and `SolidObjects.client`
  still runs `authorize_destroy` with the request as the authorization
  context, so a dashboard the policy denies destroy never shows the form and
  a denied destroy answers 403 without touching the instance.
- `SolidObjects.administration.pause` and `SolidObjects.administration.resume`
  hold and release one actor instance from Ruby, the audited counterpart of
  the dashboard's pause and resume buttons, for example
  `SolidObjects.administration.pause(actor_type: "ShoppingCart",
  actor_id: "42", authorization_context: current_admin)`. While an instance is
  paused, activation stops claiming its messages, so async work and the
  messages that due reminders stage stay in the mailbox until resume, and a
  pass already in flight finishes its turn. Both calls go through the
  deny-by-default `authorize_administration` policy with actions `pause` and
  `resume` on the `instances` resource, a changed pause or resume writes one
  `instance.pause` or `instance.resume` row to
  `solid_objects_administration_events`, a no-op writes no event and reports
  `changed: false`, and an unknown instance raises
  `SolidObjects::UnknownInstance`. The actor ID is normalized to a string.
  This matches the `runtime.administration.pause` and
  `runtime.administration.resume` pair of solid-objects-js.
- `bin/rails generate solid_objects:install` now also adds an `AGENTS.md`
  pointer to the agent guide that ships with the gem: it creates `AGENTS.md`
  when the app has none, appends the pointer section when the app already has
  an `AGENTS.md`, and leaves the file unchanged when the pointer is already
  present. The pointer tells coding agents to run `bundle show solid_objects`
  and read `docs/agents.md` inside the installed gem.
- First-run failures now say what to do next. An authorization denial names
  the callback that denied the call and how to allow it, for example `actor
  invocation is not authorized: authorize_message denied the call;
  authorization denies by default, so set configuration.authorize_message in
  SolidObjects.configure`. An unknown actor type explains how to register the
  actor, and the `solid_objects` CLI prints a missing Rails environment or an
  unregistered actor as one concise `solid_objects:` line instead of a
  backtrace.
- Unknown-operation errors now list the operations and queries the actor
  declares. A misspelled or undeclared operation on a reference, through
  `async` or `sync`, or through `SolidObjects.client` raises
  `SolidObjects::UnknownMessage` listing the actor's sorted operations and
  queries, for example `unknown message :incremnt for guidance-counter;
  available operations: increment, reset; available queries: count`. Sending
  a name the actor declares as a query as an operation raises the same error
  saying it is a query and pointing to reading it directly or through
  `reference.sync`, for example `:count is a query; read it with
  reference.count or reference.sync.count`. Ruby's conversion and
  serialization probes (`to_ary`, `to_hash`, ...) still raise `NoMethodError`,
  so implicit conversion and rescue paths are unchanged.
- The `solid_objects` executable answers `solid_objects --version` and
  `solid_objects -v` with the installed gem version and exit status 0, from
  any directory and without a configured Rails application. The flags are
  answered before command dispatch, so they no longer fall through to Thor's
  `Could not find command` error.
- Add `examples/effect_recovery/demo.rb`, a runnable proof for effect
  recovery coordination: an effect left processing by a SIGKILLed effect
  worker is deferred by `request_effect_recovery` while the owner heartbeat
  is fresh, retired through `on_recovery` and `on_status` once the heartbeat
  is stale, and reported `already_retired` on a later check. Run it with
  `bundle exec ruby examples/effect_recovery/demo.rb`.
- Add `examples/transmit_bridge/demo.rb`, a runnable proof for the durable
  bridge between a host application and an actor: a local operation commits
  and stages a `solid-objects.transmit` effect instead of calling the
  receiver inline, an offline backlog of transmit effects drains in
  per-actor order once delivery returns, a replayed envelope is
  deduplicated by the mailbox idempotency key while a changed replay raises
  `SolidObjects::IdempotencyConflict`, a delivery that fails once holds back
  the later envelope for the same actor, and an explicit emit target routes
  a transmission to a different actor. Run it with
  `bundle exec ruby examples/transmit_bridge/demo.rb`.
- The README shows how to install the Claude Code plugin from this repository
  with `/plugin install solid-objects --marketplace cardmagic/solid-objects-ruby`.
  The plugin bundles the solid-objects agent skill, and installing it changes
  no files in your application.

## 1.3.0 - 2026-12-26

- The operator dashboard's Dead letters, Effects, Broadcasts, and Reminders
  pages now filter by actor type and actor ID — `?actor_type=counter&actor_id=one`
  — matched exactly; on Effects, Broadcasts, and Reminders the actor filter
  combines with the page's status filter. The Effects and Broadcasts lists
  also name each row's actor, linked to its instance page. Actor filters
  survive status links, pagination, and the redirect after retrying a dead
  letter. The Instances page keeps its broader actor id substring match.
- `reference.diagnostics` and `bundle exec solid_objects inspect` now report
  claimed mailbox rows separately as `claimed`, and split the outbox into
  `outboxBreakdown` with `effects.pending`, `effects.processing`,
  `broadcasts.pending`, and `broadcasts.processing` summaries, so operators can
  see in-flight activations and a stuck effect or broadcast kind on their own.
  The combined `mailbox` and `outbox` summaries are unchanged, and every
  summary keeps the same `sampled`, `truncated`, and `oldestAgeMilliseconds`
  shape under the per-category limit. This matches the diagnostics breakdown
  of solid-objects-js.
- New `SolidObjects.reminders` administration API, matching the JS runtime's
  `runtime.reminders`: `SolidObjects.reminders.all` lists reminder rows as
  frozen records with `id`, `actor_type`, `actor_id`, `name`, `operation`,
  `next_run_at`, `status`, and `error_class`, filtered by `actor_type:` and
  `status:` and limited to `limit:` rows (100 by default).
  `SolidObjects.reminders.resume(id)` re-arms a paused reminder — one the
  scheduler paused because the actor no longer declared its operation — as
  `"scheduled"` for `run_at:` or now, clears its `error_class` and claim,
  writes one administration event, and wakes the reminder schedulers after
  the commit so it runs again. Resuming a `"scheduled"` reminder changes
  nothing, a `"completed"` one raises `SolidObjects::ReminderNotPaused`, and
  an unknown id raises `SolidObjects::UnknownReminder`. Both calls go
  through the deny-by-default `authorize_administration` policy with actions
  `"inspect"` and `"resume"` on the `"reminders"` resource.
- `SolidObjects::TestHelper#drain_solid_objects` now refuses a
  `max_passes:` that is not a positive integer with an `ArgumentError` of
  "max_passes must be a positive integer". Before, `max_passes: 0` or a
  negative value ran no passes and silently returned 0, so a test could
  assert on state that was never drained, and a non-integer such as `nil`
  raised `NoMethodError` from `Integer#times` instead of a clear argument
  error. The default `1_000` and any positive integer still drain as
  before, matching the `maxPasses` validation of `drain` in
  solid-objects-js.
- `SolidObjects::Worker#run_until_idle` now refuses a `max_passes:` that
  is not a positive integer with an `ArgumentError` of "max_passes must
  be a positive integer". Before, `max_passes: 0` or a negative value ran
  no passes and silently returned 0, so a caller could believe the mailbox
  had been drained when no message was processed, and a non-integer such
  as `nil`, a `Float`, or a `String` raised `NoMethodError` from
  `Integer#times` instead of a clear argument error. The default `1_000`
  and any positive integer still drain as before, matching the `maxTurns`
  validation of `Worker#runUntilIdle` in solid-objects-js.
- The `state_version` actor DSL now refuses a version that is not a
  positive integer with a `SolidObjects::InvalidActor` of "state version
  must be a positive integer" when the actor class is defined. Before, a
  `Float` such as `state_version 1.5` was accepted, the instance row
  stored the truncated integer `1`, and every message to the actor then
  failed at runtime with a `SolidObjects::StateMigrationError` because no
  migration starts at version 1; `Float::INFINITY` was accepted and
  creating the instance failed with a database `NOT NULL` violation; and a
  `String` such as `state_version "2"` raised `NoMethodError` from
  `positive?` instead of a clear error. Zero and negative integers are
  still refused, now with the same "state version must be a positive
  integer" message, and positive integers still work as before, as in
  solid-objects-js, which refuses a non-integer `stateVersion` when the
  actor is defined.
- `solid_objects inspect ACTOR_TYPE ACTOR_ID` prints one actor's
  diagnostics as JSON — incarnation, revision, adapter, mailbox, outbox,
  reminders, retries, and recovery failures — so an operator can triage a
  single actor from the command line, for example
  `bundle exec solid_objects inspect ShoppingCart 42 --limit 20`. The
  command goes through the deny-by-default `authorize_administration`
  policy (action `inspect`, resource `actor_diagnostics`), and `--limit`
  caps how many queued messages per category the report samples
  (integers 1..100, default 100). This matches the `inspect` command of
  solid-objects-js.
- `SolidObjects.dead_letters.all` now accepts optional `actor_type:` and
  `actor_id:` filters, so an operator can triage the dead letters of one
  failing actor without loading every dead letter, for example
  `SolidObjects.dead_letters.all(actor_type: "ShoppingCart", actor_id: "42",
  authorization_context: current_admin)`. Calls with no filters are
  unchanged, and the deny-by-default `authorize_administration` policy still
  applies with filters. This matches the `actorType`/`actorId` filters of
  `runtime.deadLetters.all()` in solid-objects-js.
- `SolidObjects.dead_letters.effects.all` and
  `SolidObjects.dead_letters.broadcasts.all` now take the optional
  `actor_type:` and `actor_id:` filters, so effect and broadcast dead rows
  can be triaged per actor the way message dead letters already could, for
  example `SolidObjects.dead_letters.effects.all(actor_type: "payments",
  authorization_context: current_admin)`. Calls with no filters are
  unchanged, and the deny-by-default `authorize_administration` policy still
  applies with filters.
- `Reference#sync` and `MessageReference#wait` now validate `timeout:`
  before enqueuing or waiting and refuse a bad value with an
  `ArgumentError` of "timeout must be a non-negative finite number of
  seconds". Before, `timeout: Float::NAN` reached the deadline, where the
  enqueue rescue's `(timeout * 1000).round` raised `FloatDomainError`, a
  confusing error unrelated to the bad argument, `timeout: Float::INFINITY`
  built a deadline that never expired so a sync call could wait forever,
  and `timeout: -1` reported a timeout at once instead of refusing the
  argument. The default `5.seconds`, other ActiveSupport durations, plain
  numbers, and `0` still work as before, matching the
  `timeoutMilliseconds` validation in solid-objects-js.
- `Actor#schedule` now refuses a missing or non-time `at:` with an
  `ArgumentError` matching "reminder time must be a time" before it stages
  the reminder. Before, `at: nil` or another non-time value was staged and
  the reminder write failed at the commit with a database error, so the
  message failed or retried instead of reporting a clear argument error at
  the call. `Time`, `Date` and `DateTime` (a subclass of `Date`),
  `ActiveSupport::TimeWithZone`, and a past time are still accepted; a past
  reminder is due immediately and stays valid.
- `SolidObjects::Configuration#validate!` now refuses a non-finite numeric
  setting with an `ArgumentError` of "<setting> must be finite". Before,
  `Float::INFINITY` passed every `positive?` and `negative?` check, and
  `Float::NAN` passed every `negative?` check while the `positive?` checks
  caught it only with a misleading "must be positive" message, so
  `supervisor_monitor_interval = Float::INFINITY`, `retention_interval =
  Float::NAN`, a NaN worker count, or an infinite actor retention override
  reached the timers, sleeps, or Time arithmetic and crashed or silently
  misbehaved at runtime instead of failing during boot validation. Every
  numeric setting `validate!` checks is covered; the actor retention
  overrides refuse a non-finite value with "message retention must be
  finite" or "instance retention must be finite". Finite values, including
  durations such as `1.hour` and `0` where a setting allows zero, are still
  accepted, and a finite invalid value keeps its existing message.
- `Actor#schedule` now refuses a non-finite `every:` with an `ArgumentError`
  before it stages the reminder. Before, `every: Float::INFINITY` passed the
  positive-interval check, because Infinity is positive, and the reminder was
  stored with `interval_seconds = Infinity`. When it came due,
  `ReminderScheduler#run_once` raised `FloatDomainError`, the reminder stayed
  scheduled and due, and every later pass raised again, so the reminder
  scheduler kept failing and the actor's tick never ran. `every: nil` and
  finite intervals, including durations such as `1.hour`, are still accepted,
  and 0, negative, and NaN intervals are still refused with "reminder interval
  must be positive". A non-finite interval is refused with "reminder interval
  must be finite".
- The example application in `examples/application/` now works with its own
  policy. Before, every cart and chat room request failed. The controllers put
  `authorization_context:` in the direct call form, which gives the policy no
  context, so the policy denied each call. Also, `resource :cart` routed to a
  `CartsController` that does not exist. The controllers now call
  `sync(authorization_context: self)`, the cart route names `CartController`,
  and a new `ApplicationController` answers a denied call with 403.
- Documentation only. `docs/operations.md` has a new section, "Choose a
  database layout". Its table says to use SQLite when all processes run on one
  host with one SQLite file. It says to use PostgreSQL or MySQL when the
  processes run on more than one host, or when the SQLite file is on a network
  filesystem, because Rails opens SQLite in WAL mode and WAL needs all
  processes on one host. Each row links the page that states its claim. Step 3
  of `docs/agents.md` links to the new section.
- Documentation only. `docs/authorization.md` has a new section, "Answer a
  denied call in a controller". It shows `rescue_from
  SolidObjects::Unauthorized` with `head :forbidden`, and says that the gem
  does not add this rescue to the host application. Step 5 of
  `docs/agents.md` links to it.
- Documentation only. Step 6 of the agent guide, `docs/agents.md`, now shows
  how one actor sends a message to another actor with
  `send_to(Other.ref(id)).operation(...)`. It says that `send_to` stages the
  delivery and returns `nil`, and that the message is not sent when the source
  turn rolls back. The step 6 mistakes table and the step 10 troubleshooting
  table now name `SolidObjects::ActorCallCycle`. A synchronous call from actor
  code to another actor fails with this error.
- Documentation only. The step 10 troubleshooting table of the agent guide,
  `docs/agents.md`, now lists `SolidObjects::IdempotencyConflict`. A call
  raises this error when it reuses an `idempotency_key:` on the same actor with
  a different operation, different arguments, or a different call form (`async`
  or `sync`). The row says to repeat the same call for a retry and to use a new
  key for a distinct request.
- Documentation only. Step 4 of the agent guide, `docs/agents.md`, now starts
  from an empty directory, as the README does. It runs `rails new ticket_demo`
  and `cd ticket_demo` before `bundle add solid_objects`, and says to skip
  those two commands when the Rails application already exists. It also says
  that `rails new` uses SQLite by default, and links Installing and upgrading
  for a `rails` command older than 8.1.4.
- Documentation only. Step 4 of the agent guide, `docs/agents.md`, and the
  quickstart recipe, `examples/quickstart/README.md`, now say that the
  `solid_objects:ticket_demo` generator is in solid_objects 1.2.2 and later.
  Before, they said that the installed release "does not have the demo
  generator yet", which read as if the current release did not have it. The
  fallback stays: if the generator command prints `Could not find generator`,
  the installed gem is older than 1.2.2, and the reader does the steps by hand.
- Documentation only. The "Read more" list in the README now links
  `docs/transmission.md`, "The transmit family". That page describes how one
  runtime replays actor operations onto another runtime, for example from a
  browser onto Rails actors.
- Documentation only. Two docs are more precise about when something can
  happen. In `docs/operations.md`, an idle process no longer says that it stops
  within `shutdown_timeout`. `stop` waits in turn for the monitor, retention, and
  redrive threads, and each wait can last the full `shutdown_timeout`, so
  stopping can take about three times `shutdown_timeout`. In
  `docs/guides/inbox-redispatch.md`, the idempotency window now says that
  deleting the actor also deletes its messages: `solid_objects prune_instances --execute` deletes an
  idle actor whose actor type sets `instance_retention_by_actor_type`, and
  `reference.destroy` deletes the actor at once. A pending inbox row can then
  dispatch again before `message_retention` passes.
- Documentation and tests only. A new guide,
  `docs/guides/turn-based-rooms.md`, shows why a room and its turn timer in
  process memory are lost on a restart, then the plain Rails fix (one row for
  each room with `turn_number`, `turn_deadline`, `lock_version`, and a sweep
  job), then the `GameRoom` actor. A due turn timeout runs once after the
  runtime is stopped gracefully and started again on the same database. A
  player policy binds the `player_id` argument to the `authorization_context:`
  player and denies `turn_timeout` to every caller. A room member reconnects
  with `reference.snapshot(authorization_context:)` and compares
  `turn_number` with the last turn it saw. Run `bundle exec ruby -Itest
  test/guides/turn_based_rooms_test.rb` to see the results. No runtime change.
- Documentation and tests only. A new guide,
  `docs/guides/one-actor-per-chat.md`, shows one `ChatSession` actor for each
  chat. The turns of a chat apply in send order, also when no worker runs. The
  reply comes from an effect, so a turn ends at once, and a reply for an older
  turn is ignored. A follow-up reminder that falls due while the runtime is
  stopped runs once after a graceful restart on the same database. The test
  stops and starts `SolidObjects::Supervisor` in the test process, the same
  supervisor that `bundle exec solid_objects start` runs. A turn sent again
  with the same turn ID, and an effect delivered again with the same
  `context.id`, each apply once. Each `async` turn passes an
  `authorization_context:` that the policy binds to the owner of the chat. The
  model is a deterministic stand-in. Run `bundle exec ruby -Itest
  test/guides/one_actor_per_chat_test.rb` to see the results. No runtime
  change.
- On MySQL, two concurrent `async` or `sync` calls with the same
  `idempotency_key` to one actor now both return the one message when neither
  call runs inside a caller transaction. Before, the second call could raise
  `ActiveRecord::RecordNotUnique` on `idx_so_messages_idempotency`, although no
  second message was stored. Inside a caller transaction on MySQL, the second
  call can still raise it. SQLite and PostgreSQL already returned the one
  message.
- Documentation and tests only. A new guide,
  `docs/guides/inbox-redispatch.md`, shows a loop that you can copy to dispatch
  inbox rows again after a crash. An inbox row is a row in your own table that
  stores one inbound item, such as a webhook call, before an actor gets it.
  `InboxItem.redispatch_pending(authorization_context:)` reads pending rows in
  batches and calls `async(idempotency_key: "inbox:#{id}")` for each one, so a
  crash after the dispatch and before the mark gives no second message. The
  guide states the window: a second dispatch adds a second message after
  `message_retention` prunes the first one. It also says what the loop does not
  cover: failed messages (use dead-letter redrive), rejected messages, and
  items that were never stored. No runtime change and no new API.
- `solid_objects start --idle` and the new `config.allow_idle_supervisor`
  setting (default `false`) let a process start with all four role counts at
  zero and stay up until `INT` or `TERM`. Use it for a `Procfile` entry that has
  no Solid Objects work in some environments, in place of a `sleep` command.
  When the configuration sets the four counts to zero, set
  `allow_idle_supervisor = true`, because each process that boots the app,
  such as the web server, runs the boot check. `--idle` changes only the
  `solid_objects start` process, so use it when the count options set the four
  counts to zero, for example
  `solid_objects start --idle --workers 0 --effect-workers 0 --broadcast-workers 0 --reminder-schedulers 0`.
  The idle process claims no message, effect, reminder, or broadcast. It still
  runs retention pruning and redrive advancement, it does not show in
  `solid_objects status`, and it exits with status 0 on a signal. Without the
  opt-in, all four counts at zero still raise `ArgumentError`, "at least one
  runtime component must be configured", at boot. The default counts and the
  default `start` behavior do not change. See "Run a process with no roles" in
  `docs/operations.md`.
- README: Good uses now lists three proven patterns (concurrency, restart
  recovery, fencing), each linked to a runnable proof. Documentation only.
- Agent guide: step 9 of `docs/agents.md` now shows the
  `SolidObjects::TestHelper` base class and a two-line delayed-work test for
  the `TicketSale` actor. It names the runnable proofs
  `bundle exec rake quickstart`, `bundle exec rake at_least_once`, and
  `bundle exec rake fencing`. Documentation only.
- Documentation only.
- A commit action that calls `SomeJob.perform_later` now logs a warning
  through `SolidObjects.configuration.logger` when the queue does not write the
  job through the turn's database connection. Rails 8 configures Solid Queue on
  a separate database by default, so that job row commits or rolls back on its
  own. The warning names the commit action and the job class, and it appears
  once for each pair in a process. The turn and the enqueue do not change. Use
  `emit` with an idempotent effect consumer for that work. The architecture,
  security, and transactional outbox pages now name Active Job in the
  commit-action limit.
- Documentation only. `docs/database-schema.md` now lists all twelve tables
  that the migrations install. It adds sections for `effect_recoveries`,
  `redrives`, and `administration_events`. It describes
  `instances.completed_idempotency_keys`, `reminders.last_run_at`, and
  `reminders.error_class`. It names the `latest`, `all`, and `skip` missed-work
  policies. The cascading destruction section names each actor-owned table and
  the three tables that are not actor-owned. No runtime change.
- Documentation only. In `docs/operations.md`, the link to the state migration
  and rolling-deployment guide in "Installing and upgrading" now opens
  `docs/state-migrations.md`. Before, the link went to a page that does not
  exist. A test now checks each relative link and each `#heading` link in the
  root Markdown files and in each Markdown file under `docs/` and `examples/`.
  No runtime change.
- Tests only, no behavior change. The test "a stale worker cannot release a
  second worker's activation or repeat its commits" no longer fails now and
  then on MySQL. The first worker's lease renewer could lock the instance row
  at the moment the second worker claimed with SKIP LOCKED, so the second
  worker skipped the row and processed 0 messages. The test now runs the first
  worker's drain without a renewer thread, so the takeover does not depend on
  timing.
- Agent skill: added an installable Agent Skill at `skills/solid-objects/SKILL.md`
  and Claude Code plugin manifests at `.claude-plugin/plugin.json` and
  `.claude-plugin/marketplace.json`, so coding agents can install the Solid
  Objects skill from this repository. The skill covers when the library fits,
  installation, deny-by-default authorization, `commit_action`, `emit` with
  `context.id`, the runtime process, crash recovery and fencing, verification,
  and limits, and links to the existing documentation. The skill and manifests
  are not included in the published gem. Documentation only.

## 1.2.5 - 2026-12-10

- On SQLite, a process that stops, or that another process cleans up after it
  dies, no longer holds the write lock while it reads every effect. Before,
  `ProcessRegistry.deregister` released the effects of the process with one
  `UPDATE` that combined `claimed_by = ?` with a `NOT IN` subquery. When the
  statistics show nearly every effect unclaimed, which is the usual result of
  `ANALYZE`, SQLite did not use an index on `claimed_by` for that statement
  and scanned the whole effects table. With millions of effects the scan took
  about 30 seconds, and every other writer waited. Deregistration now reads
  the ids of the claimed effects through the index first, then updates those
  rows by primary key, with the same conditions as before. This needs an
  index on `effects.claimed_by`. MySQL creates one for the foreign key. The
  migrations do not create one on SQLite or PostgreSQL, so there the lookup
  still reads the table, as before.

## 1.2.4 - 2026-12-10

- On SQLite, `SolidObjects::InstancePruner#prune` no longer holds the write
  lock while it reads whole tables. Before, each instance that it deleted had
  its own write transaction, and in that transaction the pruner checked the
  instance again with subqueries that read every unfinished effect and every
  undelivered broadcast. With many effects, each transaction held the lock for
  seconds, the next one took it again at once, and other writers waited past
  their busy timeout with `SQLite3::BusyException: database is locked`. The
  pruner still selects its candidates with the same rules, outside a
  transaction. In the transaction it now reads the instance and its pending
  work through the `instance_id` indexes only. An instance that gets pending
  work after its selection is still kept.
- On SQLite, the process heartbeat of `solid_objects start` now retries a busy
  write lock up to `config.lock_retry_attempts` times, as registration does
  since 1.2.3. Before, a heartbeat that waited one busy timeout raised
  `ActiveRecord::StatementTimeout`. The supervisor replaced the role, and a
  second failure stopped the command with status 1. If the lock is still held
  after the last attempt, the heartbeat raises as before.

## 1.2.3 - 2026-12-10

- On SQLite, `solid_objects start` no longer exits when another connection
  holds the write lock while the process registers its workers, effect
  executors, broadcast executors, and reminder schedulers. Before, each
  registration waited one SQLite busy timeout and then the command exited with
  status 1 and `ActiveRecord::StatementTimeout: SQLite3::BusyException:
  database is locked`. This can happen during a deploy, while the old process
  still stops. Registration now retries a busy lock up to
  `config.lock_retry_attempts` times (default 10), as other writes outside a
  `sync` call already do. Each attempt still waits the busy timeout of the
  database connection. If the lock is still held after the last attempt, the
  command exits as before.

## 1.2.2 - 2026-12-07

- A new Rails application can reach a checked, working actor without a file
  edit. After `bin/rails generate solid_objects:install` and
  `bin/rails db:migrate`, run `bin/rails generate solid_objects:ticket_demo`
  and then `bin/rails solid_objects:ticket_demo`. The generator adds the README
  `TicketSale` actor, demo-only grants for `TicketSale` messages and queries in
  `config/initializers/solid_objects_ticket_demo.rb`, and the task. The task
  holds the one ticket of a new event for two buyers and prints `PASS` or
  `FAIL` for each checked result. Each run uses a new event, so a second run
  prints the same result. A plain `solid_objects:install` still writes
  policies that all deny, and deleting the demo grants file denies
  `TicketSale` again. The README and the agent guide start with this path.
- In a Rails application, `bin/rails solid_objects:doctor` now prints its
  report once. Before, the engine defined each Solid Objects rake task two
  times, so a healthy doctor run printed each check, warning, and fix hint
  twice. The checks, the messages, and the exit codes do not change.
- Documentation and tests only. `docs/correctness.md` has a new recipe,
  "Observe fencing with two supervisors on SQLite", that you can copy to prove
  fencing for your own actors. `bundle exec rake fencing` runs it: when a
  supervisor resumes after a pause past its lease, its late commit raises
  `SolidObjects::LostActivation`. The recipe names each shortened setting and
  says that it proves SQLite behavior only. No runtime change.
- `bin/rails generate solid_objects:install` now writes a commented
  `authorize_message` and `authorize_query` example that binds `actor_type` and
  `actor_id` to the principal object in `authorization_context`. All six
  generated policies still deny. The authorization guide adds a policy for a
  background job or a service caller: the job passes an application
  `ServicePrincipal` that knows its tenant and its operations, and the policy
  denies an account of another tenant, another actor type, an operation that the
  principal did not get, a `nil` context, and a string context. The README, the
  agent guide, and the quickstart recipe now label their allow-all grants as
  demo only and say to replace them before the app accepts actor IDs from a
  caller. No runtime change.
- Documentation only. The README now starts from an empty directory and pins
  the release: `rails new ticket_demo`, then
  `bundle add solid_objects --version "1.2.1"`, the install generator, the
  migrations, and `bin/rails solid_objects:doctor`. It shows the warning that
  the doctor prints for the generated deny-all policies. It tells you to run
  `bin/rails --version` and, below Rails 8.1.4, to read Installing and
  upgrading before you continue. The expiring ticket
  hold is now a `bin/rails console` session with the expected first-run
  results, in place of a controller snippet that a new application does not
  have. No runtime change.

## 1.2.1 - 2026-12-05

- Documentation only. The README, the agent guide, the category guide, the
  comparisons index, the race-conditions and ordered-jobs guides, and the Solid
  Queue and GoodJob comparison pages no longer carry "when to use" or "choose"
  sections. The tested examples, guarantees, limits, and API reference are
  unchanged. No runtime change.

## 1.2.0 - 2026-12-02

- Drop six indexes that a unique index already covers and index
  `dead_letters.retried_message_id` (#115). Each of `ready_messages` and
  `claimed_messages` repeated its `message_id` and `instance_id` unique
  indexes, and `dead_letters` and `broadcasts` repeated their `message_id` ones,
  so every insert and delete maintained two b-trees for one access path. The
  foreign key `fk_so_dead_letters_retry` had no index on SQLite and PostgreSQL,
  so each pruned message scanned `dead_letters`; the new index
  `idx_so_dead_letters_retried_message` removes that scan, and MySQL keeps the
  index it already created for the key. This is a minor-release change because
  an existing installation has to run the migration. Install it with
  `bin/rails solid_objects:install:migrations` and run your usual `db:migrate`
  before you rely on the new indexes. Nothing in the gem reads the dropped
  indexes by name, and the migration is reversible. A new installation reaches
  the same index set. `index_solid_objects_messages_on_instance_id` and
  `index_solid_objects_reminders_on_instance_id` repeat a unique index in the
  same way and are left as they are.

## 1.1.0 - 2026-12-02

- Reminders (#110): `schedule` accepts `missed: :skip`, which drops missed
  occurrences of a recurring reminder and waits for the next scheduled time.
  An occurrence that is late but still before the next scheduled time runs.
  Once a later scheduled time has passed, the scheduler enqueues nothing and
  advances to the first scheduled time after now. `:latest` and `:all` are
  unchanged.
- `ReminderStatus` reports `last_run_at`, the scheduler's now when it last
  enqueued the reminder, and `error_class`, the error that paused it.
  Scheduling a name that already exists keeps `last_run_at` and `occurrence`
  and clears `error_class`.
- A reminder whose operation the actor no longer declares is paused when it
  comes due, with `error_class` `"SolidObjects::UnknownMessage"`, instead of
  staying scheduled. The scheduler no longer raises on it, and no longer
  claims it again on every pass. Scheduling the same name again arms it.
- `docs/reminders.md` documents the three missed policies and when a reminder
  fires.
- Add `db/migrate/20261130000000_add_solid_objects_reminder_run_history.rb`,
  which adds `reminders.last_run_at` and `reminders.error_class` and allows
  `skip` in the `missed_policy` check. An application installs it with
  `bin/rails solid_objects:install:migrations` and runs it before it upgrades a
  scheduler, because the scheduler writes `last_run_at` on every enqueue. The
  doctor now reports the columns as missing when they are not installed.
- Make `SolidObjects::MessagePruner#prune` fast on large tables. The guards
  that keep a message alive (ready, claimed, dead-lettered, retried, unfinished
  effects and undelivered broadcasts) are now correlated `NOT EXISTS`
  subqueries instead of `NOT IN` lists. The `status != 'completed'` and
  `status != 'delivered'` lists could not use an index, so SQLite scanned the
  whole effects and broadcasts tables for every batch. Each batch now also
  resumes after the last id of the previous one, and pruning stops after a
  short batch instead of running one more full query. The same messages are
  pruned on every database. No migration is needed (#113).

- Update CI and the development and test dependencies. The gemspec and the
  gem's runtime requirements are unchanged.
  - #104: add weekly Dependabot updates for Bundler and GitHub Actions
    (`.github/dependabot.yml`). Minor and patch updates are grouped, and
    updates wait 10 days after a release.
  - #105: add a `latest_rails` CI job that runs the tests and the
    at-least-once demo against the newest Rails and Rack that the gemspec
    allows, resolved fresh on every run (`gemfiles/latest_rails.gemfile`).
  - #106: `ruby/setup-ruby` from 1.321.0 to 1.343.0, in the minor-and-patch
    group.
  - #107: `softprops/action-gh-release` from 2.6.2 to 3.0.4.
  - #108: `actions/setup-node` from 4.4.0 to 7.1.0.
  - #109: the minor-and-patch group, 15 updates to `Gemfile.lock`.
  - #112: `brakeman` from 8.1.0 to 8.1.1, in the minor-and-patch group.

## 1.0.6 - 2026-11-08

- Add `docs/compare/temporal.md`, a comparison with the Temporal Ruby SDK.
  The first paragraph states that the SDK is generally available, with the
  source and the date that it was checked. The page compares an ordered
  billing sync for each customer and game rooms with turn timers, and says
  when Temporal is the better choice. The new `GameRoom` actor is in
  `examples/compare/game_room/` and runs in the test suite.
  `docs/comparisons.md` lists the page.
- The Solid Queue page now answers whether Solid Queue releases blocked jobs
  in order. The GoodJob page now answers whether its concurrency controls keep
  first-in-first-out (FIFO) order. Each answer quotes the README and gives the
  date that it was checked. A replay on October 18, 2026 of the searches that
  coding agents made found no Solid Objects page for these questions.
- The short answer in `docs/virtual-actors.md` no longer states that version
  1.0 makes no claim of measured scale. It links `docs/versioning.md`, the one
  page that states the limits of version 1.0. Version 1.0.5 missed this
  sentence.

- Make the effect-heartbeat recovery tests independent of database write
  speed, including coverage of slow heartbeat writes.

## 1.0.5 - 2026-10-18

- `docs/versioning.md` is now the only page that states that version 1.0
  makes no claim of measured scale, that longer soak tests are open work, and
  that no production use by other people is known. The comparison pages, the
  comparison hub, `docs/agents.md`, `docs/virtual-actors.md`, the problem
  guides, and the roadmap link it instead. The comparison pages and the hub no
  longer state the first public release date.

## 1.0.4 - 2026-10-18

- The README no longer states the first public release date, that no
  production use by other people is known, that longer soak tests are open
  work, or that version 1.0 makes no claim of measured scale.
  `docs/versioning.md` keeps the other three limits, and the README links it.
  The comparison pages keep the first public release date.

## 1.0.3 - 2026-10-18

- Add `docs/maintenance.md`. It tells you who maintains the gem, how CI checks
  each change, how a release is published, what you keep if maintenance
  stops, and how to become a maintainer. The README and the comparison pages
  now link to this page. They and `docs/versioning.md` no longer state a count
  of maintainers. A new test fails when a page states one.

## 1.0.2 - 2026-10-15

- Add two comparison pages in `docs/compare/`: Solid Queue
  `limits_concurrency` and GoodJob concurrency controls. Each page compares an
  ordered billing sync for each customer, says when the job queue is the
  better choice, and links the primary sources that were checked on October
  15, 2026. The billing sync actor is in `examples/compare/` and runs in the
  test suite. `docs/comparisons.md` lists the pages, and the README links it.
  An evaluation on October 15, 2026 found that Claude Code, with web search,
  searched for these names and never found Solid Objects.
- The guide document test now covers the comparison pages: embedded examples,
  links, dashes, and the list in `docs/comparisons.md`.

## 1.0.1 - 2026-10-14

- Correct `docs/reminders.md`, which said that Solid Objects has no
  `unschedule`. The gem has `unschedule` and `unschedule_all`, and the guide
  now has a section on how to cancel a reminder. The agent guide shows the
  cancel call. A new test fails when the reminder guide does not name a public
  reminder method of an actor.

## 1.0.0 - 2026-10-13

- Version 1.0 freezes the public API under semantic versioning.
  [docs/versioning.md](docs/versioning.md) gives the promise and its limits.
  Version 1.0 is not a claim of measured scale: the benchmarks are
  development measurements, and longer soak tests are open work.
- **Breaking:** a turn that calls `schedule` and then calls no operation on the
  result now fails with `SolidObjects::ScheduleWithoutOperation`. The runtime
  does not retry that turn, and the message becomes a dead letter. Before this
  release, such a call stored no reminder and gave no error. Correct code,
  such as `schedule(at: time).expire`, does not change. The turn can keep the
  result and call the operation later. A `schedule` call with no operation in
  an observable fails the turn with `SolidObjects::QueryMutatedState`.
  JavaScript has the same behavior.
- `bin/rails solid_objects:doctor` has a new `json` check, and the boot prints
  a warning, when Active Support cannot decode JSON with the installed `json`
  gem. This is the case for `json` 3.x on Rails older than 8.1.4. The check
  decodes one document and does not compare version numbers.
- The gem summary and description now start with the problems that the gem
  solves. The README has a status statement and names the projects that
  Solid Objects is not.

## 0.17.5 - 2026-10-12

- Back off repeated interrupted-message recovery using `retry_delay`.
  The first claimed attempt recovers immediately; after attempts 2, 3, 4,
  and onward, the delay callback receives 1, 2, 3, and onward (defaults:
  1, 2, 4 seconds, capped at 60 seconds). Total persisted claim attempts,
  including earlier handler failures, determine the delay. The ready timestamp
  survives worker replacement and preserves mailbox order while other actors
  can proceed. Lease loss alone still does not dead-letter a message; handler
  failure attempt limits, setting names, defaults, and schema stay unchanged.
- Emit `activation.lost` with the message ID and total attempt count when a
  turn loses its fence, including while saving a handler failure or rejection,
  matching JavaScript instrumentation. Shutdown requested
  by that callback stops the worker before another pass. Skip a cached actor
  whose first message is delayed so later ready messages cannot starve peers.

- Preserve caller lifecycle guarantees with regression tests for concurrent
  synchronous calls retaining their staged effects and for caller process
  re-registration after stale-process cleanup and retention. Both cases
  already work in Ruby; no runtime behavior or configuration changes.
  The concurrency test waits for the second caller's busy-actor wait before
  allowing the first caller to commit its staged effect.

## 0.17.4 - 2026-10-12

- Renew activations between turns in a drain pass when renewal is due,
  including when the renewal thread has not run.
- Keep the activation fence and expiry while an outstanding message claim
  remains. The next worker pass recovers an expired turn in mailbox order,
  including with `max_attempts: 1`. Reclaiming increments `attempt_count`;
  lease loss alone does not create a dead letter.

## 0.17.3 - 2026-10-09

- Add four problem guides in `docs/guides/`: preventing race conditions in
  Rails, running jobs in order for each customer, expiring reservations, and
  saving state and queuing work together. Each guide reproduces the failure,
  shows the plain Rails fix first, and then shows a Solid Objects actor where
  it adds value. The README and the agent guide list them.
- Each guide embeds tested example files from `examples/guides/`. The tests in
  `test/guides/` prove each claim: the race and its SQL fix, ordered entries
  under two workers, a reminder that runs after a restart, a stale expiry that
  changes nothing, an atomic actor turn, and an effect that runs twice with one
  idempotency key. A document test fails when a guide does not embed the
  current example files, contains an em dash or an en dash, or links to a
  missing file.
- Add `activejob` to the development and test bundle for the guide examples.
  Compatibility runs pin it to the Rails line under test.

## 0.17.2 - 2026-10-08

- The README names the agent guide at the start of Installation, and the agent
  guide says that a reminder changes state only when it runs under
  `solid_objects start`, so a query must not compute expiry from the clock.
- `docs/agents.md` now tells agents to install the current release instead of
  a remembered version, says that step 5 is required before the first call,
  shows the two arguments of `reject`, and lists four API mistakes from
  agent-written code with the correct form. The gem description now states
  the Ruby 3.3 and Rails 7.1 requirement, because agents in the discovery
  evaluation claimed Rails 8.0.
- Claim the Context7 library: `context7.json` now carries the library `url` and
  the maintainer `public_key`.
- Add the Context7 refresh workflow. A push to `main` that changes the README,
  `context7.json`, `docs/`, or `examples/` asks Context7 to refresh the index.
  It uses the `CONTEXT7_API_KEY` repository secret.

## 0.17.1 - 2026-10-08

- Name the category in the gem metadata and the README: Solid Objects is a
  SQL-backed virtual actor library for Ruby on Rails. The gem homepage now
  links to `https://solidobjects.dev/ruby` instead of the site root, which
  redirects to the Node page.
- Add `docs/virtual-actors.md`, a category guide with the definition, a small
  example, fit and poor-fit criteria, comparisons, and an Orleans concept map.
- Add `docs/agents.md`, a consumer guide for coding agents with setup,
  authorization, effect idempotency, verification, and troubleshooting steps.
  Both guides ship in the gem.
- Add `context7.json` so that Context7 indexes the consumer documentation and
  skips maintainer files.
- Add a Rails quickstart in `examples/quickstart/` and a `rake quickstart`
  check that runs it against the built gem. The check builds the gem, creates
  a new SQLite Rails application, installs the gem from `vendor/cache` with
  `bundle install --local`, and confirms by checksum and load path that the
  application loads the built gem. It runs the install generator, the
  migrations, and the doctor, and grants only the message and query policies.
  It sends eight concurrent holds from separate processes to the README's
  `TicketSale` actor and confirms that exactly one hold commits. It stops the
  runtime, waits until a reminder is past due, confirms that the reminder did
  not run, restarts the runtime, and confirms that the reminder released the
  hold once. The check also fails when a `TicketSale` sample in the README or
  in `docs/` differs from the actor that it runs. A new `quickstart` CI job runs
  the check, and the release job waits for it.
- Correct the `json` 3.x note in `docs/operations.md`. The `json` gem 3.x works
  only with Active Support 8.1.4 or newer. Active Support 7.1, 7.2, and 8.0
  raise `unknown keyword: quirks_mode`, and Active Support 8.1.3.1 and earlier
  8.1 releases fail to decode. Upgrade Rails to 8.1.4 or newer, or pin `json`
  to 2.x. The compatibility CI matrix now pins `json` 2.x for Rails 7.1, 7.2,
  and 8.0, the configuration that the guide prescribes.

## 0.17.0 - 2026-10-03

- Publish RBS types for portable events, metric samples, actor diagnostics, and
  event observers in `sig/public/telemetry.rbs`, and a `json_value` type for
  message results and actor state. Observer blocks, diagnostics, and results now
  type-check against these contracts instead of `untyped`.
- **Breaking:** `solid_objects.activation.started` now fires before the actor's
  `activate` hook. Before, it fired after a successful hook. The new
  `solid_objects.activation.completed` event takes that meaning, and
  `solid_objects.activation.failed` reports a failed hook. JavaScript changes
  the same events. Move a subscriber that reads `activation.started` as a
  finished activation to `activation.completed`.
- **Breaking:** Active Support payloads no longer carry `error_message`. This
  applies to `commit_action.failed`, `activation.deactivation_failed`,
  `supervisor.monitor_failed`, `supervisor.retention_failed`,
  `supervisor.redrive_failed`, and `wake_up.failed`. The
  `solid_objects.worker.error` log entry also omits it. Each keeps
  `error_class`. Exception text can contain actor state, so JavaScript already
  reports only the error name.

- **Breaking:** rename `solid_objects.payload_broadcast_failed` to
  `solid_objects.payload_broadcast.failed`, the dotted form that every other
  event uses. Update Active Support subscribers to the new name. The portable
  event names the payload `payload`.
- Match portable event attributes to JavaScript through the shared
  `compatibility/telemetry-events.json` contract. Message events carry
  `operation` and `deliveryMode`, `message.failed` carries `retryable` and
  `outcome`, commit action events carry the message fields and `commitAction`,
  and `reminder.enqueued` carries `operation`. `outbox.age` carries the effect or
  broadcast identity, `sync.enqueue_timeout` carries `timeoutMilliseconds`, and
  polling intervals are integers. `realtime.connected` carries only actor fields.
- Log `solid_objects.instrumentation.failed` when an exporter or observer raises.
  Observers require a block, a process accepts at most 1,000 observers, and
  `SolidObjects.reset!` removes them. Pin reserved JSON keys through actor
  arguments, state, and retained results.

- Guard personalized payload projections against state changes, staged work,
  and application database writes. Each payload gets an isolated actor from
  the committed snapshot and honors `max_payload_bytes`, matching JavaScript.
- Preserve timeout wait reasons, activation owner IDs, and activation generations
  in portable telemetry using the shared camelCase fields and reason values.
- Use a yielding SQLite busy handler for background transactions so concurrent
  writers can finish on Rails 7.1 and 7.2. Preserve configured wait limits and
  synchronous deadlines; cover contention with a coordinated lock regression.

- **Breaking:** reject query and observable state mutation and staged durable
  work with terminal `QueryMutatedState` errors. Cover individual snapshot
  projections and preserve ordinary operations' already-staged work while
  reading projections, including replacements that leave the intent count
  unchanged.
- Pin reserved JSON property names with shared Ruby/JS fixtures. Document the
  reminder-name limit difference and the authorized dead-transmit retry API.

- **Breaking:** reauthorize every message-reference status, result, and outcome
  read against the original invocation. Pass `authorization_context:` on every
  read.
- **Breaking:** retain immutable JSON results for background and internal
  messages as well as synchronous calls. All operations now enforce result
  serialization and size limits; return `nil` explicitly when an operation does
  not need a result. `result` raises terminal rejection/failure errors;
  `outcome` exposes them as data.
- Preserve polling transition intervals in milliseconds and string reasons in
  portable telemetry. Pin transmit staging order and null-argument validation
  against the shared JavaScript contract.

- Add portable telemetry, isolated observer hooks, metric definitions, and bounded authorized actor diagnostics matching JavaScript.

## 0.16.1 - 2026-10-02

- Fix the SQLite join order of the claimed-message scan. The query in
  `ActivationManager#claimed_instance_ids` has no condition on a
  claimed-message column. The claimed-messages table is a short queue, so it is
  often empty when `ANALYZE` or `PRAGMA optimize` runs, and `sqlite_stat1` then
  has no row for it. Without statistics, SQLite assumed that the table was
  large, and it scanned every instance on each worker poll. The scan now uses
  `CROSS JOIN`, which SQLite keeps as a fixed join order, so it starts from the
  claimed messages. PostgreSQL and MySQL treat `CROSS JOIN` with an equality as
  an inner join and keep their plans. The ids and their order do not change.
- Find SQLite effect recovery candidates through the processing effects.
  `sqlite_stat1` records only the average row count for each effect status.
  When most effects are complete, SQLite estimated that `status = 'processing'`
  matched most of the effects table. It then read every recovery row in key
  order to skip a sort, on each effect poll. An index on the recovery filter
  does not help, because a recovery row keeps `retired_at` empty after a normal
  completion. On SQLite the status test now carries
  `likelihood(..., 0.000001)`, so the plan starts from `idx_so_effects_poll`.
  The PostgreSQL and MySQL queries do not change.

## 0.16.0 - 2026-09-23

- Find a message whose reference a caller lost.
  `SolidObjects.client.find_by(request_id:)` answers a request id, which is
  unique across the table, and `reference.find_by(idempotency_key:)` answers a
  key, which is unique per instance, so the receiver supplies the scope the key
  needs. Naming neither key, naming both, or naming an idempotency key without a
  reference raises `ArgumentError`.
- Authorize every lookup with the hook the original call ran, against the stored
  operation and arguments, because a request id is not a capability. An absent
  row, an actor this process no longer registers, and a caller the policy
  refuses all return `nil`, so a lookup cannot be used to ask whether a request
  id exists.
- Add `MessageReference#outcome`, which reports the status, the result, the
  persisted error, the rejection, and the attempt count, so a terminal failure
  answers as well as a success. A result is stored for `sync` delivery only, so
  an asynchronous message reports its status and error and no result.
- Tell a pruned message from one that never existed. An actor remembers the
  idempotency keys of its own finished turns, the way an Orleans grain keeps
  its deduplication history in grain state, so the memory needs no second
  store and no second write. `reference.find_by(idempotency_key:)` raises
  `SolidObjects::MessagePruned` for a key the actor remembers and whose message
  retention removed, and still answers `nil` for a key no caller ever sent.
  An actor remembers the operation beside each key, so the pruned answer runs
  the same hook against the same operation a lookup of the surviving row would,
  and a caller the policy refuses reads `nil` for both. Gating it on `snapshot`
  would have told a caller who may read state, but not the operation, that the
  operation had run.
  `retained_idempotency_keys` bounds the memory and defaults to 64 keys for
  each actor. A lookup by request id cannot make the distinction, because the
  runtime, not the caller, generates a request id and no actor remembers one.
  `retained_idempotency_keys_bytes` bounds the serialized memory as well,
  because an idempotency key has no length limit on every adapter and the memory
  outlives the message row. An actor drops its oldest keys until the list fits,
  so a key long enough to fill the limit by itself is never remembered.
- Add `db/migrate/20260923000000_add_solid_objects_completed_idempotency_keys.rb`,
  which adds `instances.completed_idempotency_keys` as `jsonb` on PostgreSQL and
  `json` elsewhere. An application installs it with
  `bin/rails solid_objects:install:migrations` and runs it before it upgrades a
  worker, because the executor writes the column on every finished turn. The
  doctor now reports the column as missing when it is not installed.
- Apply migrations through `SolidObjects::SchemaBootstrap`, which reads
  `db/migrate`. Seven scripts each carried a hand-copied migration list, and
  three of them applied an incomplete schema. A test fails if any script names a
  migration class again.
- Report a half-applied migration in `solid_objects doctor`. The column list
  omitted `instances.state_revision`, `messages.operation`,
  `effects.success_operation`, `effects.failure_operation`, and
  `dead_letters.operation`, so an application that skipped a migration read as
  healthy and found out from a worker crash. A test fails when the list does not
  name a column that a migration after the first adds.

- List a dead effect or broadcast as a `SolidObjects::DeadRow` rather than as
  an Active Record row. `all` returned rows whose `id` was the primary key while
  `retry` reads `effect_id` or `broadcast_id`, so the obvious
  `scope.retry(scope.all.first.id)` raised `ActiveRecord::RecordNotFound`.
  `DeadRow#id` is now the value `retry` accepts, which is what the TypeScript
  runtime has always returned. `dead` still answers the relation for a caller
  that wants to scope it further.
- Raise a load error rather than report an unreachable database. Wake-up
  selection rescued every exception, so a `NameError` from an unloaded model
  read as "the database could not be reached" and downgraded the process to
  in-process signalling. It now rescues database, system call, and IO errors
  only.
- Note that `json` 3.0.2 breaks `ActiveSupport::JSON.decode`, and therefore
  every JSON column, in [docs/operations.md](docs/operations.md).
- Retry a dead effect or broadcast. `SolidObjects.dead_letters` keeps its
  message meaning and answers `effects` and `broadcasts`, so the kind rides on
  the receiver. `retry` returns a dead row to pending with a zero attempt count
  and no claim, reuses the stable id so a deduplicating handler sees the same
  key, and acts only on a dead row, so a second press cannot double-enqueue. A
  dead transmit effect replays rather than stay lost.
- Redrive a whole scope. `redrive` opens a durable task, returns at once, and is
  idempotent over its scope and filters, which a dashboard button needs. A
  unique index on the active scope enforces that in the database, so two
  processes that start the same redrive share one task. The supervisor advances
  one bounded batch per pass, so a redrive never holds a transaction longer than
  one batch. `SolidObjects.redrives` reads tasks back, and `task.cancel` stops
  one and leaves the rows it already moved. A redrive moves what was dead when
  it started, so a still-broken handler cannot make it run forever.
- Record who pressed what. Every retry and every redrive transition writes one
  row to `solid_objects_administration_events`. The identity comes from the
  authorization context through a new `administration_identity` hook.
- Add `redrive_batch_size`, which defaults to 100, and `redrive_batch_pause`,
  which defaults to 0.05 seconds.
- Add two tables, `solid_objects_administration_events` and
  `solid_objects_redrives`. Run `bin/rails solid_objects:install:migrations` and
  migrate.

- Select a wake-up adapter automatically. `config.wake_up_adapter` now takes a
  name or an adapter, as `config.cache_store` and
  `config.active_job.queue_adapter` do, and defaults to `:automatic`. Selection
  prefers a configured Redis URL, then PostgreSQL notifications, then polling.
  `:in_process` opts out, and an unknown name raises rather than quietly
  polling.
- PostgreSQL deployments that configure nothing now use notifications. They gain
  cross-process wake-up, a connection per waiting thread outside the pool, and
  one `NOTIFY` per enqueue after the commit. Set
  `config.wake_up_adapter = :in_process` to keep polling.
- Prove the PostgreSQL notification path before selecting it, because `LISTEN`
  does not survive a transaction pooler such as PgBouncer. Selection listens on
  a probe channel, sends one `NOTIFY` from a second connection, and waits up to
  two seconds for it to arrive. A probe that does not deliver falls back to
  polling and warns once.
- Select the wake-up adapter once per process. `SolidObjects.wake_up` memoised
  without a lock, so threads that raced for the first use each ran a full
  selection.
- Keep the capability that a configured adapter reports about itself. A
  configured `SolidObjects::WakeUp` now reports `:in_process` and warns, rather
  than claim that it crosses processes.
- Poll rather than pretend when a requested adapter cannot be built.
  `wake_up_adapter = :postgresql` on a database with no notification channel,
  `:redis` without `SOLID_OBJECTS_REDIS_URL`, and a Redis URL without the redis
  gem each log `solid_objects.wake_up.unavailable` once and record the reason in
  the capability, so the doctor warns rather than claim a cross-process wake-up
  that cannot happen.
- Validate `wake_up_adapter` in `configure`. An unknown name raised at the first
  wake-up, which is after a commit, rather than at boot.
- Report the resolved choice. `SolidObjects.wake_up.capability` names the
  adapter, whether it crosses processes, its measured floor, and why it was
  chosen. The doctor reports it, and the polling-only warning now fires on what
  was installed rather than on whether a setting was set.
- Read the durable row rather than the query cache in `MessageReference#status`,
  `MessageReference#result`, and an actor snapshot. A caller that polls holds one
  query cache for the whole poll, and the worker that finishes the message is
  another process, so its write cannot clear that cache. A poll inside a request,
  a job, or `rails runner` reported the first answer forever. The synchronous
  wait already read uncached.
- Add reminder cancellation. `unschedule` removes one reminder by operation and
  optional key, or by the handle `schedule` now returns. `unschedule_all`
  removes every key of one operation. Both stage an intent, so a cancel commits
  with the state change that decided it, and a turn that raises cancels nothing.
- Add reminder reading. `reminder` returns a `ReminderStatus` or `nil`, and
  `reminders` lists every key of one operation. A read applies the intents
  staged in the current turn, so it agrees with what the commit will write. An
  actor reads its own schedule from every path, including activation hooks and
  observables, because it carries its instance rather than reading an ambient
  context that only message dispatch establishes.
- Leave a one-shot reminder that already fired out of `reminder` and
  `reminders`. Its row stays as `completed`, so a next-run lookup reported an
  old time rather than nothing, and an existence check refused to re-arm an
  alarm that could never fire again.
- Refuse an unknown operation in `reminder`, `reminders`, `unschedule`, and
  `unschedule_all`. `schedule` already raised `UnknownMessage` for one, so a
  typo cancelled nothing quietly and left a recurring reminder running.
- A cancel cannot recall an occurrence the scheduler already turned into a
  message. It does pre-empt one the scheduler claimed but has not yet enqueued.
- `schedule` now returns a reminder handle instead of `nil`. An operation that
  ends with `schedule` and relies on an implicit `nil` result should return
  `nil` explicitly, as `emit` required in 0.15.0.

## 0.15.2 - 2026-09-21

- Find the actor instance before the insert when an enqueue starts, and lock
  that row by its primary key. A steady-state enqueue now writes no instance
  row and issues 10 statements instead of 12.
- Stop the deadlock between concurrent enqueues that create the same actor
  inside a transaction that already wrote. MySQL keeps the shared lock of a
  failed insert across a savepoint rollback, so the mailbox reads the winning
  row in shared mode and never asks to upgrade that lock.

## 0.15.1 - 2026-09-16

- Use the existing cleanup index when finding expired actor instances. Preserve
  creation-time fallback for never-used instances and the strict retention cutoff.

## 0.15.0 - 2026-09-15

- Maintain effect-owner heartbeats during long-running handlers, completion, and
  failure handling, so healthy external I/O cannot trigger abandoned recovery.
  Report failed heartbeat updates and retry on the next configured interval
  without consuming effect attempts.
- Return a stable effect handle from every `emit`. Wrappers must return it;
  operations relying on an implicit `nil` result should return `nil` explicitly.
- Add abandoned effect recovery with `on_recovery`, optional `on_status`, staged
  `request_effect_recovery`, and an extending `recovery_timeout` in seconds.
  Retirement and durable callbacks share the claim-locking transaction. Add
  frozen outcome constants and public RBS envelopes. Install the new recovery
  binding migration before upgrading runtime processes. External actions still
  require idempotency; retirement does not cancel an old handler or remote call.

## 0.14.7 - 2026-09-14

- Publish RBS contracts for effect callback envelopes and Ruby error summaries.
  Check the runtime constructors and packaged consumer signatures strictly,
  preserving ordinary hashes, keyword callbacks, serialization, and retries.
- Add optional actor-specific RBS generation for staged schedule/transmit calls
  and effect callback names. Reuse application-declared operation argument types
  without changing Ruby dispatch, runtime validation, or global effect registries.

## 0.14.6 - 2026-09-12

- Preserve committed turns when an Active Record after-commit callback raises.
  Caller assistance and workers expose the original callback exception without
  restoring obsolete state, retrying/rejecting the completed message, or
  masking the error as a missing claim. Track actual SQL commitment before
  SQLite retries and deadline translation; retain pre-commit rollback, retry,
  and domain-rejection behavior.

## 0.14.5 - 2026-09-03

- Split broadcast claiming into separate pending and stale-processing probes,
  then choose the oldest locked candidate across both. The old `OR` query made
  MySQL, PostgreSQL, and SQLite collect and sort eligible rows before applying
  `LIMIT 1`; each probe now follows the existing
  `(status, available_at, id)` index while preserving delivery order, recovery,
  and concurrent claimant safety. No migration or new index is required.

## 0.14.4 - 2026-08-30

- Reuse the encoding the after image already built. `State#to_h` copies the
  state by encoding it and parsing the result, then threw the encoded string
  away, and `complete` normalized and encoded the same hash a second time to
  measure it. `to_h_with_byte_size` returns the copy with the size of the
  encoding that produced it, so a committed turn now traverses the state twice
  rather than three times and encodes it twice rather than three times.
  Measured on SQLite against 0.14.3, committed throughput rises 5.3% at 13 KB
  of state, 16.1% at 116 KB, and 12.0% at 1 MB. `docs/benchmarks.md` holds the
  numbers. `solid-objects-js` already measured the string it commits; this
  brings the gem to the same shape.
- Add `Serialization.deep_copy_with_byte_size`, which returns a deep copy
  beside the size of its encoded form. `deep_copy` now calls it, so both
  encode once.
- Enforce `max_state_bytes` against the size the after image reports rather
  than by encoding the state again. The turn still fails with
  `PayloadTooLarge` before it opens its commit transaction, which a test now
  covers end to end.

## 0.14.3 - 2026-08-29

- Cut one of the three full state copies a committed turn made. The executor
  built the after image twice, once to answer whether the state changed and
  once for the committed row, and a synchronous query built a third for the
  mutation guard. One image now answers all three. Measured on SQLite,
  committed throughput rises 4.8% at 13 KB of state, 3.1% at 116 KB, and 10.2%
  at 1 MB. `benchmark/state_size.rb` is the scenario and `docs/benchmarks.md`
  holds the numbers. The guard now compares the image taken after the
  observables are read, so a query whose observable mutates state also fails
  with `InvalidActor`.
- Stop building an encoded string that `Serialization.dump` discarded. The
  method encoded every value to measure it, while most call sites pass no
  `max_bytes`. It now encodes only when a limit applies. That encoding was also
  the only check that a string held valid bytes, so `normalize` now checks the
  encoding of every string and key it visits. A value it rejects raises
  `InvalidPayload` at the call that staged it, as before, rather than a
  `JSON::GeneratorError` from inside the commit transaction.
- Add `warn_state_bytes`, a soft threshold that defaults to 64 KB and must not
  exceed `max_state_bytes`. A commit above it reports
  `solid_objects.state.large` with the actor identity, the `byte_count`, and
  the threshold. The event carries no application state, and it reports after
  the commit. `max_state_bytes` keeps its 5 MB default, which measurement shows
  is a limit rather than an operating point. The setting, the event, and its
  payload match `warnStateBytes` in solid-objects-js, which defaults to 128 KB,
  because the Node curve falls later than this one.
- Report a committed turn without letting a subscriber fail it. Every event
  the executor emitted after its commit ran outside a rescue, so a subscriber
  that raised turned a committed turn into a failed one: the runtime skipped
  `message.completed`, tried to fail a message whose claim it had already
  destroyed, and lost the worker pass. Those reports now go through
  `instrument_after_commit`, which reports a raising subscriber as
  `solid_objects.instrumentation.failed` and continues. This matches the
  isolation `solid-objects-js` already applied to every event it emits.

- Align the use-case claims with solid-objects-js. "Is it worth installing
  here?" listed long-lived workflows without a limit, while `docs/fit.md`
  called a rate limiter an anti-pattern and the JS README sold per-key rate
  limits. Both projects now say the same thing: a low-rate quota that a
  reminder refills fits, because each check is one durable ordered message; a
  limiter that every request touches does not; and a workflow fits when one
  entity owns the mutable state and its mailbox holds the step order. A durable
  execution engine that replays named steps from a step log remains a different
  tool.
- Name Solid Objects Pro in `docs/fit.md` for the high-QPS cases the guide
  rejects, and map its three capabilities onto them: grouped operations,
  ephemeral operations, and reactive projections. The README already pointed
  there; the fit guide stopped at "anti-pattern".
- Title the README "Solid Objects Ruby", matching "Solid Objects JS" in the
  Node package, and give both the same two badges. The CI badge now pins
  `?branch=main`, and a RubyGems version badge sits beside it. The gem name,
  the module, and the published metadata do not change.

## 0.14.2 - 2026-08-25

- Rewrite the first screen around the objection a reader actually has. The
  README led with a counter incrementing an integer, which invites the reply
  that one line of SQL already does it. It now leads with the ticket sale from
  the homepage: 100 seats, a hold, a ten-minute expiry that frees the seat, and
  a live count. That is the smallest example needing three things from one
  number, and the three things are the argument.
- Answer "why not just use transactions?" in the first screen rather than at
  line 1245 of a 1370-line file. The section concedes `with_lock` first, then
  argues scope rather than discipline: any `expires_at` or `scheduled_at`
  column is evidence the critical section already outlived the lock, and what
  follows it is a sweeper and a race. The comparisons table gains the row
  people actually reach for.
- Add "Is it worth installing here?", which names who should not install this,
  and point readers with high-QPS reads or hot identities at
  [Solid Objects Pro](https://solidobjects.pro/).
- Fix the reactive example, which could not run. A scalar observable raises
  unless it is declared `broadcast: :value`, and a component dependency must
  itself be a declared observable. The example now declares both. The reactive
  section also claimed a fragment is re-rendered once per change; the turn
  records the broadcast atomically, while delivery retries and is at least
  once.
- Cut the README from 1370 to about 580 lines by moving reference material into
  `docs/`, and add `CONTRIBUTING.md`. Reminders now have their own guide at
  `docs/reminders.md`, `docs/operations.md` gains the configuration defaults
  table, the worker-count flags, the upgrade sequence and the extension
  component contract, and `docs/architecture.md` gains `register_effect` and
  `register_commit_action` with their signatures.

## 0.14.1 - 2026-08-24

- Register application actors in every process that boots the application.
  The engine now loads the host application's `app/actors` directories from a
  `to_prepare` hook, which previously only the `solid_objects start` process
  did. An actor registers itself as a side effect of its class loading, so a
  lazily loading web process began with an empty registry. `ActorChannel`
  looks the actor up by name, and the resulting `UnknownActorType` reached the
  rescue that rejects the subscription: a Cable subscription for a real actor
  was rejected in any web process that had not yet rendered that actor, and
  the page kept a card that never updated. `ComponentsController` resolves the
  same way through `ActorSnapshot`. `Transmission.receive` already carried a
  registry-miss retry for this reason, and it stays as a guard for a host that
  reaches the gem without the engine.
- Report why a Cable subscription was rejected. Every reject path in
  `ActorChannel#subscribed` now emits `solid_objects.subscription.rejected`
  with a `reason`, the actor identity, and the `error_class` where an
  exception caused it. Five conditions previously collapsed into one silent
  `reject`, which is invisible from the browser and left nothing in the log to
  distinguish an unregistered actor type from a tampered token. Exception
  messages stay out of the payload, because a component or payload failure can
  carry actor state.

- State where `async` waits when no worker runs. The `async` section of the
  README and the runtime section of `docs/operations.md` now say that the
  generator and the migrations start no role, so an application that serves
  web requests alone leaves the message ready until
  `bundle exec solid_objects start` runs the roles. The message is durable
  and waits; it is not lost. `test/integration/background_pickup_test.rb`
  pins it: the message reads `ready` and the actor state stays empty until a
  worker runs. This matches solid-objects-js#22, which reported the same gap
  for `runtime.run(signal)` in the Node package.

- Add `examples/at_least_once` and `bundle exec rake at_least_once`, an
  executable proof that the at-least-once clause fires and that the
  documented remedy absorbs it. One actor turn stages an effect that writes
  to an external sink file. The first effect worker crashes between the sink
  write and the acknowledgement, and a second worker reclaims the stale
  effect after the liveness threshold and delivers again. With deduplication
  off the sink reads 2, both deliveries carrying the same `context.id` at
  attempts 1 and 2; with a guard on that id the sink reads 1. The actor state
  commits exactly once in both runs. CI runs the demo in the SQLite job, and
  `docs/correctness.md` links it from the handler idempotency section. This
  mirrors `pnpm run test:at-least-once` in solid-objects-js.

## 0.14.0 - 2026-08-22

- Add `SolidObjects::Transmission.receive(envelope)`, the server ingest for
  the browser transmit family in solid-objects-js. It validates a camelCase
  transmit envelope, resolves the actor type through an optional
  `resolve_actor_type:` proc, and enqueues one internal message with the
  idempotency key `transmit:<effectId>`, so a replayed envelope applies
  once. Malformed envelopes raise the new
  `SolidObjects::InvalidTransmission`. Internal delivery skips
  `authorize_message`, so the host application must authenticate the
  request before it calls `receive`; see `docs/transmission.md` for the
  controller boundary. On a registry miss under Rails, `receive` loads the
  application's actor classes once and retries, because a lazy-loading web
  process has no other reason to have loaded the target class. Golden
  fixtures in `compatibility/transmit-envelopes.json` pin the wire contract
  shared with the JS runtime.
- Add `Actor#transmit` and `SolidObjects.register_transmit`, the staging
  side of the transmit family. `transmit.increment(amount:)` stages a
  `solid-objects.transmit` effect in the same commit as the state change;
  `register_transmit` drains staged effects into camelCase envelopes and
  hands each to the delivery block, which raises to retry. A claimed
  transmit effect delivers every undelivered sibling for its actor up to
  its own mailbox sequence, oldest first, so per-actor order survives a
  failed delivery, and the receiving side dedups on `transmit:<effectId>`.
  A raw `emit "solid-objects.transmit"` with explicit `actorType` and
  `actorId` targets a different actor, matching the JS staging surface.
- Mount `POST /solid_objects/transmit` in the engine, an ingest route
  behind the new deny-by-default `authorize_transmission` policy. The
  policy receives the parsed envelope and the controller, an unauthorized
  envelope gets 403, and a permanently unappliable one gets 422, so a
  sending outbox dead-letters it instead of retrying forever. The new
  `transmission_actor_type_resolver` configuration maps diverged actor
  type names for the engine route.

## 0.13.3 - 2026-08-18

- Stop loading `ActiveRecord::Base` when the gem is required. The engine now
  loads `SolidObjects::Record` from an `ActiveSupport.on_load(:active_record)`
  hook, so a host application keeps the normal timing of its own
  `on_load(:active_record)` and `on_load(:active_record_encryption)` hooks. An
  application that assigns its Active Record encryption keys in
  `config/initializers` no longer loses them.
- Apply the configured `connects_to` in the record class body, so the
  connection follows the class through a development reload.
- Lower the supported Rails floor from 8.0 to 7.1. The gem dependencies, the
  bundled migrations, and the compatibility CI matrix now cover Rails 7.1, 7.2,
  8.0, and 8.1. The migrations declare `ActiveRecord::Migration[7.1]`, which
  builds the same schema as `[8.0]` because the compatibility layer between the
  two only changes `remove_foreign_key`, which no Solid Objects migration calls.
  Rails 7.0 stays out of range: its SQLite adapter requires `sqlite3 ~> 1.4`,
  and the busy-handler control this gem needs arrived in `sqlite3` 2.x.

## 0.13.2 - 2026-08-17

- Accept a `key:` on `schedule`, naming a reminder for the item it is waiting
  on rather than for its operation, so one actor can hold an alarm per queued
  item. Scheduling the same key again moves that item's alarm and leaves the
  others alone. Without a key the name is still the operation, so existing
  reminders keep their names and their coalescing behaviour. A reminder
  operation may no longer hold the colon that separates a key, which keeps
  keyed and unkeyed names disjoint, and the length is checked on the composed
  name rather than the key alone.
- Add an authorized `SolidObjects.administration.processes` query for
  inspecting live and stale process rows through the runtime database adapter.
- Document rolling-deployment overlap as a reason for the polling-only warning.

## 0.13.1 - 2026-08-16

- Back idle actor, effect, reminder, and broadcast polling off exponentially
  from the configured fast interval to a new one-second idle ceiling. Any
  processed work or wake-up resets the role immediately, and actor polling
  remains capped by the lease-renewal interval.
- Expose each role's `current_polling_interval` and emit
  `solid_objects.polling.interval_changed` instrumentation for every idle,
  work, and wake-up transition.
- Warn once when live processes share the database without a configured
  cross-process wake-up adapter.
- Make the in-process wake-up generation-aware so a signal committed between
  an empty claim and the wait is not missed. PostgreSQL and Redis adapters now
  expose the same watch contract.
- Add a reproducible four-role SQLite idle benchmark and repair the benchmark
  schema setup for the current operation columns.
- **Behavior change:** `polling_interval` is now the fast interval after
  activity, not a constant idle cadence. Existing explicit values back off to
  `idle_polling_interval`, which defaults to one second. Set both options to
  the same value to preserve a fixed cadence. Existing custom wake-up adapters
  that return `nil` remain at the fast cadence until they return `false` for a
  timeout and `true` for a notification.

## 0.13.0 - 2026-08-15

- **Breaking:** make observables invalidation-only by default. An ordinary
  `observable :status` continues to detect changes and refresh reactive
  components, but persists `{}` and sends no scalar value over Action Cable.
  Declare `observable :status, broadcast: :value` to deliberately store and
  share the projection with every authorized actor subscriber. Applications
  upgrading from 0.12.x must add that opt-in to observables rendered as scalar
  targets.
- Add `SolidObjects::Web`, a mountable Rack dashboard for the actor runtime.
  It covers instances and their committed state, the ready and claimed
  mailbox, reminders, effects, broadcasts, dead letters, and processes, with
  actor-type and actor-id filtering, status filters, paging, and a polled
  `GET /stats` endpoint. Mount it with
  `mount SolidObjects::Web => "/solid_objects/dashboard"` after
  `require "solid_objects/web"`; requiring the gem does not load it, so a
  worker process carries no web stack.
- Authorize every dashboard route through `authorize_administration`. Each
  route declares its own `action` and `resource`, and a route declared without
  a policy raises at load time. The policy receives a context that answers
  `request`, `session`, and `env`.
- Add two dashboard actions: an idempotent dead letter retry through
  `SolidObjects.dead_letters.retry`, and instance pause/resume, which sets and
  clears `paused_at` so the activation manager stops claiming that identity. A
  retry the mailbox refuses, such as an actor class that no longer exists,
  renders the reason with a 422 rather than failing the request.
- Draw instances per actor type, mailbox depth, and outbox and reminder status
  with Chart.js, loaded from a CDN with a subresource integrity hash. The CDN
  host is the only external origin the content security policy names. Point
  `SolidObjects::Web.chart_library_url` at a vendored copy for a deployment
  with no outbound network access, or set it to nil to render without charts.
- Add `SolidObjects::Web.register` for extension tabs, routes, and view
  directories, and `SolidObjects::Web.use` for Rack middleware in front of the
  dashboard.
- Add `rack` as an explicit dependency at `>= 3.1`, and package the `web/`
  directory in the gem.

## 0.12.1 - 2026-08-13

- Add invalidation-only observables with `broadcast: :invalidation`. They still
  detect changes and refresh reactive components, but persist `{}` and send no
  scalar value over Action Cable. Document that ordinary observable values are
  shared with every authorized actor subscriber and that subscriber-specific
  state belongs in a payload projection.
- **Breaking:** include the originally staged `arguments:` in effect success
  and failure callbacks so actors can correlate concurrent effects.
- Accept identifier-style rejection codes, including camelCase and symbols,
  and fail malformed codes once with non-retryable
  `SolidObjects::InvalidRejectionCode` diagnostics.
- Add `run_due_reminders(now:)` to `SolidObjects::TestHelper` for deterministic
  reminder tests without sleeping or mutating runtime rows.

## 0.12.0 - 2026-08-13

- Replace positional actor dispatch with fluent operation selection. Direct
  committed calls remain `account.disable(...)`; configured committed calls
  use `account.sync(timeout: ...).status`; asynchronous calls use
  `account.async(...).disable(...)`; actor outbox delivery uses
  `send_to(account, ...).disable(...)`; and reminders use
  `schedule(at: ...).evaluate(...)`. Delivery and reminder options are now
  unambiguously separate from actor message arguments. The former positional
  `async`, `sync`, `send_to`, and `schedule` forms are removed.
- Validate fluent operations before enqueueing or staging them. Direct and
  configured synchronous calls accept messages and queries, while `async`,
  `send_to`, and `schedule` accept public actor messages only.
- Use operation terminology throughout invocation persistence and diagnostics.
  The new migration renames stored message names to `operation`, message kind
  to `delivery_mode`, and effect callback message names to operation names.
- Make internal methods with more than two arguments keyword-only so dispatch,
  persistence, component refresh, and diagnostics call sites name every value.
- Keep SQLite reconnect failures inside a synchronous lock deadline. Active
  Record can reconnect after a lock error while the lock is still held, and
  configuring WAL then raises `SQLite3::CantOpenException`; it now retries
  within the original deadline and surfaces the documented sync timeout.

## 0.11.0 - 2026-08-11

- Add `SolidObjects.configuration.register_component`. An extension gem can now
  register a long running component, and the supervisor runs it beside the
  workers, the effect executors, the broadcast executors, and the reminder
  schedulers. The component joins the same supervision, replacement, and
  shutdown timeout. Without it, an extension has to ask an operator to run and
  monitor a second process for work that belongs to the same runtime. A
  registered component must answer `run`, `request_shutdown`, `stopped?`, and
  `stop`. The supervisor checks that contract when it builds the component and
  raises `ArgumentError` when a method is missing. Registration never calls the
  block, so a component may need a database connection that the application
  does not have while it boots.

- Stop the components already built when a later one fails. The supervisor
  builds its components one after another, so a factory that raised, or a
  component that failed the contract check, left the earlier ones constructed
  and unreachable while they still held whatever their constructors took. Each
  one now receives `stop`, and a failure inside that cleanup never replaces the
  failure that caused it.

- Replace a crashed component through the builder that made it. The supervisor
  called `component.class.new`, which discards every constructor argument, so a
  component built with arguments returned with its defaults after a crash. Each
  component now keeps its builder. The built in components take no constructor
  arguments, so their behavior does not change.

## 0.10.3 - 2026-08-11

- Delete every actor-owned row in `SolidObjects::TestHelper#reset_actors!`. It
  deleted actor instances and processes and left the other seven tables to the
  database cascade. That cascade is not enforced everywhere: SQLite has to be
  asked for foreign keys, MySQL has to be on InnoDB, and a host application may
  have stripped the constraints out of the copied migration. Where it does not
  fire, messages, ready and claimed mailbox rows, reminders, effects,
  broadcasts, and dead letters all survived into the next test with an
  `instance_id` pointing at nothing, so a test reading any of them saw another
  test's rows and failed depending on order. Reported as reminders leaking,
  which is where it surfaces first because reminders outlive the message that
  created them.
- Document that a reminder is one named alarm per actor. `schedule` is keyed by
  actor and reminder name, so scheduling a name that is already armed moves
  that alarm rather than adding a second. The behaviour is deliberate and
  matches Orleans and Durable Objects, but it was stated nowhere: an actor that
  armed one reminder per queued item silently kept only the last, and the
  earlier wake-ups never happened. The reminders guide now states the
  uniqueness key and shows the one-alarm-many-items pattern to use instead.
- Add `solid_objects.reminder.replaced`, reported when a `schedule` call moves
  an alarm already armed under the same name to a different time. It carries
  the actor identity, reminder name, previous run time, and next run time, and
  no arguments. Rescheduling to the same time reports nothing. The replacement
  was previously indistinguishable from a first schedule.

## 0.10.2 - 2026-08-10

- Load the mailbox when the gem is required. `SolidObjects::Mailbox` was
  reachable only through the caller path, which loads it as a side effect of
  `SolidObjects.client`. The reminder scheduler and the effect executor enqueue
  through it directly and run in `solid_objects start`, a process that never
  calls the client, so both raised
  `NameError: uninitialized constant SolidObjects::ReminderScheduler::Mailbox`.
  Reminders never fired and effect result messages never delivered, while the
  supervisor replaced the dying role over and over. Nothing caught it because
  every test process has already loaded the constant through some other path.
- Add a load contract test that asks a fresh process what `require
  "solid_objects"` actually defines, and fails when a file stops being loaded
  unless it is listed as deliberately deferred with a reason. This is the class
  of bug that only appears in the standalone worker.
- Run a due reminder through a real `solid_objects start` worker in the test
  suite, rather than only in process.

## 0.10.1 - 2026-08-10

- Support Trilogy. Adapter selection matched the client name rather than the
  protocol, and Trilogy reports `"Trilogy"`, so every Solid Objects call raised
  `UnsupportedDatabase: unsupported database adapter "Trilogy"` on a database
  the gem fully supports. Adapter names now resolve through one table of
  families, `DatabaseAdapter.family`, used by adapter selection, owner-id
  casting, and wake-up adapter selection alike, so a client cannot be accepted
  in one place and rejected in another.
- Compare reconciliation owner ids in the column's own collation.
  `Instance.orphaned` cast owner primary keys to `CHAR`, and a cast result
  carries the connection collation rather than the column's. MySQL refuses to
  compare two collations, so the query raised `Illegal mix of collations`
  whenever the two differed. That is a property of the client rather than the
  schema: mysql2 negotiates the database default while Trilogy negotiates
  `utf8mb4_general_ci`. A mysql2 application that set `collation:` in
  `database.yml` could already hit this.
- Recognise a statement interruption from any MySQL client. A synchronous
  deadline is enforced by asking the server to interrupt the statement, and the
  interruption was matched only through mysql2's `error_number`. Trilogy names
  it `error_code`, so a deadline surfaced as a raw
  `ActiveRecord::StatementTimeout` instead of `SyncEnqueueTimeout`. Both names
  are read, and Active Record's own classification is trusted first.
- Run the MySQL suite against both mysql2 and Trilogy in CI, and key
  adapter-specific test skips to the database family rather than the client
  name, so a Trilogy run no longer silently skips every MySQL test.

## 0.10.0 - 2026-08-10

- Report a denied CLI command as a policy decision rather than a crash.
  Administration denies by default, so an unconfigured host met a thirty-line
  Ruby backtrace on its first `solid_objects` command. The executable now
  prints the refusal and the setting that grants access, and exits 1.
- Measure the query count for a synchronous call. `benchmark/query_count.rb`
  only measured a worker turn, so the documented synchronous number had no
  script behind it. It reports three now: a message turn costs 26 queries
  rather than the documented 29, the caller of a synchronous call costs 49, and
  a synchronous call in total costs 75, being a caller plus the turn it waits
  on. Counting is scoped to the measuring thread, since a worker loop polls
  whether or not a call is in flight and a process-wide count folds those polls
  into the result.

- Run payload broadcast blocks against the actor instance, like every other
  block in the actor DSL. `self` was the actor class, so an actor instance
  method called from a payload block raised
  `NoMethodError: undefined method 'x' for class PlaymatRoom`. Blocks keep
  receiving the actor and the authorization context as arguments, so the
  documented signature is unaffected. A block that relied on the class receiver
  now raises `InvalidPayloadBroadcast` naming the method and the change instead
  of an unexplained `NameError`.
- Add `payload_authorization_context`, the payload counterpart to
  `component_authorization_context`. Payloads are computed inside the channel,
  so without a resolver the payload block and its `authorize_query` call
  received the raw Action Cable connection while a controller render passed an
  application object, and the authorization hook had to tell them apart. The
  resolver may also accept `payload_name:`. It defaults to returning the
  connection unchanged.
- Confine a failing payload to itself. A raising payload block propagated out of
  the channel: on subscribe it rejected the subscription, and on a broadcast it
  abandoned the remaining payload names, which showed up in the browser only as
  reactive updates that stopped arriving. A failure is now reported as
  `solid_objects.payload_broadcast_failed` with the actor type, actor id,
  payload name, and exception class, and delivery continues. The exception
  message is deliberately excluded so subscriber state cannot leak into logs. A
  revision with a failed payload does not advance the delivery watermark, so a
  transient failure is retried on the next broadcast instead of being recorded
  as delivered and deduplicated away.
- Run retention on the supervisor rather than leaving it configured but
  unscheduled. Every actor call writes a durable message row, so a policy that
  nothing invokes let history grow without bound until an application scheduled
  its own job. `retention_interval` defaults to one hour, and zero disables it.
  Retention runs on its own thread, so a slow pass cannot delay replacing a
  crashed role, and a failed pass retries at monitor cadence with a doubling
  backoff rather than deferring for the whole interval.
- Batch component refreshes on reconnect. A reconnecting subscription refreshed
  every stale component individually, ignoring the batches those components
  declared, so a page with twenty batched components issued twenty requests
  instead of one. That happens at the worst moment: a server restart reconnects
  every client at once. Reconnect now shares the batching the live invalidation
  path uses.
- Cover the reconnect burst in the browser suite: convergence of batched and
  unbatched components, an inert replay of an already-applied revision,
  cancellation of the request left in flight by the drop, incarnation ordering
  after a destroy and recreate, and payload delivery exactly once per revision.
- Add Ruby 4.0 to the compatibility matrix, which now covers Ruby 3.3, 3.4, and
  4.0 against Rails 8.0 and 8.1.

## 0.9.0 - 2026-08-10

- Add a browser test suite running the refresh modules against real Chromium and
  a real Turbo build, covering `component_refresh.js`, which previously had no
  tests at all. Every batching defect that reached production passed the jsdom
  suite, because jsdom cannot model Turbo applying a morph, task boundaries
  between socket deliveries, or abort semantics.
- Verify the database server. Each adapter reports its version against the
  oldest one Solid Objects is exercised against, PostgreSQL 13, MySQL 8.0, and
  SQLite 3.35, and MySQL additionally confirms that Solid Objects tables use
  InnoDB, since a non-transactional engine would silently break fenced commits.
  The doctor reports this as `database_server` and warns rather than failing:
  refusing to run on an untested server would be a worse failure than running
  on one.
- Add `SolidObjects::WakeUpAdapters::Redis`, an optional cross-process wake-up
  using Redis publish and subscribe. This is the option for MySQL, which has no
  notification primitive. Measured cross-process wake-up latency drops from
  103.8 ms to 5.7 ms at p50. One background subscription per process fans out to
  every waiting role in memory. The `redis` gem is not a dependency of this gem,
  and `WakeUpAdapters.for` does not select it, so adopting Redis stays explicit.

## 0.8.0 - 2026-08-10

- Replace a supervised role whose thread died. A role that raised left its
  thread dead while the process kept running and quietly did less work; the
  supervisor now restarts it until shutdown is requested. Prune dead process
  records on an interval as part of the same monitor. Both intervals are
  configurable through `supervisor_monitor_interval` and
  `dead_process_cleanup_interval`.
- Run compatibility CI across the span the gemspec advertises: Ruby 3.3 and 3.4
  against Rails 8.0 and 8.1. The suite previously ran on one combination, so
  `>= 8.0` was a claim rather than a tested guarantee. Set `RAILS_VERSION` to
  pin a Rails line locally.
- Stop a synchronous lock retry from asking for a negative wait when its
  deadline expires between the check and the wait, which raised
  `ArgumentError: time interval must not be negative` instead of the timeout
  the caller expected. Found by the new compatibility matrix.
- Add `SolidObjects::WakeUpAdapters::Postgresql`, an optional cross-process
  wake-up using PostgreSQL notifications. In-process signalling cannot reach a
  worker process, so reactive delivery waited out `polling_interval`. With the
  adapter configured, measured cross-process wake-up latency drops from 103.7 ms
  to 2.9 ms at p50. The polling interval remains the upper bound, and neither
  signalling nor waiting raises into its caller. `WakeUpAdapters.for` selects
  notifications on PostgreSQL and the in-process default elsewhere; it is not
  the default, because the adapter opens a connection per waiting thread
  outside the pool and `LISTEN` does not survive a transaction-pooling proxy.

## 0.7.3 - 2026-08-09

- Coordinate batched component refreshes by revision as well as scope and batch
  name. Invalidations for one revision arrive as separate WebSocket messages, so
  the microtask merge could not see them all, and each request aborted the one
  before it. Only the last component updated. Same-revision requests now run
  alongside each other and every frame is applied; only a strictly newer
  revision supersedes an in-flight request. Frames already applied at a revision
  are not applied twice.

## 0.7.2 - 2026-08-09

- Render batched component partials as HTML regardless of the request format.
  The batch endpoint is requested with a JSON `Accept` header, so Rails looked
  for JSON templates, raised `ActionView::MissingTemplate`, and the batch
  returned 404 for applications whose components are ordinary
  `.html.erb` partials. The outer response is still JSON. Single-component
  refresh was never affected and is unchanged.
- Pass `registrations:` to `component_authorization_context`: one registration
  for a single refresh, all of them for a batch, so applications no longer have
  to inspect `params[:tokens]`. Callbacks accepting only `controller:` keep
  working unchanged.

## 0.7.1 - 2026-08-09

- Retry a contended SQLite write outside a synchronous deadline. Asynchronous
  enqueue had no Ruby-level retry budget, so it depended entirely on SQLite's
  busy handler and raised `SQLite3::BusyException` once concurrent writers
  exhausted it. Bounded by the new `lock_retry_attempts` setting.
- Pin every GitHub Actions reference to a commit SHA.
- Add a benchmark comparing individual, batched, and payload delivery for one
  mutation that changes three components.

## 0.7.0 - 2026-08-09

- Add `batch:` to reactive components. Components sharing a batch in one actor
  scope collapse into a single browser request per revision instead of one
  request per component. The new `GET /solid_objects/components/batch` endpoint
  returns HTML frames inside a documented JSON envelope, so Turbo morph and ERB
  rendering are unchanged while the contract stays machine readable. Duplicate
  notifications for the same batch and revision coalesce in the browser,
  unchanged components are never requested, and stale frames cannot overwrite a
  newer target. Components without `batch:` behave exactly as before.
- Add a JavaScript test suite for the browser modules, run in CI with Node's
  test runner and jsdom.

## 0.6.0 - 2026-08-09

- Add `broadcast_payload`, an actor DSL for sending one personalized JSON state
  payload over the actor stream a page already has open. The block runs once per
  subscriber with that subscriber's authorization context, so private state
  never crosses sessions. Payloads carry actor identity and the monotonic state
  revision, and both the channel and the browser drop stale revisions. Subscribe
  with `solid_object room, payloads: :playmat_state` and handle the
  `solid-objects:payload` DOM event. ERB component refreshes remain the default
  and are unchanged. A mutation that changes payload state without changing a
  declared observable still invalidates subscribers, through a revision-only
  broadcast that carries no observable value to the browser.

## 0.5.2 - 2026-08-09

- Read the database clock once per transaction instead of once per step, and
  resolve the SQLite busy wait from configuration instead of querying the
  connection for it. A synchronous call now issues 49 database queries instead
  of 66, which matters most on PostgreSQL and MySQL where every query is a
  network round trip.
- Apply every migration in the benchmark harness. It applied only the initial
  migration, so the `state_revision` column added in 0.4.0 was missing, every
  message failed at commit, and the synchronous benchmarks timed out.

## 0.5.1 - 2026-08-07

- Restore the SQLite busy wait that a synchronous invocation suspends for its
  deadline. Rails installs the busy wait as a Ruby busy handler through the
  sqlite3 `timeout` configuration, which `PRAGMA busy_timeout` reports as zero
  and silently replaces, so the previous save and restore left pooled
  connections with no busy handler at all. Every later writer on that
  connection, inside or outside Solid Objects, then failed immediately with
  `SQLite3::BusyException` instead of waiting for the lock. Suspend the busy
  wait only when the adapter can identify how to restore it, so an Active
  Record release that stops exposing the configured timeout loosens
  synchronous deadline bounds instead of stripping lock waiting from a shared
  pooled connection.

- Run the doctor round-trip probe on a dedicated caller process, and accept an
  explicit process registry in `SynchronousInvocation`, so the probe can no
  longer stop and delete a shared application caller process, release its
  activations, and unclaim its messages.
- Report doctor probe cleanup failures as a failed or warned check instead of
  raising a database lock error out of the command and leaking the probe
  caller process.
- Instrument component refreshes with actor identity, component name, key,
  dependencies, refresh method, revision, and outcome, excluding locals.

## 0.5.0 - 2026-08-07

- Add repeatable reactive components with signed string or integer keys and
  JSON-compatible partial locals.
- Add opt-in Turbo morph refreshes with superseded-request cancellation and
  browser-side actor revision fencing.
- Pass signed component keys and locals through request-time query
  authorization without broadcasting personalized HTML.

## 0.4.3 - 2026-08-07

- Bound SQLite caller-process registration, reuse, heartbeat, and synchronous
  result observation retries by the original invocation deadline.
- Load host application actors from `app/actors` before CLI workers start,
  including development environments with eager loading disabled.

## 0.4.2 - 2026-08-07

- Decode Action Cable broadcast payloads before parsing observable invalidations
  so scalar updates and component refreshes transmit as raw Turbo Stream HTML.

## 0.4.1 - 2026-08-07

- Load `SolidObjects::ActorChannel` with the gem and pass stream and component
  subscription tokens through Turbo-compatible `data-*` attributes.

## 0.4.0 - 2026-08-06

- Add dependency-driven live ERB components with request-time authorization,
  conventional partial resolution, revision fencing, refresh coalescing, and
  reconnect convergence without broadcasting personalized HTML.
- Persist a monotonic state revision for secure component refresh ordering.
- Retry SQLite synchronous lock contention in Ruby so a native busy wait
  cannot starve the thread holding the database lock.
- Allow maintainers to dispatch CI manually when a push webhook is dropped.

## 0.3.0 - 2026-08-06

- Reject application-record writes from actor handlers and provide registered
  same-database commit actions for fenced atomic changes.
- Reject synchronous invocation inside an open Solid Objects transaction and
  add adapter database deadlines, durable diagnostics, and recoverable results
  to sync timeouts.
- Guard handlers, observables, lifecycle hooks, and state migrations from
  direct application-record writes.
- Add dry-run-first bounded message, process, and opt-in actor-instance
  pruning, configurable retention, and graceful caller-process shutdown.
- Add authorized committed state snapshots, mutable JSON copies, commit-action
  instrumentation, and deterministic full-runtime Minitest draining.

## 0.2.1 - 2026-08-06

- Add `solid_objects:doctor` for configuration, schema, policy, runtime, and
  workerless synchronous round-trip verification.
- Add onboarding guidance for fit decisions, worker requirements,
  authorization, performance and row growth, retention, Sorbet, RuboCop, and
  migrations from existing state stores.
- Make the early-Action View engine boot regression explicit.

## 0.2.0 - 2026-08-06

- Make direct actor methods synchronous Durable Object-style RPC.
- Add explicit `sync` and `async` invocation modes.
- Let synchronous callers assist execution through the ordered mailbox using
  the same activation leases and fencing checks as workers.
- Add terminal domain rejections that roll back actor state without retrying or
  creating dead letters.
- Give each activation a unique token so concurrent callers in one process
  cannot share lease ownership.
- Fix Action View helper loading when Action View initializes before engine
  autoload paths.

## 0.1.0 - 2026-08-06

- Introduce the Rails engine, actor API, and `solid_objects` executable.
- Register public actor methods as durable messages and add method-style
  reference calls, ordered attribute reads, actor attribute accessors, and
  observable view helpers.
- Add ordered durable mailboxes with ready and claimed membership tables.
- Add renewable activation leases with monotonically increasing fencing
  generations.
- Add JSON actor state, versioned migrations, retries, and dead letters.
- Add transactional effects, actor-to-actor messages, and durable reminders.
- Add observable Turbo replacements through a durable broadcast outbox.
- Add authorized, fenced actor destruction with cascading mailbox, reminder,
  effect, broadcast, and dead-letter cleanup.
- Support SQLite, PostgreSQL, and MySQL.
