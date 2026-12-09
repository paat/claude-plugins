#!/usr/bin/env bash
# Vibe tribunal leg: repo-walking read-only review through `vibe` (headless).
# --enabled-tools read_file leaves read_file as the only tool (no shell, no
# search, no writes). A pre-launch zero-price gate refuses paid or unverified
# routes before either mode runs; --max-price 0 stays only as a backstop
# because vibe enforces that limit after the first priced call.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/lib.sh"

case "${TRIBUNAL_VIBE:-auto}" in
  off) tribunal_disabled vibe "Vibe leg disabled via TRIBUNAL_VIBE=off"; exit 0 ;;
  on|auto|'') ;;
  *) tribunal_error vibe "invalid TRIBUNAL_VIBE: ${TRIBUNAL_VIBE} (want on, off, or auto)"; exit 0 ;;
esac
MODE=review
case "${1:-}" in
  '') ;;
  --smoke) MODE=smoke ;;
  *) tribunal_error vibe 'Usage: run-vibe-review.sh [--smoke]'; exit 0 ;;
esac

# Scrub and normalize before auth, the zero-spend gate, and launch so a
# leaked model selector cannot change the route the gate just approved.
tribunal_vibe_scrub_env
tribunal_vibe_normalize_home

command -v vibe >/dev/null 2>&1 || {
  if [ "${TRIBUNAL_VIBE:-auto}" = on ]; then
    tribunal_error vibe "Vibe CLI (vibe) not on PATH"
  else
    tribunal_disabled vibe "Vibe CLI (vibe) not on PATH"
  fi
  exit 0
}
if ! vibe_note="$(tribunal_vibe_auth_available)"; then
  if [ "${TRIBUNAL_VIBE:-auto}" = on ]; then
    tribunal_error vibe "$vibe_note"
  else
    tribunal_disabled vibe "$vibe_note"
  fi
  exit 0
fi

VIBE_MODEL="$(tribunal_vibe_model)"
case "$VIBE_MODEL" in
  ''|*[!A-Za-z0-9._/-]*) tribunal_error vibe "invalid TRIBUNAL_VIBE_MODEL: $VIBE_MODEL"; exit 0 ;;
esac
RISK_EFFORT="$(tribunal_risk_effort vibe 2>&1)" || { tribunal_error vibe "$RISK_EFFORT"; exit 0; }
VIBE_EFFORT="${TRIBUNAL_VIBE_EFFORT:-$RISK_EFFORT}"
case "$VIBE_EFFORT" in
  ''|low|medium|high) ;;
  *) tribunal_error vibe "invalid TRIBUNAL_VIBE_EFFORT: $VIBE_EFFORT (want low, medium, or high)"; exit 0 ;;
esac
TIMEOUT="${TRIBUNAL_VIBE_TIMEOUT_SECONDS:-600}"
MAX_TURNS="${TRIBUNAL_VIBE_MAX_TURNS:-50}"
case "$TIMEOUT" in ''|*[!0-9]*) TIMEOUT=600 ;; esac
case "$MAX_TURNS" in ''|*[!0-9]*) MAX_TURNS=50 ;; esac
[ "$TIMEOUT" -ge 30 ] || TIMEOUT=30
[ "$TIMEOUT" -le 1800 ] || TIMEOUT=1800
[ "$MAX_TURNS" -ge 1 ] || MAX_TURNS=1
[ "$MAX_TURNS" -le 200 ] || MAX_TURNS=200

BASE_REF="$(tribunal_base_ref)"
TMPDIR="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMPDIR"' EXIT
REPO_ROOT="$(tribunal_repo_root)"
PROMPT_FILE="$TMPDIR/prompt.md"
OUT="$TMPDIR/out.jsonl"
ERR="$TMPDIR/err.txt"
EXPORT_PARENT="$TMPDIR/export"

if [ "$MODE" = smoke ]; then
  RUN_TIMEOUT="${TRIBUNAL_SMOKE_TIMEOUT_SECONDS:-60}"
  cat > "$PROMPT_FILE" <<'PROMPT'
You are a tribunal smoke probe. Reply with exactly this JSON object and nothing else:
{
  "provider": "vibe",
  "model": "default",
  "findings": [],
  "summary": {
    "total_findings": 0,
    "critical": 0,
    "high": 0,
    "medium": 0,
    "low": 0,
    "quality_score": 10.0,
    "verdict": "APPROVE"
  }
}
PROMPT
  WALK_ROOT="$TMPDIR"
