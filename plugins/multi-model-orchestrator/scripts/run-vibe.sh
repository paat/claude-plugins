#!/usr/bin/env bash
# run-vibe.sh — dispatch a bounded task to the Mistral Vibe CLI (`vibe`, headless).
#
# implement runs --auto-approve in the trusted repository. advise and review enable
# read_file only and do not trust the folder: vibe's default agent edits files without
# asking, a headless run denies every call that needs approval, and an untrusted folder
# loads no project .vibe/ config or hooks. They have no shell and no search: the reviewer
# is handed the diff and reads files by path. A non-implement leg that changed the
# repository exits 7.
# Untrusted advise and review embed root AGENTS.md (not a symlink; first 4096 bytes); implement stays trusted and loads it itself.
#
# Unset passes neither --model nor --thinking, so the installed CLI selects both.
# Mistral Large 4 (mistral-large-4-0 in the vibe 3.1.3 catalog, or mistral-large-4) takes only
# effort default, low, medium or high (mistralai/mistral-vibe#1439, 2026-11-05); Mistral 5
# (mistral-5-flash/mistral-5-0-flash/mistral-flash-5-0 and mistral-5-nano/mistral-5-0-nano/mistral-nano-5-0)
# accepts CLI --effort default (omit --thinking, validating inherited config/catalog thinking),
# low, high or max (live vibe catalog 2026-12-18). Non-Mistral-5 default and other aliases pass any level through.
# Every mode passes --max-price 0 as a backstop only. On vibe 3.1.4 that cap admits
# the first priced call on a fresh budget and stops the next one. Prices may be set
# to 0 only when the account behind the key cannot be billed at all (free, or a plan
# with pay-as-you-go overage turned off), never for a pay-as-you-go key or a plan
# with pay-as-you-go overage enabled (because vibe meters spend from local prices,
# zeroing them prevents --max-price 0 from stopping overage). Before launch, the
# effective model — the --model alias, or for default the top-level active_model in
# ${VIBE_HOME:-$HOME/.vibe}/config.toml — is the last [[models]] row keyed by alias,
# or by name when alias is absent (a [models.X] table is unverified; that row needs
# a string provider and zero input, output, and cached prices). The model's provider
# must be a built-in provider (mistral, llamacpp) or declared in [[providers]]. A config
# that sets allowed_models is unverified. A set
# compaction_model is unverified: vibe 3.2.1 uses it for compaction calls and
# the gate does not price-check it; unset uses the active model. No
# active_model means the built-in mistral-large-4-0 (input 0.7 / output 2.1) and is
# refused. A paid or unverified route exits 77 before a model turn. No flag or
# env var raises the cap.
# Also refuses, in every mode, a .vibe/config.toml in the repo or any ancestor (except
# the user config). Before the first vibe call this process unsets every variable whose
# name starts with vibe_ (any case) except VIBE_HOME, so no passthrough can forward one.
# A set-but-empty VIBE_HOME is unset before the version call so the gate and vibe both
# use $HOME/.vibe. A set, non-empty, non-absolute VIBE_HOME is then rewritten to
# $PWD/$VIBE_HOME and exported, so the gate and vibe open the same home after mmo_vibe_exec
# cds into the repo.
# The gate checks local and cached managed config. A fresh app server with monitoring
# disabled ignores GrowthBook eval caches on vibe >= 3.2.8.
# Flags and the export/stream shapes were checked against vibe 3.1.3 on 2026-11-19.
# Reads outcome, config.*, usage.total_tokens, and error.message; vibe 3.2.7 nulls stop_reason, cost, duration_seconds, and turns (2026-12-19).
#
# Exit codes: 0 ok; 2 usage; 3 nothing to review; 4 diff over the cap; 5 empty final
# message; 6 review without APPROVE/NEEDS_WORK; 7 leg wrote to the repository; 75 transient
# or plan limit (including outcome price_limit); 76 implement leg hit the turn cap (work
# may be partial); 77 auth, no API key, or a paid/unverified model (zero-spend guard;
# the pool moves to the next worker and does not record a plan-limit reset); 78 any other
# leg hit the turn cap without a report; 124 timeout; 127 vibe 3+, git or jq missing.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-review-verdict.sh
. "$SCRIPT_DIR/lib-review-verdict.sh"
# shellcheck source=lib-outcomes.sh
. "$SCRIPT_DIR/lib-outcomes.sh"
# shellcheck source=lib-vibe-price.sh
. "$SCRIPT_DIR/lib-vibe-price.sh"

