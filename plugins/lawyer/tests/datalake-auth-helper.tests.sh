# Sourced by run-tests.sh: concise with-datalake helper integration, host/flag
# allowlist guards, FD3 header delivery, test-integration.sh auto-helper, and
# offline hermeticity. Synthetic fixtures only.

echo -e "${CYAN}Suite DLA: datalake auth helper and credential safety${NC}"
dla_root=$(mktemp -d)
dla_bin="$dla_root/bin"
dla_nohelper_bin="$dla_root/nohelper-bin"
dla_proj="$dla_root/project"
mkdir -p "$dla_bin" "$dla_nohelper_bin" "$dla_proj"

for dla_tool in bash env jq python3 sed awk tail cat mktemp date dirname basename cmp tr wc mv rm mkdir sort grep head printf; do
  dla_src=$(command -v "$dla_tool" 2>/dev/null || true)
  [ -n "$dla_src" ] && ln -sf "$dla_src" "$dla_nohelper_bin/$dla_tool"
done

cat > "$dla_bin/curl" <<'SH'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$1" > "$DLA_FIRST_ARG"
printf '%s\n' "$*" >> "$DLA_CURL_ARGS"
hdr="" prev=""
for a in "$@"; do
  if [ "$prev" = "--header" ]; then
    case "$a" in @/dev/fd/*) hdr=$(cat "${a#@}") ;; @-) hdr=$(cat) ;; esac
  fi
  prev="$a"
done
printf '%s\n' "$hdr" >> "$DLA_CURL_HDRS"
url="${@: -1}" emit_code=0
for a in "$@"; do [ "$a" = "-w" ] || [ "$a" = "--write-out" ] && emit_code=1; done
case "$url" in
  */api/v1/health/ready) printf '200' ;;
  */api/v1/changes/feed?limit=1) printf '%s' "${DLA_AUTH_CODE:-200}" ;;
  */api/v1/changes/feed*)
    body='{"items":[{"id":1,"change_type":"amendment","act_title":"Test","rt_id":"100","detected_at":"2026-01-01T00:00:00Z","domains":["law"]}],"total":1,"partial":false}'
    [ "$emit_code" -eq 1 ] && printf '%s\n200' "$body" || printf '%s' "$body" ;;
  */api/v1/laws/search*) printf '{"items":[{"id":42,"rt_id":"100","title":"Test Act"}]}' ;;
  */api/v1/laws/43/graph) printf '{"act":{"id":43,"rt_id":"999","title":"Sample Act","act_type":"seadus"}}\n200' ;;
  */api/v1/laws/*/graph) printf '{"act":{"id":42,"rt_id":"100","title":"Test Act","act_type":"seadus"}}\n200' ;;
  */api/v1/laws/*/citation*) printf '{"status":"valid","in_force":true,"text":"Sample text","url":"https://www.riigiteataja.ee/akt/100"}\n200' ;;
  */api/v1/compliance/checklist) printf '{"detail":"missing"}\n422' ;;
  *) [ "$emit_code" -eq 1 ] && printf '{"ok":true}\n200' || printf '{"ok":true}' ;;
esac
SH
chmod +x "$dla_bin/curl"
ln -sf "$dla_bin/curl" "$dla_nohelper_bin/curl"

cat > "$dla_bin/with-datalake" <<'SH'
#!/usr/bin/env bash
set -eu
count=0; [ -f "$DLA_HELPER_HITS" ] && count=$(cat "$DLA_HELPER_HITS")
printf '%d\n' "$((count + 1))" > "$DLA_HELPER_HITS"
[ "${DLA_HELPER_FAIL:-0}" = "1" ] && { echo "with-datalake: synthetic error" >&2; exit 1; }
[ "${DLA_HELPER_NOKEY:-0}" = "1" ] && exec env -u EST_DATALAKE_API_KEY -u LAWYER_DATALAKE_HELPER_ACTIVE "$@"
exec env EST_DATALAKE_API_KEY="${DLA_SYNTHETIC_HELPER_KEY:-syn-helper-key}" "$@"
SH
chmod +x "$dla_bin/with-datalake"

dla_reset() { : > "$dla_root/args"; : > "$dla_root/hdrs"; : > "$dla_root/first"; printf '0\n' > "$dla_root/hits"; }
dla_env() {
  env -u EST_DATALAKE_API_KEY -u DATALAKE_URL -u LAWYER_DATALAKE_HELPER_ACTIVE -u LAWYER_SKIP_INTEGRATION LAWYER_SOURCE=datalake \
    DLA_FIRST_ARG="$dla_root/first" DLA_CURL_ARGS="$dla_root/args" \
    DLA_CURL_HDRS="$dla_root/hdrs" DLA_HELPER_HITS="$dla_root/hits" "$@"
}

