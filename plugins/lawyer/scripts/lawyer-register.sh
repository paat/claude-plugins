#!/usr/bin/env bash
# /lawyer register <slug> <act_id> <citation> <purpose> [--force]
# Registers one load-bearing Estonian legal paragraph: resolves act metadata,
# fetches + snapshots the paragraph text, and writes the registry entry.
# --force overrides the lifecycle guard (register a paragraph the datalake
# reports as not in force). Hard-fails without leaving a partial snapshot/entry.
set -uo pipefail
source "$(dirname "$0")/lawyer-common.sh"

lawyer_validate_source || exit 1

# Strip an optional --force flag from anywhere in the args before positional
# assignment.
FORCE=0
_args=()
for a in "$@"; do
  if [ "$a" = "--force" ]; then FORCE=1; else _args+=("$a"); fi
done
set -- "${_args[@]}"

SLUG="${1:-}"
ACT_ID="${2:-}"
CITATION="${3:-}"
PURPOSE="${4:-}"
if [ -z "$SLUG" ] || [ -z "$ACT_ID" ] || [ -z "$CITATION" ] || [ -z "$PURPOSE" ]; then
  echo "Usage: lawyer-register.sh <slug> <act_id> <citation> <purpose> [--force]"
  exit 1
fi

[[ "$SLUG" =~ ^[a-z0-9-]+$ ]] || { echo "Error: slug must match [a-z0-9-]+"; exit 1; }
[[ "$ACT_ID" =~ ^[0-9]+$ ]] || { echo "Error: act_id must be an integer — use /laws/search .id, not rt_id or RT URL segment"; exit 1; }

IFS='|' read -r PARAGRAPH PARAGRAPH_Q SECTION SECTION_Q POINT POINT_Q <<< "$(lawyer_parse_citation "$CITATION")"
[ -n "$PARAGRAPH" ] || { echo "Error: could not parse citation '$CITATION' (expected '§ N [lg|lg.|lõige|lõike N] [p|p.|punkt|punkti N]')"; exit 1; }

lawyer_registry_init
mkdir -p "$LAWS_DIR"

# Resolve act metadata (rt_id, title, type) before deduplicating so a numeric
# act_id reused across catalogs never collides with a different act's slug.
if lawyer_is_mcp_source; then
  act_err_file=$(mktemp)
  act_rc=0
  graph_body=$(lawyer_mcp act "act_id=${ACT_ID}" 2>"$act_err_file") || act_rc=$?
  act_err=$(tr '\n' ' ' < "$act_err_file" | sed 's/[[:space:]]\+/ /g; s/^ //; s/ $//')
  rm -f "$act_err_file"
  if [ "$act_rc" -ne 0 ]; then
    echo "Error: MCP act act_id=${ACT_ID} failed (${act_err:-exit $act_rc}) — act_id is probably wrong" >&2
    exit 1
  fi
  if ! printf '%s' "$graph_body" | jq -e --argjson act "$ACT_ID" '
    (.act | type) == "object"
    and (.act.id | type) == "number" and .act.id == $act
    and (.act.rt_id | type) == "string" and ((.act.rt_id | gsub("^\\s+|\\s+$"; "")) | length) > 0
  ' >/dev/null 2>&1; then
    echo "Error: MCP act act_id=${ACT_ID} returned mismatched or invalid act identity" >&2
    exit 1
  fi
else
  graph_resp=$(lawyer_dl_curl --max-time 30 -s -w '\n%{http_code}' \
    "$DATALAKE_URL/api/v1/laws/${ACT_ID}/graph")
  graph_code=$(printf '%s' "$graph_resp" | tail -n1)
  graph_body=$(printf '%s' "$graph_resp" | sed '$d')
  if [ "$graph_code" != "200" ]; then
    echo "Error: /laws/${ACT_ID}/graph returned HTTP $graph_code — act_id is probably wrong"
    echo "       Try: $DATALAKE_URL/api/v1/laws/search?q=<act-name> to find the correct .id"
    exit 1
  fi
  if ! printf '%s' "$graph_body" | jq -e --argjson act "$ACT_ID" '
    (.act | type) == "object"
    and (.act.id == null or ((.act.id | type) == "number" and .act.id == $act))
    and (.act.rt_id | type) == "string" and ((.act.rt_id | gsub("^\\s+|\\s+$"; "")) | length) > 0
  ' >/dev/null 2>&1; then
    echo "Error: /laws/${ACT_ID}/graph returned mismatched or invalid act identity" >&2
    exit 1
  fi
