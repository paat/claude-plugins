# LAWYER_TEST_DATALAKE_SCOPE
_prev_lawyer_src_set="${LAWYER_SOURCE+x}"; _prev_lawyer_src="${LAWYER_SOURCE-}"
export LAWYER_SOURCE=datalake
# Legacy v2 entries whose citation_parts predate qualifier fields (#593): the real
# registered-entry builder must recover qualifiers from the citation or refuse.
legacy_fixture() {
  mkdir -p "$1/bin" "$1/.startup/laws"
  cat > "$1/bin/curl" <<'MOCK'
#!/usr/bin/env bash
url="${@: -1}"
case "$url" in
  */graph*) body='{"act":{"id":123,"rt_id":"456","title":"Sample law","act_type":"seadus"}}' ;;
  */citation*) printf '%s\n' "$url" >> "$LEGACY_URL_LOG"
    body='{"text":"Verified replacement text.","status":"valid","in_force":true}' ;;
  */changes/feed*) body='{"items":[],"total":0,"partial":false}' ;;
  *) echo "Unexpected mock URL: $url" >&2; exit 99 ;;
esac
printf '%s' "$body"
for arg in "$@"; do
  [ "$arg" = -w ] && { printf '\n200'; break; }
done
MOCK
  chmod +x "$1/bin/curl"
  jq -n --arg c "$2" --argjson p "$3" --argjson flag "$4" '{version:2,last_feed_check_at:"2020-01-01T00:00:00Z",entries:{"sample-law":{
    act_id:123,rt_id:"456",citation:$c,citation_parts:$p,needs_review:$flag,status:"valid",gh_issue_url:null}}}' \
    > "$1/.startup/law-registry.json"
  printf 'OLD SNAPSHOT\n' > "$1/.startup/laws/sample-law.txt"
  : > "$1/urls"
}

# legacy_run <action> <citation> <parts-json> → legacy_rc, legacy_url, legacy_msg
legacy_run() {
  local flag=true
  [ "$1" = check ] && flag=false
  legacy_fixture "$legacy_dir" "$2" "$3" "$flag"
  legacy_before=$(jq -cS '.entries' "$legacy_dir/.startup/law-registry.json")
  local -a args=()
  [ "$1" = ack ] && args=(sample-law)
  legacy_rc=0
  (cd "$legacy_dir" && PATH="$legacy_dir/bin:$PATH" EST_DATALAKE_API_KEY=synthetic-key LEGACY_URL_LOG="$legacy_dir/urls" \
    bash "$PLUGIN_ROOT/scripts/lawyer-$1.sh" "${args[@]}") > "$legacy_dir/out" 2>&1 || legacy_rc=$?
  legacy_url=$(cat "$legacy_dir/urls")
  legacy_msg=$(cat "$legacy_dir/out")
}

