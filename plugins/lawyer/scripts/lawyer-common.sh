#!/usr/bin/env bash
# Shared helpers for the /lawyer subcommand scripts. Source this; do not execute.
#
# Every /lawyer script that talks to the datalake sources this file for:
#   - the DATALAKE_URL default (defined ONCE here, not scattered per call site),
#   - the superscript-aware citation-URL builder (was inlined 5x in lawyer.md),
#   - citation parsing, NFC normalisation, registry init, and the per-slug ack.

LAWYER_DEFAULT_DATALAKE_URL="https://datalake.r-53.com"
: "${DATALAKE_URL:=$LAWYER_DEFAULT_DATALAKE_URL}"
: "${LAWYER_SOURCE:=datalake}"
: "${RT_PUBLIC_API:=https://www.riigiteataja.ee/public-api/api/v1}"
REGISTRY=".startup/law-registry.json"
LAWS_DIR=".startup/laws"
LAWYER_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAWYER_COMMON_SH="$LAWYER_SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"
LAWYER_MCP_CLIENT="$LAWYER_SCRIPT_DIR/lawyer-mcp.py"

lawyer_validate_source() {
  case "${LAWYER_SOURCE:-datalake}" in
    datalake|arikratt) return 0 ;;
    *)
      echo "lawyer: unsupported LAWYER_SOURCE='${LAWYER_SOURCE}' (expected 'datalake' or 'arikratt')" >&2
      return 2
      ;;
  esac
}

lawyer_is_mcp_source() {
  [ "${LAWYER_SOURCE:-datalake}" = "arikratt" ]
}

# Canonical identity of the active feed/catalog source (for cursor & event origin tracking).
# Strips userinfo, query, and fragment from custom DATALAKE_URL so private URL
# components are never persisted into the registry.
lawyer_feed_source_id() {
  if lawyer_is_mcp_source; then
    printf 'arikratt'
  else
    python3 -c '
import sys, urllib.parse
raw = sys.argv[1].strip()
u = urllib.parse.urlsplit(raw)
scheme = (u.scheme or "").lower()
host = (u.hostname or "").lower()
if scheme and host:
    try:
        port = u.port
    except ValueError:
        port = None
    netloc = f"[{host}]" if ":" in host else host
    if port is not None:
        netloc = f"{netloc}:{port}"
    path = (u.path or "").rstrip("/")
    print(f"datalake:{scheme}://{netloc}{path}", end="")
else:
    s = raw.split("#", 1)[0].split("?", 1)[0].rstrip("/")
    if "://" in s:
        p, rest = s.split("://", 1)
        head, sep, tail = rest.partition("/")
        if "@" in head:
            head = head.rsplit("@", 1)[1]
        s = f"{p}://{head}{sep}{tail}".rstrip("/")
    print(f"datalake:{s}", end="")
' "${DATALAKE_URL:-}"
  fi
}

# In MCP mode, resolve the active catalog's numeric act_id from the registry
# entry's canonical rt_id (or specific redaction_id when tracking a future
# effective date). Sets RESOLVED_ACT_ID and RESOLVED_ACT_BODY on success, or
# CITE_FAILURE on failure.
lawyer_mcp_resolve_act_id() {
  local rt_id="${1:-}" red_id="${2:-}" query_id act_body act_err_file act_err act_rc=0
  RESOLVED_ACT_ID=""
  RESOLVED_ACT_RT_ID=""
  RESOLVED_ACT_BODY=""
  if [ -z "$rt_id" ]; then
    CITE_FAILURE="registry entry missing rt_id for MCP act verification"
    return 1
  fi
  query_id="${red_id:-$rt_id}"
  act_err_file=$(mktemp)
  act_body=$(lawyer_mcp act "rt_id=${query_id}" 2>"$act_err_file") || act_rc=$?
  act_err=$(tr '\n' ' ' < "$act_err_file" | sed 's/[[:space:]]\+/ /g; s/^ //; s/ $//')
  rm -f "$act_err_file"
  if [ "$act_rc" -ne 0 ]; then
    CITE_FAILURE="${act_err:-MCP act lookup failed for rt_id=${query_id} (exit $act_rc)}"
    return 1
  fi
  IFS='|' read -r RESOLVED_ACT_ID RESOLVED_ACT_RT_ID <<< "$(printf '%s' "$act_body" | jq -r --arg rt "$rt_id" --arg red "$red_id" '
    if (.act | type) == "object"
       and (.act.id | type) == "number" and (.act.id == (.act.id | floor)) and .act.id >= 1
       and (.act.rt_id | type) == "string" and (.act.rt_id | test("^[^\\s|]+$"))
       and (.act.rt_id == $rt or ((.act.redaction_id | type) == "string" and .act.redaction_id == $rt))
       and ($red == "" or ((.act.redaction_id | type) == "string" and .act.redaction_id == $red))
    then (.act.id | tostring) + "|" + .act.rt_id
    else "|"
    end
  ' 2>/dev/null || echo "|")"
  if [ -z "$RESOLVED_ACT_ID" ] || [ -z "$RESOLVED_ACT_RT_ID" ]; then
    RESOLVED_ACT_ID=""
    RESOLVED_ACT_RT_ID=""
    if [ -n "$red_id" ]; then
      CITE_FAILURE="MCP act lookup returned mismatched or invalid act identity for rt_id=${rt_id} redaction_id=${red_id}"
    else
      CITE_FAILURE="MCP act lookup returned mismatched or invalid act identity for rt_id=${rt_id}"
    fi
    return 1
  fi
  RESOLVED_ACT_BODY="$act_body"
  return 0
}

