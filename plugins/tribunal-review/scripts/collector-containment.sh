#!/usr/bin/env bash
# Reviewer leg containment, process lifecycle, worktree mutation checks, normalization, and cleanup.
# Sourced by scripts/collect-review-evidence.sh.

kill_leg() {
  local pid="$1" group child children
  if [ "${NAMESPACE_PIDS[$pid]:-}" = yes ]; then
    # Leave unshare alive to wait for PID 1: its wait completes only after the
    # kernel has killed and reaped the namespace, including detached sessions.
    children="$(ps -o pid= --ppid "$pid")" || children=""
    if [ -n "$children" ]; then
      for child in $children; do kill -KILL "$child" 2>/dev/null || true; done
      wait "$pid" 2>/dev/null || true
      unset 'NAMESPACE_PIDS[$pid]'
      return 0
    fi
    # The launcher has finished or has not forked yet; --kill-child covers death
    # during startup. No reviewer can run before that parent-death guard is set.
  fi
  # timeout may create nested groups. Kill every group in the wrapper's session;
  # SIGKILL has no handler/grace period and we never wait for orphan descendants.
  kill -KILL "$pid" 2>/dev/null || true
  while read -r group; do
    kill -KILL -- "-$group" 2>/dev/null || true
  done < <(ps -eo sid=,pgid= | awk -v sid="$pid" '$1 == sid && !seen[$2]++ { print $2 }')
  wait "$pid" 2>/dev/null || true
  unset 'NAMESPACE_PIDS[$pid]'
}

probe_containment() {
  local reason help
  CONTAINMENT=session
  if ! command -v unshare >/dev/null 2>&1; then
    reason="unshare is unavailable"
  elif help="$(unshare --help 2>&1)" && [[ "$help" = *--map-current-user* ]]; then
    if reason="$(timeout -k 1 5 unshare --user --map-current-user --pid --fork --kill-child true 2>&1)"; then
      CONTAINMENT=pid-namespace
      return
    fi
    reason="user/PID namespace probe failed: ${reason%%$'\n'*}"
  else
    reason="unshare lacks --map-current-user (util-linux 2.38+ required)"
  fi
  printf 'tribunal evidence: containment degraded: %s\n' "$reason" >&2
}

cleanup() {
  local rc=$? review_worktree pid leftovers=0
  stop_wait_timer
  for pid in ${REVIEW_PIDS[@]+"${REVIEW_PIDS[@]}"}; do kill_leg "$pid"; done
  for pid in $(jobs -pr); do kill -KILL "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; done
  check_git_surface cleanup || rc=1
  if [ "$SURFACE_FAILED" -eq 0 ] && [ -n "$REVIEW_SOURCE" ]; then
    for review_worktree in "${REVIEW_WORKTREES[@]}"; do
      if ! git -C "$REVIEW_SOURCE" worktree remove -f -f "$review_worktree" >/dev/null 2>&1; then
        printf 'tribunal evidence: leftover review worktree: %s\n' "$review_worktree" >&2
        leftovers=1
      fi
    done
  elif [ "$SURFACE_FAILED" -eq 1 ] && [ -n "${REVIEW_WORKTREES[0]:-}" ]; then
    for review_worktree in "${REVIEW_WORKTREES[@]}"; do
      printf 'tribunal evidence: leftover review worktree: %s\n' "$review_worktree" >&2
    done
    leftovers=1
  fi
  [ "$leftovers" -eq 0 ] || printf 'tribunal evidence: after restoring the Git surface, remove leftover worktrees and run git worktree prune\n' >&2
  [ -z "$STAGING" ] || [ ! -e "$STAGING" ] || rm -rf -- "$STAGING"
  [ -z "$FINAL_TMP1" ] || [ ! -e "$FINAL_TMP1" ] || rm -f -- "$FINAL_TMP1"
  [ -z "$FINAL_TMP2" ] || [ ! -e "$FINAL_TMP2" ] || rm -f -- "$FINAL_TMP2"
  [ -z "$SURFACE_SNAPSHOTS" ] || rm -rf -- "$SURFACE_SNAPSHOTS"
  exit "$rc"
}

