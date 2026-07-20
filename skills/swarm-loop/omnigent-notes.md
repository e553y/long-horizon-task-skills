# Omnigent Dispatch Notes (gotchas & constraints)

The omnigent local server (default `http://127.0.0.1:6767`, no auth) is the
universal worker-dispatch lane: it can spawn child sessions on any installed
harness (claude-native-ui, codex-native-ui, antigravity-native-ui, cursor,
opencode, kiro, kimi, qwen, pi, …). `bin/spawn-worker.sh` / `bin/wait-worker.sh`
wrap it. Everything below is hard-won operational knowledge — read before
debugging.

## API shape

- `GET /v1/agents` — list agents; route by `name` (e.g. `codex-native-ui`).
- `POST /v1/sessions` — `{agent_id, parent_session_id, title, workspace}`.
- `PATCH /v1/sessions/{id}` — `{"model_override": "..."}` — **must happen
  BEFORE the first message** or the default model is locked in.
- `POST /v1/sessions/{id}/events` —
  `{"type":"message","data":{"role":"user","content":[{"type":"input_text","text":"..."}]}}`
  → returns `{queued:true}`.
- `GET /v1/sessions/{id}?include_items=true` — poll status/transcript. Items
  come back with `role=None`; transcript parsing is unreliable, which is why
  the protocol uses a DONE file sentinel instead.
- `DELETE /v1/sessions/{id}` — remove a (failed) session. Out-of-tree sessions
  that won't delete can be hidden via `archived=1` in `~/.omnigent/chat.db`
  `conversations`.

## Parent session discovery

Coordinator sessions hosted by omnigent should pass their own conversation id
as `parent_session_id` so workers are true child sessions. Tmux launch args
can be STALE — the reliable source is the newest
`~/.omnigent/logs/server/local-server-*.log`: the conv id currently POSTing
`/v1/sessions/conv_.../events` is you. Override with
`OMNIGENT_PARENT_SESSION=conv_...` if auto-detection picks wrong.

## Known failure modes

