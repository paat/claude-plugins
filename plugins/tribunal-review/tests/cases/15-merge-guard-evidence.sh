#!/usr/bin/env bash
# Sourced by tests/run-tests.sh.
# Offline gh-merge-guard contract for ensure-merge-evidence.sh.

test_merge_guard_evidence() {
  local work
  work="$(mktemp -d)"
  trap 'trap - RETURN; chmod -R u+w "$work" 2>/dev/null || true; rm -rf "$work"' RETURN

  mg_ok() { echo -e "  ${GREEN}PASS${NC} $1"; PASS=$((PASS + 1)); }
  mg_bad() {
    echo -e "  ${RED}FAIL${NC} $1"
    FAIL=$((FAIL + 1))
    FAILURES+=("$1")
    [ -z "${2:-}" ] || printf '%s\n' "$2" >&2
  }

  local ec sha40 sha64
  sha40="$(python3 -c 'print("a"*40)')"
  sha64="$(python3 -c 'print("a"*64)')"
  ec=0
  bash "$PLUGIN_ROOT/scripts/ensure-merge-evidence.sh" >/dev/null 2>&1 || ec=$?
  if [ "$ec" -eq 2 ]; then mg_ok "ensure-merge-evidence rejects missing args"; else mg_bad "ensure-merge-evidence rejects missing args" "ec=$ec"; fi
  ec=0
  bash "$PLUGIN_ROOT/scripts/ensure-merge-evidence.sh" \
    --repo foo/bar --repo foo/bar --pr 1 --head "$sha40" --collection /tmp \
    --expected-manifest-sha256 "$sha64" --expected-proof-sha256 "$sha64" >/dev/null 2>&1 || ec=$?
  if [ "$ec" -eq 2 ]; then mg_ok "ensure-merge-evidence rejects duplicate args"; else mg_bad "ensure-merge-evidence rejects duplicate args" "ec=$ec"; fi
  ec=0
  bash "$PLUGIN_ROOT/scripts/ensure-merge-evidence.sh" \
    --repo 'foo/bar' --pr 1 --head 'not-a-sha' --collection /tmp \
    --expected-manifest-sha256 "$sha64" --expected-proof-sha256 "$sha64" >/dev/null 2>&1 || ec=$?
  if [ "$ec" -eq 2 ]; then mg_ok "ensure-merge-evidence rejects a bad head"; else mg_bad "ensure-merge-evidence rejects a bad head" "ec=$ec"; fi

  local repo fake plugin state collection manifest_sha proof_sha base head
  repo="$work/repo"; fake="$work/bin"; plugin="$work/plugin"; state="$work/state"
  mkdir -p "$repo" "$fake" "$state" "$plugin/scripts" "$plugin/schemas" "$plugin/.claude-plugin" "$plugin/integrity"
  cp "$PLUGIN_ROOT/scripts/collect-review-evidence.sh" "$PLUGIN_ROOT/scripts/"collector-*.sh "$plugin/scripts/"
  cp "$PLUGIN_ROOT/scripts/lib.sh" "$PLUGIN_ROOT/scripts/"lib-*.sh "$PLUGIN_ROOT/scripts/review-panel.tsv" "$plugin/scripts/"
  cp "$PLUGIN_ROOT/scripts/check-runner-bundle.sh" "$PLUGIN_ROOT/scripts/generate-runner-bundle.sh" "$plugin/scripts/"
  cp "$PLUGIN_ROOT/scripts/dsh-review.patch.yml" "$plugin/scripts/"
  cp "$PLUGIN_ROOT/schemas/review-output.json" "$plugin/schemas/"
  cp "$PLUGIN_ROOT/.claude-plugin/plugin.json" "$plugin/.claude-plugin/plugin.json"
  cp "$PLUGIN_ROOT/scripts/required-checks.sh" "$PLUGIN_ROOT/scripts/ensure-merge-evidence.sh" "$plugin/scripts/"

  python3 - "$plugin/scripts" <<'PY'
import pathlib, sys
scripts = pathlib.Path(sys.argv[1])
legs = [
    ("codex", "gpt-6.2-sol", "FIXTURE_FAIL_CODEX", "FIXTURE_CODEX_SEV", "medium"),
    ("grok", "grok-4.7", "FIXTURE_FAIL_GROK", "FIXTURE_GROK_SEV", "medium"),
    ("claude", "claude-sonnet-5-6", "FIXTURE_FAIL_CLAUDE", "FIXTURE_CLAUDE_SEV", "none"),
]
body = r'''#!/usr/bin/env bash
set -euo pipefail
if [ "${__FAIL__:-}" = 1 ]; then
  printf '%s\n' '{"provider":"__NAME__","error":"fixture failure"}'
  exit 1
fi
sev="${__SEV__:-__DEFAULT__}"
base="$(git rev-parse --verify "${TRIBUNAL_BASE_REF}^{commit}")"
head="$(git rev-parse --verify 'HEAD^{commit}')"
jq -nc --arg provider "__NAME__" --arg model "__MODEL__" --arg sev "$sev" --arg base "$base" --arg head "$head" '
  def finding($sev):
    {severity:$sev,category:"logic",file:"app.txt",line:1,
     title:(if $sev=="high" then "Fixture high" else "Fixture medium" end),
     description:"A concrete fixture defect.",
     suggestion:"Apply the fixture fix.",
     confidence:0.9};
  (if $sev=="none" then [] else [finding($sev)] end) as $findings
  | {provider:$provider, model:$model, files_examined:["app.txt"], findings:$findings,
     summary:{total_findings:($findings|length), critical:0,
       high:([$findings[]|select(.severity=="high")]|length),
       medium:([$findings[]|select(.severity=="medium")]|length), low:0,
       quality_score:(if ($findings|length)>0 then 7 else 10 end),
       verdict:(if ($findings|length)>0 then "NEEDS_WORK" else "APPROVE" end)},
     diff_stat:{files_changed:1,insertions:1,deletions:0,base:"main",base_oid:$base,head_oid:$head,truncated:false}}
  + (if $provider=="grok" then {grok_execution:{verdict_phase:"inspect",inspect_exit_code:0,requested_effort:"medium",verdict_effort:"medium"}} else {} end)
'
'''
for name, model, fail, sev, default in legs:
    text = (body.replace("__FAIL__", fail).replace("__NAME__", name).replace("__SEV__", sev)
            .replace("__DEFAULT__", default).replace("__MODEL__", model))
    path = scripts / f"run-{name}-review.sh"
    path.write_text(text)
    path.chmod(0o755)
for name in ("gemini", "deepseek", "qwen", "muse", "vibe"):
    path = scripts / f"run-{name}-review.sh"
    path.write_text(f'#!/usr/bin/env bash\nprintf \'%s\\n\' \'{{"provider":"{name}","status":"disabled","note":"fixture disabled"}}\'\n')
    path.chmod(0o755)
PY
  chmod +x "$plugin/scripts/"*.sh
  "$plugin/scripts/generate-runner-bundle.sh" >/dev/null

  for bin in codex claude grok; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$fake/$bin"
    chmod +x "$fake/$bin"
  done
  cat > "$fake/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "${FIXTURE_STATE}/gh.log"
cmd="${1:-}"
shift || true
if [ "$cmd" = repo ]; then
  [ "${1:-}" = view ] || { printf 'unexpected repo command\n' >&2; exit 2; }
  jq -nc '{nameWithOwner:"example/fixture",url:"https://github.com/example/fixture"}'
  exit 0
fi
if [ "$cmd" = pr ]; then
  sub="${1:-}"; shift || true
  num="" body_file=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repo) shift 2 ;;
      --json) shift 2 ;;
      --body-file) body_file="${2:-}"; shift 2 ;;
      --body) shift 2 ;;
      --*) printf 'unexpected pr flag %s\n' "$1" >&2; exit 2 ;;
      *) num="$1"; shift ;;
    esac
  done
  case "$sub" in
    view)
      live_base="$FIXTURE_BASE"
      [ ! -f "$FIXTURE_STATE/base_override" ] || live_base="$(cat "$FIXTURE_STATE/base_override")"
      jq -nc --argjson number "${num:-7}" --arg base "$live_base" \
        --arg head "${FIXTURE_LIVE_HEAD:-$FIXTURE_HEAD}" --arg state "${FIXTURE_PR_STATE:-OPEN}" \
        --rawfile body "$FIXTURE_BODY_FILE" \
        '{number:$number,url:("https://github.com/example/fixture/pull/"+($number|tostring)),state:$state,
          baseRefName:"main",baseRefOid:$base,headRefName:"feature",headRefOid:$head,body:$body}'
      ;;
    comment)
      [ -n "$body_file" ] && [ -f "$body_file" ] || { printf 'missing body file\n' >&2; exit 2; }
      if [ "${FIXTURE_DROP_COMMENT:-}" = 1 ]; then
        printf '{}\n'
        exit 0
      fi
      id="$(cat "$FIXTURE_STATE/nextid")"
      tmp="$(mktemp)"
      jq --argjson id "$id" --rawfile body "$body_file" --arg assoc "${FIXTURE_POST_AUTHOR:-OWNER}" \
        '. + [{id:$id,author_association:$assoc,body:$body}]' "$FIXTURE_STATE/comments.json" > "$tmp"
      mv "$tmp" "$FIXTURE_STATE/comments.json"
      printf '%s\n' "$((id + 1))" > "$FIXTURE_STATE/nextid"
      if [ "${FIXTURE_MUTATE_BASE_ON_POST:-}" = 1 ]; then
        printf '%s' "$(python3 -c 'print("e"*40)')" > "$FIXTURE_STATE/base_override"
      fi
      jq -nc --arg url "https://github.com/example/fixture/pull/7#issuecomment-${id}" '{url:$url}'
      ;;
    *) printf 'unexpected pr subcommand %s\n' "$sub" >&2; exit 2 ;;
  esac
  exit 0
