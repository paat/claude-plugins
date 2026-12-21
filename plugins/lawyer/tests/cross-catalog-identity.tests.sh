# LAWYER_TEST_DATALAKE_SCOPE
_prev_lawyer_src_set="${LAWYER_SOURCE+x}"; _prev_lawyer_src="${LAWYER_SOURCE-}"
export LAWYER_SOURCE=datalake
# Sourced by run-tests.sh: Round 3 tribunal T-001, T-002, T-004 regression tests
# for datalake act identity verification (/graph + /redactions), cross-source
# transitions (arikratt -> datalake and missing act_id_source), legacy datalake
# cursor & dedupe preservation, and clearing expected_effective_date on ack.

test_cross_catalog_identity() {
  echo -e "\n${CYAN}Suite XCI: datalake act identity & legacy upgrade (Round 3 T-001/T-002/T-004)${NC}"
  local dir ec out url_log fp_dir
  dir=$(mktemp -d)
  mkdir -p "$dir/bin" "$dir/.startup/laws"
  url_log="$dir/urls.log"

  cat > "$dir/bin/curl" <<'MOCK'
#!/usr/bin/env bash
url="${@: -1}"
emit_code=0
for a in "$@"; do
  if [ "$a" = "-w" ] || [ "$a" = "--write-out" ]; then
    emit_code=1
  fi
done
[ -n "${XCI_URL_LOG:-}" ] && printf '%s\n' "$url" >> "$XCI_URL_LOG"
code=200
case "$url" in
  */api/v1/laws/*/graph)
    code="${XCI_GRAPH_CODE:-200}"
    if [ -n "${XCI_GRAPH_BODY:-}" ]; then
      body="$XCI_GRAPH_BODY"
    else
      body='{"act":{"id":30048,"rt_id":"153569","title":"Võlaõigusseadus","act_type":"seadus"}}'
    fi
    ;;
  */api/v1/laws/*/redactions)
    code="${XCI_REDACTIONS_CODE:-200}"
    if [ -n "${XCI_REDACTIONS_BODY:-}" ]; then
      body="$XCI_REDACTIONS_BODY"
    else
      body='{"redactions":[{"act_id":30048,"rt_id":"106032026010","global_id":"153569"}]}'
    fi
    ;;
  */api/v1/laws/*/citation*)
    code="${XCI_CITE_CODE:-200}"
    if [ -n "${XCI_CITE_BODY:-}" ]; then
      body="$XCI_CITE_BODY"
    else
      body='{"act_id":30048,"paragraph":"47","section":"1¹","text":"Verified VÕS §47 lg 1¹ text.","url":"https://www.riigiteataja.ee/akt/106032026010","status":"valid","in_force":true,"redaktsioon_date":"2026-03-01","next_redaktsioon_date":null}'
    fi
    ;;
  */api/v1/changes/feed*)
    code="${XCI_FEED_CODE:-200}"
    if [ -n "${XCI_FEED_BODY:-}" ]; then
      body="$XCI_FEED_BODY"
    else
      body='{"items":[],"total":0,"partial":false}'
    fi
    ;;
  *)
    echo "Unexpected mock URL: $url" >&2
    exit 99
    ;;
esac
if [ "$emit_code" = 1 ]; then
  printf '%s\n%s' "$body" "$code"
else
  printf '%s' "$body"
