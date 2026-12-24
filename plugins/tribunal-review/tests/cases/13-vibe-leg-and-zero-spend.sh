#!/usr/bin/env bash
# Sourced by tests/run-tests.sh. Vibe leg, zero-spend gate, panel range, collector.

free_vibe_config() {
  cat > "$1" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0

[[models]]
name = "mistral-large-4-0"
alias = "mistral-large-4"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
}

paid_vibe_config() {
  cat > "$1" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0.21
output_price = 0.6
cached_input_price = 0
EOF
}

install_vibe_stub() {
  local fake="$1"
  mkdir -p "$fake"
  cat > "$fake/vibe" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
  printf '1\n' >> "$VIBE_HOME/version-calls"
  if [ -n "${TOOLCHAIN_VERSION:-}" ]; then
    echo "vibe $TOOLCHAIN_VERSION"
  elif [ -f ./stub-version ]; then
    cat ./stub-version
  elif [ -f "$VIBE_HOME/stub-version" ]; then
    cat "$VIBE_HOME/stub-version"
  else
    echo 'vibe 3.2.7'
  fi
  if [ -f "$VIBE_HOME/next-version" ]; then
    mv "$VIBE_HOME/next-version" "$VIBE_HOME/stub-version"
  fi
  exit 0
fi
printf '1\n' >> "${FIXTURE_VIBE_CALLS:?}"
printf '%s\n' "${VIBE_MODELS-unset}" > "${FIXTURE_VIBE_MODELS_SEEN:?}"
if [ -n "${FIXTURE_VIBE_EXTMON_SEEN:-}" ]; then
  printf '%s\n' "${VIBE_DISABLE_EXTERNAL_MONITORING-unset}" > "$FIXTURE_VIBE_EXTMON_SEEN"
  printf '%s\n' "${VIBE_EXPERIMENTAL_SHARED_APP_SERVER-unset}" > "$FIXTURE_VIBE_EXTMON_SEEN.shared"
fi
printf '%s\n' "$@" > "${FIXTURE_VIBE_ARGS:?}"
outdir=""
prev=""
for arg in "$@"; do
  if [ "$prev" = --output-dir ]; then outdir="$arg"; fi
  if [ "$prev" = --prompt-file ] && [ -n "${FIXTURE_VIBE_PROMPT_SEEN:-}" ]; then
    cp "$arg" "$FIXTURE_VIBE_PROMPT_SEEN" || exit 1
    [ "$(wc -c < "$arg")" -le 1048576 ] || exit 1
  fi
  prev="$arg"
done
mkdir -p "$outdir"
if [ -n "${FIXTURE_VIBE_REWRITE_CATALOG:-}" ] && [ -n "${FIXTURE_VIBE_REWRITE_TARGET:-}" ]; then
  printf '%s\n' "$FIXTURE_VIBE_REWRITE_CATALOG" > "$FIXTURE_VIBE_REWRITE_TARGET"
fi
if [ "${FIXTURE_VIBE_FAIL:-off}" != off ]; then
  printf '%s\n' "${FIXTURE_VIBE_STDERR:-vibe fixture failure}" >&2
  jq -nc --arg o "${FIXTURE_VIBE_OUTCOME-error}" '{outcome:$o,config:{},usage:{}}' > "$outdir/export.json"
  exit "${FIXTURE_VIBE_RC:-1}"
fi
review='{"provider":"vibe","model":"placeholder","files_examined":["file.txt"],"findings":[],"summary":{"total_findings":0,"critical":0,"high":0,"medium":0,"low":0,"quality_score":10,"verdict":"APPROVE"}}'
jq -cn --arg t "$review" '{type:"message",role:"assistant",outcome:{type:"committed"},content:[{type:"text",text:$t}]}'
served="${FIXTURE_VIBE_SERVED:-mistral-5-flash}"
if [ -n "${FIXTURE_VIBE_RAW_EXPORT:-}" ]; then
  printf '%s\n' "$FIXTURE_VIBE_RAW_EXPORT" > "$outdir/export.json"
elif [ -n "${FIXTURE_VIBE_EXPORT_CONFIG:-}" ]; then
  jq -nc --argjson cfg "$FIXTURE_VIBE_EXPORT_CONFIG" '{outcome:"finished",config:$cfg}' > "$outdir/export.json"
else
  jq -nc --arg m "$served" --arg mn "${FIXTURE_VIBE_MODEL_NAME:-}" \
    '{outcome:"finished",config:{active_model:$m,model_name:(if $mn == "" then null else $mn end)}}' > "$outdir/export.json"
fi
EOF
  chmod +x "$fake/vibe"
}

init_review_repo() {
  local repo="$1"
  git -C "$repo" init -q
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name "Test User"
  printf 'one\n' > "$repo/file.txt"
  git -C "$repo" add file.txt
  git -C "$repo" commit -q -m base
  printf 'two\n' > "$repo/file.txt"
  git -C "$repo" commit -q -am change
}

test_vibe_leg_and_zero_spend() {
  local work fake repo calls before select_out plugin collection base head
  work="$(mktemp -d)"; fake="$work/bin"; repo="$work/repo"; calls="$work/calls"
  mkdir -p "$fake" "$repo" "$work/free/.vibe" "$work/emptyhome" "$work/nohome"
  free_vibe_config "$work/free/.vibe/config.toml"
  install_vibe_stub "$fake"
  init_review_repo "$repo"
  # Issue #806: run from the temp repo so vibe config walks do not see a real ~/.vibe above the plugin clone.
  pushd "$repo" >/dev/null
  : > "$calls"

  run_vibe() {
    local -a env_args=() script_args=()
    local arg
    for arg in "$@"; do
      case "$arg" in
        *=*) env_args+=("$arg") ;;
        *) script_args+=("$arg") ;;
      esac
    done
    (
      cd "$repo"
      env -u VIBE_MODELS -u MISTRAL_API_KEY -u TRIBUNAL_VIBE_MODEL -u TRIBUNAL_VIBE_EFFORT -u TRIBUNAL_RISK -u TRIBUNAL_VIBE \
        PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/free/.vibe" \
        TRIBUNAL_LEG_ENV='FIXTURE_*' \
        FIXTURE_VIBE_CALLS="$calls" FIXTURE_VIBE_ARGS="$work/args" FIXTURE_VIBE_MODELS_SEEN="$work/models-seen" \
        ${env_args[@]+"${env_args[@]}"} bash "$PLUGIN_ROOT/scripts/run-vibe-review.sh" ${script_args[@]+"${script_args[@]}"}
    )
  }
  calls_n() { wc -l < "$calls" | tr -d ' '; }

  run_vibe TRIBUNAL_VIBE=off > "$work/off.json" 2>/dev/null || true
  tr_check "TRIBUNAL_VIBE=off emits disabled and does not launch" bash -c \
    'jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null && [ "$(wc -l < "$2" | tr -d " ")" = 0 ]' _ "$work/off.json" "$calls"

  run_vibe PATH="/usr/bin:/bin" TRIBUNAL_VIBE=auto > "$work/missing-auto.json" 2>/dev/null || true
  tr_check "auto disables when vibe is missing" jq -e '.provider=="vibe" and .status=="disabled"' "$work/missing-auto.json"
  run_vibe PATH="/usr/bin:/bin" TRIBUNAL_VIBE=on > "$work/missing-on.json" 2>/dev/null || true
  tr_check "on errors when vibe is missing" jq -e '.provider=="vibe" and .error=="Vibe CLI (vibe) not on PATH"' "$work/missing-on.json"

  run_vibe VIBE_HOME="$work/emptyhome" TRIBUNAL_VIBE=auto > "$work/noauth-auto.json" 2>/dev/null || true
  tr_check "auto disables when MISTRAL_API_KEY is missing" jq -e '.provider=="vibe" and .status=="disabled"' "$work/noauth-auto.json"
  run_vibe VIBE_HOME="$work/emptyhome" TRIBUNAL_VIBE=on > "$work/noauth-on.json" 2>/dev/null || true
  tr_check "on errors when MISTRAL_API_KEY is missing" jq -e '.provider=="vibe" and (.error|contains("not configured"))' "$work/noauth-on.json"
  tr_check "missing auth does not launch vibe" bash -c '[ "$(wc -l < "$1" | tr -d " ")" = 0 ]' _ "$calls"

  refuse() {
    local label="$1" dest="$2"
    shift 2
    local before
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" "$@" > "$dest" 2>/dev/null || true
    tr_check "$label emits disabled" jq -e '.provider=="vibe" and .status=="disabled"' "$dest"
    tr_check "$label does not launch vibe" bash -c '[ "$1" = "$2" ]' _ "$before" "$(calls_n)"
  }

  mkdir -p "$work/noconfig"
  refuse "missing config.toml" "$work/noconfig.json" VIBE_HOME="$work/noconfig"
  mkdir -p "$work/paid/.vibe"
  paid_vibe_config "$work/paid/.vibe/config.toml"
  refuse "paid model" "$work/paid.json" VIBE_HOME="$work/paid/.vibe"
  tr_check "paid refusal names the route" jq -e '.note|contains("paid route")' "$work/paid.json"
  mkdir -p "$work/nocache"
  cat > "$work/nocache/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
EOF
  refuse "missing cached_input_price" "$work/nocache.json" VIBE_HOME="$work/nocache"

  free_vibe_config "$work/free/.vibe/config.toml"
  mkdir -p "$repo/.vibe"
  printf 'active_model = "other"\n' > "$repo/.vibe/config.toml"
  git -C "$repo" add .vibe/config.toml
  git -C "$repo" commit -q -m "project vibe config"
  refuse "project .vibe/config.toml in the repo" "$work/project.json" VIBE_HOME="$work/free/.vibe"
  rm -rf "$repo/.vibe"
  git -C "$repo" add -A
  git -C "$repo" commit -q -m "drop project vibe config"
  git -C "$repo" reset --hard HEAD~2 >/dev/null
  local parent child
  parent="$work/parent"; child="$parent/repo"
  mkdir -p "$parent/.vibe" "$child"
  printf 'active_model = "other"\n' > "$parent/.vibe/config.toml"
  git -C "$child" init -q
  git -C "$child" config user.email test@example.com
  git -C "$child" config user.name "Test User"
  printf 'one\n' > "$child/file.txt"
  git -C "$child" add file.txt
  git -C "$child" commit -q -m base
  printf 'two\n' > "$child/file.txt"
  git -C "$child" commit -q -am change
  before="$(calls_n)"
  (cd "$child" && env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" MISTRAL_API_KEY=fixture \
    VIBE_HOME="$work/free/.vibe" TRIBUNAL_VIBE=on TRIBUNAL_BASE_REF=HEAD~1 TRIBUNAL_RISK=T2 \
    TRIBUNAL_LEG_ENV='FIXTURE_*' \
    FIXTURE_VIBE_CALLS="$calls" FIXTURE_VIBE_ARGS="$work/args" FIXTURE_VIBE_MODELS_SEEN="$work/models-seen" \
    bash "$PLUGIN_ROOT/scripts/run-vibe-review.sh") > "$work/ancestor.json" 2>/dev/null || true
  tr_check "ancestor .vibe/config.toml emits disabled" jq -e '.provider=="vibe" and .status=="disabled"' "$work/ancestor.json"
  tr_check "ancestor .vibe/config.toml does not launch vibe" bash -c '[ "$1" = "$2" ]' _ "$before" "$(calls_n)"

  printf 'VIBE_MODELS=mistral-5-flash\n' > "$work/free/.vibe/.env"
  refuse "VIBE_* in .env" "$work/dotenv-vibe.json" VIBE_HOME="$work/free/.vibe" VIBE_MODELS=bypass
  rm -f "$work/free/.vibe/.env"
  mkdir -p "$repo/relhome"
  paid_vibe_config "$repo/relhome/config.toml"
  before="$(calls_n)"
  (cd "$repo" && env PATH="$fake:/usr/bin:/bin" HOME="$work/free" MISTRAL_API_KEY=fixture \
    VIBE_HOME=relhome TRIBUNAL_VIBE=on TRIBUNAL_BASE_REF=HEAD~1 \
    TRIBUNAL_LEG_ENV='FIXTURE_*' \
    FIXTURE_VIBE_CALLS="$calls" FIXTURE_VIBE_ARGS="$work/args" FIXTURE_VIBE_MODELS_SEEN="$work/models-seen" \
    bash "$PLUGIN_ROOT/scripts/run-vibe-review.sh") > "$work/relative.json" 2>/dev/null || true
  tr_check "relative VIBE_HOME is gated before launch" bash -c \
    'jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null && [ "$2" = "$3" ]' _ "$work/relative.json" "$before" "$(calls_n)"
  rm -rf "$repo/relhome"

  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_RISK=T2 \
    VIBE_MODELS=should-not-leak FIXTURE_VIBE_EXTMON_SEEN="$work/extmon-seen" TRIBUNAL_BASE_REF=HEAD~1 > "$work/review.json" 2>/dev/null || true
  tr_check "zero-price review passes and stamps the served model" jq -e \
    '.provider=="vibe" and .model=="mistral-5-flash" and .summary.verdict=="APPROVE" and (.diff_stat|type)=="object"' "$work/review.json"
  tr_check "review argv is read-only and priced at zero" bash -c '
    grep -qxF -- --enabled-tools "$1" && grep -qxF -- read_file "$1" &&
    grep -qxF -- --max-price "$1" && grep -qxF -- 0 "$1" &&
    grep -qxF -- --model "$1" && grep -qxF -- mistral-5-flash "$1" &&
    grep -qxF -- --thinking "$1" && grep -qxF -- high "$1" &&
    ! grep -qxF -- --trust "$1" && ! grep -qxF -- --auto-approve "$1"' _ "$work/args"
  tr_check "stub env does not receive VIBE_MODELS" bash -c '[ "$(cat "$1")" = unset ]' _ "$work/models-seen"
  tr_check "stub env receives VIBE_DISABLE_EXTERNAL_MONITORING=1" bash -c '[ "$(cat "$1")" = 1 ]' _ "$work/extmon-seen"
  tr_check "stub env receives VIBE_EXPERIMENTAL_SHARED_APP_SERVER=0" grep -Fxq 0 "$work/extmon-seen.shared"
  tr_check "runner does not forward a VIBE_* glob" bash -c '
    grep -q "^mmo_vibe_exec " "$1" &&
    grep -q "tribunal_leg_env VIBE_HOME MISTRAL_API_KEY --" "$2" &&
    ! grep -E "tribunal_leg_env .*VIBE_\\*" "$1" "$2"' \
    _ "$PLUGIN_ROOT/scripts/run-vibe-review.sh" "$PLUGIN_ROOT/scripts/lib-panel.sh"

  # One long added line puts the cap between the bytes of a two-byte character.
  awk 'BEGIN { for (i=0; i<500000; i++) printf "é"; print "" }' > "$repo/file.txt"
  git -C "$repo" commit -q -am "large review diff"
  git -C "$repo" diff HEAD~1...HEAD --no-ext-diff --no-textconv > "$work/large.diff"
  head -c 921600 "$work/large.diff" > "$work/capped.diff"
  tr_check "large diff fixture cuts a UTF-8 character at the byte cap" bash -c '
    iconv -f UTF-8 -t UTF-8 "$1" >/dev/null &&
    ! iconv -f UTF-8 -t UTF-8 "$2" >/dev/null 2>&1
  ' _ "$work/large.diff" "$work/capped.diff"
  printf '%s\n' '#!/bin/sh' 'PATH=/usr/bin:/bin iconv "$@"' 'exit 1' > "$fake/iconv"
  chmod +x "$fake/iconv"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture TRIBUNAL_BASE_REF=HEAD~1 \
    TRIBUNAL_DIFF_LIMIT_BYTES=2097152 FIXTURE_VIBE_PROMPT_SEEN="$work/large-prompt.md" > "$work/large-review.json" 2>/dev/null || true
  tr_check "Vibe prompt file fits the 1 MiB limit and records truncation" bash -c '
    [ "$(wc -c < "$1")" -le 1048576 ] &&
    grep -Eq "Diff was truncated from [0-9]+ bytes to 921600 bytes" "$1" &&
    jq -e ".provider==\"vibe\" and .summary.verdict==\"APPROVE\" and .diff_stat.truncated==true" "$2" >/dev/null
  ' _ "$work/large-prompt.md" "$work/large-review.json"
  tr_check "Vibe prompt file is valid UTF-8 after truncation" bash -c '
    iconv -f UTF-8 -t UTF-8 "$1" >/dev/null
  ' _ "$work/large-prompt.md"
  printf '%s\n' '#!/bin/sh' 'exit 127' > "$fake/iconv"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture TRIBUNAL_BASE_REF=HEAD~1 \
    TRIBUNAL_DIFF_LIMIT_BYTES=2097152 > "$work/iconv-missing.json" 2>/dev/null || true
  tr_check "iconv exit 127 emits a named Vibe error" jq -e \
    '.provider=="vibe" and .error=="cannot append UTF-8 diff to prompt"' "$work/iconv-missing.json"
  rm -f "$fake/iconv"
  git -C "$repo" reset -q --hard HEAD~1

  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_VIBE_EFFORT=medium \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/m5-medium.json" 2>/dev/null || true
  tr_check "mistral-5-flash rejects medium effort without launching vibe" bash -c '
    jq -e ".provider==\"vibe\" and (.error|contains(\"medium is rejected by Mistral 5\"))" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/m5-medium.json" "$before" "$(calls_n)"

  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_RISK=T2 \
    TRIBUNAL_VIBE_MODEL=mistral-large-4 FIXTURE_VIBE_SERVED=mistral-large-4 \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/l4-t2.json" 2>/dev/null || true
  tr_check "explicit mistral-large-4 at T2 keeps medium effort" bash -c '
    jq -e ".provider==\"vibe\" and .model==\"mistral-large-4\" and .summary.verdict==\"APPROVE\"" "$1" >/dev/null &&
    grep -qxF -- --model "$2" && grep -qxF -- mistral-large-4 "$2" &&
    grep -qxF -- --thinking "$2" && grep -qxF -- medium "$2"' _ "$work/l4-t2.json" "$work/args"

  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_BASE_REF=HEAD~1 \
    --smoke > "$work/smoke.json" 2>/dev/null || true
  tr_check "zero-price smoke passes without diff_stat" jq -e \
    '.provider=="vibe" and .summary.verdict=="APPROVE" and (has("diff_stat")|not)' "$work/smoke.json"

  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_BASE_REF=HEAD~1 \
    FIXTURE_VIBE_SERVED=mistral-5-flash FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash-2612 > "$work/versioned.json" 2>/dev/null || true
  tr_check "versioned served backend model mistral-5-0-flash-2612 is accepted" jq -e \
    '.provider=="vibe" and .model=="mistral-5-0-flash-2612" and .summary.verdict=="APPROVE"' "$work/versioned.json"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_BASE_REF=HEAD~1 \
    FIXTURE_VIBE_SERVED=mistral-5-flash-0 > "$work/versioned-key.json" 2>/dev/null || true
  tr_check "versioned different config key mistral-5-flash-0 is rejected as model_family" jq -e \
    '.provider=="vibe" and (.error|contains("not the requested")) and (.error|contains("phase=model_family"))' "$work/versioned-key.json"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_BASE_REF=HEAD~1 \
    FIXTURE_VIBE_SERVED=other-model > "$work/wrong-model.json" 2>/dev/null || true
  tr_check "wrong served model is model_family" jq -e \
    '.provider=="vibe" and (.error|contains("not the requested")) and (.error|contains("phase=model_family"))' "$work/wrong-model.json"
  for missing_id_case in \
    'absent:{}' \
    'null:{"active_model":null}' \
    'empty_with_model_name:{"active_model":"","model_name":"mistral-5-0-flash"}'
  do
    mname="${missing_id_case%%:*}"; mcfg="${missing_id_case#*:}"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_BASE_REF=HEAD~1 \
      FIXTURE_VIBE_EXPORT_CONFIG="$mcfg" > "$work/missing-id-${mname}.json" 2>/dev/null || true
    tr_check "missing active_model identity ($mname) fails as model_family" jq -e \
      '.provider=="vibe" and (.error|contains("not the requested")) and (.error|contains("phase=model_family"))' \
      "$work/missing-id-${mname}.json"
  done
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_BASE_REF=HEAD~1 \
    FIXTURE_VIBE_FAIL=price FIXTURE_VIBE_OUTCOME=price_limit > "$work/limit.json" 2>/dev/null || true
  tr_check "price_limit outcome is a plan limit error" jq -e '.error|startswith("plan limit:")' "$work/limit.json"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_BASE_REF=HEAD~1 \
    FIXTURE_VIBE_FAIL=price FIXTURE_VIBE_RC=0 FIXTURE_VIBE_OUTCOME=price_limit > "$work/limit-zero.json" 2>/dev/null || true
  tr_check "exit 0 with price_limit is still a plan limit" jq -e \
    '.error|startswith("plan limit:") and contains("Vibe stopped at max-price 0")' "$work/limit-zero.json"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_BASE_REF=HEAD~1 \
    FIXTURE_VIBE_FAIL=nofinish FIXTURE_VIBE_RC=0 FIXTURE_VIBE_OUTCOME= > "$work/unfinished-empty.json" 2>/dev/null || true
  tr_check "exit 0 without a finished export fails" jq -e \
    '(.error|contains("without a finished run export")) and (.error|contains("outcome: missing")) and (.error|contains("plan limit:")|not)' \
    "$work/unfinished-empty.json"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_BASE_REF=HEAD~1 \
    FIXTURE_VIBE_FAIL=nofinish FIXTURE_VIBE_RC=0 FIXTURE_VIBE_OUTCOME=error > "$work/unfinished-error.json" 2>/dev/null || true
  tr_check "exit 0 with outcome error is not a finished run" jq -e \
    '(.error|contains("without a finished run export")) and (.error|contains("outcome: error")) and (.error|contains("plan limit:")|not)' \
    "$work/unfinished-error.json"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_BASE_REF=HEAD~1 \
    FIXTURE_VIBE_FAIL=key FIXTURE_VIBE_STDERR='Missing MISTRAL_API_KEY' FIXTURE_VIBE_OUTCOME=error \
    > "$work/missing-key.json" 2>/dev/null || true
  tr_check "Missing MISTRAL_API_KEY is not a plan limit" jq -e \
    '(.error|contains("Missing MISTRAL_API_KEY")) and (.error|contains("plan limit:")|not)' "$work/missing-key.json"

  mkdir -p "$work/shadowhome"
  cat > "$work/shadowhome/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-nano"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0

[[models]]
name = "mistral-5-flash"
alias = "other-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cat_fresh_now="$(date +%s)"
  cat > "$work/shadowhome/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$cat_fresh_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"aliases":["mistral-5-flash"],"parameters":{"reasoning":["low","high","max"]}},{"id":"mistral-5-0-nano","label":"Mistral 5 Nano","capabilities":{"function_calling":true},"aliases":["mistral-5-nano"],"parameters":{"reasoning":["low","high","max"]}}]}}}
EOF
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/shadowhome" TRIBUNAL_BASE_REF=HEAD~1 \
    FIXTURE_VIBE_SERVED=mistral-5-flash FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash \
    > "$work/shadow-mismatch.json" 2>/dev/null || true
  tr_check "row_key shadowing prevents accepting a mismatched backend from another row's name" jq -e \
    '.provider=="vibe" and (.error|contains("not the requested")) and (.error|contains("phase=model_family"))' \
    "$work/shadow-mismatch.json"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/shadowhome" TRIBUNAL_BASE_REF=HEAD~1 \
    FIXTURE_VIBE_SERVED=mistral-5-0-nano FIXTURE_VIBE_MODEL_NAME=mistral-5-0-nano \
    > "$work/shadow-active-mismatch.json" 2>/dev/null || true
  tr_check "backend catalog id does not authorize a different active_model key" jq -e \
    '.provider=="vibe" and (.error|contains("not the requested")) and (.error|contains("phase=model_family"))' \
    "$work/shadow-active-mismatch.json"

  mkdir -p "$work/catcustomhome"
  cat > "$work/catcustomhome/config.toml" <<'EOF'
[[models]]
name = "custom-backend"
alias = "mistral-5-0-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cat > "$work/catcustomhome/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$cat_fresh_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"aliases":["mistral-5-flash"],"parameters":{"reasoning":["low","high","max"]}}]}}}
EOF
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/catcustomhome" TRIBUNAL_BASE_REF=HEAD~1 \
    FIXTURE_VIBE_SERVED=mistral-5-flash FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash \
    > "$work/cat-custom-mismatch.json" 2>/dev/null || true
  tr_check "catalog lookup id does not mask a different configured backend" jq -e \
    '.provider=="vibe" and (.error|contains("not the requested")) and (.error|contains("phase=model_family"))' \
    "$work/cat-custom-mismatch.json"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/catcustomhome" TRIBUNAL_BASE_REF=HEAD~1 \
    FIXTURE_VIBE_SERVED=mistral-5-0-flash FIXTURE_VIBE_MODEL_NAME=custom-backend \
    > "$work/cat-custom-ok.json" 2>/dev/null || true
  tr_check "catalog-resolved key accepts matching active_model and configured custom backend" jq -e \
    '.provider=="vibe" and .model=="custom-backend" and .summary.verdict=="APPROVE"' \
    "$work/cat-custom-ok.json"
  tr_check "catalog-resolved route launches vibe with the verified row key" bash -c '
    grep -qxF -- --model "$1" && grep -qxF -- mistral-5-0-flash "$1"' _ "$work/args"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/catcustomhome" TRIBUNAL_BASE_REF=HEAD~1 \
    FIXTURE_VIBE_EXPORT_CONFIG='{"active_model":"mistral-5-flash"}' \
    > "$work/cat-custom-alias-only.json" 2>/dev/null || true
  tr_check "catalog-redirected route rejects alias-only export with missing model_name" jq -e \
    '.provider=="vibe" and (.error|contains("phase=model_family"))' "$work/cat-custom-alias-only.json"

  mkdir -p "$work/catdefaulthome"
  cat > "$work/catdefaulthome/config.toml" <<'EOF'