# 1. Helper auto-use for exact hosted default + FD3 delivery + no secret leak
dla_reset; dla_ec=0
dla_out=$(cd "$dla_proj" && dla_env PATH="$dla_bin:$dla_nohelper_bin" DLA_SYNTHETIC_HELPER_KEY="syn-helper-01" \
  bash -c 'set -euo pipefail; source "$1/scripts/lawyer-common.sh"; body=$(lawyer_dl_curl --max-time 10 -s "$DATALAKE_URL/api/v1/laws/search?q=test&limit=1"); printf "parent=%s\n%s\n" "${EST_DATALAKE_API_KEY:-UNSET}" "$body"' _ "$PLUGIN_ROOT" 2>&1) || dla_ec=$?
assert_exit_code "DLA1: hosted default with helper succeeds" "$dla_ec" 0
assert_equals "DLA2: with-datalake invoked once" "$(cat "$dla_root/hits")" "1"
assert_equals "DLA3: curl receives -q first" "$(cat "$dla_root/first")" "-q"
assert_output_contains "DLA4: helper key sent via FD3 header" "$(cat "$dla_root/hdrs")" "X-API-Key: syn-helper-01"
assert_output_not_contains "DLA5: helper key never in curl argv" "$(cat "$dla_root/args")" "syn-helper-01"
assert_output_contains "DLA6: parent env keeps key unset" "$dla_out" "parent=UNSET"
assert_output_not_contains "DLA7: helper key never in output" "$dla_out" "syn-helper-01"

# 1b. Documented KOV search with -G --data-urlencode uses with-datalake on hosted default
dla_reset; dla_ec=0
dla_out=$(cd "$dla_proj" && dla_env PATH="$dla_bin:$dla_nohelper_bin" DLA_SYNTHETIC_HELPER_KEY="syn-kov-01" \
  bash -c 'set -euo pipefail; source "$1/scripts/lawyer-common.sh"; lawyer_dl_curl --max-time 30 -s -G --data-urlencode "q=reklaam" --data-urlencode "status=valid" --data-urlencode "municipality=Tallinn" "$DATALAKE_URL/api/v1/laws/search"' _ "$PLUGIN_ROOT" 2>&1) || dla_ec=$?
assert_exit_code "DLA7b: documented -G --data-urlencode KOV search succeeds" "$dla_ec" 0
assert_equals "DLA7c: -G KOV search invokes with-datalake once" "$(cat "$dla_root/hits")" "1"
assert_output_contains "DLA7d: -G KOV search sends helper key via FD3 header" "$(cat "$dla_root/hdrs")" "X-API-Key: syn-kov-01"
assert_output_not_contains "DLA7e: -G KOV search never leaks key in curl argv" "$(cat "$dla_root/args")" "syn-kov-01"

# 2. Preflight: helper ok, helper 401, helper error, absent helper, explicit precedence, keyless custom
dla_reset; dla_ec=0
dla_out=$(cd "$dla_proj" && dla_env PATH="$dla_bin:$dla_nohelper_bin" DLA_AUTH_CODE=200 DLA_SYNTHETIC_HELPER_KEY="syn-pf" bash "$PLUGIN_ROOT/scripts/lawyer-preflight.sh" 2>&1) || dla_ec=$?
assert_exit_code "DLA8: preflight succeeds via with-datalake" "$dla_ec" 0
assert_output_contains "DLA9: preflight reports with-datalake mode" "$dla_out" "lawyer preflight: ok (with-datalake)"
assert_equals "DLA10: preflight uses helper only for auth probe" "$(cat "$dla_root/hits")" "1"
assert_output_contains "DLA10b: preflight probes changes/feed?limit=1" "$(cat "$dla_root/args")" "/api/v1/changes/feed?limit=1"
assert_output_not_contains "DLA10c: preflight avoids laws/search" "$(cat "$dla_root/args")" "/api/v1/laws/search"
assert_output_not_contains "DLA11: preflight never echoes helper key" "$dla_out" "syn-pf"

