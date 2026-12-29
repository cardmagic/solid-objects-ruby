---
name: verify
description: Run the repository verification checks and collect evidence for the pull request description. Use before opening or updating a pull request, and whenever a change is claimed done.
---

# Verify

Run the real checks for the area you changed, then paste the exact commands
and their observed result lines into the pull request description. Use the
repository's own tasks and scripts; do not invent new tooling. Never write
"tests pass" without output.

## Always

```bash
bundle install
bundle exec rake
```

`bundle exec rake` runs the Minitest suite on SQLite, Standard Ruby, RuboCop,
RBS generation and validation, Steep, and Brakeman.

## Adapter, locking, lease, fencing, or claiming changes

Run `bundle exec rake test` against PostgreSQL and both MySQL clients with
dedicated, empty databases, and check the skip count in the summary line: a
skipped test looks exactly like a passing one there.

```bash
SOLID_OBJECTS_DATABASE_URL=postgresql://... bundle exec rake test
SOLID_OBJECTS_DATABASE_URL=mysql2://... bundle exec rake test
SOLID_OBJECTS_DATABASE_URL=trilogy://... bundle exec rake test
```

See `docs/local-testing.md` for database setup.

## Browser module or dashboard JavaScript changes

```bash
npm ci
npm test
npx playwright install --with-deps chromium
npm run test:browser
```

## Dashboard views or reactive ERB changes

Include screenshots in the pull request.

## Install, generator, or runtime process changes

```bash
bundle exec rake quickstart
```

Verify a runtime role through `solid_objects start` rather than in a test
process that has already loaded the constant it needs.

## Effect delivery or fencing changes

```bash
bundle exec rake at_least_once
bundle exec rake fencing
```

## Bug fixes

Show the reproducing test failing before the fix and passing after, and quote
the observed failure in the pull request.

## Evidence

Paste into the pull request description:

- The exact commands you ran.
- Their observed result lines: runs, assertions, failures, errors, skips.
- Screenshot links for UI changes.
- Any check you could not run, with the reason.

Contract, property, and constraint changes follow [ADR 0014: Contract-First Verification](../../../docs/adr/0014-contract-first-verification.md), which lists what counts as weakening a contract.