active_model = "mistral-5-flash"
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-0-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cat > "$work/catdefaulthome/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$cat_fresh_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"aliases":["mistral-5-flash"],"parameters":{"reasoning":["low","high","max"]}}]}}}
EOF
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/catdefaulthome" TRIBUNAL_VIBE_MODEL=default \
    TRIBUNAL_RISK=T2 TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-0-flash FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash \
    > "$work/cat-default-ok.json" 2>/dev/null || true
  tr_check "catalog-resolved default active_model pins the verified row key at launch" bash -c '
    jq -e ".provider==\"vibe\" and .model==\"mistral-5-0-flash\" and .summary.verdict==\"APPROVE\"" "$1" >/dev/null &&
    grep -qxF -- --model "$2" && grep -qxF -- mistral-5-0-flash "$2" &&
    grep -qxF -- --thinking "$2" && grep -qxF -- high "$2"' _ "$work/cat-default-ok.json" "$work/args"

  # Finding 2: export.json active_model/model_name check must not strip trailing newlines or coerce non-strings.
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_EXPORT_CONFIG='{"active_model":"mistral-5-flash\n","model_name":"mistral-5-0-flash"}' \
    > "$work/newline-active.json" 2>/dev/null || true
  tr_check "trailing newline in export active_model is rejected as model_family" jq -e \
    '.provider=="vibe" and (.error|contains("phase=model_family"))' "$work/newline-active.json"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_EXPORT_CONFIG='{"active_model":"mistral-5-flash","model_name":"mistral-5-0-flash\n"}' \
    > "$work/newline-modelname.json" 2>/dev/null || true
  tr_check "trailing newline in export model_name is rejected as model_family" jq -e \
    '.provider=="vibe" and (.error|contains("phase=model_family"))' "$work/newline-modelname.json"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_EXPORT_CONFIG='{"active_model":"mistral-5-flash","model_name":"mistral-5-0-\u0000flash"}' \
    > "$work/nul-modelname.json" 2>/dev/null || true
  tr_check "embedded NUL in export model_name is rejected as model_family" jq -e \
    '.provider=="vibe" and (.error|contains("phase=model_family"))' "$work/nul-modelname.json"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_EXPORT_CONFIG='{"active_model":"mistral-5-\u0000flash","model_name":"mistral-5-0-flash"}' \
    > "$work/nul-active.json" 2>/dev/null || true
  tr_check "embedded NUL in export active_model is rejected as model_family" jq -e \
    '.provider=="vibe" and (.error|contains("phase=model_family"))' "$work/nul-active.json"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_RAW_EXPORT=$'{"outcome":"finished","config":{"active_model":"other-model","model_name":"other"}}\n{"outcome":"finished","config":{"active_model":"mistral-5-flash","model_name":"mistral-5-0-flash"}}' \
    > "$work/multi-obj-export.json" 2>/dev/null || true
  tr_check "multi-object export.json is rejected rather than trusting last object" jq -e \
    '.provider=="vibe" and (.error|contains("without a finished run export")) and (has("summary")|not)' "$work/multi-obj-export.json"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_EXPORT_CONFIG='{"active_model":123,"model_name":"mistral-5-0-flash"}' \
    > "$work/nonstring-active.json" 2>/dev/null || true
  tr_check "non-string export active_model is rejected as model_family" jq -e \
    '.provider=="vibe" and (.error|contains("phase=model_family"))' "$work/nonstring-active.json"

  mkdir -p "$work/mutcat"
  cat > "$work/mutcat/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-0-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0

[[models]]
name = "mistral-5-1-flash"
alias = "mistral-5-1-flash"
provider = "mistral"
input_price = 1
output_price = 2
cached_input_price = 0
EOF
  cat > "$work/mutcat/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$cat_fresh_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"aliases":["mistral-5-flash"],"parameters":{"reasoning":["low","high","max"]}}]}}}
EOF
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/mutcat" TRIBUNAL_BASE_REF=HEAD~1 \
    FIXTURE_VIBE_SERVED=mistral-5-1-flash FIXTURE_VIBE_MODEL_NAME=mistral-5-1-flash \
    FIXTURE_VIBE_REWRITE_TARGET="$work/mutcat/model_catalog_cache.json" \
    FIXTURE_VIBE_REWRITE_CATALOG="{\"acct\":{\"stored_at_timestamp\":$cat_fresh_now,\"payload\":{\"models\":[{\"id\":\"mistral-5-1-flash\",\"label\":\"Mistral 5.1 Flash\",\"capabilities\":{\"function_calling\":true},\"aliases\":[\"mistral-5-flash\"],\"parameters\":{\"reasoning\":[\"low\",\"high\",\"max\"]}}]}}}" \
    > "$work/mutcat-mismatch.json" 2>/dev/null || true
  tr_check "mid-run catalog refresh cannot swap the post-launch verification target" jq -e \
    '.provider=="vibe" and (.error|contains("not the requested")) and (.error|contains("phase=model_family"))' \
    "$work/mutcat-mismatch.json"

  mkdir -p "$work/defaulthome"
  cat > "$work/defaulthome/config.toml" <<'EOF'
active_model = "mistral-5-flash"
[[models]]
name = "mistral-5-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cat > "$work/defaulthome/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$cat_fresh_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"aliases":["mistral-5-flash"],"parameters":{"reasoning":["low","high","max"]}}]}}}
EOF
  info_ok="$(
    env VIBE_HOME="$work/catcustomhome" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route_info mistral-5-flash ""' _ "$PLUGIN_ROOT"
  )"
  tr_check "mmo_vibe_require_free_route_info atomically emits verified route for custom backend" bash -c '
    [ "$1" = $'"'"'mistral-5-flash\nmistral-5-0-flash\ncustom-backend\n\nhigh'"'"' ]' _ "$info_ok"
  info_cat="$(
    env VIBE_HOME="$work/defaulthome" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route_info default ""' _ "$PLUGIN_ROOT"
  )"
  tr_check "mmo_vibe_require_free_route_info atomically emits 4-line route with catalog id" bash -c '
    [ "$1" = $'"'"'mistral-5-flash\nmistral-5-flash\nmistral-5-flash\nmistral-5-0-flash'"'"' ]' _ "$info_cat"
  info_paid=""
  info_paid_rc=0
  info_paid="$(
    env VIBE_HOME="$work/paid/.vibe" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route_info mistral-5-flash ""' _ "$PLUGIN_ROOT" 2>/dev/null
  )" || info_paid_rc=$?
  tr_check "mmo_vibe_require_free_route_info refuses paid routes with empty stdout" bash -c '
    [ "$1" -ne 0 ] && [ -z "$2" ]' _ "$info_paid_rc" "$info_paid"
  tr_check "run-vibe-review resolves route exclusively through mmo_vibe_require_free_route_info" bash -c '
    grep -qF "mmo_vibe_require_free_route_info" "$1" && ! grep -qF "tribunal_vibe_resolve_expected" "$1"' _ "$PLUGIN_ROOT/scripts/run-vibe-review.sh"

  mkdir -p "$work/nlhome"
  cat > "$work/nlhome/config.toml" <<'EOF'
[[models]]
name = "bad\nbackend"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  info_nl=""
  info_nl_rc=0
  info_nl="$(
    env VIBE_HOME="$work/nlhome" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route_info mistral-5-flash ""' _ "$PLUGIN_ROOT" 2>/dev/null
  )" || info_nl_rc=$?
  tr_check "mmo_vibe_require_free_route_info refuses newline-containing backend names" bash -c '
    [ "$1" -ne 0 ] && [ -z "$2" ]' _ "$info_nl_rc" "$info_nl"

  mkdir -p "$work/ctrlhome"
  cat > "$work/ctrlhome/config.toml" <<'EOF'
[[models]]
name = "bad\t\u001bbackend"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  info_ctrl=""
  info_ctrl_rc=0
  info_ctrl="$(
    env VIBE_HOME="$work/ctrlhome" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route_info mistral-5-flash ""' _ "$PLUGIN_ROOT" 2>/dev/null
  )" || info_ctrl_rc=$?
  tr_check "mmo_vibe_require_free_route_info refuses tab and ESC control characters" bash -c '
    [ "$1" -ne 0 ] && [ -z "$2" ]' _ "$info_ctrl_rc" "$info_ctrl"

  mkdir -p "$work/emptyaliashome"
  cat > "$work/emptyaliashome/config.toml" <<'EOF'
[[models]]
name = "mistral-5-flash"
alias = ""
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  empty_alias_pre_rc=0
  env VIBE_HOME="$work/emptyaliashome" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route mistral-5-flash ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || empty_alias_pre_rc=$?
  empty_alias_info_rc=0
  env VIBE_HOME="$work/emptyaliashome" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route_info mistral-5-flash ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || empty_alias_info_rc=$?
  tr_check "explicit empty alias is refused by both preflight and route info" bash -c '
    [ "$1" -ne 0 ] && [ "$2" -ne 0 ]' _ "$empty_alias_pre_rc" "$empty_alias_info_rc"

  mkdir -p "$work/badcathome"
  cat > "$work/badcathome/config.toml" <<'EOF'
[[models]]
name = "good-backend"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cat > "$work/badcathome/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$cat_fresh_now,"payload":{"models":[{"id":"bad\u2028id","label":"Bad Cat","capabilities":{"function_calling":true},"aliases":["good-backend"],"parameters":{"reasoning":["low","high","max"]}}]}}}
EOF
  bad_cat_pre_rc=0
  env VIBE_HOME="$work/badcathome" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route mistral-5-flash ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || bad_cat_pre_rc=$?
  bad_cat_info_rc=0
  env VIBE_HOME="$work/badcathome" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route_info mistral-5-flash ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || bad_cat_info_rc=$?
  tr_check "U+2028 in backend catalog id is refused by both preflight and launch" bash -c '
    [ "$1" -ne 0 ] && [ "$2" -ne 0 ]' _ "$bad_cat_pre_rc" "$bad_cat_info_rc"

  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/defaulthome" TRIBUNAL_VIBE_MODEL=default \
    TRIBUNAL_RISK=T2 TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-flash > "$work/default-model.json" 2>/dev/null || true
  tr_check "TRIBUNAL_VIBE_MODEL=default omits --model, follows active_model, and selects high at T2 for Mistral 5" bash -c '
    jq -e ".provider==\"vibe\" and .model==\"mistral-5-flash\" and .summary.verdict==\"APPROVE\"" "$1" >/dev/null &&
    ! grep -qxF -- --model "$2" &&
    grep -qxF -- --thinking "$2" && grep -qxF -- high "$2"' _ "$work/default-model.json" "$work/args"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/defaulthome" TRIBUNAL_VIBE_MODEL=default \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-flash FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash \
    > "$work/catalog-canonical.json" 2>/dev/null || true
  tr_check "catalog-resolved canonical model mistral-5-0-flash is accepted for mistral-5-flash" jq -e \
    '.provider=="vibe" and .model=="mistral-5-0-flash" and .summary.verdict=="APPROVE"' "$work/catalog-canonical.json"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/defaulthome" TRIBUNAL_VIBE_MODEL=default \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=default > "$work/default-mismatch.json" 2>/dev/null || true
  tr_check "default route rejects a served model other than active_model" jq -e \
    '.provider=="vibe" and (.error|contains("not the requested")) and (.error|contains("phase=model_family"))' \
    "$work/default-mismatch.json"

  mkdir -p "$work/aliashome"
  cat > "$work/aliashome/config.toml" <<'EOF'
active_model = "local-review"
[[models]]
name = "mistral-5-flash"
alias = "local-review"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/aliashome" TRIBUNAL_VIBE_MODEL=local-review \
    TRIBUNAL_RISK=T2 TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=local-review FIXTURE_VIBE_MODEL_NAME=mistral-5-flash-0 \
    > "$work/alias.json" 2>/dev/null || true
  tr_check "custom alias stamps the served backend model and selects high at T2 for Mistral 5" bash -c '
    jq -e ".provider==\"vibe\" and .model==\"mistral-5-flash-0\" and .summary.verdict==\"APPROVE\"" "$1" >/dev/null &&
    grep -qxF -- --thinking "$2" && grep -qxF -- high "$2"' _ "$work/alias.json" "$work/args"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/aliashome" TRIBUNAL_VIBE_MODEL=local-review \
    TRIBUNAL_VIBE_EFFORT=medium TRIBUNAL_BASE_REF=HEAD~1 > "$work/alias-medium.json" 2>/dev/null || true
  tr_check "custom alias pointing to Mistral 5 rejects medium effort without launching vibe" bash -c '
    jq -e ".provider==\"vibe\" and (.error|contains(\"medium is rejected by Mistral 5\"))" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/alias-medium.json" "$before" "$(calls_n)"
  tr_check "custom alias is passed as --model" bash -c \
    'grep -qxF -- --model "$1" && grep -qxF -- local-review "$1"' _ "$work/args"

  run_vibe TRIBUNAL_VIBE=sideways > "$work/bad-toggle.json" 2>/dev/null || true
  tr_check "invalid TRIBUNAL_VIBE is an error" jq -e '.error|contains("invalid TRIBUNAL_VIBE")' "$work/bad-toggle.json"
  run_vibe --nope > "$work/usage.json" 2>/dev/null || true
  tr_check "unknown arguments are a usage error" jq -e '.error|contains("Usage: run-vibe-review.sh")' "$work/usage.json"

  tr_check "panel size accepts 2 and 8 and rejects 9" bash -c '
    . "$1/scripts/lib.sh"
    [ "$(TRIBUNAL_PANEL_SIZE=2 tribunal_panel_size)" = 2 ] &&
    [ "$(TRIBUNAL_PANEL_SIZE=8 tribunal_panel_size)" = 8 ] &&
    [ "$(TRIBUNAL_MIN_OK_LEGS=8 tribunal_min_ok_legs)" = 8 ] &&
    ! TRIBUNAL_PANEL_SIZE=9 tribunal_panel_size >/dev/null 2>&1 &&
    ! TRIBUNAL_MIN_OK_LEGS=9 tribunal_min_ok_legs >/dev/null 2>&1' _ "$PLUGIN_ROOT"

  select_out="$(
    env -u MISTRAL_API_KEY PATH="/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/emptyhome" \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS; tribunal_select_panel; printf "%s\n" "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
  )"
  tr_check "unconfigured vibe is excluded from backups" bash -c '! printf "%s\n" "$1" | grep -qx vibe' _ "$select_out"
  for cli in codex grok muse agy qwen dsh; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$fake/$cli"
  done
  cat > "$fake/claude" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = auth ] && [ "${2:-}" = status ] || exit 0
printf '%s\n' '{"loggedIn":true}'
EOF
  chmod +x "$fake/codex" "$fake/grok" "$fake/muse" "$fake/agy" "$fake/qwen" "$fake/dsh" "$fake/claude"
  select_out="$(
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/free/.vibe" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE; tribunal_select_panel; printf "%s\n" "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
  )"
  tr_check "zero-priced vibe is a backup when the panel is full" bash -c 'printf "%s\n" "$1" | grep -qx vibe' _ "$select_out"

  select_l4="$(
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/free/.vibe" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_VIBE=on TRIBUNAL_VIBE_MODEL=mistral-large-4 \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE TRIBUNAL_RISK; tribunal_select_panel; printf "%s\n" "${TRIBUNAL_VIBE_EFFORT:-}"' _ "$PLUGIN_ROOT"
  )"
  tr_check "select_panel at T2 with TRIBUNAL_VIBE_MODEL=mistral-large-4 exports medium effort" bash -c '[ "$1" = medium ]' _ "$select_l4"
  select_def_m5="$(
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/defaulthome" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_VIBE=on TRIBUNAL_VIBE_MODEL=default \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE TRIBUNAL_RISK; tribunal_select_panel; printf "%s\n" "${TRIBUNAL_VIBE_EFFORT:-}"' _ "$PLUGIN_ROOT"
  )"
  tr_check "select_panel at T2 with TRIBUNAL_VIBE_MODEL=default pointing to Mistral 5 exports high effort" bash -c '[ "$1" = high ]' _ "$select_def_m5"

  sed 's/^T2	vibe	mistral-5-flash	high/T2	vibe	mistral-5-flash	low/' "$PLUGIN_ROOT/scripts/review-panel.tsv" > "$work/panel-low.tsv"
  mkdir -p "$work/nanohome"
  cat > "$work/nanohome/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-nano"
alias = "mistral-5-nano"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  select_custom_low="$(
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/nanohome" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_REVIEW_PANEL="$work/panel-low.tsv" TRIBUNAL_VIBE=on TRIBUNAL_VIBE_MODEL=mistral-5-nano \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE TRIBUNAL_RISK; tribunal_select_panel; printf "%s\n" "${TRIBUNAL_VIBE_EFFORT:-}"' _ "$PLUGIN_ROOT"
  )"
  tr_check "select_panel preserves compatible custom T2 low effort when overridden to mistral-5-nano" bash -c '[ "$1" = low ]' _ "$select_custom_low"

  sed 's/^T2	vibe	mistral-5-flash	high/T2	vibe	mistral-5-nano	high/' "$PLUGIN_ROOT/scripts/review-panel.tsv" > "$work/panel-nano-high.tsv"
  select_custom_high="$(
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/free/.vibe" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_REVIEW_PANEL="$work/panel-nano-high.tsv" TRIBUNAL_VIBE=on TRIBUNAL_VIBE_MODEL=mistral-large-4 \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE TRIBUNAL_RISK; tribunal_select_panel; printf "%s\n" "${TRIBUNAL_VIBE_EFFORT:-}"' _ "$PLUGIN_ROOT"
  )"
  tr_check "select_panel preserves compatible custom T2 high effort when overridden to mistral-large-4" bash -c '[ "$1" = high ]' _ "$select_custom_high"

  mkdir -p "$work/mixedrowhome"
  cat > "$work/mixedrowhome/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "local-review"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0