dla_reset; dla_ec=0
dla_out=$(cd "$dla_proj" && dla_env PATH="$dla_bin:$dla_nohelper_bin" DLA_AUTH_CODE=000 bash "$PLUGIN_ROOT/scripts/lawyer-preflight.sh" 2>&1) || dla_ec=$?
assert_exit_code "DLA11b: preflight HTTP 000 exits 2" "$dla_ec" 2
assert_output_contains "DLA11c: preflight HTTP 000 classifies transport failure" "$dla_out" "transport failure"
assert_output_not_contains "DLA11d: preflight HTTP 000 does not blame authentication" "$dla_out" "authentication"

dla_reset; dla_ec=0
dla_out=$(cd "$dla_proj" && dla_env PATH="$dla_bin:$dla_nohelper_bin" DLA_AUTH_CODE=401 bash "$PLUGIN_ROOT/scripts/lawyer-preflight.sh" 2>&1) || dla_ec=$?
assert_exit_code "DLA12: preflight 401 via helper exits 2" "$dla_ec" 2
assert_output_contains "DLA13: preflight 401 names with-datalake" "$dla_out" "datalake authentication via with-datalake failed (HTTP 401)"

dla_reset; dla_ec=0
dla_out=$(cd "$dla_proj" && dla_env PATH="$dla_bin:$dla_nohelper_bin" DLA_HELPER_FAIL=1 bash "$PLUGIN_ROOT/scripts/lawyer-preflight.sh" 2>&1) || dla_ec=$?
assert_exit_code "DLA14: preflight fails closed on helper error" "$dla_ec" 2

dla_reset; dla_ec=0
dla_out=$(cd "$dla_proj" && dla_env PATH="$dla_nohelper_bin" DLA_AUTH_CODE=401 bash "$PLUGIN_ROOT/scripts/lawyer-preflight.sh" 2>&1) || dla_ec=$?
assert_exit_code "DLA15: preflight without key or helper exits 2" "$dla_ec" 2
assert_output_contains "DLA16: missing auth mentions key and with-datalake" "$dla_out" "requires EST_DATALAKE_API_KEY or with-datalake on PATH"

dla_reset; dla_ec=0
dla_out=$(cd "$dla_proj" && dla_env EST_DATALAKE_API_KEY="syn-explicit" PATH="$dla_bin:$dla_nohelper_bin" DLA_AUTH_CODE=200 bash "$PLUGIN_ROOT/scripts/lawyer-preflight.sh" 2>&1) || dla_ec=$?
assert_exit_code "DLA17: explicit key succeeds with helper present" "$dla_ec" 0
assert_output_contains "DLA18: explicit key reports API key mode" "$dla_out" "lawyer preflight: ok (API key)"
assert_equals "DLA19: explicit key skips with-datalake" "$(cat "$dla_root/hits")" "0"
assert_output_contains "DLA20: explicit key sent via FD3 header" "$(cat "$dla_root/hdrs")" "X-API-Key: syn-explicit"

dla_reset; dla_ec=0
dla_out=$(cd "$dla_proj" && dla_env DATALAKE_URL="https://custom-datalake.example" PATH="$dla_bin:$dla_nohelper_bin" DLA_AUTH_CODE=200 bash "$PLUGIN_ROOT/scripts/lawyer-preflight.sh" 2>&1) || dla_ec=$?
assert_exit_code "DLA21: keyless custom DATALAKE_URL passes preflight" "$dla_ec" 0
assert_equals "DLA22: custom DATALAKE_URL never invokes with-datalake" "$(cat "$dla_root/hits")" "0"

# 3. Lookalike bases, disallowed flags, redirects, multi-URLs never invoke helper
dla_guard_fail=0
for dla_bad_base in "https://datalake.r-53.com.evil.example" "http://datalake.r-53.com" "https://datalake.r-53.com:8443" "https://datalake.r-53.com/" "https://datalake.r-53.com@evil.example"; do
  dla_reset
  (cd "$dla_proj" && dla_env DATALAKE_URL="$dla_bad_base" PATH="$dla_bin:$dla_nohelper_bin" \
    bash -c 'source "$1/scripts/lawyer-common.sh"; lawyer_dl_curl -s "$DATALAKE_URL/api/v1/laws/search?q=x"' _ "$PLUGIN_ROOT" >/dev/null 2>&1) || true
  [ "$(cat "$dla_root/hits")" = "0" ] && ! grep -qF "X-API-Key" "$dla_root/hdrs" || dla_guard_fail=1
done
assert_equals "DLA23: lookalike/non-exact DATALAKE_URL never invokes with-datalake" "$dla_guard_fail" "0"

