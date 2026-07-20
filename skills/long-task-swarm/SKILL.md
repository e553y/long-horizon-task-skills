---
name: long-task-swarm
description: "Run a LONG repetitive task by chunking it into a repeatable unit of work and driving sequential learning subagents over the chunks: bootstrap learnings from prior related swarm runs, pick a chunking strategy whose lessons transfer chunk-to-chunk, adaptively resize remaining chunks as evidence accumulates, and otherwise follow the swarm-loop protocol (review/commit each chunk, fold follow-ups back, compound learnings). Triggers: long-task-swarm, chunk a long task across learning subagents, do X for the entire app one screen/module/route at a time, sweep the whole codebase doing X."
---

# Long-Task-Swarm — Coordinator (chunking layer over swarm-loop)

This skill IS swarm-loop with a different seeding phase and an adaptive queue.
Read `~/.claude/skills/swarm-loop/PROTOCOL.md` now — run directory, todo
format, three-file report contract, DONE sentinel, review cycle, and
invariants all apply unchanged. Reuse swarm-loop's machinery directly
(absolute paths — this skill dir is typically reached via symlink, do not
resolve `../` from the symlinked location):

- Worker briefing template: `~/.claude/skills/swarm-loop/WORKER.md`
- Dispatch: `~/.claude/skills/swarm-loop/bin/spawn-worker.sh` / `wait-worker.sh`
- Dispatch gotchas: `~/.claude/skills/swarm-loop/omnigent-notes.md`
- Claude-Code/omnigent specifics (creation-time model override, startup gates,
  run-dir symlink trap, security-reviewer authorization-message playbook, how
  to wait safely): `~/.claude/skills/swarm-loop/SKILL.md` — one read, do not
  rediscover those traps.

The skill argument is the **long task**. What differs from plain swarm-loop is
everything below.

## Phase 0 — prior-run learnings bootstrap (cheap, token-budgeted)

Before seeding anything, check whether a closely-related swarm run already
paid for lessons you can inherit:

1. `ls <repo>/.swarm-runs/` and judge relatedness from the slugs.
2. For plausible matches only, read the first ~10 lines of that run's
   `GOAL.md` to confirm.
3. If one is closely related: read its `LEARNINGS.md` and copy the
   still-relevant entries into the new run's `LEARNINGS.md` under a
   `## Inherited from <slug> (<date>)` header. Curate — drop entries tied to
   that run's specific items; keep tooling truths, environment traps, fixture
   facts, and any `## Sizing decisions` calibration. Note the inheritance in
   the new `GOAL.md`.
4. If nothing is related, say so in one line and move on.

**Hard budget:** this phase is one `ls` plus at most a couple of short reads —
a quick scan of the expected directory, not an investigation. Do not grep the
repo, do not read report dirs, do not read more than one `LEARNINGS.md`.

## Phase 1 — chunking strategy (replaces free-form seeding)

Find the repeating unit of work for this task (screen, route, module,
endpoint, table, …). A good chunking strategy satisfies all four:

- **(a) Repeats** — the unit occurs many times across the task, so the same
  shape of work is done again and again.
- **(b) Learnings transfer** — doing one chunk teaches things (tooling,
  patterns, fixtures, traps) that make the next chunk cheaper. This is the
  criterion that makes the loop compound; a partition whose chunks share
  nothing gains nothing from this skill.
- **(c) Fits one worker** — a chunk, INCLUDING its validation, completes
  comfortably within a single worker session.
- **(d) Independently committable** — each chunk leaves the tree in a state
  the coordinator can review and commit on its own.

Then:

1. Enumerate the actual chunk instances with a cheap scan (e.g. list the
   screens/routes), and order them footpath/importance-first — early chunks
   should be the ones whose learnings unblock the most later chunks.
2. Write `GOAL.md` with the task, the agreed done-definition, AND a
   `## Chunking strategy` section stating the chosen unit, why it satisfies
   (a)-(d), and the enumeration source — a resumed coordinator must re-derive
   nothing.
3. Write `todo.md` where each item is one chunk, in the standard swarm-loop
   item format (spec / validate / worker / hints).
4. **Confirm the strategy + the chunk list with the user before dispatching
   worker #1** (same gate as swarm-loop).

## Phase 2 — the loop, plus a sizing checkpoint

Run the swarm-loop coordinator cycle unchanged (dispatch top ready chunk →
wait for DONE → review synopsis + diff → commit or re-queue → fold followups →
curate learnings into `LEARNINGS.md` + item `hints:`), with ONE addition:

**After each review, before dispatching the next worker, assess chunk size.**
This is coordinator judgment, not a mechanical rule. Signals:

- **Chunks too big** — workers time out or hit session caps; `followups.md`
  is mostly "didn't get to X"; validation gets skipped for time; items fail
  and are re-queued. → Split remaining chunks (e.g. one screen → its major
  states, one module → its files).
- **Chunks too small** — workers finish very fast with `nothing surprising`
  learnings several times in a row; your own review overhead rivals worker
  runtime. → Merge adjacent remaining chunks.

Rules for resizing:

- Rewrite **remaining `[ ]` items only** — never resize `[x]` or `[~]` items.
- Record every resize decision + the evidence for it in `LEARNINGS.md` under
  `## Sizing decisions`, so a resumed coordinator inherits the calibration and
  a future related run bootstraps it via Phase 0.
- Changing the chunk SIZE is yours to do; changing the chunking STRATEGY
  itself (a different unit) is a re-seed — stop and get the user's
  confirmation again, as in Phase 1.

## Exit

Same as swarm-loop (empty todo / all-blocked / budget), plus: the run summary
should state the final chunk-size calibration in one line (e.g. "one screen
per chunk held; merged trailing settings screens 2:1") — it is the most
reusable artifact for the next long task on this repo.
