#!/usr/bin/env bash
# Sourced by tests/run-tests.sh. Issue #815: post-quorum straggler grace.

test_post_quorum_straggler_grace() {
  local work repo fake plugin state base head n ec t0 dt provider hostgrok bad gpid
  work="$(mktemp -d)"; repo="$work/repo"; fake="$work/bin"; plugin="$work/plugin"; state="$work/state"
  hostgrok="$work/hostgrok"
  mkdir -p "$repo" "$fake" "$state" "$plugin" "$hostgrok"
  cp -r "$PLUGIN_ROOT/scripts" "$PLUGIN_ROOT/schemas" "$PLUGIN_ROOT/.claude-plugin" "$plugin/"
  mkdir -p "$plugin/integrity"
  (
    cd "$repo" && git init -q && git config user.email t@t && git config user.name t
    printf 'one\n' > app.txt && git add app.txt && git commit -q -m base
    printf 'two\n' > app.txt && git commit -q -am change
    git remote add origin https://github.com/example/fixture.git
  )
  base="$(git -C "$repo" rev-parse HEAD~1)"; head="$(git -C "$repo" rev-parse HEAD)"
  # Fixture legs: FIXTURE_<P>_MODE = ok | fail | sleep (ignores TERM) | slow2 (ok after 2s) | mutate (dirties worktree, then ok)
  cat > "$plugin/scripts/fixture-leg.sh" <<'EOF'
#!/usr/bin/env bash
p="$1"; modevar="FIXTURE_${p^^}_MODE"; mode="${!modevar:-ok}"
togglevar="TRIBUNAL_${p^^}"
if [ "${!togglevar:-on}" = off ]; then
  printf '{"provider":"%s","status":"disabled","note":"fixture disabled"}\n' "$p"; exit 0
fi
case "$mode" in
  fail) jq -nc --arg p "$p" '{provider:$p,error:"fixture failure"}'; exit 0 ;;
  sleep) trap '' TERM; sleep 60; exit 0 ;;
  slow2) sleep 2 ;;
  mutate) printf 'scratch\n' > scratch.txt ;;
esac
base="$(git rev-parse --verify "${TRIBUNAL_BASE_REF}^{commit}")"; head="$(git rev-parse --verify 'HEAD^{commit}')"
jq -nc --arg p "$p" --arg b "$TRIBUNAL_BASE_REF" --arg bo "$base" --arg ho "$head" \
  '{provider:$p,model:"fixture",files_examined:["app.txt"],findings:[],summary:{total_findings:0,critical:0,high:0,medium:0,low:0,quality_score:10,verdict:"APPROVE"},diff_stat:{files_changed:1,insertions:1,deletions:0,base:$b,base_oid:$bo,head_oid:$ho,truncated:false}}'
EOF
  for provider in codex gemini deepseek qwen muse claude vibe; do
    printf '#!/usr/bin/env bash\nexec bash "$(dirname "$0")/fixture-leg.sh" %s\n' "$provider" > "$plugin/scripts/run-$provider-review.sh"
  done
  cp "$plugin/scripts/run-grok-review.sh" "$work/real-grok-review.sh"
  printf '#!/usr/bin/env bash\nexec bash "$(dirname "$0")/fixture-leg.sh" grok\n' > "$plugin/scripts/run-grok-review.sh"
  chmod +x "$plugin/scripts/"*.sh
  for cli in codex muse dsh; do printf '#!/usr/bin/env bash\nexit 0\n' > "$fake/$cli"; chmod +x "$fake/$cli"; done
  printf '#!/usr/bin/env bash\n[ "${1:-}" = auth ] && printf "%%s\\n" "{\\"loggedIn\\":true}"\nexit 0\n' > "$fake/claude"
  cat > "$fake/gh" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = repo ] && [ "$2" = view ]; then
  jq -nc '{nameWithOwner:"example/fixture",url:"https://github.com/example/fixture"}'
elif [ "$1" = pr ] && [ "$2" = view ]; then
  jq -nc --argjson number "$3" --arg base "$FIXTURE_BASE" --arg head "$FIXTURE_HEAD" \
    '{number:$number,url:("https://github.com/example/fixture/pull/"+($number|tostring)),state:"OPEN",
      baseRefName:"main",baseRefOid:$base,headRefName:"feature",headRefOid:$head,body:"Bound PR body"}'