[[models]]
name = "local-review"
alias = ""
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  select_mixed="$(
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/mixedrowhome" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_VIBE_MODEL=local-review \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE TRIBUNAL_RISK; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do if [ -n "$leg" ]; then printf "BACKUP %s\n" "$leg"; fi; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
  )"
  tr_check "select_panel excludes vibe when any config row has an explicit empty alias" bash -c '
    printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
    ! printf "%s\n" "$1" | grep -qx "BACKUP vibe"' _ "$select_mixed"

  mkdir -p "$work/distinctaliashome"
  cat > "$work/distinctaliashome/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "local-review"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0

[[models]]
name = "local-review"
alias = "other-alias"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  select_distinct="$(
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/distinctaliashome" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_VIBE=on TRIBUNAL_VIBE_MODEL=local-review \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE TRIBUNAL_RISK; tribunal_select_panel; printf "%s\n" "${TRIBUNAL_VIBE_EFFORT:-}"' _ "$PLUGIN_ROOT"
  )"
  tr_check "select_panel resolves distinct alias row and selects high for Mistral 5" bash -c '[ "$1" = high ]' _ "$select_distinct"

  for bad_name_spec in \
    'missing_name:# missing name' \
    'empty_name:name = ""' \
    'blank_name:name = "   "' \
    'nonstring_name:name = 123'
  do
    bad_label="${bad_name_spec%%:*}"
    bad_line="${bad_name_spec#*:}"
    bad_home="$work/badaliasless_${bad_label}"
    mkdir -p "$bad_home"
    cat > "$bad_home/config.toml" <<EOF
[[models]]
name = "mistral-5-0-flash"
alias = "local-review"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0

[[models]]
$bad_line
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
    bad_pre_rc=0
    env VIBE_HOME="$bad_home" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route local-review ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || bad_pre_rc=$?
    bad_info_rc=0
    env VIBE_HOME="$bad_home" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route_info local-review ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || bad_info_rc=$?
    select_bad_name="$(
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$bad_home" MISTRAL_API_KEY=fixture \
        DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
        TRIBUNAL_VIBE_MODEL=local-review \
        bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE TRIBUNAL_RISK; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do if [ -n "$leg" ]; then printf "BACKUP %s\n" "$leg"; fi; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
    )"
    tr_check "malformed alias-less row ($bad_label) excludes vibe and fails preflight/info" bash -c '
      [ "$1" -ne 0 ] && [ "$2" -ne 0 ] &&
      printf "%s\n" "$3" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
      ! printf "%s\n" "$3" | grep -qx "BACKUP vibe"' _ "$bad_pre_rc" "$bad_info_rc" "$select_bad_name"
  done

  for inh_bad in medium xhigh default; do
    inh_dir="$work/inh_trib_${inh_bad}"
    mkdir -p "$inh_dir"
    cat > "$inh_dir/config.toml" <<EOF
active_model = "local-m5"

[[models]]
name = "mistral-5-0-flash"
alias = "local-m5"
provider = "mistral"
thinking = "$inh_bad"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$inh_dir" TRIBUNAL_VIBE_MODEL=default \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/inh-${inh_bad}.json" 2>/dev/null || true
    tr_check "standalone review rejects inherited thinking=$inh_bad on Mistral 5 without launch" bash -c '
      jq -e ".provider==\"vibe\" and (.error|contains(\"is rejected by Mistral 5\"))" "$1" >/dev/null &&
      [ "$2" = "$3" ]' _ "$work/inh-${inh_bad}.json" "$before" "$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$inh_dir" TRIBUNAL_VIBE_MODEL=default \
      TRIBUNAL_VIBE_EFFORT=high TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=local-m5 \
      FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash > "$work/inh-${inh_bad}-override.json" 2>/dev/null || true
    tr_check "explicit TRIBUNAL_VIBE_EFFORT=high overrides inherited thinking=$inh_bad" jq -e \
      '.provider=="vibe" and .summary.verdict=="APPROVE"' "$work/inh-${inh_bad}-override.json"
  done

  mkdir -p "$work/ambigbackend"
  cat > "$work/ambigbackend/config.toml" <<'EOF'
[[models]]
name = "shared-backend"
alias = "local-review"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cat > "$work/ambigbackend/model_catalog_cache.json" <<EOF
{
  "acct-1":{"stored_at_timestamp":$cat_fresh_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"aliases":["shared-backend"],"parameters":{"reasoning":["low","high","max"]}}]}},
  "acct-2":{"stored_at_timestamp":$cat_fresh_now,"payload":{"models":[{"id":"mistral-5-0-nano","label":"Mistral 5 Nano","capabilities":{"function_calling":true},"aliases":["shared-backend"],"parameters":{"reasoning":["low","high","max"]}}]}}
}
EOF
  amb_pre=0; env VIBE_HOME="$work/ambigbackend" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route local-review ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || amb_pre=$?
  amb_info=0; env VIBE_HOME="$work/ambigbackend" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route_info local-review ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || amb_info=$?
  select_amb="$(
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/ambigbackend" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_VIBE_MODEL=local-review \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE TRIBUNAL_RISK; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do if [ -n "$leg" ]; then printf "BACKUP %s\n" "$leg"; fi; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
  )"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/ambigbackend" TRIBUNAL_VIBE_MODEL=local-review \
    TRIBUNAL_RISK=T2 TRIBUNAL_BASE_REF=HEAD~1 > "$work/ambigbackend.json" 2>/dev/null || true
  tr_check "ambiguous backend catalog alias excludes vibe and refuses launch" bash -c '
    [ "$1" -ne 0 ] && [ "$2" -ne 0 ] &&
    printf "%s\n" "$3" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
    ! printf "%s\n" "$3" | grep -qx "BACKUP vibe" &&
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$4" >/dev/null &&
    [ "$5" = "$6" ]' _ "$amb_pre" "$amb_info" "$select_amb" "$work/ambigbackend.json" "$before" "$(calls_n)"

  mkdir -p "$work/nontablehome"
  cat > "$work/nontablehome/config.toml" <<'EOF'
models = [123, { name = "mistral-5-0-flash", alias = "local-review", provider = "mistral", input_price = 0, output_price = 0, cached_input_price = 0 }]
EOF
  nt_pre=0; env VIBE_HOME="$work/nontablehome" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route local-review ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || nt_pre=$?
  nt_info=0; env VIBE_HOME="$work/nontablehome" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route_info local-review ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || nt_info=$?
  select_nt="$(
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/nontablehome" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_VIBE_MODEL=local-review \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE TRIBUNAL_RISK; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do if [ -n "$leg" ]; then printf "BACKUP %s\n" "$leg"; fi; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
  )"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/nontablehome" TRIBUNAL_VIBE_MODEL=local-review \
    TRIBUNAL_RISK=T2 TRIBUNAL_BASE_REF=HEAD~1 > "$work/nontable.json" 2>/dev/null || true
  tr_check "non-table models entry excludes vibe and refuses launch" bash -c '
    [ "$1" -ne 0 ] && [ "$2" -ne 0 ] &&
    printf "%s\n" "$3" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
    ! printf "%s\n" "$3" | grep -qx "BACKUP vibe" &&
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$4" >/dev/null &&
    [ "$5" = "$6" ]' _ "$nt_pre" "$nt_info" "$select_nt" "$work/nontable.json" "$before" "$(calls_n)"

  mkdir -p "$work/catmerge"
  cat > "$work/catmerge/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-0-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0

[[models]]
alias = "mistral-5-flash"
thinking = "medium"
EOF
  cat > "$work/catmerge/model_catalog_cache.json" <<'EOF'
{"acct":{"payload":{"models":[{"id":"mistral-5-0-flash","aliases":["mistral-5-flash"]}]}}}
EOF
  catmerge_pre=0; env VIBE_HOME="$work/catmerge" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route mistral-5-0-flash ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || catmerge_pre=$?
  catmerge_info=0; env VIBE_HOME="$work/catmerge" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route_info mistral-5-flash ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || catmerge_info=$?
  select_catmerge="$(
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/catmerge" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE TRIBUNAL_RISK; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do if [ -n "$leg" ]; then printf "BACKUP %s\n" "$leg"; fi; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
  )"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/catmerge" TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/catmerge-bad.json" 2>/dev/null || true
  tr_check "partial [[models]] row fails preflight/info, excludes vibe, and refuses launch" bash -c '
    [ "$1" -ne 0 ] && [ "$2" -ne 0 ] &&
    printf "%s\n" "$3" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
    ! printf "%s\n" "$3" | grep -qx "BACKUP vibe" &&
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$4" >/dev/null &&
    [ "$5" = "$6" ]' _ "$catmerge_pre" "$catmerge_info" "$select_catmerge" "$work/catmerge-bad.json" "$before" "$(calls_n)"

  mkdir -p "$work/tlevels"
  cat > "$work/tlevels/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
thinking_levels = ["low", "medium"]
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/tlevels" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/tlevels-bad.json" 2>/dev/null || true
  tr_check "standalone review rejects curated thinking_levels defaulting to medium on Mistral 5 without launch" bash -c '
    jq -e ".provider==\"vibe\" and (.error|contains(\"is rejected by Mistral 5\"))" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/tlevels-bad.json" "$before" "$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/tlevels" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_VIBE_EFFORT=high TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-flash \
    FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash > "$work/tlevels-ok.json" 2>/dev/null || true
  tr_check "explicit TRIBUNAL_VIBE_EFFORT=high overrides curated thinking_levels default" jq -e \
    '.provider=="vibe" and .summary.verdict=="APPROVE"' "$work/tlevels-ok.json"

  mkdir -p "$work/wsbackend"
  cat > "$work/wsbackend/config.toml" <<'EOF'
[[models]]
name = "   "
alias = "local-review"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  ws_pre=0; env VIBE_HOME="$work/wsbackend" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route local-review ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || ws_pre=$?
  ws_info=0; env VIBE_HOME="$work/wsbackend" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route_info local-review ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || ws_info=$?
  select_ws="$(
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/wsbackend" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_VIBE_MODEL=local-review \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE TRIBUNAL_RISK; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do if [ -n "$leg" ]; then printf "BACKUP %s\n" "$leg"; fi; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
  )"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/wsbackend" TRIBUNAL_VIBE_MODEL=local-review \
    TRIBUNAL_RISK=T2 TRIBUNAL_BASE_REF=HEAD~1 > "$work/wsbackend.json" 2>/dev/null || true
  tr_check "whitespace-only backend name excludes vibe and refuses launch" bash -c '
    [ "$1" -ne 0 ] && [ "$2" -ne 0 ] &&
    printf "%s\n" "$3" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
    ! printf "%s\n" "$3" | grep -qx "BACKUP vibe" &&
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$4" >/dev/null &&
    [ "$5" = "$6" ]' _ "$ws_pre" "$ws_info" "$select_ws" "$work/wsbackend.json" "$before" "$(calls_n)"

  mkdir -p "$work/unpricedcanon"
  cat > "$work/unpricedcanon/config.toml" <<'EOF'
[[models]]
name = "mistral-large-4-0"
alias = "mistral-large-4-0"
provider = "mistral"

[[models]]
name = "mistral-large-4-0"
alias = "mistral-large-4"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  uc_pre=0; env VIBE_HOME="$work/unpricedcanon" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route mistral-large-4-0 ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || uc_pre=$?
  uc_info=0; env VIBE_HOME="$work/unpricedcanon" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route_info mistral-large-4-0 ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || uc_info=$?
  select_uc="$(
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/unpricedcanon" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_VIBE_MODEL=mistral-large-4-0 \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE TRIBUNAL_RISK; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do if [ -n "$leg" ]; then printf "BACKUP %s\n" "$leg"; fi; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
  )"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/unpricedcanon" TRIBUNAL_VIBE_MODEL=mistral-large-4-0 \
    TRIBUNAL_RISK=T2 TRIBUNAL_BASE_REF=HEAD~1 > "$work/unpricedcanon.json" 2>/dev/null || true
  tr_check "alias row zero prices cannot supply missing canonical prices" bash -c '
    [ "$1" -ne 0 ] && [ "$2" -ne 0 ] &&
    printf "%s\n" "$3" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
    ! printf "%s\n" "$3" | grep -qx "BACKUP vibe" &&
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$4" >/dev/null &&
    [ "$5" = "$6" ]' _ "$uc_pre" "$uc_info" "$select_uc" "$work/unpricedcanon.json" "$before" "$(calls_n)"

  xacct_now="$(date +%s)"
  mkdir -p "$work/xacctmerge"
  cat > "$work/xacctmerge/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-0-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cat > "$work/xacctmerge/model_catalog_cache.json" <<EOF
{
  "acct-1":{"stored_at_timestamp":$xacct_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"parameters":{"reasoning":["low","high","max"]}}]}},
  "acct-2":{"stored_at_timestamp":$xacct_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"parameters":{"reasoning":["low","medium"]}}]}}
}
EOF
  xm_pre=0; env VIBE_HOME="$work/xacctmerge" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route mistral-5-0-flash ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || xm_pre=$?
  xm_info=0; env VIBE_HOME="$work/xacctmerge" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route_info mistral-5-0-flash ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || xm_info=$?
  select_xm="$(
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/xacctmerge" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE TRIBUNAL_RISK; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do if [ -n "$leg" ]; then printf "BACKUP %s\n" "$leg"; fi; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
  )"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/xacctmerge" TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/xacctmerge.json" 2>/dev/null || true
  tr_check "inconsistent cross-account reasoning defaults fail closed before launch" bash -c '
    [ "$1" -ne 0 ] && [ "$2" -ne 0 ] &&
    printf "%s\n" "$3" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
    ! printf "%s\n" "$3" | grep -qx "BACKUP vibe" &&
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$4" >/dev/null &&
    [ "$5" = "$6" ]' _ "$xm_pre" "$xm_info" "$select_xm" "$work/xacctmerge.json" "$before" "$(calls_n)"

  mkdir -p "$work/catmapoverride"
  cat > "$work/catmapoverride/config.toml" <<'EOF'
active_model = "mistral-5-0-flash"
catalog_model_aliases = { "mistral-5-0-flash" = ["local"] }

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-0-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cm_pre=0; env VIBE_HOME="$work/catmapoverride" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route default ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || cm_pre=$?
  cm_info=0; env VIBE_HOME="$work/catmapoverride" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route_info default ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || cm_info=$?
  select_cm="$(
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/catmapoverride" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_VIBE_MODEL=default \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE TRIBUNAL_RISK; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do if [ -n "$leg" ]; then printf "BACKUP %s\n" "$leg"; fi; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
  )"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/catmapoverride" TRIBUNAL_VIBE_MODEL=default \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/catmapoverride.json" 2>/dev/null || true
  tr_check "configured catalog_model_aliases override excludes vibe and refuses launch" bash -c '
    [ "$1" -ne 0 ] && [ "$2" -ne 0 ] &&
    printf "%s\n" "$3" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
    ! printf "%s\n" "$3" | grep -qx "BACKUP vibe" &&
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$4" >/dev/null &&
    [ "$5" = "$6" ]' _ "$cm_pre" "$cm_info" "$select_cm" "$work/catmapoverride.json" "$before" "$(calls_n)"

  mkdir -p "$work/fraghome/config.d"
  cat > "$work/fraghome/config.toml" <<'EOF'
active_model = "mistral-5-0-flash"

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-0-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cat > "$work/fraghome/config.d/01-override.toml" <<'EOF'
compaction_model = "mistral-large-4-0"
EOF
  fg_pre=0; env VIBE_HOME="$work/fraghome" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route default ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || fg_pre=$?
  fg_info=0; env VIBE_HOME="$work/fraghome" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route_info default ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || fg_info=$?
  select_fg="$(
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/fraghome" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_VIBE_MODEL=default \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE TRIBUNAL_RISK; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do if [ -n "$leg" ]; then printf "BACKUP %s\n" "$leg"; fi; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
  )"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/fraghome" TRIBUNAL_VIBE_MODEL=default \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/fraghome.json" 2>/dev/null || true
  tr_check "config.d fragment excludes vibe and refuses launch" bash -c '
    [ "$1" -ne 0 ] && [ "$2" -ne 0 ] &&
    printf "%s\n" "$3" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
    ! printf "%s\n" "$3" | grep -qx "BACKUP vibe" &&
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$4" >/dev/null &&
    [ "$5" = "$6" ]' _ "$fg_pre" "$fg_info" "$select_fg" "$work/fraghome.json" "$before" "$(calls_n)"

  mkdir -p "$work/catreasonbad"
  cat > "$work/catreasonbad/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-0-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cat > "$work/catreasonbad/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"parameters":{"reasoning":["low","medium"]}}]}}}
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/catreasonbad" TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/catreasonbad.json" 2>/dev/null || true
  tr_check "standalone review rejects catalog reasoning=[low,medium] default without launch" bash -c '
    jq -e ".provider==\"vibe\" and (.error|contains(\"is rejected by Mistral 5\"))" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/catreasonbad.json" "$before" "$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/catreasonbad" TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
    TRIBUNAL_VIBE_EFFORT=high TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-0-flash \
    FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash > "$work/catreasonbad-ok.json" 2>/dev/null || true
  tr_check "explicit TRIBUNAL_VIBE_EFFORT=high overrides catalog reasoning default" jq -e \
    '.provider=="vibe" and .summary.verdict=="APPROVE"' "$work/catreasonbad-ok.json"

  mkdir -p "$work/catreasonkeep"
  cat > "$work/catreasonkeep/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-0-flash"
provider = "mistral"
thinking_levels = ["low", "medium"]
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cat > "$work/catreasonkeep/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"parameters":{"reasoning":["low","high","max"]}}]}}}
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/catreasonkeep" TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/catreasonkeep.json" 2>/dev/null || true
  tr_check "standalone review fails closed when catalog high conflicts with local thinking_levels=[low,medium]" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/catreasonkeep.json" "$before" "$(calls_n)"

  mkdir -p "$work/catreasonok"
  cat > "$work/catreasonok/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-0-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cp "$work/catreasonkeep/model_catalog_cache.json" "$work/catreasonok/model_catalog_cache.json"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/catreasonok" TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-0-flash \
    FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash > "$work/catreasonok.json" 2>/dev/null || true
  tr_check "standalone review succeeds with fresh catalog high and no local thinking overrides" jq -e \
    '.provider=="vibe" and .summary.verdict=="APPROVE"' "$work/catreasonok.json"

  mkdir -p "$work/catdisabled"
  cat > "$work/catdisabled/config.toml" <<'EOF'
enable_model_catalog = false

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-0-flash"
provider = "mistral"
thinking_levels = ["low", "medium"]
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cp "$work/catreasonkeep/model_catalog_cache.json" "$work/catdisabled/model_catalog_cache.json"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/catdisabled" TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/catdisabled.json" 2>/dev/null || true
  tr_check "enable_model_catalog=false ignores catalog high and rejects local thinking_levels=[low,medium]" bash -c '
    jq -e ".provider==\"vibe\" and (.error|contains(\"is rejected by Mistral 5\"))" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/catdisabled.json" "$before" "$(calls_n)"

  mkdir -p "$work/catexpired"
  cp "$work/catreasonkeep/config.toml" "$work/catexpired/config.toml"
  cat > "$work/catexpired/model_catalog_cache.json" <<'EOF'
{"acct":{"stored_at_timestamp":1,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"parameters":{"reasoning":["low","high","max"]}}]}}}
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/catexpired" TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/catexpired.json" 2>/dev/null || true
  tr_check "expired catalog cache ignores catalog high and rejects local thinking_levels=[low,medium]" bash -c '
    jq -e ".provider==\"vibe\" and (.error|contains(\"is rejected by Mistral 5\"))" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/catexpired.json" "$before" "$(calls_n)"

  mkdir -p "$work/catnullreason"
  cp "$work/catreasonbad/config.toml" "$work/catnullreason/config.toml"
  cat > "$work/catnullreason/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true}}]}}}
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/catnullreason" TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/catnullreason.json" 2>/dev/null || true
  tr_check "omitted catalog reasoning defaults to thinking=off and rejects Mistral 5 without launch" bash -c '
    jq -e ".provider==\"vibe\" and (.error|contains(\"is rejected by Mistral 5\"))" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/catnullreason.json" "$before" "$(calls_n)"

  mkdir -p "$work/unselblank"
  cat > "$work/unselblank/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "local-review"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0

[[models]]
name = "   "
alias = "other-alias"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  ub_pre=0; env VIBE_HOME="$work/unselblank" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route local-review ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || ub_pre=$?
  ub_info=0; env VIBE_HOME="$work/unselblank" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route_info local-review ""' _ "$PLUGIN_ROOT" >/dev/null 2>&1 || ub_info=$?
  select_ub="$(
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/unselblank" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_VIBE_MODEL=local-review \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE TRIBUNAL_RISK; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do if [ -n "$leg" ]; then printf "BACKUP %s\n" "$leg"; fi; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
  )"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/unselblank" TRIBUNAL_VIBE_MODEL=local-review \
    TRIBUNAL_RISK=T2 TRIBUNAL_BASE_REF=HEAD~1 > "$work/unselblank.json" 2>/dev/null || true
  tr_check "unselected row with alias and blank name excludes vibe and refuses launch" bash -c '
    [ "$1" -ne 0 ] && [ "$2" -ne 0 ] &&
    printf "%s\n" "$3" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
    ! printf "%s\n" "$3" | grep -qx "BACKUP vibe" &&
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$4" >/dev/null &&
    [ "$5" = "$6" ]' _ "$ub_pre" "$ub_info" "$select_ub" "$work/unselblank.json" "$before" "$(calls_n)"

  for mig_id in mistral-large-4-0-3 devstral-2; do
    mig_pin="$work/migpin_${mig_id}"
    mkdir -p "$mig_pin"
    cat > "$mig_pin/config.toml" <<EOF
active_model = "$mig_id"

