#!/usr/bin/env bash
# /lawyer fix-plan input collector. Args: <tmpdir>
# For every flagged-and-unacked slug (needs_review=true AND gh_issue_url=null),
# re-fetches the current paragraph text and writes <tmpdir>/<slug>.json with
# old_text + new_text + lifecycle status + feed change + datalake impact, plus
# fetch_error (the refusal reason when the citation cannot be resolved to a URL,
# the classified failure reason when the citation fetch itself fails, else null;
# new_text is then empty because nothing valid was fetched). Also
# writes <tmpdir>/markers.tsv (slug → file:line) via the marker scan. The Lawyer
# agent reads these to write the fix plan.
set -uo pipefail
source "$(dirname "$0")/lawyer-common.sh"

lawyer_validate_source || exit 1

TMP="${1:-}"
[ -n "$TMP" ] || { echo "Usage: lawyer-fixplan-collect.sh <tmpdir>"; exit 1; }

FLAGGED_SLUGS=$(jq -r '.entries | to_entries[] | select(.value.needs_review == true and .value.gh_issue_url == null) | .key' "$REGISTRY")

while IFS= read -r slug; do
  [ -z "$slug" ] && continue
  resp="" fetch_error=""
  if lawyer_slug_cite_url "$slug"; then
    lawyer_fetch_citation
    if [ "$CITE_LIFECYCLE" = unknown ]; then
      fetch_error="$CITE_FAILURE"
      echo "WARNING: $fetch_error — new text not fetched." >&2
    else
      resp="$CITE_BODY"
    fi
  else
    fetch_error="$SLUG_CITE_ERROR"
    echo "WARNING: $fetch_error — new text not fetched." >&2
  fi
  new_text=$(echo "$resp" | jq -r '.text // ""')
  old_text=$(cat "${LAWS_DIR}/${slug}.txt" 2>/dev/null || echo "")

  # Lifecycle signals — when the change is a repeal/supersession there is no "new
  # text to adopt"; the fix is to remove or replace the dependency.
  cite_status=$(echo "$resp" | jq -r '.status // empty')
  cite_in_force=$(echo "$resp" | jq -r 'if has("in_force") and .in_force != null then (.in_force|tostring) else "" end')

  # Augment with the datalake's/MCP's impact analysis only when the event's
  # originating feed source is recorded and matches the active source.
  change_id=$(jq -r --arg s "$slug" '.entries[$s].change.feed_event_id // empty' "$REGISTRY")
  change_source=$(jq -r --arg s "$slug" '.entries[$s].change.feed_source // empty' "$REGISTRY")
  active_source=$(lawyer_feed_source_id)
  impact="{}"
  impact_error=""
  if [ -n "$change_id" ]; then
    if [ -z "$change_source" ]; then
      impact="null"
      impact_error="feed event origin unknown (legacy event without feed_source) — impact analysis skipped"
      echo "WARNING: $slug: $impact_error" >&2
    elif [ "$change_source" != "$active_source" ]; then
      impact="null"
      impact_error="feed event origin mismatch (event from ${change_source}, active source is ${active_source}) — impact analysis skipped"
      echo "WARNING: $slug: $impact_error" >&2
    elif lawyer_is_mcp_source; then
      impact_err_file=$(mktemp)
      impact_rc=0
      impact=$(lawyer_mcp impact "change_id=${change_id}" 2>"$impact_err_file") || impact_rc=$?
      impact_err=$(tr '\n' ' ' < "$impact_err_file" | sed 's/[[:space:]]\+/ /g; s/^ //; s/ $//')
      rm -f "$impact_err_file"
      if [ "$impact_rc" -ne 0 ]; then
        impact="null"
        impact_error="${impact_err:-MCP impact failed (exit $impact_rc)}"
        echo "WARNING: $slug: MCP impact unavailable for change_id=${change_id} ($impact_error) — impact analysis omitted." >&2
      elif ! printf '%s' "$impact" | jq empty 2>/dev/null; then
        impact="null"
        impact_error="invalid MCP impact JSON"
        echo "WARNING: $slug: MCP impact returned invalid JSON for change_id=${change_id} — impact analysis omitted." >&2
      elif [ "$(printf '%s' "$impact" | jq -r '.status // empty')" = "unknown" ]; then
        impact_error="MCP impact status unknown"
        echo "WARNING: $slug: MCP impact status unknown for change_id=${change_id} — impact analysis incomplete." >&2
      fi
    else
      impact=$(lawyer_dl_curl --max-time 30 -s \
        "$DATALAKE_URL/api/v1/changes/${change_id}/impact" 2>/dev/null || echo "{}")
      echo "$impact" | jq empty 2>/dev/null || impact="{}"
    fi
  fi

  jq -n --arg slug "$slug" --arg old "$old_text" --arg new "$new_text" \
    --arg status "$cite_status" --arg inforce "$cite_in_force" --arg err "$fetch_error" \
    --arg impact_err "$impact_error" \
    --argjson change "$(jq -c --arg s "$slug" '.entries[$s].change' "$REGISTRY")" \
    --argjson impact "$impact" \
    '{slug:$slug, old_text:$old, new_text:$new,
      status:(if $status == "" then null else $status end),
      in_force:(if $inforce == "" then null else ($inforce == "true") end),
      change:$change, impact:$impact,
      impact_error:(if $impact_err == "" then null else $impact_err end),
      fetch_error:(if $err == "" then null else $err end)}' \
    > "$TMP/${slug}.json"
done <<< "$FLAGGED_SLUGS"

if ! bash "$(dirname "$0")/lawyer-marker-scan.sh" > "$TMP/markers.tsv"; then
  rm -f "$TMP/markers.tsv"
  echo "lawyer-fixplan-collect.sh: marker scan failed" >&2
  exit 1
fi
