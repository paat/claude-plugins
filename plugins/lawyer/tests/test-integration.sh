#!/usr/bin/env bash
set -u

# Real-network integration smoke test. Skipped automatically when invoked from
# the default offline test suite (LAWYER_SKIP_INTEGRATION=1) so offline runs
# stay hermetic even when with-datalake or EST_DATALAKE_API_KEY is present.
# When invoked directly, uses explicit EST_DATALAKE_API_KEY, automatic
# with-datalake on PATH for the exact hosted default, or keyless reads for a
# custom DATALAKE_URL; skips cleanly for the hosted default if neither key nor
# with-datalake is available.

if [ "${LAWYER_SKIP_INTEGRATION:-0}" = "1" ]; then
  echo "SKIP: test-integration (offline test suite)"
  exit 0
fi

# shellcheck source=../scripts/lawyer-common.sh
source "$(dirname "$0")/../scripts/lawyer-common.sh"

lawyer_validate_source || exit 2
fail() { echo "FAIL: $1"; exit 1; }

if lawyer_is_mcp_source; then
  TOKEN_FILE="${LAWYER_ARIKRATT_TOKEN_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/paat-lawyer/arikratt-oauth.json}"
  if [ ! -f "$TOKEN_FILE" ]; then
    echo "SKIP: test-integration (LAWYER_SOURCE=arikratt; run: python3 plugins/lawyer/scripts/lawyer-mcp.py --login)"
    exit 0
  fi

  # 1. MCP preflight (--self-test probes live legal_evidence search)
  resp=$(lawyer_mcp --self-test) || fail "MCP --self-test failed"
  echo "$resp" | jq -e '.ok == true' >/dev/null || fail "MCP --self-test missing .ok=true"

  # 2. Search
  resp=$(lawyer_mcp search "query=isikuandmete kaitse" limit=1) || fail "MCP search failed"
  echo "$resp" | jq -e '.items | type == "array"' >/dev/null || fail "MCP search missing .items"
  echo "$resp" | jq -e '.items[0].id | type == "number"' >/dev/null || fail "MCP search .items[0].id not integer"
  echo "$resp" | jq -e '.items[0].rt_id | type == "string"' >/dev/null || fail "MCP search .items[0].rt_id not string"
  ACT_ID=$(echo "$resp" | jq -r '.items[0].id')

  # 3. Act metadata
  resp=$(lawyer_mcp act "act_id=${ACT_ID}") || fail "MCP act act_id=$ACT_ID failed"
  echo "$resp" | jq -e '.act.id | type == "number"' >/dev/null || fail "MCP act .act.id not integer"
  echo "$resp" | jq -e '.act.rt_id | type == "string"' >/dev/null || fail "MCP act .act.rt_id not string"

  # 4. Citation (exit 0 with .text, or exit 4 not_found if act has no paragraph 1)
  rc=0
  resp=$(lawyer_mcp citation "act_id=${ACT_ID}" paragraph=1) || rc=$?
  case "$rc" in
    0) echo "$resp" | jq -e '.text | type == "string"' >/dev/null || fail "MCP citation .text not string" ;;
    4) ;;
    *) fail "MCP citation act_id=${ACT_ID} paragraph=1 unexpected exit $rc" ;;
  esac

  # 5. Changes feed
  resp=$(lawyer_mcp changes "since=$(python3 -c 'from datetime import datetime, timedelta, timezone; print((datetime.now(timezone.utc) - timedelta(days=7)).strftime("%Y-%m-%dT%H:%M:%SZ"))')" limit=3) || fail "MCP changes failed"
  echo "$resp" | jq -e '.items | type == "array"' >/dev/null || fail "MCP changes missing .items"
  echo "$resp" | jq -e '.total | type == "number"' >/dev/null || fail "MCP changes missing .total"
  if [ "$(echo "$resp" | jq '.items | length')" -gt 0 ]; then
    for field in id change_type act_title rt_id detected_at domains; do
      echo "$resp" | jq -e ".items[0] | has(\"$field\")" >/dev/null || fail "MCP changes event missing .$field"
    done
    echo "$resp" | jq -e '.items[0].domains | type == "array"' >/dev/null || fail "MCP changes .domains not array"
  fi

  # 6. EU locator (eu_search + eu_citation, metadata/locator-only)
  resp=$(lawyer_mcp eu_search query=GDPR limit=1) || fail "MCP eu_search failed"
  echo "$resp" | jq -e '.items | type == "array"' >/dev/null || fail "MCP eu_search missing .items"
  rc=0
  resp=$(lawyer_mcp eu_citation celex=32016R0679 article=6 language=EN) || rc=$?
  case "$rc" in
    0)
      echo "$resp" | jq -e '(.status == "unverified" or .status == "withheld") and (.text == null or .text == "")' >/dev/null \
        || fail "MCP eu_citation missing unverified/withheld invariant"
      ;;
    4) ;;
    *) fail "MCP eu_citation unexpected exit $rc" ;;
  esac

  echo "PASS: test-integration (arikratt MCP)"
  exit 0