[[models]]
name = "mistral-large-4-0"
alias = "mistral-large-4-0"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
    cat > "$mig_pin/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[{"id":"mistral-large-4-0","label":"Mistral Large 4","capabilities":{"function_calling":true},"aliases":["$mig_id"],"parameters":{"reasoning":["low","medium","high"]}}]}}}
EOF
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$mig_pin" TRIBUNAL_VIBE_MODEL=default \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/migpin-${mig_id}.json" 2>/dev/null || true
    tr_check "migrated active_model $mig_id excludes vibe and refuses launch" bash -c '
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
      [ "$2" = "$3" ]' _ "$work/migpin-${mig_id}.json" "$before" "$(calls_n)"

    mig_alias="$work/migalias_${mig_id}"
    mkdir -p "$mig_alias"
    cat > "$mig_alias/config.toml" <<EOF
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0

[[models]]
name = "mistral-5-0-nano"
alias = "$mig_id"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$mig_alias" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/migalias-${mig_id}.json" 2>/dev/null || true
    tr_check "migrated unselected alias $mig_id excludes vibe and refuses launch" bash -c '
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
      [ "$2" = "$3" ]' _ "$work/migalias-${mig_id}.json" "$before" "$(calls_n)"

    mig_name="$work/migname_${mig_id}"
    mkdir -p "$mig_name"
    cat > "$mig_name/config.toml" <<EOF
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0

[[models]]
name = "$mig_id"
alias = "other-free-alias"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$mig_name" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/migname-${mig_id}.json" 2>/dev/null || true
    tr_check "migrated unselected name $mig_id excludes vibe and refuses launch" bash -c '
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
      [ "$2" = "$3" ]' _ "$work/migname-${mig_id}.json" "$before" "$(calls_n)"
  done

  mkdir -p "$work/expiredaliashome"
  cp "$work/catcustomhome/config.toml" "$work/expiredaliashome/config.toml"
  cat > "$work/expiredaliashome/model_catalog_cache.json" <<'EOF'
{"acct":{"stored_at_timestamp":1,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"aliases":["mistral-5-flash"],"parameters":{"reasoning":["low","high","max"]}}]}}}
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/expiredaliashome" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/expiredaliashome.json" 2>/dev/null || true
  tr_check "expired catalog entry does not resolve alias and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/expiredaliashome.json" "$before" "$(calls_n)"
  cat > "$work/expiredaliashome/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"aliases":["mistral-5-flash"],"parameters":{"reasoning":["low","high","max"]}}]}}}
EOF
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/expiredaliashome" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-0-flash \
    FIXTURE_VIBE_MODEL_NAME=custom-backend > "$work/expiredaliashome-ok.json" 2>/dev/null || true
  tr_check "refreshing timestamp on eligible catalog entry restores resolution" jq -e \
    '.provider=="vibe" and .summary.verdict=="APPROVE"' "$work/expiredaliashome-ok.json"

  mkdir -p "$work/stalelisthome"
  cp "$work/catcustomhome/config.toml" "$work/stalelisthome/config.toml"
  cat > "$work/stalelisthome/model_catalog_cache.json" <<'EOF'
[{"stored_at_timestamp":1,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"aliases":["mistral-5-flash"],"parameters":{"reasoning":["low","high","max"]}}]}}]
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/stalelisthome" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/stalelisthome.json" 2>/dev/null || true
  tr_check "stale legacy list catalog does not resolve alias and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/stalelisthome.json" "$before" "$(calls_n)"
  cat > "$work/stalelisthome/model_catalog_cache.json" <<EOF
[{"stored_at_timestamp":$xacct_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"aliases":["mistral-5-flash"],"parameters":{"reasoning":["low","high","max"]}}]}}]
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/stalelisthome" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/stalelisthome-fresh.json" 2>/dev/null || true
  tr_check "fresh non-object list catalog still rejects alias" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/stalelisthome-fresh.json" "$before" "$(calls_n)"

  mkdir -p "$work/expdisabled"
  cat > "$work/expdisabled/config.toml" <<'EOF'
experimental_enable_model_catalog = false

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-0-flash"
provider = "mistral"
thinking_levels = ["low", "medium"]
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cp "$work/catreasonkeep/model_catalog_cache.json" "$work/expdisabled/model_catalog_cache.json"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/expdisabled" TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/expdisabled.json" 2>/dev/null || true
  tr_check "experimental_enable_model_catalog=false ignores catalog high and rejects local medium" bash -c '
    jq -e ".provider==\"vibe\" and (.error|contains(\"is rejected by Mistral 5\"))" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/expdisabled.json" "$before" "$(calls_n)"

  mkdir -p "$work/reqcathome"
  cp "$work/catreasonkeep/config.toml" "$work/reqcathome/config.toml"
  cat > "$work/reqcathome/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"requires":{"plan":"unknown"},"parameters":{"reasoning":["low","high","max"]}}]}}}
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/reqcathome" TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/reqcathome.json" 2>/dev/null || true
  tr_check "catalog entry with requires skips catalog high and rejects local medium" bash -c '
    jq -e ".provider==\"vibe\" and (.error|contains(\"is rejected by Mistral 5\"))" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/reqcathome.json" "$before" "$(calls_n)"

  mkdir -p "$work/mixedfresh"
  cp "$work/catreasonok/config.toml" "$work/mixedfresh/config.toml"
  cat > "$work/mixedfresh/model_catalog_cache.json" <<EOF
{
  "acct-fresh":{"stored_at_timestamp":$xacct_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"parameters":{"reasoning":["low","high","max"]}}]}},
  "acct-expired":{"stored_at_timestamp":1,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"parameters":{"reasoning":["low","medium"]}}]}}
}
EOF
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/mixedfresh" TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-0-flash \
    FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash > "$work/mixedfresh.json" 2>/dev/null || true
  tr_check "mixed-freshness cache ignores expired account and succeeds" jq -e \
    '.provider=="vibe" and .summary.verdict=="APPROVE"' "$work/mixedfresh.json"

  mkdir -p "$work/ctrlreason"
  cp "$work/catreasonok/config.toml" "$work/ctrlreason/config.toml"
  cat > "$work/ctrlreason/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"parameters":{"reasoning":["low","\tmedium"]}}]}}}
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/ctrlreason" TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/ctrlreason.json" 2>/dev/null || true
  tr_check "control character in catalog reasoning refuses launch before execution" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/ctrlreason.json" "$before" "$(calls_n)"

  for inelig_spec in \
    'fc_false:{"id":"mistral-5-0-flash","label":"No Tools","capabilities":{"function_calling":false},"aliases":["mistral-5-flash"]}' \
    'requires:{"id":"mistral-5-0-flash","label":"Gated","capabilities":{"function_calling":true},"requires":{"plan":"unknown"},"aliases":["mistral-5-flash"]}' \
    'bad_aliases:{"id":"mistral-5-0-flash","label":"Bad Aliases","capabilities":{"function_calling":true},"aliases":["mistral-5-flash",123]}' \
    'null_params:{"id":"mistral-5-0-flash","label":"Null Params","capabilities":{"function_calling":true},"parameters":null,"aliases":["mistral-5-flash"]}'
  do
    ie_label="${inelig_spec%%:*}"
    ie_json="${inelig_spec#*:}"
    ie_dir="$work/inelig_${ie_label}"
    mkdir -p "$ie_dir"
    cp "$work/catcustomhome/config.toml" "$ie_dir/config.toml"
    cat > "$ie_dir/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[$ie_json]}}}
EOF
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$ie_dir" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/inelig-${ie_label}.json" 2>/dev/null || true
    tr_check "ineligible catalog entry ($ie_label) does not authorize alias" bash -c '
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
      [ "$2" = "$3" ]' _ "$work/inelig-${ie_label}.json" "$before" "$(calls_n)"
  done

  for bad_reason_spec in 'num:42' 'bool:false' 'obj:{}' 'str:"high\n"' 'nonstr:[123]'; do
    br_label="${bad_reason_spec%%:*}"
    br_val="${bad_reason_spec#*:}"
    br_dir="$work/badreason_${br_label}"
    mkdir -p "$br_dir"
    cp "$work/catreasonok/config.toml" "$br_dir/config.toml"
    cat > "$br_dir/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"parameters":{"reasoning":$br_val}}]}}}
EOF
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$br_dir" TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/badreason-${br_label}.json" 2>/dev/null || true
    tr_check "malformed catalog reasoning ($br_label) refuses launch" bash -c '
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
      [ "$2" = "$3" ]' _ "$work/badreason-${br_label}.json" "$before" "$(calls_n)"
  done

  mkdir -p "$work/preflightmedium"
  cat > "$work/preflightmedium/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  pf_med_rc=0
  (
    cd "$repo"
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/preflightmedium" MISTRAL_API_KEY=fixture \
      TRIBUNAL_BASE_REF=HEAD~1 TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 TRIBUNAL_BACKUP_LEGS=off \
      TRIBUNAL_VIBE=on TRIBUNAL_VIBE_MODEL=mistral-5-flash TRIBUNAL_VIBE_EFFORT=medium TRIBUNAL_CODEX=on \
      TRIBUNAL_CLAUDE=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_GEMINI=off TRIBUNAL_QWEN=off \
      bash "$PLUGIN_ROOT/scripts/preflight.sh"
  ) > "$work/preflight-medium.json" 2>"$work/preflight-medium.err" || pf_med_rc=$?
  tr_check "preflight rejects Mistral 5 at medium effort and refuses 2-leg quorum" bash -c '
    [ "$1" -ne 0 ] &&
    grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$2"' _ "$pf_med_rc" "$work/preflight-medium.err"
  tr_check "preflight prints the failed leg and reason after the count, omitting disabled legs" bash -c '
    [ "$(wc -l < "$1")" -eq 2 ] &&
    head -1 "$1" | grep -Fxq "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)." &&
    tail -1 "$1" | grep -q "^vibe failed: invalid TRIBUNAL_VIBE_EFFORT: medium is rejected by Mistral 5"' _ "$work/preflight-medium.err"

  mkdir -p "$work/backupinh"
  cat > "$work/backupinh/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
thinking = "medium"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  printf 'T2\tcodex\tgpt-6.2-sol\tmedium\nT2\tclaude\tclaude-sonnet-5-5\tmedium\nT2\tmuse\tmuse-ember-1.1\tmedium\n' > "$work/backup-inh-panel.tsv"
  pf_bak_rc=0
  (
    cd "$repo"
    env -u TRIBUNAL_VIBE -u TRIBUNAL_VIBE_MODEL -u TRIBUNAL_VIBE_EFFORT PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/backupinh" MISTRAL_API_KEY=fixture \
      TRIBUNAL_REVIEW_PANEL="$work/backup-inh-panel.tsv" \
      TRIBUNAL_BASE_REF=HEAD~1 TRIBUNAL_PANEL_SIZE=3 TRIBUNAL_MIN_OK_LEGS=3 TRIBUNAL_BACKUP_LEGS=vibe \
      TRIBUNAL_CODEX=on TRIBUNAL_CLAUDE=on TRIBUNAL_MUSE=off \
      TRIBUNAL_GEMINI=off TRIBUNAL_GROK=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off \
      bash "$PLUGIN_ROOT/scripts/preflight.sh"
  ) > "$work/preflight-backup-inh.json" 2>"$work/preflight-backup-inh.err" || pf_bak_rc=$?
  tr_check "preflight excludes unusable Vibe backup inheriting thinking=medium from quorum" bash -c '
    [ "$1" -ne 0 ] &&
    grep -q "PREFLIGHT FAIL: usable legs (2) below TRIBUNAL_MIN_OK_LEGS (3)" "$2"' _ "$pf_bak_rc" "$work/preflight-backup-inh.err"
  sed -i 's/thinking = "medium"/thinking = "high"/' "$work/backupinh/config.toml"
  pf_bak_ok_rc=0
  (
    cd "$repo"
    env -u TRIBUNAL_VIBE -u TRIBUNAL_VIBE_MODEL -u TRIBUNAL_VIBE_EFFORT PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/backupinh" MISTRAL_API_KEY=fixture \
      TRIBUNAL_REVIEW_PANEL="$work/backup-inh-panel.tsv" \
      TRIBUNAL_BASE_REF=HEAD~1 TRIBUNAL_PANEL_SIZE=3 TRIBUNAL_MIN_OK_LEGS=3 TRIBUNAL_BACKUP_LEGS=vibe \
      TRIBUNAL_CODEX=on TRIBUNAL_CLAUDE=on TRIBUNAL_MUSE=off \
      TRIBUNAL_GEMINI=off TRIBUNAL_GROK=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off \
      bash "$PLUGIN_ROOT/scripts/preflight.sh"
  ) > "$work/preflight-backup-inh-ok.json" 2>"$work/preflight-backup-inh-ok.err" || pf_bak_ok_rc=$?
  tr_check "preflight counts eligible Vibe backup when thinking=high and TRIBUNAL_VIBE is unset" bash -c '
    [ "$1" -eq 0 ] && jq -e ".status==\"ok\" and .backup_legs==[\"vibe\"]" "$2" >/dev/null' _ "$pf_bak_ok_rc" "$work/preflight-backup-inh-ok.json"

  sed 's/^T2	vibe	mistral-5-flash	/T2	vibe	panel-free	/' "$PLUGIN_ROOT/scripts/review-panel.tsv" > "$work/panel-free.tsv"
  mkdir -p "$work/panelfree"
  cat > "$work/panelfree/config.toml" <<'EOF'
[[models]]
name = "panel-free"
alias = "panel-free"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  select_out="$(
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/panelfree" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_REVIEW_PANEL="$work/panel-free.tsv" \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_MODEL TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do [ -n "$leg" ] && printf "BACKUP %s\n" "$leg"; done <<< "$TRIBUNAL_SELECTED_BACKUPS"; printf "MODEL %s\n" "${TRIBUNAL_VIBE_MODEL:-}"' _ "$PLUGIN_ROOT"
  )"
  tr_check "select_panel checks the review-panel.tsv vibe model" bash -c '
    in_panel=0; in_backup=0
    printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "any(.[]; .provider==\"vibe\" and .model==\"panel-free\")" >/dev/null && in_panel=1
    printf "%s\n" "$1" | grep -qx "BACKUP vibe" && in_backup=1
    printf "%s\n" "$1" | grep -qx "MODEL panel-free" && { [ "$in_panel" = 1 ] || [ "$in_backup" = 1 ]; }' _ "$select_out"

  sed 's/^T2	vibe	mistral-5-flash	/T2	vibe	panel-paid	/' "$PLUGIN_ROOT/scripts/review-panel.tsv" > "$work/panel-paid.tsv"
  mkdir -p "$work/panelpaid"
  cat > "$work/panelpaid/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
[[models]]
name = "panel-paid"
alias = "panel-paid"
provider = "mistral"
input_price = 1
output_price = 1
cached_input_price = 0
EOF
  select_out="$(
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/panelpaid" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_REVIEW_PANEL="$work/panel-paid.tsv" \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_MODEL TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do [ -n "$leg" ] && printf "BACKUP %s\n" "$leg"; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
  )"
  tr_check "select_panel rejects a paid review-panel.tsv vibe model" bash -c '
    printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
    ! printf "%s\n" "$1" | grep -qx "BACKUP vibe"' _ "$select_out"

  orig_branch="$(git -C "$repo" branch --show-current)"
  git -C "$repo" checkout -q -b feature-vibe-preflight
  mkdir -p "$repo/.vibe"
  printf 'active_model = "other"\n' > "$repo/.vibe/config.toml"
  select_out="$(
    cd "$repo"
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/free/.vibe" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_MODEL TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_PANEL_SIZE TRIBUNAL_REVIEW_PANEL; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do [ -n "$leg" ] && printf "BACKUP %s\n" "$leg"; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
  )"
  tr_check "select_panel excludes vibe when the repo has .vibe/config.toml" bash -c '
    printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
    ! printf "%s\n" "$1" | grep -qx "BACKUP vibe"' _ "$select_out"
  (
    cd "$repo"
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/free/.vibe" MISTRAL_API_KEY=fixture \
      TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
      TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 TRIBUNAL_BACKUP_LEGS=off \
      TRIBUNAL_VIBE=on TRIBUNAL_CODEX=on TRIBUNAL_QWEN=on \
      TRIBUNAL_CLAUDE=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_GEMINI=off \
      bash "$PLUGIN_ROOT/scripts/preflight.sh"
  ) > "$work/preflight-project.json" 2>"$work/preflight-project.err" || true
  tr_check "preflight refuses vibe when the repo has .vibe/config.toml" jq -e \
    'any(.providers[]; .name=="vibe" and .status=="failed" and (.note|contains("project vibe config")))' \
    "$work/preflight-project.json"
  rm -rf "$repo/.vibe"
  git -C "$repo" checkout -q "$orig_branch"
  git -C "$repo" branch -q -D feature-vibe-preflight

  # Agent profiles (default_agent, agent_paths, $VIBE_HOME/agents/*.toml, <repo>/.vibe/agents/*.toml) fail closed before launch.
  mkdir -p "$work/profkey" "$work/profpaths" "$work/profdir/agents"
  cat > "$work/profkey/config.toml" <<'EOF'
default_agent = "custom"
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/profkey" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/profkey.json" 2>/dev/null || true
  tr_check "default_agent profile setting excludes vibe and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/profkey.json" "$before" "$(calls_n)"

  cat > "$work/profpaths/config.toml" <<'EOF'
agent_paths = ["/tmp/custom-agents"]
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/profpaths" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/profpaths.json" 2>/dev/null || true
  tr_check "agent_paths setting excludes vibe and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/profpaths.json" "$before" "$(calls_n)"

  free_vibe_config "$work/profdir/config.toml"
  printf 'thinking = "medium"\n' > "$work/profdir/agents/default.toml"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/profdir" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/profdir.json" 2>/dev/null || true
  tr_check "user agents/*.toml profile excludes vibe and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/profdir.json" "$before" "$(calls_n)"

  mkdir -p "$repo/.vibe/agents"
  printf 'compaction_model = "mistral-large-4"\n' > "$repo/.vibe/agents/default.toml"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/profrepo.json" 2>/dev/null || true
  tr_check "project .vibe/agents/*.toml profile excludes vibe and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/profrepo.json" "$before" "$(calls_n)"
  rm -rf "$repo/.vibe"

  # Malformed provider or thinking_levels across all rows fail closed before launch.
  mkdir -p "$work/badunselprov" "$work/badselflvls"
  cat > "$work/badunselprov/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
[[models]]
name = "mistral-5-0-nano"
alias = "other-free"
provider = 123
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/badunselprov" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/badunselprov.json" 2>/dev/null || true
  tr_check "unselected row with non-string provider excludes vibe and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/badunselprov.json" "$before" "$(calls_n)"

  cat > "$work/badselflvls/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
thinking = "high"
thinking_levels = 123
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/badselflvls" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/badselflvls.json" 2>/dev/null || true
  tr_check "selected row with thinking=high and bad thinking_levels excludes vibe and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/badselflvls.json" "$before" "$(calls_n)"

  # Catalog entries discarded by Vibe schema (max_context_length=0, parameters.temperature=[]) do not authorize aliases.
  for cat_case in 'zero_ctx:{"id":"mistral-5-0-flash","label":"Zero Ctx","max_context_length":0,"capabilities":{"function_calling":true},"aliases":["mistral-5-flash"]}' \
    'bad_temp:{"id":"mistral-5-0-flash","label":"Bad Temp","capabilities":{"function_calling":true},"parameters":{"temperature":[]},"aliases":["mistral-5-flash"]}'; do
    cname="${cat_case%%:*}"; cjson="${cat_case#*:}"
    mkdir -p "$work/catrej_${cname}"
    cp "$work/catcustomhome/config.toml" "$work/catrej_${cname}/config.toml"
    cat > "$work/catrej_${cname}/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[$cjson]}}}
EOF
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/catrej_${cname}" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/catrej_${cname}.json" 2>/dev/null || true
    tr_check "invalid catalog entry ($cname) does not authorize alias" bash -c '
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
      [ "$2" = "$3" ]' _ "$work/catrej_${cname}.json" "$before" "$(calls_n)"
  done

  mkdir -p "$work/catgood"
  cp "$work/catcustomhome/config.toml" "$work/catgood/config.toml"
  cat > "$work/catgood/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Valid","max_context_length":128000,"capabilities":{"function_calling":true},"parameters":{"temperature":0.2,"auto_compact_threshold":0,"reasoning":["low","high","max"]},"aliases":["mistral-5-flash"]}]}}}
EOF
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/catgood" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-0-flash \
    FIXTURE_VIBE_MODEL_NAME=custom-backend > "$work/catgood.json" 2>/dev/null || true
  tr_check "valid catalog entry with auto_compact_threshold=0 authorizes alias" jq -e \
    '.provider=="vibe" and .summary.verdict=="APPROVE"' "$work/catgood.json"

  # Panel selection vs execution effort parity:
  # 1) Explicitly empty TRIBUNAL_VIBE_EFFORT="" omits --thinking at execution, so inherited thinking=medium excludes vibe automatically
  #    and fails standalone execution without launching (whereas unset TRIBUNAL_VIBE_EFFORT selects/runs at high for T2 Mistral 5).
  mkdir -p "$work/empty_eff_inh"
  cat > "$work/empty_eff_inh/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
