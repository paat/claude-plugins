#!/usr/bin/env bash
# Grok tribunal leg: deterministic read-only review with inspect → finalize resume.
# Never reports success on progress-only output; recovers timeout/incomplete via
# a read-only allowlist resume of the same session instructed not to use tools (issues #331, #721).
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/lib.sh"

if [ "${TRIBUNAL_GROK:-on}" = "off" ]; then tribunal_disabled grok "Grok leg disabled via TRIBUNAL_GROK=off"; exit 0; fi
GROK_RECOVERY="${TRIBUNAL_GROK_RECOVERY:-permit}"
case "$GROK_RECOVERY" in
  permit|reject) ;;
  *) tribunal_error grok "invalid TRIBUNAL_GROK_RECOVERY '$GROK_RECOVERY' (allowed: permit, reject)"; exit 0 ;;
esac
command -v grok >/dev/null 2>&1 || { tribunal_error grok "Grok CLI not on PATH"; exit 0; }
# Dead OIDC sessions fail at execution with "Not signed in"; catch early like Claude (issue #374).
tribunal_grok_authenticated || {
  tribunal_error grok "Grok CLI is not signed in (no usable auth.json / XAI_API_KEY). For Max/OAuth: grok login --device-code"
  exit 0
}

GROK_MODEL="${TRIBUNAL_GROK_MODEL:-grok-4.7}"
RISK_EFFORT="$(tribunal_risk_effort grok 2>&1)" || { tribunal_error grok "$RISK_EFFORT"; exit 0; }
GROK_EFFORT="${TRIBUNAL_GROK_EFFORT:-$RISK_EFFORT}"
INSPECT_DEFAULT_TIMEOUT=600
INSPECT_DEFAULT_MAX_TURNS=30
if [ "${TRIBUNAL_RISK:-}" = T3 ]; then
  INSPECT_DEFAULT_MAX_TURNS=60
fi
INSPECT_TIMEOUT="${TRIBUNAL_GROK_TIMEOUT_SECONDS:-$INSPECT_DEFAULT_TIMEOUT}"
FINALIZE_TIMEOUT="${TRIBUNAL_GROK_FINALIZE_TIMEOUT_SECONDS:-120}"
INSPECT_MAX_TURNS="${TRIBUNAL_GROK_MAX_TURNS:-$INSPECT_DEFAULT_MAX_TURNS}"
FINALIZE_MAX_TURNS="${TRIBUNAL_GROK_FINALIZE_MAX_TURNS:-6}"
# Clamp knobs so a mis-set env cannot hang the panel indefinitely (lower + upper).
case "$INSPECT_TIMEOUT" in ''|*[!0-9]*) INSPECT_TIMEOUT="$INSPECT_DEFAULT_TIMEOUT" ;; esac
case "$FINALIZE_TIMEOUT" in ''|*[!0-9]*) FINALIZE_TIMEOUT=120 ;; esac
case "$INSPECT_MAX_TURNS" in ''|*[!0-9]*) INSPECT_MAX_TURNS="$INSPECT_DEFAULT_MAX_TURNS" ;; esac
case "$FINALIZE_MAX_TURNS" in ''|*[!0-9]*) FINALIZE_MAX_TURNS=6 ;; esac
[ "$INSPECT_TIMEOUT" -ge 30 ] || INSPECT_TIMEOUT=30
[ "$INSPECT_TIMEOUT" -le 1800 ] || INSPECT_TIMEOUT=1800
[ "$FINALIZE_TIMEOUT" -ge 15 ] || FINALIZE_TIMEOUT=15
[ "$FINALIZE_TIMEOUT" -le 600 ] || FINALIZE_TIMEOUT=600
[ "$INSPECT_MAX_TURNS" -ge 1 ] || INSPECT_MAX_TURNS=1
[ "$INSPECT_MAX_TURNS" -le 80 ] || INSPECT_MAX_TURNS=80
[ "$FINALIZE_MAX_TURNS" -ge 1 ] || FINALIZE_MAX_TURNS=1
[ "$FINALIZE_MAX_TURNS" -le 20 ] || FINALIZE_MAX_TURNS=20

