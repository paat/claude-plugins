#!/usr/bin/env bash
# Sourced by refresh-model-versions.sh. Public API shapes probed 2026-10-30.
# Fetch into scratch space; publish a full initial TSV only after every feed validates,
# or carry forward failed feeds' last good rows on incremental runs.
# refresh_feeds's optional 3rd arg is the previous catalog (default: the current one).
# Each fetched feed is parsed against the current catalog and against that feed's base ids:
# the previous catalog, the pool ids, and non-empty model ids stored in old evals.tsv rows whose
# source column equals that feed. An id stored for another feed is not included, so it cannot mask
# a lookup change here. Stored ids were valid when that feed's rows were written, so a feed that
# failed on the retirement run and kept its id is not a feed change when it next succeeds against
# a catalog that no longer lists it.
# A failed feed's carried rows are copied as its base rows and are not re-resolved.
eval_get() { curl --fail --silent --show-error --location --max-time 45 "$@"; }

eval_arena() {
  local config=$1 dest=$2 offset=0 count total expected_total='' page="$2.page"
  : >"$dest.rows" || return
  while :; do
    eval_get "https://datasets-server.huggingface.co/rows?dataset=lmarena-ai/leaderboard-dataset&config=$config&split=latest&offset=$offset&length=100" >"$page" || return
    jq -e --argjson offset "$offset" '
      .partial == false and (.num_rows_total|type == "number" and . > 0)
      and (.rows|type == "array" and length > 0 and length <= 100)
      and all(.rows | to_entries[]; .value.row_idx == ($offset + .key)
        and .value.truncated_cells == [] and (.value.row|type == "object"))
    ' "$page" >/dev/null || return 1
    total=$(jq -r '.num_rows_total' "$page") || return
    count=$(jq -r '.rows|length' "$page") || return
    [[ -z $expected_total || $total == "$expected_total" ]] || return 1
    expected_total=$total
    jq -c '.rows[].row' "$page" >>"$dest.rows" || return
    offset=$((offset + count))
    (( offset <= total )) || return 1
    (( offset < total )) || break
  done
  jq -s '.' "$dest.rows" >"$dest" || return
  # Categories publish independently (observed image_to_webdev lagged overall).
  jq -e 'group_by(.category) | all(.[]; map(.leaderboard_publish_date)|unique|length == 1)' "$dest" >/dev/null
}

eval_parse() { # FEED SCRATCH IDS OUT AS_OF
  local feed=$1 scratch=$2 ids=$3 out=$4 as_of=$5
  jq -er --arg feed "$feed" --arg as_of "$as_of" \
    --rawfile aliases "$REPO/scripts/model-eval-aliases.tsv" --rawfile catalog "$ids" \
    -f "$REPO/scripts/model-eval-parse.jq" "$scratch/$feed.json" >"$out"
}

eval_fetch_one() {
  local feed=$1 scratch=$2 ids=$3 as_of=${4:-$(date -u +%F)}
  case "$feed" in
    openrouter)
      eval_get https://openrouter.ai/api/v1/models >"$scratch/openrouter.json" || return
      ;;
    arena-webdev)
      eval_arena webdev "$scratch/arena-webdev.json" || return
      ;;
    arena-agent)
      eval_arena agent "$scratch/arena-agent.json" || return
      ;;
    terminal)
      # Undocumented Harbor Hub read-only POST; data licence UNKNOWN.
      eval_get -H 'Content-Type: application/json' \
        --data '{"package":"terminal-bench/terminal-bench","name":"4-0-0"}' \
        https://ofhuhcpkvzjlejydnvyd.supabase.co/functions/v1/leaderboard-read >"$scratch/terminal.json" || return
      ;;
    bug-hunt)
      # Bug Hunt Bench (MIT per its README): CSV, one task on two repos, blind-judged, per effort and harness.
      eval_get https://raw.githubusercontent.com/phuryn/bug-hunt-bench/main/results/runs.csv |
        jq -Rs -f "$REPO/scripts/model-eval-csv.jq" >"$scratch/bug-hunt.json" || return
      ;;
    *) return 2 ;;
  esac
  eval_parse "$feed" "$scratch" "$ids" "$scratch/$feed.tsv" "$as_of" || return
}