# Probes and mmo_run supply the subshell so exec keeps the watchdog PID.
mmo_vibe_exec() {  # DIR TIMEOUT ARG...
  if [ -n "$1" ]; then cd "$1" || return 1; fi
  mmo_runner_leg_env VIBE_HOME MISTRAL_API_KEY -- env VIBE_DISABLE_EXTERNAL_MONITORING=1 VIBE_EXPERIMENTAL_SHARED_APP_SERVER=0 \
    timeout -k 10 "$2" vibe "${@:3}"
}

# Drop vibe_* from this process (any case) except VIBE_HOME, before the first vibe
# call. A later MMO_LEG_ENV name or PREFIX* pattern then has nothing to forward.
mmo_vibe_scrub_own_env() {
  local name
  local -a drop=()
  while IFS= read -r name; do
    [ "$name" = VIBE_HOME ] && continue
    # ${name^^} follows the locale (tr_TR maps i to İ), so match the ASCII spelling.
    case "$name" in
      [Vv][Ii][Bb][Ee]_*) drop+=("$name") ;;
    esac
  done < <(compgen -v)
  [ "${#drop[@]}" -eq 0 ] || unset "${drop[@]}"
}

usage() {
  printf '%s\n' 'Usage: run-vibe.sh --mode advise|implement|review [--repo DIR|--dir DIR] [--base REF] [--model default|ALIAS] [--effort default|off|low|medium|high|xhigh|max] [--max-turns N] [--timeout SECONDS] [--out FILE]'
}

mode=""
repo_dir="$PWD"
base_ref="HEAD"
model="${MMO_VIBE_MODEL:-default}"
effort="${MMO_VIBE_EFFORT:-default}"
max_turns="${MMO_VIBE_MAX_TURNS:-50}"
run_timeout=1200
output_file=""

mmo_outcome_init vibe

while [ "$#" -gt 0 ]; do
  case "$1" in
    --mode) [ "$#" -ge 2 ] || { usage >&2; exit 2; }; mode="$2"; shift 2 ;;
    --repo|--dir) [ "$#" -ge 2 ] || { usage >&2; exit 2; }; repo_dir="$2"; shift 2 ;;
    --base) [ "$#" -ge 2 ] || { usage >&2; exit 2; }; base_ref="$2"; shift 2 ;;
    --model) [ "$#" -ge 2 ] || { usage >&2; exit 2; }; model="$2"; shift 2 ;;
    --effort) [ "$#" -ge 2 ] || { usage >&2; exit 2; }; effort="$2"; shift 2 ;;
    --max-turns) [ "$#" -ge 2 ] || { usage >&2; exit 2; }; max_turns="$2"; shift 2 ;;
    --timeout) [ "$#" -ge 2 ] || { usage >&2; exit 2; }; run_timeout="$2"; shift 2 ;;
    --out) [ "$#" -ge 2 ] || { usage >&2; exit 2; }; output_file="$2"; shift 2 ;;
    -h|--help) trap - EXIT; usage; exit 0 ;;
    *) printf 'run-vibe: unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done

mmo_clear_out "$output_file"
case "$mode" in advise|implement|review) ;; *) printf 'run-vibe: --mode must be advise, implement, or review\n' >&2; exit 2 ;; esac
[[ "$model" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { printf 'run-vibe: unsupported model %s (expected default or a vibe model alias)\n' "$model" >&2; exit 2; }
case "$effort" in default|off|low|medium|high|xhigh|max) ;; *) printf 'run-vibe: unsupported effort %s (expected default|off|low|medium|high|xhigh|max)\n' "$effort" >&2; exit 2 ;; esac
# Mistral Large 4 answers off/xhigh/max with an API 400.
case "$model:$effort" in
  mistral-large-4:default|mistral-large-4:low|mistral-large-4:medium|mistral-large-4:high) ;;
  mistral-large-4-0:default|mistral-large-4-0:low|mistral-large-4-0:medium|mistral-large-4-0:high) ;;
  mistral-large-4:*|mistral-large-4-0:*) printf 'run-vibe: effort %s is rejected by Mistral Large 4 (model %s); use default, low, medium or high\n' "$effort" "$model" >&2; exit 2 ;;
