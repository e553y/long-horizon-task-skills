# Swarm-Loop Protocol

A harness-agnostic pattern for completing a large goal through a **coordinator**
that dispatches **sequential worker subagents**, where each worker's learnings
improve every later worker. All shared state lives on disk; the run directory is
the interface. Any agent harness (Claude Code, Codex, Antigravity, Cursor, …)
can play either role.

## Roles

- **Coordinator** — owns the todo queue, dispatches one worker at a time,
  reviews and commits work, folds follow-ups back into the queue, curates
  learnings. Never implements slices itself.
- **Worker** — a fresh subagent, briefed with `WORKER.md` + one todo item.
  Implements, **validates for real**, writes a report, signals DONE. Knows
  nothing except its briefing and the run directory.

## Run directory

One directory per run, created by the coordinator (default:
`<repo>/.swarm-runs/<slug>/`). It MUST be a real directory physically inside
the repo — not behind a symlink that resolves outside it, or workers hit
permission prompts on every write (see `omnigent-notes.md`):

```
runs/<slug>/
  GOAL.md          # the user's goal, verbatim + the agreed done-definition
  todo.md          # prioritized queue (format below)
  LEARNINGS.md     # curated, cumulative; every worker reads it first
                   # (UPPERCASE — distinct from a report's own learnings.md)
  reports/
    <item-id>/
      briefing.md  # the exact briefing sent to the worker (audit trail)
      synopsis.md  # what was done, files touched, how it was validated
      followups.md # incomplete pieces / discovered bugs, or "none"
      learnings.md # non-obvious findings, or "nothing surprising"
      DONE         # empty sentinel; worker's very last act
```

The report is **three separate files**, not one. A worker fills them
incrementally, so a slice that dies mid-run still leaves partial synopsis /
followups / learnings on disk rather than nothing (a real loss this contract
prevents — see the interrupted-worker lesson).

## todo.md format

Items are markdown sections, kept sorted by priority (highest first). The
coordinator is the only writer.

```markdown
## [ ] 003 — Saved-articles flow: save, view, unsave
priority: 2
worker: claude/sonnet        # optional routing hint: harness/model
spec: |
  What to build/do, concretely. Enough for a cold-start subagent.
validate: |
  How to prove it works (e.g. run on device/simulator, expected outcome).
hints: |
  (appended by coordinator from prior workers' learnings; may be empty)
```

Status markers: `[ ]` ready · `[~]` in progress · `[x]` done · `[!]` blocked
(needs user input or an unmet dependency; note why on the line below).

## Worker contract

Defined verbatim in `WORKER.md`. Summary of the deal:

1. Read the run's `LEARNINGS.md` and your item's `hints:` before starting.
2. Do only your item. Do not commit, do not edit `todo.md`, do not start
   other items.
3. Validate end-to-end as the item's `validate:` demands — "it compiles" is
   not validation.
4. Write three files under `reports/<item-id>/`, incrementally as you go:
   - **`synopsis.md`** — a few sentences: what was done, files touched, how it
     was validated (with artifact paths).
   - **`followups.md`** — incomplete pieces, discovered bugs, things you
     couldn't do, each as a self-contained mini-spec. Or `none`.
   - **`learnings.md`** — non-obvious/surprising solutions or facts a future
     worker would benefit from. Or `nothing surprising`.
5. Create the empty file `reports/<item-id>/DONE` as your **final act**.

## Coordinator loop

**Seed:** expand the goal into prioritized items (most important / critical-path
slices first), write `GOAL.md` + `todo.md`, and confirm the seed with the user
before dispatching the first worker.

**Then repeat until exit:**

1. Pick the top `[ ]` item; mark it `[~]`.
2. Render `WORKER.md` with the run dir + item into
   `reports/<id>/briefing.md`; dispatch a worker (see harness adapter, e.g.
   `SKILL.md` / `bin/` scripts). **Do not modify the working tree while the
   worker runs.**
3. Wait for `reports/<id>/DONE` (or worker failure).
4. Review `synopsis.md` + the actual diff:
   - Satisfactory → commit it (scoped, descriptive message), mark `[x]`.
   - Deficient → either fix trivially and commit, or re-queue with a sharper
     spec noting what went wrong. Never silently accept unvalidated work.
5. Fold `followups.md` into `todo.md` as new items, reprioritized against
   everything pending. Bug reports get a quick analysis and become items with
   their own `validate:` steps.
6. Fold the report's `learnings.md` into the run's `LEARNINGS.md` (curate:
   dedupe, keep it short), and copy directly-applicable ones into specific
   pending items' `hints:`.
7. Loop.

**Exit conditions:**
- `todo.md` has no `[ ]` or `[~]` items → done; summarize the run to the user.
- Only `[!]` items remain → stop and escalate to the user.
- Iteration budget reached (default 25 workers) or the same item fails twice
  → stop and escalate rather than burn.

## Invariants (the things that make this work)

- **Sequential workers.** One at a time. Workers share the coordinator's
  working tree; parallelism would corrupt commits and validation. If you ever
  parallelize, workers need isolated worktrees and this protocol needs a rev.
- **The filesystem is the interface.** Completion is the `DONE` sentinel, not
  transcript parsing and not the dispatch tool's own "completed" status. A
  subagent can report success having written nothing (observed: a native
  agent returned "completed" with only its opening sentence and zero files) —
  so the coordinator trusts the report files + `DONE` on disk, nothing else. State
  is `todo.md`, not anyone's memory. A run can be resumed by a different
  coordinator — even under a different harness — from the run directory alone.
- **The watcher is disposable; the worker is not.** Because completion lives
  on disk, whatever waits for `DONE` can die and be replaced with nothing
  lost. Do not tie worker liveness to a single blocking wait: host harnesses
  commonly cap one command at ~10 min, so a long blocking poll is killed
  mid-run while the worker keeps going. Wait with something that survives
  (re-pollable file check, an event monitor) and always cover the failure
  branch too — a silent watcher looks identical to a healthy one.
- **Learnings compound.** The whole point. Curating `LEARNINGS.md` and
  annotating `hints:` is coordinator work that must not be skipped.
- **Commit gating.** Only the coordinator commits, only after review.
