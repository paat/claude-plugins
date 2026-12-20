#!/usr/bin/env bash
# /lawyer change detection. Runs the feed poll + feed-independent lifecycle
# re-check and persists new flags. Reads only the index JSON; snapshots untouched.
# Used by both the `check` subcommand and the start of every /lawyer run.
# Prints only WARNING lines; the caller prints any completion summary.
set -uo pipefail
source "$(dirname "$0")/lawyer-common.sh"

lawyer_validate_source || exit 1

[ -f "$REGISTRY" ] || { echo "Registry is empty; nothing to check."; exit 0; }

# Set when the change feed does not prove the window. Same exit as an unknown lifecycle.
FEED_INCOMPLETE=0
FEED_SATURATED=0
FEED_SATURATED_SOLO=0
FEED_LIMIT=500
FEED_REQUESTED_AT=""
SATURATED_MSG="window is saturated and cannot advance (limit=${FEED_LIMIT}, no continuation parameter)"
PREV_DEF='def with_prev($old): if $old == null then {} else {previous: (($old.previous // []) + [$old | del(.previous)])} end;'

# Persist the proven feed cursor into both the per-source map (.feed_cursors)
# and the legacy-compatible active global view (.last_feed_check_at / .last_feed_check_source).
# Preserves the outgoing source's cursor (or legacy unscoped datalake cursor on first
# switch to MCP without persisting any private URLs or secrets).
# Reads registry JSON from "$1" (or stdin when omitted) and atomically replaces "$REGISTRY".
persist_feed_cursor() {
  local input_file="${1:-}"
  local jq_filter='
    (.last_feed_check_source | if type == "string" then . else "" end) as $prev_src
    | (.last_feed_check_at | if type == "string" then . else "" end) as $prev_at
    | .feed_cursors = (if (.feed_cursors | type) == "object" then .feed_cursors else {} end)
    | (if $prev_src != "" and $prev_src != $src then
         if $prev_at != "" then .feed_cursors[$prev_src] = $prev_at
         else .feed_cursors |= del(.[$prev_src])
         end
       elif $prev_src == "" and $prev_at != "" and ($src | startswith("datalake:") | not) then
         .feed_cursors["datalake"] = $prev_at
       else . end)
    | .feed_cursors[$src] = $now
    | (if ($src | startswith("datalake:")) then .feed_cursors |= del(.["datalake"]) else . end)
    | .last_feed_check_at = $now
    | .last_feed_check_source = $src
  '
  if [ -n "$input_file" ]; then
    jq --arg now "$FEED_CURSOR_TARGET" --arg src "$FEED_SOURCE" "$jq_filter" "$input_file" > "${REGISTRY}.tmp" && mv "${REGISTRY}.tmp" "$REGISTRY"
  else
    jq --arg now "$FEED_CURSOR_TARGET" --arg src "$FEED_SOURCE" "$jq_filter" > "${REGISTRY}.tmp" && mv "${REGISTRY}.tmp" "$REGISTRY"
  fi
}

# One feed call per run: query without ?domain= and match client-side by rt_id.
# The server's ?domain= enum doesn't match the plugin's historical domain strings.
RT_IDS=$(jq -r '.entries | to_entries[] | .value.rt_id // empty' "$REGISTRY" | sort -u)

if [ -z "$RT_IDS" ]; then
  echo "Registry is empty; nothing to check."