fi
if [ "$cmd" = api ]; then
  method="GET"
  endpoint=""
  body_file=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -X|--method) method="${2:-GET}"; shift 2 ;;
      -F|--field)
        fv="${2:-}"; shift 2
        case "$fv" in body=@*) body_file="${fv#body=@}" ;; esac
        ;;
      -H|--header|--hostname|--jq) shift 2 ;;
      --paginate|--slurp) shift ;;
      *) endpoint="$1"; shift ;;
    esac
  done
  path="${endpoint%%\?*}"
  if [ "$method" = POST ]; then
    case "$path" in
      repos/example/fixture/issues/*/comments)
        [ -n "$body_file" ] && [ -f "$body_file" ] || { printf 'missing POST body file\n' >&2; exit 2; }
        id="$(cat "$FIXTURE_STATE/nextid")"
        if [ "${FIXTURE_DROP_COMMENT:-}" = 1 ]; then
          printf '%s\n' "$((id + 1))" > "$FIXTURE_STATE/nextid"
          jq -nc --argjson id "$id" --arg url "https://github.com/example/fixture/pull/7#issuecomment-${id}" '{id:$id,html_url:$url}'
          exit 0
        fi
        if [ "${FIXTURE_INJECT_BLOCK_ON_POST:-}" = 1 ]; then
          tmp="$(mktemp)"
          jq --argjson id "$id" --arg body "$(printf 'OTT-REVIEW %s: NEEDS_WORK\n\nconcurrent maintainer block\n' "$FIXTURE_HEAD")" \
            '. + [{id:$id,author_association:"OWNER",body:$body}]' "$FIXTURE_STATE/comments.json" > "$tmp"
          mv "$tmp" "$FIXTURE_STATE/comments.json"
          id="$((id + 1))"
        fi
        tmp="$(mktemp)"
        jq --argjson id "$id" --rawfile body "$body_file" --arg assoc "${FIXTURE_POST_AUTHOR:-OWNER}" \
          '. + [{id:$id,author_association:$assoc,body:$body}]' "$FIXTURE_STATE/comments.json" > "$tmp"
        mv "$tmp" "$FIXTURE_STATE/comments.json"
        printf '%s\n' "$((id + 1))" > "$FIXTURE_STATE/nextid"
        if [ "${FIXTURE_MUTATE_BASE_ON_POST:-}" = 1 ]; then
          printf '%s' "$(python3 -c 'print("e"*40)')" > "$FIXTURE_STATE/base_override"
        fi
        if [ "${FIXTURE_FAIL_READBACK_COMMENTS:-}" = 1 ]; then
          : > "$FIXTURE_STATE/fail_next_comments_get"
        fi
        jq -nc --argjson id "$id" --arg url "https://github.com/example/fixture/pull/7#issuecomment-${id}" '{id:$id,html_url:$url}'
        exit 0
        ;;
    esac
  fi
  if [ "$method" = DELETE ]; then
    case "$path" in
      repos/example/fixture/issues/comments/*)
        if [ "${FIXTURE_FAIL_DELETE:-}" = 1 ]; then
          printf 'HTTP 403 delete denied\n' >&2
          exit 1
        fi
        del_id="${path##*/}"
        tmp="$(mktemp)"
        jq --argjson id "$del_id" 'map(select(.id != $id))' "$FIXTURE_STATE/comments.json" > "$tmp"
        mv "$tmp" "$FIXTURE_STATE/comments.json"
        printf '{}\n'
        exit 0
        ;;
    esac
  fi
  query=""
  case "$endpoint" in *\?*) query="${endpoint#*\?}" ;; esac
  page=1; per_page=100
  IFS='&' read -ra parts <<< "${query:-}"
  for part in "${parts[@]}"; do
    key="${part%%=*}"; val="${part#*=}"
    case "$key" in
      page) page="$val" ;;
      per_page) per_page="$val" ;;
    esac
  done
  case "$path" in
    repos/example/fixture) printf '%s\n' '{"default_branch":"main"}' ;;
    repos/example/fixture/branches/*)
      printf '%s\n' '{"protected":false,"protection":{"enabled":false,"required_status_checks":{"enforcement_level":"off","contexts":[],"checks":[]}}}' ;;
    repos/example/fixture/rules/branches/*) printf '%s\n' '[]' ;;
    repos/example/fixture/commits/*/status) printf '%s\n' '{"total_count":0,"statuses":[]}' ;;
    repos/example/fixture/actions/workflows*) printf '%s\n' '{"workflows":[]}' ;;
    repos/example/fixture/commits/*/check-runs*)
      case "${FIXTURE_CI:-success}" in
        success) jq -nc '{total_count:1,check_runs:[{name:"unit",status:"completed",conclusion:"success"}]}' ;;
        failed) jq -nc '{total_count:1,check_runs:[{name:"unit",status:"completed",conclusion:"failure"}]}' ;;
        pending) jq -nc '{total_count:1,check_runs:[{name:"unit",status:"in_progress",conclusion:null}]}' ;;
        none) jq -nc '{total_count:0,check_runs:[]}' ;;
        *) printf 'unknown FIXTURE_CI=%s\n' "${FIXTURE_CI}" >&2; exit 2 ;;
      esac
      ;;
    repos/example/fixture/issues/*/comments)
      if [ -f "$FIXTURE_STATE/fail_next_comments_get" ]; then
        rm -f "$FIXTURE_STATE/fail_next_comments_get"
        printf 'transient comments GET failure\n' >&2
        exit 1
      fi
      if [ "${FIXTURE_MUTATE_BASE_ON_COMMENTS:-}" = 1 ]; then
        printf '%s' "$(python3 -c 'print("d"*40)')" > "$FIXTURE_STATE/base_override"
      fi
      jq --argjson s "$(( (page - 1) * per_page ))" --argjson n "$per_page" '.[$s:$s+$n]' "$FIXTURE_STATE/comments.json"
      ;;
    *) printf 'unexpected endpoint: %s\n' "$endpoint" >&2; exit 2 ;;
  esac
  exit 0
