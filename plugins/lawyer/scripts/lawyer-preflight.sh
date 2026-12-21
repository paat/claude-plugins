#!/usr/bin/env bash
# Deterministic prerequisites for /lawyer. Emits no secrets.
set -euo pipefail

source "$(dirname "$0")/lawyer-common.sh"

die() {
  echo "lawyer preflight: $*" >&2
  exit 2
}

lawyer_validate_source || exit 2

if [ -f .startup/law-registry.json ]; then
  jq -e '.version == 2 and (.entries | type == "object")' \
    .startup/law-registry.json >/dev/null 2>&1 \
    || die ".startup/law-registry.json is invalid or not version 2"
fi

[ ! -e .startup/laws ] || [ -d .startup/laws ] \
  || die ".startup/laws exists but is not a directory"

if lawyer_is_mcp_source; then
  [ -f "$LAWYER_MCP_CLIENT" ] \
    || die "missing MCP client at $LAWYER_MCP_CLIENT"
  mcp_err_file=$(mktemp)
  trap 'rm -f "$mcp_err_file"' EXIT
  mcp_rc=0
  mcp_out=$(lawyer_mcp --self-test 2>"$mcp_err_file") || mcp_rc=$?
  mcp_err=$(tr '\n' ' ' < "$mcp_err_file" | sed 's/[[:space:]]\+/ /g; s/^ //; s/ $//')
  rm -f "$mcp_err_file"
  trap - EXIT
  if [ "$mcp_rc" -eq 5 ]; then
    printf -v quoted_mcp_client '%q' "$LAWYER_MCP_CLIENT"
    login_hint="run: python3 ${quoted_mcp_client} --login"
    if [ -z "$mcp_err" ]; then
      die "arikratt OAuth authentication required (${login_hint})"
    elif [[ "$mcp_err" == *"run: python3 "*" --login"* ]]; then
      die "arikratt OAuth authentication required (${mcp_err})"
    else
      die "arikratt OAuth authentication required (${mcp_err}; ${login_hint})"
    fi
  fi
  if [ "$mcp_rc" -ne 0 ] || ! printf '%s' "$mcp_out" | jq -e '.ok == true' >/dev/null 2>&1; then
    die "arikratt MCP search probe failed (${mcp_err:-exit $mcp_rc})"
  fi
  echo "lawyer preflight: ok (arikratt OAuth MCP)"
  exit 0
fi

code=$(curl -q --max-time 10 -s -o /dev/null -w '%{http_code}' \
  "$DATALAKE_URL/api/v1/health/ready" || true)
[ "$code" = 200 ] \
  || die "datalake is not ready at $DATALAKE_URL (HTTP ${code:-unreachable})"

auth_mode=$(lawyer_dl_auth_mode)
auth_code=$(lawyer_dl_curl --max-time 10 -s -o /dev/null -w '%{http_code}' \
  "$DATALAKE_URL/api/v1/changes/feed?limit=1" || true)
[ "$auth_code" != 000 ] \
  || die "datalake auth probe transport failure at $DATALAKE_URL (HTTP 000)"
case "$auth_mode" in
  env)
    mode="API key"
    case "$auth_code" in
      200) ;;
      401|403) die "datalake authentication failed (HTTP $auth_code)" ;;
      *) die "datalake auth probe failed (HTTP ${auth_code:-unreachable})" ;;
    esac
    ;;
  helper)
    mode="with-datalake"
    case "$auth_code" in
      200) ;;
      401|403) die "datalake authentication via with-datalake failed (HTTP $auth_code)" ;;
      *) die "datalake auth probe via with-datalake failed (HTTP ${auth_code:-unreachable})" ;;
    esac
    ;;
  *)
    mode="no API key"
    case "$auth_code" in
      200) ;;
      401|403)
        if _lawyer_dl_is_hosted_default_base; then
          die "$DATALAKE_URL requires EST_DATALAKE_API_KEY or with-datalake on PATH (HTTP $auth_code)"
        else
          die "$DATALAKE_URL requires EST_DATALAKE_API_KEY (HTTP $auth_code)"
        fi
        ;;
      *) die "datalake auth probe failed without an API key (HTTP ${auth_code:-unreachable})" ;;
    esac
    ;;
esac

echo "lawyer preflight: ok ($mode)"