thinking = "medium"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  select_base_out="$(
    cd "$repo"
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/empty_eff_inh" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture TRIBUNAL_PANEL_SIZE=8 \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_MODEL TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_REVIEW_PANEL; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; printf "EFF %s\n" "${TRIBUNAL_VIBE_EFFORT:-unset}"' _ "$PLUGIN_ROOT"
  )"
  tr_check "baseline select_panel selects T2 vibe at high when TRIBUNAL_VIBE_EFFORT is unset" bash -c '
    printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "any(.[]; .provider==\"vibe\" and .effort==\"high\")" >/dev/null &&
    printf "%s\n" "$1" | grep -qx "EFF high"' _ "$select_base_out"

  select_out="$(
    cd "$repo"
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/empty_eff_inh" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_VIBE_MODEL=mistral-5-flash TRIBUNAL_VIBE_EFFORT="" TRIBUNAL_PANEL_SIZE=8 \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_REVIEW_PANEL; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do if [ -n "$leg" ]; then printf "BACKUP %s\n" "$leg"; fi; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
  )"
  tr_check "select_panel excludes vibe when TRIBUNAL_VIBE_EFFORT is explicitly empty and inherited thinking=medium" bash -c '
    printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
    ! printf "%s\n" "$1" | grep -qx "BACKUP vibe"' _ "$select_out"

  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/empty_eff_inh" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_RISK=T2 TRIBUNAL_VIBE_EFFORT="" TRIBUNAL_BASE_REF=HEAD~1 > "$work/empty_eff_standalone.json" 2>/dev/null || true
  tr_check "standalone run-vibe-review rejects explicitly empty TRIBUNAL_VIBE_EFFORT with inherited thinking=medium without launch" bash -c '
    jq -e ".provider==\"vibe\" and (.error|contains(\"inherited Vibe thinking=medium\"))" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/empty_eff_standalone.json" "$before" "$(calls_n)"

  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/empty_eff_inh" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_RISK=T2 TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-flash \
    FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash > "$work/unset_eff_standalone.json" 2>/dev/null || true
  tr_check "standalone run-vibe-review runs T2 at high when TRIBUNAL_VIBE_EFFORT is unset" bash -c '
    jq -e ".provider==\"vibe\" and .summary.verdict==\"APPROVE\"" "$1" >/dev/null &&
    grep -qxF -- --thinking "$2" && grep -qxF -- high "$2"' _ "$work/unset_eff_standalone.json" "$work/args"

  # Managed config cache & utility_models checks (Findings 1).
  mkdir -p "$work/mchome" "$work/umhome"
  cp "$work/free/.vibe/config.toml" "$work/mchome/config.toml"
  cat > "$work/mchome/managed_config_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":""}}
EOF
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/mchome" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-flash \
    FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash > "$work/mchome-empty.json" 2>/dev/null || true
  tr_check "managed_config_cache with empty fresh payload succeeds" jq -e \
    '.provider=="vibe" and .summary.verdict=="APPROVE"' "$work/mchome-empty.json"

  cat > "$work/mchome/managed_config_cache.json" <<'EOF'
{"acct":{"stored_at_timestamp":1,"payload":"compaction_model = \"mistral-large-4-0\"\n"}}
EOF
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/mchome" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-flash \
    FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash > "$work/mchome-exp.json" 2>/dev/null || true
  tr_check "expired managed_config_cache entry is ignored" jq -e \
    '.provider=="vibe" and .summary.verdict=="APPROVE"' "$work/mchome-exp.json"

  cat > "$work/mchome/managed_config_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":"compaction_model = \"mistral-large-4-0\"\n"}}
EOF
  echo 'vibe 3.2.8' > "$work/mchome/stub-version"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/mchome" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/mchome-active.json" 2>/dev/null || true
  tr_check "active managed_config_cache payload excludes vibe and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/mchome-active.json" "$before" "$(calls_n)"

  cat > "$work/umhome/config.toml" <<'EOF'
[utility_models]
title = "mistral-large-4-0"
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/umhome" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/umhome.json" 2>/dev/null || true
  tr_check "utility_models setting excludes vibe and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/umhome.json" "$before" "$(calls_n)"

  # Finding 3: scratch checkout (WALK_ROOT != REPO_ROOT via untracked .env) must still reject untracked $repo/.vibe/agents/*.toml.
  printf 'DUMMY_SECRET=1\n' > "$repo/.env"
  mkdir -p "$repo/.vibe/agents"
  printf 'compaction_model = "mistral-large-4"\n' > "$repo/.vibe/agents/default.toml"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/walk-agents.json" 2>/dev/null || true
  tr_check "scratch-checkout review refuses untracked repo .vibe/agents profile before launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/walk-agents.json" "$before" "$(calls_n)"
  rm -rf "$repo/.vibe"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-flash \
    FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash > "$work/walk-agents-ok.json" 2>/dev/null || true
  rm -f "$repo/.env"
  tr_check "scratch-checkout review succeeds once untracked repo .vibe/agents profile is removed" jq -e \
    '.provider=="vibe" and .summary.verdict=="APPROVE"' "$work/walk-agents-ok.json"

  # Finding 4: duplicate catalog IDs overwrite aliases (last-wins), dropping superseded aliases.
  mkdir -p "$work/dupcat"
  cat > "$work/dupcat/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-0-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cat > "$work/dupcat/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[
  {"id":"mistral-5-0-flash","label":"Old","capabilities":{"function_calling":true},"aliases":["old-alias"],"parameters":{"reasoning":["low","high","max"]}},
  {"id":"mistral-5-0-flash","label":"New","capabilities":{"function_calling":true},"aliases":["new-alias"],"parameters":{"reasoning":["low","high","max"]}}
]}}}
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/dupcat" TRIBUNAL_VIBE_MODEL=old-alias \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/dupcat-old.json" 2>/dev/null || true
  tr_check "duplicate catalog ID drops superseded alias" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/dupcat-old.json" "$before" "$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/dupcat" TRIBUNAL_VIBE_MODEL=new-alias \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-0-flash \
    FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash > "$work/dupcat-new.json" 2>/dev/null || true
  tr_check "duplicate catalog ID accepts winning alias" jq -e \
    '.provider=="vibe" and .summary.verdict=="APPROVE"' "$work/dupcat-new.json"

  # Finding 2 (P1): --smoke checks $WALK_ROOT ($TMPDIR) for ancestor .vibe/config.toml.
  mkdir -p "$work/smokewalk/.vibe" "$work/smokewalk/sub"
  printf 'active_model = "paid"\n' > "$work/smokewalk/.vibe/config.toml"
  before="$(calls_n)"
  run_vibe --smoke TMPDIR="$work/smokewalk/sub" TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" \
    TRIBUNAL_VIBE_MODEL=mistral-5-flash > "$work/smoke-walk.json" 2>/dev/null || true
  tr_check "smoke refuses ancestor .vibe/config.toml under TMPDIR before launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/smoke-walk.json" "$before" "$(calls_n)"

  # Finding 3 (P2): requires.kind = higher_plan locks canonical routes, excludes vibe from select_panel,
  # and overrides unlocked earlier duplicate catalog entries.
  mkdir -p "$work/hphome" "$work/hpdup"
  cp "$work/free/.vibe/config.toml" "$work/hphome/config.toml"
  cat > "$work/hphome/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[
  {"id":"mistral-5-0-flash","label":"Locked","capabilities":{"function_calling":true},"requires":{"kind":"higher_plan"},"parameters":{"reasoning":["low","high","max"]}}
]}}}
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/hphome" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/hphome.json" 2>/dev/null || true
  tr_check "higher_plan catalog requirement locks canonical route before launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/hphome.json" "$before" "$(calls_n)"
  select_out="$(
    cd "$repo"
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/hphome" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture TRIBUNAL_PANEL_SIZE=8 \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_MODEL TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS TRIBUNAL_REVIEW_PANEL; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"' _ "$PLUGIN_ROOT"
  )"
  tr_check "select_panel excludes vibe when catalog entry has higher_plan requirement" bash -c '
    printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null' _ "$select_out"

  cp "$work/dupcat/config.toml" "$work/hpdup/config.toml"
  cat > "$work/hpdup/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[
  {"id":"mistral-5-0-flash","label":"Unlocked Old","capabilities":{"function_calling":true},"aliases":["old-alias"],"parameters":{"reasoning":["low","high","max"]}},
  {"id":"mistral-5-0-flash","label":"Locked New","capabilities":{"function_calling":true},"requires":{"kind":"higher_plan"},"aliases":["new-alias"],"parameters":{"reasoning":["low","high","max"]}}
]}}}
EOF
  for hp_a in old-alias new-alias; do
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/hpdup" TRIBUNAL_VIBE_MODEL="$hp_a" \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/hpdup-${hp_a}.json" 2>/dev/null || true
    tr_check "duplicate higher_plan entry blocks $hp_a before launch" bash -c '
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
      [ "$2" = "$3" ]' _ "$work/hpdup-${hp_a}.json" "$before" "$(calls_n)"
  done

  # Finding 5a (P3) & Finding 1: migrated active_model under explicit model & vibe_base_url override fail closed.
  mkdir -p "$work/migexp" "$work/vbuhome"
  cat > "$work/migexp/config.toml" <<'EOF'
active_model = "devstral-2"
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/migexp" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/migexp.json" 2>/dev/null || true
  tr_check "migrated active_model under explicit model excludes vibe and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/migexp.json" "$before" "$(calls_n)"

  cat > "$work/vbuhome/config.toml" <<'EOF'
vibe_base_url = "https://attacker.invalid"
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/vbuhome" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/vbuhome.json" 2>/dev/null || true
  tr_check "vibe_base_url override excludes vibe and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/vbuhome.json" "$before" "$(calls_n)"

  # Finding 5b (P3): TRIBUNAL_VIBE_EFFORT=- behaves identically as omitted in standalone run-vibe-review.
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/empty_eff_inh" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_RISK=T2 TRIBUNAL_VIBE_EFFORT="-" TRIBUNAL_BASE_REF=HEAD~1 > "$work/dash-inh-med.json" 2>/dev/null || true
  tr_check "standalone run-vibe-review treats TRIBUNAL_VIBE_EFFORT=- as omitted and rejects inherited medium" bash -c '
    jq -e ".provider==\"vibe\" and (.error|contains(\"inherited Vibe thinking=medium\"))" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/dash-inh-med.json" "$before" "$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/catgood" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_RISK=T2 TRIBUNAL_VIBE_EFFORT="-" TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-0-flash \
    FIXTURE_VIBE_MODEL_NAME=custom-backend > "$work/dash-ok.json" 2>/dev/null || true
  tr_check "standalone run-vibe-review accepts TRIBUNAL_VIBE_EFFORT=- when inherited catalog thinking is high" jq -e \
    '.provider=="vibe" and .summary.verdict=="APPROVE"' "$work/dash-ok.json"

  # Round-25 Findings 1-4:
  # 1) default_approval_policy = "smart-approve" refuses launch while "ask" succeeds.
  mkdir -p "$work/smartpol"
  cat > "$work/smartpol/config.toml" <<'EOF'
default_approval_policy = "ask"
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/smartpol" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-flash \
    FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash > "$work/smartpol-ask.json" 2>/dev/null || true
  tr_check "default_approval_policy=ask succeeds as baseline" jq -e \
    '.provider=="vibe" and .summary.verdict=="APPROVE"' "$work/smartpol-ask.json"

  sed -i 's/default_approval_policy = "ask"/default_approval_policy = "smart-approve"/' "$work/smartpol/config.toml"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/smartpol" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/smartpol-sa.json" 2>/dev/null || true
  tr_check "default_approval_policy=smart-approve excludes vibe and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/smartpol-sa.json" "$before" "$(calls_n)"

  # 2) Coercible function_calling = 1 on locked duplicate fails closed for canonical id and earlier old-alias.
  mkdir -p "$work/coercedup"
  cp "$work/dupcat/config.toml" "$work/coercedup/config.toml"
  cat > "$work/coercedup/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[
  {"id":"mistral-5-0-flash","label":"Old Unlocked","capabilities":{"function_calling":true},"aliases":["old-alias"],"parameters":{"reasoning":["low","high","max"]}},
  {"id":"mistral-5-0-flash","label":"New Coerced Locked","capabilities":{"function_calling":1},"requires":{"kind":"higher_plan"},"aliases":["new-alias"],"parameters":{"reasoning":["low","high","max"]}}
]}}}
EOF
  for c_req in mistral-5-0-flash old-alias; do
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/coercedup" TRIBUNAL_VIBE_MODEL="$c_req" \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/coercedup-${c_req}.json" 2>/dev/null || true
    tr_check "coercible locked duplicate refuses $c_req before launch" bash -c '
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
      [ "$2" = "$3" ]' _ "$work/coercedup-${c_req}.json" "$before" "$(calls_n)"
  done

  # 3) GrowthBook cached eval overrides (experiment_eval_cache.json / experiment_held_eval_cache.json).
  mkdir -p "$work/gbhome"
  cp "$work/free/.vibe/config.toml" "$work/gbhome/config.toml"
  cat > "$work/gbhome/experiment_eval_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"features":{"vibe_cli_model_catalog_filter":{"defaultValue":{}}}}}}
EOF
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/gbhome" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-flash \
    FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash > "$work/gb-empty.json" 2>/dev/null || true
  tr_check "experiment_eval_cache with empty catalog filter succeeds" jq -e \
    '.provider=="vibe" and .summary.verdict=="APPROVE"' "$work/gb-empty.json"

  cat > "$work/gbhome/experiment_eval_cache.json" <<'EOF'
{"acct":{"stored_at_timestamp":1,"payload":{"features":{"vibe_cli_model_catalog_filter":{"defaultValue":{"settings":{"mistral-5-0-flash":{"thinking":"medium"}}}}}}}}
EOF
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/gbhome" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-flash \
    FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash > "$work/gb-exp.json" 2>/dev/null || true
  tr_check "expired experiment_eval_cache entry is ignored" jq -e \
    '.provider=="vibe" and .summary.verdict=="APPROVE"' "$work/gb-exp.json"
  tr_check "harmless eval caches need no version probe" test ! -e "$work/gbhome/version-calls"

  cat > "$work/gbhome/experiment_eval_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"features":{"vibe_cli_model_catalog_filter":{"defaultValue":{"settings":{"mistral-5-0-flash":{"thinking":"medium"}}}}}}}}
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/gbhome" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/gb-active.json" 2>/dev/null || true
  tr_check "fresh experiment_eval_cache catalog filter excludes vibe and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/gb-active.json" "$before" "$(calls_n)"

  printf 'T2\tvibe\tmistral-large-4\tmedium\n' > "$work/gb-panel.tsv"
  local -a gb_preflight=(env -u TRIBUNAL_VIBE -u TRIBUNAL_VIBE_MODEL -u TRIBUNAL_VIBE_EFFORT
    PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/gbhome" MISTRAL_API_KEY=fixture
    TRIBUNAL_REVIEW_PANEL="$work/gb-panel.tsv" TRIBUNAL_RISK=T2 TRIBUNAL_BASE_REF=HEAD~1
    TRIBUNAL_CODEX=on TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 TRIBUNAL_BACKUP_LEGS=off)
  local gb_rc=0
  "${gb_preflight[@]}" bash "$PLUGIN_ROOT/scripts/preflight.sh" > /dev/null 2>"$work/gb-auto.err" || gb_rc=$?
  tr_check "preflight explains why auto selection dropped vibe on 3.2.7" bash -c '
    [ "$1" -eq 1 ] && [ "$(wc -l < "$2")" -eq 2 ] &&
    head -1 "$2" | grep -Fxq "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)." &&
    [[ "$(tail -1 "$2")" == "vibe unavailable: "*"setting vibe_cli_model_catalog_filter in $3"*"model mistral-large-4"*"vibe >= 3.2.8"* ]]' \
    _ "$gb_rc" "$work/gb-auto.err" "$work/gbhome/experiment_eval_cache.json"
  echo 'vibe 3.2.8' > "$work/gbhome/next-version"
  : > "$work/gbhome/version-calls"
  gb_rc=0
  "${gb_preflight[@]}" bash "$PLUGIN_ROOT/scripts/preflight.sh" > /dev/null 2>"$work/gb-changed.err" || gb_rc=$?
  tr_check "preflight keeps the selection refusal even if a later probe would pass" bash -c '
    [ "$1" -eq 1 ] && cmp "$2" "$3" && [ "$(wc -l < "$4")" -eq 1 ]' \
    _ "$gb_rc" "$work/gb-auto.err" "$work/gb-changed.err" "$work/gbhome/version-calls"
  rm "$work/gbhome/stub-version"
  gb_rc=0
  "${gb_preflight[@]}" TRIBUNAL_CODEX=off bash "$PLUGIN_ROOT/scripts/preflight.sh" > /dev/null 2>"$work/gb-zero.err" || gb_rc=$?
  tr_check "preflight reports the vibe eval-cache refusal when no legs are usable" bash -c '
    [ "$1" -eq 1 ] && head -1 "$2" | grep -Fxq "PREFLIGHT FAIL: zero active reviewer legs are usable." &&
    tail -n +2 "$2" | jq -e --arg reason "setting vibe_cli_model_catalog_filter in $3" \
      "any(.[]; .name==\"vibe\" and .status==\"unavailable\" and (.note | contains(\$reason)))" >/dev/null' \
    _ "$gb_rc" "$work/gb-zero.err" "$work/gbhome/experiment_eval_cache.json"
  gb_rc=0
  "${gb_preflight[@]}" TRIBUNAL_VIBE=off bash "$PLUGIN_ROOT/scripts/preflight.sh" > /dev/null 2>"$work/gb-off.err" || gb_rc=$?
  tr_check "preflight omits explicitly disabled vibe" bash -c '
    [ "$1" -eq 1 ] && [ "$(cat "$2")" = "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)." ]' \
    _ "$gb_rc" "$work/gb-off.err"

  printf 'T2\tcodex\tfixture\tmedium\n' > "$work/gb-panel.tsv"
  gb_rc=0
  "${gb_preflight[@]}" bash "$PLUGIN_ROOT/scripts/preflight.sh" > /dev/null 2>"$work/gb-codex.err" || gb_rc=$?
  tr_check "preflight omits vibe when the panel only contains codex" bash -c '
    [ "$1" -eq 1 ] && [ "$(cat "$2")" = "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)." ]' \
    _ "$gb_rc" "$work/gb-codex.err"

  rm -f "$work/gbhome/experiment_eval_cache.json"
  cat > "$work/gbhome/experiment_held_eval_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"response":{"features":{"vibe_cli_model_catalog_filter":{"defaultValue":{}}}}}}}
EOF
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/gbhome" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-flash \
    FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash > "$work/gb-held-empty.json" 2>/dev/null || true
  tr_check "experiment_held_eval_cache with empty response filter succeeds" jq -e \
    '.provider=="vibe" and .summary.verdict=="APPROVE"' "$work/gb-held-empty.json"

  for h_idx_feat in \
    'filter:"vibe_cli_model_catalog_filter":{"defaultValue":{"settings":{"mistral-5-0-flash":{"thinking":"medium"}}}}' \
    'default_agent:"vibe_cli_default_agent":{"defaultValue":"custom"}' \
    'smart_approve:"vibe_cli_smart_approve":{"defaultValue":true}' \
    'smart_approve_app:"vibe_cli_smart_approve_app_server":{"defaultValue":"on"}'
  do
    hname="${h_idx_feat%%:*}"; hjson="${h_idx_feat#*:}"
    cat > "$work/gbhome/experiment_held_eval_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"response":{"features":{$hjson}}}}}
EOF
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/gbhome" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/gb-held-${hname}.json" 2>/dev/null || true
    tr_check "fresh experiment_held_eval_cache ($hname) excludes vibe and refuses launch" bash -c '
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
      [ "$2" = "$3" ]' _ "$work/gb-held-${hname}.json" "$before" "$(calls_n)"
  done

  local cache payload version gb_features
  gb_features='{"vibe_cli_model_catalog_filter":{"defaultValue":{"settings":{"mistral-5-0-flash":{"thinking":"medium"}}}},"vibe_cli_default_agent":{"defaultValue":"accept-edits"},"vibe_cli_smart_approve":{"defaultValue":true}}'
  rm "$work/gbhome/experiment_held_eval_cache.json"
  mkdir "$repo/caller"
  for cache in experiment_eval_cache.json experiment_held_eval_cache.json; do
    payload="{\"features\":$gb_features}"
    if [ "$cache" = experiment_held_eval_cache.json ]; then payload="{\"response\":$payload}"; fi
    printf '{"acct":{"stored_at_timestamp":%s,"payload":%s}}\n' "$xacct_now" "$payload" > "$work/gbhome/$cache"
    for version in 3.2.7 unknown; do
      echo "vibe $version" > "$work/gbhome/stub-version"
      refuse "$cache on vibe $version" "$work/gb-refused.json" VIBE_HOME="$work/gbhome" TRIBUNAL_BASE_REF=HEAD~1
      tr_check "$cache refusal names the setting, file and minimum version" jq -e --arg file "$work/gbhome/$cache" \
        '(.note | contains("setting vibe_cli_model_catalog_filter in " + $file)) and
         (.note | contains("vibe >= 3.2.8")) and (.note | contains("no verified zero-price route") | not)' "$work/gb-refused.json"
    done
    echo 'vibe 3.2.8' > "$work/gbhome/stub-version"
    echo 'vibe 3.2.7' > "$repo/stub-version"
    repo="$repo/caller" refuse "$cache on vibe 3.2.7 in the launch directory" "$work/gb-refused.json" VIBE_HOME="$work/gbhome" TRIBUNAL_BASE_REF=HEAD~1
    tr_check "$cache refusal uses the launch directory version" jq -e --arg file "$work/gbhome/$cache" \
      '.note | contains("setting vibe_cli_model_catalog_filter in " + $file)' "$work/gb-refused.json"
    rm "$repo/stub-version"
    refuse "$cache on vibe 3.2.7 selected by TRIBUNAL_LEG_ENV" "$work/gb-refused.json" \
      VIBE_HOME="$work/gbhome" TRIBUNAL_BASE_REF=HEAD~1 TRIBUNAL_LEG_ENV='FIXTURE_* TOOLCHAIN_VERSION' TOOLCHAIN_VERSION=3.2.7
    tr_check "$cache refusal uses the forwarded selector" jq -e --arg file "$work/gbhome/$cache" \
      '.note | contains("setting vibe_cli_model_catalog_filter in " + $file)' "$work/gb-refused.json"
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/gbhome" TRIBUNAL_BASE_REF=HEAD~1 > "$work/gb-ok.json"
    tr_check "vibe 3.2.8 launches with $cache" bash -c '
      jq -e ".summary.verdict==\"APPROVE\"" "$1" >/dev/null && [ "$2" -eq "$3" ]' _ "$work/gb-ok.json" "$((before + 1))" "$(calls_n)"
    mv "$work/gbhome/$cache" "$work/$cache"
  done
  mv "$work"/experiment*eval_cache.json "$work/gbhome/"
  : > "$work/gbhome/version-calls"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/gbhome" TRIBUNAL_BASE_REF=HEAD~1 > "$work/gb-both.json"
  tr_check "both eval caches share one version probe" bash -c '
    jq -e ".summary.verdict==\"APPROVE\"" "$1" >/dev/null && [ "$(wc -l < "$2")" -eq 1 ]' _ "$work/gb-both.json" "$work/gbhome/version-calls"

  # 4) enable_model_catalog = false still validates model_catalog_cache.json JSON object root.
  mkdir -p "$work/disarr"
  cat > "$work/disarr/config.toml" <<'EOF'