dla_flag_fail=0
for dla_case in \
  "-s https://evil.example/api/v1/laws/search" \
  "-s https://datalake.r-53.com/api/v1/laws/search https://evil.example/steal" \
  "-s -L https://datalake.r-53.com/api/v1/laws/search" \
  "-sL https://datalake.r-53.com/api/v1/laws/search" \
  "-s --location https://datalake.r-53.com/api/v1/laws/search" \
  "-s -K /dev/null https://datalake.r-53.com/api/v1/laws/search" \
  "-s --next https://datalake.r-53.com/api/v1/laws/search" \
  "-s --resolve datalake.r-53.com:443:127.0.0.1 https://datalake.r-53.com/api/v1/laws/search" \
  "-s -v https://datalake.r-53.com/api/v1/laws/search" \
  "-s -x http://127.0.0.1:8080 https://datalake.r-53.com/api/v1/laws/search"; do
  dla_reset
  # shellcheck disable=SC2086
  (cd "$dla_proj" && dla_env PATH="$dla_bin:$dla_nohelper_bin" \
    bash -c 'source "$1/scripts/lawyer-common.sh"; shift; lawyer_dl_curl "$@"' _ "$PLUGIN_ROOT" $dla_case >/dev/null 2>&1) || true
  [ "$(cat "$dla_root/hits")" = "0" ] && ! grep -qF "X-API-Key" "$dla_root/hdrs" || dla_flag_fail=1
done
assert_equals "DLA24: redirects/multi-URL/unallowlisted flags never invoke with-datalake" "$dla_flag_fail" "0"

# 4. Real curl loopback: -q ignores .curlrc redirect, FD3 key coexists with stdin POST body
dla_loop_out=$(python3 - "$PLUGIN_ROOT" "$dla_root" <<'PY'
import http.server, threading, subprocess, os, sys
plugin_root, work = sys.argv[1], sys.argv[2]
state = {"target_hits": 0, "post_key": None, "post_body": None}
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/redir":
            self.send_response(302)
            self.send_header("Location", f"http://127.0.0.1:{self.server.server_address[1]}/target")
            self.end_headers()
        else:
            state["target_hits"] += 1; self.send_response(200); self.end_headers(); self.wfile.write(b"redir")
    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        state["post_key"] = self.headers.get("X-API-Key")
        state["post_body"] = self.rfile.read(n).decode()
        self.send_response(200); self.end_headers(); self.wfile.write(b"ok-post")
    def log_message(self, *args): pass
srv = http.server.HTTPServer(("127.0.0.1", 0), H)
port = srv.server_address[1]
threading.Thread(target=srv.serve_forever, daemon=True).start()
ch = os.path.join(work, "curlhome"); os.makedirs(ch, exist_ok=True)
open(os.path.join(ch, ".curlrc"), "w").write("location\n")
env = {**os.environ, "CURL_HOME": ch, "EST_DATALAKE_API_KEY": "syn-loop-key", "DATALAKE_URL": f"http://127.0.0.1:{port}"}
env["LAWYER_SOURCE"] = "datalake"
p1 = subprocess.run(["bash", "-c", 'source "$1/scripts/lawyer-common.sh"; lawyer_dl_curl -s -o /dev/null -w "%{http_code}" "$2"', "_", plugin_root, f"http://127.0.0.1:{port}/redir"], env=env, text=True, capture_output=True, check=True)
p2 = subprocess.run(["bash", "-c", 'source "$1/scripts/lawyer-common.sh"; lawyer_dl_curl -s -X POST -H "Content-Type: application/json" --data-binary @- "$2"', "_", plugin_root, f"http://127.0.0.1:{port}/rag"], input='{"q":"x"}', env=env, text=True, capture_output=True, check=True)
srv.shutdown()
print(f"redir={p1.stdout.strip()} hits={state['target_hits']} post={p2.stdout.strip()} key={state['post_key']} body={state['post_body']}")
PY
)
assert_output_contains "DLA25: real curl -q ignores .curlrc and does not follow 302" "$dla_loop_out" "redir=302 hits=0"
assert_output_contains "DLA26: real curl sends FD3 X-API-Key alongside stdin POST body" "$dla_loop_out" 'post=ok-post key=syn-loop-key body={"q":"x"}'

# 5. No recursive helper retry + newline-in-key fail-closed
dla_reset; dla_ec=0
(cd "$dla_proj" && dla_env PATH="$dla_bin:$dla_nohelper_bin" DLA_HELPER_NOKEY=1 \
  bash -c 'source "$1/scripts/lawyer-common.sh"; lawyer_dl_curl -s "$DATALAKE_URL/api/v1/laws/search?q=x"' _ "$PLUGIN_ROOT" >/dev/null 2>&1) || dla_ec=$?
