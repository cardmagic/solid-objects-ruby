# ADR 0014: Contract-First Verification

- Status: Accepted
- Date: 2026-12-29

## Context

Agent-written code is cheap; review is the bottleneck. Reading every line of
every pull request does not scale, and review that reads only implementation
lines misses the claims the code is supposed to guarantee. Example tests make
this worse: they encode one author's assumptions as fixed cases, so they can
be overfit — green while the surrounding invariant is broken, and easy to
weaken by deleting the one case that fails.

This repository's core claims are correctness claims: one active activation
per actor identity, at-least-once effect delivery with fencing, atomic fenced
commits of state and effects, and recovery after a crash. Those claims deserve
machine-checked guarantees instead of line-by-line reading.

## Decision

High-leverage seams carry explicit contracts: preconditions, postconditions,
and invariants written down next to the code they govern.

For stored-state invariants, in order of strength:

- Database constraints come first. A constraint the database checks cannot be
  bypassed by a code path that forgot the check.
- Property-based tests check the invariants that cannot live in the schema,
  over generated inputs instead of a fixed list of examples.
- Method contracts are added where the type-checking tooling supports them.

Resource budgets belong to the same contract set: ceilings such as a maximum
query count, stated as numbers a test asserts.

Reviewers review contracts, not every implementation line. Three questions
cover a pull request:

1. Did any contract, schema, or authorization boundary change?
2. Do the contracts match the requirement?
3. Did the verification harness pass?

## Consequences

- Contract, property, and constraint files are protected. Changing one is a
  deliberate, reviewed decision, not a side effect of a refactor.
- Runtime checks and property tests are checked contracts, not proofs. They
  make breaking an invariant expensive and visible; they do not prove the
  absence of bugs. Documentation describes them as checked contracts, never
  as formal verification.
- A failing contract points at the seam it governs, so review can focus there
  instead of re-reading every caller.

## What Counts as Weakening a Contract

All of the following weaken a contract and require explicit review:

- Deleting or skipping a contract, property, constraint, or budget.
- Loosening a precondition, postcondition, invariant, or database constraint.
- Reducing generated cases or widening a budget.
- Adding a broad rescue or escape hatch that bypasses a check.
- Editing this ADR.