# Stamp only runner-observed execution; absent CLI effort flags leave effort unknown.
stamp_grok_execution() {
  local phase="$1" inspect_rc="$2" requested="$3" executed="$4"
  jq -c --arg phase "$phase" --argjson inspect_rc "$inspect_rc" \
    --arg requested "$requested" --arg executed "$executed" '
    if has("error") or .status == "disabled" then .
    else .grok_execution = {
      verdict_phase:(if $phase == "" then null else $phase end),
      inspect_exit_code:$inspect_rc,
      requested_effort:(if $requested == "" then null else $requested end),
      verdict_effort:(if $executed == "" then null else $executed end)}
    end'
}

BASE_REF="$(tribunal_base_ref)"
# Capture host auth path before HOME isolation. Copy (never symlink) so OIDC refresh
# token rotation under the scratch home can be written back to the host (issue #374).
AUTH_SRC="$(tribunal_grok_auth_file)"
TMPDIR="$(mktemp -d)" || exit 1
ISOLATED_HOME="$TMPDIR/grok-home"
AUTH_ISOLATED="$ISOLATED_HOME/.grok/auth.json"
tribunal_grok_cleanup() {
  # Write refreshed tokens home before deleting the scratch tree.
  tribunal_grok_auth_writeback "$AUTH_ISOLATED" "$AUTH_SRC" 2>/dev/null || true
  rm -rf "$TMPDIR"
}
GROK_ACTIVE_PHASE=""
GROK_CHILD_PID=""
GROK_GRACE_INTERRUPTED=0
GROK_FINALIZE_INTERRUPTED=0
GROK_INSPECT_STARTED=0
GROK_TERM_INTERRUPTED=0
GROK_WAIT_INTERRUPTED=0
# SIGTERM from the collector's post-quorum grace: stop the inspect child and fall
# through to finalize. Bash only runs traps between foreground commands or during
# `wait`, so run_grok waits on a background child.
tribunal_grok_on_term() {
  GROK_TERM_INTERRUPTED=1
  GROK_WAIT_INTERRUPTED=1
  if [ "$GROK_ACTIVE_PHASE" = inspect ]; then
    [ -z "$GROK_CHILD_PID" ] || kill -TERM "$GROK_CHILD_PID" 2>/dev/null || true
  elif [ "$GROK_ACTIVE_PHASE" = finalize ]; then
    GROK_FINALIZE_INTERRUPTED=1
    [ -z "$GROK_CHILD_PID" ] || kill -TERM "$GROK_CHILD_PID" 2>/dev/null || true
  else
    exit 143
  fi
}
trap 'tribunal_grok_cleanup' EXIT
# SIGUSR1 from the collector's post-quorum grace: stop inspect, but never interrupt
# an already-running finalize.
tribunal_grok_on_grace() {
  GROK_WAIT_INTERRUPTED=1
  if [ "$GROK_ACTIVE_PHASE" = inspect ] && [ "$GROK_GRACE_INTERRUPTED" -eq 0 ]; then
    GROK_GRACE_INTERRUPTED=1
    [ -z "$GROK_CHILD_PID" ] || kill -TERM "$GROK_CHILD_PID" 2>/dev/null || true
  elif [ "$GROK_ACTIVE_PHASE" = finalize ]; then
    # Grace does not interrupt an already-in-progress finalize within its timeout.
    :
  elif [ -z "$GROK_ACTIVE_PHASE" ] && [ "$GROK_INSPECT_STARTED" -eq 0 ]; then
    exit 143
  fi
}
trap 'tribunal_grok_on_term' TERM
trap 'tribunal_grok_on_grace' USR1
tribunal_prepare_review_input "$TMPDIR" || exit 1
DIFF_FILE="$TRIBUNAL_REVIEW_INPUT_DIR/review.diff"
CONTEXT_FILE="$TRIBUNAL_REVIEW_INPUT_DIR/context.md"
PROMPT_FILE="$TMPDIR/prompt.md"
FINALIZE_PROMPT="$TMPDIR/finalize.md"
REPO_ROOT="$(tribunal_repo_root)"
WALK_ROOT="$(tribunal_walk_root "$TMPDIR/walk")" \
  || { tribunal_error grok "cannot prepare a checkout without the repository's untracked .env files"; exit 0; }