- **Codex startup timeout / status `failed`: the "Hooks need review" gate**
  (`wait_for_thread_started TimeoutError` in
  `~/.omnigent/logs/host-runner/runner-*.log`). Root cause (supersedes an
  earlier "MCP trust prompt" diagnosis): omnigent runs each
  codex session in a **private per-session CODEX_HOME** with the user's
  `config.toml` copied in. Codex keys hook trust to the config file path, so
  any user-config hook (e.g. a SessionStart hook) shows as
  "new or changed" in EVERY session — omnigent auto-trusts only its own
  policy hook, on purpose. The gate cannot be suppressed via launch args
  (hook evaluation happens in the app-server, and TUI-side `-c` overrides
  don't reach it). Fix: **`bin/answer-startup-gates.sh`**, which
  `spawn-worker.sh` starts at SPAWN time (not in the waiter — the gate kills
  the session before any wait begins; a run that waited with a
  Monitor instead of `wait-worker.sh` lost a worker to exactly this). It reads
  the gate from the worker's tmux pane and **inherits the user's trust from
  the default CODEX_HOME**: if every hook in `~/.codex/config.toml` has a
  `[hooks.state]` trust entry there (state keys look like
  `"<config-path>:<snake_case_event>:<group>:<hook>"`), answer "Trust all" so
  the hooks run in the worker too; otherwise answer "continue without trusting"
  — never trust on the user's behalf what they haven't. The codex **updater
  gate** ("Update now") is answered "skip" the same way. `wait-worker.sh` also
  fires one insurance sweep for standalone/resumed waits. Disable with
  `WORKER_AUTO_ANSWER=0`. Verified: a codex worker boots hands-free in ~60s
  with the user's SessionStart hooks demonstrably running.
  - **Startup gates only.** A codex **"Additional safety checks"** gate can
    appear MID-RUN ("1. Keep waiting / 2. Learn more"); it is not a startup
    gate and `answer-startup-gates.sh` does not touch it. "Keep waiting"
    approves nothing, but do not generalize to auto-answering mid-run gates —
    and NEVER auto-answer a worker's tool-permission prompt on the user's
    behalf (the host may block it anyway).

## Model selection for codex workers — THREE separate traps

1. **`model_override` must be set at session CREATION, not PATCHed.** Same shape as
   `terminal_launch_args`: the runner fetches launch config immediately and pins the
   model into the session's private `CODEX_HOME/config.toml` when the app-server
   starts. A PATCH lands too late — codex boots on the `model = ` default from the
   user's `~/.codex/config.toml`. `spawn-worker.sh` puts it in the POST body.
2. **`GET /v1/sessions` `model_override` is a LIAR — never verify with it.** It is a
   *mirror* of the per-session config.toml, and a PATCH overwrites the mirror. So a
   PATCH makes the API report the model you asked for while the worker runs a
   different one — a worker can run an entire slice on the wrong model with the
   API happily reporting the requested one; only the TUI footer shows the truth.
   **Ground truth** is the pinned line in
   `~/.omnigent/codex-native/<sha256(session_id)[:32]>/codex-home/config.toml`
   (bridge dir derivation verified). `spawn-worker.sh` reads that and exits 4 on
   mismatch.
3. **Do NOT try to pre-validate model ids against `[tui.model_availability_nux]`.**
   That table is a NUX badge COUNTER ("show the new-model chip N more times"), not
   an availability allowlist — models absent from it can work fine. A pre-flight
   built on it rejects valid models (tried and reverted). Also beware the
   trap-1 inference error: a worker that *asked* for model X and *ran* the config
   default is fully explained by a PATCH-too-late override — it is NOT evidence
   that X is unavailable on the account.

   An in-TUI `/model` switch rewrites the same pinned line, so a human override
   still wins — a handy rescue for a slice running the wrong model.

**Reasoning effort has the SAME mirror trap.** A `reasoning_effort` field in the
POST body only sets the API mirror for codex — it does NOT change what codex runs
(verified: POST said medium, API said medium, TUI footer said HIGH).
Codex effort comes from `model_reasoning_effort` in the session's pinned
`config.toml`, copied from `~/.codex/config.toml`. There is no clean per-session
override; to actually change it, change that global line (reversible) and **verify
via the TUI footer** — e.g. `<model> medium · ...` — never the API field.

**Codex session STARTUP failures are the trust-hook gate, not the model.** When a
codex session lands in `failed` with a startup timeout, the cause is the
"Hooks need review" prompt timing out (see the failure-modes section above) —
the startup-gate answerer handles it. Do not reach for a model explanation.

- **Workers stall on permission prompts for writes that RESOLVE outside the
  workspace — watch for symlinks.** Root-caused over 8 smoke tests:
  the run dir MUST be a real (non-symlinked) directory inside the session's
  `workspace`, because Claude checks the *resolved* path. A dir like
  `<repo>/.agent-workspace` that symlinks to somewhere under `$HOME` trips
  BOTH the edit-permission prompt (Write/Edit outside project) and the sandbox
  filesystem-access prompt for shell commands (`mkdir`/`touch` ask "allow
  access to X"), and neither project-settings allow rules nor
  `--permission-mode acceptEdits` will suppress them. With a real in-repo run
  dir + `acceptEdits`, a worker completes with zero prompts (~15s).
  Also learned along the way:
  - `spawn-worker.sh` passes `--permission-mode acceptEdits` (env
    `WORKER_PERMISSION_MODE`; `bypassPermissions` for fully unattended runs
    where Bash prompts are unacceptable) via the session's
    `terminal_launch_args`. These MUST be set in the `POST /v1/sessions` body
    — the runner launches the terminal immediately at creation, so a PATCH
    is always too late (verified: PATCHed args stored but
    `launch_args_count=0` at launch).
  - Workers should create the DONE sentinel with their file-write tool, not
    shell `touch` (sandboxed shell can prompt where a Write won't).
  - The coordinator CAN self-approve a stuck worker prompt: the session's
    terminal is a local tmux (socket in the session's terminal resource
    metadata); `tmux -S <sock> capture-pane -t main -p` shows the prompt and
    `send-keys -t main 1` answers it. Diagnostic of last resort, not a lane.
  - Omnigent's injected `evaluate-policy` hook is "no opinion" when no policy
    matches — it does not cause these prompts.
  - If a worker is silent but still `running`, suspect an unanswered prompt;
    capture its pane or tell the user to check the worker UI.
- **Sessions are resumable conversations, not live processes.** A nohup'd
  omnigent REPL dies with its shell's process group; "standby" workers mean
  you can resume the conversation, not that anything is running.

## Routing guidance for coordinators

- Default worker: same harness/family as the coordinator.
- Cheap/mechanical items → a cheaper harness/model lane if one is installed
  (e.g. `codex-native-ui` with an inexpensive model).
- Record any newly discovered model/harness constraint here.