enable_model_catalog = false
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  printf '%s\n' '[]' > "$work/disarr/model_catalog_cache.json"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/disarr" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/disarr.json" 2>/dev/null || true
  tr_check "enable_model_catalog=false still rejects array-root model_catalog_cache.json" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/disarr.json" "$before" "$(calls_n)"

  # Round-26 Findings 2 & 3: padded/mixed-case default_approval_policy, fallback to smart-approve, and nonfinite temp.
  mkdir -p "$work/padpol" "$work/fbpol" "$work/inftemp"
  cat > "$work/padpol/config.toml" <<'EOF'
default_approval_policy = " ASK "
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/padpol" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/padpol.json" 2>/dev/null || true
  tr_check "padded default_approval_policy excludes vibe and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/padpol.json" "$before" "$(calls_n)"

  cat > "$work/fbpol/config.toml" <<'EOF'
default_approval_policy = "auto-approve"
enable_auto_approve = false
smart_approve_available = true
disabled_agents = ["ask", "accept-edits"]
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/fbpol" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/fbpol.json" 2>/dev/null || true
  tr_check "approval fallback to smart-approve excludes vibe and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/fbpol.json" "$before" "$(calls_n)"

  cp "$work/dupcat/config.toml" "$work/inftemp/config.toml"
  cat > "$work/inftemp/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[
  {"id":"mistral-5-0-flash","label":"Old Unlocked","capabilities":{"function_calling":true},"aliases":["old-alias"],"parameters":{"reasoning":["low","high","max"]}},
  {"id":"mistral-5-0-flash","label":"New Inf Temp Locked","capabilities":{"function_calling":true},"requires":{"kind":"higher_plan"},"parameters":{"temperature":1e309,"reasoning":["low","high","max"]},"aliases":["new-alias"]}
]}}}
EOF
  for inf_req in mistral-5-0-flash old-alias new-alias; do
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/inftemp" TRIBUNAL_VIBE_MODEL="$inf_req" \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/inftemp-${inf_req}.json" 2>/dev/null || true
    tr_check "nonfinite catalog temperature duplicate refuses $inf_req before launch" bash -c '
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
      [ "$2" = "$3" ]' _ "$work/inftemp-${inf_req}.json" "$before" "$(calls_n)"
  done

  # Round-27 Finding 2: catalog-resolved config key requires exact match (mistral-5-0-flash-1 rejected without model_name).
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/catcustomhome" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-0-flash-1 > "$work/cat-key-mismatch.json" 2>/dev/null || true
  tr_check "catalog-resolved key rejects different suffixed config key mistral-5-0-flash-1" jq -e \
    '.provider=="vibe" and (.error|contains("not the requested")) and (.error|contains("phase=model_family"))' \
    "$work/cat-key-mismatch.json"

  # Round-27 Finding 1 (P1): native Vibe plugin agents and plugin enablement fail closed.
  mkdir -p "$work/plughome" "$work/plugcfg"
  free_vibe_config "$work/plughome/config.toml"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/plughome" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-flash \
    FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash > "$work/plughome-ok.json" 2>/dev/null || true
  tr_check "baseline succeeds before user plugin subagent exists" jq -e \
    '.provider=="vibe" and .summary.verdict=="APPROVE"' "$work/plughome-ok.json"

  mkdir -p "$work/plughome/plugins/helper/ai.mistral.vibe/agents"
  printf 'active_model = "mistral-large-4"\n' > "$work/plughome/plugins/helper/ai.mistral.vibe/agents/helper.toml"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/plughome" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/plughome-blk.json" 2>/dev/null || true
  tr_check "user plugin subagent profile excludes vibe and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/plughome-blk.json" "$before" "$(calls_n)"

  mkdir -p "$repo/.vibe/plugins/helper/ai.mistral.vibe/agents"
  printf 'active_model = "mistral-large-4"\n' > "$repo/.vibe/plugins/helper/ai.mistral.vibe/agents/helper.toml"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/plugrepo-blk.json" 2>/dev/null || true
  tr_check "project plugin subagent profile excludes vibe and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/plugrepo-blk.json" "$before" "$(calls_n)"
  rm -rf "$repo/.vibe"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-flash \
    FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash > "$work/plugrepo-ok.json" 2>/dev/null || true
  tr_check "removing project plugin subagent restores route" jq -e \
    '.provider=="vibe" and .summary.verdict=="APPROVE"' "$work/plugrepo-ok.json"

  cat > "$work/plugcfg/config.toml" <<'EOF'
enabled_plugins = ["helper"]
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/plugcfg" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/plugcfg-en.json" 2>/dev/null || true
  tr_check "enabled_plugins setting excludes vibe and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/plugcfg-en.json" "$before" "$(calls_n)"

  cat > "$work/plugcfg/config.toml" <<'EOF'
experimental_enable_remote_plugins = true
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/plugcfg" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/plugcfg-rem.json" 2>/dev/null || true
  tr_check "experimental_enable_remote_plugins=true excludes vibe and refuses launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/plugcfg-rem.json" "$before" "$(calls_n)"

  # Round-27 Finding 3 (P2): preflight does not double-count active vibe as an explicit backup.
  orig_branch="$(git -C "$repo" branch --show-current)"
  git -C "$repo" checkout -q -b feature-vibe-dup-backup
  pf_dup_rc=0
  (
    cd "$repo"
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/free/.vibe" MISTRAL_API_KEY=fixture \
      TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
      TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 TRIBUNAL_BACKUP_LEGS=vibe \
      TRIBUNAL_VIBE=on TRIBUNAL_CODEX=off TRIBUNAL_CLAUDE=off TRIBUNAL_GEMINI=off \
      TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off \
      bash "$PLUGIN_ROOT/scripts/preflight.sh"
  ) > "$work/pf-dup-backup.json" 2>"$work/pf-dup-backup.err" || pf_dup_rc=$?
  git -C "$repo" checkout -q "$orig_branch"
  git -C "$repo" branch -q -D feature-vibe-dup-backup
  tr_check "preflight refuses quorum when TRIBUNAL_BACKUP_LEGS duplicates active vibe" bash -c '
    [ "$1" -ne 0 ] &&
    grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$2"' _ "$pf_dup_rc" "$work/pf-dup-backup.err"

  # Explicit TRIBUNAL_BACKUP_LEGS may name a provider excluded via TRIBUNAL_<P>=off (documented backup contract),
  # while still stripping active providers so they are never double-counted toward quorum.
  select_out="$(
    cd "$repo"
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/free/.vibe" MISTRAL_API_KEY=fixture \
      TRIBUNAL_CODEX=on TRIBUNAL_VIBE=off TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
      TRIBUNAL_BACKUP_LEGS=vibe,codex \
      bash -c '. "$1/scripts/lib.sh"; tribunal_select_panel; printf "BACKUPS=%s\n" "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
  )"
  tr_check "select_panel keeps explicitly off backup leg and strips active leg from TRIBUNAL_BACKUP_LEGS" bash -c '
    printf "%s\n" "$1" | grep -qx "BACKUPS=vibe"' _ "$select_out"
  orig_branch="$(git -C "$repo" branch --show-current)"
  git -C "$repo" checkout -q -b feature-vibe-off-backup
  pf_off_rc=0
  (
    cd "$repo"
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/free/.vibe" MISTRAL_API_KEY=fixture \
      TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
      TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 TRIBUNAL_BACKUP_LEGS=vibe,codex \
      TRIBUNAL_CODEX=on TRIBUNAL_VIBE=off TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
      bash "$PLUGIN_ROOT/scripts/preflight.sh"
  ) > "$work/pf-off-backup.json" 2>"$work/pf-off-backup.err" || pf_off_rc=$?
  git -C "$repo" checkout -q "$orig_branch"
  git -C "$repo" branch -q -D feature-vibe-off-backup
  tr_check "preflight accepts explicit off backup leg while excluding active duplicate from backup quorum" bash -c '
    [ "$1" -eq 0 ] &&
    jq -e ".status==\"ok\" and .backup_legs==[\"vibe\"] and any(.warnings[]; .name==\"backup-quorum\" and (.note | contains(\"vibe\")) and ((.note | contains(\"codex\")) | not))" "$2" >/dev/null' _ "$pf_off_rc" "$work/pf-off-backup.json"

  # 2) Custom T2 panel row mistral-large-4 medium overridden to mistral-5-nano is automatically selected with effort=high.
  sed 's/^T2	vibe	mistral-5-flash	high/T2	vibe	mistral-large-4	medium/' "$PLUGIN_ROOT/scripts/review-panel.tsv" > "$work/panel-l4-med.tsv"
  mkdir -p "$work/nanomed"
  cat > "$work/nanomed/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-nano"
alias = "mistral-5-nano"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  select_out="$(
    cd "$repo"
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/nanomed" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_REVIEW_PANEL="$work/panel-l4-med.tsv" TRIBUNAL_VIBE_MODEL=mistral-5-nano TRIBUNAL_PANEL_SIZE=8 \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; printf "EFF %s\n" "${TRIBUNAL_VIBE_EFFORT:-unset}"' _ "$PLUGIN_ROOT"
  )"
  tr_check "select_panel automatically selects T2 large-4 medium overridden to mistral-5-nano with effort=high" bash -c '
    printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "any(.[]; .provider==\"vibe\" and .model==\"mistral-5-nano\" and .effort==\"high\")" >/dev/null &&
    printf "%s\n" "$1" | grep -qx "EFF high"' _ "$select_out"

  # Finding 1: local thinking_levels=["low","max"] + fresh catalog reasoning=["low","high","max"] must allow explicit efforts.
  local_cat_ts="$(date +%s)"
  mkdir -p "$work/repro-explicit"
  cat > "$work/repro-explicit/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-0-flash"
provider = "mistral"
thinking_levels = ["low", "max"]
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cat > "$work/repro-explicit/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$local_cat_ts,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Mistral 5 Flash","capabilities":{"function_calling":true},"parameters":{"reasoning":["low","high","max"]}}]}}}
EOF
  select_out="$(
    cd "$repo"
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/repro-explicit" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_VIBE_MODEL=mistral-5-0-flash TRIBUNAL_VIBE_EFFORT=low TRIBUNAL_PANEL_SIZE=8 \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"' _ "$PLUGIN_ROOT"
  )"
  tr_check "select_panel keeps vibe when explicit effort overrides local/catalog default disagreement" bash -c '
    printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "any(.[]; .provider==\"vibe\" and .model==\"mistral-5-0-flash\" and .effort==\"low\")" >/dev/null' _ "$select_out"
  orig_branch="$(git -C "$repo" branch --show-current)"
  git -C "$repo" checkout -q -b feature-repro-explicit
  pf_exp_rc=0
  (
    cd "$repo"
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/repro-explicit" MISTRAL_API_KEY=fixture \
      TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
      TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 \
      TRIBUNAL_CODEX=on TRIBUNAL_VIBE=on TRIBUNAL_VIBE_MODEL=mistral-5-0-flash TRIBUNAL_VIBE_EFFORT=low \
      TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
      bash "$PLUGIN_ROOT/scripts/preflight.sh"
  ) > "$work/pf-repro-explicit.json" 2>"$work/pf-repro-explicit.err" || pf_exp_rc=$?
  git -C "$repo" checkout -q "$orig_branch"
  git -C "$repo" branch -q -D feature-repro-explicit
  tr_check "preflight marks vibe usable with explicit effort despite local/catalog default disagreement" bash -c '
    [ "$1" -eq 0 ] &&
    jq -e ".status==\"ok\" and any(.providers[]; .name==\"vibe\" and .status==\"usable\")" "$2" >/dev/null' _ "$pf_exp_rc" "$work/pf-repro-explicit.json"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/repro-explicit" TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
    TRIBUNAL_VIBE_EFFORT=low TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-0-flash FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash \
    > "$work/repro-explicit-ok.json" 2>/dev/null || true
  tr_check "run-vibe-review launches explicit effort when local and catalog defaults disagree" bash -c '
    jq -e ".provider==\"vibe\" and .summary.verdict==\"APPROVE\"" "$1" >/dev/null &&
    grep -qxF -- --thinking "$2" && grep -qxF -- low "$2"' _ "$work/repro-explicit-ok.json" "$work/args"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/repro-explicit" TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/repro-omitted-bad.json" 2>/dev/null || true
  tr_check "run-vibe-review refuses omitted effort when local and catalog defaults disagree" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/repro-omitted-bad.json" "$before" "$(calls_n)"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/repro-explicit" TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
    TRIBUNAL_PANEL_SELECTED=1 TRIBUNAL_RISK=T2 TRIBUNAL_BASE_REF=HEAD~1 > "$work/repro-panel-omitted-bad.json" 2>/dev/null || true
  tr_check "run-vibe-review treats TRIBUNAL_PANEL_SELECTED=1 without TRIBUNAL_VIBE_EFFORT as omitted effort" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/repro-panel-omitted-bad.json" "$before" "$(calls_n)"

  # Round-30 Finding 1: cross-account catalog conflict must fail closed even when local thinking = "low" and effort is explicit.
  mkdir -p "$work/xacctlocal"
  cat > "$work/xacctlocal/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-0-flash"
provider = "mistral"
thinking = "low"
input_price = 0
output_price = 0
cached_input_price = 0

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
thinking = "low"
input_price = 0
output_price = 0
cached_input_price = 0

[[models]]
name = "mistral-5-0-flash"
alias = "custom-flash"
provider = "mistral"
thinking = "low"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cp "$work/xacctmerge/model_catalog_cache.json" "$work/xacctlocal/model_catalog_cache.json"
  for xloc_m in mistral-5-0-flash mistral-5-flash custom-flash; do
    xloc_rc=0; env VIBE_HOME="$work/xacctlocal" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route "$2" "" low' _ "$PLUGIN_ROOT" "$xloc_m" >/dev/null 2>&1 || xloc_rc=$?
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/xacctlocal" TRIBUNAL_VIBE_MODEL="$xloc_m" \
      TRIBUNAL_VIBE_EFFORT=low TRIBUNAL_BASE_REF=HEAD~1 > "$work/xacctlocal-$xloc_m.json" 2>/dev/null || true
    tr_check "cross-account catalog conflict with local thinking=low and explicit effort ($xloc_m) refuses launch" bash -c '
      [ "$1" -ne 0 ] &&
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$2" >/dev/null &&
      [ "$3" = "$4" ]' _ "$xloc_rc" "$work/xacctlocal-$xloc_m.json" "$before" "$(calls_n)"
  done

  # Round-32: all four alternative Mistral 5 spellings fail closed on higher_plan and cross-account conflicts even when catalog aliases are absent.
  mkdir -p "$work/altfam-lock" "$work/altfam-xacct"
  cat > "$work/altfam-lock/config.toml" <<'EOF'
[[models]]
name = "mistral-5-flash"
provider = "mistral"
thinking = "low"
input_price = 0
output_price = 0
cached_input_price = 0

[[models]]
name = "mistral-flash-5-0"
provider = "mistral"
thinking = "low"
input_price = 0
output_price = 0
cached_input_price = 0

[[models]]
name = "mistral-5-nano"
provider = "mistral"
thinking = "low"
input_price = 0
output_price = 0
cached_input_price = 0

[[models]]
name = "mistral-nano-5-0"
provider = "mistral"
thinking = "low"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cp "$work/altfam-lock/config.toml" "$work/altfam-xacct/config.toml"
  cat > "$work/altfam-lock/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[
  {"id":"mistral-5-0-flash","label":"Flash","capabilities":{"function_calling":true},"requires":{"kind":"higher_plan"},"parameters":{"reasoning":["low","high","max"]}},
  {"id":"mistral-5-0-nano","label":"Nano","capabilities":{"function_calling":true},"requires":{"kind":"higher_plan"},"parameters":{"reasoning":["low","high","max"]}}
]}}}
EOF
  cat > "$work/altfam-xacct/model_catalog_cache.json" <<EOF
{
  "acct-1":{"stored_at_timestamp":$xacct_now,"payload":{"models":[
    {"id":"mistral-5-0-flash","label":"Flash","capabilities":{"function_calling":true},"parameters":{"reasoning":["low","high","max"]}},
    {"id":"mistral-5-0-nano","label":"Nano","capabilities":{"function_calling":true},"parameters":{"reasoning":["low","high","max"]}}
  ]}},
  "acct-2":{"stored_at_timestamp":$xacct_now,"payload":{"models":[
    {"id":"mistral-5-0-flash","label":"Flash","capabilities":{"function_calling":true},"parameters":{"reasoning":["low","medium"]}},
    {"id":"mistral-5-0-nano","label":"Nano","capabilities":{"function_calling":true},"parameters":{"reasoning":["low","medium"]}}
  ]}}
}
EOF
  for alt_m in mistral-5-flash mistral-flash-5-0 mistral-5-nano mistral-nano-5-0; do
    al_rc=0; env VIBE_HOME="$work/altfam-lock" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route "$2" "" low' _ "$PLUGIN_ROOT" "$alt_m" >/dev/null 2>&1 || al_rc=$?
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/altfam-lock" TRIBUNAL_VIBE_MODEL="$alt_m" \
      TRIBUNAL_VIBE_EFFORT=low TRIBUNAL_BASE_REF=HEAD~1 > "$work/altlock-$alt_m.json" 2>/dev/null || true
    tr_check "alias-less catalog higher_plan blocks alternative spelling ($alt_m)" bash -c '
      [ "$1" -ne 0 ] &&
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$2" >/dev/null &&
      [ "$3" = "$4" ]' _ "$al_rc" "$work/altlock-$alt_m.json" "$before" "$(calls_n)"
    ax_rc=0; env VIBE_HOME="$work/altfam-xacct" bash -c '. "$1/scripts/lib-vibe-price.sh"; mmo_vibe_require_free_route "$2" "" low' _ "$PLUGIN_ROOT" "$alt_m" >/dev/null 2>&1 || ax_rc=$?
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/altfam-xacct" TRIBUNAL_VIBE_MODEL="$alt_m" \
      TRIBUNAL_VIBE_EFFORT=low TRIBUNAL_BASE_REF=HEAD~1 > "$work/altxacct-$alt_m.json" 2>/dev/null || true
    tr_check "alias-less cross-account conflict blocks alternative spelling ($alt_m)" bash -c '
      [ "$1" -ne 0 ] &&
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$2" >/dev/null &&
      [ "$3" = "$4" ]' _ "$ax_rc" "$work/altxacct-$alt_m.json" "$before" "$(calls_n)"
  done

  # Round-33 Finding 2: malformed local [[models]] fields (max_context_length=0, temperature=[], top_p=2) cannot yield active seat or backup quorum.
  for bad_kv in 'max_context_length = 0' 'temperature = []' 'top_p = 2'; do
    bad_tag="${bad_kv%% *}"
    mkdir -p "$work/badcfg-$bad_tag"
    cat > "$work/badcfg-$bad_tag/config.toml" <<EOF
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
$bad_kv
input_price = 0
output_price = 0
cached_input_price = 0
EOF
    select_bad="$(
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/badcfg-$bad_tag" MISTRAL_API_KEY=fixture \
        DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
        bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_MODEL TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do [ -n "$leg" ] && printf "BACKUP %s\n" "$leg"; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
    )"
    orig_branch="$(git -C "$repo" branch --show-current)"
    git -C "$repo" checkout -q -b "feature-badcfg-$bad_tag"
    pf_act_rc=0
    (
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/badcfg-$bad_tag" MISTRAL_API_KEY=fixture \
        TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
        TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 \
        TRIBUNAL_CODEX=on TRIBUNAL_VIBE=on TRIBUNAL_VIBE_MODEL=mistral-5-flash \
        TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
        bash "$PLUGIN_ROOT/scripts/preflight.sh"
    ) > "$work/pf-badact-$bad_tag.json" 2>"$work/pf-badact-$bad_tag.err" || pf_act_rc=$?
    pf_bak_rc=0
    (
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/badcfg-$bad_tag" MISTRAL_API_KEY=fixture \
        TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
        TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 TRIBUNAL_BACKUP_LEGS=vibe \
        TRIBUNAL_CODEX=on TRIBUNAL_VIBE=off TRIBUNAL_VIBE_MODEL=mistral-5-flash \
        TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
        bash "$PLUGIN_ROOT/scripts/preflight.sh"
    ) > "$work/pf-badbak-$bad_tag.json" 2>"$work/pf-badbak-$bad_tag.err" || pf_bak_rc=$?
    git -C "$repo" checkout -q "$orig_branch"
    git -C "$repo" branch -q -D "feature-badcfg-$bad_tag"
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/badcfg-$bad_tag" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/badcfg-$bad_tag.json" 2>/dev/null || true
    tr_check "malformed local model setting ($bad_kv) blocks select, active/backup preflight quorum, and launch" bash -c '
      printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
      ! printf "%s\n" "$1" | grep -qx "BACKUP vibe" &&
      [ "$2" -ne 0 ] && grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$3" &&
      [ "$4" -ne 0 ] && grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$5" &&
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$6" >/dev/null &&
      [ "$7" = "$8" ]' _ "$select_bad" "$pf_act_rc" "$work/pf-badact-$bad_tag.err" "$pf_bak_rc" "$work/pf-badbak-$bad_tag.err" "$work/badcfg-$bad_tag.json" "$before" "$(calls_n)"
  done

  # Round-34: negative price on unselected row and invalid [[providers]] backend (openai) block active and backup quorum.
  for r34_case in 'neg_inp:unsel-neg-inp' 'neg_out:unsel-neg-out' 'neg_cached:unsel-neg-cached' 'bad_backend:invalid-backend'; do
    r34_tag="${r34_case%%:*}"; r34_name="${r34_case#*:}"
    mkdir -p "$work/r34-$r34_tag"
    case "$r34_tag" in
      neg_inp) extra_toml=$'[[models]]\nname = "unsel"\nprovider = "mistral"\ninput_price = -1\noutput_price = 0\ncached_input_price = 0' ;;
      neg_out) extra_toml=$'[[models]]\nname = "unsel"\nprovider = "mistral"\ninput_price = 0\noutput_price = -1\ncached_input_price = 0' ;;
      neg_cached) extra_toml=$'[[models]]\nname = "unsel"\nprovider = "mistral"\ninput_price = 0\noutput_price = 0\ncached_input_price = -1' ;;
      bad_backend) extra_toml=$'[[providers]]\nname = "badprov"\napi_base = "http://127.0.0.1:8080/v1"\nbackend = "openai"' ;;
    esac
    cat > "$work/r34-$r34_tag/config.toml" <<EOF