tribunal_prepare_diff "$DIFF_FILE" || { tribunal_error grok "cannot diff against $BASE_REF"; exit 0; }
DIFF_STAT="$(tribunal_take_diff_stat "$DIFF_FILE")"
[ -s "$DIFF_FILE" ] || {
  tribunal_empty grok "$GROK_MODEL" "$BASE_REF" "$DIFF_STAT" | stamp_grok_execution "" null "" ""
  exit 0
}
tribunal_context_block "$REPO_ROOT" "$CONTEXT_FILE"
tribunal_review_prompt grok "$DIFF_FILE" "$CONTEXT_FILE" "repo-walking" > "$PROMPT_FILE"
# Inline the diff so the leg does not depend on grok reading a path outside --cwd.
# Grok may still repo-walk with read_file/list_dir/grep to verify cross-file effects.
{
  printf '\n\n===== BEGIN UNIFIED DIFF (authoritative; review only these changed lines) =====\n'
  cat "$DIFF_FILE"
  printf '\n===== END UNIFIED DIFF =====\n'
  printf '\nCompletion contract: after gathering evidence, emit the review JSON matching the schema and stop. Do not end on a plan or progress announcement without the JSON verdict.\n'
} >> "$PROMPT_FILE"

# Finalize re-inlines the authoritative diff so a finalize resume (under the
# read-only allowlist, instructed not to use tools) can still produce a real
# review even if session recall of the inspect turn is thin.
# Never instruct the model to manufacture APPROVE merely because tools failed.
{
  cat <<'EOF'
Stop inspecting. Do not use tools. Emit the final review JSON matching the required schema now.

Rules for this finalize turn:
- Output the structured review only (provider, model, findings, summary with verdict).
- Base the verdict on the unified diff below (authoritative) plus any evidence already gathered in this session. Tool use was optional verification only; the diff alone is enough to review.
- Verdict must be APPROVE, NEEDS_WORK, or BLOCK from reviewing that diff — never invent APPROVE because inspection timed out or tools were unavailable.
- Never reply with a plan, progress announcement, or blocked-tool narrative alone.

===== BEGIN UNIFIED DIFF (authoritative; review only these changed lines) =====
EOF
  cat "$DIFF_FILE"
  printf '\n===== END UNIFIED DIFF =====\n'
} > "$FINALIZE_PROMPT"

# Isolate host user config (Claude skills/hooks/CLAUDE.md, GROK_SANDBOX inheritance) while
# preserving auth via a durable copy. The child runs with a scratch HOME + GROK_HOME so host
# ~/.claude is not scanned. Sessions live under this scratch home for the duration of the
# script so inspect → finalize resume stays deterministic. EXIT trap write-backs auth.json.
mkdir -p "$ISOLATED_HOME/.grok" "$ISOLATED_HOME/.claude"
if [ -f "$AUTH_SRC" ]; then
  # Regular file copy only — symlink + atomic replace severs host OIDC refresh (issue #374).
  cp -a "$AUTH_SRC" "$AUTH_ISOLATED"
fi
provider_grok_write_isolated_config "$ISOLATED_HOME/.grok/config.toml"

# Schema path via plugin root (TRIBUNAL_PLUGIN_ROOT / CLAUDE_PLUGIN_ROOT /
# SCRIPT_DIR/..) so wrappers still resolve it; fail loud if missing/empty so
# --json-schema never gets EOF garbage (issue #378).
SCHEMA_FILE="$(tribunal_review_schema)"
if [ ! -f "$SCHEMA_FILE" ]; then
  tribunal_error grok "review schema missing at $SCHEMA_FILE (set TRIBUNAL_PLUGIN_ROOT or CLAUDE_PLUGIN_ROOT)"
  exit 0