provider_status() {
  jq -r 'if .status == "disabled" then "disabled" elif has("error") then "failed" else "ok" end' "$1"
}

write_failed_provider() {
  local provider="$1" message="$2" out="$3"
  jq -S -n --arg p "$provider" --arg e "$message" '{provider:$p,error:$e}' > "$out"
}

provider_worktree_mutation_message() {
  local provider="$1" expected_head="$2" name worktree_var worktree actual_head dirty paths message changed_paths
  local -x GIT_DIR GIT_COMMON_DIR="$SURFACE_COMMON" GIT_WORK_TREE
  name="$provider"
  worktree_var="${name}_worktree"; worktree="${!worktree_var}"
  GIT_DIR="${review_gitdirs[$worktree]}"; GIT_WORK_TREE="$worktree"
  actual_head="$(git -C "$worktree" rev-parse --verify 'HEAD^{commit}' 2>/dev/null)" \
    || actual_head=unresolvable
  dirty="$(git -C "$worktree" status --porcelain --untracked-files=all 2>/dev/null)" \
    || dirty="git status failed"
  [ "$actual_head" != "$expected_head" ] || [ -n "$dirty" ] || return 0
  message="provider mutated its review worktree"
  paths="$dirty"
  if [ "$actual_head" != "$expected_head" ]; then
    message="$message: HEAD moved from $expected_head to $actual_head"
    if [ "$actual_head" != unresolvable ]; then
      changed_paths="$(git -C "$worktree" diff --no-ext-diff --no-textconv --name-status "$expected_head" "$actual_head" 2>/dev/null)" \
        || changed_paths="git diff failed"
      paths="$paths"$'\n'"$changed_paths"
    fi
  fi
  paths="$(printf '%s\n' "$paths" | sed '/^$/d' | sed -n '1,20p')"
  [ -z "$paths" ] || message="$message: $paths"
  printf '%s' "$message"
}

fail_mutated_providers() {
  local expected_head="$1" dir="$2" provider artifact message
  # Worktree variables, review_gitdirs and mutation_errors belong to the active collect invocation.
  for provider in $PROVIDERS; do
    artifact="$dir/providers/$provider.json"
    [ "$(provider_status "$artifact")" != disabled ] || continue
    [ -z "${mutation_errors[$provider]:-}" ] || continue
    message="$(provider_worktree_mutation_message "$provider" "$expected_head")"
    [ -n "$message" ] || continue
    mutation_errors[$provider]="$message"
    write_failed_provider "$provider" "$message" "$artifact"
    printf 'tribunal evidence: %s: %s\n' "$provider" "${message//$'\n'/; }" >&2
  done
}

wrapper_exit_message() {
  if [ "$1" = 153 ]; then printf 'provider wrapper exited 153 (file size limit (SIGXFSZ))'
  else printf 'provider wrapper exited %s' "$1"; fi
}