else
  RUN_TIMEOUT="$TIMEOUT"
  tribunal_prepare_review_input "$TMPDIR" || exit 1
  DIFF_FILE="$TRIBUNAL_REVIEW_INPUT_DIR/review.diff"
  CONTEXT_FILE="$TRIBUNAL_REVIEW_INPUT_DIR/context.md"
  WALK_ROOT="$(tribunal_walk_root "$TMPDIR/walk")" \
    || { tribunal_error vibe "cannot prepare a checkout without the repository's untracked .env files"; exit 0; }
  if ! price_note="$(mmo_vibe_require_free_route "$VIBE_MODEL" "$WALK_ROOT" 2>&1)"; then
    tribunal_disabled vibe "$price_note"
    exit 0
  fi
  if [ "$WALK_ROOT" != "$REPO_ROOT" ]; then
    if ! price_note="$(mmo_vibe_require_free_route "$VIBE_MODEL" "$REPO_ROOT" 2>&1)"; then
      tribunal_disabled vibe "$price_note"
      exit 0
    fi
  fi
  tribunal_prepare_diff "$DIFF_FILE" || { tribunal_error vibe "cannot diff against $BASE_REF"; exit 0; }
  DIFF_STAT="$(tribunal_take_diff_stat "$DIFF_FILE")"
  [ -s "$DIFF_FILE" ] || { tribunal_empty vibe "$VIBE_MODEL" "$BASE_REF" "$DIFF_STAT"; exit 0; }
  tribunal_context_block "$REPO_ROOT" "$CONTEXT_FILE"
  tribunal_review_prompt vibe "$DIFF_FILE" "$CONTEXT_FILE" "repo-walking" > "$PROMPT_FILE"
  {
    printf '\n\n===== BEGIN UNIFIED DIFF (authoritative; review only these changed lines) =====\n'
    cat "$DIFF_FILE"
    printf '\n===== END UNIFIED DIFF =====\n'
  } >> "$PROMPT_FILE"
fi

if [ "$MODE" = smoke ]; then
  if ! price_note="$(mmo_vibe_require_free_route "$VIBE_MODEL" "" 2>&1)"; then
    tribunal_disabled vibe "$price_note"
    exit 0
  fi
fi

# default lets the installed CLI use active_model; any other alias is explicit.
vibe_args=(--prompt-file "$PROMPT_FILE" --output streaming --max-turns "$MAX_TURNS"
  --max-price 0 --output-dir "$EXPORT_PARENT"
  --enabled-tools read_file)
[ "$VIBE_MODEL" = default ] || vibe_args+=(--model "$VIBE_MODEL")
[ -z "$VIBE_EFFORT" ] || vibe_args+=(--thinking "$VIBE_EFFORT")

# want_alias is active_model when the route is default, else the requested alias.
# want_backend is the name on the last [[models]] row matched by alias, name, or
# a single catalog id. The zero-spend gate already proved this home is readable.
tribunal_vibe_resolve_expected() {
  python3 -I -c '
import json, os, sys, tomllib
requested, home = sys.argv[1], sys.argv[2]
with open(os.path.join(home, "config.toml"), "rb") as fh:
    doc = tomllib.load(fh)
want = doc.get("active_model") if requested == "default" else requested
if not isinstance(want, str):
    want = ""
rows = [row for row in (doc.get("models") or []) if isinstance(row, dict)]

def hit(row, ident):
    if not ident:
        return False
    alias, name = row.get("alias"), row.get("name")
    return (isinstance(alias, str) and alias == ident) or (isinstance(name, str) and name == ident)

def last_match(ident):
    chosen = None
    for row in rows:
        if hit(row, ident):
            chosen = row
    return chosen

chosen = last_match(want)
if chosen is None and want:
    catalog_id = None
    cat = os.path.join(home, "model_catalog_cache.json")
    matched = set()
    if os.path.isfile(cat) and not os.path.islink(cat):
        try:
            with open(cat, encoding="utf-8") as fh:
                data = json.load(fh)
        except Exception:
            data = None
        if isinstance(data, list):
            entries = data
        elif isinstance(data, dict):
            entries = list(data.values())
        else:
            entries = []
        for item in entries:
            payload = item.get("payload") if isinstance(item, dict) else None
            listed = payload.get("models") if isinstance(payload, dict) else None
            if not isinstance(listed, list):
                continue
            for model in listed:
                if not isinstance(model, dict):
                    continue
                mid = model.get("id")
                aliases = model.get("aliases") if isinstance(model.get("aliases"), list) else []
                if isinstance(mid, str) and (mid == want or want in aliases):
                    matched.add(mid)
        if len(matched) == 1:
            catalog_id = next(iter(matched))
    if catalog_id:
        chosen = last_match(catalog_id)
backend = ""
if isinstance(chosen, dict) and isinstance(chosen.get("name"), str):
    backend = chosen["name"]
sys.stdout.write(want + "\n" + backend + "\n")
' "$1" "$2"
}