# In datalake mode, verify that numeric act_id in the active datalake catalog
# actually corresponds to expected_rt_id (directly via /laws/{act_id}/graph or
# as a legacy redaction alias via /laws/{act_id}/redactions). Sets
# RESOLVED_ACT_ID and RESOLVED_ACT_RT_ID on success, or CITE_FAILURE on failure.
lawyer_dl_verify_act_id() {
  local act_id="${1:-}" expected_rt_id="${2:-}"
  local graph_resp graph_code graph_body graph_state graph_rt_id
  local red_resp red_code red_body red_matched
  RESOLVED_ACT_ID=""
  RESOLVED_ACT_RT_ID=""
  if ! [[ "$act_id" =~ ^[1-9][0-9]*$ ]]; then
    CITE_FAILURE="registry entry has invalid act_id (${act_id:-missing}) for datalake act verification"
    return 1
  fi
  if [ -z "$expected_rt_id" ]; then
    CITE_FAILURE="registry entry missing rt_id for datalake act verification"
    return 1
  fi
  graph_resp=$(lawyer_dl_curl --max-time 30 -s -w '\n%{http_code}' \
    "$DATALAKE_URL/api/v1/laws/${act_id}/graph") || {
    CITE_FAILURE="datalake /laws/${act_id}/graph verification failed (transport failure)"
    return 1
  }
  graph_code=$(printf '%s' "$graph_resp" | tail -n1)
  graph_body=$(printf '%s' "$graph_resp" | sed '$d')
  if ! [[ "$graph_code" =~ ^2[0-9][0-9]$ ]]; then
    CITE_FAILURE="datalake /laws/${act_id}/graph verification failed (HTTP ${graph_code:-unknown})"
    return 1
  fi
  IFS='|' read -r graph_state graph_rt_id <<< "$(printf '%s' "$graph_body" | jq -r \
    --argjson act "$act_id" --arg rt "$expected_rt_id" '
    if (.act | type) != "object" then "invalid|"
    elif (.act.id != null) and (((.act.id | type) != "number") or (.act.id != $act)) then "id_mismatch|"
    elif (.act.rt_id | type) != "string" or ((.act.rt_id | test("^[^\\s|]+$")) | not) then "invalid|"
    elif .act.rt_id == $rt
      or ((.act.global_id | type) == "string" and .act.global_id == $rt)
      or ((.act.redaction_id | type) == "string" and .act.redaction_id == $rt)
    then "match|" + .act.rt_id
    else "mismatch|" + .act.rt_id
    end
  ' 2>/dev/null || echo "invalid|")"
  case "$graph_state" in
    match)
      RESOLVED_ACT_ID="$act_id"
      RESOLVED_ACT_RT_ID="$graph_rt_id"
      return 0
      ;;
    id_mismatch)
      CITE_FAILURE="datalake /laws/${act_id}/graph returned mismatched .act.id"
      return 1
      ;;
    invalid)
      CITE_FAILURE="datalake /laws/${act_id}/graph returned invalid act metadata"
      return 1
      ;;
    mismatch)
      # Legacy redaction alias fallback: check /laws/{act_id}/redactions for a
      # redaction binding expected_rt_id to this act_id and graph_rt_id.
      red_resp=$(lawyer_dl_curl --max-time 30 -s -w '\n%{http_code}' \
        "$DATALAKE_URL/api/v1/laws/${act_id}/redactions") || red_resp=""
      if [ -n "$red_resp" ]; then
        red_code=$(printf '%s' "$red_resp" | tail -n1)
        red_body=$(printf '%s' "$red_resp" | sed '$d')
        if [[ "$red_code" =~ ^2[0-9][0-9]$ ]]; then
          red_matched=$(printf '%s' "$red_body" | jq -r \
            --argjson act "$act_id" --arg expected "$expected_rt_id" --arg graph_rt "$graph_rt_id" '
            if (.redactions | type) != "array" then "no"
            elif ([ .redactions[]
              | select(type == "object")
              | select(.act_id == null or ((.act_id | type) == "number" and .act_id == $act))
              | select(
                  ((.rt_id | type) == "string" and .rt_id == $expected)
                  or ((.global_id | type) == "string" and .global_id == $expected)
                  or ((.redaction_id | type) == "string" and .redaction_id == $expected)
                )
              | select(
                  ((.global_id | type) == "string" and .global_id == $graph_rt)
                  or ((.rt_id | type) == "string" and .rt_id == $graph_rt)
                  or ((.global_id == null or .global_id == "") and (.act_id | type) == "number" and .act_id == $act)
                )
            ] | length) > 0 then "yes"
            else "no"
            end
          ' 2>/dev/null || echo "no")
          if [ "$red_matched" = "yes" ]; then
            RESOLVED_ACT_ID="$act_id"
            RESOLVED_ACT_RT_ID="$graph_rt_id"
            return 0
          fi
        fi
      fi
      CITE_FAILURE="datalake act_id=${act_id} identity mismatch (expected rt_id=${expected_rt_id}, catalog has rt_id=${graph_rt_id})"
      return 1
      ;;
  esac
  CITE_FAILURE="datalake /laws/${act_id}/graph verification failed"
  return 1
}