fi
printf 'unexpected gh command: %s\n' "$cmd" >&2
exit 2
EOF
  chmod +x "$fake/gh"
  printf '[]\n' > "$state/comments.json"
  printf '1\n' > "$state/nextid"
  : > "$state/gh.log"

  (
    cd "$repo"
    git init -q
    git config user.email test@example.com
    git config user.name "Test User"
    printf 'one\n' > app.txt
    git add app.txt
    git commit -q -m base
    printf 'two\n' > app.txt
    git commit -q -am change
    git remote add origin https://github.com/example/fixture.git
  )
  base="$(git -C "$repo" rev-parse HEAD~1)"
  head="$(git -C "$repo" rev-parse HEAD)"
  printf 'Bound PR body' > "$work/pr-body"
  export FIXTURE_STATE="$state" FIXTURE_BASE="$base" FIXTURE_HEAD="$head" FIXTURE_BODY_FILE="$work/pr-body"
  export FIXTURE_CI=success
  unset FIXTURE_LIVE_HEAD FIXTURE_DROP_COMMENT FIXTURE_POST_AUTHOR || true

  collect_into() {
    local out="$1"; shift
    env "$@" PATH="$fake:$PATH" \
      "$plugin/scripts/collect-review-evidence.sh" collect --repo-root "$repo" --pr 7 --output "$out"
  }
  write_arbitration() {
    local decision="$1" collection="$2" dest="$3" confidence failed
    failed="$(jq '[.providers[]|select(.status=="failed")]|length' "$collection/manifest.json")"
    if [ "$decision" = APPROVE ]; then
      if [ "$failed" -gt 0 ]; then confidence=0.9; else confidence=0.95; fi
    else
      confidence=0.8
    fi
    jq -n --arg decision "$decision" --argjson confidence "$confidence" \
      --slurpfile manifest "$collection/manifest.json" \
      --slurpfile codex "$collection/providers/codex.json" \
      --slurpfile gemini "$collection/providers/gemini.json" \
      --slurpfile deepseek "$collection/providers/deepseek.json" \
      --slurpfile qwen "$collection/providers/qwen.json" \
      --slurpfile grok "$collection/providers/grok.json" \
      --slurpfile muse "$collection/providers/muse.json" \
      --slurpfile claude "$collection/providers/claude.json" \
      --slurpfile vibe "$collection/providers/vibe.json" '
      def evidence: {codex:$codex[0],gemini:$gemini[0],deepseek:$deepseek[0],qwen:$qwen[0],grok:$grok[0],muse:$muse[0],claude:$claude[0],vibe:$vibe[0]};
      def statuses: ($manifest[0].providers | map({key:.provider,value:.status}) | from_entries);
      def names: ["codex","gemini","deepseek","qwen","grok","muse","claude","vibe"];
      def prov_findings($p): (evidence[$p].findings // []);
      def take($p):
        if statuses[$p] != "ok" or $decision == "APPROVE" then []
        else [prov_findings($p)[] | select(.severity=="critical" or .severity=="high")] end;
      def reject_titles($p):
        if statuses[$p] != "ok" then []
        elif $decision == "APPROVE" then [prov_findings($p)[].title]
        else [prov_findings($p)[] | select(.severity!="critical" and .severity!="high") | .title] end;
      [names[] as $p | take($p)[] | . + {provider:$p}] as $accepted
      | {
          tribunal_verdict:{decision:$decision,confidence:$confidence,rationale:"Fixture arbitration for merge-evidence tests."},
          findings:[range(0; $accepted|length) as $i | $accepted[$i] as $f | {
            id:("T-" + ((1001+$i)|tostring)[1:]),
            consensus:"SINGLE_PROVIDER", providers:[$f.provider], severity:$f.severity, category:$f.category,
            file:$f.file, line:$f.line, title:$f.title, description:$f.description, suggestion:$f.suggestion,
            confidence:$f.confidence,
            blocking_proof:{reachable_path:"app.txt line 1 is reachable from the fixture entrypoint",
              material_impact:"the fixture defect breaks the merge gate",
              caused_by_change:"the diff under review introduces the defect"},
            arbiter_notes:"Verified blocking fixture finding."}],
          scope_findings:[],
          provider_assessment:(names | map(. as $p | {key:$p, value:{
            findings_accepted:(if statuses[$p]=="ok" then (take($p)|length) else 0 end),
            findings_rejected:(reject_titles($p)|length),
            false_positives:reject_titles($p),
            status:statuses[$p]}}) | from_entries),
          conflicts_resolved:[], summary:"Fixture arbitration summary."}
    ' > "$dest"
  }
  finalize_collection() {
    local collection="$1" decision="$2" out_json="$3"
    write_arbitration "$decision" "$collection" "$work/arbitration-$decision.json"
    PATH="$fake:$PATH" "$plugin/scripts/collect-review-evidence.sh" finalize \
      --collection "$collection" --expected-manifest-sha256 "$(jq -r .manifest_sha256 "$out_json")" \
      --arbitration "$work/arbitration-$decision.json"
  }

  if ! collect_into "$work/mixed" >"$work/mixed-collect.json" 2>"$work/mixed-collect.err"; then
    mg_bad "mixed-verdict collection" "$(tail -n 40 "$work/mixed-collect.err")"
    return
  fi
  if ! finalize_collection "$work/mixed" APPROVE "$work/mixed-collect.json" >"$work/mixed-proof.json" 2>"$work/mixed-finalize.err"; then
    mg_bad "mixed-verdict finalize" "$(tail -n 40 "$work/mixed-finalize.err")"
    return
  fi
  collection="$work/mixed"
  manifest_sha="$(jq -r .manifest_sha256 "$work/mixed-proof.json")"
  proof_sha="$(jq -r .proof_sha256 "$work/mixed-proof.json")"

  round_body() {
    local providers
    if [ "$1" = mixed ]; then
      providers='codex: ok (NEEDS_WORK); grok: ok (NEEDS_WORK); claude: ok (APPROVE)'
    else
      providers='codex: ok (APPROVE); grok: ok (APPROVE); claude: ok (APPROVE)'
    fi
    printf '<!-- tribunal-round:1 -->\n## Tribunal round 1 — APPROVE\n\n- **PR:** #7\n- **HEAD:** `%s`\n- **Decision:** APPROVE\n- **Providers:** %s\n' "$head" "$providers"
  }
  seed_comments() {
    python3 - "$state/comments.json" "$state/nextid" "$@" <<'PY'
import json, sys
path, next_path, *pairs = sys.argv[1:]
items = []
for i in range(0, len(pairs), 2):
    items.append({"id": len(items) + 1, "author_association": pairs[i], "body": pairs[i + 1]})
json.dump(items, open(path, "w"))
open(next_path, "w").write(str(len(items) + 1) + "\n")
PY
  }
  comment_count() { jq 'length' "$state/comments.json"; }
  prior_max() {
    jq -r '[.[] | (.body // "") | [match("<!-- tribunal-round:([0-9]+) -->"; "g").captures[0].string | tonumber][] ] | if length == 0 then 0 else max end' "$state/comments.json"
  }
  guard_value() {
    python3 - "$state/comments.json" "$head" <<'PY'
import json, re, sys
comments = json.load(open(sys.argv[1]))
head = sys.argv[2]
REVIEW_RE = re.compile(r"^OTT-REVIEW ([^:\s]+): (APPROVE|NEEDS_WORK)(?:\r?\n|$)")
MARKER = "<!-- tribunal-round:"
def tribunal_has_evidence(body, head_sha):
    return (MARKER in body
        and re.search(rf"(?<![0-9a-fA-F]){re.escape(head_sha)}(?![0-9a-fA-F])", body) is not None
        and re.search(r"\bAPPROVE\b", body) is not None
        and re.search(r"\bNEEDS_WORK\b", body) is None)
def newest_head_review(items, head_sha):
    for item in reversed(items):
        body = item.get("body")
        match = REVIEW_RE.match(body) if isinstance(body, str) else None
        if match is not None and match.group(1) == head_sha:
            return match.group(2)
    return None
def comments_complete(count):
    return count < 1000
ok = False
if comments_complete(len(comments)) and newest_head_review(comments, head) == "APPROVE":
    ok = True
elif any(isinstance(item.get("body"), str) and tribunal_has_evidence(item["body"], head) for item in comments):
    ok = True
print("True" if ok else "False")
PY
  }
  run_ensure() {
    local use_head="$head" use_proof="$proof_sha" use_manifest="$manifest_sha" use_collection="$collection"
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --head) use_head="$2"; shift 2 ;;
        --proof) use_proof="$2"; shift 2 ;;
        --manifest) use_manifest="$2"; shift 2 ;;
        --collection) use_collection="$2"; shift 2 ;;
        *) printf 'bad run_ensure arg %s\n' "$1" >&2; return 2 ;;
      esac
    done
    ENSURE_EC=0
    ENSURE_OUT="$(PATH="$fake:$PATH" "$plugin/scripts/ensure-merge-evidence.sh" \
      --repo example/fixture --pr 7 --head "$use_head" \
      --collection "$use_collection" \
      --expected-manifest-sha256 "$use_manifest" \
      --expected-proof-sha256 "$use_proof" 2>"$work/ensure.err")" || ENSURE_EC=$?
  }
  expect_quiet_fail() {
    local label="$1"; shift
    local before after
    before="$(comment_count)"
    run_ensure "$@"
    after="$(comment_count)"
    if [ "$ENSURE_EC" -ne 0 ] && [ "$before" = "$after" ]; then
      mg_ok "$label"
    else
      mg_bad "$label" "ec=$ENSURE_EC before=$before after=$after out=${ENSURE_OUT:-} err=$(tail -n 20 "$work/ensure.err")"
    fi
  }

  export FIXTURE_CI=success
  seed_comments OWNER "$(round_body mixed)"
  if [ "$(guard_value)" = False ]; then mg_ok "mixed round is not merge-guard evidence before OTT-REVIEW"; else mg_bad "mixed round is not merge-guard evidence before OTT-REVIEW" "$(guard_value)"; fi
  run_ensure
  summary='codex (gpt-6.2-sol): ok (NEEDS_WORK); grok (grok-4.7): ok (NEEDS_WORK); claude (claude-sonnet-5-6): ok (APPROVE)'
  last="$(jq -r '.[-1].body' "$state/comments.json")"
  first="$(printf '%s\n' "$last" | head -n 1)"
  if [ "$ENSURE_EC" -eq 0 ] \
    && printf '%s' "$ENSURE_OUT" | jq -e '.status=="posted" and .action=="posted" and .evidence=="ott-review" and .round==1' >/dev/null \
    && [ "$(comment_count)" -eq 2 ] \
    && [ "$first" = "OTT-REVIEW $head: APPROVE" ] \
    && ! printf '%s' "$last" | grep -q '<!-- tribunal-round:' \
    && printf '%s' "$last" | grep -q "$summary" \
    && printf '%s' "$last" | grep -q "manifest=\`$manifest_sha\`" \
    && printf '%s' "$last" | grep -q "proof=\`$proof_sha\`" \
    && printf '%s' "$last" | grep -q 'unit=success' \
    && jq -e --arg head "$head" '.[0].body | contains("<!-- tribunal-round:1 -->") and contains("NEEDS_WORK") and contains($head)' "$state/comments.json" >/dev/null \
    && [ "$(prior_max)" = 1 ] \
    && [ "$(guard_value)" = True ]; then
    mg_ok "mixed-verdict approval posts a separate OTT-REVIEW and satisfies the guard"
  else
    mg_bad "mixed-verdict approval posts a separate OTT-REVIEW and satisfies the guard" "ec=$ENSURE_EC out=$ENSURE_OUT body=$last err=$(tail -n 30 "$work/ensure.err")"
  fi

  run_ensure
  if [ "$ENSURE_EC" -eq 0 ] \
    && printf '%s' "$ENSURE_OUT" | jq -e '.status=="present" and .action=="none" and .evidence=="ott-review"' >/dev/null \
    && [ "$(comment_count)" -eq 2 ] && [ "$(prior_max)" = 1 ]; then
    mg_ok "repeated ensure-merge-evidence does not post again"
  else
    mg_bad "repeated ensure-merge-evidence does not post again" "ec=$ENSURE_EC out=${ENSURE_OUT:-} count=$(comment_count) err=$(tail -n 20 "$work/ensure.err")"
  fi

  seed_comments OWNER "$(round_body clean)"
  if [ "$(guard_value)" = True ]; then mg_ok "clean round is already merge-guard evidence"; else mg_bad "clean round is already merge-guard evidence"; fi
  run_ensure
  if [ "$ENSURE_EC" -eq 0 ] \
    && printf '%s' "$ENSURE_OUT" | jq -e '.action=="none" and .status=="present" and .evidence=="tribunal-round"' >/dev/null \
    && [ "$(comment_count)" -eq 1 ]; then
    mg_ok "clean approval does not post an extra OTT-REVIEW"
  else
    mg_bad "clean approval does not post an extra OTT-REVIEW" "ec=$ENSURE_EC out=${ENSURE_OUT:-} count=$(comment_count) err=$(tail -n 20 "$work/ensure.err")"
  fi

  if ! collect_into "$work/blocking" FIXTURE_CODEX_SEV=high FIXTURE_GROK_SEV=none FIXTURE_CLAUDE_SEV=none \
    >"$work/blocking-collect.json" 2>"$work/blocking-collect.err"; then
    mg_bad "blocking collection" "$(tail -n 40 "$work/blocking-collect.err")"
    return
  fi
  cp -a "$work/blocking" "$work/block-copy"
  if ! finalize_collection "$work/blocking" NEEDS_WORK "$work/blocking-collect.json" >"$work/needs-proof.json" 2>"$work/needs-finalize.err"; then
    mg_bad "NEEDS_WORK finalize" "$(tail -n 40 "$work/needs-finalize.err")"
    return
  fi
  if ! finalize_collection "$work/block-copy" BLOCK "$work/blocking-collect.json" >"$work/block-proof.json" 2>"$work/block-finalize.err"; then
    mg_bad "BLOCK finalize" "$(tail -n 40 "$work/block-finalize.err")"
    return
  fi
  seed_comments OWNER "$(round_body mixed)"
  expect_quiet_fail "NEEDS_WORK proof posts nothing" \
    --collection "$work/blocking" \
    --manifest "$(jq -r .manifest_sha256 "$work/needs-proof.json")" \
    --proof "$(jq -r .proof_sha256 "$work/needs-proof.json")"
  if [ "$(guard_value)" = False ]; then mg_ok "NEEDS_WORK proof leaves the guard closed"; else mg_bad "NEEDS_WORK proof leaves the guard closed"; fi
  expect_quiet_fail "BLOCK proof posts nothing" \
    --collection "$work/block-copy" \
    --manifest "$(jq -r .manifest_sha256 "$work/block-proof.json")" \
    --proof "$(jq -r .proof_sha256 "$work/block-proof.json")"

  cp -a "$collection" "$work/missing-proof"
  chmod u+w "$work/missing-proof"
  rm -f "$work/missing-proof/proof.json"
  expect_quiet_fail "missing proof posts nothing" --collection "$work/missing-proof"
  other_proof="$(python3 -c 'print("b"*64)')"
  expect_quiet_fail "wrong proof digest posts nothing" --proof "$other_proof"

  if ! collect_into "$work/quorum" FIXTURE_FAIL_GROK=1 FIXTURE_FAIL_CLAUDE=1 FIXTURE_CODEX_SEV=none \
    >"$work/quorum-collect.json" 2>"$work/quorum-collect.err"; then
    mg_bad "quorum collection" "$(tail -n 40 "$work/quorum-collect.err")"
    return
  fi
  write_arbitration APPROVE "$work/quorum" "$work/quorum/arbitration.json"
  jq -n '{schema:"tribunal-proof/v1",note:"forged approve"}' > "$work/quorum/proof.json"
  forged_proof="$(sha256sum "$work/quorum/proof.json" | awk '{print $1}')"
  expect_quiet_fail "forged one-leg APPROVE posts nothing" \
    --collection "$work/quorum" \
    --manifest "$(jq -r .manifest_sha256 "$work/quorum-collect.json")" \
    --proof "$forged_proof"

  export FIXTURE_CI=failed
  seed_comments OWNER "$(round_body mixed)"
  expect_quiet_fail "failed CI posts nothing"
  export FIXTURE_CI=pending
  expect_quiet_fail "pending CI posts nothing"
  export FIXTURE_CI=success
  run_ensure
  if [ "$ENSURE_EC" -eq 0 ] \
    && printf '%s' "$ENSURE_OUT" | jq -e '.action=="posted"' >/dev/null \
    && [ "$(guard_value)" = True ] && [ "$(comment_count)" -eq 2 ]; then
    mg_ok "pending CI resume posts once the head is green"
  else
    mg_bad "pending CI resume posts once the head is green" "ec=$ENSURE_EC out=${ENSURE_OUT:-} count=$(comment_count) err=$(tail -n 20 "$work/ensure.err")"
  fi
  run_ensure
  if [ "$ENSURE_EC" -eq 0 ] \
    && printf '%s' "$ENSURE_OUT" | jq -e '.action=="none" and .status=="present"' >/dev/null \
    && [ "$(comment_count)" -eq 2 ]; then
    mg_ok "second resume after green CI posts nothing more"
  else
    mg_bad "second resume after green CI posts nothing more" "ec=$ENSURE_EC out=${ENSURE_OUT:-} count=$(comment_count)"
  fi

  export FIXTURE_CI=none
  seed_comments OWNER "$(round_body mixed)"
  run_ensure
  last="$(jq -r '.[-1].body' "$state/comments.json")"
  if [ "$ENSURE_EC" -eq 0 ] \
    && printf '%s' "$ENSURE_OUT" | jq -e '.action=="posted" and .ci_status=="none"' >/dev/null \
    && printf '%s' "$last" | grep -q 'no CI configured' \
    && [ "$(guard_value)" = True ]; then
    mg_ok "no CI configured still posts OTT-REVIEW APPROVE"
  else
    mg_bad "no CI configured still posts OTT-REVIEW APPROVE" "ec=$ENSURE_EC out=${ENSURE_OUT:-} body=$last err=$(tail -n 30 "$work/ensure.err")"
  fi

  export FIXTURE_CI=success
  seed_comments OWNER "$(round_body mixed)"
  export FIXTURE_LIVE_HEAD="$(python3 -c 'print("b"*40)')"
  expect_quiet_fail "moved live head posts nothing"
  unset FIXTURE_LIVE_HEAD
  expect_quiet_fail "CLI head mismatch posts nothing" --head "$(python3 -c 'print("c"*40)')"

  seed_comments
  expect_quiet_fail "missing numbered round comment posts nothing"

  seed_comments \
    OWNER "$(round_body mixed)" \
    OWNER "$(printf 'OTT-REVIEW %s: NEEDS_WORK\n\nolder\n' "$head")" \
    OWNER "$(printf 'OTT-REVIEW %s: APPROVE\n\nnewer\n' "$head")"
  before="$(comment_count)"
  run_ensure
  if [ "$ENSURE_EC" -eq 0 ] \
    && printf '%s' "$ENSURE_OUT" | jq -e '.action=="none" and .status=="present"' >/dev/null \
    && [ "$(comment_count)" = "$before" ] && [ "$(guard_value)" = True ] && [ "$(prior_max)" = 1 ]; then
    mg_ok "newer trusted OTT-REVIEW APPROVE supersedes NEEDS_WORK"
  else
    mg_bad "newer trusted OTT-REVIEW APPROVE supersedes NEEDS_WORK" "ec=$ENSURE_EC out=${ENSURE_OUT:-} count=$(comment_count) err=$(tail -n 20 "$work/ensure.err")"
  fi

  seed_comments \
    OWNER "$(round_body mixed)" \
    NONE "$(printf 'OTT-REVIEW %s: APPROVE\n\nuntrusted\n' "$head")"
  run_ensure
  last="$(jq -r '.[-1].body' "$state/comments.json")"
  assoc="$(jq -r '.[-1].author_association' "$state/comments.json")"
  if [ "$ENSURE_EC" -eq 0 ] \
    && printf '%s' "$ENSURE_OUT" | jq -e '.action=="posted"' >/dev/null \
    && [ "$assoc" = OWNER ] \
    && [ "$(printf '%s\n' "$last" | head -n 1)" = "OTT-REVIEW $head: APPROVE" ] \
    && [ "$(comment_count)" -eq 3 ] && [ "$(guard_value)" = True ]; then
    mg_ok "untrusted OTT-REVIEW APPROVE is ignored and a trusted one is posted"
  else
    mg_bad "untrusted OTT-REVIEW APPROVE is ignored and a trusted one is posted" "ec=$ENSURE_EC out=${ENSURE_OUT:-} assoc=$assoc count=$(comment_count) err=$(tail -n 20 "$work/ensure.err")"
  fi

  seed_comments OWNER "$(round_body mixed)"
  export FIXTURE_DROP_COMMENT=1
  expect_quiet_fail "read-back miss after a dropped comment fails closed"
  unset FIXTURE_DROP_COMMENT

  # T-001: newest trusted OTT-REVIEW NEEDS_WORK must never be overridden by an older APPROVE proof.
  seed_comments \
    OWNER "$(round_body mixed)" \
    OWNER "$(printf 'OTT-REVIEW %s: NEEDS_WORK\n\nblocking review\n' "$head")"
  expect_quiet_fail "newest trusted OTT-REVIEW NEEDS_WORK is not overridden"
  if [ "$(guard_value)" = False ]; then mg_ok "newest trusted NEEDS_WORK leaves the guard closed"; else mg_bad "newest trusted NEEDS_WORK leaves the guard closed"; fi

  # T-002: baseRefOid retargeted during comment fetch while headRefOid stays constant.
  seed_comments OWNER "$(round_body mixed)"
  rm -f "$state/base_override"
  export FIXTURE_MUTATE_BASE_ON_COMMENTS=1
  expect_quiet_fail "base drift during comment fetch posts nothing"
  unset FIXTURE_MUTATE_BASE_ON_COMMENTS
  rm -f "$state/base_override"

  # T-003: later BLOCK round comment on the same head blocks using round 1's APPROVE proof.
  seed_comments \
    OWNER "$(round_body mixed)" \
    OWNER "$(printf '<!-- tribunal-round:2 -->\n## Tribunal round 2 — BLOCK\n\n- **HEAD:** `%s`\n- **Decision:** BLOCK\n- **Critical/high remaining:** 1\n- **Scope blockers remaining:** 0\n' "$head")"
  expect_quiet_fail "later BLOCK round on same head posts nothing"

  # T-005: 999 comments leaves no room for a read-back-safe OTT-REVIEW under the 1000-comment cap.
  python3 - "$state/comments.json" "$head" <<'PY'
