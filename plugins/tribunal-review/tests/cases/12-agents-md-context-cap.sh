#!/bin/bash
# Regression: tribunal_context_block keeps AGENTS.md up to 16384 B and explicitly
# flags truncation when exceeding TRIBUNAL_AGENTS_MAX_BYTES.

test_agents_md_context_cap() {
  local tmp repo out expected_size diff_file prompt_err prompt_out
  tmp="$(mktemp -d)"
  repo="$tmp/repo"
  out="$tmp/ctx.md"
  mkdir -p "$repo"

  python3 - "$repo/AGENTS.md" <<'PY'
import sys
body = ("x" * 5000) + "\nSENTINEL_PAST_4K\n" + ("y" * 980) + "\n"
open(sys.argv[1], "w", encoding="utf-8").write(body)
PY

  (
    # shellcheck source=/dev/null
    . "$PLUGIN_ROOT/scripts/lib-prompt.sh"
    unset TRIBUNAL_AGENTS_MAX_BYTES
    tribunal_context_block "$repo" "$out"
  )
  tr_check "AGENTS.md past 4096 B included under 16384 B default" grep -qF "SENTINEL_PAST_4K" "$out"
  tr_check "AGENTS.md under 16384 B has no truncation notice" bash -c "! grep -qF '[TRUNCATED:' '$out'"

  expected_size="$(wc -c < "$repo/AGENTS.md" | tr -d ' ')"
  (
    # shellcheck source=/dev/null
    . "$PLUGIN_ROOT/scripts/lib-prompt.sh"
    TRIBUNAL_AGENTS_MAX_BYTES=1024 tribunal_context_block "$repo" "$out"
  )
  tr_check "AGENTS.md over cap emits truncation notice" grep -qF "[TRUNCATED: showed first 1024 of ${expected_size} bytes" "$out"

  diff_file="$tmp/diff.patch"
  prompt_err="$tmp/prompt.err"
  : > "$diff_file"
  prompt_out="$(
    # shellcheck source=/dev/null
    . "$PLUGIN_ROOT/scripts/lib-prompt.sh"
    tribunal_review_prompt "codex" "$diff_file" "$out" "repo-walking" 2>"$prompt_err"
  )"
  tr_check "tribunal_review_prompt emits no stderr" test ! -s "$prompt_err"
  tr_check "tribunal_review_prompt keeps guard tamper rule" bash -c 'grep -qF "Scrutinize any diff touching AGENTS.md" <<<"$1"' _ "$prompt_out"

  rm -rf "$tmp"
}

test_agents_md_context_cap