# True only when DATALAKE_URL is the exact hosted default (no custom hosts,
# lookalikes, trailing slashes, ports, or scheme changes).
_lawyer_dl_is_hosted_default_base() {
  [ "${DATALAKE_URL:-}" = "$LAWYER_DEFAULT_DATALAKE_URL" ]
}

# True only when a single request URL targets the exact hosted default origin.
_lawyer_dl_url_is_hosted_default() {
  local url="${1:-}"
  case "$url" in
    "$LAWYER_DEFAULT_DATALAKE_URL"|"$LAWYER_DEFAULT_DATALAKE_URL"/*)
      case "$url" in
        *$'\n'*|*$'\r'*|*$'\t'*|*' '*|*'\\'*) return 1 ;;
      esac
      return 0
      ;;
    *) return 1 ;;
  esac
}

# Positive allowlist for curl calls that may auto-invoke with-datalake: only
# the flags used by /lawyer scripts and manual examples, plus exactly one URL
# targeting the exact hosted default. Rejects redirects, config files, proxies,
# multi-URLs, and unknown flags.
_lawyer_dl_args_allow_helper() {
  local expect_val=0 url=""
  while [ "$#" -gt 0 ]; do
    if [ "$expect_val" -eq 1 ]; then
      expect_val=0
      shift
      continue
    fi
    case "$1" in
      -s|--silent|-S|--show-error|-f|--fail|-sS|-G|--get) ;;
      --max-time|--connect-timeout|-o|--output|-w|--write-out|-X|--request|\
      -H|--header|-d|--data|--data-raw|--data-binary|--data-urlencode|--json)
        expect_val=1 ;;
      -*) return 1 ;;
      *) [ -z "$url" ] && url="$1" || return 1 ;;
    esac
    shift
  done
  [ "$expect_val" -eq 0 ] && _lawyer_dl_url_is_hosted_default "$url"
}

# Auth mode for the current DATALAKE_URL: "env", "helper", or "none".
lawyer_dl_auth_mode() {
  if [ -n "${EST_DATALAKE_API_KEY:-}" ]; then
    echo "env"
  elif [ "${LAWYER_DATALAKE_HELPER_ACTIVE:-0}" != "1" ] \
    && _lawyer_dl_is_hosted_default_base \
    && command -v with-datalake >/dev/null 2>&1; then
    echo "helper"
  else
    echo "none"
  fi
}

# Execute curl directly without invoking with-datalake (prevents recursion).
# Always passes -q first to disable .curlrc; sends X-API-Key over an anonymous
# pipe on FD 3, never in process arguments or colliding with stdin.
_lawyer_dl_curl_exec() {
  if [ -n "${EST_DATALAKE_API_KEY:-}" ]; then
    case "$EST_DATALAKE_API_KEY" in
      *$'\n'*|*$'\r'*)
        echo "lawyer: invalid EST_DATALAKE_API_KEY (contains newline)" >&2
        return 1
        ;;
    esac
    curl -q --header @/dev/fd/3 "$@" 3< <(printf 'X-API-Key: %s\n' "$EST_DATALAKE_API_KEY")
  else
    curl -q "$@"
  fi
}

# Invoke the Ärikratt MCP client directly: lawyer_mcp ACTION [key=value ...] | --self-test
# Emits native JSON on stdout and exits non-zero on errors (no HTTP emulation).
lawyer_mcp() {
  lawyer_validate_source || return 2
  if ! lawyer_is_mcp_source; then
    echo "lawyer: lawyer_mcp requires LAWYER_SOURCE=arikratt" >&2
    return 2
  fi
  if [ ! -f "$LAWYER_MCP_CLIENT" ]; then
    echo "lawyer: missing MCP client at $LAWYER_MCP_CLIENT" >&2
    return 1
  fi
  python3 "$LAWYER_MCP_CLIENT" "$@"
}

# Fetch from the datalake. Uses explicit EST_DATALAKE_API_KEY when set, else
# auto-invokes optional with-datalake on PATH for the exact hosted default only.
# Refuses to run when LAWYER_SOURCE=arikratt (use lawyer_mcp directly).
lawyer_dl_curl() {
  lawyer_validate_source || return 2
  if lawyer_is_mcp_source; then
    echo "lawyer: lawyer_dl_curl cannot be used when LAWYER_SOURCE=arikratt; use lawyer_mcp" >&2
    return 2
  fi
  if [ -z "${EST_DATALAKE_API_KEY:-}" ] \
    && [ "${LAWYER_DATALAKE_HELPER_ACTIVE:-0}" != "1" ] \
    && _lawyer_dl_is_hosted_default_base \
    && _lawyer_dl_args_allow_helper "$@" \
    && command -v with-datalake >/dev/null 2>&1; then
    LAWYER_DATALAKE_HELPER_ACTIVE=1 with-datalake "${BASH:-bash}" -c '
      set -uo pipefail
      source "$1"
      shift
      _lawyer_dl_curl_exec "$@"
    ' _ "$LAWYER_COMMON_SH" "$@"
  else
    _lawyer_dl_curl_exec "$@"
  fi
}

# Ensure the registry file exists (schema v2). Missing file is fine — created here.
lawyer_registry_init() {
  mkdir -p "${REGISTRY%/*}"
  [ -f "$REGISTRY" ] || echo '{"version":2,"last_feed_check_at":null,"entries":{}}' > "$REGISTRY"
}

# Build a /citation URL. Args: act para para_q sec sec_q pt pt_q
# Qualifiers carry superscript digits (e.g. "1" for the ¹ in "lõige 1¹"); they are
# re-attached as unicode superscripts and URL-encoded — passing the bare digit
# fetches the wrong clause with a 200 OK.
lawyer_cite_url() {
  python3 -c '
import sys, urllib.parse
base, act, para, pq, sec, sq, pt, kq = sys.argv[1:9]
SUP = {"0":"⁰","1":"¹","2":"²","3":"³","4":"⁴","5":"⁵","6":"⁶","7":"⁷","8":"⁸","9":"⁹"}
def enc(v, q): return urllib.parse.quote(v + "".join(SUP[c] for c in q))
parts = ["paragraph=" + enc(para, pq)]
if sec: parts.append("section=" + enc(sec, sq))
if pt:  parts.append("point="   + enc(pt,  kq))
print(f"{base}/api/v1/laws/{act}/citation?" + "&".join(parts))
' "$DATALAKE_URL" "$@"
}

# Re-attach ASCII qualifier digits as Unicode superscripts (e.g. "1" "1" -> "1¹").
lawyer_format_coord() {
  local base="${1:-}" q="${2:-}" i ch
  local out="$base"
  [ -n "$base" ] || return 0
  for ((i = 0; i < ${#q}; i++)); do
    ch="${q:i:1}"
    case "$ch" in
      0) out+="⁰" ;; 1) out+="¹" ;; 2) out+="²" ;; 3) out+="³" ;; 4) out+="⁴" ;;
      5) out+="⁵" ;; 6) out+="⁶" ;; 7) out+="⁷" ;; 8) out+="⁸" ;; 9) out+="⁹" ;;
      *) return 1 ;;
    esac
  done
  printf '%s' "$out"
}

# Resolve citation coordinates for a registered slug into SLUG_ACT_ID,
# SLUG_PARAGRAPH, SLUG_SECTION, SLUG_POINT (preserving superscripts), plus
# SLUG_CITE_URL in datalake mode. Stored citation_parts are reconciled with the
# entry's citation via the parser: legacy v2 entries that predate the qualifier
# fields get them recovered from the citation (not persisted; recomputed per
# call). Any other mismatch, or an unparseable citation, sets SLUG_CITE_ERROR
# and returns 1.
lawyer_slug_cite_url() {
  local s="$1" act cit stored parsed i mismatch=0
  local -a st pa
  SLUG_CITE_URL="" SLUG_CITE_ERROR=""
  SLUG_ACT_ID="" SLUG_ACT_ID_SOURCE="" SLUG_RT_ID="" SLUG_REDAKTSIOON_ID="" SLUG_EXPECTED_EFFECTIVE_DATE=""
  SLUG_PARAGRAPH="" SLUG_SECTION="" SLUG_POINT=""
  act=$(jq -r --arg s "$s" '.entries[$s].act_id' "$REGISTRY")
  SLUG_ACT_ID_SOURCE=$(jq -r --arg s "$s" '.entries[$s].act_id_source // empty' "$REGISTRY")
  SLUG_RT_ID=$(jq -r --arg s "$s" '.entries[$s].rt_id // empty' "$REGISTRY")
  SLUG_REDAKTSIOON_ID=$(jq -r --arg s "$s" '.entries[$s].redaktsioon_id // empty' "$REGISTRY")
  SLUG_EXPECTED_EFFECTIVE_DATE=$(jq -r --arg s "$s" '.entries[$s].expected_effective_date // empty' "$REGISTRY")
  cit=$(jq -r --arg s "$s" '.entries[$s].citation // ""' "$REGISTRY")
  # "?" marks an absent qualifier field (legacy); bases default to "" as before.
  stored=$(jq -r --arg s "$s" '(.entries[$s].citation_parts // {}) as $c
    | [$c.paragraph // "", $c.paragraph_qualifier // "?", $c.section // "",
       $c.section_qualifier // "?", $c.point // "", $c.point_qualifier // "?"]
    | map(tostring) | join("|")' "$REGISTRY")
  parsed=$(lawyer_parse_citation "$cit")
  IFS='|' read -r 'st[0]' 'st[1]' 'st[2]' 'st[3]' 'st[4]' 'st[5]' <<< "$stored"
  IFS='|' read -r 'pa[0]' 'pa[1]' 'pa[2]' 'pa[3]' 'pa[4]' 'pa[5]' <<< "$parsed"
  for i in 0 2 4; do
    [ "${st[i+1]}" = "?" ] && st[i+1]="${pa[i+1]}"
  done
  if [ -z "${pa[0]}" ]; then
    mismatch=1
  else
    for i in 0 1 2 3 4 5; do
      [ "${st[i]}" = "${pa[i]}" ] || { mismatch=1; break; }
    done
  fi
  if [ "$mismatch" -ne 0 ]; then
    SLUG_CITE_ERROR="$s: citation_parts ($stored) do not match citation '$cit' ($parsed) — refusing to fetch a different clause; re-register the slug with its intended citation: /lawyer register $s $act \"<citation>\" \"<purpose>\""
    return 1
  fi
  SLUG_ACT_ID="$act"
  SLUG_PARAGRAPH=$(lawyer_format_coord "${st[0]}" "${st[1]}")
  SLUG_SECTION=$(lawyer_format_coord "${st[2]}" "${st[3]}")
  SLUG_POINT=$(lawyer_format_coord "${st[4]}" "${st[5]}")
  if ! lawyer_is_mcp_source; then
    SLUG_CITE_URL=$(lawyer_cite_url "$act" "${st[@]}")
  fi
}

# Parse an Estonian compound citation ("§ 10 lõige 1 punkt 3", "§ 3¹ lg 1 p 2¹",
# "VÕS § 12 lg 1 punkt 3") into six pipe-separated fields:
# paragraph|para_q|section|sec_q|point|point_q.
# Pipe (not whitespace) keeps consecutive empty qualifiers from collapsing under
# bash read. Fails closed (prints "|||||") on unsupported or malformed selectors.
lawyer_parse_citation() {
  printf '%s' "$1" | python3 -c '
import re, sys, unicodedata
SUP_TO_ASCII = str.maketrans("⁰¹²³⁴⁵⁶⁷⁸⁹", "0123456789")
SUP = r"[⁰¹²³⁴⁵⁶⁷⁸⁹]"
SELECTOR_WORD = r"(?:lg|l[oõ]i(?:g|k)[a-zõäöüšž]*|pp?|punkt[a-zõäöüšž]*|ap|alapunkt[a-zõäöüšž]*|lause[a-zõäöüšž]*)"
ACT_PREFIX = rf"(?:(?!{SELECTOR_WORD} )[A-Za-zÕÄÖÜŠŽõäöüšž]{{2,}} +)?"
SEC_KW = r"(?:lg\.?|l[oõ]i(?:get?|ke(?:s|st|sse|le|l|lt|ks|ni|na|ta|ga)?)) *"
PT_KW = r"(?:p\.?|punkt(?:i(?:s|st|sse|le|l|lt|ks|ni|na|ta|ga)?)?) *"
CITE_RE = re.compile(
    rf"{ACT_PREFIX}§ *([0-9]+)({SUP}*)"
    rf"(?: +{SEC_KW}([0-9]+)({SUP}*))?"
    rf"(?: +{PT_KW}([0-9]+)({SUP}*))?",
    re.IGNORECASE,
)
raw = unicodedata.normalize("NFC", sys.stdin.read())
t = "".join(" " if c == "\t" or unicodedata.category(c) == "Zs" else c for c in raw).strip(" ")
m = CITE_RE.fullmatch(t)
if not m:
    print("|||||")
else:
    pb, pq, sb, sq, kb, kq = (g or "" for g in m.groups())
    print("|".join([
        pb, pq.translate(SUP_TO_ASCII),
        sb, sq.translate(SUP_TO_ASCII),
        kb, kq.translate(SUP_TO_ASCII),
    ]))
'
}

# Trim + NFC-normalise stdin.
lawyer_normalise() {
  python3 -c 'import sys, unicodedata; print(unicodedata.normalize("NFC", sys.stdin.read().strip()))'
}

# Extract the "Jõustumise kp:" (effective date) header from a blob-html page and
# normalise dd.mm.yyyy to ISO (yyyy-mm-dd). blob-html is server-rendered HTML, not
# JSON — tags are stripped defensively so markup between the label and the date
# doesn't break the match. Prints nothing and exits 1 if the header is absent or
# unparseable; callers must treat that as best-effort and skip the entry.
lawyer_extract_effective_date() {
  python3 -c '
import re, sys
html = sys.stdin.read()
text = re.sub(r"<[^>]+>", " ", html)
text = text.replace("&nbsp;", " ")
m = re.search(r"J[oõ]ustumise\s+kp\.?:?\s*([0-3]?\d)\.([01]?\d)\.(\d{4})", text)
if not m:
    sys.exit(1)
d, mo, y = m.groups()
print(f"{int(y):04d}-{int(mo):02d}-{int(d):02d}")
'
}

# Extract the trailing numeric segment after /akt/ from an RT URL (e.g.
# https://www.riigiteataja.ee/akt/106032026010 -> 106032026010). Prints empty
# for an empty or unparsable URL.
lawyer_redaction_id_from_url() {
  local u="${1:-}" tail_seg id
  [ -n "$u" ] || return 0
  case "$u" in
    */akt/*)
      tail_seg="${u##*/akt/}"
      id="${tail_seg%%[!0-9]*}"
      [ -n "$id" ] && printf '%s\n' "$id"
      ;;
  esac
}

