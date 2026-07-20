#!/usr/bin/env bash
# spawn-worker.sh — dispatch a swarm-loop worker as an omnigent child session.
#
# Usage: spawn-worker.sh <agent-name> <model|-> <briefing-file> [title]
#   agent-name     omnigent agent, e.g. claude-native-ui, codex-native-ui
#   model          model_override, or "-" for agent default
#   briefing-file  rendered WORKER.md briefing to send as the first message
#   title          optional session title (default: swarm-loop worker)
#
# Env: OMNIGENT_URL (default http://127.0.0.1:6767)
#      OMNIGENT_PARENT_SESSION (conv_... ; else auto-detected from server log)
#      WORKSPACE (default $PWD)
#      WORKER_PERMISSION_MODE (claude harness only; default acceptEdits.
#        acceptEdits = auto-accept file edits, Bash still prompts;
#        bypassPermissions = no prompts at all; "-" = harness default.
#        Project-settings allowlists do NOT reach omnigent claude workers —
#        this launch arg is the reliable lever; see omnigent-notes.md.)
#
# Prints the new session id (conv_...) on stdout. Exits non-zero on failure.
set -euo pipefail

AGENT_NAME="${1:?agent-name required}"
MODEL="${2:?model required (or '-')}"
BRIEFING_FILE="${3:?briefing-file required}"
TITLE="${4:-swarm-loop worker}"
BASE="${OMNIGENT_URL:-http://127.0.0.1:6767}"
WORKSPACE="${WORKSPACE:-$PWD}"

[ -s "$BRIEFING_FILE" ] || { echo "briefing file missing/empty: $BRIEFING_FILE" >&2; exit 1; }

# NOTE: do NOT try to pre-validate the model id against
# `[tui.model_availability_nux]` in ~/.codex/config.toml. That table is a NUX
# badge COUNTER ("show the new-model chip N more times"), not an availability
# allowlist — models absent from it can work fine. A check built on it rejects
# valid models. (Tried and reverted.)

# --- resolve agent id by name ---
AGENT_ID=$(curl -sf --max-time 10 "$BASE/v1/agents" | python3 -c '
import json,sys
name=sys.argv[1]
for a in json.load(sys.stdin)["data"]:
    if a["name"]==name:
        print(a["id"]); break
else:
    sys.exit(f"no omnigent agent named {name!r}")
' "$AGENT_NAME")

# --- resolve parent session (own conversation) ---
PARENT="${OMNIGENT_PARENT_SESSION:-}"
if [ -z "$PARENT" ]; then
  LOG=$(ls -t "$HOME"/.omnigent/logs/server/local-server-*.log 2>/dev/null | head -1 || true)
  if [ -n "$LOG" ]; then
    PARENT=$(grep -oE 'POST /v1/sessions/conv_[a-f0-9]+/events' "$LOG" | tail -1 | grep -oE 'conv_[a-f0-9]+' || true)
  fi
fi
if [ -z "$PARENT" ]; then
  echo "warn: no parent session found (set OMNIGENT_PARENT_SESSION); spawning top-level" >&2
fi

# --- create session (launch args must be present AT creation: the runner
# --- auto-launches the terminal immediately, before any PATCH can land) ---
PERM_MODE="${WORKER_PERMISSION_MODE:-acceptEdits}"
SESSION_ID=$(python3 - "$AGENT_ID" "$PARENT" "$TITLE" "$WORKSPACE" "$AGENT_NAME" "$PERM_MODE" "$MODEL" <<'EOF' | \
  curl -sf --max-time 15 -X POST "$BASE/v1/sessions" -H 'Content-Type: application/json' -d @- | \
  python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])'