fi
SCHEMA_JSON="$(jq -c . "$SCHEMA_FILE" 2>/dev/null || true)"
if [ -z "$SCHEMA_JSON" ] || ! printf '%s' "$SCHEMA_JSON" | jq -e . >/dev/null 2>&1; then
  tribunal_error grok "cannot load review schema JSON from $SCHEMA_FILE"
  exit 0
fi

# Sandbox: caller override > default none.
# Tools allowlist is the mutation control; the development container is the
# security boundary (same rationale as Codex). Kernel read-only needs
# unprivileged user namespaces and dies inside many containers (issue #378).
# Opt into kernel isolation with TRIBUNAL_GROK_SANDBOX=read-only where bwrap works.
# Invalid explicit values fail loud (typo must not silently drop isolation).
if [ -n "${TRIBUNAL_GROK_SANDBOX:-}" ]; then
  GROK_SANDBOX_PROFILE="$TRIBUNAL_GROK_SANDBOX"
elif [ -n "${GROK_SANDBOX:-}" ]; then
  GROK_SANDBOX_PROFILE="$GROK_SANDBOX"
else
  GROK_SANDBOX_PROFILE=none
fi
case "$GROK_SANDBOX_PROFILE" in
  none|read-only|off) ;;
  *)
    tribunal_error grok "invalid Grok sandbox profile '$GROK_SANDBOX_PROFILE' (allowed: none, read-only, off)"
    exit 0
    ;;
esac
# Permission mode: dontAsk cancels multi-turn inspect in practice (issue #378).
if [ -n "${TRIBUNAL_GROK_PERMISSION_MODE:-}" ]; then
  GROK_PERMISSION_MODE="$TRIBUNAL_GROK_PERMISSION_MODE"
else
  GROK_PERMISSION_MODE=bypassPermissions
fi
case "$GROK_PERMISSION_MODE" in
  default|acceptEdits|auto|dontAsk|bypassPermissions|plan) ;;
  *)
    tribunal_error grok "invalid Grok permission mode '$GROK_PERMISSION_MODE' (allowed: default, acceptEdits, auto, dontAsk, bypassPermissions, plan)"
    exit 0
    ;;
esac

SESSION_ID="$(tribunal_grok_new_session_id)"
INSPECT_OUT="$TMPDIR/inspect.out"
INSPECT_ERR="$TMPDIR/inspect.err"
FINALIZE_OUT="$TMPDIR/finalize.out"
FINALIZE_ERR="$TMPDIR/finalize.err"
LAST_OUT="$INSPECT_OUT"
LAST_ERR="$INSPECT_ERR"
LAST_RC=0

READONLY_TOOLS="read_file,list_dir,grep"