# Extract redaction id from a citation JSON payload: native MCP uses
# .redaction_id (falling back to .url only if absent); datalake parses .url.
lawyer_cite_redaction_id() {
  local payload="${1:-}" rid="" url=""
  [ -n "$payload" ] || return 0
  if lawyer_is_mcp_source; then
    rid=$(printf '%s' "$payload" | jq -r 'if .redaction_id == null then "" else (.redaction_id | tostring) end' 2>/dev/null || true)
    if [ -n "$rid" ]; then
      printf '%s\n' "$rid"
      return 0
    fi
  fi
  url=$(printf '%s' "$payload" | jq -r '.url // empty' 2>/dev/null || true)
  lawyer_redaction_id_from_url "$url"
}

# Extract redaction effective date from a citation JSON payload: native MCP
# exposes .valid_from (not .redaktsioon_date); datalake exposes .redaktsioon_date.
lawyer_cite_redaction_date() {
  local payload="${1:-}"
  [ -n "$payload" ] || return 0
  if lawyer_is_mcp_source; then
    printf '%s' "$payload" | jq -r 'if (.valid_from | type) == "string" then .valid_from else "" end' 2>/dev/null || true
  else
    printf '%s' "$payload" | jq -r '.redaktsioon_date // empty' 2>/dev/null || true
  fi
}