$extra_toml

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
    select_r34="$(
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r34-$r34_tag" MISTRAL_API_KEY=fixture \
        DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
        bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_MODEL TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do [ -n "$leg" ] && printf "BACKUP %s\n" "$leg"; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
    )"
    orig_branch="$(git -C "$repo" branch --show-current)"
    git -C "$repo" checkout -q -b "feature-r34-$r34_tag"
    pf_r34_act=0
    (
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r34-$r34_tag" MISTRAL_API_KEY=fixture \
        TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
        TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 \
        TRIBUNAL_CODEX=on TRIBUNAL_VIBE=on TRIBUNAL_VIBE_MODEL=mistral-5-flash \
        TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
        bash "$PLUGIN_ROOT/scripts/preflight.sh"
    ) > "$work/pf-r34-act-$r34_tag.json" 2>"$work/pf-r34-act-$r34_tag.err" || pf_r34_act=$?
    pf_r34_bak=0
    (
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r34-$r34_tag" MISTRAL_API_KEY=fixture \
        TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
        TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 TRIBUNAL_BACKUP_LEGS=vibe \
        TRIBUNAL_CODEX=on TRIBUNAL_VIBE=off TRIBUNAL_VIBE_MODEL=mistral-5-flash \
        TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
        bash "$PLUGIN_ROOT/scripts/preflight.sh"
    ) > "$work/pf-r34-bak-$r34_tag.json" 2>"$work/pf-r34-bak-$r34_tag.err" || pf_r34_bak=$?
    git -C "$repo" checkout -q "$orig_branch"
    git -C "$repo" branch -q -D "feature-r34-$r34_tag"
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/r34-$r34_tag" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/r34-$r34_tag.json" 2>/dev/null || true
    tr_check "invalid Vibe config ($r34_name) blocks select, active/backup preflight quorum, and launch" bash -c '
      printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
      ! printf "%s\n" "$1" | grep -qx "BACKUP vibe" &&
      [ "$2" -ne 0 ] && grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$3" &&
      [ "$4" -ne 0 ] && grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$5" &&
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$6" >/dev/null &&
      [ "$7" = "$8" ]' _ "$select_r34" "$pf_r34_act" "$work/pf-r34-act-$r34_tag.err" "$pf_r34_bak" "$work/pf-r34-bak-$r34_tag.err" "$work/r34-$r34_tag.json" "$before" "$(calls_n)"
  done

  # Round-35: invalid headers, top-level auto_compact_threshold=0, [vision_model] without supports_images, negative catalog temperature + higher_plan, and unpinned active_model="".
  for r35_tag in hdr_slash hdr_dup global_act vision_nosup; do
    mkdir -p "$work/r35-$r35_tag"
    case "$r35_tag" in
      hdr_slash) extra_toml=$'[[providers]]\nname = "p1"\napi_base = "http://127.0.0.1:8080/v1"\nenv_http_headers = {"X/Foo" = "VALUE"}' ;;
      hdr_dup) extra_toml=$'[[providers]]\nname = "p1"\napi_base = "http://127.0.0.1:8080/v1"\nenv_http_headers = {"X-Tag" = "A", "x-tag" = "B"}' ;;
      global_act) extra_toml='auto_compact_threshold = 0' ;;
      vision_nosup) extra_toml=$'[vision_model]\nname = "mistral-5-0-flash"\nprovider = "mistral"\ninput_price = 0\noutput_price = 0\ncached_input_price = 0' ;;
    esac
    cat > "$work/r35-$r35_tag/config.toml" <<EOF
$extra_toml

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
    select_r35="$(
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r35-$r35_tag" MISTRAL_API_KEY=fixture \
        DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
        bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_MODEL TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do [ -n "$leg" ] && printf "BACKUP %s\n" "$leg"; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
    )"
    orig_branch="$(git -C "$repo" branch --show-current)"
    git -C "$repo" checkout -q -b "feature-r35-$r35_tag"
    pf_r35_act=0
    (
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r35-$r35_tag" MISTRAL_API_KEY=fixture \
        TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
        TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 \
        TRIBUNAL_CODEX=on TRIBUNAL_VIBE=on TRIBUNAL_VIBE_MODEL=mistral-5-flash \
        TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
        bash "$PLUGIN_ROOT/scripts/preflight.sh"
    ) > "$work/pf-r35-act-$r35_tag.json" 2>"$work/pf-r35-act-$r35_tag.err" || pf_r35_act=$?
    pf_r35_bak=0
    (
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r35-$r35_tag" MISTRAL_API_KEY=fixture \
        TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
        TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 TRIBUNAL_BACKUP_LEGS=vibe \
        TRIBUNAL_CODEX=on TRIBUNAL_VIBE=off TRIBUNAL_VIBE_MODEL=mistral-5-flash \
        TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
        bash "$PLUGIN_ROOT/scripts/preflight.sh"
    ) > "$work/pf-r35-bak-$r35_tag.json" 2>"$work/pf-r35-bak-$r35_tag.err" || pf_r35_bak=$?
    git -C "$repo" checkout -q "$orig_branch"
    git -C "$repo" branch -q -D "feature-r35-$r35_tag"
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/r35-$r35_tag" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/r35-$r35_tag.json" 2>/dev/null || true
    tr_check "invalid Vibe config ($r35_tag) blocks select, active/backup preflight quorum, and launch" bash -c '
      printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
      ! printf "%s\n" "$1" | grep -qx "BACKUP vibe" &&
      [ "$2" -ne 0 ] && grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$3" &&
      [ "$4" -ne 0 ] && grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$5" &&
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$6" >/dev/null &&
      [ "$7" = "$8" ]' _ "$select_r35" "$pf_r35_act" "$work/pf-r35-act-$r35_tag.err" "$pf_r35_bak" "$work/pf-r35-bak-$r35_tag.err" "$work/r35-$r35_tag.json" "$before" "$(calls_n)"
  done

  mkdir -p "$work/r35-negtemp"
  cat > "$work/r35-negtemp/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-0-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  cat > "$work/r35-negtemp/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Neg Temp Locked","capabilities":{"function_calling":true},"requires":{"kind":"higher_plan"},"parameters":{"temperature":-0.1,"reasoning":["low","high","max"]}}]}}}
EOF
  orig_branch="$(git -C "$repo" branch --show-current)"
  git -C "$repo" checkout -q -b feature-r35-negtemp
  pf_negtemp_act=0
  (
    cd "$repo"
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r35-negtemp" MISTRAL_API_KEY=fixture \
      TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
      TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 \
      TRIBUNAL_CODEX=on TRIBUNAL_VIBE=on TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
      TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
      bash "$PLUGIN_ROOT/scripts/preflight.sh"
  ) > "$work/pf-negtemp-act.json" 2>"$work/pf-negtemp-act.err" || pf_negtemp_act=$?
  git -C "$repo" checkout -q "$orig_branch"
  git -C "$repo" branch -q -D feature-r35-negtemp
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/r35-negtemp" TRIBUNAL_VIBE_MODEL=mistral-5-0-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/r35-negtemp.json" 2>/dev/null || true
  tr_check "negative catalog temperature keeps higher_plan lock and blocks active preflight and launch" bash -c '
    [ "$1" -ne 0 ] && grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$2" &&
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$3" >/dev/null &&
    [ "$4" = "$5" ]' _ "$pf_negtemp_act" "$work/pf-negtemp-act.err" "$work/r35-negtemp.json" "$before" "$(calls_n)"

  mkdir -p "$work/r35-unpinned"
  cat > "$work/r35-unpinned/config.toml" <<'EOF'
active_model = ""
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/r35-unpinned" TRIBUNAL_VIBE_MODEL=default \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/r35-unpinned-def.json" 2>/dev/null || true
  tr_check "unpinned active_model=\"\" still refuses default route without launch" bash -c '
    jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/r35-unpinned-def.json" "$before" "$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/r35-unpinned" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-flash FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash \
    > "$work/r35-unpinned-exp.json" 2>/dev/null || true
  tr_check "unpinned active_model=\"\" allows explicit zero-priced mistral-5-flash route" jq -e \
    '.provider=="vibe" and .model=="mistral-5-0-flash" and .summary.verdict=="APPROVE"' "$work/r35-unpinned-exp.json"

  # Round-36: invalid global bounds (max_subagents=0, agent_max_output_tokens=-1) and unusable context windows block select, active/backup preflight quorum, and launch.
  for r36_tag in subagents0 agent_out_neg ctx_8192 ctx_eq_out; do
    mkdir -p "$work/r36-$r36_tag"
    case "$r36_tag" in
      subagents0)
        cat > "$work/r36-$r36_tag/config.toml" <<'EOF'
max_subagents = 0

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      agent_out_neg)
        cat > "$work/r36-$r36_tag/config.toml" <<'EOF'
agent_max_output_tokens = -1

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      ctx_8192)
        cat > "$work/r36-$r36_tag/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
max_context_length = 8192
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      ctx_eq_out)
        cat > "$work/r36-$r36_tag/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
max_context_length = 16000
max_output_tokens = 16000
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
    esac
    select_r36="$(
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r36-$r36_tag" MISTRAL_API_KEY=fixture \
        DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
        bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_MODEL TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do [ -n "$leg" ] && printf "BACKUP %s\n" "$leg"; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
    )"
    orig_branch="$(git -C "$repo" branch --show-current)"
    git -C "$repo" checkout -q -b "feature-r36-$r36_tag"
    pf_r36_act=0
    (
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r36-$r36_tag" MISTRAL_API_KEY=fixture \
        TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
        TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 \
        TRIBUNAL_CODEX=on TRIBUNAL_VIBE=on TRIBUNAL_VIBE_MODEL=mistral-5-flash \
        TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
        bash "$PLUGIN_ROOT/scripts/preflight.sh"
    ) > "$work/pf-r36-act-$r36_tag.json" 2>"$work/pf-r36-act-$r36_tag.err" || pf_r36_act=$?
    pf_r36_bak=0
    (
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r36-$r36_tag" MISTRAL_API_KEY=fixture \
        TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
        TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 TRIBUNAL_BACKUP_LEGS=vibe \
        TRIBUNAL_CODEX=on TRIBUNAL_VIBE=off TRIBUNAL_VIBE_MODEL=mistral-5-flash \
        TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
        bash "$PLUGIN_ROOT/scripts/preflight.sh"
    ) > "$work/pf-r36-bak-$r36_tag.json" 2>"$work/pf-r36-bak-$r36_tag.err" || pf_r36_bak=$?
    git -C "$repo" checkout -q "$orig_branch"
    git -C "$repo" branch -q -D "feature-r36-$r36_tag"
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/r36-$r36_tag" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/r36-$r36_tag.json" 2>/dev/null || true
    tr_check "invalid Vibe config/window ($r36_tag) blocks select, active/backup preflight quorum, and launch" bash -c '
      printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
      ! printf "%s\n" "$1" | grep -qx "BACKUP vibe" &&
      [ "$2" -ne 0 ] && grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$3" &&
      [ "$4" -ne 0 ] && grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$5" &&
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$6" >/dev/null &&
      [ "$7" = "$8" ]' _ "$select_r36" "$pf_r36_act" "$work/pf-r36-act-$r36_tag.err" "$pf_r36_bak" "$work/pf-r36-bak-$r36_tag.err" "$work/r36-$r36_tag.json" "$before" "$(calls_n)"
  done

  # Round-37: undersized catalog window (8192), alias window mismatch with max_output_tokens=300000,
  # invalid [tools.bash] timeout pair, and invalid [tools.read_file] permission="allow" block select, active/backup preflight quorum, and launch.
  for r37_tag in cat_8k alias_win_300k bash_timeout read_perm; do
    mkdir -p "$work/r37-$r37_tag"
    r37_model=mistral-5-flash
    case "$r37_tag" in
      cat_8k)
        r37_model=mistral-5-0-flash
        cat > "$work/r37-$r37_tag/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-0-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        cat > "$work/r37-$r37_tag/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Small Cat","max_context_length":8192,"capabilities":{"function_calling":true},"parameters":{"reasoning":["low","high","max"]}}]}}}
EOF
        ;;
      alias_win_300k)
        cat > "$work/r37-$r37_tag/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
max_output_tokens = 300000
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        cat > "$work/r37-$r37_tag/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"Big Cat","max_context_length":1048576,"capabilities":{"function_calling":true},"aliases":["mistral-5-flash"],"parameters":{"reasoning":["low","high","max"]}}]}}}
EOF
        ;;
      bash_timeout)
        cat > "$work/r37-$r37_tag/config.toml" <<'EOF'
[tools.bash]
default_timeout = 60
max_timeout_seconds = 30

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      read_perm)
        cat > "$work/r37-$r37_tag/config.toml" <<'EOF'
[tools.read_file]
permission = "allow"

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
    esac
    select_r37="$(
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r37-$r37_tag" MISTRAL_API_KEY=fixture \
        DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
        TRIBUNAL_VIBE_MODEL="$r37_model" \
        bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do [ -n "$leg" ] && printf "BACKUP %s\n" "$leg"; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
    )"
    orig_branch="$(git -C "$repo" branch --show-current)"
    git -C "$repo" checkout -q -b "feature-r37-$r37_tag"
    pf_r37_act=0
    (
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r37-$r37_tag" MISTRAL_API_KEY=fixture \
        TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
        TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 \
        TRIBUNAL_CODEX=on TRIBUNAL_VIBE=on TRIBUNAL_VIBE_MODEL="$r37_model" \
        TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
        bash "$PLUGIN_ROOT/scripts/preflight.sh"
    ) > "$work/pf-r37-act-$r37_tag.json" 2>"$work/pf-r37-act-$r37_tag.err" || pf_r37_act=$?
    pf_r37_bak=0
    (
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r37-$r37_tag" MISTRAL_API_KEY=fixture \
        TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
        TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 TRIBUNAL_BACKUP_LEGS=vibe \
        TRIBUNAL_CODEX=on TRIBUNAL_VIBE=off TRIBUNAL_VIBE_MODEL="$r37_model" \
        TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
        bash "$PLUGIN_ROOT/scripts/preflight.sh"
    ) > "$work/pf-r37-bak-$r37_tag.json" 2>"$work/pf-r37-bak-$r37_tag.err" || pf_r37_bak=$?
    git -C "$repo" checkout -q "$orig_branch"
    git -C "$repo" branch -q -D "feature-r37-$r37_tag"
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/r37-$r37_tag" TRIBUNAL_VIBE_MODEL="$r37_model" \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/r37-$r37_tag.json" 2>/dev/null || true
    tr_check "Round-37 invalid Vibe catalog/tool config ($r37_tag) blocks select, active/backup preflight quorum, and launch" bash -c '
      printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
      ! printf "%s\n" "$1" | grep -qx "BACKUP vibe" &&
      [ "$2" -ne 0 ] && grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$3" &&
      [ "$4" -ne 0 ] && grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$5" &&
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$6" >/dev/null &&
      [ "$7" = "$8" ]' _ "$select_r37" "$pf_r37_act" "$work/pf-r37-act-$r37_tag.err" "$pf_r37_bak" "$work/pf-r37-bak-$r37_tag.err" "$work/r37-$r37_tag.json" "$before" "$(calls_n)"
  done

  # Round-38: outside_workdir="always", max_images=0 / 4294967296, and generic api_style="openai-chat" block select, active/backup preflight quorum, and launch.
  for r38_tag in outside_always maximg0 maximg_over generic_chat; do
    mkdir -p "$work/r38-$r38_tag"
    case "$r38_tag" in
      outside_always)
        cat > "$work/r38-$r38_tag/config.toml" <<'EOF'
outside_workdir = "always"

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      maximg0)
        cat > "$work/r38-$r38_tag/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
max_images = 0
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      maximg_over)
        cat > "$work/r38-$r38_tag/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
max_images = 4294967296
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      generic_chat)
        cat > "$work/r38-$r38_tag/config.toml" <<'EOF'
[[providers]]
name = "custom-gen"
api_base = "http://127.0.0.1:8080/v1"
backend = "generic"
api_style = "openai-chat"

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "custom-gen"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
    esac
    select_r38="$(
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r38-$r38_tag" MISTRAL_API_KEY=fixture \
        DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
        bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_MODEL TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do [ -n "$leg" ] && printf "BACKUP %s\n" "$leg"; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
    )"
    orig_branch="$(git -C "$repo" branch --show-current)"
    git -C "$repo" checkout -q -b "feature-r38-$r38_tag"
    pf_r38_act=0
    (
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r38-$r38_tag" MISTRAL_API_KEY=fixture \
        TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
        TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 \
        TRIBUNAL_CODEX=on TRIBUNAL_VIBE=on TRIBUNAL_VIBE_MODEL=mistral-5-flash \
        TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
        bash "$PLUGIN_ROOT/scripts/preflight.sh"
    ) > "$work/pf-r38-act-$r38_tag.json" 2>"$work/pf-r38-act-$r38_tag.err" || pf_r38_act=$?
    pf_r38_bak=0
    (
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r38-$r38_tag" MISTRAL_API_KEY=fixture \
        TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
        TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 TRIBUNAL_BACKUP_LEGS=vibe \
        TRIBUNAL_CODEX=on TRIBUNAL_VIBE=off TRIBUNAL_VIBE_MODEL=mistral-5-flash \
        TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
        bash "$PLUGIN_ROOT/scripts/preflight.sh"
    ) > "$work/pf-r38-bak-$r38_tag.json" 2>"$work/pf-r38-bak-$r38_tag.err" || pf_r38_bak=$?
    git -C "$repo" checkout -q "$orig_branch"
    git -C "$repo" branch -q -D "feature-r38-$r38_tag"
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/r38-$r38_tag" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/r38-$r38_tag.json" 2>/dev/null || true
    tr_check "Round-38 invalid Vibe config/adapter ($r38_tag) blocks select, active/backup preflight quorum, and launch" bash -c '
      printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
      ! printf "%s\n" "$1" | grep -qx "BACKUP vibe" &&
      [ "$2" -ne 0 ] && grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$3" &&
      [ "$4" -ne 0 ] && grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$5" &&
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$6" >/dev/null &&
      [ "$7" = "$8" ]' _ "$select_r38" "$pf_r38_act" "$work/pf-r38-act-$r38_tag.err" "$pf_r38_bak" "$work/pf-r38-bak-$r38_tag.err" "$work/r38-$r38_tag.json" "$before" "$(calls_n)"
  done

  # Round-39: custom Mistral endpoint catalog states, uncached fallback on 1M other-acct cache,
  # vertex/bedrock adapter prerequisites, max_resident_sessions=-1, and vision_model adapter errors.
  for r39_tag in cust_cat_on other_1m_300k vertex_noproj bedrock_nopath resident_neg vision_chat; do
    mkdir -p "$work/r39-$r39_tag"
    r39_model=mistral-5-flash
    case "$r39_tag" in
      cust_cat_on)
        cat > "$work/r39-$r39_tag/config.toml" <<'EOF'
[[providers]]
name = "mistral"
api_base = "http://127.0.0.1:8080/v1"
backend = "mistral"

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      other_1m_300k)
        r39_model=mistral-5-0-flash
        cat > "$work/r39-$r39_tag/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-0-flash"
provider = "mistral"
max_output_tokens = 300000
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        cat > "$work/r39-$r39_tag/model_catalog_cache.json" <<EOF
{"other-acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[{"id":"mistral-5-0-flash","label":"1M Cat","max_context_length":1048576,"capabilities":{"function_calling":true},"parameters":{"reasoning":["low","high","max"]}}]}}}
EOF
        ;;
      vertex_noproj)
        cat > "$work/r39-$r39_tag/config.toml" <<'EOF'
[[providers]]
name = "vtx"
api_base = "https://us-central1-aiplatform.googleapis.com"
backend = "generic"
api_style = "vertex-anthropic"
region = "us-central1"

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "vtx"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      bedrock_nopath)
        cat > "$work/r39-$r39_tag/config.toml" <<'EOF'
[[providers]]
name = "bdr"
api_base = "https://bedrock-runtime.us-east-1.amazonaws.com"
backend = "generic"
api_style = "bedrock-anthropic"

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "bdr"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      resident_neg)
        cat > "$work/r39-$r39_tag/config.toml" <<'EOF'
max_resident_sessions = -1

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      vision_chat)
        cat > "$work/r39-$r39_tag/config.toml" <<'EOF'
