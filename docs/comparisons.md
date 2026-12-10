# Compare Solid Objects with other Rails tools

Each page compares Solid Objects with one tool on one real task. The Solid Objects actor and effect code on each page runs in the test suite.

| Page | The other tool | The task |
| --- | --- | --- |
| [Solid Queue limits_concurrency and Solid Objects](compare/solid-queue.md) | Solid Queue, the Rails 8 default job backend | Ordered billing sync for each customer |
| [GoodJob concurrency controls and Solid Objects](compare/good-job.md) | GoodJob, a PostgreSQL job backend | Ordered billing sync for each customer |
| [Temporal Ruby SDK and Solid Objects](compare/temporal.md) | Temporal, a durable workflow engine (the `temporalio` gem) | Ordered billing sync for each customer, and game rooms with turn timers |

## Problem guides

- [Prevent race conditions in Rails](guides/race-conditions.md)
- [Run jobs in order for each customer in Rails](guides/ordered-jobs.md)
- [Expiring reservations](guides/expiring-reservations.md)
- [Save state and queue work together](guides/transactional-outbox.md)
- [Keep turn-based room state through restarts](guides/turn-based-rooms.md)
- [One actor per chat](guides/one-actor-per-chat.md)
- [Re-dispatch stored inbox rows after a crash](guides/inbox-redispatch.md)

## Status

Solid Objects 1.0.0 shipped on October 13, 2026. One first-party application with more than 100,000 users runs it in production. That is a count of users, not a measure of load. See [versioning](versioning.md) and [maintenance and continuity](maintenance.md).