# Fetch and classify one citation result. Globals CITE_* are reset per call;
# only a successful request with complete lifecycle evidence can be verified.
# In MCP mode: pass explicit coordinates (act_id paragraph [section] [point])
# or call with no args after lawyer_slug_cite_url to use SLUG_* globals.
# In datalake mode: pass a citation URL or call with no args for SLUG_CITE_URL.
lawyer_fetch_citation() {
  local resp code url act_id para sec pt mcp_err_file mcp_err mcp_rc=0
  local expected_act_id="" expected_rt_id="" resolved_rt_id="" expected_red_id=""
  local cite_act_id="" cite_rt_id="" cite_red_id=""
  local active_source="" reg_feed_source="" need_verify=0
  local -a mcp_args
  CITE_BODY="" CITE_STATUS="" CITE_IN_FORCE="" CITE_RESOLVED_RT_ID=""
  CITE_LIFECYCLE=unknown CITE_FAILURE="transport failure"
  RESOLVED_ACT_ID="" RESOLVED_ACT_RT_ID="" RESOLVED_ACT_BODY=""
  if lawyer_is_mcp_source; then
    if [ "$#" -ge 2 ]; then
      act_id="$1" para="$2" sec="${3:-}" pt="${4:-}"
    elif [ "$#" -eq 0 ]; then
      expected_rt_id="${SLUG_RT_ID:-}"
      if [ -n "${SLUG_EXPECTED_EFFECTIVE_DATE:-}" ] && [ -n "${SLUG_REDAKTSIOON_ID:-}" ]; then
        expected_red_id="$SLUG_REDAKTSIOON_ID"
      fi
      if ! lawyer_mcp_resolve_act_id "$expected_rt_id" "$expected_red_id"; then
        return 0
      fi
      resolved_rt_id="${RESOLVED_ACT_RT_ID:-}"
      expected_rt_id="${resolved_rt_id:-$expected_rt_id}"
      SLUG_ACT_ID="$RESOLVED_ACT_ID"
      act_id="$RESOLVED_ACT_ID"
      para="${SLUG_PARAGRAPH:-}"
      sec="${SLUG_SECTION:-}" pt="${SLUG_POINT:-}"
    else
      CITE_FAILURE="missing citation coordinates"
      return 0
    fi
    if [ -z "$act_id" ] || [ -z "$para" ]; then
      CITE_FAILURE="missing citation coordinates"
      return 0
    fi
    mcp_args=(citation "act_id=${act_id}" "paragraph=${para}")
    [ -n "$sec" ] && mcp_args+=("section=${sec}")
    [ -n "$pt" ] && mcp_args+=("point=${pt}")
    mcp_err_file=$(mktemp)
    CITE_BODY=$(lawyer_mcp "${mcp_args[@]}" 2>"$mcp_err_file") || mcp_rc=$?
    mcp_err=$(tr '\n' ' ' < "$mcp_err_file" | sed 's/[[:space:]]\+/ /g; s/^ //; s/ $//')
    rm -f "$mcp_err_file"
    if [ "$mcp_rc" -ne 0 ]; then
      CITE_BODY=""
      CITE_FAILURE="${mcp_err:-MCP citation failed (exit $mcp_rc)}"
      return 0
    fi
  else
    if [ "$#" -eq 0 ]; then
      expected_act_id="${SLUG_ACT_ID:-}"
      expected_rt_id="${SLUG_RT_ID:-}"
      active_source=$(lawyer_feed_source_id)
      if [ "${LAWYER_VERIFY_ACT_ID:-0}" = "1" ]; then
        need_verify=1
      elif [ -n "${SLUG_ACT_ID_SOURCE:-}" ] && [ "$SLUG_ACT_ID_SOURCE" != "$active_source" ]; then
        need_verify=1
      elif [ -z "${SLUG_ACT_ID_SOURCE:-}" ]; then
        if [ -n "$expected_rt_id" ]; then
          need_verify=1
        else
          reg_feed_source=$(jq -r '.last_feed_check_source // empty' "$REGISTRY" 2>/dev/null || true)
          if [ -n "$reg_feed_source" ] && [ "$reg_feed_source" != "$active_source" ]; then
            need_verify=1
          fi
        fi
      fi
      if [ "$need_verify" -eq 1 ]; then
        if ! lawyer_dl_verify_act_id "$expected_act_id" "$expected_rt_id"; then
          return 0
        fi
        resolved_rt_id="${RESOLVED_ACT_RT_ID:-}"
      fi
    fi
    url="${1:-${SLUG_CITE_URL:-}}"
    if [ -z "$url" ]; then
      CITE_FAILURE="missing citation URL"
      return 0
    fi
    resp=$(lawyer_dl_curl --max-time 30 -s -w '\n%{http_code}' "$url") || return 0
    code=$(printf '%s' "$resp" | tail -n1)
    CITE_BODY=$(printf '%s' "$resp" | sed '$d')
    CITE_FAILURE="HTTP $code"
    [[ "$code" =~ ^2[0-9][0-9]$ ]] || return 0
  fi
  CITE_FAILURE="invalid response or missing lifecycle fields"
  CITE_LIFECYCLE=$(printf '%s' "$CITE_BODY" | jq -sr '
    if length != 1 then "unknown"
    elif (.[0] | type) != "object" then "unknown"
    else .[0] |
      if has("detail") or has("error") then "unknown"
      elif .text_withheld == true or .ambiguous == true then "unknown"
      elif (.status | type) != "string" or .status == ""
        or (.in_force | type) != "boolean" then "unknown"
      elif (.status == "unknown" or .status == "withheld" or .status == "unverified"
        or .status == "ambiguous" or .status == "unavailable" or .status == "not_found") then "unknown"
      elif .status == "valid" and .in_force == true then
        (if has("text") and .text == null then "unknown" else "verified-valid" end)
      else "verified-invalid" end
    end
  ' 2>/dev/null) || CITE_LIFECYCLE=unknown
  [ "$CITE_LIFECYCLE" != unknown ] || return 0
  if ! lawyer_is_mcp_source && [ -n "$expected_act_id" ]; then
    cite_act_id=$(printf '%s' "$CITE_BODY" | jq -r 'if (.act_id | type) == "number" then (.act_id | tostring) else "" end' 2>/dev/null || true)
    if [ -n "$cite_act_id" ] && [ "$cite_act_id" != "$expected_act_id" ]; then
      CITE_LIFECYCLE=unknown
      CITE_STATUS=""
      CITE_IN_FORCE=""
      CITE_FAILURE="citation act_id mismatch (expected ${expected_act_id}, got ${cite_act_id})"
      return 0
    fi
  fi
  if [ -n "$expected_rt_id" ]; then
    cite_rt_id=$(printf '%s' "$CITE_BODY" | jq -r 'if (.rt_id | type) == "string" then .rt_id else "" end' 2>/dev/null || true)
    if [ -n "$cite_rt_id" ] && [ "$cite_rt_id" != "$expected_rt_id" ] && { [ -z "$resolved_rt_id" ] || [ "$cite_rt_id" != "$resolved_rt_id" ]; }; then
      CITE_LIFECYCLE=unknown
      CITE_STATUS=""
      CITE_IN_FORCE=""
      CITE_FAILURE="citation rt_id mismatch (expected ${resolved_rt_id:-$expected_rt_id}, got ${cite_rt_id})"
      return 0
    fi
    if lawyer_is_mcp_source && [ -n "$expected_red_id" ]; then
      cite_red_id=$(lawyer_cite_redaction_id "$CITE_BODY")
      if [ -z "$cite_red_id" ] || [ "$cite_red_id" != "$expected_red_id" ]; then
        CITE_LIFECYCLE=unknown
        CITE_STATUS=""
        CITE_IN_FORCE=""
        CITE_FAILURE="citation redaction_id mismatch (expected ${expected_red_id}, got ${cite_red_id:-missing})"
        return 0
      fi
    fi
  fi
  CITE_STATUS=$(printf '%s' "$CITE_BODY" | jq -r '.status')
  CITE_IN_FORCE=$(printf '%s' "$CITE_BODY" | jq -r '.in_force')
  CITE_RESOLVED_RT_ID="$resolved_rt_id"
  CITE_FAILURE=""
}

# Ack one slug: re-fetch /citation, require a verified-valid redaction, then refresh the
# snapshot and clear flags. Sets globals ACK_ACT_ID / ACK_STATUS / ACK_IN_FORCE for
# the caller's message. Returns: 0 ok, 2 empty-text, 3 not-in-force,
# 4 snapshot-write-failed (registry left untouched), 5 unknown lifecycle,
# 6 citation_parts irreconcilable with the citation (SLUG_CITE_ERROR; no fetch).
lawyer_ack_one() {
  local SLUG="$1" resp text cite_url_resp red ack_red_date ack_next_red_date ack_has_next ack_act_source ack_rt_id="" NOW normalised
  local LAWYER_VERIFY_ACT_ID=1
  ACK_ACT_ID=$(jq -r --arg s "$SLUG" '.entries[$s].act_id' "$REGISTRY")
  lawyer_slug_cite_url "$SLUG" || return 6
  lawyer_fetch_citation
  ACK_ACT_ID="${SLUG_ACT_ID:-$ACK_ACT_ID}"
  ACK_STATUS="$CITE_STATUS" ACK_IN_FORCE="$CITE_IN_FORCE"
  ack_rt_id="${CITE_RESOLVED_RT_ID:-}"
  case "$CITE_LIFECYCLE" in
    unknown) return 5 ;;
    verified-invalid) return 3 ;;
  esac
  resp="$CITE_BODY"
  text=$(echo "$resp" | jq -r '.text // empty')
  cite_url_resp=$(echo "$resp" | jq -r '.url // empty')
  red=$(lawyer_cite_redaction_id "$resp")
  [ -n "$text" ] || return 2

  ack_red_date=$(lawyer_cite_redaction_date "$resp")
  ack_next_red_date=$(echo "$resp" | jq -r '.next_redaktsioon_date // empty')
  ack_has_next=$(echo "$resp" | jq -r 'has("next_redaktsioon_date")')

  # Snapshot first; only a verified write may clear registry flags.
  normalised=$(printf '%s' "$text" | lawyer_normalise)
  printf '%s\n' "$normalised" > "${LAWS_DIR}/${SLUG}.txt" || return 4

  NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  ack_act_source=$(lawyer_feed_source_id)
  jq --arg slug "$SLUG" --arg now "$NOW" --arg red "$red" --arg rturl "$cite_url_resp" \
     --arg st "$ACK_STATUS" --arg reddate "$ack_red_date" --arg nextdate "$ack_next_red_date" \
     --arg nexthas "$ack_has_next" --arg actid "$ACK_ACT_ID" --arg actsrc "$ack_act_source" \
     --arg rtid "$ack_rt_id" '
    (if ($actid | test("^[1-9][0-9]*$")) then
       .entries[$slug].act_id = ($actid | tonumber)
       | .entries[$slug].act_id_source = $actsrc
       | (if ($rtid | test("^[^\\s|]+$")) then .entries[$slug].rt_id = $rtid else . end)
     else . end)
    | .entries[$slug].needs_review = false
    | .entries[$slug].change = null
    | .entries[$slug].change_detected_at = null
    | .entries[$slug].expected_effective_date = null
    | .entries[$slug].verified_at = $now
    | .entries[$slug].redaktsioon_id = (if $red == "" then null else $red end)
    | .entries[$slug].redaktsioon_date = (if $reddate == "" then .entries[$slug].redaktsioon_date else $reddate end)
    | .entries[$slug].next_redaktsioon_date = (if $nexthas != "true" then .entries[$slug].next_redaktsioon_date elif $nextdate == "" then null else $nextdate end)
    | .entries[$slug].status = (if $st == "" then .entries[$slug].status else $st end)
    | .entries[$slug].rt_url = (if $rturl == "" then .entries[$slug].rt_url else $rturl end)
  ' "$REGISTRY" > "${REGISTRY}.tmp"
  mv "${REGISTRY}.tmp" "$REGISTRY"
  return 0
}