refresh_feeds() {
  local catalog=$1 pool=$2 base_catalog=${3:-$1} scratch old feed stale_file joined as_of
  local -a feeds=(openrouter arena-webdev arena-agent terminal bug-hunt)
  local -a failed_feeds=()
  old="$STATE/evals.tsv"
  stale_file="$STATE/stale-feeds.txt"
  stale_feeds_all() { printf '%s\n' "${feeds[@]}" >"$stale_file"; }
  scratch=$(mktemp -d "$STATE/feeds.XXXXXX") || { stale_feeds_all; return 1; }
  { cat "$catalog" && awk -F '\t' '!/^#/ && NF >= 3 {print $3}' "$pool"; } >"$scratch/ids" || {
    stale_feeds_all
    rm -rf "$scratch"
    return 1
  }
  printf '%s\n' $'model\tname\tvendor\tmetric\tvalue\tci_low\tci_high\trank\teffort\tharness\tpreliminary\tcanonical_slug\tsource\tas_of\ttokens\tcost_usd' >"$scratch/evals.tsv" || {
    stale_feeds_all
    rm -rf "$scratch"
    return 1
  }
  cp "$scratch/evals.tsv" "$scratch/base.tsv" || {
    stale_feeds_all
    rm -rf "$scratch"
    return 1
  }
  for feed in "${feeds[@]}"; do
    as_of=$(date -u +%F)
    if ! eval_fetch_one "$feed" "$scratch" "$scratch/ids" "$as_of"; then
      if [[ ! -f $old ]]; then
        stale_feeds_all
        log 'FAIL: eval feed fetch/schema; keeping last good evals.tsv; catalog detection continues'
        rm -rf "$scratch"
        return 1
      fi
      failed_feeds+=("$feed")
      awk -F '\t' -v f="$feed" 'NR > 1 && $13 == f' "$old" >"$scratch/$feed.tsv" || {
        stale_feeds_all
        rm -rf "$scratch"
        return 1
      }
      cp "$scratch/$feed.tsv" "$scratch/$feed.base.tsv" || {
        stale_feeds_all
        rm -rf "$scratch"
        return 1
      }
      log "FAIL: eval feed $feed fetch/schema; keeping last good $feed rows"
    elif ! {
        # This feed's stored ids only. Another feed's id must not resolve a name here.
        cat "$base_catalog" &&
          awk -F '\t' '!/^#/ && NF >= 3 {print $3}' "$pool" &&
          if [[ -f $old ]]; then
            awk -F '\t' -v f="$feed" 'NR > 1 && $13 == f && $1 != "" {print $1}' "$old"
          fi
      } >"$scratch/base-ids" ||
      ! eval_parse "$feed" "$scratch" "$scratch/base-ids" "$scratch/$feed.base.tsv" "$as_of"; then
      stale_feeds_all
      log 'FAIL: eval comparison; keeping last good evals.tsv'
      rm -rf "$scratch"
      return 1
    fi
    cat "$scratch/$feed.tsv" >>"$scratch/evals.tsv" || {
      stale_feeds_all
      rm -rf "$scratch"
      return 1
    }
    cat "$scratch/$feed.base.tsv" >>"$scratch/base.tsv" || {
      stale_feeds_all
      rm -rf "$scratch"
      return 1
    }
  done
  # Arena contains duplicate model/category names; retain them as evidence.
  # The comparison suppresses rank triggers for ambiguous identities.
  if (( ${#failed_feeds[@]} == ${#feeds[@]} )); then
    stale_feeds_all
    log 'FAIL: eval feed fetch/schema; keeping last good evals.tsv; catalog detection continues'
    rm -rf "$scratch"
    return 1
  fi
  if [[ ! -f $old ]]; then
    : >"$STATE/eval-pending.txt" || { stale_feeds_all; rm -rf "$scratch"; return 1; }
    if ! : >"$stale_file"; then
      log 'FAIL: could not clear stale-feeds marker'
      rm -rf "$scratch"
      return 1
    fi
    mv "$scratch/evals.tsv" "$old" || { stale_feeds_all; rm -rf "$scratch"; return 1; }
    log 'eval feeds seeded; 0 pending rows'
    rm -rf "$scratch"
    return 0
  fi
  # base.tsv is line-aligned with evals.tsv. A mismatch means the two parses diverged.
  if [[ $(wc -l <"$scratch/evals.tsv") != "$(wc -l <"$scratch/base.tsv")" ]] || ! jq -nr \
    --rawfile old "$old" --rawfile new "$scratch/evals.tsv" --rawfile base "$scratch/base.tsv" \
    --rawfile pool "$pool" -f "$REPO/scripts/model-eval-changes.jq" >"$scratch/changes"; then
    stale_feeds_all
    log 'FAIL: eval comparison; keeping last good evals.tsv'
    rm -rf "$scratch"
    return 1
  fi
  # Pending evidence survives an open PR or failed headless pass; acknowledge only on success.
  touch "$STATE/eval-pending.txt"
  sort -u "$STATE/eval-pending.txt" "$scratch/changes" >"$scratch/pending" || { stale_feeds_all; rm -rf "$scratch"; return 1; }
  mv "$scratch/pending" "$STATE/eval-pending.txt" || { stale_feeds_all; rm -rf "$scratch"; return 1; }
  mv "$scratch/evals.tsv" "$STATE/evals.tsv" || { stale_feeds_all; rm -rf "$scratch"; return 1; }
  awk -F '\t' 'NR>1 {n[$13]++} END {for(s in n) printf "feed %s: %d rows\n",s,n[s]}' "$STATE/evals.tsv" | sort
  log "eval material evidence: $(wc -l <"$scratch/changes") new rows; $(wc -l <"$STATE/eval-pending.txt") pending rows"
  if (( ${#failed_feeds[@]} > 0 )); then
    printf '%s\n' "${failed_feeds[@]}" >"$stale_file" || log 'FAIL: could not write stale-feeds marker'
    joined=$(IFS=,; echo "${failed_feeds[*]}")
    log "FAIL: eval feed fetch/schema; keeping last good rows for failed feeds ($joined); catalog detection continues"
    rm -rf "$scratch"
    return 1
  fi
  if ! : >"$stale_file"; then
    log 'FAIL: could not clear stale-feeds marker'
    rm -rf "$scratch"
    return 1
  fi
  rm -rf "$scratch"
}