esac
vibe_model_base_matches() {
  local base="$1" got="$2" tail
  got="${got,,}"
  [ "$got" = "$base" ] && return 0
  case "$got" in
    "$base"-*)
      tail="${got#"$base"-}"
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
vibe_check_mistral5_effort() {
  local eff_orig="$1" eff="${1,,}" label="$2" cand base
  shift 2
  case "$eff" in low|high|max) return 0 ;; esac
  for cand in "$@"; do
    cand="${cand##*/}"
    for base in mistral-5-flash mistral-5-0-flash mistral-flash-5-0 mistral-5-nano mistral-5-0-nano mistral-nano-5-0; do
      if vibe_model_base_matches "$base" "$cand"; then
        printf 'run-vibe: effort %s is rejected by Mistral 5 (model %s); use default, low, high or max\n' "$eff_orig" "$label" >&2
        exit 2
      fi
    done
  done
}
# Mistral 5 models list reasoning levels low/high/max only (live vibe catalog 2026-12-18).
[ "$effort" = default ] || vibe_check_mistral5_effort "$effort" "$model" "$model"
[[ "$run_timeout" =~ ^[1-9][0-9]*$ ]] || { printf 'run-vibe: timeout must be a positive integer\n' >&2; exit 2; }
[[ "$max_turns" =~ ^[1-9][0-9]*$ ]] && [ "$max_turns" -le 200 ] || { printf 'run-vibe: max turns must be an integer from 1 to 200\n' >&2; exit 2; }
case "$base_ref" in -*) printf 'run-vibe: --base must be a revision, not an option: %s\n' "$base_ref" >&2; exit 2 ;; esac
for tool in git jq vibe; do
  command -v "$tool" >/dev/null 2>&1 || { printf 'run-vibe: %s not found\n' "$tool" >&2; exit 127; }