else exit 2; fi
EOF
  chmod +x "$fake/gh" "$fake/claude"
  # Fake grok CLI: inspect (--session-id) hangs; finalize (--resume) approves.
  cat > "$fake/grok" <<'EOF'
#!/usr/bin/env bash
case " $* " in
  *" --session-id "*) printf 'started\n' > "$FIXTURE_STATE/grok.inspect.started"; exec sleep 60 ;;
esac
jq -nc '{structuredOutput:{provider:"grok",model:"fixture",files_examined:["app.txt"],findings:[],summary:{total_findings:0,critical:0,high:0,medium:0,low:0,quality_score:10,verdict:"APPROVE"}},modelUsage:{"grok-fixture":{}}}'
EOF
  chmod +x "$fake/grok"
  jq -nc '{"https://auth.x.ai::fixture":{key:"access-fixture",refresh_token:"refresh-fixture",expires_at:"2099-01-01T00:00:00Z",auth_mode:"oidc"}}' > "$hostgrok/auth.json"
  chmod 600 "$hostgrok/auth.json"
  "$plugin/scripts/generate-runner-bundle.sh" >/dev/null

  wait_for_marker() {
    local marker="$1" pid="$2" max_s="${3:-10}" ticks=0 max_ticks
    max_ticks=$((max_s * 10))
    while [ ! -e "$marker" ]; do
      if ! kill -0 "$pid" 2>/dev/null; then return 1; fi
      if [ "$ticks" -ge "$max_ticks" ]; then
        kill -TERM "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
        return 1
      fi
      sleep 0.1
      ticks=$((ticks + 1))
    done
    return 0
  }

  n=0
  collect() {  # collect ENV... -> sets $collection
    n=$((n + 1)); collection="$work/collection-$n"; : > "$work/collect-$n.err"
    t0=$SECONDS
    (env -u TRIBUNAL_RISK -u TRIBUNAL_POST_QUORUM_GRACE_SECONDS \
      TRIBUNAL_GEMINI=off TRIBUNAL_DEEPSEEK=off TRIBUNAL_QWEN=off TRIBUNAL_GROK=off TRIBUNAL_VIBE=off TRIBUNAL_BACKUP_LEGS=off \
      TRIBUNAL_MIN_OK_LEGS=2 GROK_HOME="$hostgrok" \
      PATH="$fake:$PATH" FIXTURE_BASE="$base" FIXTURE_HEAD="$head" FIXTURE_STATE="$state" "$@" \
      timeout -k 1 60 "$plugin/scripts/collect-review-evidence.sh" collect --repo-root "$repo" --pr 7 \
      --output "$collection" > "$work/collect-$n.json" 2> "$work/collect-$n.err")
  }
  run_collect() { ec=0; collect "$@" || ec=$?; dt=$((SECONDS - t0)); }
  status_of() { jq -r --arg p "$1" '.providers[] | select(.provider == $p) | .status' "$collection/manifest.json"; }
  err_of() { jq -r '.error // empty' "$collection/providers/$1.json"; }

  # Test 1: non-recovering straggler is cut off; completed legs are preserved.
  run_collect FIXTURE_MUSE_MODE=sleep TRIBUNAL_MUSE=on TRIBUNAL_POST_QUORUM_GRACE_SECONDS=1
  straggler_cut() {
    [ "$ec" -eq 0 ] && [ "$dt" -lt 15 ] || return 1
    [ "$(status_of codex)" = ok ] && [ "$(status_of claude)" = ok ] && [ "$(status_of muse)" = failed ] || return 1
    err_of muse | grep -Fq 'straggler terminated after post-quorum grace (1s)' || return 1
    [ "$(status_of gemini)" = disabled ] || return 1
    grep -Fq 'tribunal evidence: codex: ok (' "$work/collect-$n.err" \
      && grep -Fq 'tribunal evidence: claude: ok (' "$work/collect-$n.err" \
      && grep -Fq 'tribunal evidence: muse: failed (' "$work/collect-$n.err" \
      && grep -Fq 'post-quorum grace (1s) expired' "$work/collect-$n.err"
  }
  tr_check "non-recovering straggler is terminated after grace and completed legs stay ok" straggler_cut
  no_disabled_lines() { ! grep -Eq 'tribunal evidence: (gemini|deepseek|qwen|grok|vibe): (ok|failed) \(' "$work/collect-$n.err"; }
  tr_check "no completion lines are logged for disabled legs" no_disabled_lines

  # grace=0 must not signal a leg that the operator disabled.
  run_collect TRIBUNAL_POST_QUORUM_GRACE_SECONDS=0 TRIBUNAL_MUSE=on FIXTURE_MUSE_MODE=sleep
  grace0_disabled_kept() {
    [ "$ec" -eq 0 ] && [ "$(status_of gemini)" = disabled ] && [ "$(status_of muse)" = failed ] \
      && ! grep 'signaling stragglers' "$work/collect-$n.err" | grep -Fq gemini
  }
  tr_check "grace=0 cuts stragglers but never signals disabled legs" grace0_disabled_kept

  # Test 3: quorum not reached -> slow leg is not cut off.
  run_collect TRIBUNAL_POST_QUORUM_GRACE_SECONDS=0 TRIBUNAL_MUSE=on FIXTURE_MUSE_MODE=slow2 FIXTURE_CODEX_MODE=fail
  no_quorum_no_cut() {
    [ "$ec" -eq 0 ] && [ "$(status_of codex)" = failed ] && [ "$(status_of claude)" = ok ] && [ "$(status_of muse)" = ok ]
  }
  tr_check "grace does not cut a leg before quorum is reached" no_quorum_no_cut

  # Test 4: validation.
  invalid_grace_rejected() {
    [ "$ec" -eq 1 ] && grep -Fq 'invalid TRIBUNAL_POST_QUORUM_GRACE_SECONDS' "$work/collect-$n.err" && [ ! -e "$collection" ]
  }
  for bad in -1 abc 1801 ' 5' 05x; do
    run_collect TRIBUNAL_POST_QUORUM_GRACE_SECONDS="$bad"
    tr_check "invalid grace '$bad' fails closed before any leg runs" invalid_grace_rejected
  done
  run_collect TRIBUNAL_POST_QUORUM_GRACE_SECONDS=off TRIBUNAL_MUSE=on FIXTURE_MUSE_MODE=slow2
  off_waits() { [ "$ec" -eq 0 ] && [ "$dt" -ge 2 ] && [ "$(status_of muse)" = ok ]; }
  tr_check "grace=off waits for a slow leg past one second" off_waits

  # Test 2: Grok SIGTERM during inspect -> finalize recovery.
  cp "$work/real-grok-review.sh" "$plugin/scripts/run-grok-review.sh"
  "$plugin/scripts/generate-runner-bundle.sh" >/dev/null
  rm -f "$state/grok.inspect.started"
  (
    cd "$repo"
    env -u TRIBUNAL_REVIEW_INPUT_DIR PATH="$fake:$PATH" GROK_HOME="$hostgrok" FIXTURE_STATE="$state" TRIBUNAL_BASE_REF=HEAD~1 \
      bash "$plugin/scripts/run-grok-review.sh" > "$work/grok-standalone.json" 2> "$work/grok-standalone.err" &
    gpid=$!
    if ! wait_for_marker "$state/grok.inspect.started" "$gpid"; then
      printf 'grok inspect marker never appeared; stderr tail:\n' >&2; tail -n 20 "$work/grok-standalone.err" >&2 || true
      return 1
    fi
    kill -USR1 "$gpid"
    wait "$gpid" || true
  )
  standalone_recovers() {
    jq -e '(has("error")|not) and .grok_execution.verdict_phase == "finalize" and .grok_execution.inspect_exit_code >= 0 and .grok_execution.inspect_exit_code <= 255' "$work/grok-standalone.json" >/dev/null
  }
  tr_check "standalone Grok SIGUSR1 during inspect finalizes from the session" standalone_recovers

  # Standalone Grok: SIGTERM during inspect is a clean cancellation; no finalize resume.
  mkdir -p "$work/bin3"
  cat > "$work/bin3/grok" <<'GROKEOF'