import json,sys
agent_id,parent,title,ws,agent_name,perm,model=sys.argv[1:8]
body={"agent_id":agent_id,"title":title,"workspace":ws}
if parent: body["parent_session_id"]=parent
# model_override MUST be set at CREATION, not PATCHed after: the runner fetches
# launch config immediately and (for codex) pins the model into the per-session
# config.toml at app-server start. A later PATCH only rewrites the mirrored
# field, so the API reports a model the worker is not running.
if model!="-": body["model_override"]=model
# NOTE: a `reasoning_effort` POST field only sets the API MIRROR for codex (same
# lying-mirror trap as model_override) — it does NOT change what codex runs. Codex
# effort comes from `model_reasoning_effort` in the session's pinned config.toml,
# copied from the user's ~/.codex/config.toml. To actually change it, change that
# (verify via the TUI footer, the ground truth — the API field and the mirror lie).
if agent_name.startswith("claude") and perm!="-":
    body["terminal_launch_args"]=["--permission-mode",perm]
# (codex: startup gates like "Hooks need review" cannot be suppressed via
# launch args — hook trust is keyed to the per-session CODEX_HOME config
# path. answer-startup-gates.sh auto-answers them instead; see omnigent-notes.md.)
print(json.dumps(body))
EOF
)
[ -n "$SESSION_ID" ] || { echo "session creation failed" >&2; exit 1; }

# --- verify the model the worker is ACTUALLY running (codex) ---
# Do NOT trust GET /v1/sessions' model_override: it is a MIRROR of the per-session
# config.toml, and a PATCH overwrites the mirror, so the API will happily report a
# model the worker never ran (observed: worker ran the user's config default for a
# whole slice while the API reported the requested model — caught only by a human
# reading the TUI footer). Ground truth is the `model =` line omnigent pins into
# the session's private CODEX_HOME, which is what codex boots with.
if [ "$MODEL" != "-" ] && [ "${WORKER_VERIFY_MODEL:-1}" != "0" ] && \
   printf '%s' "$AGENT_NAME" | grep -q '^codex'; then
  # bridge dir is deterministic: sha256(session_id)[:32] (verified)
  BRIDGE=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(sys.argv[1].encode()).hexdigest()[:32])' "$SESSION_ID")
  CFG="$HOME/.omnigent/codex-native/$BRIDGE/codex-home/config.toml"
  PINNED=""
  for _ in $(seq 1 15); do
    sleep 2
    [ -f "$CFG" ] && PINNED=$(grep -m1 '^model = ' "$CFG" | cut -d'"' -f2)
    [ -n "$PINNED" ] && break
  done
  if [ -n "$PINNED" ] && [ "$PINNED" != "$MODEL" ]; then
    echo "MODEL MISMATCH: asked for '$MODEL' but codex boots with '$PINNED'." >&2
    echo "The model id is probably unavailable on this account. Deleting session" >&2
    echo "$SESSION_ID rather than silently running a slice on the wrong model." >&2
    curl -sf --max-time 10 -X DELETE "$BASE/v1/sessions/$SESSION_ID" >/dev/null 2>&1 || true
    exit 4
  fi
  [ -z "$PINNED" ] && echo "warn: could not confirm codex model; check the TUI footer." >&2
fi

# --- answer benign STARTUP gates in the background ---
# Must happen at spawn time, not in the waiter: an unanswered codex gate kills the
# session ("app-server never started a thread"), and the caller may wait with
# something other than wait-worker.sh. Detached so spawn still returns promptly.
if printf '%s' "$AGENT_NAME" | grep -q '^codex'; then
  nohup "$(dirname "$0")/answer-startup-gates.sh" "$SESSION_ID" 150 \
    >/dev/null 2>&1 &
fi

# --- send the briefing as the first turn ---
python3 - "$BRIEFING_FILE" <<'EOF' | \
  curl -sf --max-time 15 -X POST "$BASE/v1/sessions/$SESSION_ID/events" \
    -H 'Content-Type: application/json' -d @- >/dev/null
import json,sys
text=open(sys.argv[1]).read()
print(json.dumps({"type":"message","data":{"role":"user","content":[{"type":"input_text","text":text}]}}))
EOF

echo "$SESSION_ID"