# Shared env: sandbox profile + read-only tools allowlist (inspect and finalize;
# empty --tools removes the allowlist on Grok CLI, issue #721).
# Propagate GROK_SANDBOX so the CLI flag and env agree; never env -u it away.
run_grok() {
  local phase="$1" tools="$2" max_turns="$3" timeout_s="$4" out="$5" err="$6" prompt="$7"
  if [ -z "${tools//[[:space:],]/}" ]; then
    tribunal_error grok "refusing Grok invocation with empty --tools allowlist (phase=${phase:-unknown})"
    exit 0
  fi
  local -a session_args=() effort_args=()
  if [ "$phase" = inspect ]; then
    session_args=(--session-id "$SESSION_ID")
    [ -z "$GROK_EFFORT" ] || effort_args=(--reasoning-effort "$GROK_EFFORT")
  else
    session_args=(--resume "$SESSION_ID")
    effort_args=(--reasoning-effort low)
  fi
  GROK_ACTIVE_PHASE="$phase"
  [ "$phase" != inspect ] || GROK_INSPECT_STARTED=1
  HOME="$ISOLATED_HOME" \
    GROK_HOME="$ISOLATED_HOME/.grok" \
    GROK_SANDBOX="$GROK_SANDBOX_PROFILE" \
    timeout -k 10 "$timeout_s" grok --model "$GROK_MODEL" ${effort_args[@]+"${effort_args[@]}"} --output-format json \
    --json-schema "$SCHEMA_JSON" \
    --tools "$tools" \
    --sandbox "$GROK_SANDBOX_PROFILE" \
    --permission-mode "$GROK_PERMISSION_MODE" \
    --disable-web-search \
    --no-subagents --no-plan --no-memory \
    --max-turns "$max_turns" \
    "${session_args[@]}" \
    --cwd "$WALK_ROOT" --prompt-file "$prompt" \
    > "$out" 2> "$err" &
  GROK_CHILD_PID=$!
  if [ "$GROK_TERM_INTERRUPTED" -eq 1 ] \
      || { [ "$phase" = inspect ] && [ "$GROK_GRACE_INTERRUPTED" -eq 1 ]; } \
      || { [ "$phase" = finalize ] && [ "$GROK_FINALIZE_INTERRUPTED" -eq 1 ]; }; then
    kill -TERM "$GROK_CHILD_PID" 2>/dev/null || true
  fi
  local wait_rc=0
  while true; do
    GROK_WAIT_INTERRUPTED=0
    wait_rc=0
    wait "$GROK_CHILD_PID" || wait_rc=$?
    if [ "$GROK_WAIT_INTERRUPTED" -eq 1 ] || kill -0 "$GROK_CHILD_PID" 2>/dev/null; then
      continue
    fi
    break
  done
  GROK_CHILD_PID=""
  GROK_ACTIVE_PHASE=""
  return "$wait_rc"
}

emit_from_envelope() {
  local out="$1" err="$2" rc="$3" phase="$4" inspect_rc="$5" effort="$6" response json actual_model sid
  response="$(tribunal_extract_grok_result < "$out" || true)"
  if ! printf '%s' "$response" | tribunal_review_payload_complete; then
    return 1
  fi
  json="$(printf '%s' "$response" | tribunal_extract_json_object)"
  actual_model="$(jq -r '(.modelUsage // {}) | to_entries | (.[0].key // empty)' "$out" 2>/dev/null || true)"
  printf '%s' "$json" \
    | tribunal_emit_review grok "" "$out" "$err" "$rc" \
    | tribunal_stamp_executed_model grok "$actual_model" "$out" "$err" "$rc" \
    | tribunal_line_check "$REPO_ROOT" "$DIFF_STAT" \
    | tribunal_stamp_diff_stat "$DIFF_STAT" \
    | stamp_grok_execution "$phase" "$inspect_rc" "$GROK_EFFORT" "$effort"
  return 0
}

capture_session_id() {
  local out="$1" sid
  sid="$(tribunal_grok_session_id < "$out" 2>/dev/null || true)"
  if [ -n "$sid" ]; then
    SESSION_ID="$sid"
  fi
}

incomplete_error() {
  local phase="$1" rc="$2" out="$3" err="$4" detail="$5"
  local stop_reason dead=""
  stop_reason="$(tribunal_grok_stop_reason < "$out" 2>/dev/null || true)"
  if [ -n "$stop_reason" ]; then
    detail="${detail}; stopReason=${stop_reason}"
    # Non-EndTurn with no schema verdict is a dead leg, not a quiet model (issue #378).
    if [ "$stop_reason" != "EndTurn" ]; then
      dead="; completion_state=dead_leg"
    fi
  fi
  tribunal_error_with_diagnostics grok \
    "incomplete Grok review ($detail); session_id=$SESSION_ID; completion_state=progress_only${dead}" \
    "$phase" "$rc" "$out" "$err"
}