#!/usr/bin/env bash
case " $* " in
  *" --resume "*) printf 'ran\n' > "$FIXTURE_STATE/resume.ran"; exit 0 ;;
  *" --session-id "*) printf 'started\n' > "$FIXTURE_STATE/inspect.started"; exec sleep 60 ;;
esac
exit 0
GROKEOF
  chmod +x "$work/bin3/grok"
  rm -f "$state/inspect.started" "$state/resume.ran"
  term_rc=""
  (
    cd "$repo"
    env -u TRIBUNAL_REVIEW_INPUT_DIR PATH="$work/bin3:$fake:$PATH" GROK_HOME="$hostgrok" FIXTURE_STATE="$state" TRIBUNAL_BASE_REF=HEAD~1 \
      bash "$plugin/scripts/run-grok-review.sh" > "$work/grok-term.json" 2> "$work/grok-term.err" &
    gpid=$!
    if ! wait_for_marker "$state/inspect.started" "$gpid"; then
      printf 'grok inspect marker never appeared; stderr tail:\n' >&2; tail -n 20 "$work/grok-term.err" >&2 || true
      return 1
    fi
    kill -TERM "$gpid"
    trc=0
    wait "$gpid" || trc=$?
    printf '%s\n' "$trc" > "$work/grok-term.rc"
  )
  term_no_finalize() {
    [ "$(cat "$work/grok-term.rc" 2>/dev/null)" = 143 ] && [ ! -e "$state/resume.ran" ]
  }
  tr_check "standalone Grok SIGTERM during inspect exits without launching finalize" term_no_finalize

  # Mutating leg must not count toward post-quorum grace.
  run_collect TRIBUNAL_POST_QUORUM_GRACE_SECONDS=0 TRIBUNAL_MUSE=on FIXTURE_MUSE_MODE=slow2 FIXTURE_CODEX_MODE=mutate
  mutated_not_counted() {
    [ "$ec" -eq 0 ] && [ "$(status_of codex)" = failed ] && [ "$(status_of claude)" = ok ] && [ "$(status_of muse)" = ok ] \
      && err_of codex | grep -Fq 'provider mutated its review worktree'
  }
  tr_check "mutating leg does not count toward post-quorum grace" mutated_not_counted

  # Leading-zero finalize timeout must parse as base 10.
  run_collect TRIBUNAL_POST_QUORUM_GRACE_SECONDS=1 TRIBUNAL_MUSE=on FIXTURE_MUSE_MODE=sleep TRIBUNAL_GROK_FINALIZE_TIMEOUT_SECONDS=089
  leading_zero_ok() {
    [ "$ec" -eq 0 ] && [ "$(status_of codex)" = ok ] && [ "$(status_of claude)" = ok ] && [ "$(status_of muse)" = failed ] \
      && ! grep -Fq 'value too great for base' "$work/collect-$n.err"
  }
  tr_check "leading-zero TRIBUNAL_GROK_FINALIZE_TIMEOUT_SECONDS is parsed as decimal" leading_zero_ok

  # Standalone Grok: exit-0 progress-only inspect, SIGTERM while finalize is blocked.
  mkdir -p "$work/bin2"
  cat > "$work/bin2/grok" <<'GROKEOF'