run_wrapper() {
  local name="$1" script="$2" worktree="$3" base_oid="$4" dir="$5" pid
  local -a launch=()
  LEG_CONTAINMENT[$name]="$CONTAINMENT"
  LEG_START_SECONDS[$name]="$SECONDS"
  local active=1 toggle=""
  if [[ "$name" =~ ^[A-Za-z0-9_]+$ ]]; then
    toggle="TRIBUNAL_${name^^}"
    [ "${!toggle:-on}" != off ] || active=0
  fi
  LEG_ACTIVE[$name]="$active"
  unset 'STRAGGLER_REASON[$name]'
  if [ "$CONTAINMENT" = pid-namespace ]; then
    if [ "$name" = grok ] && [ "${TRIBUNAL_GROK_SANDBOX:-${GROK_SANDBOX:-none}}" = read-only ]; then
      # Grok's bwrap addresses /proc with namespace PIDs; without a private proc
      # mount that opt-in sandbox fails. Keep its sandbox and run the leg.
      LEG_CONTAINMENT[$name]=session
      printf 'tribunal evidence: containment degraded: grok: read-only sandbox requires host PID visibility\n' >&2
    else
      launch=(unshare --user --map-current-user --pid --fork --kill-child)
    fi
  fi
  printf '%s\n' "$(now)" > "$dir/$name.started"
  # With monitor mode off, $! is not a group leader: setsid execs without forking.
  (cd "$worktree" && ulimit -f 4194304 && exec setsid "${launch[@]+"${launch[@]}"}" env TRIBUNAL_BASE_REF="$base_oid" bash "$script") \
    > "$dir/$name.raw" 2> "$dir/$name.stderr" &
  pid=$!
  REVIEW_PIDS+=("$pid"); REVIEW_NAMES+=("$name")
  if [ "${LEG_CONTAINMENT[$name]}" = pid-namespace ]; then NAMESPACE_PIDS[$pid]=yes; fi
}

signal_leg_term() {
  local pid="$1" sig="${2:-TERM}" child children
  if [ "${NAMESPACE_PIDS[$pid]:-}" = yes ]; then
    # Never signal unshare: its --kill-child would SIGKILL PID 1 and skip handlers.
    children="$(ps -o pid= --ppid "$pid" 2>/dev/null)" || children=""
    for child in $children; do kill "-$sig" "$child" 2>/dev/null || true; done
  else
    kill "-$sig" "$pid" 2>/dev/null || true
  fi
}

stop_wait_timer() {
  [ -z "$WAIT_TIMER_PID" ] && return 0
  kill -KILL "$WAIT_TIMER_PID" 2>/dev/null || true
  wait "$WAIT_TIMER_PID" 2>/dev/null || true
  WAIT_TIMER_PID=""
}

# Read-only classification of a finished leg: ok | failed | disabled (no git calls).
leg_probe_status() {
  local name="$1" raw="$2" rc="$3" want_base="${4:-}" want_head="${5:-}" grok_recovery="${6:-permit}" probe cls
  if [ "$rc" -ne 0 ]; then
    printf 'failed\n'; return 0
  fi
  cls="$(jq -r -s 'if length != 1 then "failed" elif .[0].status == "disabled" then "disabled" elif (.[0] | has("error")) then "failed" elif (.[0] | has("summary")) then "candidate" else "failed" end' < "$raw" 2>/dev/null || printf 'failed\n')"
  if [ "$cls" != candidate ]; then
    printf '%s\n' "$cls"; return 0
  fi
  if [ -n "$want_head" ]; then
    probe="$STAGING/wrappers/$name.probe.json"
    if jq -S -s --arg p "$name" '.[0] | .provider = $p' < "$raw" > "$probe" 2>/dev/null \
        && validate_provider "$name" "$probe" "$want_base" "$want_head" \
        && grok_recovery_allowed "$grok_recovery" "$probe"; then
      rm -f "$probe"; printf 'ok\n'
    else
      rm -f "$probe"; printf 'failed\n'
    fi
    return 0
  fi
  printf 'ok\n'
}