# --- Phase 1: inspect (read-only tools) ---
rc=0
run_grok inspect "$READONLY_TOOLS" "$INSPECT_MAX_TURNS" "$INSPECT_TIMEOUT" \
  "$INSPECT_OUT" "$INSPECT_ERR" "$PROMPT_FILE" || rc=$?
LAST_OUT="$INSPECT_OUT"
LAST_ERR="$INSPECT_ERR"
LAST_RC=$rc
capture_session_id "$INSPECT_OUT"
if [ "$GROK_TERM_INTERRUPTED" -eq 1 ]; then
  exit 143
fi

if [ "$rc" -eq 0 ] && emit_from_envelope "$INSPECT_OUT" "$INSPECT_ERR" "$rc" inspect "$rc" "$GROK_EFFORT"; then
  exit 0
fi

# Preserve hard-failure diagnostics when recovery is forbidden or no session artifact exists.
if [ "$GROK_GRACE_INTERRUPTED" -eq 0 ] && [ "$rc" -ne 0 ] && [ "$rc" -ne 124 ] && { [ "$GROK_RECOVERY" = reject ] || [ ! -s "$INSPECT_OUT" ]; }; then
  tribunal_error_with_diagnostics grok "Grok execution failed or timed out" execution \
    "$rc" "$INSPECT_OUT" "$INSPECT_ERR"
  exit 0
fi

if [ "$GROK_RECOVERY" = reject ]; then
  tribunal_error grok "grok_recovery_rejected: finalize required but excluded from quorum (inspect_rc=$rc, phase=finalize required)"
  exit 0
fi

# --- Phase 2: finalize (read-only allowlist, instructed not to use tools, same session) ---
# Covers: progress-only exit 0, max-turns stop, timeout (124), interrupted inspect with partial envelope.
frc=0
run_grok finalize "$READONLY_TOOLS" "$FINALIZE_MAX_TURNS" "$FINALIZE_TIMEOUT" \
  "$FINALIZE_OUT" "$FINALIZE_ERR" "$FINALIZE_PROMPT" || frc=$?
LAST_OUT="$FINALIZE_OUT"
LAST_ERR="$FINALIZE_ERR"
LAST_RC=$frc
capture_session_id "$FINALIZE_OUT"

if [ "$frc" -eq 0 ] && emit_from_envelope "$FINALIZE_OUT" "$FINALIZE_ERR" "$frc" finalize "$rc" low; then
  exit 0
fi

# Prefer finalize diagnostics; fall back to inspect if finalize produced nothing.
if [ ! -s "$FINALIZE_OUT" ] && [ -s "$INSPECT_OUT" ]; then
  LAST_OUT="$INSPECT_OUT"
  LAST_ERR="$INSPECT_ERR"
  if [ "$GROK_FINALIZE_INTERRUPTED" -eq 0 ] && [ "$frc" -eq 0 ]; then
    LAST_RC=$rc
  fi
fi

if [ "$GROK_GRACE_INTERRUPTED" -eq 1 ]; then
  incomplete_error timeout "$LAST_RC" "$LAST_OUT" "$LAST_ERR" \
    "inspect_rc=$rc finalize_rc=$frc; inspect interrupted by post-quorum grace timeout"
elif [ "$rc" -eq 124 ] || [ "$frc" -eq 124 ]; then
  incomplete_error timeout "$LAST_RC" "$LAST_OUT" "$LAST_ERR" \
    "inspect_rc=$rc finalize_rc=$frc; timed out before schema verdict"
elif [ "$frc" -ne 0 ] && [ "$rc" -ne 0 ]; then
  tribunal_error_with_diagnostics grok \
    "Grok execution failed or timed out; session_id=$SESSION_ID; completion_state=blocked" \
    execution "$LAST_RC" "$LAST_OUT" "$LAST_ERR"
else
  incomplete_error incomplete "$LAST_RC" "$LAST_OUT" "$LAST_ERR" \
    "inspect_rc=$rc finalize_rc=$frc; no structured verdict after finalize resume"
fi
