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

work_dir=$(mktemp -d) || { echo "lawyer-fixplan-collect.sh: failed to create temp dir" >&2; exit 1; }
trap 'rm -rf "$work_dir"' EXIT
empty_file="$work_dir/empty"
: > "$empty_file"
resp_file="$work_dir/resp.json"
impact_file="$work_dir/impact.json"
impact_err_file="$work_dir/impact.err"

if ! FLAGGED_SLUGS=$(jq -r '.entries | to_entries[] | select(.value.needs_review == true and .value.gh_issue_url == null) | .key' "$REGISTRY"); then
  echo "lawyer-fixplan-collect.sh: failed to read registry" >&2
  exit 1
fi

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
  if [ -n "$resp" ]; then
    printf '%s' "$resp" > "$resp_file"
  else
    printf '{}' > "$resp_file"
  fi
  old_file="${LAWS_DIR}/${slug}.txt"
  [ -f "$old_file" ] || old_file="$empty_file"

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
      impact_rc=0
      impact=$(lawyer_mcp impact "change_id=${change_id}" 2>"$impact_err_file") || impact_rc=$?
      impact_err=$(tr '\n' ' ' < "$impact_err_file" | sed 's/[[:space:]]\+/ /g; s/^ //; s/ $//')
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
      printf '%s' "$impact" | jq empty 2>/dev/null || impact="{}"
    fi
  fi
  printf '%s' "$impact" > "$impact_file"

  out_tmp=$(mktemp "$TMP/.artifact.XXXXXX") || {
    echo "lawyer-fixplan-collect.sh: failed to create temp artifact for $slug" >&2
    exit 1
  }
  if ! jq -n \
    --arg slug "$slug" \
    --rawfile old "$old_file" \
    --slurpfile resp "$resp_file" \
    --slurpfile reg "$REGISTRY" \
    --slurpfile impact "$impact_file" \
    --arg err "$fetch_error" \
    --arg impact_err "$impact_error" \
    '($resp[0] // {}) as $r | {
      slug: $slug,
      old_text: $old,
      new_text: ($r.text // ""),
      status: (if ($r.status // "") == "" then null else $r.status end),
      in_force: (if ($r | has("in_force")) and $r.in_force != null then (($r.in_force | tostring) == "true") else null end),
      change: $reg[0].entries[$slug].change,
      impact: $impact[0],
      impact_error: (if $impact_err == "" then null else $impact_err end),
      fetch_error: (if $err == "" then null else $err end)
    }' > "$out_tmp" || ! mv -f "$out_tmp" "$TMP/${slug}.json"; then
    rm -f "$out_tmp"
    echo "lawyer-fixplan-collect.sh: failed to write artifact for $slug" >&2
    exit 1
  fi
done <<< "$FLAGGED_SLUGS"

markers_tmp=$(mktemp "$TMP/.markers.XXXXXX") || {
  echo "lawyer-fixplan-collect.sh: marker scan failed" >&2
  exit 1
}
if ! bash "$(dirname "$0")/lawyer-marker-scan.sh" > "$markers_tmp" || ! mv -f "$markers_tmp" "$TMP/markers.tsv"; then
  rm -f "$markers_tmp"
  echo "lawyer-fixplan-collect.sh: marker scan failed" >&2
  exit 1
fi