#!/usr/bin/env bash
case " $* " in
  *" --session-id "*) printf '{"type":"progress","message":"working"}\n'; exit 0 ;;
esac
printf 'started\n' > "$FIXTURE_STATE/grok.finalize.started"; exec sleep 60
GROKEOF
  chmod +x "$work/bin2/grok"
  rm -f "$state/grok.finalize.started"
  (
    cd "$repo"
    env -u TRIBUNAL_REVIEW_INPUT_DIR PATH="$work/bin2:$fake:$PATH" GROK_HOME="$hostgrok" FIXTURE_STATE="$state" TRIBUNAL_BASE_REF=HEAD~1 \
      bash "$plugin/scripts/run-grok-review.sh" > "$work/grok-final-int.json" 2> "$work/grok-final-int.err" &
    gpid=$!
    if ! wait_for_marker "$state/grok.finalize.started" "$gpid"; then
      printf 'grok finalize marker never appeared; stderr tail:\n' >&2; tail -n 20 "$work/grok-final-int.err" >&2 || true
      return 1
    fi
    kill -TERM "$gpid"
    wait "$gpid" || true
  )
  finalize_rc_preserved() {
    if ! jq -e '(.error | capture("finalize_rc=(?<frc>[0-9]+).*exit=(?<ex>[0-9]+)")) | (.frc == .ex) and ((.frc == "143") or (.frc == "124"))' "$work/grok-final-int.json" >/dev/null 2>&1; then
      printf 'grok-final-int.json: %s\n' "$(cat "$work/grok-final-int.json" 2>/dev/null || true)" >&2
      printf 'grok-final-int.err: %s\n' "$(tail -n 20 "$work/grok-final-int.err" 2>/dev/null || true)" >&2
      return 1
    fi
  }
  tr_check "interrupted finalize without output keeps finalize exit code in the error" finalize_rc_preserved

  # SIGUSR1 (grace) during an already-running finalize must not interrupt it.
  mkdir -p "$work/bin3"
  cat > "$work/bin3/grok" <<'GROKEOF'