done
repo_dir="$(git -C "$repo_dir" rev-parse --show-toplevel)" || exit 2
# Every mode: read_file reaches an untracked .env* in the repository.
mmo_guard_env_files run-vibe "$repo_dir" || exit 2
# vibe 2 has no --prompt-file, --output-dir or run export.
mmo_vibe_scrub_own_env
# Gate and vibe must share one home. Empty is unset so both use $HOME/.vibe.
# A relative value is resolved from this cwd; mmo_vibe_exec later cds to the repo,
# where vibe would resolve a different path.
case "${VIBE_HOME-}" in
  "") unset VIBE_HOME ;;
  /*) ;;
  *) VIBE_HOME="$PWD/$VIBE_HOME"; export VIBE_HOME ;;
esac
ver="$(mmo_leg_env VIBE_HOME -- timeout -k 1 10 vibe --version 2>/dev/null)" || ver=""
if ! [[ "$ver" =~ ^[^0-9]*([0-9]+)\. ]] || [ "${BASH_REMATCH[1]}" -lt 3 ]; then
  printf 'run-vibe: needs Mistral Vibe 3 or newer; found %s\n' "${ver:-none}" >&2
  exit 127
fi
vibe_route="$(mmo_vibe_require_free_route_info "$model" "$repo_dir" "$effort")" || exit 77
want_alias=""
want_key=""
want_backend=""
want_catalog=""
want_thinking=""
{
  IFS= read -r want_alias || true
  IFS= read -r want_key || true
  IFS= read -r want_backend || true
  IFS= read -r want_catalog || true
  IFS= read -r want_thinking || true
} <<< "$vibe_route"
if [ "$effort" != default ]; then
  vibe_check_mistral5_effort "$effort" "$model" "$want_alias" "$want_key" "$want_backend" "$want_catalog"
elif [ -n "$want_thinking" ]; then
  vibe_check_mistral5_effort "$want_thinking" "$model" "$want_alias" "$want_key" "$want_backend" "$want_catalog"
fi

runtime_dir="$(mktemp -d)"
trap 'mmo_outcome_exit "$?"; rm -rf "$runtime_dir"' EXIT
request_file="$runtime_dir/request.txt"
prompt_file="$runtime_dir/prompt.txt"
diff_file="$runtime_dir/review.diff"
classify_file="$runtime_dir/provider-failure.txt"
export_file="$runtime_dir/export/export.json"
[ -n "$output_file" ] || output_file="$runtime_dir/body.txt"
out_dev=""
case "$output_file" in
  /dev/*) out_dev="$output_file"; output_file="$runtime_dir/body.txt" ;;
  /*) ;;
  *) output_file="$PWD/$output_file" ;;
esac
# Keep the event stream beside --out, as run-agy does, or in its own temp file.
if [ "$output_file" = "$runtime_dir/body.txt" ]; then
  stream_file="$(mktemp)"
else
  stream_file="${output_file}.stream"
fi

cat > "$request_file"
[ -s "$request_file" ] || { printf 'run-vibe: empty prompt\n' >&2; exit 2; }

# Untrusted legs embed root AGENTS.md: vibe ignores it there. A symlink could point
# outside the checkout. jq turns a character split by the cap into U+FFFD, because
# vibe rejects a prompt file that is not valid UTF-8.
vibe_untrusted_agents_md() {
  local file="$1/AGENTS.md"
  [ -f "$file" ] && [ ! -L "$file" ] || return 0
  printf '\n## Project conventions (from AGENTS.md)\n'
  head -c 4096 "$file" | jq -Rrs .
  [ "$(wc -c < "$file")" -le 4096 ] || printf '%s\n' '(AGENTS.md truncated at 4096 bytes)'
}

case "$mode" in
  review)
    mmo_review_diff run-vibe "$repo_dir" "$base_ref" "$diff_file" "$output_file"
    {
      printf '%s\n' 'You are an independent, read-only reviewer. Do not create or modify any file.'
      printf '%s\n' 'Your only tool is read_file: read context by path; there is no shell and no search.'
      printf '%s\n' 'Return at most 10 actionable findings with severity, file:line, reachable failure, and a test.'
      printf '%s\n' 'End with one terminal line: APPROVE or NEEDS_WORK.'
      mmo_adjustment_lines "$mmo_outcome_provider" "$model" review "$max_turns"
      vibe_untrusted_agents_md "$repo_dir"
      printf '\n## Task and acceptance\n'
      cat "$request_file"
      printf '\n## Unified diff from %s\n' "$base_ref"
      cat "$diff_file"
    } > "$prompt_file"
    ;;
  advise)
    {
      printf '%s\n' 'You are a read-only adviser. Do not create or modify any file.'
      printf '%s\n' 'Your only tool is read_file: read context by path; there is no shell and no search.'
      printf '%s\n' 'Return only constraints, risks, and the minimal file map needed for the question.'
      mmo_adjustment_lines "$mmo_outcome_provider" "$model" advise "$max_turns"
      vibe_untrusted_agents_md "$repo_dir"
      printf '\n## Question\n'
      cat "$request_file"
    } > "$prompt_file"
    ;;
  implement)
    mmo_implement_prompt "$request_file" "$max_turns" > "$prompt_file"
    ;;
esac

vibe_args=(--prompt-file "$prompt_file" --output streaming --max-turns "$max_turns"
  --max-price 0 --output-dir "$runtime_dir/export")
if [ "$mode" = implement ]; then
  vibe_args+=(--trust --auto-approve)
else
  vibe_args+=(--enabled-tools read_file)
  tree_before="$(mmo_tree_state "$repo_dir" "$output_file")"
fi
if [ "$model" != default ] || [ "$want_key" != "$want_alias" ]; then
  vibe_args+=(--model "$want_key")
fi
[ "$effort" = default ] || vibe_args+=(--thinking "$effort")

run_cli() {
  mmo_vibe_exec "$repo_dir" "$run_timeout" "${vibe_args[@]}" \
    < /dev/null > "$stream_file" 2> "$runtime_dir/stderr.txt"
}
set +e
mmo_run direct "" "" run_cli
rc=$?
set -e
# Provider exits must not impersonate runner validation codes.
rc=$(mmo_provider_rc "$rc")

outcome=""
served=""
export_model=""
if jq -s -e 'length == 1 and (.[0] | type == "object")' "$export_file" >/dev/null 2>&1; then
  outcome="$(jq -rs '.[0].outcome | if type == "string" and (explode | any(. == 0 or . == 10 or . == 13) | not) then . else empty end' "$export_file" 2>/dev/null || true)"
  served="$(jq -rs '.[0].config.active_model? | if type == "string" and (explode | any(. == 0 or . == 10 or . == 13) | not) then . else empty end' "$export_file" 2>/dev/null || true)"
  export_model="$(jq -rs '.[0].config.model_name? | if type == "string" and (explode | any(. == 0 or . == 10 or . == 13) | not) then . else empty end' "$export_file" 2>/dev/null || true)"
fi
err_msg=""
if jq -s -e 'length == 1 and (.[0] | type == "object")' "$export_file" >/dev/null 2>&1; then
  err_msg="$(jq -rs '.[0].error.message? // empty' "$export_file" 2>/dev/null || true)"
fi
mmo_outcome_served_model="${export_model:-$served}"
mmo_outcome_tokens="$(jq -rs 'if length == 1 then (.[0].usage.total_tokens // empty) else empty end' "$export_file" 2>/dev/null || true)"
# The stream holds every assistant message of the run; the last committed one is the answer.
: > "$output_file"
if [ "$outcome" = finished ]; then
  jq -rs '[.[] | select(.type == "message" and .role == "assistant" and .outcome.type == "committed")] | last
    | [.content[]? | select(.type == "text") | .text] | join("")' "$stream_file" > "$output_file" 2>/dev/null || : > "$output_file"
fi
{
  printf '%s\n' "$err_msg"
  cat "$runtime_dir/stderr.txt"
} > "$classify_file"
denied="$(grep -c '^Tool call denied: ' "$runtime_dir/stderr.txt" || true)"
[ "$denied" -eq 0 ] || printf 'run-vibe: vibe denied %s tool call(s) in --mode %s\n' "$denied" "$mode" >&2

if [ "$rc" -eq 0 ] && [ "$outcome" != finished ]; then
  printf 'run-vibe: vibe exited 0 without a finished run export (outcome: %s)\n' "${outcome:-missing}" >&2
  rc=1
fi
if [ "$rc" -eq 0 ]; then
  vibe_id_ok=1
  if ! jq -s -e --arg key "$want_key" '
    length == 1 and (.[0] |
      type == "object" and
      .outcome == "finished" and
      (.config | type == "object") and
      (.config.active_model | type == "string" and length > 0 and . == $key) and
      (((.config | has("model_name") | not) or .config.model_name == null) or
       (.config.model_name | type == "string" and (explode | any(. == 0 or . == 10 or . == 13) | not)))
    )' "$export_file" >/dev/null 2>&1; then
    vibe_id_ok=0
  fi
  if [ "$vibe_id_ok" -eq 1 ] && [ -n "$export_model" ]; then
    vibe_id_ok=0
    if { [ -n "$want_backend" ] && vibe_model_base_matches "${want_backend,,}" "$export_model"; } \
      || { [ -n "$want_catalog" ] && vibe_model_base_matches "${want_catalog,,}" "$export_model"; }; then
      vibe_id_ok=1
    fi
  fi
  if [ "$vibe_id_ok" -ne 1 ]; then
    printf 'run-vibe: vibe served model %s, not the requested %s\n' "${export_model:-${served:-missing}}" "$want_key" >&2
    rc=7
  fi
fi
if [ "$rc" -eq 1 ] && [ "$outcome" = turn_limit ]; then
  if [ "$mode" = implement ]; then
    printf 'run-vibe: turn cap reached (%s); work may be partial and uncommitted — salvage like a timeout, or raise --max-turns\n' "$max_turns" >&2
    rc=76
  else
    printf 'run-vibe: turn cap reached (%s) in --mode %s; no report — raise --max-turns or narrow the packet\n' "$max_turns" "$mode" >&2
    rc=78
  fi
elif [ "$rc" -eq 1 ] && [ "$outcome" = price_limit ]; then
  # vibe 3.1.3 exits 3 and records outcome price_limit when --max-price stops the run.
  printf 'run-vibe: stopped at max-price 0 (plan budget spent; paid usage refused)\n' >&2
  # mmo_finish maps this phrase to exit 75 failure=limit, so the pool skips the worker.
  printf '%s\n' 'plan limit: quota exhausted' >> "$classify_file"
elif [ "$rc" -eq 1 ] && grep -q 'Missing MISTRAL_API_KEY' "$classify_file"; then
  printf 'run-vibe: no Mistral API key in this home; run `vibe --setup` once\n' >&2
  rc=77
elif [ "$rc" -eq 1 ]; then
  # Name the cause: an unknown --model alias, a config error, a provider failure.
  [ -n "$err_msg" ] || err_msg="$(tail -n 1 "$runtime_dir/stderr.txt")"
  printf 'run-vibe: vibe failed (outcome: %s): %s\n' "${outcome:-no export}" "${err_msg:0:500}" >&2
fi
if [ "$mode" != implement ] && [ "$(mmo_tree_state "$repo_dir" "$output_file")" != "$tree_before" ]; then
  printf 'run-vibe: the %s leg changed %s; inspect git status before trusting it\n' "$mode" "$repo_dir" >&2
  rc=7
fi
if [ "$rc" -eq 0 ] && [ -z "$(tr -d '[:space:]' < "$output_file")" ]; then
  printf 'run-vibe: missing or empty final-message artifact: %s\n' "$output_file" >&2
  rc=5
fi
if [ "$rc" -eq 0 ] && [ "$mode" = review ] && ! mmo_has_review_verdict "$output_file"; then
  printf 'run-vibe: review completed without APPROVE or NEEDS_WORK\n' >&2
  rc=6
fi
if [ "$rc" -eq 0 ] || [ "$rc" -eq 6 ]; then
  if [ -n "$out_dev" ]; then cat "$output_file" > "$out_dev"; else cat "$output_file"; fi
fi
mmo_finish run-vibe "$rc" "$classify_file" \
  "model=${served:-$model}" "effort=$effort" "mode=$mode" "log=$stream_file"
