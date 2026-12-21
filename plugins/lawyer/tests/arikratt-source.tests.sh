# Sourced by run-tests.sh: hermetic tests for LAWYER_SOURCE=arikratt shell
# integration (direct lawyer_mcp invocation, preflight, register with
# superscripts, check cursor protection, ack, fixplan, test-integration.sh,
# unknown mode error, fail-closed lawyer_dl_curl, and zero curl fallback).
# Uses an isolated copy of scripts/ with a fake lawyer-mcp.py.

echo -e "${CYAN}Suite MCP: LAWYER_SOURCE=arikratt shell integration${NC}"
mcp_root=$(mktemp -d)
mcp_scripts="$mcp_root/scripts"
mcp_tests="$mcp_root/tests"
mcp_bin="$mcp_root/bin"
mcp_proj="$mcp_root/project"
mkdir -p "$mcp_scripts" "$mcp_tests" "$mcp_bin" "$mcp_proj"
cp "$PLUGIN_ROOT"/scripts/*.sh "$mcp_scripts/"
cp "$PLUGIN_ROOT"/tests/test-integration.sh "$mcp_tests/"

# Trap curl: records any unexpected fallback to direct HTTP in arikratt mode.
cat > "$mcp_bin/curl" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MCP_CURL_LOG"
echo "unexpected curl fallback" >&2
exit 99
SH
chmod +x "$mcp_bin/curl"

# Synthetic fake lawyer-mcp.py implementing the direct ACTION key=value CLI.
cat > "$mcp_scripts/lawyer-mcp.py" <<'PY'
#!/usr/bin/env python3
import json, os, sys

log_path = os.environ.get("MCP_CALL_LOG")
if log_path:
    with open(log_path, "a", encoding="utf-8") as f:
        f.write(" ".join(sys.argv[1:]) + "\n")

tok_path = os.environ.get("LAWYER_ARIKRATT_TOKEN_FILE", "")
if not tok_path or not os.path.isfile(tok_path):
    print("Ärikratt OAuth token not found; run: python3 plugins/lawyer/scripts/lawyer-mcp.py --login", file=sys.stderr)
    sys.exit(5)

if os.environ.get("MCP_FORCE_RC"):
    print(os.environ.get("MCP_FORCE_STDERR", "forced failure"), file=sys.stderr)
    sys.exit(int(os.environ["MCP_FORCE_RC"]))

argv = sys.argv[1:]
if argv == ["--self-test"]:
    print(json.dumps({"ok": True}))
    sys.exit(0)

if not argv:
    print("usage: lawyer-mcp.py ACTION [name=value ...] | --self-test", file=sys.stderr)
    sys.exit(2)

action = argv[0]
params = {}
for tok in argv[1:]:
    if "=" not in tok:
        print(f"expected name=value, got {tok}", file=sys.stderr)
        sys.exit(2)
    k, v = tok.split("=", 1)
    params[k] = v

if action == "search":
    print(json.dumps({"status": "available", "items": [{"id": 42, "rt_id": "12345", "title": "Test Seadus"}], "total": 1, "next_offset": None}))
    sys.exit(0)

if action == "act":
    if os.environ.get("MCP_ACT_FAIL") == "1":
        print("unavailable: act service unavailable", file=sys.stderr)
        sys.exit(3)
    # RT family 130062026010: act 101 current (2026-01-01) + act 102 future redaction 130062027010 (2027-01-01)
    if params.get("act_id") == "101" or params.get("rt_id") == "130062026010":
        print(json.dumps({
            "status": "available",
            "act": {
                "id": 101,
                "rt_id": "130062026010",
                "redaction_id": "130062026010",
                "title": "Tuleviku Seadus",
                "act_type": "seadus",
                "valid_from": "2026-01-01",
            },
            "next_offset": None,
        }))
        sys.exit(0)
    if params.get("act_id") == "102" or params.get("rt_id") == "130062027010":
        fmode = os.environ.get("MCP_FUTURE_ACT_MODE", "ok")
        if fmode == "not_found":
            print("not_found: act returned no match", file=sys.stderr)
            sys.exit(4)
        if fmode == "wrong_redaction":
            print(json.dumps({
                "status": "available",
                "act": {
                    "id": 101,
                    "rt_id": "130062026010",
                    "redaction_id": "130062026010",
                    "title": "Tuleviku Seadus",
                    "act_type": "seadus",
                    "valid_from": "2026-01-01",
                },
                "next_offset": None,
            }))
            sys.exit(0)
        if fmode == "wrong_family":
            print(json.dumps({
                "status": "available",
                "act": {
                    "id": 102,
                    "rt_id": "999999999999",
                    "redaction_id": "130062027010",
                    "title": "Vale Pere Seadus",
                    "act_type": "seadus",
                    "valid_from": "2027-01-01",
                },
                "next_offset": None,
            }))
            sys.exit(0)
        print(json.dumps({
            "status": "available",
            "act": {
                "id": 102,
                "rt_id": "130062026010",
                "redaction_id": "130062027010",
                "title": "Tuleviku Seadus",
                "act_type": "seadus",
                "valid_from": os.environ.get("MCP_FUTURE_ACT_VALID_FROM", "2027-01-01"),
            },
            "next_offset": None,
        }))
        sys.exit(0)
    red_to_rt = {"12345001": "12345", "12345200": "12345", "12345999": "12345"}
    if params.get("act_id") in ("42", "43", "99") or params.get("rt_id") in ("12345", "67890", "99999") or params.get("rt_id") in red_to_rt:
        rt_to_id = {"12345": 42, "67890": 43, "99999": 99}
        id_to_rt = {42: "12345", 43: "67890", 99: "99999"}
        if os.environ.get("MCP_ALT_CATALOG") == "1":
            # Catalog where act_id=42 belongs to a different act (99999) and rt_id=12345 has act_id=99.
            rt_to_id = {"12345": 99, "99999": 42, "67890": 43}
            id_to_rt = {42: "99999", 99: "12345", 43: "67890"}
        if "act_id" in params:
            aid = int(params["act_id"])
            default_rt = id_to_rt[aid]
            red_id = f"{default_rt}001"
        else:
            req_rt = params["rt_id"]
            default_rt = red_to_rt.get(req_rt, req_rt)
            aid = rt_to_id[default_rt]
            red_id = req_rt if req_rt in red_to_rt else f"{default_rt}001"
        act_obj = {
            "id": int(os.environ.get("MCP_ACT_ID_OVERRIDE", str(aid))),
            "rt_id": os.environ.get("MCP_ACT_RT_ID_OVERRIDE", default_rt),
            "redaction_id": red_id,
            "title": "Test Seadus" if default_rt == "12345" else ("Teine Seadus" if default_rt == "67890" else "Muu Seadus"),
            "act_type": "seadus",
        }
        if os.environ.get("MCP_ACT_VALID_FROM"):
            act_obj["valid_from"] = os.environ["MCP_ACT_VALID_FROM"]
        print(json.dumps({"status": "available", "act": act_obj, "next_offset": None}))
        sys.exit(0)

if action == "citation" and params.get("act_id") in ("101", "102") and params.get("paragraph"):
    aid = int(params["act_id"])
    if aid == 101:
        print(json.dumps({
            "act_id": 101,
            "rt_id": "130062026010",
            "paragraph": params["paragraph"],
            "section": params.get("section", ""),
            "point": params.get("point", ""),
            "status": "valid",
            "in_force": True,
            "text": "Current 2026 clause.",
            "url": "https://www.riigiteataja.ee/akt/130062026010",
            "valid_from": "2026-01-01",
            "redaction_id": "130062026010",
            "snapshot_id": "s1",
            "as_of": "2026-12-20T10:00:00Z",
        }))
        sys.exit(0)
    print(json.dumps({
        "act_id": 102,
        "rt_id": "130062026010",
        "paragraph": params["paragraph"],
        "section": params.get("section", ""),
        "point": params.get("point", ""),
        "status": "future",
        "in_force": False,
        "text": "Future 2027 clause.",
        "url": "https://www.riigiteataja.ee/akt/130062027010",
        "valid_from": os.environ.get("MCP_FUTURE_ACT_VALID_FROM", "2027-01-01"),
        "redaction_id": "130062027010",
        "snapshot_id": "s1",
        "as_of": "2026-12-20T10:00:00Z",
    }))
    sys.exit(0)

if action == "citation" and params.get("act_id") in ("42", "43", "99") and params.get("paragraph"):
    if os.environ.get("MCP_CITE_UNVERIFIED") == "1":
        print("withheld: citation text withheld", file=sys.stderr)
        sys.exit(6)
    aid = int(params["act_id"])
    id_to_rt = {42: "12345", 43: "67890", 99: "99999"}
    if os.environ.get("MCP_ALT_CATALOG") == "1":
        id_to_rt = {42: "99999", 99: "12345", 43: "67890"}
    rt = os.environ.get("MCP_CITE_RT_ID_OVERRIDE", id_to_rt[aid])
    status = os.environ.get("MCP_CITE_STATUS", "valid")
    in_force = os.environ.get("MCP_CITE_IN_FORCE", "true").lower() == "true"
    default_text = "Wrong act text." if (os.environ.get("MCP_ALT_CATALOG") == "1" and aid == 42) else "Sample clause text."
    text = None if os.environ.get("MCP_CITE_NULL_TEXT") == "1" else os.environ.get("MCP_CITE_TEXT", default_text)
    valid_from = os.environ.get("MCP_CITE_VALID_FROM", "2026-01-01")
    redaction_id = os.environ.get("MCP_CITE_REDACTION_ID", f"{rt}001")
    print(json.dumps({
        "act_id": aid,
        "rt_id": rt,
        "paragraph": params["paragraph"],
        "section": params.get("section", ""),
        "point": params.get("point", ""),
        "status": status,
        "in_force": in_force,
        "text": text,
        "url": f"https://www.riigiteataja.ee/akt/{rt}",
        "valid_from": valid_from,
        "redaction_id": redaction_id,
        "snapshot_id": "s1",
        "as_of": "2026-12-20T10:00:00Z",
    }))
    sys.exit(0)

if action == "changes":
    mode = os.environ.get("MCP_FEED_MODE", "ok")
    req_rt = params.get("rt_id", "")
    if mode == "fail" or (mode == "multi_fail_second" and req_rt == "67890"):
        print("unavailable: changes service unavailable", file=sys.stderr)
        sys.exit(3)
    # Real server emits partial=True as a corpus-coverage descriptor on all snapshots.
    resp = {
        "status": "available",
        "items": [],
        "total": 0,
        "next_offset": None,
        "partial": True,
        "warnings": [],
        "snapshot_id": "s1",
        "as_of": os.environ.get("MCP_FEED_AS_OF", "2026-12-20T10:00:00Z"),
    }
    if mode == "warnings" or (mode == "multi_warn_second" and req_rt == "67890"):
        resp["warnings"] = ["incomplete"]
    elif mode == "source_dedup_id7":
        if req_rt == "12345":
            resp["items"] = [{
                "id": 7,
                "rt_id": "12345",
                "change_type": "amendment",
                "description": "Arikratt amendment event 7",
                "detected_at": "2026-12-20T09:00:00Z",
                "effective_date": "2027-01-01",
            }]
            resp["total"] = 1
    elif mode == "canonical_new_redaction":
        if req_rt == "12345":
            resp["items"] = [{
                "id": 950,
                "rt_id": "12345",
                "redaction_id": "12345777",
                "change_type": "amendment",
                "act_title": "Test Seadus",
                "description": "Later amendment under distinct redaction",
                "effective_date": "2027-02-01",
                "detected_at": "2026-12-20T12:00:00Z",
                "domains": [],
            }]
            resp["total"] = 1
    elif mode == "alias_match":
        if req_rt in ("153569", "153569001"):
            resp["items"] = [{
                "id": 901,
                "rt_id": "153569",
                "redaction_id": "153569001",
                "change_type": "amended",
                "act_title": "Alias Seadus",
                "description": "Alias act updated",
                "effective_date": "2026-12-19",
                "detected_at": "2026-12-18T10:00:00Z",
                "domains": [],
            }]
            resp["total"] = 1
    elif mode in ("multi_ok", "multi_fail_second", "multi_drift_second", "multi_warn_second"):
        if req_rt == "12345":
            resp["items"] = [{"id": 701, "rt_id": "12345", "change_type": "amended", "act_title": "Test Seadus", "description": "First act updated", "effective_date": "2026-12-19", "detected_at": "2026-12-18T10:00:00Z", "domains": []}]
            resp["total"] = 1
        elif req_rt == "67890":
            resp["items"] = [{"id": 702, "rt_id": "67890", "change_type": "amended", "act_title": "Teine Seadus", "description": "Second act updated", "effective_date": "2026-12-19", "detected_at": "2026-12-18T11:00:00Z", "domains": []}]
            resp["total"] = 1
            if mode == "multi_drift_second":
                resp["snapshot_id"] = "s2-cross-id-drift"
    elif mode in ("paginated_drain", "paginated_warn_batch2", "paginated_drift"):
        off = int(params.get("offset", "0"))
        ev_rt = req_rt or "12345"
        pad = "x" * 220
        if off == 0:
            resp["items"] = [
                {"id": i, "rt_id": ev_rt, "change_type": "amended", "act_title": "Test Seadus", "description": f"Batch1 event {i} {pad}", "effective_date": "2026-12-19", "detected_at": f"2026-12-18T00:00:{i%60:02d}Z", "domains": []}
                for i in range(1, 501)
            ]
            resp["total"] = 650
            resp["next_offset"] = 500
        else:
            items = [
                {"id": i, "rt_id": ev_rt, "change_type": "amended", "act_title": "Test Seadus", "description": f"Batch2 event {i} {pad}", "effective_date": "2026-12-19", "detected_at": f"2026-12-18T01:00:{i%60:02d}Z", "domains": []}
                for i in range(501, 651)
            ]
            if mode == "paginated_drain":
                items[-1] = {"id": 650, "rt_id": ev_rt, "change_type": "amended", "act_title": "Test Seadus", "description": "Late event past 500", "effective_date": "2026-12-19", "detected_at": "2026-12-18T12:00:00Z", "domains": []}
            resp["items"] = items
            resp["total"] = 650
            resp["next_offset"] = None
            if mode == "paginated_warn_batch2":
                resp["warnings"] = ["late-batch-warning"]
            if mode == "paginated_drift":
                resp["snapshot_id"] = "s2-drifted"
    elif mode == "paginated_dup_batch":
        off = int(params.get("offset", "0"))
        ev_rt = req_rt or "12345"
        if off == 0:
            resp["items"] = [
                {"id": i, "rt_id": ev_rt, "change_type": "amended", "act_title": "Test Seadus", "detected_at": "2026-12-18T00:00:00Z", "domains": []}
                for i in range(1, 501)
            ]
            resp["total"] = 501
            resp["next_offset"] = 500
        else:
            resp["items"] = [
                {"id": 500, "rt_id": ev_rt, "change_type": "amended", "act_title": "Test Seadus", "detected_at": "2026-12-18T00:00:00Z", "domains": []}
            ]
            resp["total"] = 501
            resp["next_offset"] = None
    elif mode == "paginated":
        off = int(params.get("offset", "0"))
        ev_rt = req_rt or "12345"
        resp["items"] = [
            {"id": off + i, "rt_id": ev_rt, "change_type": "amended", "act_title": "Test Seadus", "detected_at": "2026-12-18T00:00:00Z", "domains": []}
            for i in range(1, 501)
        ]
        resp["total"] = 6000
        resp["next_offset"] = off + 500
    elif mode == "saturated_no_as_of":
        ev_rt = req_rt or "12345"
        resp["items"] = [
            {"id": i, "rt_id": ev_rt, "change_type": "amended", "act_title": "Test Seadus", "detected_at": "2026-12-18T00:00:00Z", "domains": []}
            for i in range(1, 501)
        ]
        resp["total"] = 500
        resp["as_of"] = None
    elif mode == "no_as_of":
        resp["as_of"] = None
    elif mode == "bad_as_of":
        resp["as_of"] = "not-a-timestamp"
    print(json.dumps(resp))
    sys.exit(0)

if action == "impact" and params.get("change_id") == "77":
    if os.environ.get("MCP_IMPACT_FAIL") == "1":
        print("unavailable: impact service unavailable", file=sys.stderr)
        sys.exit(3)
    if os.environ.get("MCP_IMPACT_UNKNOWN") == "1":
        print(json.dumps({"status": "unknown", "change_id": 77, "summary": None, "next_offset": None}))
        sys.exit(0)
    print(json.dumps({"status": "available", "change_id": 77, "summary": "Impact summary", "next_offset": None}))
    sys.exit(0)

if action == "eu_search":
    print(json.dumps({"status": "available", "items": [{"celex": "32016R0679", "title": "GDPR"}], "total": 1, "next_offset": None}))
    sys.exit(0)

if action == "eu_citation" and params.get("celex") == "32016R0679":
    print(json.dumps({"celex": "32016R0679", "article": params.get("article", "6"), "language": params.get("language", "EN"), "status": "withheld", "text": None, "url": "https://eur-lex.europa.eu/eli/reg/2016/679/oj", "next_offset": None}))
    sys.exit(0)

print(f"unsupported action or params: {argv}", file=sys.stderr)
sys.exit(2)
PY
chmod +x "$mcp_scripts/lawyer-mcp.py"

mcp_reset_logs() { : > "$mcp_root/calls.log"; : > "$mcp_root/curl.log"; }
mcp_tok="$mcp_root/arikratt-oauth.json"
printf '{"access_token":"syn-oauth-tok"}\n' > "$mcp_tok"
mcp_run() {
  mkdir -p "$mcp_root/empty-xdg"
  env -u EST_DATALAKE_API_KEY -u DATALAKE_URL -u ARIKRATT_API_KEY -u LAWYER_ARIKRATT_TOKEN_FILE -u LAWYER_SOURCE -u LAWYER_SKIP_INTEGRATION \
    XDG_CONFIG_HOME="$mcp_root/empty-xdg" \
    PATH="$mcp_bin:$PATH" MCP_CALL_LOG="$mcp_root/calls.log" MCP_CURL_LOG="$mcp_root/curl.log" "$@"
}

# 1. Unknown LAWYER_SOURCE fails clearly with zero curl/MCP calls; lawyer_dl_curl refuses arikratt mode
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=bogus bash "$mcp_scripts/lawyer-preflight.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP1: unknown LAWYER_SOURCE fails preflight" "$mcp_ec" 2
assert_output_contains "MCP2: unknown LAWYER_SOURCE error is clear" "$mcp_out" "unsupported LAWYER_SOURCE='bogus'"
assert_equals "MCP3: unknown LAWYER_SOURCE makes zero curl calls" "$(wc -l < "$mcp_root/curl.log" | tr -d ' ')" "0"

mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=bogus bash "$mcp_scripts/lawyer-check.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP4: unknown LAWYER_SOURCE fails check" "$mcp_ec" 1
assert_output_contains "MCP5: unknown LAWYER_SOURCE check error is clear" "$mcp_out" "unsupported LAWYER_SOURCE='bogus'"

mcp_reset_logs; mcp_ec=0
mcp_out=$(mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  bash -c 'source "$1/lawyer-common.sh"; lawyer_dl_curl -s "$DATALAKE_URL/api/v1/laws/42/graph"' _ "$mcp_scripts" 2>&1) || mcp_ec=$?
assert_exit_code "MCP5b: lawyer_dl_curl fails closed in arikratt mode" "$mcp_ec" 2
assert_equals "MCP5c: refused lawyer_dl_curl makes zero curl calls" "$(wc -l < "$mcp_root/curl.log" | tr -d ' ')" "0"
assert_equals "MCP5d: refused lawyer_dl_curl makes zero MCP calls" "$(wc -l < "$mcp_root/calls.log" | tr -d ' ')" "0"

# 2. Preflight in arikratt mode: missing key, ok (--self-test), failure (no fallback)
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run bash "$mcp_scripts/lawyer-preflight.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP6: default unset LAWYER_SOURCE requires arikratt OAuth" "$mcp_ec" 2
assert_output_contains "MCP7: preflight instructs OAuth --login" "$mcp_out" "--login"
assert_equals "MCP8: missing OAuth token makes zero curl calls" "$(wc -l < "$mcp_root/curl.log" | tr -d ' ')" "0"

mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run ARIKRATT_API_KEY="ignored-api-key" bash "$mcp_scripts/lawyer-preflight.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP8b: ARIKRATT_API_KEY alone is rejected without OAuth" "$mcp_ec" 2
assert_output_not_contains "MCP8c: rejected preflight never echoes ARIKRATT_API_KEY" "$mcp_out" "ignored-api-key"

mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" bash "$mcp_scripts/lawyer-preflight.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP9: default unset LAWYER_SOURCE succeeds via arikratt OAuth --self-test" "$mcp_ec" 0
assert_output_contains "MCP10: preflight reports arikratt OAuth MCP" "$mcp_out" "lawyer preflight: ok (arikratt OAuth MCP)"
assert_output_contains "MCP11: preflight invokes --self-test" "$(cat "$mcp_root/calls.log")" "--self-test"
assert_equals "MCP12: preflight makes zero curl calls" "$(wc -l < "$mcp_root/curl.log" | tr -d ' ')" "0"
assert_output_not_contains "MCP13: preflight never prints OAuth access_token" "$mcp_out" "syn-oauth-tok"
assert_output_not_contains "MCP13b: preflight never passes OAuth access_token in argv" "$(cat "$mcp_root/calls.log")" "syn-oauth-tok"

mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" MCP_FORCE_RC=3 bash "$mcp_scripts/lawyer-preflight.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP14: preflight fails when MCP probe fails" "$mcp_ec" 2
assert_equals "MCP15: failed MCP preflight never falls back to curl" "$(wc -l < "$mcp_root/curl.log" | tr -d ' ')" "0"
assert_output_not_contains "MCP16: failed preflight never prints OAuth access_token" "$mcp_out" "syn-oauth-tok"

# 3. Register (with superscripts + real MCP valid_from/redaction_id) + ack + fixplan-collect
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_VALID_FROM="2026-03-15" MCP_CITE_REDACTION_ID="12345099" \
  bash "$mcp_scripts/lawyer-register.sh" test-law 42 "§ 1¹ lõige 2² punkt 3³" "Test purpose" 2>&1) || mcp_ec=$?
assert_exit_code "MCP17: register succeeds in arikratt mode" "$mcp_ec" 0
assert_file_contains "MCP18: register writes snapshot" "$mcp_proj/.startup/laws/test-law.txt" "Sample clause text."
assert_json_field "MCP18b: register stores actual MCP valid_from in redaktsioon_date" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].redaktsioon_date' "2026-03-15"
assert_json_field "MCP18c: register stores actual MCP redaction_id in redaktsioon_id" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].redaktsioon_id' "12345099"
assert_output_contains "MCP19: register invokes direct act action" "$(cat "$mcp_root/calls.log")" "act act_id=42"
assert_output_contains "MCP19b: register invokes direct citation with preserved superscripts" "$(cat "$mcp_root/calls.log")" "citation act_id=42 paragraph=1¹ section=2² point=3³"
assert_output_not_contains "MCP19c: register never passes OAuth access_token in argv" "$(cat "$mcp_root/calls.log")" "syn-oauth-tok"
assert_equals "MCP20: register makes zero curl calls" "$(wc -l < "$mcp_root/curl.log" | tr -d ' ')" "0"

# 3b. Null text on verified-invalid (repealed) vs unknown lifecycle (no fabricated evidence)
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_STATUS="repealed" MCP_CITE_IN_FORCE="false" MCP_CITE_NULL_TEXT="1" \
  bash "$mcp_scripts/lawyer-register.sh" repealed-null 42 "§ 2" "Repealed null test" 2>&1) || mcp_ec=$?
assert_exit_code "MCP20b: register refuses repealed null-text citation" "$mcp_ec" 1
assert_output_contains "MCP20c: repealed null-text hits lifecycle guard (not empty text)" "$mcp_out" "not in force"
assert_json_field "MCP20d: refused repealed null-text writes no registry entry" "$mcp_proj/.startup/law-registry.json" '.entries["repealed-null"] // "absent"' "absent"

mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_STATUS="repealed" MCP_CITE_IN_FORCE="false" MCP_CITE_NULL_TEXT="1" \
  bash "$mcp_scripts/lawyer-register.sh" repealed-null 42 "§ 2" "Repealed null test" --force 2>&1) || mcp_ec=$?
assert_exit_code "MCP20e: register --force still refuses null text (no fabricated snapshot)" "$mcp_ec" 1
assert_output_contains "MCP20f: register --force reports empty text refusal" "$mcp_out" "empty text"
assert_json_field "MCP20g: refused --force null-text writes no registry entry" "$mcp_proj/.startup/law-registry.json" '.entries["repealed-null"] // "absent"' "absent"

mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_STATUS="unknown" MCP_CITE_IN_FORCE="false" MCP_CITE_NULL_TEXT="1" \
  bash "$mcp_scripts/lawyer-register.sh" unknown-null 42 "§ 3" "Unknown null test" 2>&1) || mcp_ec=$?
assert_exit_code "MCP20h: register refuses status=unknown null-text citation" "$mcp_ec" 1
assert_output_contains "MCP20i: status=unknown reported as lifecycle unknown" "$mcp_out" "citation lifecycle unknown"

# Future valid_from with --force arms expected_effective_date on MCP
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_STATUS="future" MCP_CITE_IN_FORCE="false" MCP_CITE_VALID_FROM="2999-05-01" MCP_CITE_TEXT="Future text." \
  bash "$mcp_scripts/lawyer-register.sh" future-mcp 42 "§ 4" "Future test" --force 2>&1) || mcp_ec=$?
assert_exit_code "MCP20j: register --force succeeds on future MCP citation with text" "$mcp_ec" 0
assert_json_field "MCP20k: future MCP valid_from arms expected_effective_date" "$mcp_proj/.startup/law-registry.json" '.entries["future-mcp"].expected_effective_date' "2999-05-01"
jq 'del(.entries["future-mcp"])' "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
rm -f "$mcp_proj/.startup/laws/future-mcp.txt"

# Unverified/withheld citation refuses ack; valid ack updates valid_from & redaction_id
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" MCP_CITE_UNVERIFIED=1 \
  bash "$mcp_scripts/lawyer-ack.sh" test-law 2>&1) || mcp_ec=$?
assert_exit_code "MCP21: ack refuses unverified/withheld MCP citation" "$mcp_ec" 1
assert_output_contains "MCP22: ack reports unknown lifecycle" "$mcp_out" "citation lifecycle unknown"
assert_output_contains "MCP22b: ack uses direct citation with preserved superscripts" "$(cat "$mcp_root/calls.log")" "citation act_id=42 paragraph=1¹ section=2² point=3³"

mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_STATUS="repealed" MCP_CITE_IN_FORCE="false" MCP_CITE_NULL_TEXT="1" \
  bash "$mcp_scripts/lawyer-ack.sh" test-law 2>&1) || mcp_ec=$?
assert_exit_code "MCP22c: ack refuses repealed null-text citation" "$mcp_ec" 1
assert_output_contains "MCP22d: ack reports not in force for repealed null-text" "$mcp_out" "not in force"

mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_VALID_FROM="2026-06-01" MCP_CITE_REDACTION_ID="12345100" \
  bash "$mcp_scripts/lawyer-ack.sh" test-law 2>&1) || mcp_ec=$?
assert_exit_code "MCP22e: ack succeeds on valid MCP citation" "$mcp_ec" 0
assert_json_field "MCP22f: ack updates redaktsioon_date from MCP valid_from" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].redaktsioon_date' "2026-06-01"
assert_json_field "MCP22g: ack updates redaktsioon_id from MCP redaction_id" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].redaktsioon_id' "12345100"

# fixplan-collect fetches citation + impact via direct MCP actions, and reports impact gaps
jq '.entries["test-law"].needs_review = true | .entries["test-law"].change = {feed_event_id: 77, feed_source: "arikratt", type: "amendment", summary: "Changed", effective_date: null}' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
git -C "$mcp_proj" init -q
mcp_fp_tmp=$(mktemp -d)
mcp_reset_logs; mcp_ec=0
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  bash "$mcp_scripts/lawyer-fixplan-collect.sh" "$mcp_fp_tmp" >/dev/null 2>&1) || mcp_ec=$?
assert_exit_code "MCP23: fixplan-collect succeeds in arikratt mode" "$mcp_ec" 0
assert_json_field "MCP24: fixplan-collect captures MCP impact" "$mcp_fp_tmp/test-law.json" '.impact.summary' "Impact summary"
assert_json_field "MCP24a: fixplan-collect sets impact_error null on success" "$mcp_fp_tmp/test-law.json" '.impact_error' "null"
assert_output_contains "MCP24b: fixplan-collect invokes direct impact action" "$(cat "$mcp_root/calls.log")" "impact change_id=77"
assert_equals "MCP25: fixplan-collect makes zero curl calls" "$(wc -l < "$mcp_root/curl.log" | tr -d ' ')" "0"

# Impact failure on MCP must NOT be silently replaced with {} — reports gap
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" MCP_IMPACT_FAIL=1 \
  bash "$mcp_scripts/lawyer-fixplan-collect.sh" "$mcp_fp_tmp" 2>&1) || mcp_ec=$?
assert_exit_code "MCP25b: fixplan-collect completes when MCP impact fails" "$mcp_ec" 0
assert_json_field "MCP25c: failed MCP impact is null (not silent {})" "$mcp_fp_tmp/test-law.json" '.impact' "null"
assert_output_contains "MCP25d: failed MCP impact records impact_error" "$(jq -r '.impact_error' "$mcp_fp_tmp/test-law.json")" "impact service unavailable"
assert_output_contains "MCP25e: failed MCP impact emits WARNING gap" "$mcp_out" "WARNING: test-law: MCP impact unavailable"
assert_output_not_contains "MCP25f: failed MCP impact never leaks OAuth access_token" "$mcp_out" "syn-oauth-tok"

# Impact status=unknown on MCP reports gap while keeping payload
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" MCP_IMPACT_UNKNOWN=1 \
  bash "$mcp_scripts/lawyer-fixplan-collect.sh" "$mcp_fp_tmp" 2>&1) || mcp_ec=$?
assert_exit_code "MCP25g: fixplan-collect completes on MCP impact status=unknown" "$mcp_ec" 0
assert_json_field "MCP25h: unknown MCP impact preserves status=unknown" "$mcp_fp_tmp/test-law.json" '.impact.status' "unknown"
assert_json_field "MCP25i: unknown MCP impact sets impact_error" "$mcp_fp_tmp/test-law.json" '.impact_error' "MCP impact status unknown"
assert_output_contains "MCP25j: unknown MCP impact emits WARNING" "$mcp_out" "MCP impact status unknown"
rm -rf "$mcp_fp_tmp"

# 4. Feed cursor protection in lawyer-check.sh (partial coverage descriptor allowed,
#    ceiling at as_of, no backward movement, no legacy saturated lifecycle shortcut,
#    first-time 90d limit message, and lifecycle vs unknown null-text distinction)
jq '.entries["test-law"].needs_review = false | .entries["test-law"].change = null | .last_feed_check_at = "2026-12-10T00:00:00Z" | .last_feed_check_source = "arikratt"' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"

# 4a. Valid as_of earlier than now with partial=true coverage descriptor -> exits 0, ceiling at as_of
mcp_reset_logs; mcp_ec=0
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_VALID_FROM="2026-06-01" MCP_CITE_REDACTION_ID="12345100" \
  MCP_FEED_AS_OF="2026-12-15T12:30:00Z" \
  bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
assert_exit_code "MCP26: check succeeds on valid MCP snapshot with partial=true coverage descriptor" "$mcp_ec" 0
assert_json_field "MCP27: cursor ceilings at response as_of (not now)" "$mcp_proj/.startup/law-registry.json" '.last_feed_check_at' "2026-12-15T12:30:00Z"
assert_output_contains "MCP27b: check invokes direct changes action with native rt_id filter" "$(cat "$mcp_root/calls.log")" "changes since=2026-12-10T00:00:00Z rt_id=12345 limit=500"
assert_output_not_contains "MCP27c: check does not fetch unfiltered national changes feed" "$(cat "$mcp_root/calls.log")" "changes since=2026-12-10T00:00:00Z limit=500"
assert_equals "MCP28: check makes zero curl calls" "$(wc -l < "$mcp_root/curl.log" | tr -d ' ')" "0"

# 4b. Stale snapshot (as_of < last_feed_check_at) -> no backward movement + incomplete exit 1
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_VALID_FROM="2026-06-01" MCP_CITE_REDACTION_ID="12345100" \
  MCP_FEED_AS_OF="2026-12-12T00:00:00Z" \
  bash "$mcp_scripts/lawyer-check.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP29: stale MCP snapshot exits 1" "$mcp_ec" 1
assert_json_field "MCP30: stale MCP snapshot does not move cursor backward" "$mcp_proj/.startup/law-registry.json" '.last_feed_check_at' "2026-12-15T12:30:00Z"
assert_output_contains "MCP31: stale MCP snapshot warns" "$mcp_out" "stale snapshot"

# 4c. Warnings, paginated (>batch cap), paginated_warn_batch2, paginated_drift,
#     saturated_no_as_of, no_as_of, bad_as_of, and MCP failure all hold cursor
for mcp_mode in warnings paginated paginated_warn_batch2 paginated_drift saturated_no_as_of no_as_of bad_as_of fail; do
  mcp_reset_logs; mcp_ec=0
  (cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
    MCP_CITE_VALID_FROM="2026-06-01" MCP_CITE_REDACTION_ID="12345100" \
    MCP_FEED_MODE="$mcp_mode" MCP_FEED_AS_OF="2026-12-19T00:00:00Z" \
    bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
  assert_exit_code "MCP32-$mcp_mode: check exits 1 on $mcp_mode feed" "$mcp_ec" 1
  assert_json_field "MCP33-$mcp_mode: cursor held on $mcp_mode feed" "$mcp_proj/.startup/law-registry.json" '.last_feed_check_at' "2026-12-15T12:30:00Z"
done

# 4c2. Multi-batch MCP feed (>500 matching events, >150KB payload) drains continuation batches via --slurpfile without ARG_MAX and advances cursor
jq '.entries["test-law"].needs_review = false | .entries["test-law"].change = null | .last_feed_check_at = "2026-12-15T12:30:00Z"' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
mcp_reset_logs; mcp_ec=0
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_VALID_FROM="2026-06-01" MCP_CITE_REDACTION_ID="12345100" \
  MCP_FEED_MODE="paginated_drain" MCP_FEED_AS_OF="2026-12-19T00:00:00Z" \
  bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
assert_exit_code "MCP33a1: multi-batch >500 matching MCP feed drains cleanly without ARG_MAX" "$mcp_ec" 0
assert_json_field "MCP33a2: drained >500 feed advances cursor to as_of" "$mcp_proj/.startup/law-registry.json" '.last_feed_check_at' "2026-12-19T00:00:00Z"
assert_json_field "MCP33a3: event past 500 flags registered entry" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].change.feed_event_id' "650"
assert_output_contains "MCP33a4: check resumes with rt_id and offset=500" "$(cat "$mcp_root/calls.log")" "changes since=2026-12-15T12:30:00Z rt_id=12345 offset=500 limit=500"
assert_equals "MCP33a5: drained >500 feed makes zero curl calls" "$(wc -l < "$mcp_root/curl.log" | tr -d ' ')" "0"
jq '.entries["test-law"].needs_review = false | .entries["test-law"].change = null | .last_feed_check_at = "2026-12-15T12:30:00Z"' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"

# 4c3. Multiple tracked RT IDs: deduplicates duplicate rt_id entries, checks each distinct rt_id, holds cursor on cross-ID failure/drift/warnings
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_VALID_FROM="2026-06-01" MCP_CITE_REDACTION_ID="12345100" \
  bash "$mcp_scripts/lawyer-register.sh" test-law-dup 42 "§ 2" "Second slug on same act" >/dev/null 2>&1)
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_VALID_FROM="2026-06-01" MCP_CITE_REDACTION_ID="67890100" \
  bash "$mcp_scripts/lawyer-register.sh" second-law 43 "§ 1" "Second distinct act" >/dev/null 2>&1)

# Multi-ID clean run: 3 slugs across 2 distinct rt_ids -> exactly 2 changes calls
mcp_reset_logs; mcp_ec=0
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_VALID_FROM="2026-06-01" \
  MCP_FEED_MODE="multi_ok" MCP_FEED_AS_OF="2026-12-19T00:00:00Z" \
  bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
assert_exit_code "MCP33m1: multi-ID check succeeds with consistent snapshot" "$mcp_ec" 0
assert_equals "MCP33m2: 3 slugs across 2 rt_ids issue exactly 2 deduplicated changes calls" "$(grep -c '^changes ' "$mcp_root/calls.log" || true)" "2"
assert_output_contains "MCP33m3: multi-ID check queries rt_id=12345" "$(cat "$mcp_root/calls.log")" "changes since=2026-12-15T12:30:00Z rt_id=12345 limit=500"
assert_output_contains "MCP33m4: multi-ID check queries rt_id=67890" "$(cat "$mcp_root/calls.log")" "changes since=2026-12-15T12:30:00Z rt_id=67890 limit=500"
assert_json_field "MCP33m5: multi-ID flags both slugs sharing rt_id=12345" "$mcp_proj/.startup/law-registry.json" '.entries["test-law-dup"].change.feed_event_id' "701"
assert_json_field "MCP33m6: multi-ID flags slug on rt_id=67890" "$mcp_proj/.startup/law-registry.json" '.entries["second-law"].change.feed_event_id' "702"
assert_json_field "MCP33m7: multi-ID clean run advances cursor to as_of" "$mcp_proj/.startup/law-registry.json" '.last_feed_check_at' "2026-12-19T00:00:00Z"

# Multi-ID failure, drift, and warnings on second rt_id all hold cursor and exit 1
for multi_mode in multi_fail_second multi_drift_second multi_warn_second; do
  jq '.last_feed_check_at = "2026-12-15T12:30:00Z" | .entries |= with_entries(.value.needs_review = false | .value.change = null)' \
    "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
  mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
  mcp_reset_logs; mcp_ec=0
  (cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
    MCP_CITE_VALID_FROM="2026-06-01" \
    MCP_FEED_MODE="$multi_mode" MCP_FEED_AS_OF="2026-12-19T00:00:00Z" \
    bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
  assert_exit_code "MCP33m8-$multi_mode: multi-ID check exits 1 on $multi_mode" "$mcp_ec" 1
  assert_json_field "MCP33m9-$multi_mode: cursor held on $multi_mode" "$mcp_proj/.startup/law-registry.json" '.last_feed_check_at' "2026-12-15T12:30:00Z"
  assert_json_field "MCP33m10-$multi_mode: first rt_id event still applied on $multi_mode" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].change.feed_event_id' "701"
done

# Restore single-entry registry state for subsequent tests
jq 'del(.entries["test-law-dup"], .entries["second-law"]) | .entries["test-law"].needs_review = false | .entries["test-law"].change = null | .last_feed_check_at = "2026-12-15T12:30:00Z"' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
rm -f "$mcp_proj/.startup/laws/test-law-dup.txt" "$mcp_proj/.startup/laws/second-law.txt"

# 4d. First-time registry (last_feed_check_at=null) hitting 500-event limit on 90d lookback
jq '.last_feed_check_at = null' "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_VALID_FROM="2026-06-01" MCP_CITE_REDACTION_ID="12345100" \
  MCP_FEED_MODE="paginated" MCP_FEED_AS_OF="2026-12-19T00:00:00Z" \
  bash "$mcp_scripts/lawyer-check.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP33b: first-time 90d paginated feed exits 1" "$mcp_ec" 1
assert_json_field "MCP33c: first-time 90d paginated feed keeps cursor null" "$mcp_proj/.startup/law-registry.json" '.last_feed_check_at' "null"
assert_output_contains "MCP33d: first-time 90d paginated feed gives actionable message" "$mcp_out" "initial 90-day lookback"
assert_output_contains "MCP33e: first-time 90d paginated feed reports next_offset" "$mcp_out" "next_offset=5000"
assert_output_not_contains "MCP33f: first-time 90d paginated feed never leaks OAuth access_token" "$mcp_out" "syn-oauth-tok"

# 4e. Check distinguishes null-text verified-invalid (repealed -> lifecycle flag) vs unknown (incomplete, no lifecycle flag)
jq '.last_feed_check_at = "2026-12-15T12:30:00Z" | .entries["test-law"].needs_review = false | .entries["test-law"].change = null' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_STATUS="unknown" MCP_CITE_IN_FORCE="false" MCP_CITE_NULL_TEXT="1" \
  MCP_FEED_AS_OF="2026-12-16T00:00:00Z" \
  bash "$mcp_scripts/lawyer-check.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP33g: check exits 1 on status=unknown null-text citation" "$mcp_ec" 1
assert_output_contains "MCP33h: check warns citation lifecycle unknown" "$mcp_out" "citation lifecycle unknown"
assert_json_field "MCP33i: status=unknown does not fabricate lifecycle flag" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].needs_review' "false"

mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_STATUS="repealed" MCP_CITE_IN_FORCE="false" MCP_CITE_NULL_TEXT="1" \
  MCP_FEED_AS_OF="2026-12-17T00:00:00Z" \
  bash "$mcp_scripts/lawyer-check.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP33j: check exits 0 when repealed null-text is explicitly flagged" "$mcp_ec" 0
assert_json_field "MCP33k: repealed null-text sets needs_review=true" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].needs_review' "true"
assert_json_field "MCP33l: repealed null-text flags change.type=lifecycle" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].change.type' "lifecycle"

# 4f. Check uses MCP redaction_id + valid_from to detect redaction_change
jq '.entries["test-law"].needs_review = false | .entries["test-law"].change = null | .entries["test-law"].status = "valid"' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
mcp_reset_logs; mcp_ec=0
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_VALID_FROM="2026-09-01" MCP_CITE_REDACTION_ID="12345200" \
  MCP_FEED_AS_OF="2026-12-18T00:00:00Z" \
  bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
assert_exit_code "MCP33m: check detects redaction_change on MCP redaction_id" "$mcp_ec" 0
assert_json_field "MCP33n: redaction_change sets change.type" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].change.type' "redaction_change"
assert_json_field "MCP33o: redaction_change records actual MCP valid_from as effective_date" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].change.effective_date' "2026-09-01"

# 4g. Preexisting future-dated registry entry in arikratt mode uses native MCP act (zero curl)
jq '.entries["test-law"].needs_review = false | .entries["test-law"].change = null | .entries["test-law"].status = "valid" | .entries["test-law"].redaktsioon_id = "12345200" | .entries["test-law"].expected_effective_date = "2999-05-01"' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"

# 4g1. Unavailable / missing valid_from / invalid id or mismatched rt_id fails incomplete without modifying entry
for fe_case in "fail|MCP_ACT_FAIL=1" "missing_valid_from|" "invalid_id|MCP_ACT_ID_OVERRIDE=0 MCP_ACT_VALID_FROM=2999-08-01" "rt_mismatch|MCP_ACT_RT_ID_OVERRIDE=99999 MCP_ACT_VALID_FROM=2999-08-01"; do
  fe_name="${fe_case%%|*}"
  fe_env="${fe_case#*|}"
  mcp_reset_logs; mcp_ec=0
  # shellcheck disable=SC2086
  mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
    MCP_CITE_VALID_FROM="2026-09-01" MCP_CITE_REDACTION_ID="12345200" \
    MCP_FEED_AS_OF="2026-12-18T12:00:00Z" $fe_env \
    bash "$mcp_scripts/lawyer-check.sh" 2>&1) || mcp_ec=$?
  assert_exit_code "MCP33p-$fe_name: future effective date gap fails incomplete" "$mcp_ec" 1
  assert_json_field "MCP33q-$fe_name: gap leaves expected_effective_date unchanged" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].expected_effective_date' "2999-05-01"
  assert_json_field "MCP33r-$fe_name: gap leaves needs_review unchanged" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].needs_review' "false"
  assert_equals "MCP33s-$fe_name: future check makes zero curl calls" "$(wc -l < "$mcp_root/curl.log" | tr -d ' ')" "0"
done

# 4g2. Valid MCP act with matching id/rt_id and postponed valid_from flags postponement with zero curl
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_VALID_FROM="2026-09-01" MCP_CITE_REDACTION_ID="12345200" \
  MCP_FEED_AS_OF="2026-12-18T13:00:00Z" MCP_ACT_VALID_FROM="2999-08-01" \
  bash "$mcp_scripts/lawyer-check.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP33t: future effective date check succeeds via MCP act" "$mcp_ec" 0
assert_output_contains "MCP33u: future check calls native MCP act with tracked redaction_id" "$(cat "$mcp_root/calls.log")" "act rt_id=12345200"
assert_json_field "MCP33v: postponement flags needs_review" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].needs_review' "true"
assert_json_field "MCP33w: postponement sets change.type" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].change.type' "postponement"
assert_json_field "MCP33x: postponement updates expected_effective_date from act.valid_from" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].expected_effective_date' "2999-08-01"
assert_equals "MCP33y: future check makes zero curl calls" "$(wc -l < "$mcp_root/curl.log" | tr -d ' ')" "0"

# 4g3. Already-tracked future act (status=future, in_force=false, expected_effective_date set):
#      unchanged date stays unflagged via MCP act; changed date -> postponement/acceleration;
#      failed act -> incomplete; status=future without expected_effective_date or status=repealed
#      still flags lifecycle. Zero curl throughout.
jq '.entries["test-law"].needs_review = false | .entries["test-law"].change = null | .entries["test-law"].status = "future" | .entries["test-law"].expected_effective_date = "2999-05-01"' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"

# Same date -> stays unflagged, calls MCP act, rc 0, zero curl
mcp_reset_logs; mcp_ec=0
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_STATUS="future" MCP_CITE_IN_FORCE="false" MCP_CITE_NULL_TEXT="1" MCP_CITE_REDACTION_ID="12345200" \
  MCP_FEED_AS_OF="2026-12-18T14:00:00Z" MCP_ACT_VALID_FROM="2999-05-01" \
  bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
assert_exit_code "MCP33z1: tracked future act with unchanged valid_from exits 0" "$mcp_ec" 0
assert_output_contains "MCP33z2: tracked future act queries native MCP act with tracked redaction_id" "$(cat "$mcp_root/calls.log")" "act rt_id=12345200"
assert_json_field "MCP33z3: unchanged future date stays unflagged (no false lifecycle alert)" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].needs_review' "false"
assert_json_field "MCP33z4: unchanged future date keeps expected_effective_date" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].expected_effective_date' "2999-05-01"
assert_equals "MCP33z5: tracked future act check makes zero curl calls" "$(wc -l < "$mcp_root/curl.log" | tr -d ' ')" "0"

# Failed act lookup on tracked future act -> incomplete (rc 1), stays unflagged
mcp_reset_logs; mcp_ec=0
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_STATUS="future" MCP_CITE_IN_FORCE="false" MCP_CITE_NULL_TEXT="1" MCP_CITE_REDACTION_ID="12345200" \
  MCP_FEED_AS_OF="2026-12-18T14:05:00Z" MCP_ACT_FAIL="1" \
  bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
assert_exit_code "MCP33z6: tracked future act with failed MCP act exits 1" "$mcp_ec" 1
assert_json_field "MCP33z7: failed MCP act leaves tracked future entry unflagged" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].needs_review' "false"
assert_equals "MCP33z8: failed tracked future act check makes zero curl calls" "$(wc -l < "$mcp_root/curl.log" | tr -d ' ')" "0"

# Accelerated date -> acceleration flag
mcp_reset_logs; mcp_ec=0
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_STATUS="future" MCP_CITE_IN_FORCE="false" MCP_CITE_NULL_TEXT="1" MCP_CITE_REDACTION_ID="12345200" \
  MCP_FEED_AS_OF="2026-12-18T14:10:00Z" MCP_ACT_VALID_FROM="2999-02-01" \
  bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
assert_exit_code "MCP33z9: tracked future act acceleration exits 0" "$mcp_ec" 0
assert_json_field "MCP33z10: accelerated future act flags acceleration" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].change.type' "acceleration"
assert_json_field "MCP33z11: accelerated future act updates expected_effective_date" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].expected_effective_date' "2999-02-01"

# Postponed date -> postponement flag
jq '.entries["test-law"].needs_review = false | .entries["test-law"].change = null' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
mcp_reset_logs; mcp_ec=0
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_STATUS="future" MCP_CITE_IN_FORCE="false" MCP_CITE_NULL_TEXT="1" MCP_CITE_REDACTION_ID="12345200" \
  MCP_FEED_AS_OF="2026-12-18T14:15:00Z" MCP_ACT_VALID_FROM="2999-09-01" \
  bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
assert_exit_code "MCP33z12: tracked future act postponement exits 0" "$mcp_ec" 0
assert_json_field "MCP33z13: postponed future act flags postponement" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].change.type' "postponement"
assert_json_field "MCP33z14: postponed future act updates expected_effective_date" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].expected_effective_date' "2999-09-01"

# Lifecycle strictness preserved: repealed even with expected_effective_date -> lifecycle; future without expected_effective_date -> lifecycle
jq '.entries["test-law"].needs_review = false | .entries["test-law"].change = null' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
mcp_reset_logs; mcp_ec=0
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_STATUS="repealed" MCP_CITE_IN_FORCE="false" MCP_CITE_NULL_TEXT="1" MCP_CITE_REDACTION_ID="12345200" \
  MCP_FEED_AS_OF="2026-12-18T14:20:00Z" MCP_ACT_VALID_FROM="2999-09-01" \
  bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
assert_exit_code "MCP33z15: repealed act with expected_effective_date exits 0" "$mcp_ec" 0
assert_json_field "MCP33z16: repealed act still flags lifecycle" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].change.type' "lifecycle"

jq '.entries["test-law"].needs_review = false | .entries["test-law"].change = null | .entries["test-law"].expected_effective_date = null' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
mcp_reset_logs; mcp_ec=0
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_STATUS="future" MCP_CITE_IN_FORCE="false" MCP_CITE_NULL_TEXT="1" \
  MCP_FEED_AS_OF="2026-12-18T14:25:00Z" MCP_ACT_VALID_FROM="2999-09-01" \
  bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
assert_exit_code "MCP33z17: untracked future act without expected_effective_date exits 0" "$mcp_ec" 0
assert_json_field "MCP33z18: untracked future act still flags lifecycle" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].change.type' "lifecycle"

# 4h. Shell routing for canonical rt_id + redaction_id alias without unrelated, dropped, or duplicate updates
jq '
  .last_feed_check_at = "2026-12-18T00:00:00Z"
  | .entries["alias-redaction"] = (.entries["test-law"] | .rt_id = "153569001" | .needs_review = false | .change = null | .status = "valid" | .expected_effective_date = null)
  | .entries["alias-canonical"] = (.entries["test-law"] | .rt_id = "153569" | .needs_review = false | .change = null | .status = "valid" | .expected_effective_date = null)
  | .entries["test-law"].rt_id = "67890"
  | .entries["test-law"].needs_review = false
  | .entries["test-law"].change = null
  | .entries["test-law"].status = "valid"
  | .entries["test-law"].expected_effective_date = null
' "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
cp "$mcp_proj/.startup/laws/test-law.txt" "$mcp_proj/.startup/laws/alias-redaction.txt"
cp "$mcp_proj/.startup/laws/test-law.txt" "$mcp_proj/.startup/laws/alias-canonical.txt"
mcp_reset_logs; mcp_ec=0
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_VALID_FROM="2026-09-01" MCP_CITE_REDACTION_ID="12345200" \
  MCP_FEED_MODE="alias_match" MCP_FEED_AS_OF="2026-12-19T00:00:00Z" \
  bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
assert_exit_code "MCP33aa1: canonical+redaction alias routing succeeds" "$mcp_ec" 0
assert_json_field "MCP33aa2: redaction-alias entry receives change (not dropped)" "$mcp_proj/.startup/law-registry.json" '.entries["alias-redaction"].change.feed_event_id' "901"
assert_json_field "MCP33aa3: redaction-alias entry has no duplicate previous" "$mcp_proj/.startup/law-registry.json" '.entries["alias-redaction"].change | has("previous")' "false"
assert_json_field "MCP33aa4: canonical entry receives change once" "$mcp_proj/.startup/law-registry.json" '.entries["alias-canonical"].change.feed_event_id' "901"
assert_json_field "MCP33aa5: canonical entry has no duplicate previous" "$mcp_proj/.startup/law-registry.json" '.entries["alias-canonical"].change | has("previous")' "false"
assert_json_field "MCP33aa6: unrelated entry stays unflagged" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].needs_review' "false"
assert_json_field "MCP33aa7: alias routing advances cursor" "$mcp_proj/.startup/law-registry.json" '.last_feed_check_at' "2026-12-19T00:00:00Z"

# Restore single-entry state
jq 'del(.entries["alias-redaction"], .entries["alias-canonical"]) | .entries["test-law"].rt_id = "12345" | .entries["test-law"].needs_review = false | .entries["test-law"].change = null' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
rm -f "$mcp_proj/.startup/laws/alias-redaction.txt" "$mcp_proj/.startup/laws/alias-canonical.txt"

# 4k. Cross-catalog ack regression (tribunal T-001): registry has act_id=42/rt_id=12345 from another
# catalog, while active MCP catalog maps act_id=42 -> rt_id=99999 and rt_id=12345 -> act_id=99.
jq '.entries["test-law"].act_id = 42 | .entries["test-law"].rt_id = "12345" | .entries["test-law"].needs_review = true | .entries["test-law"].change = {"type":"amended"}' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
printf 'Original baseline text.\n' > "$mcp_proj/.startup/laws/test-law.txt"
# First: citation returning conflicting rt_id must refuse ack and preserve snapshot + needs_review
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_ALT_CATALOG=1 MCP_CITE_RT_ID_OVERRIDE="99999" MCP_CITE_TEXT="Wrong act text." \
  bash "$mcp_scripts/lawyer-ack.sh" test-law 2>&1) || mcp_ec=$?
assert_exit_code "MCP33ab1: ack refuses citation with mismatched rt_id" "$mcp_ec" 1
assert_json_field "MCP33ab2: mismatched citation rt_id keeps needs_review=true" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].needs_review' "true"
assert_equals "MCP33ab3: mismatched citation rt_id leaves snapshot untouched" "$(cat "$mcp_proj/.startup/laws/test-law.txt")" "Original baseline text."
# Second: active catalog resolves rt_id=12345 -> act_id=99 and acks the right act
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_ALT_CATALOG=1 MCP_CITE_TEXT="Resolved right-act text." MCP_CITE_REDACTION_ID="12345999" \
  bash "$mcp_scripts/lawyer-ack.sh" test-law 2>&1) || mcp_ec=$?
assert_exit_code "MCP33ab4: ack resolves active catalog act_id from rt_id" "$mcp_ec" 0
assert_output_contains "MCP33ab5: ack queries citation with resolved act_id=99 (not stale 42)" "$(cat "$mcp_root/calls.log")" "citation act_id=99 paragraph=1¹ section=2² point=3³"
assert_json_field "MCP33ab6: ack updates registry act_id to resolved 99" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].act_id' "99"
assert_json_field "MCP33ab7: ack clears needs_review after verified rt_id match" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].needs_review' "false"
assert_equals "MCP33ab8: ack writes verified act text to snapshot" "$(cat "$mcp_proj/.startup/laws/test-law.txt")" "Resolved right-act text."
jq '.entries["test-law"].act_id = 42' "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"

# 4k2. Cross-catalog check & fixplan regression (tribunal T-001): check and fixplan resolve rt_id=12345 -> act_id=99
jq '.entries["test-law"].act_id = 42 | .entries["test-law"].rt_id = "12345" | .entries["test-law"].needs_review = false | .entries["test-law"].change = null | .entries["test-law"].redaktsioon_id = "12345999" | .entries["test-law"].expected_effective_date = "2999-05-01" | .last_feed_check_at = "2026-12-18T00:00:00Z" | .last_feed_check_source = "arikratt"' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
printf 'Resolved right-act text.\n' > "$mcp_proj/.startup/laws/test-law.txt"
mcp_reset_logs; mcp_ec=0
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_ALT_CATALOG=1 MCP_CITE_TEXT="Resolved right-act text." MCP_CITE_REDACTION_ID="12345999" \
  MCP_ACT_VALID_FROM="2999-05-01" MCP_FEED_AS_OF="2026-12-19T00:00:00Z" \
  bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
assert_exit_code "MCP33ac1: check resolves active catalog act_id from rt_id" "$mcp_ec" 0
assert_output_contains "MCP33ac2: check queries citation with resolved act_id=99" "$(cat "$mcp_root/calls.log")" "citation act_id=99 paragraph=1¹ section=2² point=3³"
assert_output_not_contains "MCP33ac3: check never queries citation with stale act_id=42" "$(cat "$mcp_root/calls.log")" "citation act_id=42"
jq '.entries["test-law"].needs_review = true | .entries["test-law"].expected_effective_date = null | .entries["test-law"].change = {feed_event_id: 77, feed_source: "arikratt", type: "amendment", summary: "Changed", effective_date: null}' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
mcp_fp_alt=$(mktemp -d)
mcp_reset_logs; mcp_ec=0
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_ALT_CATALOG=1 MCP_CITE_TEXT="Updated right-act text." \
  bash "$mcp_scripts/lawyer-fixplan-collect.sh" "$mcp_fp_alt" >/dev/null 2>&1) || mcp_ec=$?
assert_exit_code "MCP33ac4: fixplan resolves active catalog act_id from rt_id" "$mcp_ec" 0
assert_output_contains "MCP33ac5: fixplan queries citation with resolved act_id=99" "$(cat "$mcp_root/calls.log")" "citation act_id=99 paragraph=1¹ section=2² point=3³"
assert_output_not_contains "MCP33ac6: fixplan never queries citation with stale act_id=42" "$(cat "$mcp_root/calls.log")" "citation act_id=42"
assert_json_field "MCP33ac7: fixplan captures verified right-act text" "$mcp_fp_alt/test-law.json" '.new_text' "Updated right-act text."
rm -rf "$mcp_fp_alt"

# 4l. Backend switch & legacy cursor reset (tribunal T-002)
jq 'del(.feed_cursors) | .entries["test-law"].needs_review = false | .entries["test-law"].change = null | .last_feed_check_at = "2026-12-19T00:00:00Z" | .last_feed_check_source = "datalake:https://datalake.r-53.com"' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
mcp_reset_logs; mcp_ec=0
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_TEXT="Resolved right-act text." MCP_CITE_REDACTION_ID="12345999" \
  MCP_FEED_AS_OF="2026-12-18T10:00:00Z" \
  bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
assert_exit_code "MCP33ad1: backend switch resets cursor and succeeds even if new as_of < old datalake cursor" "$mcp_ec" 0
assert_output_not_contains "MCP33ad2: backend switch does not send previous datalake cursor as since" "$(cat "$mcp_root/calls.log")" "since=2026-12-19T00:00:00Z"
assert_json_field "MCP33ad3: backend switch updates last_feed_check_at to new feed as_of" "$mcp_proj/.startup/law-registry.json" '.last_feed_check_at' "2026-12-18T10:00:00Z"
assert_json_field "MCP33ad4: backend switch records last_feed_check_source=arikratt" "$mcp_proj/.startup/law-registry.json" '.last_feed_check_source' "arikratt"

# Legacy cursor without last_feed_check_source also replays lookback
jq 'del(.last_feed_check_source, .feed_cursors) | .last_feed_check_at = "2026-12-19T00:00:00Z"' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
mcp_reset_logs; mcp_ec=0
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_TEXT="Resolved right-act text." MCP_CITE_REDACTION_ID="12345999" \
  MCP_FEED_AS_OF="2026-12-18T11:00:00Z" \
  bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
assert_exit_code "MCP33ad5: legacy cursor without source replays lookback cleanly" "$mcp_ec" 0
assert_output_not_contains "MCP33ad6: legacy cursor without source is not sent as since" "$(cat "$mcp_root/calls.log")" "since=2026-12-19T00:00:00Z"
assert_json_field "MCP33ad7: legacy check records last_feed_check_source=arikratt" "$mcp_proj/.startup/law-registry.json" '.last_feed_check_source' "arikratt"

# 4m. Duplicate event ID across CLI batches fails closed and holds cursor (tribunal T-003)
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_TEXT="Resolved right-act text." MCP_CITE_REDACTION_ID="12345999" \
  MCP_FEED_MODE="paginated_dup_batch" MCP_FEED_AS_OF="2026-12-19T00:00:00Z" \
  bash "$mcp_scripts/lawyer-check.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP33ae1: duplicate event id across batches fails incomplete" "$mcp_ec" 1
assert_output_contains "MCP33ae2: duplicate event id emits warning" "$mcp_out" "duplicate event id"
assert_json_field "MCP33ae3: duplicate event id holds cursor" "$mcp_proj/.startup/law-registry.json" '.last_feed_check_at' "2026-12-18T11:00:00Z"

# 4n. Fixplan skips impact when event feed_source is unknown or mismatched (tribunal T-004)
for fp_orig_case in "unknown|del(.entries[\"test-law\"].change.feed_source)" "mismatch|.entries[\"test-law\"].change.feed_source = \"datalake:https://datalake.r-53.com\""; do
  fp_orig_name="${fp_orig_case%%|*}"
  fp_orig_jq="${fp_orig_case#*|}"
  jq ".entries[\"test-law\"].needs_review = true | .entries[\"test-law\"].change = {feed_event_id: 77, type: \"amendment\", summary: \"From other feed\", effective_date: null} | $fp_orig_jq" \
    "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
  mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
  mcp_fp_orig=$(mktemp -d)
  mcp_reset_logs; mcp_ec=0
  mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
    bash "$mcp_scripts/lawyer-fixplan-collect.sh" "$mcp_fp_orig" 2>&1) || mcp_ec=$?
  assert_exit_code "MCP33af1-$fp_orig_name: fixplan succeeds while skipping impact" "$mcp_ec" 0
  assert_json_field "MCP33af2-$fp_orig_name: skipped impact is null" "$mcp_fp_orig/test-law.json" '.impact' "null"
  assert_output_contains "MCP33af3-$fp_orig_name: skipped impact emits WARNING" "$mcp_out" "impact analysis skipped"
  assert_output_not_contains "MCP33af4-$fp_orig_name: skipped impact makes zero MCP impact call" "$(cat "$mcp_root/calls.log")" "impact change_id=77"
  rm -rf "$mcp_fp_orig"
done

# 4o. Registration deduplicates by canonical (rt_id, citation), not numeric act_id (tribunal T-005)
jq '.entries["test-law"].act_id = 42 | .entries["test-law"].rt_id = "12345" | .entries["test-law"].needs_review = false | .entries["test-law"].change = null' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_ALT_CATALOG=1 \
  bash "$mcp_scripts/lawyer-register.sh" other-act 42 "§ 1¹ lõige 2² punkt 3³" "Other act with same numeric act_id" 2>&1) || mcp_ec=$?
assert_exit_code "MCP33ag1: register with colliding numeric act_id registers distinct rt_id" "$mcp_ec" 0
assert_json_field "MCP33ag2: other-act registered with resolved rt_id=99999" "$mcp_proj/.startup/law-registry.json" '.entries["other-act"].rt_id' "99999"
assert_json_field "MCP33ag3: existing test-law keeps rt_id=12345 untouched" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].rt_id' "12345"
# Same canonical rt_id=12345 (now act_id=99 in alt catalog) with same citation DOES reuse test-law
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_ALT_CATALOG=1 \
  bash "$mcp_scripts/lawyer-register.sh" dup-same-rt 99 "§ 1¹ lõige 2² punkt 3³" "Same canonical act" 2>&1) || mcp_ec=$?
assert_exit_code "MCP33ag4: register with same canonical rt_id+citation reuses existing slug" "$mcp_ec" 0
assert_output_contains "MCP33ag5: reuse message names existing test-law slug" "$mcp_out" "already registered as 'test-law'"
assert_json_field "MCP33ag6: dup-same-rt was not created" "$mcp_proj/.startup/law-registry.json" '.entries | has("dup-same-rt")' "false"
jq 'del(.entries["other-act"])' "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
rm -f "$mcp_proj/.startup/laws/other-act.txt"

# 4p. Source-qualified feed event dedup + sanitized DATALAKE_URL in lawyer_feed_source_id
# Pending id=7 from another feed (datalake) or legacy (no feed_source) must NOT suppress
# active arikratt event id=7; previous history is retained; same (source, id) still dedups.
for dedup_case in \
  "other_feed|.entries[\"test-law\"].change = {feed_event_id: 7, feed_source: \"datalake:https://datalake.r-53.com\", type: \"amendment\", summary: \"Old datalake event 7\", effective_date: null}" \
  "legacy|.entries[\"test-law\"].change = {feed_event_id: 7, type: \"amendment\", summary: \"Legacy event 7\", effective_date: null}" \
  "prev_other|.entries[\"test-law\"].change = {feed_event_id: 99, feed_source: \"arikratt\", type: \"amendment\", summary: \"Later event\", effective_date: null, previous: [{feed_event_id: 7, feed_source: \"datalake:https://datalake.r-53.com\", type: \"amendment\", summary: \"Prev datalake 7\", effective_date: null}]}"; do
  d_name="${dedup_case%%|*}"
  d_jq="${dedup_case#*|}"
  jq ".entries[\"test-law\"].needs_review = true | .entries[\"test-law\"].expected_effective_date = null | $d_jq | .last_feed_check_at = \"2026-12-19T00:00:00Z\" | .last_feed_check_source = \"arikratt\"" \
    "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
  mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
  mcp_reset_logs; mcp_ec=0
  (cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
    MCP_FEED_MODE="source_dedup_id7" MCP_FEED_AS_OF="2026-12-20T09:00:00Z" \
    bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
  assert_exit_code "MCP33ah1-$d_name: arikratt event id=7 applies despite pending id=7 from $d_name" "$mcp_ec" 0
  assert_json_field "MCP33ah2-$d_name: new change records feed_source=arikratt" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].change.feed_source' "arikratt"
  assert_json_field "MCP33ah3-$d_name: new change records arikratt summary" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].change.summary' "Arikratt amendment event 7"
  assert_json_field "MCP33ah4-$d_name: previous history retains earlier event" "$mcp_proj/.startup/law-registry.json" '.entries["test-law"].change.previous | length >= 1' "true"
  # Re-running same (arikratt, 7) must dedup cleanly (idempotent)
  prev_before=$(jq -c '.entries["test-law"].change' "$mcp_proj/.startup/law-registry.json")
  mcp_reset_logs; mcp_ec=0
  (cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
    MCP_FEED_MODE="source_dedup_id7" MCP_FEED_AS_OF="2026-12-20T09:05:00Z" \
    bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
  assert_exit_code "MCP33ah5-$d_name: duplicate (arikratt, 7) exits 0" "$mcp_ec" 0
  assert_equals "MCP33ah6-$d_name: duplicate (arikratt, 7) is idempotent" "$(jq -c '.entries["test-law"].change' "$mcp_proj/.startup/law-registry.json")" "$prev_before"
done

# Custom DATALAKE_URL with userinfo, query, and fragment must never persist private parts in source id
sanitized_src=$(LAWYER_SOURCE=datalake DATALAKE_URL="https://user:s3cr3t@custom.example.com:8443/api/v1/?token=private#frag" \
  bash -c 'source "$1"; lawyer_feed_source_id' _ "$mcp_scripts/lawyer-common.sh")
assert_equals "MCP33ah7: custom DATALAKE_URL strips userinfo, query, and fragment" "$sanitized_src" "datalake:https://custom.example.com:8443/api/v1"

# 4q. Future watch date regression: RT family 130062026010 with act 101 current (2026-01-01)
#     + act 102 future redaction 130062027010 (2027-01-01).
jq '.entries = {
  "current-family": {
    act_id: 101, rt_id: "130062026010", redaktsioon_id: "130062026010",
    redaktsioon_date: "2026-01-01", next_redaktsioon_date: null, status: "valid",
    expected_effective_date: null, act_title: "Tuleviku Seadus", act_type: "seadus",
    citation: "§ 10", citation_parts: {paragraph: "10", paragraph_qualifier: "", section: "", section_qualifier: "", point: "", point_qualifier: ""},
    rt_url: "https://www.riigiteataja.ee/akt/130062026010",
    registered_at: "2026-01-01T00:00:00Z", verified_at: "2026-01-01T00:00:00Z",
    registered_by: "lawyer", purpose: "Current rule", needs_review: false,
    change_detected_at: null, change: null, gh_issue_url: null
  },
  "future-family": {
    act_id: 102, rt_id: "130062026010", redaktsioon_id: "130062027010",
    redaktsioon_date: "2027-01-01", next_redaktsioon_date: null, status: "future",
    expected_effective_date: "2027-01-01", act_title: "Tuleviku Seadus", act_type: "seadus",
    citation: "§ 10", citation_parts: {paragraph: "10", paragraph_qualifier: "", section: "", section_qualifier: "", point: "", point_qualifier: ""},
    rt_url: "https://www.riigiteataja.ee/akt/130062027010",
    registered_at: "2026-12-01T00:00:00Z", verified_at: null,
    registered_by: "lawyer", purpose: "Future 2027 rule", needs_review: false,
    change_detected_at: null, change: null, gh_issue_url: null
  }
} | .last_feed_check_at = "2026-12-19T00:00:00Z" | .last_feed_check_source = "arikratt"' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
printf 'Current 2026 clause.\n' > "$mcp_proj/.startup/laws/current-family.txt"
printf 'Future 2027 clause.\n' > "$mcp_proj/.startup/laws/future-family.txt"

# Unchanged future date: checks citation of 102 (not 101), no false acceleration, current-family checks 101
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_FEED_AS_OF="2026-12-20T10:00:00Z" \
  bash "$mcp_scripts/lawyer-check.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP33ai1: family check with current 101 + future 102 exits 0" "$mcp_ec" 0
assert_output_contains "MCP33ai2: future-family queries act by redaction_id 130062027010" "$(cat "$mcp_root/calls.log")" "act rt_id=130062027010"
assert_output_contains "MCP33ai3: future-family checks citation of act 102" "$(cat "$mcp_root/calls.log")" "citation act_id=102 paragraph=10"
assert_output_contains "MCP33ai4: current-family still queries stable RT 130062026010" "$(cat "$mcp_root/calls.log")" "act rt_id=130062026010"
assert_output_contains "MCP33ai5: current-family checks citation of act 101" "$(cat "$mcp_root/calls.log")" "citation act_id=101 paragraph=10"
assert_json_field "MCP33ai6: future-family has no false acceleration flag" "$mcp_proj/.startup/law-registry.json" '.entries["future-family"].needs_review' "false"
assert_json_field "MCP33ai7: future-family keeps expected_effective_date=2027-01-01" "$mcp_proj/.startup/law-registry.json" '.entries["future-family"].expected_effective_date' "2027-01-01"
assert_json_field "MCP33ai8: current-family stays unflagged" "$mcp_proj/.startup/law-registry.json" '.entries["current-family"].needs_review' "false"
assert_equals "MCP33ai9: family check makes zero curl calls" "$(wc -l < "$mcp_root/curl.log" | tr -d ' ')" "0"

# Unresolved future redaction (not_found / wrong_redaction / wrong_family): warn incomplete, no substitution or alert
for fmode in not_found wrong_redaction wrong_family; do
  mcp_reset_logs; mcp_ec=0
  mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
    MCP_FUTURE_ACT_MODE="$fmode" MCP_FEED_AS_OF="2026-12-20T10:05:00Z" \
    bash "$mcp_scripts/lawyer-check.sh" 2>&1) || mcp_ec=$?
  assert_exit_code "MCP33ai10-$fmode: unresolved future redaction exits 1 (incomplete)" "$mcp_ec" 1
  assert_output_contains "MCP33ai11-$fmode: unresolved future redaction warns incomplete" "$mcp_out" "incomplete coverage"
  assert_json_field "MCP33ai12-$fmode: unresolved future redaction leaves future-family unflagged" "$mcp_proj/.startup/law-registry.json" '.entries["future-family"].needs_review' "false"
  assert_json_field "MCP33ai13-$fmode: unresolved future redaction keeps expected_effective_date" "$mcp_proj/.startup/law-registry.json" '.entries["future-family"].expected_effective_date' "2027-01-01"
done

# Ack on future-family while still future must refuse (retains not-in-force protection, never resolves act 101)
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  bash "$mcp_scripts/lawyer-ack.sh" future-family 2>&1) || mcp_ec=$?
assert_exit_code "MCP33ai14: ack refuses future-family while not in force" "$mcp_ec" 1
assert_output_contains "MCP33ai15: ack resolves future-family via redaction 130062027010 (act 102)" "$(cat "$mcp_root/calls.log")" "citation act_id=102 paragraph=10"
assert_output_not_contains "MCP33ai16: ack never substitutes current act 101 for future-family" "$(cat "$mcp_root/calls.log")" "citation act_id=101"

# Genuine postponement on act 102 -> flags postponement on future-family only
mcp_reset_logs; mcp_ec=0
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_FUTURE_ACT_VALID_FROM="2027-06-01" MCP_FEED_AS_OF="2026-12-20T10:10:00Z" \
  bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
assert_exit_code "MCP33ai17: genuine postponement on future act 102 exits 0" "$mcp_ec" 0
assert_json_field "MCP33ai18: future-family flags postponement" "$mcp_proj/.startup/law-registry.json" '.entries["future-family"].change.type' "postponement"
assert_json_field "MCP33ai19: future-family updates expected_effective_date to 2027-06-01" "$mcp_proj/.startup/law-registry.json" '.entries["future-family"].expected_effective_date' "2027-06-01"
assert_json_field "MCP33ai20: current-family remains unaffected" "$mcp_proj/.startup/law-registry.json" '.entries["current-family"].needs_review' "false"

rm -f "$mcp_proj/.startup/laws/current-family.txt" "$mcp_proj/.startup/laws/future-family.txt"

# 4r. Cross-catalog arikratt -> datalake ack fails closed when /graph cannot verify (Round 3 T-001)
jq '
  .entries = {
    "arikratt-entry": {
      act_id: 99,
      act_id_source: "arikratt",
      rt_id: "12345",
      redaktsioon_id: "12345999",
      redaktsioon_date: "2026-01-01",
      next_redaktsioon_date: null,
      status: "valid",
      expected_effective_date: null,
      act_title: "Test Law",
      act_type: "seadus",
      citation: "§ 1 lõige 2 punkt 3",
      citation_parts: {paragraph: "1", paragraph_qualifier: "", section: "2", section_qualifier: "", point: "3", point_qualifier: ""},
      rt_url: "https://www.riigiteataja.ee/akt/12345999",
      registered_at: "2026-01-01T00:00:00Z",
      verified_at: "2026-01-01T00:00:00Z",
      registered_by: "lawyer",
      purpose: "cross-catalog guard",
      needs_review: true,
      change_detected_at: "2026-12-20T00:00:00Z",
      change: {type: "amendment"},
      gh_issue_url: null
    }
  }
' "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
printf 'Arikatt baseline text.\n' > "$mcp_proj/.startup/laws/arikratt-entry.txt"
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=datalake DATALAKE_URL="https://datalake.example.test" \
  bash "$mcp_scripts/lawyer-ack.sh" arikratt-entry 2>&1) || mcp_ec=$?
assert_exit_code "MCP33aj1: datalake ack fails closed when /graph verification fails" "$mcp_ec" 1
assert_output_contains "MCP33aj2: datalake ack reports /graph verification failure" "$mcp_out" "/laws/99/graph"
assert_json_field "MCP33aj3: cross-catalog datalake ack keeps needs_review=true" "$mcp_proj/.startup/law-registry.json" '.entries["arikratt-entry"].needs_review' "true"
assert_equals "MCP33aj4: cross-catalog datalake ack leaves snapshot untouched" "$(cat "$mcp_proj/.startup/laws/arikratt-entry.txt")" "Arikatt baseline text."
assert_output_not_contains "MCP33aj5: cross-catalog datalake ack never calls /citation before /graph passes" "$(cat "$mcp_root/curl.log")" "/citation"
rm -f "$mcp_proj/.startup/laws/arikratt-entry.txt"

# 4s. Legacy redaction alias in MCP act resolver (Round 3 T-003) + clearing expected_effective_date on ack (T-004)
jq '
  .entries = {
    "legacy-alias": {
      act_id: 42,
      act_id_source: "datalake:https://datalake.r-53.com",
      rt_id: "12345001",
      redaktsioon_id: "12345001",
      redaktsioon_date: "2026-01-01",
      next_redaktsioon_date: null,
      status: "future",
      expected_effective_date: "2026-06-01",
      act_title: "Test Seadus",
      act_type: "seadus",
      citation: "§ 1¹ lõige 2² punkt 3³",
      citation_parts: {paragraph: "1", paragraph_qualifier: "1", section: "2", section_qualifier: "2", point: "3", point_qualifier: "3"},
      rt_url: "https://www.riigiteataja.ee/akt/12345001",
      registered_at: "2026-01-01T00:00:00Z",
      verified_at: null,
      registered_by: "lawyer",
      purpose: "legacy redaction alias",
      needs_review: true,
      change_detected_at: "2026-12-20T00:00:00Z",
      change: {type: "amendment"},
      gh_issue_url: null
    }
  }
' "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
printf 'Legacy alias baseline.\n' > "$mcp_proj/.startup/laws/legacy-alias.txt"
# Negative: citation returning unrelated rt_id=99999 must be rejected even for legacy alias
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_CITE_RT_ID_OVERRIDE="99999" MCP_CITE_TEXT="Wrong act text." \
  bash "$mcp_scripts/lawyer-ack.sh" legacy-alias 2>&1) || mcp_ec=$?
assert_exit_code "MCP33ak1: legacy redaction alias still rejects unrelated citation rt_id" "$mcp_ec" 1
assert_json_field "MCP33ak2: rejected alias keeps needs_review=true" "$mcp_proj/.startup/law-registry.json" '.entries["legacy-alias"].needs_review' "true"
assert_json_field "MCP33ak2b: failed ack leaves legacy rt_id unchanged" "$mcp_proj/.startup/law-registry.json" '.entries["legacy-alias"].rt_id' "12345001"
assert_json_field "MCP33ak2c: failed ack preserves act_id and datalake affinity" "$mcp_proj/.startup/law-registry.json" '.entries["legacy-alias"].act_id_source' "datalake:https://datalake.r-53.com"
assert_equals "MCP33ak3: rejected alias leaves snapshot untouched" "$(cat "$mcp_proj/.startup/laws/legacy-alias.txt")" "Legacy alias baseline."
# Negative: malformed canonical rt_id from resolver must fail closed without swapping ids
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_ACT_RT_ID_OVERRIDE="12345|bad" MCP_CITE_TEXT="Malformed rt_id text." \
  bash "$mcp_scripts/lawyer-ack.sh" legacy-alias 2>&1) || mcp_ec=$?
assert_exit_code "MCP33ak3b: malformed resolved rt_id fails closed" "$mcp_ec" 1
assert_json_field "MCP33ak3c: malformed resolved rt_id leaves stored rt_id unchanged" "$mcp_proj/.startup/law-registry.json" '.entries["legacy-alias"].rt_id' "12345001"
assert_json_field "MCP33ak3d: malformed resolved rt_id keeps needs_review=true" "$mcp_proj/.startup/law-registry.json" '.entries["legacy-alias"].needs_review' "true"
assert_equals "MCP33ak3e: malformed resolved rt_id leaves snapshot untouched" "$(cat "$mcp_proj/.startup/laws/legacy-alias.txt")" "Legacy alias baseline."
# Positive: MCP act resolves legacy alias rt_id=12345001 -> canonical rt_id=12345, ack succeeds and clears expected_effective_date
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_ALT_CATALOG=1 MCP_CITE_TEXT="Verified canonical clause." MCP_CITE_REDACTION_ID="12345001" \
  bash "$mcp_scripts/lawyer-ack.sh" legacy-alias 2>&1) || mcp_ec=$?
assert_exit_code "MCP33ak4: legacy redaction alias binds to canonical rt_id and acks cleanly" "$mcp_ec" 0
assert_json_field "MCP33ak5: ack updates act_id to resolved catalog id 99" "$mcp_proj/.startup/law-registry.json" '.entries["legacy-alias"].act_id' "99"
assert_json_field "MCP33ak6: ack records act_id_source=arikratt" "$mcp_proj/.startup/law-registry.json" '.entries["legacy-alias"].act_id_source' "arikratt"
assert_json_field "MCP33ak6b: ack stores validated canonical rt_id=12345 (Round 4 T-002)" "$mcp_proj/.startup/law-registry.json" '.entries["legacy-alias"].rt_id' "12345"
assert_json_field "MCP33ak6c: ack keeps verified redaktsioon_id=12345001 separate from canonical rt_id" "$mcp_proj/.startup/law-registry.json" '.entries["legacy-alias"].redaktsioon_id' "12345001"
assert_json_field "MCP33ak7: ack clears expected_effective_date after verified in-force ack (T-004)" "$mcp_proj/.startup/law-registry.json" '.entries["legacy-alias"].expected_effective_date' "null"
assert_json_field "MCP33ak8: ack clears needs_review" "$mcp_proj/.startup/law-registry.json" '.entries["legacy-alias"].needs_review' "false"
assert_equals "MCP33ak9: ack writes verified canonical clause to snapshot" "$(cat "$mcp_proj/.startup/laws/legacy-alias.txt")" "Verified canonical clause."
# Follow-up check: later amendment on canonical rt_id=12345 under distinct redaction_id=12345777 is picked up
jq '.last_feed_check_at = "2026-12-20T00:00:00Z" | .last_feed_check_source = "arikratt"' \
  "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
mcp_reset_logs; mcp_ec=0
(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_ALT_CATALOG=1 MCP_CITE_TEXT="Verified canonical clause." MCP_CITE_REDACTION_ID="12345001" \
  MCP_FEED_MODE="canonical_new_redaction" MCP_FEED_AS_OF="2026-12-20T13:00:00Z" \
  bash "$mcp_scripts/lawyer-check.sh" >/dev/null 2>&1) || mcp_ec=$?
assert_exit_code "MCP33ak10: later check after canonicalized ack succeeds" "$mcp_ec" 0
assert_output_contains "MCP33ak11: later check filters changes by canonical rt_id=12345" "$(cat "$mcp_root/calls.log")" "changes since=2026-12-20T00:00:00Z rt_id=12345 limit=500"
assert_output_not_contains "MCP33ak12: later check no longer queries legacy redaction alias 12345001" "$(cat "$mcp_root/calls.log")" "rt_id=12345001"
assert_json_field "MCP33ak13: later amendment under distinct redaction flags needs_review" "$mcp_proj/.startup/law-registry.json" '.entries["legacy-alias"].needs_review' "true"
assert_json_field "MCP33ak14: later amendment under distinct redaction records feed_event_id=950" "$mcp_proj/.startup/law-registry.json" '.entries["legacy-alias"].change.feed_event_id' "950"
# Ack-all non-leakage: canonical rt_id resolved for one slug never leaks into subsequent slugs
jq '
  .entries = {
    "a-legacy": (.entries["legacy-alias"] | .act_id = 42 | .rt_id = "12345001" | .redaktsioon_id = "12345001" | .needs_review = true | .change = {type: "amendment"}),
    "b-missing-rt": (.entries["legacy-alias"] | .act_id = 43 | .rt_id = "" | .redaktsioon_id = "67890001" | .needs_review = true | .change = {type: "amendment"}),
    "c-other": (.entries["legacy-alias"] | .act_id = 43 | .rt_id = "67890" | .redaktsioon_id = "67890001" | .needs_review = true | .change = {type: "amendment"})
  }
' "$mcp_proj/.startup/law-registry.json" > "$mcp_proj/.startup/law-registry.json.tmp"
mv "$mcp_proj/.startup/law-registry.json.tmp" "$mcp_proj/.startup/law-registry.json"
printf 'A baseline.\n' > "$mcp_proj/.startup/laws/a-legacy.txt"
printf 'B baseline.\n' > "$mcp_proj/.startup/laws/b-missing-rt.txt"
printf 'C baseline.\n' > "$mcp_proj/.startup/laws/c-other.txt"
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_ALT_CATALOG=1 MCP_CITE_TEXT="Ack-all verified text." \
  bash "$mcp_scripts/lawyer-ack-all.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP33ak15: ack-all exits 1 when one slug fails missing rt_id" "$mcp_ec" 1
assert_json_field "MCP33ak16: ack-all upgrades a-legacy rt_id to canonical 12345" "$mcp_proj/.startup/law-registry.json" '.entries["a-legacy"].rt_id' "12345"
assert_json_field "MCP33ak17: ack-all keeps a-legacy redaktsioon_id separate as 12345001" "$mcp_proj/.startup/law-registry.json" '.entries["a-legacy"].redaktsioon_id' "12345001"
assert_json_field "MCP33ak18: ack-all does not leak stale rt_id into failed b-missing-rt" "$mcp_proj/.startup/law-registry.json" '.entries["b-missing-rt"].rt_id' ""
assert_json_field "MCP33ak19: ack-all keeps b-missing-rt needs_review=true" "$mcp_proj/.startup/law-registry.json" '.entries["b-missing-rt"].needs_review' "true"
assert_json_field "MCP33ak20: ack-all keeps c-other canonical rt_id=67890 (no stale leak)" "$mcp_proj/.startup/law-registry.json" '.entries["c-other"].rt_id' "67890"
assert_json_field "MCP33ak21: ack-all clears c-other needs_review" "$mcp_proj/.startup/law-registry.json" '.entries["c-other"].needs_review' "false"
rm -f "$mcp_proj/.startup/laws/legacy-alias.txt" "$mcp_proj/.startup/laws/a-legacy.txt" "$mcp_proj/.startup/laws/b-missing-rt.txt" "$mcp_proj/.startup/laws/c-other.txt"

# 5. test-integration.sh in LAWYER_SOURCE=arikratt mode (skip without key, live path with fake MCP)
mcp_reset_logs; mcp_ec=0
mcp_out=$(mcp_run LAWYER_SOURCE=arikratt bash "$mcp_tests/test-integration.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP34: test-integration skips cleanly without OAuth token" "$mcp_ec" 0
assert_output_contains "MCP35: test-integration prints SKIP for arikratt" "$mcp_out" "SKIP: test-integration"

mcp_reset_logs; mcp_ec=0
mcp_out=$(mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" bash "$mcp_tests/test-integration.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP36: test-integration passes in arikratt mode" "$mcp_ec" 0
assert_output_contains "MCP37: test-integration reports arikratt MCP pass" "$mcp_out" "PASS: test-integration (arikratt MCP)"
assert_output_contains "MCP38: test-integration exercises direct eu_citation action" "$(cat "$mcp_root/calls.log")" "eu_citation celex=32016R0679 article=6 language=EN"
assert_equals "MCP39: test-integration in arikratt mode makes zero curl calls" "$(wc -l < "$mcp_root/curl.log" | tr -d ' ')" "0"
assert_output_not_contains "MCP40: test-integration never prints OAuth access_token" "$mcp_out" "syn-oauth-tok"
assert_output_not_contains "MCP40b: test-integration never passes OAuth access_token in argv" "$(cat "$mcp_root/calls.log")" "syn-oauth-tok"

# T-006: rc=5 keeps MCP stderr and appends a shell-quoted --login hint once.
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_FORCE_RC=5 MCP_FORCE_STDERR="MCP HTTP 401" \
  bash "$mcp_scripts/lawyer-preflight.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP41: OAuth HTTP 401 preflight exits 2" "$mcp_ec" 2
assert_output_contains "MCP42: OAuth HTTP 401 preflight keeps MCP stderr" "$mcp_out" "MCP HTTP 401"
printf -v mcp_quoted '%q' "$mcp_scripts/lawyer-mcp.py"
assert_output_contains "MCP43: OAuth HTTP 401 preflight appends shell-quoted --login" "$mcp_out" "python3 ${mcp_quoted} --login"

mcp_space="$mcp_root/dir with space"
mkdir -p "$mcp_space/scripts"
cp "$PLUGIN_ROOT"/scripts/*.sh "$mcp_space/scripts/"
cp "$mcp_scripts/lawyer-mcp.py" "$mcp_space/scripts/lawyer-mcp.py"
chmod +x "$mcp_space/scripts/lawyer-mcp.py"
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_FORCE_RC=5 MCP_FORCE_STDERR="MCP HTTP 401" \
  bash "$mcp_space/scripts/lawyer-preflight.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP44: spaced MCP client path preflight exits 2" "$mcp_ec" 2
assert_output_contains "MCP45: spaced path preflight keeps MCP HTTP 401" "$mcp_out" "MCP HTTP 401"
printf -v mcp_space_quoted '%q' "$mcp_space/scripts/lawyer-mcp.py"
assert_output_contains "MCP46: spaced path --login command is shell-quoted" "$mcp_out" "python3 ${mcp_space_quoted} --login"

mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_FORCE_RC=5 MCP_FORCE_STDERR="token invalid; run: python3 foo --login" \
  bash "$mcp_scripts/lawyer-preflight.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP48: stderr that already contains --login exits 2" "$mcp_ec" 2
mcp_login_count=$(printf '%s' "$mcp_out" | grep -o -- '--login' | wc -l | tr -d ' ')
assert_equals "MCP49: --login is not duplicated when stderr already includes it" "$mcp_login_count" "1"
assert_output_contains "MCP50: original --login hint is preserved" "$mcp_out" "python3 foo --login"

# A --login substring that is not a runnable "run: python3 … --login" hint is kept and the real hint is appended.
mcp_reset_logs; mcp_ec=0
mcp_out=$(cd "$mcp_proj" && mcp_run LAWYER_SOURCE=arikratt LAWYER_ARIKRATT_TOKEN_FILE="$mcp_tok" \
  MCP_FORCE_RC=5 MCP_FORCE_STDERR="HTTP 401; header --login rejected" \
  bash "$mcp_scripts/lawyer-preflight.sh" 2>&1) || mcp_ec=$?
assert_exit_code "MCP51: non-runnable --login substring preflight exits 2" "$mcp_ec" 2
assert_output_contains "MCP52: non-runnable --login stderr is preserved" "$mcp_out" "HTTP 401; header --login rejected"
assert_output_contains "MCP53: non-runnable --login stderr still appends shell-quoted --login" "$mcp_out" "python3 ${mcp_quoted} --login"

rm -rf "$mcp_root"