import json, sys
path, head = sys.argv[1], sys.argv[2]
comments = [{"id": 1, "author_association": "OWNER", "body": (
    f"<!-- tribunal-round:1 -->\n## Tribunal round 1 — APPROVE\n\n"
    f"- **HEAD:** `{head}`\n- **Decision:** APPROVE\n"
    f"- **Critical/high remaining:** 0\n- **Scope blockers remaining:** 0\n\n"
    f"### Notes\nTwo providers returned NEEDS_WORK on medium findings.\n"
)}]
for i in range(2, 1000):
    comments.append({"id": i, "author_association": "OWNER", "body": f"note {i}"})
with open(path, "w") as f:
    json.dump(comments, f)
PY
  expect_quiet_fail "999-comment PR refuses without consuming slot 1000"

  # T-006: untrusted-author round comment produces a distinct author_association diagnostic.
  seed_comments NONE "$(round_body mixed)"
  expect_quiet_fail "untrusted-author round comment posts nothing"
  if grep -q 'author_association' "$work/ensure.err"; then
    mg_ok "untrusted-author round comment reports author_association"
  else
    mg_bad "untrusted-author round comment reports author_association" "$(cat "$work/ensure.err")"
  fi

  # T-001 (Round 2): untrusted OTT-REVIEW after a trusted NEEDS_WORK must NOT hide the blocker.
  seed_comments \
    OWNER "$(round_body mixed)" \
    OWNER "$(printf 'OTT-REVIEW %s: NEEDS_WORK\n\nmaintainer block\n' "$head")" \
    NONE "$(printf 'OTT-REVIEW %s: APPROVE\n\nuntrusted noise\n' "$head")"
  expect_quiet_fail "untrusted OTT-REVIEW APPROVE cannot mask trusted NEEDS_WORK"
  seed_comments \
    OWNER "$(round_body mixed)" \
    OWNER "$(printf 'OTT-REVIEW %s: NEEDS_WORK\n\nmaintainer block\n' "$head")" \
    NONE "$(printf 'OTT-REVIEW %s: NEEDS_WORK\n\nuntrusted noise\n' "$head")"
  expect_quiet_fail "untrusted OTT-REVIEW NEEDS_WORK cannot mask trusted NEEDS_WORK"
  if [ "$(guard_value)" = False ]; then mg_ok "masked trusted NEEDS_WORK leaves the guard closed"; else mg_bad "masked trusted NEEDS_WORK leaves the guard closed"; fi

  # T-002 (Round 2): if base drifts AFTER posting, read-back retracts the posted APPROVE and exits non-zero.
  seed_comments OWNER "$(round_body mixed)"
  rm -f "$state/base_override"
  export FIXTURE_MUTATE_BASE_ON_POST=1
  expect_quiet_fail "base drift after post retracts approval and fails"
  unset FIXTURE_MUTATE_BASE_ON_POST
  rm -f "$state/base_override"
  if [ "$(guard_value)" = False ] && [ "$(comment_count)" -eq 1 ]; then
    mg_ok "retracted approval leaves no stray OTT-REVIEW"
  else
    mg_bad "retracted approval leaves no stray OTT-REVIEW" "count=$(comment_count) guard=$(guard_value)"
  fi

  # T-004 (Round 2): >1000 comments fails closed even when page 1 has a clean round.
  python3 - "$state/comments.json" "$head" <<'PY'