fi
MOCK
  chmod +x "$dir/bin/curl"

  # Helper to seed a registry entry
  xci_seed() {
    local rt_id="$1" act_src="$2" needs_review="$3" exp_eff="$4" feed_src="$5" change_json="$6"
    printf 'Original baseline text.\n' > "$dir/.startup/laws/vos-47.txt"
    jq -n \
      --arg rt "$rt_id" \
      --arg actsrc "$act_src" \
      --argjson nr "$needs_review" \
      --arg expeff "$exp_eff" \
      --arg fsrc "$feed_src" \
      --argjson chg "$change_json" '
      {
        version: 2,
        last_feed_check_at: "2026-09-01T00:00:00Z",
        entries: {
          "vos-47": ({
            act_id: 30048,
            rt_id: $rt,
            redaktsioon_id: "104052024010",
            redaktsioon_date: "2024-05-01",
            next_redaktsioon_date: null,
            status: "valid",
            expected_effective_date: (if $expeff == "" then null else $expeff end),
            act_title: "Võlaõigusseadus",
            act_type: "seadus",
            citation: "§ 47 lõige 1¹",
            citation_parts: {paragraph: "47", paragraph_qualifier: "", section: "1", section_qualifier: "1", point: "", point_qualifier: ""},
            rt_url: "https://www.riigiteataja.ee/akt/104052024010",
            registered_at: "2026-01-01T00:00:00Z",
            verified_at: "2026-01-01T00:00:00Z",
            registered_by: "lawyer",
            purpose: "test",
            needs_review: $nr,
            change_detected_at: (if $nr then "2026-12-01T00:00:00Z" else null end),
            change: $chg,
            gh_issue_url: null
          } + (if $actsrc == "" then {} else {act_id_source: $actsrc} end))
        }
      } + (if $fsrc == "" then {} else {last_feed_check_source: $fsrc} end)
    ' > "$dir/.startup/law-registry.json"
    : > "$url_log"
  }

  # --- Case 1 (T-001 negative): missing act_id_source + wrong rt_id=123456789,
  #     last_feed_check_source=arikratt, change.feed_source=arikratt, citation omits rt_id ---
  xci_seed "123456789" "" true "" "arikratt" '{"feed_event_id":9,"feed_source":"arikratt","type":"amendment","summary":"Changed","effective_date":null}'
  ec=0
  out=$(cd "$dir" && PATH="$dir/bin:$PATH" DATALAKE_URL="https://datalake.test" EST_DATALAKE_API_KEY="syn-key" \
    XCI_URL_LOG="$url_log" bash "$PLUGIN_ROOT/scripts/lawyer-ack.sh" vos-47 2>&1) || ec=$?
  assert_exit_code "XCI1: datalake ack fails closed on mismatched rt_id with missing act_id_source" "$ec" 1
  assert_json_field "XCI2: mismatched datalake ack preserves needs_review=true" "$dir/.startup/law-registry.json" '.entries["vos-47"].needs_review' "true"
  assert_equals "XCI3: mismatched datalake ack preserves original snapshot" "$(cat "$dir/.startup/laws/vos-47.txt")" "Original baseline text."
  assert_output_not_contains "XCI4: mismatched datalake ack never fetches /citation" "$(cat "$url_log")" "/citation"

  # Same mismatched entry under check (unflagged) and fixplan-collect (flagged) must also fail closed
  xci_seed "123456789" "" false "" "arikratt" 'null'
  ec=0
  out=$(cd "$dir" && PATH="$dir/bin:$PATH" DATALAKE_URL="https://datalake.test" EST_DATALAKE_API_KEY="syn-key" \
    XCI_URL_LOG="$url_log" bash "$PLUGIN_ROOT/scripts/lawyer-check.sh" 2>&1) || ec=$?
  assert_exit_code "XCI5: datalake check fails incomplete on mismatched uncertain-origin entry" "$ec" 1
  assert_output_not_contains "XCI6: mismatched datalake check never fetches /citation" "$(cat "$url_log")" "/citation"

  xci_seed "123456789" "" true "" "arikratt" '{"feed_event_id":9,"feed_source":"arikratt","type":"amendment","summary":"Changed","effective_date":null}'
  fp_dir=$(mktemp -d)
  ec=0
  out=$(cd "$dir" && PATH="$dir/bin:$PATH" DATALAKE_URL="https://datalake.test" EST_DATALAKE_API_KEY="syn-key" \
    XCI_URL_LOG="$url_log" bash "$PLUGIN_ROOT/scripts/lawyer-fixplan-collect.sh" "$fp_dir" 2>&1) || ec=$?
  assert_exit_code "XCI7: fixplan-collect completes while recording fetch_error on mismatch" "$ec" 0
  assert_json_field "XCI8: fixplan-collect does not return wrong act text" "$fp_dir/vos-47.json" '.new_text' ""
  assert_output_contains "XCI9: fixplan-collect records identity mismatch in fetch_error" "$(jq -r '.fetch_error // ""' "$fp_dir/vos-47.json")" "identity mismatch"
  rm -rf "$fp_dir"

  # --- Case 2 (T-001 positive + T-004): genuine same act_id=30048 across arikratt -> datalake ---
  xci_seed "153569" "arikratt" true "2026-06-01" "arikratt" '{"feed_event_id":9,"feed_source":"arikratt","type":"amendment","summary":"Changed","effective_date":null}'
  ec=0
  out=$(cd "$dir" && PATH="$dir/bin:$PATH" DATALAKE_URL="https://datalake.test" EST_DATALAKE_API_KEY="syn-key" \
    XCI_URL_LOG="$url_log" bash "$PLUGIN_ROOT/scripts/lawyer-ack.sh" vos-47 2>&1) || ec=$?
  assert_exit_code "XCI10: datalake ack succeeds on valid arikratt->datalake switch when /graph confirms rt_id" "$ec" 0
  assert_json_field "XCI11: verified datalake ack clears needs_review" "$dir/.startup/law-registry.json" '.entries["vos-47"].needs_review' "false"
  assert_json_field "XCI12: verified datalake ack clears expected_effective_date (T-004)" "$dir/.startup/law-registry.json" '.entries["vos-47"].expected_effective_date' "null"
  assert_json_field "XCI13: verified datalake ack updates act_id_source to active datalake" "$dir/.startup/law-registry.json" '.entries["vos-47"].act_id_source' "datalake:https://datalake.test"
  assert_equals "XCI14: verified datalake ack updates snapshot" "$(cat "$dir/.startup/laws/vos-47.txt")" "Verified VÕS §47 lg 1¹ text."

  # Also check unflagged entry with act_id_source=arikratt succeeds under datalake check when /graph matches
  xci_seed "153569" "arikratt" false "" "datalake:https://datalake.test" 'null'
  printf 'Verified VÕS §47 lg 1¹ text.\n' > "$dir/.startup/laws/vos-47.txt"
  jq '.entries["vos-47"].redaktsioon_id = "106032026010"' "$dir/.startup/law-registry.json" > "$dir/.startup/law-registry.json.tmp"
  mv "$dir/.startup/law-registry.json.tmp" "$dir/.startup/law-registry.json"
  ec=0
  out=$(cd "$dir" && PATH="$dir/bin:$PATH" DATALAKE_URL="https://datalake.test" EST_DATALAKE_API_KEY="syn-key" \
    XCI_URL_LOG="$url_log" bash "$PLUGIN_ROOT/scripts/lawyer-check.sh" 2>&1) || ec=$?
  assert_exit_code "XCI15: datalake check succeeds on matching arikratt->datalake entry" "$ec" 0
  assert_output_contains "XCI16: datalake check verified /graph before /citation" "$(cat "$url_log")" "/api/v1/laws/30048/graph"

  # --- Case 3 (T-001 positive legacy ID alias via /redactions) ---
  xci_seed "106032026010" "arikratt" true "" "arikratt" '{"type":"amendment"}'
  ec=0
  out=$(cd "$dir" && PATH="$dir/bin:$PATH" DATALAKE_URL="https://datalake.test" EST_DATALAKE_API_KEY="syn-key" \
    XCI_URL_LOG="$url_log" bash "$PLUGIN_ROOT/scripts/lawyer-ack.sh" vos-47 2>&1) || ec=$?
  assert_exit_code "XCI17: datalake ack binds legacy redaction ID alias via /redactions" "$ec" 0
  assert_output_contains "XCI18: legacy alias fallback queried /redactions" "$(cat "$url_log")" "/api/v1/laws/30048/redactions"
  assert_json_field "XCI19: legacy alias ack clears needs_review" "$dir/.startup/law-registry.json" '.entries["vos-47"].needs_review' "false"

  # --- Case 4 (T-001 negative: /graph errors & graph/citation consistency) ---
  xci_seed "153569" "arikratt" true "" "arikratt" '{"type":"amendment"}'
  ec=0
  out=$(cd "$dir" && PATH="$dir/bin:$PATH" DATALAKE_URL="https://datalake.test" EST_DATALAKE_API_KEY="syn-key" \
    XCI_URL_LOG="$url_log" XCI_GRAPH_CODE=500 bash "$PLUGIN_ROOT/scripts/lawyer-ack.sh" vos-47 2>&1) || ec=$?
  assert_exit_code "XCI20: datalake ack fails closed when /graph returns HTTP 500" "$ec" 1
  assert_equals "XCI21: HTTP 500 /graph preserves snapshot" "$(cat "$dir/.startup/laws/vos-47.txt")" "Original baseline text."

  xci_seed "153569" "arikratt" true "" "arikratt" '{"type":"amendment"}'
  ec=0
  out=$(cd "$dir" && PATH="$dir/bin:$PATH" DATALAKE_URL="https://datalake.test" EST_DATALAKE_API_KEY="syn-key" \
    XCI_URL_LOG="$url_log" XCI_GRAPH_BODY='{"act":{"id":99999,"rt_id":"153569","title":"Wrong","act_type":"seadus"}}' \
    bash "$PLUGIN_ROOT/scripts/lawyer-ack.sh" vos-47 2>&1) || ec=$?
  assert_exit_code "XCI22: datalake ack fails closed when /graph .act.id mismatches requested act_id" "$ec" 1

  xci_seed "153569" "arikratt" true "" "arikratt" '{"type":"amendment"}'
  ec=0
  out=$(cd "$dir" && PATH="$dir/bin:$PATH" DATALAKE_URL="https://datalake.test" EST_DATALAKE_API_KEY="syn-key" \
    XCI_URL_LOG="$url_log" XCI_CITE_BODY='{"act_id":99999,"paragraph":"47","section":"1¹","text":"Wrong text.","status":"valid","in_force":true}' \
    bash "$PLUGIN_ROOT/scripts/lawyer-ack.sh" vos-47 2>&1) || ec=$?
  assert_exit_code "XCI23: datalake ack fails closed when /citation .act_id mismatches /graph" "$ec" 1
  assert_equals "XCI24: mismatched citation .act_id preserves snapshot" "$(cat "$dir/.startup/laws/vos-47.txt")" "Original baseline text."

  xci_seed "153569" "arikratt" true "" "arikratt" '{"type":"amendment"}'
  ec=0
  out=$(cd "$dir" && PATH="$dir/bin:$PATH" DATALAKE_URL="https://datalake.test" EST_DATALAKE_API_KEY="syn-key" \
    XCI_URL_LOG="$url_log" XCI_CITE_BODY='{"act_id":30048,"rt_id":"999999","paragraph":"47","section":"1¹","text":"Wrong text.","status":"valid","in_force":true}' \
    bash "$PLUGIN_ROOT/scripts/lawyer-ack.sh" vos-47 2>&1) || ec=$?
  assert_exit_code "XCI25: datalake ack fails closed when /citation .rt_id mismatches /graph" "$ec" 1
  assert_equals "XCI26: mismatched citation .rt_id preserves snapshot" "$(cat "$dir/.startup/laws/vos-47.txt")" "Original baseline text."

  # --- Case 5 (T-002): Legacy datalake registry preserves cursor and dedupe on upgrade ---
  xci_seed "153569" "" true "" "" '{"feed_event_id":77,"type":"amendment","summary":"Legacy event 77","effective_date":"2026-10-01","previous":[{"feed_event_id":55,"type":"amendment","summary":"Legacy prev 55","effective_date":"2026-08-01"}]}'
  ec=0
  out=$(cd "$dir" && PATH="$dir/bin:$PATH" DATALAKE_URL="https://datalake.test" EST_DATALAKE_API_KEY="syn-key" \
    XCI_URL_LOG="$url_log" \
    XCI_FEED_BODY='{"items":[{"id":77,"rt_id":"153569","change_type":"amendment","detected_at":"2026-09-02T00:00:00Z","effective_date":"2026-10-01","description":"Replayed 77"},{"id":55,"rt_id":"153569","change_type":"amendment","detected_at":"2026-09-01T12:00:00Z","effective_date":"2026-08-01","description":"Replayed 55"}],"total":2,"partial":false}' \
    bash "$PLUGIN_ROOT/scripts/lawyer-check.sh" 2>&1) || ec=$?
  assert_exit_code "XCI27: legacy datalake upgrade check exits 0" "$ec" 0
  assert_output_contains "XCI28: legacy datalake check preserves stored cursor in since=" "$(cat "$url_log")" "since=2026-09-01T00:00:00Z"
  assert_json_field "XCI29: legacy datalake dedupe preserves change.feed_event_id=77 without re-applying" "$dir/.startup/law-registry.json" '.entries["vos-47"].change.summary' "Legacy event 77"
  assert_json_field "XCI30: legacy datalake dedupe preserves previous length=1 (no duplicate 55 or 77)" "$dir/.startup/law-registry.json" '.entries["vos-47"].change.previous | length' "1"
  assert_json_field "XCI31: legacy datalake upgrade records last_feed_check_source" "$dir/.startup/law-registry.json" '.last_feed_check_source' "datalake:https://datalake.test"

  # --- Case 6 (T-002 regression): /graph .act.global_id alias match resolves and persists canonical .act.rt_id ---
  xci_seed "104122026017" "arikratt" true "" "arikratt" '{"type":"amendment"}'
  ec=0
  out=$(cd "$dir" && PATH="$dir/bin:$PATH" DATALAKE_URL="https://datalake.test" EST_DATALAKE_API_KEY="syn-key" \
    XCI_URL_LOG="$url_log" \
    XCI_GRAPH_BODY='{"act":{"id":30048,"rt_id":"153569","global_id":"104122026017","title":"Võlaõigusseadus","act_type":"seadus"}}' \
    bash "$PLUGIN_ROOT/scripts/lawyer-ack.sh" vos-47 2>&1) || ec=$?
  assert_exit_code "XCI32: datalake ack succeeds on /graph .act.global_id alias match" "$ec" 0
  assert_json_field "XCI33: /graph .act.global_id alias ack persists canonical .act.rt_id" "$dir/.startup/law-registry.json" '.entries["vos-47"].rt_id' "153569"
  assert_json_field "XCI34: /graph .act.global_id alias ack clears needs_review" "$dir/.startup/law-registry.json" '.entries["vos-47"].needs_review' "false"
  assert_output_not_contains "XCI35: /graph .act.global_id alias match does not fall back to /redactions" "$(cat "$url_log")" "/redactions"

  rm -rf "$dir"
}

test_cross_catalog_identity

if [ -n "$_prev_lawyer_src_set" ]; then export LAWYER_SOURCE="$_prev_lawyer_src"; else unset LAWYER_SOURCE; fi
unset _prev_lawyer_src_set _prev_lawyer_src
