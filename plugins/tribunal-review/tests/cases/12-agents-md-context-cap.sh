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
  tr_check "truncation notice is conditional on file access" grep -qF "if you have file access" "$out"
  tr_check "AGENTS.md over cap omits trailing sentinel" bash -c "! grep -qF 'SENTINEL_PAST_4K' '$out'"

  # Exact 16384 B boundary (no notice) vs 16385 B (notice + trailing byte omitted).
  python3 - "$repo/AGENTS.md" <<'PY'
import sys
open(sys.argv[1], "wb").write(b"a" * 16384)
PY
  (
    # shellcheck source=/dev/null
    . "$PLUGIN_ROOT/scripts/lib-prompt.sh"
    unset TRIBUNAL_AGENTS_MAX_BYTES
    tribunal_context_block "$repo" "$out"
  )
  tr_check "exact 16384 B AGENTS.md has no truncation notice" bash -c "! grep -qF '[TRUNCATED:' '$out'"

  python3 - "$repo/AGENTS.md" <<'PY'
import sys
open(sys.argv[1], "wb").write((b"a" * 16384) + b"Z")
PY
  (
    # shellcheck source=/dev/null
    . "$PLUGIN_ROOT/scripts/lib-prompt.sh"
    unset TRIBUNAL_AGENTS_MAX_BYTES
    tribunal_context_block "$repo" "$out"
  )
  tr_check "16385 B AGENTS.md emits truncation notice for 16384 of 16385" grep -qF "[TRUNCATED: showed first 16384 of 16385 bytes" "$out"
  tr_check "16385 B AGENTS.md drops byte 16385" bash -c "! grep -qF 'Z' '$out'"

  # Invalid overrides warn and fall back cleanly to 16384.
  python3 - "$repo/AGENTS.md" <<'PY'
import sys
body = ("x" * 5000) + "\nSENTINEL_PAST_4K\n" + ("y" * 980) + "\n"
open(sys.argv[1], "w", encoding="utf-8").write(body)
PY
  local bad_val bad_err
  bad_err="$tmp/bad.err"
  for bad_val in abc -1 0 16k 010; do
    : > "$bad_err"
    (
      # shellcheck source=/dev/null
      . "$PLUGIN_ROOT/scripts/lib-prompt.sh"
      TRIBUNAL_AGENTS_MAX_BYTES="$bad_val" tribunal_context_block "$repo" "$out" 2>"$bad_err"
    )
    tr_check "invalid TRIBUNAL_AGENTS_MAX_BYTES=$bad_val warns and falls back" \
      bash -c "grep -qF 'invalid TRIBUNAL_AGENTS_MAX_BYTES' '$bad_err' && grep -qF 'SENTINEL_PAST_4K' '$out'"
  done

  # Values above 65536 are clamped to 65536.
  python3 - "$repo/AGENTS.md" <<'PY'
import sys
open(sys.argv[1], "wb").write((b"b" * 65536) + b"CLAMP_TAIL")
PY
  : > "$bad_err"
  (
    # shellcheck source=/dev/null
    . "$PLUGIN_ROOT/scripts/lib-prompt.sh"
    TRIBUNAL_AGENTS_MAX_BYTES=131072 tribunal_context_block "$repo" "$out" 2>"$bad_err"
  )
  tr_check "TRIBUNAL_AGENTS_MAX_BYTES=131072 clamps to 65536" \
    bash -c "grep -qF 'clamping TRIBUNAL_AGENTS_MAX_BYTES=131072 to 65536' '$bad_err' && grep -qF '[TRUNCATED: showed first 65536 of 65546 bytes' '$out' && ! grep -qF 'CLAMP_TAIL' '$out'"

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