# Exact match, or <want>-<digits/dots/hyphens> starting with a digit. Case-insensitive.
vibe_model_matches() {
  local want="$1" got="$2" want_l got_l tail
  [ -n "$want" ] && [ -n "$got" ] || return 1
  want_l="$(printf '%s' "$want" | tr '[:upper:]' '[:lower:]')"
  got_l="$(printf '%s' "$got" | tr '[:upper:]' '[:lower:]')"
  [ "$got_l" = "$want_l" ] && return 0
  case "$got_l" in
    "$want_l"-*)
      tail="${got_l#"$want_l"-}"
      case "$tail" in
        [0-9]*)
          case "$tail" in
            *[!0-9.-]*) return 1 ;;
            *) return 0 ;;
          esac
          ;;
      esac
      ;;
  esac
  return 1
}

rc=0
(cd "$WALK_ROOT" && tribunal_leg_env VIBE_HOME MISTRAL_API_KEY -- timeout -k 10 "$RUN_TIMEOUT" \
  vibe "${vibe_args[@]}") < /dev/null > "$OUT" 2> "$ERR" || rc=$?

terminal="$(jq -rs '[.[] | select(.type == "message" and .role == "assistant" and .outcome.type == "committed")] | last
  | [.content[]? | select(.type == "text") | .text] | join("")' "$OUT" 2>/dev/null)"
outcome="$(jq -r '.outcome // empty' "$EXPORT_PARENT/export.json" 2>/dev/null)"
export_active="$(jq -r '.config.active_model // empty' "$EXPORT_PARENT/export.json" 2>/dev/null)"
export_model="$(jq -r '.config.model_name // empty' "$EXPORT_PARENT/export.json" 2>/dev/null)"
served_model="${export_model:-$export_active}"
# price_limit wins even when vibe exits 0. A zero exit still needs outcome finished.
if [ "$outcome" = price_limit ]; then
  tribunal_error_with_diagnostics vibe "plan limit: Vibe stopped at max-price 0" execution "$rc" "$OUT" "$ERR"
  exit 0
fi
if [ "$rc" -eq 0 ] && [ "$outcome" != finished ]; then
  tribunal_error_with_diagnostics vibe "Vibe exited 0 without a finished run export (outcome: ${outcome:-missing})" \
    execution "$rc" "$OUT" "$ERR"
  exit 0
fi
if [ "$rc" -ne 0 ] || [ -z "$terminal" ] || [ "$outcome" != finished ]; then
  if grep -q 'Missing MISTRAL_API_KEY' "$ERR" 2>/dev/null; then
    tribunal_error_with_diagnostics vibe "Vibe failed: Missing MISTRAL_API_KEY" execution "$rc" "$OUT" "$ERR"
  elif tribunal_plan_limited "$rc" "$OUT" "$ERR"; then
    tribunal_error_with_diagnostics vibe "plan limit: Vibe execution stopped before completing (outcome: ${outcome:-missing})" \
      execution "$rc" "$OUT" "$ERR"
  else
    tribunal_error_with_diagnostics vibe "Vibe execution failed or timed out" execution "$rc" "$OUT" "$ERR"
  fi
  exit 0
fi
route="$(tribunal_vibe_resolve_expected "$VIBE_MODEL" "${VIBE_HOME:-${HOME}/.vibe}" 2>/dev/null || true)"
want_alias="${route%%$'\n'*}"
if [ "$route" = "$want_alias" ]; then
  want_backend=""
else
  want_backend="${route#*$'\n'}"
  want_backend="${want_backend%%$'\n'*}"
fi
model_ok=1
if [ -n "$export_active" ] && ! vibe_model_matches "$want_alias" "$export_active"; then
  model_ok=0
fi
if [ -n "$export_model" ] && ! vibe_model_matches "$want_alias" "$export_model" \
  && ! vibe_model_matches "$want_backend" "$export_model"; then
  model_ok=0
fi
if [ "$model_ok" -ne 1 ]; then
  tribunal_error_with_diagnostics vibe "Vibe served model ${served_model:-missing}, not the requested ${want_alias:-$VIBE_MODEL}" \
    model_family "$rc" "$OUT" "$ERR"
  exit 0
fi
if [ "$MODE" = smoke ]; then
  printf '%s\n' "$terminal" | tribunal_extract_json_object \
    | tribunal_emit_review vibe "" "$OUT" "$ERR" "$rc" \
    | tribunal_stamp_executed_model vibe "$served_model" "$OUT" "$ERR" "$rc"
else
  printf '%s\n' "$terminal" | tribunal_extract_json_object \
    | tribunal_emit_review vibe "" "$OUT" "$ERR" "$rc" \
    | tribunal_stamp_executed_model vibe "$served_model" "$OUT" "$ERR" "$rc" \
    | tribunal_line_check "$REPO_ROOT" "$DIFF_STAT" \
    | tribunal_stamp_diff_stat "$DIFF_STAT"
fi
