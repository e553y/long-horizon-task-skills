# subagents-on-steroids

**Subagents on steroids** — two Claude Code skills for driving a large or long
task through *sequential learning subagents*.

A coordinator agent manages a shared, on-disk todo queue and dispatches one
worker subagent per slice of work. Each worker's non-obvious findings are
curated into a run-wide `LEARNINGS.md` that every later worker reads before
starting — so slice N+1 is cheaper than slice N. All shared state lives in
files, which makes runs auditable, resumable, and robust to subagents that
claim success without doing the work.

The two skills:

- **swarm-loop** — the core protocol: seeded todo queue, one worker per item,
  per-item review and commit by the coordinator, follow-ups folded back into
  the queue, learnings compounding across workers.
- **long-task-swarm** — a chunking layer on top of swarm-loop for long
  *repetitive* tasks ("do X for every screen/module/route"): it bootstraps
  learnings from prior related runs, selects a chunking strategy whose lessons
  transfer chunk-to-chunk, and adaptively resizes remaining chunks as evidence
  accumulates.

## How it works

Two roles, defined in `skills/swarm-loop/PROTOCOL.md`:

- **Coordinator** — owns `todo.md`, dispatches one worker at a time, reviews
  each slice's actual diff, commits it (or re-queues with a sharper spec),
  folds follow-ups back into the queue, and curates learnings. It never
  implements slices itself, and it is the only committer.
- **Worker** — a fresh subagent briefed with one todo item plus the run's
  accumulated `LEARNINGS.md`. It implements, validates end-to-end, writes its
  report, and signals completion. It knows nothing except its briefing and the
  run directory.

Each run lives in one directory inside the repo:

```
.swarm-runs/<slug>/
  GOAL.md          # the goal, verbatim + agreed done-definition
  todo.md          # prioritized queue; coordinator is the only writer
  LEARNINGS.md     # curated, cumulative; every worker reads it first
  reports/
    <item-id>/
      briefing.md  # exact briefing sent to the worker (audit trail)
      synopsis.md  # what was done, files touched, how validated
      followups.md # incomplete pieces / discovered bugs, or "none"
      learnings.md # non-obvious findings, or "nothing surprising"
      DONE         # empty sentinel; worker's very last act
```

**The filesystem is the interface.** Completion is the `DONE` sentinel on
disk, not the dispatch tool's "completed" status and not transcript parsing —
a subagent can report success having written nothing (observed in practice).
The worker's report is three separate files written *incrementally*, so a
worker that dies mid-slice still leaves a partial synopsis, follow-ups, and
learnings behind instead of nothing. Because all state is on disk, a run can
be resumed by a different coordinator — even on a different harness — from the
run directory alone.

**Learnings compound.** After each slice the coordinator folds the worker's
`learnings.md` into the run's `LEARNINGS.md` (deduped, kept short) and copies
directly-applicable lessons into pending items' `hints:`. Every later worker
starts with everything earlier workers paid to discover.

**Commit gating.** Workers never commit. The coordinator reviews the synopsis
*and* the actual `git diff` before committing each slice, and re-queues
deficient work rather than silently accepting it.

```mermaid
flowchart TD
    seed["Seed: GOAL.md + prioritized todo.md<br/>(confirmed with user)"] --> pick["Coordinator picks top todo item"]
    pick --> brief["Render briefing<br/>(item spec + LEARNINGS.md)"]
    brief --> worker["Worker subagent:<br/>implement + validate"]
    worker --> reports["reports/&lt;id&gt;/: synopsis, followups,<br/>learnings + DONE sentinel"]
    reports --> review["Coordinator reviews<br/>synopsis + actual diff"]
    review -->|satisfactory| commit["Commit slice"]
    review -->|deficient| requeue["Re-queue with sharper spec"]
    commit --> fold["Fold followups into todo.md<br/>curate LEARNINGS.md"]
    requeue --> fold
    fold -->|items remain| pick
    fold -->|todo empty| summary["Run summary to user"]
```

Workers run strictly **sequentially** — they share the coordinator's working
tree, and one-at-a-time is what makes learnings compound and commits safe.

## Which skill to use

- **swarm-loop** — a large *heterogeneous* goal you can slice into distinct
  prioritized deliverables ("build out feature X across the app").
- **long-task-swarm** — a long *repetitive* task with a natural repeating unit
  ("audit every screen", "migrate every route"). It runs the same protocol but
  replaces free-form seeding with chunking-strategy selection (the unit must
  repeat, transfer learnings, fit one worker session, and be independently
  committable), bootstraps `LEARNINGS.md` from prior related runs in
  `.swarm-runs/`, and resizes remaining chunks when workers run too long or
  finish trivially.

## Install

Symlink both skill directories into `~/.claude/skills/` under exactly these
names — `long-task-swarm` references swarm-loop's files at
`~/.claude/skills/swarm-loop/`, so the names matter:

```bash
git clone <this-repo-url> subagents-on-steroids
cd subagents-on-steroids
mkdir -p ~/.claude/skills
ln -s "$PWD/skills/swarm-loop" ~/.claude/skills/swarm-loop
ln -s "$PWD/skills/long-task-swarm" ~/.claude/skills/long-task-swarm
```

For Codex, the analogous location is `~/.codex/skills/`:

```bash
mkdir -p ~/.codex/skills
ln -s "$PWD/skills/swarm-loop" ~/.codex/skills/swarm-loop
ln -s "$PWD/skills/long-task-swarm" ~/.codex/skills/long-task-swarm
```

## Usage

In Claude Code:

```
/swarm-loop <your large goal>
/long-task-swarm <your long repetitive task>
```

The coordinator sets up `.swarm-runs/<slug>/` inside the repo, seeds
`GOAL.md` + `todo.md`, and then **stops to confirm the seeded plan with you**
before dispatching the first worker — for long-task-swarm this includes the
chosen chunking strategy and the enumerated chunk list. After you confirm, it
runs the loop: dispatch worker → wait for `DONE` → review diff → commit or
re-queue → fold follow-ups and learnings → next worker. When the queue is
empty (or the budget of 25 workers is hit, or an item fails twice) it stops
and gives you a run summary.

Add `.swarm-runs/` to your `.gitignore` — the coordinator does this on setup.

## Requirements and notes

- Works out of the box with Claude Code's native Agent tool as the worker
  dispatch lane — no extra infrastructure needed.
- An optional **omnigent** dispatch lane can spawn workers as child sessions
  on other harnesses (Codex, Cursor, opencode, …); see
  `skills/swarm-loop/omnigent-notes.md` for the API shape and its known
  operational traps. If the omnigent server isn't running, the skills fall
  back to the native Agent tool.
- Interrupting a run is safe: state is `todo.md` plus the report files, so
  re-invoking the skill in the same repo resumes from the existing run
  directory.

## License

MIT — see [LICENSE](LICENSE).