# wait_wrappers [quorum_needed] [want_base] [want_head] [grok_recovery] [grace_seconds|off]
wait_wrappers() {
  local quorum_needed="${1:-off}" want_base="${2:-}" want_head="${3:-}" grok_recovery="${4:-permit}" grace_seconds="${5:-off}"
  local index pid name rc running reaped remaining="${#REVIEW_PIDS[@]}" elapsed leg_status
  local grace_active=0 ok_count=0 grace_deadline="" grace_signaled=0 active_remaining active_names next_deadline dl fin_budget cand mut_msg
  local jobs_file="$STAGING/.wait-jobs"
  local -A kill_deadlines=() quorum_ok_legs=() quorum_checked_legs=()
  if [ "$quorum_needed" != off ] && [ "$grace_seconds" != off ]; then grace_active=1; fi
  while [ "$remaining" -gt 0 ]; do
    jobs -pr > "$jobs_file"
    IFS= read -r -d "" running < "$jobs_file" || true
    reaped=0
    local -a reaped_names=() reaped_rcs=()
    local r_idx
    for index in "${!REVIEW_PIDS[@]}"; do
      pid="${REVIEW_PIDS[$index]}"; name="${REVIEW_NAMES[$index]}"
      [[ $'\n'"$running"$'\n' != *$'\n'"$pid"$'\n'* ]] || continue
      rc=0
      wait "$pid" || rc=$?
      if [ "${NAMESPACE_PIDS[$pid]:-}" = yes ]; then
        # unshare waited for namespace teardown; never signal a reaped PID.
        unset 'NAMESPACE_PIDS[$pid]'
      else kill_leg "$pid"; fi
      unset 'REVIEW_PIDS[index]' 'REVIEW_NAMES[index]'
      unset "kill_deadlines[$index]"
      remaining=$((remaining - 1))
      reaped=1
      reaped_names+=("$name"); reaped_rcs+=("$rc")
    done
    for r_idx in "${!reaped_names[@]}"; do
      name="${reaped_names[$r_idx]}"; rc="${reaped_rcs[$r_idx]}"
      check_git_surface || die "git surface validation failed; collection rejected"
      printf '%s\n' "$rc" > "$STAGING/wrappers/$name.exit"
      printf '%s\n' "$(now)" > "$STAGING/wrappers/$name.finished"
      elapsed=$((SECONDS - ${LEG_START_SECONDS[$name]:-$SECONDS}))
      leg_status="$(leg_probe_status "$name" "$STAGING/wrappers/$name.raw" "$rc" "$want_base" "$want_head" "$grok_recovery")"
      if [ "$leg_status" != disabled ]; then
        printf 'tribunal evidence: %s: %s (%ds)\n' "$name" "$leg_status" "$elapsed" >&2
      fi
      if [ "$leg_status" = ok ]; then ok_count=$((ok_count + 1)); quorum_ok_legs[$name]=1; fi
    done
    if [ "$grace_active" -eq 1 ]; then
      active_remaining=0; active_names=""
      for index in "${!REVIEW_PIDS[@]}"; do
        name="${REVIEW_NAMES[$index]}"
        [ "${LEG_ACTIVE[$name]:-1}" = 1 ] || continue
        active_remaining=$((active_remaining + 1)); active_names="$active_names $name"
      done
      if [ "$ok_count" -ge "$quorum_needed" ] && [ -z "$grace_deadline" ] && [ "$active_remaining" -gt 0 ] && [ -n "$want_head" ]; then
        check_git_surface || die "git surface validation failed; collection rejected"
        for cand in "${!quorum_ok_legs[@]}"; do
          [ -z "${quorum_checked_legs[$cand]:-}" ] || continue
          quorum_checked_legs[$cand]=1
          mut_msg="$(provider_worktree_mutation_message "$cand" "$want_head")"
          if [ -n "$mut_msg" ]; then
            unset 'quorum_ok_legs[$cand]'
            ok_count=$((ok_count - 1))
          fi
        done
      fi
      if [ "$ok_count" -ge "$quorum_needed" ] && [ -z "$grace_deadline" ] && [ "$active_remaining" -gt 0 ]; then
        grace_deadline=$((SECONDS + grace_seconds))
        if [ "$grace_seconds" -gt 0 ]; then
          if [ "$quorum_needed" -eq 0 ]; then
            printf 'tribunal evidence: quorum already satisfied; starting %ss post-quorum grace for:%s\n' \
              "$grace_seconds" "$active_names" >&2
          else
            printf 'tribunal evidence: quorum reached (%d/%d ok); starting %ss post-quorum grace for:%s\n' \
              "$ok_count" "$quorum_needed" "$grace_seconds" "$active_names" >&2
          fi
        fi
      fi
      if [ -n "$grace_deadline" ] && [ "$grace_signaled" -eq 0 ] && [ "$SECONDS" -ge "$grace_deadline" ] \
          && [ "$active_remaining" -gt 0 ]; then
        grace_signaled=1
        printf 'tribunal evidence: post-quorum grace (%ss) expired; signaling stragglers:%s\n' "$grace_seconds" "$active_names" >&2
        fin_budget="${TRIBUNAL_GROK_FINALIZE_TIMEOUT_SECONDS:-120}"
        case "$fin_budget" in
          ''|*[!0-9]*) fin_budget=120 ;;
          *)
            if [ "${#fin_budget}" -gt 6 ]; then fin_budget=600
            else fin_budget=$((10#$fin_budget))
            fi ;;
        esac
        [ "$fin_budget" -ge 15 ] || fin_budget=15
        [ "$fin_budget" -le 600 ] || fin_budget=600
        fin_budget=$((fin_budget + 25))
        for index in "${!REVIEW_PIDS[@]}"; do
          pid="${REVIEW_PIDS[$index]}"; name="${REVIEW_NAMES[$index]}"
          [ "${LEG_ACTIVE[$name]:-1}" = 1 ] || continue
          STRAGGLER_REASON[$name]="straggler terminated after post-quorum grace (${grace_seconds}s)"
          if [ "$name" = grok ]; then
            signal_leg_term "$pid" USR1
            if [ "$grok_recovery" = permit ]; then
              kill_deadlines[$index]=$((SECONDS + fin_budget))
            else
              kill_deadlines[$index]=$((SECONDS + 3))
            fi
          else
            signal_leg_term "$pid" TERM
            kill_deadlines[$index]=$((SECONDS + 3))
          fi
        done
        reaped=1
      fi
      if [ "$grace_signaled" -eq 1 ]; then
        jobs -pr > "$jobs_file"
        IFS= read -r -d "" running < "$jobs_file" || true
        for index in "${!REVIEW_PIDS[@]}"; do
          [ -n "${kill_deadlines[$index]:-}" ] && [ "$SECONDS" -ge "${kill_deadlines[$index]}" ] || continue
          pid="${REVIEW_PIDS[$index]}"; name="${REVIEW_NAMES[$index]}"
          [[ $'\n'"$running"$'\n' = *$'\n'"$pid"$'\n'* ]] || continue
          kill_leg "$pid"
          unset 'REVIEW_PIDS[index]' 'REVIEW_NAMES[index]'
          unset "kill_deadlines[$index]"
          remaining=$((remaining - 1))
          reaped=1
          check_git_surface || die "git surface validation failed; collection rejected"
          printf '137\n' > "$STAGING/wrappers/$name.exit"
          printf '%s\n' "$(now)" > "$STAGING/wrappers/$name.finished"
          elapsed=$((SECONDS - ${LEG_START_SECONDS[$name]:-$SECONDS}))
          printf 'tribunal evidence: %s: failed (%ds)\n' "$name" "$elapsed" >&2
        done
      fi
    fi
    if [ "$remaining" -gt 0 ] && [ "$reaped" -eq 0 ]; then
      next_deadline=""
      if [ "$grace_signaled" -eq 0 ] && [ -n "$grace_deadline" ] && [ "${active_remaining:-0}" -gt 0 ]; then
        next_deadline="$grace_deadline"
      elif [ "$grace_signaled" -eq 1 ]; then
        for index in "${!REVIEW_PIDS[@]}"; do
          dl="${kill_deadlines[$index]:-}"
          [ -n "$dl" ] || continue
          if [ -z "$next_deadline" ] || [ "$dl" -lt "$next_deadline" ]; then next_deadline="$dl"; fi
        done
      fi
      stop_wait_timer
      if [ -n "$next_deadline" ] && [ "$SECONDS" -ge "$next_deadline" ]; then
        continue
      fi
      # Bound wait -n to 1s so any completion missed after jobs -pr on Bash 5.2 is reaped promptly.
      sleep 1 & WAIT_TIMER_PID=$!
      wait -n || true
      if [ -n "$WAIT_TIMER_PID" ]; then
        jobs -pr > "$jobs_file"
        IFS= read -r -d "" running < "$jobs_file" || true
      fi
      if [ -n "$WAIT_TIMER_PID" ] && [[ $'\n'"$running"$'\n' != *$'\n'"$WAIT_TIMER_PID"$'\n'* ]]; then
        wait "$WAIT_TIMER_PID" 2>/dev/null || true; WAIT_TIMER_PID=""
      fi
    fi
  done
  stop_wait_timer
  rm -f "$jobs_file"
  REVIEW_PIDS=(); REVIEW_NAMES=()
}

grok_recovery_allowed() {
  local policy="$1" file="$2"
  [ "$policy" = permit ] && return 0
  [ "$policy" = reject ] || return 1
  jq -e '
    .provider != "grok" or has("error") or .status == "disabled"
    or .grok_execution.verdict_phase == "inspect"
    or (.grok_execution.verdict_phase == null and .diff_stat.files_changed == 0)
  ' "$file" >/dev/null
}

normalize_single() {
  local provider="$1" raw="$2" rc="$3" out="$4" want_base="${5:-}" want_head="${6:-}" count
  local grok_recovery="${7:-permit}"
  if [ "$rc" -ne 0 ]; then
    if [ -n "${STRAGGLER_REASON[$provider]:-}" ]; then
      write_failed_provider "$provider" "${STRAGGLER_REASON[$provider]}" "$out"; return
    fi
    write_failed_provider "$provider" "$(wrapper_exit_message "$rc")" "$out"
    return
  fi
  count="$(jq -s 'length' "$raw" 2>/dev/null || printf 0)"
  if [ "$count" != 1 ]; then
    if [ -n "${STRAGGLER_REASON[$provider]:-}" ]; then
      write_failed_provider "$provider" "${STRAGGLER_REASON[$provider]}" "$out"; return
    fi
    write_failed_provider "$provider" "provider wrapper emitted malformed JSON" "$out"
    return
  fi
  jq -S -s --arg p "$provider" '.[0] | .provider = $p' "$raw" > "$out.tmp" 2>/dev/null \
    || { rm -f "$out.tmp"; write_failed_provider "$provider" "provider wrapper emitted malformed JSON" "$out"; return; }
  if validate_provider "$provider" "$out.tmp" "$want_base" "$want_head"; then
    if grok_recovery_allowed "$grok_recovery" "$out.tmp"; then
      mv "$out.tmp" "$out"
    else
      rm -f "$out.tmp"
      write_failed_provider "$provider" "grok_recovery_rejected: inspection verdict required by TRIBUNAL_GROK_RECOVERY=reject" "$out"
    fi
  else
    rm -f "$out.tmp"
    write_failed_provider "$provider" "provider wrapper output failed schema validation" "$out"
  fi
}

wrapper_for_provider() {
  case "$1" in
    codex) printf '%s/run-codex-review.sh\n' "$SCRIPT_DIR" ;;
    gemini) printf '%s/run-gemini-review.sh\n' "$SCRIPT_DIR" ;;
    deepseek) printf '%s/run-deepseek-review.sh\n' "$SCRIPT_DIR" ;;
    qwen) printf '%s/run-qwen-review.sh\n' "$SCRIPT_DIR" ;;
    grok) printf '%s/run-grok-review.sh\n' "$SCRIPT_DIR" ;;
    muse) printf '%s/run-muse-review.sh\n' "$SCRIPT_DIR" ;;
    claude) printf '%s/run-claude-review.sh\n' "$SCRIPT_DIR" ;;
    vibe) printf '%s/run-vibe-review.sh\n' "$SCRIPT_DIR" ;;
    *) die "unknown provider: $1" ;;
  esac
}