fi
RT_ID=$(echo "$graph_body" | jq -r '.act.rt_id // empty')
ACT_TITLE=$(echo "$graph_body" | jq -r '.act.title // "Teadmata seadus"')
ACT_TYPE=$(echo "$graph_body" | jq -r '.act.act_type // ""')
[ -n "$RT_ID" ] || { echo "Error: act metadata for ${ACT_ID} has no .act.rt_id"; exit 1; }

# Idempotency on canonical (rt_id, citation)
existing=$(jq -r --arg rt "$RT_ID" --arg cit "$CITATION" \
  '.entries | to_entries[] | select(.value.rt_id == $rt and .value.citation == $cit) | .key' \
  "$REGISTRY" | head -n1)
if [ -n "$existing" ] && [ "$existing" != "$SLUG" ]; then
  echo "Entry (rt_id=$RT_ID, citation=$CITATION) already registered as '$existing'. Reusing; no action taken."
  exit 0
fi

if lawyer_is_mcp_source; then
  reg_para=$(lawyer_format_coord "$PARAGRAPH" "$PARAGRAPH_Q")
  reg_sec=$(lawyer_format_coord "$SECTION" "$SECTION_Q")
  reg_pt=$(lawyer_format_coord "$POINT" "$POINT_Q")
  lawyer_fetch_citation "$ACT_ID" "$reg_para" "$reg_sec" "$reg_pt"
else
  cite_url=$(lawyer_cite_url "$ACT_ID" "$PARAGRAPH" "$PARAGRAPH_Q" "$SECTION" "$SECTION_Q" "$POINT" "$POINT_Q")
  lawyer_fetch_citation "$cite_url"
fi
if [ "$CITE_LIFECYCLE" = unknown ]; then
  echo "Error: citation lifecycle unknown for '$SLUG' ($CITE_FAILURE) — refusing to register, even with --force; no entry or snapshot was written." >&2
  exit 1
fi
cite_body="$CITE_BODY"
cite_rt_id=$(printf '%s' "$cite_body" | jq -r 'if (.rt_id | type) == "string" then .rt_id else "" end' 2>/dev/null || true)
if [ -n "$cite_rt_id" ] && [ "$cite_rt_id" != "$RT_ID" ]; then
  echo "Error: citation rt_id mismatch for '$SLUG' (expected ${RT_ID}, got ${cite_rt_id}) — refusing to register; no entry or snapshot was written." >&2
  exit 1
fi
cite_act_id=$(printf '%s' "$cite_body" | jq -r 'if (.act_id | type) == "number" then (.act_id | tostring) else "" end' 2>/dev/null || true)
if [ -n "$cite_act_id" ] && [ "$cite_act_id" != "$ACT_ID" ]; then
  echo "Error: citation act_id mismatch for '$SLUG' (expected ${ACT_ID}, got ${cite_act_id}) — refusing to register; no entry or snapshot was written." >&2
  exit 1
fi
text=$(echo "$cite_body" | jq -r '.text // empty')
REDAKTSIOON_URL=$(echo "$cite_body" | jq -r '.url // empty')
REDAKTSIOON_ID=$(lawyer_cite_redaction_id "$cite_body")

# --force permits deliberate registration of an explicitly non-valid law only.
# Check lifecycle guard before text presence so a verified-invalid citation with
# null text is rejected for lifecycle (not misreported as empty text), while
# still refusing to write an empty/fabricated snapshot even under --force.
REDAKTSIOON_DATE=$(lawyer_cite_redaction_date "$cite_body")
NEXT_REDAKTSIOON_DATE=$(echo "$cite_body" | jq -r '.next_redaktsioon_date // empty')
NOT_IN_FORCE=0
[ "$CITE_LIFECYCLE" = verified-invalid ] && NOT_IN_FORCE=1
if [ "$NOT_IN_FORCE" = "1" ] && [ "$FORCE" != "1" ]; then
  echo "Error: act ${ACT_ID} is status=${CITE_STATUS:-unknown}, in_force=${CITE_IN_FORCE:-unknown} — not in force."
  echo "       Refusing to register a repealed/superseded/never-in-force paragraph as a load-bearing dependency."
  echo "       A 200 from /citation does NOT mean the law is current law. Re-check the act in Riigi Teataja,"
  echo "       or pass --force to override (e.g. you are intentionally tracking a soon-to-enter-force redaction)."
  exit 1