test_legacy_citation() {
  echo -e "\n${CYAN}Suite: legacy v2 citation_parts reconciliation (#593)${NC}"
  local legacy_dir legacy_rc legacy_url legacy_msg legacy_before name cit parts want action ok
  legacy_dir=$(mktemp -d)
  local base='https://datalake.r-53.com/api/v1/laws/123/citation?'
  # name | citation | stored citation_parts | expected query
  while IFS='|' read -r name cit parts want; do
    for action in ack ack-all check; do
      legacy_run "$action" "$cit" "$parts"
      ok=0
      [ "$legacy_rc" -eq 0 ] || ok=1
      [ "$legacy_url" = "$base$want" ] || ok=1
      if [ "$action" != check ]; then
        jq -e '.entries["sample-law"].needs_review == false' "$legacy_dir/.startup/law-registry.json" >/dev/null || ok=1
        [ "$(cat "$legacy_dir/.startup/laws/sample-law.txt")" = 'Verified replacement text.' ] || ok=1
      fi
      record "legacy $name / $action: fetches $want" "$ok" "exit=$legacy_rc url=$legacy_url; $legacy_msg"
    done
  done <<'CASES'
section qualifier recovered|§ 14 lõige 1¹|{"paragraph":"14","section":"1"}|paragraph=14&section=1%C2%B9
paragraph qualifier recovered|§ 14¹ lõige 2|{"paragraph":"14","section":"2"}|paragraph=14%C2%B9&section=2
point qualifier recovered|§ 53 lõige 4 punkt 7¹|{"paragraph":"53","section":"4","point":"7"}|paragraph=53&section=4&point=7%C2%B9
narrow point qualifier recovered|§ 3¹ lg 1 p 2¹|{"paragraph":"3","section":"1","point":"2"}|paragraph=3%C2%B9&section=1&point=2%C2%B9
modern superscript entry|§ 14 lõige 1¹|{"paragraph":"14","paragraph_qualifier":"","section":"1","section_qualifier":"1","point":"","point_qualifier":""}|paragraph=14&section=1%C2%B9
legacy plain entry|§ 14 lõige 1|{"paragraph":"14","section":"1"}|paragraph=14&section=1
modern plain entry|§ 10 lõige 1 punkt 3|{"paragraph":"10","paragraph_qualifier":"","section":"1","section_qualifier":"","point":"3","point_qualifier":""}|paragraph=10&section=1&point=3
legacy compact selector entry|§ 12 lg1 punkt3|{"paragraph":"12","section":"1","point":"3"}|paragraph=12&section=1&point=3
legacy act-prefix entry|VÕS § 12 lg 1 punkt 3|{"paragraph":"12","section":"1","point":"3"}|paragraph=12&section=1&point=3
CASES

  while IFS='|' read -r name cit parts; do
    for action in ack ack-all check; do
      legacy_run "$action" "$cit" "$parts"
      ok=0
      [ "$legacy_rc" -ne 0 ] || ok=1
      [ -z "$legacy_url" ] || ok=1
      [ "$(jq -cS '.entries' "$legacy_dir/.startup/law-registry.json")" = "$legacy_before" ] || ok=1
      [ "$(cat "$legacy_dir/.startup/laws/sample-law.txt")" = 'OLD SNAPSHOT' ] || ok=1
      [[ "$legacy_msg" == *sample-law* && "$legacy_msg" == *re-register* ]] || ok=1
      [ "$action" != check ] || [[ "$legacy_msg" == *WARNING*incomplete* ]] || ok=1
      record "legacy $name / $action: refuses, no fetch, entry and snapshot kept" "$ok" "exit=$legacy_rc url=$legacy_url; $legacy_msg"
    done
  done <<'CASES'
explicit empty qualifier conflicts|§ 14 lõige 1¹|{"paragraph":"14","paragraph_qualifier":"","section":"1","section_qualifier":"","point":"","point_qualifier":""}
qualifier value conflicts|§ 14 lõige 1¹|{"paragraph":"14","section":"1","section_qualifier":"2"}
section base conflicts|§ 14 lõige 1¹|{"paragraph":"14","section":"2"}
section missing from parts|§ 14 lõige 1¹|{"paragraph":"14"}
legacy dropped point (empty point)|§ 3¹ lg 1 p 2|{"paragraph":"3","paragraph_qualifier":"1","section":"1","section_qualifier":"","point":"","point_qualifier":""}
legacy dropped point with superscript|§ 3¹ lg 1 p 2¹|{"paragraph":"3","paragraph_qualifier":"1","section":"1","section_qualifier":"","point":"","point_qualifier":""}
legacy dropped point (p. omitted)|§ 3¹ lg. 1 p. 2|{"paragraph":"3","section":"1"}
legacy dropped point (inflected punkti)|§ 3¹ lõike 1 punkti 2|{"paragraph":"3","paragraph_qualifier":"1","section":"1","section_qualifier":"","point":"","point_qualifier":""}
unsupported alapunkt citation|§ 3¹ lg 1 p 2 alapunkt 1|{"paragraph":"3","paragraph_qualifier":"1","section":"1","section_qualifier":"","point":"2","point_qualifier":""}
unparseable citation|lõige 1¹|{"paragraph":"14","section":"1"}
CASES

  # Registration: narrow point syntax, superscripts, and fail-closed rejections.
  local reg_dir reg_rc reg_url reg_msg reg_parts want_parts
  while IFS='|' read -r name cit want_url want_parts; do
    reg_dir=$(mktemp -d)
    legacy_fixture "$reg_dir" "§ 1" '{"paragraph":"1"}' false
    rm -f "$reg_dir/.startup/law-registry.json" "$reg_dir/.startup/laws/sample-law.txt"
    reg_rc=0
    (cd "$reg_dir" && PATH="$reg_dir/bin:$PATH" EST_DATALAKE_API_KEY=synthetic-key LEGACY_URL_LOG="$reg_dir/urls" \
      bash "$PLUGIN_ROOT/scripts/lawyer-register.sh" narrow-law 123 "$cit" "Synthetic test purpose") > "$reg_dir/out" 2>&1 || reg_rc=$?
    reg_url=$(cat "$reg_dir/urls")
    reg_msg=$(cat "$reg_dir/out")
    reg_parts=$(jq -r '.entries["narrow-law"].citation_parts | [.paragraph,.paragraph_qualifier,.section,.section_qualifier,.point,.point_qualifier] | join("|")' "$reg_dir/.startup/law-registry.json" 2>/dev/null || echo "")
    ok=0
    [ "$reg_rc" -eq 0 ] || ok=1
    [ "$reg_url" = "$base$want_url" ] || ok=1
    [ "$reg_parts" = "$want_parts" ] || ok=1
    [ "$(cat "$reg_dir/.startup/laws/narrow-law.txt" 2>/dev/null || true)" = 'Verified replacement text.' ] || ok=1
    record "register $name: fetches $want_url and stores $want_parts" "$ok" "exit=$reg_rc url=$reg_url parts=$reg_parts; $reg_msg"
    rm -rf "$reg_dir"
  done <<'CASES'
lg + p|§ 3¹ lg 1 p 2|paragraph=3%C2%B9&section=1&point=2|3|1|1||2|
lg + p with superscript|§ 3¹ lg 1 p 2¹|paragraph=3%C2%B9&section=1&point=2%C2%B9|3|1|1||2|1
lg. + p.|§ 3¹ lg. 1 p. 2|paragraph=3%C2%B9&section=1&point=2|3|1|1||2|
lõike + punkti|§ 3¹ lõike 1 punkti 2|paragraph=3%C2%B9&section=1&point=2|3|1|1||2|
compact lg1 + punkt3|§ 12 lg1 punkt3|paragraph=12&section=1&point=3|12||1||3|
compact p2|§ 3¹ lg 1 p2|paragraph=3%C2%B9&section=1&point=2|3|1|1||2|
act abbreviation prefix|VÕS § 12 lg 1 punkt 3|paragraph=12&section=1&point=3|12||1||3|
CASES

  # NBSP (U+00A0) and NNBSP (U+202F) citation registration and legacy reconciliation.
  local nbsp_cit nnbsp_cit
  nbsp_cit=$'§\u00a012\u00a0lg\u00a01\u00a0punkt\u00a03'
  nnbsp_cit=$'§\u202f12\u202flg\u202f1\u202fpunkt\u202f3'
  for cit in "$nbsp_cit" "$nnbsp_cit"; do
    legacy_run check "$cit" '{"paragraph":"12","section":"1","point":"3"}'
    ok=0
    [ "$legacy_rc" -eq 0 ] || ok=1
    [ "$legacy_url" = "${base}paragraph=12&section=1&point=3" ] || ok=1
    record "legacy Unicode space / check: fetches paragraph=12&section=1&point=3" "$ok" "exit=$legacy_rc url=$legacy_url; $legacy_msg"
    reg_dir=$(mktemp -d)
    legacy_fixture "$reg_dir" "§ 1" '{"paragraph":"1"}' false
    rm -f "$reg_dir/.startup/law-registry.json" "$reg_dir/.startup/laws/sample-law.txt"
    reg_rc=0
    (cd "$reg_dir" && PATH="$reg_dir/bin:$PATH" EST_DATALAKE_API_KEY=synthetic-key LEGACY_URL_LOG="$reg_dir/urls" \
      bash "$PLUGIN_ROOT/scripts/lawyer-register.sh" unicode-law 123 "$cit" "Synthetic test purpose") > "$reg_dir/out" 2>&1 || reg_rc=$?
    reg_url=$(cat "$reg_dir/urls")
    reg_msg=$(cat "$reg_dir/out")
    reg_parts=$(jq -r '.entries["unicode-law"].citation_parts | [.paragraph,.paragraph_qualifier,.section,.section_qualifier,.point,.point_qualifier] | join("|")' "$reg_dir/.startup/law-registry.json" 2>/dev/null || echo "")
    ok=0
    [ "$reg_rc" -eq 0 ] || ok=1
    [ "$reg_url" = "${base}paragraph=12&section=1&point=3" ] || ok=1
    [ "$reg_parts" = "12||1||3|" ] || ok=1
    record "register Unicode space: fetches paragraph=12&section=1&point=3 and stores 12||1||3|" "$ok" "exit=$reg_rc url=$reg_url parts=$reg_parts; $reg_msg"
    rm -rf "$reg_dir"
  done

  while IFS='|' read -r name cit; do
    reg_dir=$(mktemp -d)
    legacy_fixture "$reg_dir" "§ 1" '{"paragraph":"1"}' false
    rm -f "$reg_dir/.startup/law-registry.json" "$reg_dir/.startup/laws/sample-law.txt"
    reg_rc=0
    (cd "$reg_dir" && PATH="$reg_dir/bin:$PATH" EST_DATALAKE_API_KEY=synthetic-key LEGACY_URL_LOG="$reg_dir/urls" \
      bash "$PLUGIN_ROOT/scripts/lawyer-register.sh" bad-law 123 "$cit" "Synthetic test purpose") > "$reg_dir/out" 2>&1 || reg_rc=$?
    reg_url=$(cat "$reg_dir/urls")
    reg_msg=$(cat "$reg_dir/out")
    ok=0
    [ "$reg_rc" -ne 0 ] || ok=1
    [ -z "$reg_url" ] || ok=1
    [ ! -f "$reg_dir/.startup/law-registry.json" ] || ok=1
    [ ! -f "$reg_dir/.startup/laws/bad-law.txt" ] || ok=1
    record "register rejects $name: fail-closed, no fetch, no state" "$ok" "exit=$reg_rc url=$reg_url; $reg_msg"
    rm -rf "$reg_dir"
  done <<'CASES'
missing point coordinate|§ 3¹ lg 1 p
point range|§ 3¹ lg 1 p 2-4
compound point list|§ 3¹ lg 1 p 2, 3
alapunkt selector|§ 3¹ lg 1 p 2 alapunkt 1
missing pre-keyword boundary|§ 3¹ lg1p2
selector before paragraph|p 1 § 2
prose prefix|see VÕS § 12 lg 1
CASES

  # Direct parser unit matrix: narrow syntax, inflections, superscripts, fail-closed edge cases.
  local got want_p
  while IFS=';' read -r name cit want_p; do
    got=$(bash -c 'source "$1/scripts/lawyer-common.sh"; lawyer_parse_citation "$2"' _ "$PLUGIN_ROOT" "$cit")
    assert_equals "parse $name ($cit)" "$got" "$want_p"
  done <<'CASES'
narrow lg + p;§ 3¹ lg 1 p 2;3|1|1||2|
narrow lg + p superscript;§ 3¹ lg 1 p 2¹;3|1|1||2|1
dotted lg. + p.;§ 3¹ lg. 1 p. 2;3|1|1||2|
dotted compact lg.1 p.2;§ 3¹ lg.1 p.2;3|1|1||2|
compact lg1 punkt3;§ 12 lg1 punkt3;12||1||3|
compact lõige1 punkt3;§ 12 lõige1 punkt3;12||1||3|
compact lg 1 p2;§ 3¹ lg 1 p2;3|1|1||2|
compact lg1 p2 superscript;§ 3¹ lg1 p2¹;3|1|1||2|1
compact punkt2;§ 3¹ lg 1 punkt2;3|1|1||2|
act acronym prefix VÕS;VÕS § 12 lg 1 punkt 3;12||1||3|
act mixed-case prefix TsÜS;TsÜS § 68 lg 1;68||1|||
act single-word name prefix;Võlaõigusseadus § 12 lg 1;12||1|||
inflected lõike + punkti;§ 3¹ lõike 1 punkti 2;3|1|1||2|
inflected lõikes + punktis;§ 3¹ lõikes 1 punktis 2¹;3|1|1||2|1
inflected lõiget + punkt;§ 10 lõiget 1 punkt 3;10||1||3|
ASCII loike + punkti;§ 3¹ loike 1 punkti 2;3|1|1||2|
paragraph + point without section;§ 3¹ p 2¹;3|1|||2|1
case-insensitive keywords;§ 3¹ LG 1 P. 2;3|1|1||2|
multi-digit superscripts;§ 3¹² lg 1² p 2³⁴;3|12|1|2|2|34
reject empty;;|||||
reject missing paragraph;lõige 1;|||||
reject missing paragraph number;§;|||||
reject missing section coordinate;§ 3¹ lg;|||||
reject missing dotted section coordinate;§ 3¹ lg.;|||||
reject missing point coordinate;§ 3¹ lg 1 p;|||||
reject missing dotted point coordinate;§ 3¹ lg 1 p.;|||||
reject missing punkt coordinate;§ 3¹ lg 1 punkt;|||||
reject point hyphen range;§ 3¹ lg 1 p 2-4;|||||
reject point en-dash range;§ 3¹ lg 1 p 2–4;|||||
reject section range;§ 3¹ lg 1-2;|||||
reject paragraph range;§ 3-5;|||||
reject comma point list;§ 3¹ lg 1 p 2, 3;|||||
reject ja point list;§ 3¹ lg 1 p 2 ja 3;|||||
reject plural punktid;§ 3¹ lg 1 punktid 2 ja 3;|||||
reject plural lõiked;§ 3¹ lõiked 1 ja 2;|||||
reject plural pp;§ 3¹ lg 1 pp 2;|||||
reject plural punkte;§ 3¹ lg 1 punkte 2;|||||
reject alapunkt after point;§ 3¹ lg 1 p 2 alapunkt 1;|||||
reject ap after point;§ 3¹ lg 1 p 2 ap 1;|||||
reject ap. after point;§ 3¹ lg 1 p 2 ap. 1;|||||
reject alapunkt without point;§ 3¹ lg 1 alapunkt 2;|||||
reject lause selector;§ 3¹ lg 1 p 2 lause 1;|||||
reject trailing subpoint letter;§ 3¹ lg 1 p 2¹ a;|||||
reject missing pre-keyword space (lg1p2);§ 3¹ lg1p2;|||||
reject missing pre-keyword space (12lg1);§ 12lg1;|||||
reject alg false match;§ 3¹ alg 1;|||||
reject selector coordinate before §;p 1 § 2;|||||
reject lg coordinate before §;lg 1 § 2;|||||
reject selector keyword prefix lg;lg § 2;|||||
reject selector keyword prefix lõige;lõige § 2;|||||
reject selector keyword prefix punkt;punkt § 2;|||||
reject selector keyword prefix pp;pp § 2;|||||
reject selector keyword prefix ap;ap § 2;|||||
reject selector keyword prefix alapunkt;alapunkt § 2;|||||
reject selector keyword prefix lause;lause § 2;|||||
reject embedded § prefix;§ 1 § 2;|||||
reject punctuated prefix comma;VÕS, § 12;|||||
reject punctuated prefix colon;VÕS: § 12;|||||
reject digit prefix;RT1 § 12;|||||
reject multi-word prose prefix;see VÕS § 12 lg 1;|||||
reject out-of-order selectors;§ 3¹ p 2 lg 1;|||||
reject duplicate section;§ 3¹ lg 1 lg 2;|||||
reject duplicate point;§ 3¹ lg 1 p 2 p 3;|||||
reject caret superscript;§ 3^1 lg 1 p 2;|||||
CASES

  # Line-break and Unicode-whitespace parser checks (cannot be represented cleanly in single-line heredoc).
  got=$(bash -c 'source "$1/scripts/lawyer-common.sh"; lawyer_parse_citation "$2"' _ "$PLUGIN_ROOT" $'§\u00a012\u00a0lg\u00a01\u00a0punkt\u00a03')
  assert_equals "parse NBSP (U+00A0) citation" "$got" "12||1||3|"
  got=$(bash -c 'source "$1/scripts/lawyer-common.sh"; lawyer_parse_citation "$2"' _ "$PLUGIN_ROOT" $'§\u202f12\u202flg\u202f1\u202fpunkt\u202f3')
  assert_equals "parse NNBSP (U+202F) citation" "$got" "12||1||3|"
  got=$(bash -c 'source "$1/scripts/lawyer-common.sh"; lawyer_parse_citation "$2"' _ "$PLUGIN_ROOT" $'§ 12 lg 1\n§ 13')
  assert_equals "reject multi-line citation" "$got" "|||||"
  got=$(bash -c 'source "$1/scripts/lawyer-common.sh"; lawyer_parse_citation "$2"' _ "$PLUGIN_ROOT" $'§ 12\nlg 1')
  assert_equals "reject embedded newline" "$got" "|||||"
  got=$(bash -c 'source "$1/scripts/lawyer-common.sh"; lawyer_parse_citation "$2"' _ "$PLUGIN_ROOT" $'§ 12 lg 1\r\n')
  assert_equals "reject trailing CRLF" "$got" "|||||"

  # Collector must record a refusal in the artifact rather than an empty new_text.
  local art
  while IFS='|' read -r name parts want; do
    legacy_fixture "$legacy_dir" '§ 14 lõige 1¹' "$parts" true
    mkdir -p "$legacy_dir/plan"
    legacy_rc=0
    (cd "$legacy_dir" && PATH="$legacy_dir/bin:$PATH" EST_DATALAKE_API_KEY=synthetic-key LEGACY_URL_LOG="$legacy_dir/urls" \
      bash "$PLUGIN_ROOT/scripts/lawyer-fixplan-collect.sh" "$legacy_dir/plan") > "$legacy_dir/out" 2>&1 || legacy_rc=$?
    art="$legacy_dir/plan/sample-law.json"
    ok=0
    [ "$legacy_rc" -eq 0 ] || ok=1
    if [ "$want" = refused ]; then
      [ ! -s "$legacy_dir/urls" ] || ok=1
      jq -e '(.fetch_error | type == "string" and contains("re-register")) and .new_text == ""' "$art" >/dev/null 2>&1 || ok=1
    else
      [ -s "$legacy_dir/urls" ] || ok=1
      jq -e '.fetch_error == null and .new_text == "Verified replacement text."' "$art" >/dev/null 2>&1 || ok=1
    fi
    record "fixplan-collect $name: fetch_error recorded" "$ok" "exit=$legacy_rc; $(cat "$art" 2>/dev/null); $(cat "$legacy_dir/out")"
  done <<'CASES'
refused entry|{"paragraph":"14","section":"2"}|refused
normal entry|{"paragraph":"14","section":"1"}|fetched
CASES
  rm -rf "$legacy_dir"
}

test_legacy_citation

if [ -n "$_prev_lawyer_src_set" ]; then export LAWYER_SOURCE="$_prev_lawyer_src"; else unset LAWYER_SOURCE; fi
unset _prev_lawyer_src_set _prev_lawyer_src