else
  FEED_SOURCE=$(lawyer_feed_source_id)
  allow_legacy_cursor=true
  lawyer_is_mcp_source && allow_legacy_cursor=false
  STORED_CURSOR=$(jq -r --arg src "$FEED_SOURCE" --argjson allow_legacy "$allow_legacy_cursor" '
    (.last_feed_check_source | if type == "string" then . else "" end) as $global_src
    | (.last_feed_check_at | if type == "string" then . else "" end) as $global_at
    | (if (.feed_cursors | type) == "object" then .feed_cursors else {} end) as $cursors
    | ($cursors[$src] | if type == "string" then . else "" end) as $scoped_at
    | ($cursors["datalake"] | if type == "string" then . else "" end) as $legacy_dl_at
    | if $global_src == $src then
        # Active source matches global view: honor explicit override or removal of last_feed_check_at.
        $global_at
      elif $global_src == "" then
        if $allow_legacy then $global_at
        else $scoped_at
        end
      elif $scoped_at != "" then
        $scoped_at
      elif $allow_legacy and $legacy_dl_at != "" then
        $legacy_dl_at
      else
        ""
      end
  ' "$REGISTRY")
  if [ -n "$STORED_CURSOR" ]; then
    SINCE="$STORED_CURSOR"
    PREV_CURSOR="$STORED_CURSOR"
  else
    # First run or backend/datalake switch without a saved cursor for this
    # source — replay the 90-day lookback so amendments are not skipped.
    SINCE=$(python3 -c 'import datetime; print((datetime.datetime.now(datetime.UTC) - datetime.timedelta(days=90)).strftime("%Y-%m-%dT%H:%M:%SZ"))')
    PREV_CURSOR=""
  fi

  # Issued-at, not processed-at: events that arrive during the request stay in the next window.
  FEED_REQUESTED_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  FEED_CURSOR_TARGET="$FEED_REQUESTED_AT"

  events='[]'
  events_file=""
  feed_reason=""
  feed_add_reason() {
    if [ -n "$feed_reason" ]; then
      feed_reason="$feed_reason; $1"
    else
      feed_reason="$1"
    fi
  }

  feed_fetch_ok=0
  body=""
  if lawyer_is_mcp_source; then
    FEED_MAX_BATCHES=10
    events_file=$(mktemp)
    printf '[]\n' > "$events_file"
    mcp_snap_id=""
    mcp_as_of=""
    warn_flag="no"
    while IFS= read -r target_rt_id; do
      [ -z "$target_rt_id" ] && continue
      mcp_offset=0
      mcp_batch=0
      mcp_drained=0
      mcp_failed=0
      mcp_rt_total=""
      rt_item_count=0
      rt_seen_file=$(mktemp)
      while [ "$mcp_batch" -lt "$FEED_MAX_BATCHES" ]; do
        mcp_err_file=$(mktemp)
        mcp_rc=0
        if [ "$mcp_offset" -gt 0 ]; then
          body=$(lawyer_mcp changes "since=${SINCE}" "rt_id=${target_rt_id}" "offset=${mcp_offset}" "limit=${FEED_LIMIT}" 2>"$mcp_err_file") || mcp_rc=$?
        else
          body=$(lawyer_mcp changes "since=${SINCE}" "rt_id=${target_rt_id}" "limit=${FEED_LIMIT}" 2>"$mcp_err_file") || mcp_rc=$?
        fi
        mcp_err=$(tr '\n' ' ' < "$mcp_err_file" | sed 's/[[:space:]]\+/ /g; s/^ //; s/ $//')
        rm -f "$mcp_err_file"
        if [ "$mcp_rc" -ne 0 ]; then
          feed_add_reason "rt_id=${target_rt_id}: ${mcp_err:-MCP changes failed (exit $mcp_rc)}"
          mcp_failed=1
          break
        fi
        if ! printf '%s' "$body" | jq -e 'type == "object" and (.items | type) == "array"' >/dev/null 2>&1; then
          feed_add_reason "rt_id=${target_rt_id}: malformed or schema-invalid feed"
          mcp_failed=1
          break
        fi
        batch_snap=$(printf '%s' "$body" | jq -r 'if (.snapshot_id | type) == "string" then .snapshot_id else "" end')
        batch_as_of=$(printf '%s' "$body" | jq -r 'if (.as_of | type) == "string" then .as_of else "" end')
        batch_total=$(printf '%s' "$body" | jq -r 'if (.total | type) == "number" then (.total | tostring) else "" end')
        batch_next_offset=$(printf '%s' "$body" | jq -r 'if .next_offset == null then "" else (.next_offset | tostring) end')
        batch_warn=$(printf '%s' "$body" | jq -r 'if .warnings == null then "no" elif (.warnings | type) != "array" then "yes" elif (.warnings | length) > 0 then "yes" else "no" end')
        batch_count=$(printf '%s' "$body" | jq -r '.items | length')
        [ "$batch_warn" = "yes" ] && warn_flag="yes"
        if [ "$feed_fetch_ok" -eq 0 ]; then
          mcp_snap_id="$batch_snap"
          mcp_as_of="$batch_as_of"
          feed_fetch_ok=1
          [ -z "$mcp_snap_id" ] && feed_add_reason "missing snapshot_id"
        elif [ "$batch_snap" != "$mcp_snap_id" ] || [ "$batch_as_of" != "$mcp_as_of" ]; then
          feed_add_reason "MCP snapshot drifted across change-feed queries (rt_id=${target_rt_id})"
          mcp_failed=1
          break
        fi
        if [ "$mcp_batch" -eq 0 ]; then
          mcp_rt_total="$batch_total"
        elif [ "$batch_total" != "$mcp_rt_total" ]; then
          feed_add_reason "MCP total drifted across change-feed batches (rt_id=${target_rt_id})"
          mcp_failed=1
          break
        fi
        batch_items_file=$(mktemp)
        printf '%s' "$body" | jq -c '.items' > "$batch_items_file"
        batch_ids_file=$(mktemp)
        if ! jq -r '.[] | (.id | tostring)' "$batch_items_file" > "$batch_ids_file"; then
          rm -f "$batch_items_file" "$batch_ids_file"
          feed_add_reason "feed event id extraction failed (rt_id=${target_rt_id})"
          mcp_failed=1
          break
        fi
        cat "$batch_ids_file" >> "$rt_seen_file"
        rm -f "$batch_ids_file"
        rt_seen_total=$(wc -l < "$rt_seen_file" | tr -d ' ')
        rt_seen_unique=$(sort -u "$rt_seen_file" | wc -l | tr -d ' ')
        if [ "$rt_seen_total" -ne "$rt_seen_unique" ]; then
          rm -f "$batch_items_file"
          feed_add_reason "duplicate event id in MCP feed for rt_id=${target_rt_id}"
          mcp_failed=1
          break
        fi
        if jq -s -c '.[0] + .[1]' "$events_file" "$batch_items_file" > "${events_file}.tmp"; then
          mv "${events_file}.tmp" "$events_file"
        else
          rm -f "${events_file}.tmp" "$batch_items_file"
          feed_add_reason "feed item aggregation failed (rt_id=${target_rt_id})"
          mcp_failed=1
          break
        fi
        rm -f "$batch_items_file"
        rt_item_count=$((rt_item_count + batch_count))
        if [ -z "$batch_next_offset" ]; then
          if [ -n "$mcp_rt_total" ] && [ "$rt_item_count" -lt "$mcp_rt_total" ]; then
            feed_add_reason "incomplete MCP feed for rt_id=${target_rt_id} (${rt_item_count}/${mcp_rt_total} events without next_offset)"
          fi
          mcp_drained=1
          break
        fi
        if ! [[ "$batch_next_offset" =~ ^[1-9][0-9]*$ ]] || [ "$batch_next_offset" -ne $((mcp_offset + batch_count)) ]; then
          feed_add_reason "invalid MCP pagination cursor for rt_id=${target_rt_id} (next_offset=${batch_next_offset})"
          mcp_failed=1
          break
        fi
        mcp_offset="$batch_next_offset"
        mcp_batch=$((mcp_batch + 1))
      done
      rm -f "$rt_seen_file"
      if [ "$mcp_drained" -eq 0 ] && [ "$mcp_failed" -eq 0 ]; then
        if [ -z "$PREV_CURSOR" ]; then
          feed_add_reason "feed limit reached for rt_id=${target_rt_id} (${rt_item_count}/${mcp_rt_total:-?} events, next_offset=${mcp_offset}) on initial 90-day lookback — cursor not advanced; narrow last_feed_check_at or inspect recent changes manually"
        else
          feed_add_reason "paginated: feed limit reached for rt_id=${target_rt_id} (${rt_item_count}/${mcp_rt_total:-?} events, next_offset=${mcp_offset}) — more events remain; cursor not advanced"
        fi
      fi
    done <<< "$RT_IDS"
    if [ "$feed_fetch_ok" = 1 ]; then
      [ "$warn_flag" = "yes" ] && feed_add_reason "warnings"
      IFS='|' read -r mcp_cursor_state mcp_cursor_val <<< "$(python3 -c '
import datetime as dt, sys
as_of_raw, req_raw, prev_raw = sys.argv[1:4]
def parse(s):
    if not s or ("T" not in s and "t" not in s and " " not in s):
        return None
    try:
        d = dt.datetime.fromisoformat(s.replace("Z", "+00:00"))
    except ValueError:
        return None
    if d.tzinfo is None:
        d = d.replace(tzinfo=dt.timezone.utc)
    return d.astimezone(dt.timezone.utc)
a, r = parse(as_of_raw), parse(req_raw)
if a is None or r is None:
    print("invalid|")
    sys.exit(0)
target = min(a, r)
p = parse(prev_raw) if prev_raw else None
if p is not None and target < p:
    print("stale|" + target.strftime("%Y-%m-%dT%H:%M:%SZ"))
    sys.exit(0)
print("ok|" + target.strftime("%Y-%m-%dT%H:%M:%SZ"))
' "$mcp_as_of" "$FEED_REQUESTED_AT" "$PREV_CURSOR")"
      case "$mcp_cursor_state" in
        ok) FEED_CURSOR_TARGET="$mcp_cursor_val" ;;
        stale) feed_add_reason "stale snapshot (as_of precedes last_feed_check_at)" ;;
        *) feed_add_reason "missing or invalid snapshot as_of" ;;
      esac
    fi
  else
    # datalake-api.md: since, limit, and domain only — no offset or next page.
    # A page that fills limit is unproven; do not invent a continuation parameter.
    feed_url="$DATALAKE_URL/api/v1/changes/feed?since=${SINCE}&limit=${FEED_LIMIT}"
    curl_rc=0
    resp=$(lawyer_dl_curl --max-time 30 -s -w '\n%{http_code}' "$feed_url") || curl_rc=$?
    body=$(printf '%s' "$resp" | sed '$d')
    code=$(printf '%s' "$resp" | tail -n1)
    case "$code" in
      [0-9][0-9][0-9]) ;;
      *) code=000 ;;
    esac
    if [ "$curl_rc" -ne 0 ]; then
      feed_add_reason "transport (HTTP $code)"
    else
      case "$code" in
        2[0-9][0-9]) feed_fetch_ok=1 ;;
        *) feed_add_reason "HTTP $code" ;;
      esac
    fi

    # Usable items are still applied when the page itself is partial, warned, or full.
    # Transport failure and schema-invalid bodies are not a feed page.
    if [ "$feed_fetch_ok" = 1 ]; then
      if ! printf '%s' "$body" | jq -e 'type == "object" and (.items | type) == "array"' >/dev/null 2>&1; then
        feed_add_reason "malformed or schema-invalid feed"
      else
        events=$(printf '%s' "$body" | jq -c '.items')
        partial_flag=$(printf '%s' "$body" | jq -r 'if .partial == true then "yes" else "no" end')
        warn_flag=$(printf '%s' "$body" | jq -r 'if .warnings == null then "no" elif (.warnings | type) != "array" then "yes" elif (.warnings | length) > 0 then "yes" else "no" end')
        item_count=$(printf '%s' "$events" | jq -r 'length')
        [ "$partial_flag" = "yes" ] && feed_add_reason "partial"
        [ "$warn_flag" = "yes" ] && feed_add_reason "warnings"
        if [ "$item_count" -ge "$FEED_LIMIT" ]; then
          # Legacy datalake REST has no pagination; item order and whether since
          # is inclusive are undocumented, so a full page must not move
          # last_feed_check_at past events this page did not return.
          FEED_SATURATED=1
        fi
      fi
    fi
  fi

  # Match feed events against registered rt_ids (domain ignored — canonical rt_id or redaction_id alias is identity).
  # Write matched events to a temp file and pass via --slurpfile to avoid ARG_MAX on large matches.
  rt_ids_json=$(printf '%s\n' "$RT_IDS" | jq -R . | jq -s .)
  matched_file=$(mktemp)
  if [ -n "$events_file" ]; then
    if ! jq -c --argjson rts "$rt_ids_json" '
      [.[] | . as $e | select(
        (($e.rt_id | type) == "string" and ($rts | index($e.rt_id) != null))
        or (($e.redaction_id? | type) == "string" and $e.redaction_id != "" and ($rts | index($e.redaction_id) != null))
      )] | unique_by(.id)
    ' "$events_file" > "$matched_file"; then
      printf '[]\n' > "$matched_file"
      feed_add_reason "feed item match failed"
    fi
    rm -f "$events_file"
  else
    if ! printf '%s' "$events" | jq -c --argjson rts "$rt_ids_json" '
      [.[] | . as $e | select(
        (($e.rt_id | type) == "string" and ($rts | index($e.rt_id) != null))
        or (($e.redaction_id? | type) == "string" and $e.redaction_id != "" and ($rts | index($e.redaction_id) != null))
      )]
    ' > "$matched_file"; then
      printf '[]\n' > "$matched_file"
      # A failed match is not an empty page: keep the cursor so the event is not skipped.
      feed_add_reason "feed item match failed"
    fi
  fi

  # Re-detection while an issue is open (gh_issue_url != null) updates change info
  # but does NOT re-create an issue — surfaced as a reminder elsewhere.
  allow_legacy_source=true
  lawyer_is_mcp_source && allow_legacy_source=false
  updated=$(jq --slurpfile matched_wrap "$matched_file" --arg feed_source "$FEED_SOURCE" --argjson allow_legacy "$allow_legacy_source" "$PREV_DEF"'
    def same_source($s):
      ($s == $feed_source) or ($allow_legacy and (($s // "") == ""));
    reduce (($matched_wrap[0] // []) | sort_by(.detected_at, .id))[] as $e (.;
      .entries |= with_entries(
        if (
            .value.rt_id == $e.rt_id
            or (($e.redaction_id? | type) == "string" and $e.redaction_id != "" and .value.rt_id == $e.redaction_id)
          )
          and ((.value.change.feed_event_id? == $e.id and same_source(.value.change.feed_source?)) | not)
          and (([.value.change.previous[]? | select(.feed_event_id? == $e.id and same_source(.feed_source?))] | length) == 0) then
          .value.change as $old
          | .value.needs_review = true
          | .value.change_detected_at = $e.detected_at
          | .value.change = ({
              feed_event_id: $e.id,
              feed_source: $feed_source,
              type: $e.change_type,
              summary: $e.description,
              effective_date: $e.effective_date
            } + with_prev($old))
        else . end
      )
    )
  ' "$REGISTRY") || updated=""
  rm -f "$matched_file"

  if [ -z "$updated" ]; then
    feed_add_reason "registry update failed"
  fi
  if [ "$FEED_SATURATED" -eq 1 ]; then
    if [ -z "$feed_reason" ]; then
      FEED_SATURATED_SOLO=1
    else
      feed_add_reason "$SATURATED_MSG"
    fi
  fi
  if [ -n "$feed_reason" ]; then
    echo "WARNING: seaduste muudatuste kontroll ebaõnnestus ($feed_reason) — vaata üle käsitsi; incomplete coverage" >&2
    FEED_INCOMPLETE=1
  fi
  # Write beside the registry and replace it only after jq succeeds, so a bad
  # body cannot truncate last_feed_check_at or an existing pending flag.
  if [ -n "$updated" ]; then
    write_ok=0
    if [ -z "$feed_reason" ] && [ "$FEED_SATURATED_SOLO" -eq 0 ]; then
      printf '%s' "$updated" | persist_feed_cursor && write_ok=1
    else
      printf '%s' "$updated" | jq '.' > "${REGISTRY}.tmp" && mv "${REGISTRY}.tmp" "$REGISTRY" && write_ok=1
    fi
    if [ "$write_ok" = 0 ]; then
      rm -f "${REGISTRY}.tmp"
      if [ "$FEED_INCOMPLETE" -eq 0 ]; then
        feed_add_reason "registry write failed"
        if [ "$FEED_SATURATED_SOLO" -eq 1 ]; then
          feed_add_reason "$SATURATED_MSG"
        fi
        echo "WARNING: seaduste muudatuste kontroll ebaõnnestus ($feed_reason) — vaata üle käsitsi; incomplete coverage" >&2
      fi
      FEED_INCOMPLETE=1
      FEED_SATURATED_SOLO=0
    fi
  fi
fi

# lc_flag SLUG TYPE SUMMARY EFFECTIVE_DATE WARNING [STATUS]
# The newest change stays in .change; an earlier pending one moves to .change.previous.
# The served redaction id is recorded only when proven at flag time, so a saturated
# run can later re-verify the flag against it.
lc_flag() {
  if jq --arg s "$1" --arg type "$2" --arg summary "$3" --arg effdate "$4" --arg st "${6:-}" \
    --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg served "$served" --arg has_next "$has_next" --arg next "$served_next_date" "$PREV_DEF"'
    .entries[$s] as $e
    | (($e.change.served_redaktsioon_id // $e.redaktsioon_id) // "") as $base
    | .entries[$s].needs_review = true
    | (if $st == "" then . else .entries[$s].status = $st end)
    | .entries[$s].change_detected_at = $now
    | .entries[$s].change = ({
        feed_event_id: null,
        type: $type,
        summary: $summary,
        effective_date: (if $effdate == "" then null else $effdate end),
        served_redaktsioon_id: (if $base != "" and $base != $e.rt_id and $served != "" and ($served == $base or $type == "redaction_change") then $served else null end)
      }
      + (if $has_next == "true" then {served_next_redaktsioon_date: (if $next == "" then null else $next end)} else {} end)
      + with_prev($e.change))
  ' "$REGISTRY" > "${REGISTRY}.tmp" && mv "${REGISTRY}.tmp" "$REGISTRY"; then
    echo "WARNING: $1: $5"
  else
    rm -f "${REGISTRY}.tmp"
    echo "WARNING: $1: registry write failed — incomplete coverage; snapshot and review flags kept." >&2
    LC_INCOMPLETE=1
  fi
}

# Lifecycle re-check (feed-independent). The feed can miss a repeal/supersession.
# For each not-yet-flagged entry, re-fetch /citation and read status/in_force — a
# 200 + text does NOT mean the paragraph is still in force. Flag any served
# redaction that is no longer valid so it flows through the same fix path.
# A saturated window also re-verifies flagged entries against their recorded served state.
LC_SLUGS=$(jq -r --argjson sat "$FEED_SATURATED_SOLO" '.entries | to_entries[] | select(.value.needs_review != true or $sat == 1) | .key' "$REGISTRY")
LC_INCOMPLETE=0
LC_ACT_UNPROVEN=0
LC_NEXT_UNKNOWN=0
while IFS= read -r lcslug; do
  [ -z "$lcslug" ] && continue
  lc_act=$(jq -r --arg s "$lcslug" '.entries[$s].act_id' "$REGISTRY")
  if ! lawyer_slug_cite_url "$lcslug"; then
    echo "WARNING: $SLUG_CITE_ERROR — incomplete coverage; snapshot and review flags kept." >&2
    LC_INCOMPLETE=1
    continue
  fi
  lawyer_fetch_citation
  if [ "$CITE_LIFECYCLE" = unknown ]; then
    echo "WARNING: $lcslug: citation lifecycle unknown ($CITE_FAILURE) — incomplete coverage; snapshot and review flags kept." >&2
    LC_INCOMPLETE=1
    continue
  fi

  served=$(lawyer_cite_redaction_id "$CITE_BODY")
  rt=$(jq -r --arg s "$lcslug" '.entries[$s].rt_id // empty' "$REGISTRY")
  has_next=$(printf '%s' "$CITE_BODY" | jq -r 'has("next_redaktsioon_date")')
  served_next_date=$(printf '%s' "$CITE_BODY" | jq -r '.next_redaktsioon_date // empty')
  stored_next_date=$(jq -r --arg s "$lcslug" '.entries[$s] | (if .needs_review == true then .change.served_next_redaktsioon_date else .next_redaktsioon_date end) // empty' "$REGISTRY")
  served_red_date=$(lawyer_cite_redaction_date "$CITE_BODY")
  next_kind=""
  if [ "$has_next" = "true" ]; then
    if [ -n "$served_next_date" ] && [ "$served_next_date" != "$stored_next_date" ]; then
      next_kind=new
    elif [ -z "$served_next_date" ] && [ -n "$stored_next_date" ] && [ -n "$served_red_date" ] && [[ "$served_red_date" < "$stored_next_date" ]]; then
      next_kind=withdrawn
    fi
  fi
  next_note="" fa_summary="" fa_eff_date="" fa_warn=""
  case "$next_kind" in
    new)
      next_note="; avaldatud on ka tulevane redaktsioon (jõustub $served_next_date)"
      fa_summary="Aktile on avaldatud tulevane redaktsioon (jõustub $served_next_date) — kontrolli muudatust enne jõustumist"
      fa_eff_date="$served_next_date"
      fa_warn="aktile on avaldatud tulevane redaktsioon (jõustub $served_next_date) — märgitud läbivaatamiseks"
      ;;
    withdrawn)
      next_note="; varem avaldatud tulevane redaktsioon (jõustub $stored_next_date) ei ole enam avaldatud"
      fa_summary="Varem avaldatud tulevane redaktsioon (jõustub $stored_next_date) ei ole enam avaldatud — kontrolli, kas muudatus tühistati või lükati edasi"
      fa_warn="varem avaldatud tulevane redaktsioon (jõustub $stored_next_date) ei ole enam avaldatud — märgitud läbivaatamiseks"
      ;;
  esac

  # A flagged entry's snapshot is the pre-change baseline, so it is proven only by
  # its recorded served redaction id and next date.
  if [ "$(jq -r --arg s "$lcslug" '.entries[$s].needs_review == true' "$REGISTRY")" = true ]; then
    if [ "$CITE_LIFECYCLE" = verified-invalid ]; then
      [ "$(jq -r --arg s "$lcslug" '.entries[$s].change.type // empty' "$REGISTRY")" = lifecycle ] && continue
    else
      recorded=$(jq -r --arg s "$lcslug" '.entries[$s].change.served_redaktsioon_id // empty' "$REGISTRY")
      reason=""
      if [ -z "$recorded" ]; then
        reason="pending-review entry has no recorded redaction — run /lawyer ack $lcslug after review"
      elif [ -z "$served" ] || [ "$served" = "$rt" ]; then
        reason="served citation URL has no redaction-unique id — review the act manually"
      fi
      if [ -n "$reason" ]; then
        echo "WARNING: $lcslug: akti redaktsiooni ei saa tõendada ($reason) — incomplete coverage." >&2
        LC_ACT_UNPROVEN=1
      elif [ "$served" != "$recorded" ]; then
        lc_flag "$lcslug" redaction_change "Akti redaktsioon muutus läbivaatamise ootel ($recorded -> $served) — kontrolli akti muudatusi$next_note" "$served_red_date" "akti redaktsioon muutus ($recorded -> $served) — märgitud läbivaatamiseks"
      elif [ -n "$fa_summary" ]; then
        lc_flag "$lcslug" future_amendment "$fa_summary" "$fa_eff_date" "$fa_warn"
      elif [ "$(jq -r --arg s "$lcslug" '.entries[$s].change | has("served_next_redaktsioon_date")' "$REGISTRY")" != true ] \
        || [ "$has_next" != true ] || [ -n "$served_next_date" ]; then
        LC_NEXT_UNKNOWN=1
      fi
      continue
    fi
  fi

  case "$CITE_LIFECYCLE" in
    verified-valid)
      text=$(printf '%s' "$CITE_BODY" | jq -r '.text // empty')
      if [ -z "$text" ]; then
        echo "WARNING: $lcslug: citation text empty — incomplete coverage; snapshot and review flags kept." >&2
        LC_INCOMPLETE=1
        continue
      fi
      normalised=$(printf '%s' "$text" | lawyer_normalise)
      if [ -z "$normalised" ]; then
        echo "WARNING: $lcslug: citation text empty — incomplete coverage; snapshot and review flags kept." >&2
        LC_INCOMPLETE=1
        continue
      fi
      snap="${LAWS_DIR}/${lcslug}.txt"
      if [ ! -f "$snap" ] || [ ! -r "$snap" ]; then
        echo "WARNING: $lcslug: snapshot missing or unreadable — incomplete coverage; snapshot and review flags kept." >&2
        LC_INCOMPLETE=1
        continue
      fi

      if printf '%s\n' "$normalised" | cmp -s - "$snap"; then
        stored=$(jq -r --arg s "$lcslug" '.entries[$s].redaktsioon_id // empty' "$REGISTRY")
        stored_red_date=$(jq -r --arg s "$lcslug" '.entries[$s].redaktsioon_date // empty' "$REGISTRY")

        if { [ -z "$stored" ] || [ "$stored" = "$rt" ]; } && [ -n "$served" ] && [ "$served" != "$rt" ] && [ -n "$stored_red_date" ] && [ "$stored_red_date" = "$served_red_date" ]; then
          if jq --arg s "$lcslug" --arg served "$served" '.entries[$s].redaktsioon_id = $served' "$REGISTRY" > "${REGISTRY}.tmp" && mv "${REGISTRY}.tmp" "$REGISTRY"; then
            stored="$served"
          else
            rm -f "${REGISTRY}.tmp"
            echo "WARNING: $lcslug: registry write failed — incomplete coverage; snapshot and review flags kept." >&2
            LC_INCOMPLETE=1
            continue
          fi
        fi

        if [ -n "$stored" ] && [ -n "$served" ] && [ "$stored" != "$rt" ] && [ "$served" != "$rt" ] && [ "$served" != "$stored" ]; then
          lc_flag "$lcslug" redaction_change "Akti redaktsioon muutus ($stored -> $served); tsiteeritud tekst on sama — kontrolli akti muid muudatusi$next_note" "$served_red_date" "akti redaktsioon muutus ($stored -> $served) — märgitud läbivaatamiseks"
          continue
        fi

        if [ -z "$stored" ] || [ "$stored" = "$rt" ] || [ -z "$served" ] || [ "$served" = "$rt" ]; then
          if [ "$FEED_SATURATED_SOLO" -eq 1 ]; then
            reason=""
            if [ -n "$served" ] && [ "$served" != "$rt" ]; then
              reason="stored redaktsioon_id missing or not redaction-unique — run /lawyer ack $lcslug"
            else
              reason="served citation URL has no redaction-unique id — review the act manually"
            fi
            echo "WARNING: $lcslug: akti redaktsiooni ei saa tõendada ($reason) — incomplete coverage." >&2
            LC_ACT_UNPROVEN=1
          fi
        fi

        if [ -n "$fa_summary" ]; then
          lc_flag "$lcslug" future_amendment "$fa_summary" "$fa_eff_date" "$fa_warn"
        elif [ "$has_next" != true ] || [ -n "$served_next_date" ]; then
          LC_NEXT_UNKNOWN=1
        fi
        continue
      fi
      lc_flag "$lcslug" text_change "Tsiteeritud tekst erineb hetktõmmisest — tuvastatud /citation otsevõrdlusega, mitte feed-sündmusega$next_note" "" "tsiteeritud tekst erineb hetktõmmisest — märgitud läbivaatamiseks"
      continue ;;
  esac
  if lawyer_is_mcp_source && [ "$CITE_LIFECYCLE" = verified-invalid ] && [ "$CITE_STATUS" = future ] && [ "$CITE_IN_FORCE" = false ]; then
    lc_expected_eff=$(jq -r --arg s "$lcslug" '.entries[$s].expected_effective_date // empty' "$REGISTRY")
    if [ -n "$lc_expected_eff" ]; then
      continue
    fi
  fi
  lc_status="$CITE_STATUS"
  lc_flag "$lcslug" lifecycle "Akt ei ole enam jõus (status=${lc_status:-not_in_force}) — tuvastatud /citation elutsükli-kontrolliga, mitte feed-sündmusega" "" "akt $lc_act ei ole enam jõus (status=${lc_status:-not_in_force}) — märgitud läbivaatamiseks" "$lc_status"
done <<< "$LC_SLUGS"

# Advance when every entry was verified directly; an unprovable act redaction exits non-zero but does not hold the cursor because the feed cannot page.
# Never applies to native MCP (which supports pagination and requires valid as_of).
if ! lawyer_is_mcp_source && [ "$FEED_SATURATED_SOLO" -eq 1 ]; then
  if [ "$LC_INCOMPLETE" -eq 0 ]; then
    write_ok=0
    persist_feed_cursor "$REGISTRY" && write_ok=1
    if [ "$write_ok" = 0 ]; then
      rm -f "${REGISTRY}.tmp"
      echo "WARNING: seaduste muudatuste kontroll ebaõnnestus (registry write failed) — vaata üle käsitsi; incomplete coverage" >&2
      FEED_INCOMPLETE=1
    elif [ "$LC_NEXT_UNKNOWN" -eq 1 ]; then
      echo "NOTE: muudatuste aken oli küllastunud; tulevaste redaktsioonide etteteatamist ei saa täielikult tõendada (/citation ei tagasta next_redaktsioon_date või tagastab ainult varaseima)"
    fi
    [ "$LC_ACT_UNPROVEN" -eq 1 ] && FEED_INCOMPLETE=1
  else
    echo "WARNING: seaduste muudatuste kontroll ebaõnnestus ($SATURATED_MSG) — vaata üle käsitsi; incomplete coverage" >&2
    FEED_INCOMPLETE=1
  fi
fi

# Future-effective-date watch (feed- and lifecycle-independent). /changes/feed
# only reports events it detects; a postponement of a not-yet-in-force act's
# effective date is not itself an "event" the feed necessarily surfaces, so an
# entry can silently drift out of sync with reality.
# - In datalake mode: poll RT directly for any entry carrying
#   expected_effective_date and compare against the served redaction's
#   "Jõustumise kp:" header (best-effort; skips silently on curl/parse failure).
# - In LAWYER_SOURCE=arikratt mode: never fetch raw HTML or direct RT resources;
#   query native `lawyer_mcp act rt_id=<redaktsioon_id or rt_id>`, confirm matching
#   RT family (and specific redaction_id when available), and read structured
#   `.act.valid_from` ISO date (fail incomplete without modifying the entry if
#   unavailable or mismatched).
FE_SLUGS=$(jq -r '.entries | to_entries[] | select(.value.expected_effective_date != null and .value.needs_review != true) | .key' "$REGISTRY")
TODAY=$(date -u +%Y-%m-%d)
while IFS= read -r feslug; do
  [ -z "$feslug" ] && continue
  fe_rt_id=$(jq -r --arg s "$feslug" '.entries[$s].rt_id // empty' "$REGISTRY")
  fe_red_id=$(jq -r --arg s "$feslug" '.entries[$s].redaktsioon_id // empty' "$REGISTRY")
  fe_expected=$(jq -r --arg s "$feslug" '.entries[$s].expected_effective_date' "$REGISTRY")
  fe_new=""
  if lawyer_is_mcp_source; then
    if [ -z "$fe_rt_id" ]; then
      echo "WARNING: $feslug: tulevase jõustumiskuupäeva kontroll ebaõnnestus (missing rt_id) — incomplete coverage; entry left unchanged." >&2
      LC_INCOMPLETE=1
      continue
    fi
    if ! lawyer_mcp_resolve_act_id "$fe_rt_id" "$fe_red_id"; then
      echo "WARNING: $feslug: tulevase jõustumiskuupäeva kontroll ebaõnnestus (${CITE_FAILURE:-MCP act failed}) — incomplete coverage; entry left unchanged." >&2
      LC_INCOMPLETE=1
      continue
    fi
    IFS='|' read -r fe_check_state fe_check_val <<< "$(printf '%s' "$RESOLVED_ACT_BODY" | jq -r '
      if (.act.valid_from | type) != "string" or ((.act.valid_from | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$")) | not) then "err|missing or invalid act.valid_from"
      else "ok|" + .act.valid_from
      end
    ' 2>/dev/null || echo "err|invalid act JSON")"
    if [ "$fe_check_state" != "ok" ] || [ -z "$fe_check_val" ]; then
      echo "WARNING: $feslug: tulevase jõustumiskuupäeva kontroll ebaõnnestus (${fe_check_val:-unverified act response}) — incomplete coverage; entry left unchanged." >&2
      LC_INCOMPLETE=1
      continue
    fi
    fe_new="$fe_check_val"
  else
    [ -n "$fe_rt_id" ] || continue
    fe_html=$(curl --max-time 30 -s "$RT_PUBLIC_API/akt/${fe_rt_id}/blob-html" 2>/dev/null) || continue
    fe_new=$(printf '%s' "$fe_html" | lawyer_extract_effective_date 2>/dev/null) || continue
    [ -n "$fe_new" ] || continue
  fi
  if [ "$fe_new" != "$fe_expected" ]; then
    NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    # Re-baseline to the announced date so the same postponement/acceleration
    # is flagged once, not again on every run after ack. ISO date strings
    # compare correctly lexicographically; equality can't reach this branch
    # (guarded by the != check above).
    jq --arg s "$feslug" --arg now "$NOW" --arg old "$fe_expected" --arg new "$fe_new" '
      ($new > $old) as $later
      | .entries[$s].needs_review = true
      | .entries[$s].change_detected_at = $now
      | .entries[$s].expected_effective_date = $new
      | .entries[$s].change = {
          feed_event_id: null,
          type: (if $later then "postponement" else "acceleration" end),
          summary: ("Jõustumise kp muutus: " + $old + " -> " + $new),
          effective_date: $new
        }
    ' "$REGISTRY" > "${REGISTRY}.tmp"
    mv "${REGISTRY}.tmp" "$REGISTRY"
    echo "WARNING: $feslug: jõustumise kuupäev muutus ($fe_expected -> $fe_new) — märgitud läbivaatamiseks"
  elif [[ "$fe_expected" < "$TODAY" || "$fe_expected" == "$TODAY" ]]; then
    jq --arg s "$feslug" '.entries[$s].expected_effective_date = null' "$REGISTRY" > "${REGISTRY}.tmp"
    mv "${REGISTRY}.tmp" "$REGISTRY"
  fi
done <<< "$FE_SLUGS"

check_rc=0
if [ "$FEED_INCOMPLETE" -ne 0 ] || [ "$LC_INCOMPLETE" -ne 0 ]; then
  check_rc=1
fi
exit "$check_rc"