fi
if [ "$NOT_IN_FORCE" = "1" ]; then
  echo "WARNING: overriding lifecycle guard (--force): act ${ACT_ID} is status=${CITE_STATUS:-unknown}, in_force=${CITE_IN_FORCE:-unknown}."
fi
[ -n "$text" ] || { echo "Error: citation endpoint returned empty text — refusing to write empty snapshot; no entry or snapshot was written."; exit 1; }

# Future-effective-date watch: store expected_effective_date only when the
# served redaction is future-dated — the /changes/feed cannot see a later
# postponement of a not-yet-in-force act. Absent (null) otherwise; a past-dated
# redaction (e.g. a --force-registered repealed act) must not arm the watch or
# a repeal would be misflagged as a postponement. ISO yyyy-mm-dd strings
# compare correctly as strings.
TODAY=$(date -u +%Y-%m-%d)
EXPECTED_EFFECTIVE_DATE=""
if [ -n "$REDAKTSIOON_DATE" ] && [[ "$REDAKTSIOON_DATE" > "$TODAY" ]]; then
  EXPECTED_EFFECTIVE_DATE="$REDAKTSIOON_DATE"
fi

# Write snapshot first — on crash before index write, re-run sees an orphan
# snapshot (warning), not an orphan index entry.
normalised=$(printf '%s' "$text" | lawyer_normalise)
printf '%s\n' "$normalised" > "${LAWS_DIR}/${SLUG}.txt" \
  || { echo "Error: could not write snapshot ${LAWS_DIR}/${SLUG}.txt — no registry entry written."; exit 1; }

NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
ACT_ID_SOURCE=$(lawyer_feed_source_id)
entry=$(jq -n \
  --argjson act "$ACT_ID" \
  --arg actsrc "$ACT_ID_SOURCE" \
  --arg rt "$RT_ID" \
  --arg red "$REDAKTSIOON_ID" \
  --arg title "$ACT_TITLE" \
  --arg atype "$ACT_TYPE" \
  --arg cit "$CITATION" \
  --arg para "$PARAGRAPH" \
  --arg para_q "$PARAGRAPH_Q" \
  --arg sec "$SECTION" \
  --arg sec_q "$SECTION_Q" \
  --arg pt "$POINT" \
  --arg pt_q "$POINT_Q" \
  --arg rturl "$REDAKTSIOON_URL" \
  --arg now "$NOW" \
  --arg lifecycle "$CITE_LIFECYCLE" \
  --arg by "${REGISTERED_BY:-lawyer}" \
  --arg purp "$PURPOSE" \
  --arg status "$CITE_STATUS" \
  --arg reddate "$REDAKTSIOON_DATE" \
  --arg nextred "$NEXT_REDAKTSIOON_DATE" \
  --arg expeff "$EXPECTED_EFFECTIVE_DATE" \
  '{
    act_id: $act,
    act_id_source: $actsrc,
    rt_id: $rt,
    redaktsioon_id: (if $red == "" then null else $red end),
    redaktsioon_date: (if $reddate == "" then null else $reddate end),
    next_redaktsioon_date: (if $nextred == "" then null else $nextred end),
    status: (if $status == "" then null else $status end),
    expected_effective_date: (if $expeff == "" then null else $expeff end),
    act_title: $title,
    act_type: $atype,
    citation: $cit,
    citation_parts: {
      paragraph: $para,
      paragraph_qualifier: $para_q,
      section: $sec,
      section_qualifier: $sec_q,
      point: $pt,
      point_qualifier: $pt_q
    },
    rt_url: $rturl,
    registered_at: $now,
    verified_at: (if $lifecycle == "verified-valid" then $now else null end),
    registered_by: $by,
    purpose: $purp,
    needs_review: false,
    change_detected_at: null,
    change: null,
    gh_issue_url: null
  }')

jq --arg slug "$SLUG" --argjson e "$entry" '.entries[$slug] = $e' \
  "$REGISTRY" > "${REGISTRY}.tmp"
mv "${REGISTRY}.tmp" "$REGISTRY"

echo "Registered: $SLUG (act_id=$ACT_ID, rt_id=$RT_ID, $ACT_TITLE)"
echo "Lisa marker koodi: // LAW: $SLUG"
exit 0