import json, sys
path, head = sys.argv[1], sys.argv[2]
comments = [{"id": 1, "author_association": "OWNER", "body": (
    f"<!-- tribunal-round:1 -->\n## Tribunal round 1 — APPROVE\n\n"
    f"- **HEAD:** `{head}`\n- **Decision:** APPROVE\n"
    f"- **Critical/high remaining:** 0\n- **Scope blockers remaining:** 0\n"
)}]
for i in range(2, 1002):
    comments.append({"id": i, "author_association": "OWNER", "body": f"note {i}"})
with open(path, "w") as f:
    json.dump(comments, f)
PY
  expect_quiet_fail "truncated >1000-comment PR refuses even with clean round"

  # Round 3 T-001: read-back GET failure after POST retracts the posted comment via EXIT trap.
  seed_comments OWNER "$(round_body mixed)"
  rm -f "$state/fail_next_comments_get"
  export FIXTURE_FAIL_READBACK_COMMENTS=1
  expect_quiet_fail "read-back GET failure after POST retracts and fails"
  unset FIXTURE_FAIL_READBACK_COMMENTS
  rm -f "$state/fail_next_comments_get"
  if [ "$(comment_count)" -eq 1 ] && [ "$(guard_value)" = False ]; then
    mg_ok "read-back GET failure leaves no stray OTT-REVIEW"
  else
    mg_bad "read-back GET failure leaves no stray OTT-REVIEW" "count=$(comment_count) guard=$(guard_value)"
  fi

  # Round 3 T-001: failed DELETE emits explicit WARNING naming comment id / live state.
  seed_comments OWNER "$(round_body mixed)"
  rm -f "$state/fail_next_comments_get"
  export FIXTURE_FAIL_READBACK_COMMENTS=1 FIXTURE_FAIL_DELETE=1
  run_ensure
  unset FIXTURE_FAIL_READBACK_COMMENTS FIXTURE_FAIL_DELETE
  rm -f "$state/fail_next_comments_get"
  if [ "$ENSURE_EC" -ne 0 ] && [ "$(comment_count)" -eq 2 ]; then
    mg_ok "failed retraction exits non-zero"
  else
    mg_bad "failed retraction exits non-zero" "ec=$ENSURE_EC count=$(comment_count) err=$(cat "$work/ensure.err")"
  fi
  if grep -q 'WARNING: failed to retract' "$work/ensure.err" && grep -q 'may still be live' "$work/ensure.err"; then
    mg_ok "failed retraction warns loudly with comment id"
  else
    mg_bad "failed retraction warns loudly with comment id" "$(cat "$work/ensure.err")"
  fi

  # Round 3 T-002: trusted NEEDS_WORK injected right before POST is caught on read-back and retracts APPROVE.
  seed_comments OWNER "$(round_body mixed)"
  export FIXTURE_INJECT_BLOCK_ON_POST=1
  run_ensure
  unset FIXTURE_INJECT_BLOCK_ON_POST
  if [ "$ENSURE_EC" -ne 0 ] && grep -q 'read-back saw a trusted OTT-REVIEW' "$work/ensure.err"; then
    mg_ok "concurrent trusted NEEDS_WORK triggers rollback"
  else
    mg_bad "concurrent trusted NEEDS_WORK triggers rollback" "ec=$ENSURE_EC err=$(cat "$work/ensure.err")"
  fi
  if [ "$(comment_count)" -eq 2 ] && [ "$(guard_value)" = False ]; then
    mg_ok "concurrent trusted NEEDS_WORK leaves guard closed"
  else
    mg_bad "concurrent trusted NEEDS_WORK leaves guard closed" "count=$(comment_count) guard=$(guard_value)"
  fi

  # Round 3 T-003: later BLOCK round for a different HEAD mentioning our HEAD in Notes does not outrank us.
  other_head="$(python3 -c 'print("f"*40)')"
  seed_comments \
    OWNER "$(round_body mixed)" \
    OWNER "$(printf '<!-- tribunal-round:2 -->\n## Tribunal round 2 — BLOCK\n\n- **HEAD:** `%s`\n- **Decision:** BLOCK\n- **Critical/high remaining:** 1\n\n### Notes\nFollow-up from `%s`.\n' "$other_head" "$head")"
  run_ensure
  if [ "$ENSURE_EC" -eq 0 ] && printf '%s' "$ENSURE_OUT" | jq -e '.action=="posted" and .round==1' >/dev/null; then
    mg_ok "different-HEAD BLOCK round mentioning our SHA does not outrank round 1"
  else
    mg_bad "different-HEAD BLOCK round mentioning our SHA does not outrank round 1" "ec=$ENSURE_EC out=$ENSURE_OUT err=$(cat "$work/ensure.err")"
  fi

  # Round 3 T-003: quoted mid-body tribunal-round marker does not outrank real round comment.
  seed_comments \
    OWNER "$(round_body mixed)" \
    OWNER "$(printf 'Note referencing:\n<!-- tribunal-round:9 -->\n- **HEAD:** `%s`\n' "$head")"
  run_ensure
  if [ "$ENSURE_EC" -eq 0 ] && printf '%s' "$ENSURE_OUT" | jq -e '.action=="posted" and .round==1' >/dev/null; then
    mg_ok "quoted mid-body round marker does not outrank round 1"
  else
    mg_bad "quoted mid-body round marker does not outrank round 1" "ec=$ENSURE_EC out=$ENSURE_OUT err=$(cat "$work/ensure.err")"
  fi

  # Round 3 T-005: nonzero blocker count with trailing text is rejected.
  seed_comments \
    OWNER "$(printf '<!-- tribunal-round:1 -->\n## Tribunal round 1 — APPROVE\n\n- **HEAD:** `%s`\n- **Decision:** APPROVE\n- **Critical/high remaining:** 1 (T-004)\n- **Scope blockers remaining:** 0\n' "$head")"
  expect_quiet_fail "nonzero blocker count with trailing text is rejected"

  # Round 3 T-004: clean round + untrusted OTT-REVIEW NEEDS_WORK reuses clean round (even at 999 comments).
  python3 - "$state/comments.json" "$head" <<'PY'