fi

auth_mode=$(lawyer_dl_auth_mode)
if [ "$auth_mode" = "none" ] && _lawyer_dl_is_hosted_default_base; then
  echo "SKIP: test-integration (set EST_DATALAKE_API_KEY or install with-datalake on PATH to enable)"
  exit 0
fi

# 1. Health
code=$(curl -q --max-time 10 -s -o /dev/null -w "%{http_code}" "$DATALAKE_URL/api/v1/health/ready")
[ "$code" = "200" ] || fail "health not 200 (got $code)"

# 2. /changes/feed response has .items (not .events) and expected field names
resp=$(lawyer_dl_curl --max-time 30 -s "$DATALAKE_URL/api/v1/changes/feed?limit=3")
echo "$resp" | jq -e '.items | type == "array"' >/dev/null || fail "feed response missing .items array"
echo "$resp" | jq -e '.total | type == "number"' >/dev/null || fail "feed response missing .total"
if [ "$(echo "$resp" | jq '.items | length')" -gt 0 ]; then
  for field in id change_type act_title rt_id detected_at domains; do
    echo "$resp" | jq -e ".items[0] | has(\"$field\")" >/dev/null || fail "feed event missing .$field"
  done
  echo "$resp" | jq -e '.items[0].domains | type == "array"' >/dev/null || fail ".domains not an array"
fi

# 3. /laws/search returns ActSummary with .id (integer) and .rt_id (string)
resp=$(lawyer_dl_curl --max-time 30 -s "$DATALAKE_URL/api/v1/laws/search?q=isikuandmete+kaitse&limit=1")
echo "$resp" | jq -e '.items | type == "array"' >/dev/null || fail "/laws/search missing .items"
echo "$resp" | jq -e '.items[0].id | type == "number"' >/dev/null || fail "/laws/search .items[0].id not integer"
echo "$resp" | jq -e '.items[0].rt_id | type == "string"' >/dev/null || fail "/laws/search .items[0].rt_id not string"
ACT_ID=$(echo "$resp" | jq -r '.items[0].id')

# 4. /laws/{act_id}/graph — canonical rt_id + title resolver
resp=$(lawyer_dl_curl --max-time 30 -s -w '\n%{http_code}' "$DATALAKE_URL/api/v1/laws/${ACT_ID}/graph")
code=$(printf '%s' "$resp" | tail -n1)
body=$(printf '%s' "$resp" | sed '$d')
[ "$code" = "200" ] || fail "/laws/$ACT_ID/graph HTTP $code"
echo "$body" | jq -e '.act.id | type == "number"' >/dev/null || fail "graph .act.id not integer"
echo "$body" | jq -e '.act.rt_id | type == "string"' >/dev/null || fail "graph .act.rt_id not string"

# 5. /laws/{act_id}/citation — integer act_id, paragraph as query param
resp=$(lawyer_dl_curl --max-time 30 -s -w '\n%{http_code}' "$DATALAKE_URL/api/v1/laws/${ACT_ID}/citation?paragraph=1")
code=$(printf '%s' "$resp" | tail -n1)
body=$(printf '%s' "$resp" | sed '$d')
# Some acts don't have paragraph 1 — accept 200 or 404 as "endpoint works",
# anything else (500, 422 on path type, HTML) is a schema drift.
case "$code" in
  200) echo "$body" | jq -e '.text | type == "string"' >/dev/null || fail "citation .text not string" ;;
  404) ;;  # valid: "Citation not found" / "Act not found"
  *) fail "/laws/${ACT_ID}/citation unexpected HTTP $code" ;;
esac

# 6. /compliance/checklist requires business_type (sanity-check 422 on missing field)
resp=$(lawyer_dl_curl --max-time 30 -s -w '\n%{http_code}' -X POST -H "Content-Type: application/json" \
  -d '{}' "$DATALAKE_URL/api/v1/compliance/checklist")
code=$(printf '%s' "$resp" | tail -n1)
[ "$code" = "422" ] || fail "compliance/checklist with empty body should 422, got $code"

echo "PASS: test-integration (real datalake)"
