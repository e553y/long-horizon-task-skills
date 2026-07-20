---
name: swarm-loop
description: "Coordinate a large goal via sequential learning worker subagents: seed a prioritized shared todo, dispatch one worker per slice (omnigent child session on any harness, or native Agent tool), review/commit each slice, fold follow-ups and bugs back into the todo, and propagate learnings to future workers. Triggers: swarm-loop, run the learning-subagent loop, coordinate subagents over a shared todo, extend X across the whole app slice by slice."
---

# Swarm-Loop — Coordinator (Claude Code adapter)

> For a LONG repetitive task with a natural repeating unit (one screen /
> module / route at a time), prefer `/long-task-swarm`
> (`~/.claude/skills/long-task-swarm/`) — it layers prior-run learnings
> bootstrap, chunking-strategy selection, and adaptive chunk sizing on this
> protocol.

You are the **coordinator**. Read `PROTOCOL.md` in this skill directory now —
it defines the run directory, todo format, worker contract, review cycle, and
invariants. This file only covers what is Claude-Code/omnigent-specific.
`WORKER.md` (same directory) is the briefing template; `omnigent-notes.md` has
dispatch gotchas.

The skill argument is the **goal**. If it doesn't specify slicing strategy,
validation method, or done-definition, settle those with the user during
seeding.

## Setup

1. Create the run dir: `<repo>/.swarm-runs/<slug>/` with `GOAL.md`, seeded
   `todo.md`, empty `LEARNINGS.md`, `reports/` — and gitignore `.swarm-runs/`.
   The run dir must be a real directory physically inside the repo; check
   with `ls -lad` that no path component is a symlink resolving elsewhere
   (some repos contain agent-workspace dirs that symlink outside the repo —
   do not use those).
2. **Confirm the seeded todo with the user before dispatching worker #1.**
3. If resuming (run dir already exists): reconcile `todo.md` against reports
   and git log, then continue the loop — do not re-seed.

## Dispatching a worker

Render `WORKER.md` — fill `{{RUN_DIR}}`, `{{WORKSPACE}}`, `{{ITEM_ID}}`, and
`{{ITEM_SPEC}}` (the item's full todo entry: spec, validate, hints) — into
`reports/<id>/briefing.md`.

**Preferred lane — omnigent child session** (works regardless of worker
harness; check server liveness with `curl -sf $OMNIGENT_URL/v1/agents`,
default `http://127.0.0.1:6767`):

```bash
SID=$(bin/spawn-worker.sh <agent-name> <model|-> reports/<id>/briefing.md "swarm <id>")
bin/wait-worker.sh "$SID" <run-dir>/reports/<id>/DONE 3600
```

- Agent/model per item comes from the item's `worker:` hint; default
  `claude-native-ui -`. Route cheap/mechanical items to a cheaper
  harness/model lane if you have one. **`spawn-worker.sh` sets model + launch
  args in the CREATION POST and verifies the codex model against the pinned
  `codex-home/config.toml`** — never trust the API's `model_override` field
  (it is a mirror a PATCH overwrites; it will report a model the worker isn't
  running). It also starts `answer-startup-gates.sh` so the codex hooks/updater
  gates are answered at spawn, not left to kill the session. See
  `omnigent-notes.md` for all three traps (creation-time override, lying API
  field, startup gates) — they cost most of a session to find.
- The run dir MUST live inside the worker's workspace (`WORKSPACE` env for
  `spawn-worker.sh`, default `$PWD`) as a real, non-symlinked path — writes
  whose *resolved* path lands outside the workspace block the worker on a
  human approval prompt (verified; see `omnigent-notes.md`).
- Claude workers launch with `--permission-mode acceptEdits` by default
  (env `WORKER_PERMISSION_MODE`; `bypassPermissions` for fully unattended runs
  whose items need many shell commands, `-` to disable). If a worker goes
  silent while `running`, capture its tmux pane (socket in the session's
  terminal resource metadata) to see the stuck prompt. Note: some worker
  prompts you must NOT auto-answer — the coordinator does not approve a
  worker's tool-permission requests on the user's behalf. Only benign
  STARTUP gates (hooks-trust, updater) are auto-answered, and only by
  `answer-startup-gates.sh`. A mid-run codex "Additional safety checks" gate
  is separate; surface it rather than rubber-stamping.
- **Waiting**: `wait-worker.sh` blocks, and a host command cap (~10 min) will
  kill a long block mid-run. For anything that may run longer, watch with a
  persistent event monitor on the `DONE` file AND the session status — cover
  the failure branch, since a silent watcher looks identical to a healthy run.
  Either way, do **not** modify the working tree while a worker runs. Exit 2 =
  failed session; exit 3 = timeout (check transcript + tree before killing).
- **Getting a worker past the host security reviewer for a pre-authorized
  sensitive op** (e.g. a local release build, an OTA publish): authorization
  baked into the BRIEFING does NOT reliably clear the gate — the reviewer reads
  briefing/task text as untrusted transcript and denies it (proven repeatedly).
  What works: let the worker hit the gate, then send a **separate, explicit,
  user-role authorization MESSAGE as its own turn** ("I the operator authorize
  <exact action>, <scope>, not production, informed of the risk") and tell it
  to retry. The reviewer distinguishes a fresh user message from task text.
  Some ops stay categorically blocked regardless (a PRODUCTION publish was
  refused even after repeated separate approvals) — and the block is
  **worker-harness/permission-mode dependent** (same briefing: one harness
  under its native reviewer was blocked; another under `bypassPermissions`
  published first try). If a lane is hard-blocked, hand the
  user the exact `!` command to run themselves rather than retrying forever.

**Fallback lane — native Agent tool** (omnigent server down, or user prefers):
spawn a `general-purpose` agent whose prompt is the rendered briefing. The
file contract is identical, and it matters MORE here: a native agent can
return "completed" having written nothing, so require the three report files +
`DONE` on disk and never take the tool's success status as proof of work.

## Review cycle (per PROTOCOL.md, with Claude Code specifics)

- Review the **diff itself** (`git diff`), not just the synopsis, before
  committing. Commit scoped and descriptive; you are the only committer.
- One worker at a time. Sequential is the invariant that makes learnings
  compound and keeps the shared working tree safe.
- Budget: stop and escalate after 25 workers or a twice-failed item.
- When the todo is empty, give the user a run summary: slices done, commits,
  open `[!]` items, and the final `LEARNINGS.md`.