assert_equals "DLA27: keyless helper invoked once (no recursion)" "$(cat "$dla_root/hits")" "1"

dla_reset; dla_ec=0
dla_out=$(cd "$dla_proj" && dla_env EST_DATALAKE_API_KEY=$'syn-bad\nX-Inject: 1' PATH="$dla_nohelper_bin" \
  bash -c 'source "$1/scripts/lawyer-common.sh"; lawyer_dl_curl -s "$DATALAKE_URL/api/v1/laws/search?q=x"' _ "$PLUGIN_ROOT" 2>&1) || dla_ec=$?
assert_exit_code "DLA28: newline in API key fails closed" "$dla_ec" 1
assert_output_not_contains "DLA29: rejected API key is never echoed" "$dla_out" "syn-bad"

# 6. test-integration.sh (helper / skip / explicit / custom) + lawyer-check.sh + harness hermeticity
dla_reset; dla_ec=0
dla_out=$(dla_env PATH="$dla_bin:$dla_nohelper_bin" DLA_SYNTHETIC_HELPER_KEY="syn-int-k" bash "$PLUGIN_ROOT/tests/test-integration.sh" 2>&1) || dla_ec=$?
assert_exit_code "DLA30: direct test-integration runs via with-datalake" "$dla_ec" 0
assert_equals "DLA31: test-integration invokes helper for 5 auth endpoints" "$(cat "$dla_root/hits")" "5"
assert_output_not_contains "DLA32: test-integration never prints key" "$dla_out" "syn-int-k"

dla_reset; dla_ec=0
dla_out=$(dla_env PATH="$dla_nohelper_bin" bash "$PLUGIN_ROOT/tests/test-integration.sh" 2>&1) || dla_ec=$?
assert_exit_code "DLA33: direct test-integration without key/helper skips" "$dla_ec" 0
assert_output_contains "DLA34: skipped test-integration prints SKIP" "$dla_out" "SKIP: test-integration"

dla_reset; dla_ec=0
dla_out=$(dla_env DATALAKE_URL="https://custom-keyless.example" PATH="$dla_bin:$dla_nohelper_bin" bash "$PLUGIN_ROOT/tests/test-integration.sh" 2>&1) || dla_ec=$?
assert_exit_code "DLA35: direct test-integration supports keyless custom URL" "$dla_ec" 0
assert_equals "DLA36: keyless custom test-integration skips helper" "$(cat "$dla_root/hits")" "0"

dla_reset
mkdir -p "$dla_proj/.startup/laws"
printf 'Sample text\n' > "$dla_proj/.startup/laws/sample.txt"
cat > "$dla_proj/.startup/law-registry.json" <<'JSON'
{"version":2,"last_feed_check_at":"2026-01-01T00:00:00Z","entries":{"sample":{"act_id":43,"act_id_source":"datalake:https://datalake.r-53.com","rt_id":"999","citation":"§ 1","citation_parts":{"paragraph":"1","paragraph_qualifier":"","section":"","section_qualifier":"","point":"","point_qualifier":""},"status":"valid","needs_review":false,"gh_issue_url":null}}}
JSON
dla_ec=0
(cd "$dla_proj" && dla_env PATH="$dla_bin:$dla_nohelper_bin" bash "$PLUGIN_ROOT/scripts/lawyer-check.sh" >/dev/null 2>&1) || dla_ec=$?
assert_exit_code "DLA37: lawyer-check succeeds via with-datalake" "$dla_ec" 0
assert_equals "DLA38: lawyer-check invokes helper for feed and citation" "$(cat "$dla_root/hits")" "2"

dla_trap="$dla_root/trap-bin"; mkdir -p "$dla_trap"
printf '#!/usr/bin/env bash\nprintf hit > "$DLA_TRAP_CANARY"\nexit 99\n' > "$dla_trap/with-datalake"
chmod +x "$dla_trap/with-datalake"
dla_ec=0
(dla_env PATH="$dla_trap:$PATH" DLA_TRAP_CANARY="$dla_root/trap-canary" bash "$PLUGIN_ROOT/tests/harness.sh" >/dev/null 2>&1) || dla_ec=$?
assert_exit_code "DLA39: offline harness passes with trap with-datalake on PATH" "$dla_ec" 0
assert_equals "DLA40: offline harness never invokes with-datalake" "$([ -e "$dla_root/trap-canary" ] && echo hit || echo clean)" "clean"

rm -rf "$dla_root"