#!/usr/bin/env bash
case " $* " in
  *" --session-id "*) printf '{"type":"progress","message":"working"}\n'; exit 0 ;;
esac
printf 'started\n' > "$FIXTURE_STATE/grok.finalize.started"; sleep 2
jq -nc '{structuredOutput:{provider:"grok",model:"fixture",files_examined:["app.txt"],findings:[],summary:{total_findings:0,critical:0,high:0,medium:0,low:0,quality_score:10,verdict:"APPROVE"}},modelUsage:{"grok-fixture":{}}}'
GROKEOF
  chmod +x "$work/bin3/grok"
  rm -f "$state/grok.finalize.started"
  (
    cd "$repo"
    env -u TRIBUNAL_REVIEW_INPUT_DIR PATH="$work/bin3:$fake:$PATH" GROK_HOME="$hostgrok" FIXTURE_STATE="$state" TRIBUNAL_BASE_REF=HEAD~1 \
      bash "$plugin/scripts/run-grok-review.sh" > "$work/grok-usr1.json" 2> "$work/grok-usr1.err" &
    gpid=$!
    if ! wait_for_marker "$state/grok.finalize.started" "$gpid"; then
      printf 'grok finalize marker never appeared; stderr tail:\n' >&2; tail -n 20 "$work/grok-usr1.err" >&2 || true
      return 1
    fi
    kill -USR1 "$gpid"
    wait "$gpid" || true
  )
  usr1_keeps_finalize() {
    jq -e '(has("error")|not) and .summary.verdict == "APPROVE" and .grok_execution.verdict_phase == "finalize"' "$work/grok-usr1.json" >/dev/null
  }
  tr_check "SIGUSR1 during running finalize does not interrupt it" usr1_keeps_finalize

  rm -f "$state/grok.inspect.started"
  run_collect TRIBUNAL_GROK=on TRIBUNAL_POST_QUORUM_GRACE_SECONDS=1
  collector_grok_recovers() {
    [ "$ec" -eq 0 ] && [ "$dt" -lt 40 ] && [ "$(status_of grok)" = ok ] \
      && jq -e '.grok_execution.verdict_phase == "finalize"' "$collection/providers/grok.json" >/dev/null
  }
  tr_check "collector grace SIGTERM makes Grok finalize and seal ok (verdict_phase=finalize)" collector_grok_recovers
  rm -f "$state/grok.inspect.started"
  run_collect TRIBUNAL_GROK=on TRIBUNAL_GROK_RECOVERY=reject TRIBUNAL_POST_QUORUM_GRACE_SECONDS=1
  collector_grok_rejected() {
    [ "$ec" -eq 0 ] && [ "$(status_of grok)" = failed ] && err_of grok | grep -Fq grok_recovery_rejected
  }
  tr_check "TRIBUNAL_GROK_RECOVERY=reject seals a grace-interrupted Grok as failed" collector_grok_rejected

  # Test 5: per-leg progress lines carry elapsed seconds.
  run_collect TRIBUNAL_POST_QUORUM_GRACE_SECONDS=off
  progress_logged() {
    grep -Eq 'tribunal evidence: codex: ok \([0-9]+s\)' "$work/collect-$n.err" \
      && grep -Eq 'tribunal evidence: claude: ok \([0-9]+s\)' "$work/collect-$n.err"
  }
  tr_check "stderr logs per-leg completion with elapsed seconds" progress_logged

  rm -rf "$work"
}

test_post_quorum_straggler_grace