import json, sys
path, head = sys.argv[1], sys.argv[2]
comments = [{"id": 1, "author_association": "OWNER", "body": (
    f"<!-- tribunal-round:1 -->\n## Tribunal round 1 — APPROVE\n\n"
    f"- **HEAD:** `{head}`\n- **Decision:** APPROVE\n"
    f"- **Critical/high remaining:** 0\n- **Scope blockers remaining:** 0\n"
)}]
for i in range(2, 999):
    comments.append({"id": i, "author_association": "OWNER", "body": f"note {i}"})
comments.append({"id": 999, "author_association": "NONE", "body": f"OTT-REVIEW {head}: NEEDS_WORK\n\nuntrusted\n"})
with open(path, "w") as f:
    json.dump(comments, f)
PY
  run_ensure
  if [ "$ENSURE_EC" -eq 0 ] && printf '%s' "$ENSURE_OUT" | jq -e '.action=="none" and .status=="present" and .evidence=="tribunal-round"' >/dev/null; then
    mg_ok "clean round reused when only untrusted OTT-REVIEW intervenes (999 comments)"
  else
    mg_bad "clean round reused when only untrusted OTT-REVIEW intervenes (999 comments)" "ec=$ENSURE_EC out=$ENSURE_OUT err=$(cat "$work/ensure.err")"
  fi

  unset FIXTURE_STATE FIXTURE_BASE FIXTURE_HEAD FIXTURE_BODY_FILE FIXTURE_CI
}

test_merge_guard_evidence