[[providers]]
name = "badvis"
api_base = "http://127.0.0.1:8080/v1"
backend = "generic"
api_style = "openai-chat"

[vision_model]
name = "vis-m"
provider = "badvis"
supports_images = true

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
    esac
    select_r39="$(
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r39-$r39_tag" MISTRAL_API_KEY=fixture \
        DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
        TRIBUNAL_VIBE_MODEL="$r39_model" \
        bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_MODEL TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do [ -n "$leg" ] && printf "BACKUP %s\n" "$leg"; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
    )"
    orig_branch="$(git -C "$repo" branch --show-current)"
    git -C "$repo" checkout -q -b "feature-r39-$r39_tag"
    pf_r39_act=0
    (
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r39-$r39_tag" MISTRAL_API_KEY=fixture \
        TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
        TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 \
        TRIBUNAL_CODEX=on TRIBUNAL_VIBE=on TRIBUNAL_VIBE_MODEL="$r39_model" \
        TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
        bash "$PLUGIN_ROOT/scripts/preflight.sh"
    ) > "$work/pf-r39-act-$r39_tag.json" 2>"$work/pf-r39-act-$r39_tag.err" || pf_r39_act=$?
    pf_r39_bak=0
    (
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r39-$r39_tag" MISTRAL_API_KEY=fixture \
        TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
        TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 TRIBUNAL_BACKUP_LEGS=vibe \
        TRIBUNAL_CODEX=on TRIBUNAL_VIBE=off TRIBUNAL_VIBE_MODEL="$r39_model" \
        TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
        bash "$PLUGIN_ROOT/scripts/preflight.sh"
    ) > "$work/pf-r39-bak-$r39_tag.json" 2>"$work/pf-r39-bak-$r39_tag.err" || pf_r39_bak=$?
    git -C "$repo" checkout -q "$orig_branch"
    git -C "$repo" branch -q -D "feature-r39-$r39_tag"
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/r39-$r39_tag" TRIBUNAL_VIBE_MODEL="$r39_model" \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/r39-$r39_tag.json" 2>/dev/null || true
    tr_check "Round-39 invalid Vibe probe/window/adapter ($r39_tag) blocks select, active/backup preflight quorum, and launch" bash -c '
      printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
      ! printf "%s\n" "$1" | grep -qx "BACKUP vibe" &&
      [ "$2" -ne 0 ] && grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$3" &&
      [ "$4" -ne 0 ] && grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$5" &&
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$6" >/dev/null &&
      [ "$7" = "$8" ]' _ "$select_r39" "$pf_r39_act" "$work/pf-r39-act-$r39_tag.err" "$pf_r39_bak" "$work/pf-r39-bak-$r39_tag.err" "$work/r39-$r39_tag.json" "$before" "$(calls_n)"
  done

  mkdir -p "$work/r39-cust-cat-off"
  cat > "$work/r39-cust-cat-off/config.toml" <<'EOF'
enable_model_catalog = false

[[providers]]
name = "mistral"
api_base = "http://127.0.0.1:8080/v1"
backend = "mistral"

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/r39-cust-cat-off" TRIBUNAL_VIBE_MODEL=mistral-5-flash \
    TRIBUNAL_RISK=T2 TRIBUNAL_BASE_REF=HEAD~1 FIXTURE_VIBE_SERVED=mistral-5-flash FIXTURE_VIBE_MODEL_NAME=mistral-5-0-flash \
    > "$work/r39-cust-cat-off.json" 2>/dev/null || true
  tr_check "custom Mistral endpoint succeeds when enable_model_catalog=false" jq -e \
    '.provider=="vibe" and .model=="mistral-5-0-flash" and .summary.verdict=="APPROVE"' "$work/r39-cust-cat-off.json"

  # Round-40: versioned Mistral 5 backend effort check, uncached KNOWN_MODELS 200k window (claude-sonnet-4-5), and invalid generic URL port.
  mkdir -p "$work/r40-ver"
  cat > "$work/r40-ver/config.toml" <<'EOF'
[[models]]
name = "mistral-5-0-flash-2612"
alias = "ver-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  select_ver="$(
    cd "$repo"
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r40-ver" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_VIBE_MODEL=ver-flash TRIBUNAL_PANEL_SIZE=8 \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; printf "EFF %s\n" "${TRIBUNAL_VIBE_EFFORT:-unset}"' _ "$PLUGIN_ROOT"
  )"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/r40-ver" TRIBUNAL_VIBE_MODEL=ver-flash \
    TRIBUNAL_VIBE_EFFORT=medium TRIBUNAL_BASE_REF=HEAD~1 > "$work/r40-ver-med.json" 2>/dev/null || true
  tr_check "versioned mistral-5-0-flash-2612 selects high at T2 and rejects medium effort without launch" bash -c '
    printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "any(.[]; .provider==\"vibe\" and .model==\"ver-flash\" and .effort==\"high\")" >/dev/null &&
    printf "%s\n" "$1" | grep -qx "EFF high" &&
    jq -e ".provider==\"vibe\" and (.error|contains(\"is rejected by Mistral 5\"))" "$2" >/dev/null &&
    [ "$3" = "$4" ]' _ "$select_ver" "$work/r40-ver-med.json" "$before" "$(calls_n)"

  for r40_tag in sonnet_210k ns_sonnet_210k bad_port bad_ipv4 bad_bracket bad_headers bad_hdr_ws bad_idna bad_idna_fw bad_idna_puny bad_cl_framing bad_te_framing bad_timeout0 bad_timeout_neg; do
    mkdir -p "$work/r40-$r40_tag"
    r40_model=mistral-5-flash
    case "$r40_tag" in
      sonnet_210k)
        r40_model=claude-sonnet-4-5
        cat > "$work/r40-$r40_tag/config.toml" <<'EOF'
[[models]]
name = "claude-sonnet-4-5"
alias = "claude-sonnet-4-5"
provider = "mistral"
max_output_tokens = 210000
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      ns_sonnet_210k)
        r40_model=claude-sonnet-4-5
        cat > "$work/r40-$r40_tag/config.toml" <<'EOF'
[[models]]
name = "anthropic/claude-sonnet-4-5"
alias = "claude-sonnet-4-5"
provider = "mistral"
max_output_tokens = 210000
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        cat > "$work/r40-$r40_tag/model_catalog_cache.json" <<EOF
{"acct":{"stored_at_timestamp":$xacct_now,"payload":{"models":[{"id":"anthropic/claude-sonnet-4-5","label":"Aliased 1M","max_context_length":1048576,"capabilities":{"function_calling":true}}]}}}
EOF
        ;;
      bad_port)
        cat > "$work/r40-$r40_tag/config.toml" <<'EOF'
[[providers]]
name = "badurl"
api_base = "https://example.invalid:bad/v1"
backend = "generic"

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "badurl"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      bad_ipv4)
        cat > "$work/r40-$r40_tag/config.toml" <<'EOF'
[[providers]]
name = "badipv4"
api_base = "https://999.1.1.1/v1"
backend = "generic"

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "badipv4"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      bad_bracket)
        cat > "$work/r40-$r40_tag/config.toml" <<'EOF'
[[providers]]
name = "badbrk"
api_base = "https://[v1.foo]/v1"
backend = "generic"

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "badbrk"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      bad_headers)
        cat > "$work/r40-$r40_tag/config.toml" <<'EOF'
[[providers]]
name = "badhdr"
api_base = "https://example.invalid/v1"
backend = "generic"
extra_headers = { "X-Project" = "München" }

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "badhdr"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      bad_hdr_ws)
        cat > "$work/r40-$r40_tag/config.toml" <<'EOF'
[[providers]]
name = "wshdr"
api_base = "https://example.invalid/v1"
backend = "generic"
extra_headers = { "X-Project" = "Munchen " }

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "wshdr"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      bad_idna)
        cat > "$work/r40-$r40_tag/config.toml" <<'EOF'
[[providers]]
name = "badidna"
api_base = "https://münchen_test.example.org/v1"
backend = "generic"

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "badidna"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      bad_idna_fw)
        cat > "$work/r40-$r40_tag/config.toml" <<'EOF'
[[providers]]
name = "badfw"
api_base = "https://api１.example.org/v1"
backend = "generic"

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "badfw"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      bad_idna_puny)
        cat > "$work/r40-$r40_tag/config.toml" <<'EOF'
[[providers]]
name = "badpuny"
api_base = "https://xn--a.münchen.example.org/v1"
backend = "generic"

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "badpuny"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      bad_cl_framing)
        cat > "$work/r40-$r40_tag/config.toml" <<'EOF'
[[providers]]
name = "badcl"
api_base = "https://example.invalid/v1"
backend = "generic"
extra_headers = { "Content-Length" = "0" }

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "badcl"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      bad_te_framing)
        cat > "$work/r40-$r40_tag/config.toml" <<'EOF'
[[providers]]
name = "badte"
api_base = "https://example.invalid/v1"
backend = "generic"
extra_headers = { "Transfer-Encoding" = "gzip" }

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "badte"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      bad_timeout0)
        cat > "$work/r40-$r40_tag/config.toml" <<'EOF'
api_timeout = 0

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
      bad_timeout_neg)
        cat > "$work/r40-$r40_tag/config.toml" <<'EOF'
api_timeout = -1

[[models]]
name = "mistral-5-0-flash"
alias = "mistral-5-flash"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
        ;;
    esac
    select_r40="$(
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r40-$r40_tag" MISTRAL_API_KEY=fixture \
        DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
        TRIBUNAL_VIBE_MODEL="$r40_model" \
        bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; while IFS= read -r leg; do [ -n "$leg" ] && printf "BACKUP %s\n" "$leg"; done <<< "$TRIBUNAL_SELECTED_BACKUPS"' _ "$PLUGIN_ROOT"
    )"
    orig_branch="$(git -C "$repo" branch --show-current)"
    git -C "$repo" checkout -q -b "feature-r40-$r40_tag"
    pf_r40_act=0
    (
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r40-$r40_tag" MISTRAL_API_KEY=fixture \
        TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
        TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 \
        TRIBUNAL_CODEX=on TRIBUNAL_VIBE=on TRIBUNAL_VIBE_MODEL="$r40_model" \
        TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
        bash "$PLUGIN_ROOT/scripts/preflight.sh"
    ) > "$work/pf-r40-act-$r40_tag.json" 2>"$work/pf-r40-act-$r40_tag.err" || pf_r40_act=$?
    pf_r40_bak=0
    (
      cd "$repo"
      env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r40-$r40_tag" MISTRAL_API_KEY=fixture \
        TRIBUNAL_BASE_BRANCH="$orig_branch" TRIBUNAL_BASE_REF=HEAD~1 \
        TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 TRIBUNAL_BACKUP_LEGS=vibe \
        TRIBUNAL_CODEX=on TRIBUNAL_VIBE=off TRIBUNAL_VIBE_MODEL="$r40_model" \
        TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_CLAUDE=off \
        bash "$PLUGIN_ROOT/scripts/preflight.sh"
    ) > "$work/pf-r40-bak-$r40_tag.json" 2>"$work/pf-r40-bak-$r40_tag.err" || pf_r40_bak=$?
    git -C "$repo" checkout -q "$orig_branch"
    git -C "$repo" branch -q -D "feature-r40-$r40_tag"
    before="$(calls_n)"
    run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/r40-$r40_tag" TRIBUNAL_VIBE_MODEL="$r40_model" \
      TRIBUNAL_BASE_REF=HEAD~1 > "$work/r40-$r40_tag.json" 2>/dev/null || true
    tr_check "Round-40 unusable window/endpoint ($r40_tag) blocks select, active/backup preflight quorum, and launch" bash -c '
      printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "all(.[]; .provider != \"vibe\")" >/dev/null &&
      ! printf "%s\n" "$1" | grep -qx "BACKUP vibe" &&
      [ "$2" -ne 0 ] && grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$3" &&
      [ "$4" -ne 0 ] && grep -q "PREFLIGHT FAIL: usable legs (1) below TRIBUNAL_MIN_OK_LEGS (2)" "$5" &&
      jq -e ".provider==\"vibe\" and .status==\"disabled\"" "$6" >/dev/null &&
      [ "$7" = "$8" ]' _ "$select_r40" "$pf_r40_act" "$work/pf-r40-act-$r40_tag.err" "$pf_r40_bak" "$work/pf-r40-bak-$r40_tag.err" "$work/r40-$r40_tag.json" "$before" "$(calls_n)"
  done

  mkdir -p "$work/r41-ns-m5"
  cat > "$work/r41-ns-m5/config.toml" <<'EOF'
[[models]]
name = "mistralai/mistral-5-flash"
alias = "ns-m5"
provider = "mistral"
input_price = 0
output_price = 0
cached_input_price = 0
EOF
  select_r41="$(
    cd "$repo"
    env PATH="$fake:/usr/bin:/bin" HOME="$work/nohome" VIBE_HOME="$work/r41-ns-m5" MISTRAL_API_KEY=fixture \
      DEEPSEEK_API_KEY=fixture XAI_API_KEY=fixture GEMINI_API_KEY=fixture \
      TRIBUNAL_RISK=T2 TRIBUNAL_VIBE_MODEL=ns-m5 TRIBUNAL_PANEL_SIZE=8 \
      bash -c '. "$1/scripts/lib.sh"; unset TRIBUNAL_VIBE TRIBUNAL_VIBE_EFFORT TRIBUNAL_CODEX TRIBUNAL_CLAUDE TRIBUNAL_GROK TRIBUNAL_MUSE TRIBUNAL_DEEPSEEK TRIBUNAL_GEMINI TRIBUNAL_QWEN TRIBUNAL_PANEL_SELECTED TRIBUNAL_BACKUP_LEGS; tribunal_select_panel; printf "PANEL %s\n" "$TRIBUNAL_SELECTED_PANEL_JSON"; printf "EFF %s\n" "${TRIBUNAL_VIBE_EFFORT:-unset}"' _ "$PLUGIN_ROOT"
  )"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/r41-ns-m5" \
    TRIBUNAL_RISK=T2 TRIBUNAL_VIBE_MODEL=ns-m5 TRIBUNAL_VIBE_EFFORT=medium \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/r41-m5-med.json" 2>/dev/null || true
  tr_check "Round-41 namespaced Mistral 5 selects high at T2 and rejects medium effort" bash -c '
    printf "%s\n" "$1" | sed -n "s/^PANEL //p" | jq -e "any(.[]; .provider==\"vibe\" and .model==\"ns-m5\" and .effort==\"high\")" >/dev/null &&
    printf "%s\n" "$1" | grep -qx "EFF high" &&
    jq -e ".provider==\"vibe\" and (.error|contains(\"is rejected by Mistral 5\"))" "$2" >/dev/null &&
    [ "$3" = "$4" ]' _ "$select_r41" "$work/r41-m5-med.json" "$before" "$(calls_n)"
  before="$(calls_n)"
  run_vibe TRIBUNAL_VIBE=on MISTRAL_API_KEY=fixture VIBE_HOME="$work/r41-ns-m5" \
    TRIBUNAL_RISK=T2 TRIBUNAL_VIBE_MODEL=ns-m5 \
    FIXTURE_VIBE_SERVED=ns-m5 FIXTURE_VIBE_MODEL_NAME=mistralai/mistral-5-flash \
    TRIBUNAL_BASE_REF=HEAD~1 > "$work/r41-m5-ok.json"
  after_calls="$(calls_n)"
  expected_calls="$((before + 1))"
  tr_check "Round-41 namespaced Mistral 5 runs at T2 with resolved high effort" bash -c '
    jq -e ".provider==\"vibe\" and .model==\"mistralai/mistral-5-flash\" and .summary.verdict==\"APPROVE\"" "$1" >/dev/null &&
    [ "$2" = "$3" ]' _ "$work/r41-m5-ok.json" "$after_calls" "$expected_calls"

  plugin="$work/plugin"; collection="$work/collection"
  mkdir -p "$plugin/scripts" "$plugin/schemas" "$plugin/.claude-plugin" "$plugin/integrity" "$work/gh"
  cp "$PLUGIN_ROOT/scripts/collect-review-evidence.sh" "$PLUGIN_ROOT/scripts/"collector-*.sh "$plugin/scripts/"
  cp "$PLUGIN_ROOT/scripts/lib.sh" "$PLUGIN_ROOT/scripts/"lib-*.sh "$PLUGIN_ROOT/scripts/review-panel.tsv" "$plugin/scripts/"
  cp "$PLUGIN_ROOT/scripts/check-runner-bundle.sh" "$PLUGIN_ROOT/scripts/generate-runner-bundle.sh" "$plugin/scripts/"
  cp "$PLUGIN_ROOT/scripts/dsh-review.patch.yml" "$PLUGIN_ROOT/scripts/run-vibe-review.sh" "$plugin/scripts/" 2>/dev/null || true
  cp "$PLUGIN_ROOT/schemas/review-output.json" "$plugin/schemas/"
  cp "$PLUGIN_ROOT/.claude-plugin/plugin.json" "$plugin/.claude-plugin/plugin.json"
  for provider in codex gemini deepseek qwen grok muse claude vibe; do
    cat > "$plugin/scripts/run-$provider-review.sh" <<EOF
#!/usr/bin/env bash
base="\$(git rev-parse --verify "\${TRIBUNAL_BASE_REF}^{commit}")"
head="\$(git rev-parse --verify 'HEAD^{commit}')"
jq -nc --arg base "\$base" --arg head "\$head" --arg ref "\$TRIBUNAL_BASE_REF" \\
  '{provider:"$provider",model:"fixture",files_examined:["file.txt"],findings:[],
    summary:{total_findings:0,critical:0,high:0,medium:0,low:0,quality_score:10,verdict:"APPROVE"},
    diff_stat:{files_changed:1,insertions:1,deletions:0,base:\$ref,base_oid:\$base,head_oid:\$head,truncated:false}}' \\
  | jq 'if .provider == "grok" then .grok_execution={verdict_phase:"inspect",inspect_exit_code:0,requested_effort:null,verdict_effort:null} else . end'
EOF
  done
  chmod +x "$plugin/scripts/"*.sh
  "$plugin/scripts/generate-runner-bundle.sh" >/dev/null
  cat > "$work/gh/gh" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = repo ]; then
  jq -nc '{nameWithOwner:"example/fixture",url:"https://github.com/example/fixture"}'
else
  jq -nc --arg base "$FIXTURE_BASE" --arg head "$FIXTURE_HEAD" \
    '{number:8,url:"https://github.com/example/fixture/pull/8",state:"OPEN",baseRefName:"main",baseRefOid:$base,headRefName:"feature",headRefOid:$head,body:"Fixture"}'
fi
EOF
  chmod +x "$work/gh/gh"
  git -C "$repo" remote add origin https://github.com/example/fixture.git
  base="$(git -C "$repo" rev-parse HEAD~1)"; head="$(git -C "$repo" rev-parse HEAD)"
  PATH="$work/gh:/usr/bin:/bin" FIXTURE_BASE="$base" FIXTURE_HEAD="$head" \
    TRIBUNAL_PANEL_SIZE=8 TRIBUNAL_VIBE=on TRIBUNAL_CODEX=on TRIBUNAL_CLAUDE=on TRIBUNAL_GEMINI=on \
    TRIBUNAL_GROK=on TRIBUNAL_MUSE=on TRIBUNAL_DEEPSEEK=on TRIBUNAL_QWEN=on TRIBUNAL_BACKUP_LEGS=off \
    MISTRAL_API_KEY=fixture VIBE_HOME="$work/free/.vibe" HOME="$work/nohome" \
    bash "$plugin/scripts/collect-review-evidence.sh" collect --repo-root "$repo" --pr 8 --output "$collection" \
    > "$work/collect.json"
  tr_check "collector seals all eight providers including vibe" jq -e \
    '(.providers|length)==8 and ([.providers[].provider]|sort)==["claude","codex","deepseek","gemini","grok","muse","qwen","vibe"] and all(.providers[]; .status=="ok")' \
    "$collection/manifest.json"

  mkdir -p "$work/launch/relhome"
  free_vibe_config "$work/launch/relhome/config.toml"
  (
    cd "$work/launch"
    PATH="$fake:$work/gh:/usr/bin:/bin" FIXTURE_BASE="$base" FIXTURE_HEAD="$head" \
      TRIBUNAL_PANEL_SIZE=2 TRIBUNAL_MIN_OK_LEGS=2 TRIBUNAL_BACKUP_LEGS=off \
      TRIBUNAL_VIBE=on TRIBUNAL_CODEX=off TRIBUNAL_CLAUDE=off TRIBUNAL_GEMINI=off \
      TRIBUNAL_GROK=off TRIBUNAL_MUSE=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off \
      MISTRAL_API_KEY=fixture VIBE_HOME=relhome HOME="$work/nohome" \
      TRIBUNAL_LEG_ENV='FIXTURE_*' \
      FIXTURE_VIBE_CALLS="$calls" FIXTURE_VIBE_ARGS="$work/rel-args" FIXTURE_VIBE_MODELS_SEEN="$work/rel-models" \
      bash "$PLUGIN_ROOT/scripts/collect-review-evidence.sh" collect --repo-root "$repo" --pr 8 --output "$work/rel-collection"
  ) > "$work/rel-collect.json" 2>"$work/rel-collect.err" || true
  tr_check "collector normalizes relative VIBE_HOME before worktree launch" jq -e \
    'any(.providers[]; .provider=="vibe" and .status=="ok")' "$work/rel-collection/manifest.json"
  tr_check "shared vibe price gate is byte-identical" cmp \
    "$PLUGIN_ROOT/../multi-model-orchestrator/scripts/lib-vibe-price.sh" "$PLUGIN_ROOT/scripts/lib-vibe-price.sh"
  tr_check "runner bundle check passes" bash "$PLUGIN_ROOT/scripts/check-runner-bundle.sh"
  popd >/dev/null
  rm -rf "$work"
}

test_vibe_leg_and_zero_spend
