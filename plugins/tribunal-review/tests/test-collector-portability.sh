#!/usr/bin/env bash
# Offline source-checkout/root-drift regression tests; gh and reviewers are fixtures.
set -euo pipefail
PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
work="$(mktemp -d)"
trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
plugin="$work/source-checkout"; other="$work/other-install"; repo="$work/repo"
mkdir -p "$plugin/scripts" "$plugin/schemas" "$plugin/.claude-plugin" "$work/bin" "$repo"
for script in collect-review-evidence.sh collector-git-surface.sh collector-containment.sh collector-validate.sh collector-proof.sh lib.sh lib-provider.sh lib-panel.sh lib-policy-gates.sh lib-prompt.sh lib-output.sh lib-vibe-price.sh review-panel.tsv check-runner-bundle.sh generate-runner-bundle.sh dsh-review.patch.yml; do
  cp "$PLUGIN_ROOT/scripts/$script" "$plugin/scripts/"
done
cp "$PLUGIN_ROOT/schemas/review-output.json" "$plugin/schemas/"
cp "$PLUGIN_ROOT/.claude-plugin/plugin.json" "$plugin/.claude-plugin/"
for provider in codex claude; do
  cat > "$plugin/scripts/run-$provider-review.sh" <<EOF
#!/usr/bin/env bash
base="\$(git rev-parse --verify "\${TRIBUNAL_BASE_REF}^{commit}")"
head="\$(git rev-parse --verify 'HEAD^{commit}')"
jq -nc --arg p "$provider" --arg base "\$base" --arg head "\$head" --arg ref "\$TRIBUNAL_BASE_REF" \\
  '{provider:\$p,model:"fixture",files_examined:["app.txt"],findings:[],
    summary:{total_findings:0,critical:0,high:0,medium:0,low:0,quality_score:10,verdict:"APPROVE"},
    diff_stat:{files_changed:1,insertions:1,deletions:0,base:\$ref,base_oid:\$base,head_oid:\$head,truncated:false}}'
EOF
done
for provider in gemini deepseek qwen grok muse vibe; do
  printf '#!/usr/bin/env bash\nprintf '\''%%s\\n'\'' '\''{"provider":"%s","status":"disabled","note":"fixture disabled"}'\''\n' "$provider" \
    > "$plugin/scripts/run-$provider-review.sh"
done
chmod +x "$plugin/scripts/"*.sh
bash "$plugin/scripts/generate-runner-bundle.sh" >/dev/null
cp -a "$plugin" "$other"
git -C "$repo" init -q -b main
git -C "$repo" config user.email test@example.com
git -C "$repo" config user.name "Test User"
printf 'one\n' > "$repo/app.txt"
git -C "$repo" add app.txt
git -C "$repo" commit -q -m base
printf 'two\n' >> "$repo/app.txt"
git -C "$repo" commit -q -am change
git -C "$repo" remote add origin https://github.com/example/fixture.git
export FIXTURE_BASE="$(git -C "$repo" rev-parse HEAD~1)" FIXTURE_HEAD="$(git -C "$repo" rev-parse HEAD)"
cat > "$work/bin/gh" <<'EOF'
#!/usr/bin/env bash
if [ "$1 $2" = 'repo view' ]; then
  printf '%s\n' '{"nameWithOwner":"example/fixture","url":"https://github.com/example/fixture"}'
elif [ "$1 $2" = 'pr view' ]; then
  jq -nc --arg base "$FIXTURE_BASE" --arg head "$FIXTURE_HEAD" \
    '{number:7,url:"https://github.com/example/fixture/pull/7",state:"OPEN",baseRefName:"main",
      baseRefOid:$base,headRefName:"feature",headRefOid:$head,body:"Bound PR body"}'
else
  printf 'unexpected gh invocation: %s\n' "$*" >&2; exit 2
fi
EOF
printf '#!/usr/bin/env bash\nexit 0\n' > "$work/bin/codex"
printf '#!/usr/bin/env bash\nexit 0\n' > "$work/bin/claude"
chmod +x "$work/bin/gh" "$work/bin/codex" "$work/bin/claude"
export PATH="$work/bin:$PATH" TRIBUNAL_PLUGIN_ROOT="$plugin" TRIBUNAL_MIN_OK_LEGS=2
export TRIBUNAL_CODEX=on TRIBUNAL_CLAUDE=on TRIBUNAL_BACKUP_LEGS=off TRIBUNAL_LEG_ENV='FIXTURE_*'
jq -nc '{tribunal_verdict:{decision:"APPROVE",confidence:0.95,rationale:"Fixture review passed."},
  findings:[],scope_findings:[],conflicts_resolved:[],summary:"No blocking findings.",
  provider_assessment:(["codex","gemini","deepseek","qwen","grok","muse","claude","vibe"] |
    map({key:.,value:{findings_accepted:0,findings_rejected:0,false_positives:[],status:(if (.=="codex" or .=="claude") then "ok" else "disabled" end)}}) | from_entries)}' \
  > "$work/arbitration.json"
bash "$plugin/scripts/collect-review-evidence.sh" collect --repo-root "$repo" --pr 7 \
  --output "$work/collection" > "$work/collect.json"
manifest_sha="$(jq -r .manifest_sha256 "$work/collect.json")"
PASS=0; FAIL=0
check() {
  local label="$1"; shift
  if "$@"; then printf 'PASS %s\n' "$label"; PASS=$((PASS+1))
  else printf 'FAIL %s\n' "$label"; FAIL=$((FAIL+1)); fi
}
finalize() {
  bash "$1/scripts/collect-review-evidence.sh" finalize --collection "$work/collection" \
    --expected-manifest-sha256 "$manifest_sha" --arbitration "$work/arbitration.json" \
    > "$work/finalize.json" 2> "$work/finalize.err"
}
same_source() {
  finalize "$plugin" && jq -e '.schema=="tribunal-proof/v1"' "$work/collection/proof.json" >/dev/null
}
check 'same source checkout collects and finalizes with TRIBUNAL_PLUGIN_ROOT' same_source
cross_root() {
  ! finalize "$other" && grep -q 'collection runner path differs' "$work/finalize.err" \
    && grep -Fq "collection root=$plugin" "$work/finalize.err" \
    && grep -Fq "invoked root=$other" "$work/finalize.err"
}
check 'cross-install finalize names collection and invoked roots despite root env' cross_root
cp "$plugin/integrity/runner-bundle.json" "$work/bundle.saved"
printf '\n' >> "$plugin/integrity/runner-bundle.json"
bundle_drift() {
  ! finalize "$plugin" && grep -Fq "runner bundle changed since collect at $plugin" "$work/finalize.err"
}
check 'same-root bundle drift names changed bundle root and refuses finalize' bundle_drift
cp "$work/bundle.saved" "$plugin/integrity/runner-bundle.json"

mkdir "$work/no-git"
printf '#!/usr/bin/env bash\ntouch "$TMPDIR/git.called"\nexit 99\n' > "$work/no-git/git"
chmod +x "$work/no-git/git"

verify_mixed_loss() {
  local root="$work/verify-linked" dir="$work/verify-collection" tmp="$work/tmp\\verify" sha identity
  mkdir "$tmp" && cp -R "$repo" "$work/verify-repo" || return 1
  git -C "$work/verify-repo" worktree add --detach -q "$root" || return 1
  identity="$(stat -c '%d:%i:%a' "$root/.git")" || return 1
  bash "$plugin/scripts/collect-review-evidence.sh" collect --repo-root "$root" --pr 7 \
    --output "$dir" > "$work/linked.json" 2> "$tmp/err" || return 1
  sha="$(jq -r .manifest_sha256 "$work/linked.json")" || return 1
  local -a verify=(bash "$plugin/scripts/collect-review-evidence.sh" verify-collection
    --collection "$dir" --expected-manifest-sha256 "$sha")
  git -C "$root" config branch.fixture.remote origin || return 1
  TMPDIR="$tmp" "${verify[@]}" > "$tmp/out" 2> "$tmp/err" \
    && [ "$(git -C "$root" config branch.fixture.remote)" = origin ] || { cat "$tmp/err" >&2; return 1; }
  mv "$dir/git-surface/config" "$tmp/config" || return 1
  ! PATH="$work/no-git:$PATH" TMPDIR="$tmp" "${verify[@]}" > "$tmp/out" 2> "$tmp/err" \
    && [ ! -e "$tmp/git.called" ] && grep -Fq "snapshot missing, unreadable or corrupt: $dir/git-surface/config" "$tmp/err" \
    && grep -Fq "shared git config also changed or unreadable: $work/verify-repo/.git/config (not restored, inspect before using Git)" "$tmp/err" \
    && [ "$(git -C "$root" config branch.fixture.remote)" = origin ] || { cat "$tmp/err" >&2; return 1; }
  mv "$tmp/config" "$dir/git-surface/config" || return 1
  rm -- "$dir/git-surface/commondir" && printf 'bad\n' > "$root/.git" || return 1
  ! TMPDIR="$tmp" "${verify[@]}" > "$tmp/out" 2> "$tmp/err" \
    && grep -Eq 'snapshot missing.*/commondir$' "$tmp/err" && grep -Fq "git surface changed: $root/.git" "$tmp/err" \
    && grep -Eq 'shared git config also changed or unreadable.*not restored.*inspect before using Git' "$tmp/err" \
    && cmp "$dir/git-surface/root.git" "$root/.git" && [ "$(stat -c '%d:%i:%a' "$root/.git")" = "$identity" ] \
    && [ "$(git -C "$root" config branch.fixture.remote)" = origin ] || return 1
  git -C "$root" config fixture.changed true || return 1
  ! TMPDIR="$tmp" "${verify[@]}" > "$tmp/out" 2> "$tmp/err" \
    && grep -Eq 'snapshot missing.*/commondir$' "$tmp/err" && grep -Fxq 'fixture.changed' "$tmp/err" \
    && cmp "$dir/git-surface/config" "$work/verify-repo/.git/config"
}
check 'verification accepts branch drift in a backslash TMPDIR and repairs gitfile and config despite commondir snapshot loss' verify_mixed_loss

# Reuse the retained collection with its commondir snapshot still missing.
reject_retained_loss() {
  local tmp="$work/tmp-replacement"
  ! PATH="$work/no-git:$PATH" TMPDIR="$tmp" bash "$plugin/scripts/collect-review-evidence.sh" verify-collection \
    --collection "$work/verify-collection" --expected-manifest-sha256 "$(jq -r .manifest_sha256 "$work/linked.json")" \
    > "$tmp/out" 2> "$tmp/err" && [ ! -e "$tmp/git.called" ] \
    && grep -Fxq "tribunal evidence: git surface snapshot missing, unreadable or corrupt: $work/verify-collection/git-surface$1" "$tmp/err" \
    && [ "$(grep -c 'only if the worktree needs repair' "$tmp/err")" -eq 1 ]
}
verify_replacements() {
  local root="$work/verify-linked" tmp="$work/tmp-replacement" surface="$work/verify-collection/git-surface"
  mkdir "$tmp" && mv "$root" "$tmp/original" || return 1
  cp -R "$repo" "$root" && git -C "$root" checkout -q --detach "$FIXTURE_BASE" || return 1
  reject_retained_loss /commondir && [ -d "$root/.git" ] \
    && [ "$(git -C "$root" rev-parse HEAD)" = "$FIXTURE_BASE" ] || return 1
  mv "$root" "$tmp/standalone" && git -C "$repo" worktree add -q --detach "$root" "$FIXTURE_BASE" || return 1
  cp "$root/.git" "$tmp/linked.git" || return 1
  reject_retained_loss /commondir && cmp "$tmp/linked.git" "$root/.git" || return 1
  # A replacement pointer can also be written over the original inode.
  cat "$tmp/linked.git" > "$tmp/original/.git" && mv "$tmp/original/.git" "$root/.git" || return 1
  reject_retained_loss /commondir && cmp "$tmp/linked.git" "$root/.git" \
    && [ "$(git -C "$root" rev-parse HEAD)" = "$FIXTURE_BASE" ] || return 1
  mv "$surface" "$tmp/saved" && printf 'damaged\n' > "$root/.git" || return 1
  reject_retained_loss '' && [ "$(cat "$root/.git")" = damaged ] || return 1
  ln -s "$tmp/saved" "$surface" && reject_retained_loss '' && [ "$(cat "$root/.git")" = damaged ]
}
check 'incomplete retained snapshots preserve replacement checkouts and missing or symbolic folders give repairs without Git' verify_replacements

# A fixture leg can remove the collector's private snapshots while other legs run.
cat > "$plugin/scripts/run-codex-review.sh" <<'EOF'
set -eu
snapshots=("${TMPDIR:?}"/tmp.*/root.git)
[[ ${#snapshots[@]} == 1 && -f "${snapshots[0]}" ]]
dir="${snapshots[0]%/*}"
case "$FIXTURE_LOSS" in
  folder) rm -rf -- "$dir" ;;
  commondir) rm -- "$dir/commondir" ;;
  corrupt) tr . x < "$FIXTURE_ADMIN/commondir" > "$dir/commondir" ;;
  late) printf '%s\n' "$dir/root.git" > "$TMPDIR/snapshot"; printf 'bad\n' > "$FIXTURE_ROOT/.git" ;;
  live|mixed)
    if [ "$FIXTURE_LOSS" = mixed ]; then rm -- "$dir/config"; fi
    printf 'bad\n' > "$FIXTURE_ROOT/.git"
    printf 'bad\n' > "$FIXTURE_ADMIN/commondir" ;;
esac
touch "$TMPDIR/exercised"
EOF
bash "$plugin/scripts/generate-runner-bundle.sh" >/dev/null
# Delete the source after the decision to restore, just before the in-place write.
cat > "$work/bin/chmod" <<'EOF'
#!/usr/bin/env bash
if [[ ${FIXTURE_LOSS:-} == late && $1 == u+w && $3 == "$FIXTURE_ROOT/.git" ]]; then
  rm -- "$(cat "$TMPDIR/snapshot")" && touch "$TMPDIR/unlinked"
fi
EOF
printf 'exec %q "$@"\n' "$(command -v chmod)" >> "$work/bin/chmod"
chmod +x "$work/bin/chmod"
snapshot_case() {
  local scenario="$1" tmp="$work/tmp-$1" root="$work/linked-$1" admin identity rc=0
  mkdir "$tmp" || return 1
  cp -R "$repo" "$tmp/repo" || return 1
  git -C "$tmp/repo" worktree add --detach -q "$root" || return 1
  admin="$(git -C "$root" rev-parse --absolute-git-dir)" || return 1
  identity="$(stat -c '%d:%i:%a' "$root/.git")" || return 1
  cp "$root/.git" "$tmp/gitfile.before" && cp "$admin/commondir" "$tmp/commondir.before" || return 1
  TMPDIR="$tmp" FIXTURE_LOSS="$scenario" FIXTURE_ROOT="$root" FIXTURE_ADMIN="$admin" \
    bash "$plugin/scripts/collect-review-evidence.sh" collect --repo-root "$root" --pr 7 \
      --output "$tmp/collection" > "$tmp/out" 2> "$tmp/err" || rc=$?
  [ "$rc" -eq 1 ] && [ -f "$tmp/exercised" ] && [ ! -e "$tmp/collection" ] \
    && cmp "$tmp/gitfile.before" "$root/.git" && cmp "$tmp/commondir.before" "$admin/commondir" \
    && [ "$(stat -c '%d:%i:%a' "$root/.git")" = "$identity" ] \
    && [ "$(git -C "$root" rev-parse HEAD)" = "$FIXTURE_HEAD" ] || { cat "$tmp/err" >&2; return 1; }
  if [ "$scenario" = live ] || [ "$scenario" = late ] || [ "$scenario" = mixed ]; then
    [ "$scenario" != late ] || [ -e "$tmp/unlinked" ] || return 1
    [ "$scenario" != mixed ] || grep -Eq 'snapshot missing.*/config$' "$tmp/err" || return 1
    grep -Fq "git surface changed: $root/.git" "$tmp/err"
  else
    [ "$scenario" != folder ] || [ "$(grep -c 'snapshot missing' "$tmp/err")" -eq 3 ] || return 1
    grep -Fq 'snapshot missing' "$tmp/err" && ! grep -Fq 'git surface changed' "$tmp/err" \
      && [ "$(grep -c 'only if the worktree needs repair' "$tmp/err")" -eq 1 ] \
      && grep -F "gitdir: $admin" "$tmp/err" | grep -Fq "> $(printf %q "$root/.git")" \
      && grep -Fq "../.. > $(printf %q "$admin/commondir")" "$tmp/err"
  fi
}
check 'lost snapshot folder leaves linked worktree intact and prints repairs' snapshot_case folder
check 'lost commondir snapshot preserves the pinned file' snapshot_case commondir
check 'same-size corrupt snapshot cannot replace commondir' snapshot_case corrupt
check 'valid snapshots restore live changes in place' snapshot_case live
check 'missing config snapshot still restores live gitfile and commondir changes' snapshot_case mixed
check 'unlink after validation cannot truncate the gitfile' snapshot_case late

cleanup_after_loss() {
  local tmp="$work/tmp-cleanup" root="$work/linked-cleanup" admin rc=0
  mkdir "$tmp" && git -C "$repo" worktree add -q --detach "$root" || return 1
  admin="$(git -C "$root" rev-parse --absolute-git-dir)" || return 1
  cp "$root/.git" "$tmp/gitfile.before" && cp "$admin/commondir" "$tmp/commondir.before" || return 1
  sed '/^require_tools$/,$d' "$plugin/scripts/collect-review-evidence.sh" > "$plugin/scripts/collector-functions.sh" || return 1
  TMPDIR="$tmp" bash -c '
    . "$1/scripts/collector-functions.sh"
    SURFACE_ROOT="$2"
    pin_git_surface
    PATH="$3:$PATH"
    rm "$CONFIG_SNAPSHOT"
    ! check_git_surface && [ "$SURFACE_FAILED" -eq 1 ] || exit 2
    printf "gitdir: ../missing-admin\n" > "$SURFACE_ROOT/.git"
    ! check_git_surface cleanup && cmp "$TMPDIR/gitfile.before" "$SURFACE_ROOT/.git" || exit 2
    printf "late change\n" > "$SURFACE_ROOT/.git"
    printf "late change\n" > "$SURFACE_GITDIR/commondir"
  ' _ "$plugin" "$root" "$work/no-git" 2> "$tmp/err" || rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$tmp/git.called" ] && [ "$(grep -c 'snapshot missing' "$tmp/err")" -eq 1 ] \
    && [ "$(grep -c 'only if the worktree needs repair' "$tmp/err")" -eq 1 ] \
    && cmp "$tmp/gitfile.before" "$root/.git" && cmp "$tmp/commondir.before" "$admin/commondir"
}
check 'cleanup repairs late resolution changes after snapshot loss without Git or repeated diagnostics' cleanup_after_loss

cleanup_replacement() {
  local tmp="$work/tmp-reuse" root="$work/linked-reuse" admin rc=0
  mkdir "$tmp" && git -C "$repo" worktree add -q --detach "$root" \
    && git -C "$repo" worktree add -q --detach "$tmp/next" "$FIXTURE_BASE" || return 1
  admin="$(git -C "$tmp/next" rev-parse --absolute-git-dir)" || return 1
  cp "$tmp/next/.git" "$tmp/next.git" && printf 'gitdir: ../%s\n' "${admin#"$work"/}" > "$tmp/relative.git" || return 1
  TMPDIR="$tmp" bash -c '
    . "$1/scripts/collector-functions.sh"
    SURFACE_ROOT="$2"
    pin_git_surface
    PATH="$3:$PATH"
    rm "$CONFIG_SNAPSHOT"
    ! check_git_surface && [ "$SURFACE_FAILED" -eq 1 ] || exit 2
    mv "$SURFACE_ROOT" "$TMPDIR/original"
    mv "$TMPDIR/next" "$SURFACE_ROOT"
    ! check_git_surface cleanup && cmp "$TMPDIR/next.git" "$SURFACE_ROOT/.git" || exit 2
    cat "$TMPDIR/relative.git" > "$TMPDIR/original/.git"
    mv "$TMPDIR/original/.git" "$SURFACE_ROOT/.git"
  ' _ "$plugin" "$root" "$work/no-git" 2> "$tmp/err" || rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$tmp/git.called" ] && [ "$(grep -Fc "skipped gitfile restore: $root/.git" "$tmp/err")" -eq 2 ] \
    && cmp "$tmp/relative.git" "$root/.git" && [ "$(git -C "$root" rev-parse HEAD)" = "$FIXTURE_BASE" ]
}
check 'cleanup preserves replacement worktrees with a new gitfile or a relative pointer on the original inode' cleanup_replacement

cleanup_missing_gitfile() {
  local tmp="$work/tmp-missing" root="$work/linked-missing" admin rc=0
  mkdir "$tmp" && git -C "$repo" worktree add -q --detach "$root" || return 1
  admin="$(git -C "$root" rev-parse --absolute-git-dir)" || return 1
  cp "$admin/commondir" "$tmp/commondir.before" || return 1
  TMPDIR="$tmp" bash -c '
    . "$1/scripts/collector-functions.sh"
    SURFACE_ROOT="$2"
    pin_git_surface
    PATH="$3:$PATH"
    rm "$CONFIG_SNAPSHOT"
    ! check_git_surface && [ "$SURFACE_FAILED" -eq 1 ] || exit 2
    mv "$SURFACE_ROOT/.git" "$TMPDIR/gitfile.aside"
    printf "changed\n" > "$SURFACE_GITDIR/commondir"
    ! check_git_surface cleanup || exit 2
    exit 1
  ' _ "$plugin" "$root" "$work/no-git" 2> "$tmp/err" || rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$tmp/git.called" ] && grep -Fq "skipped gitfile restore: $root/.git" "$tmp/err" \
    && grep -Fq 'verify checkout ownership' "$tmp/err" && [ ! -e "$root/.git" ] \
    && cmp "$tmp/commondir.before" "$admin/commondir"
}
check 'cleanup restores commondir when it skips a missing gitfile' cleanup_missing_gitfile

restore_obstructions() {
  local tmp="$work/tmp-obstructions" root="$work/linked-obstructions" admin path rc=0
  local -a moved
  mkdir "$tmp" && cp -R "$repo" "$tmp/repo" && git -C "$tmp/repo" worktree add -q --detach "$root" || return 1
  admin="$(git -C "$root" rev-parse --absolute-git-dir)" || return 1
  TMPDIR="$tmp" bash -c '
    . "$1/scripts/collector-functions.sh"
    SURFACE_ROOT="$2"
    pin_git_surface
    PATH="$3:$PATH"
    for path in "$CONFIG_FILE" "$SURFACE_GITDIR/commondir"; do
      mv "$path" "$TMPDIR/${path##*/}.before"
      mkdir "$path"
      printf "keep\n" > "$path/marker"
      if [ "$path" = "$SURFACE_GITDIR/commondir" ]; then
        mv "$SURFACE_ROOT/.git" "$TMPDIR/root.git"
        mkdir "$SURFACE_ROOT/.git"
        touch "$SURFACE_ROOT/.git/marker"
      fi
      ! check_git_surface && cmp "$TMPDIR/${path##*/}.before" "$path" || exit 2
    done
  ' _ "$plugin" "$root" "$work/no-git" 2> "$tmp/err" || rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$tmp/git.called" ] && [ -f "$root/.git/marker" ] || return 1
  for path in "$tmp/repo/.git/config" "$admin/commondir"; do
    moved=("$path".tribunal-aside.*)
    [ "${#moved[@]}" -eq 1 ] && [ "$(cat "${moved[0]}/marker")" = keep ] \
      && grep -Fq "${moved[0]}" "$tmp/err" && cmp "$tmp/${path##*/}.before" "$path" || return 1
  done
}
check 'config and commondir repairs preserve and report obstructions without moving a .git directory' restore_obstructions

failed_config_restore() {
  local tmp="$work/tmp-config-failure" rc=0
  mkdir "$tmp" && cp -R "$repo" "$tmp/repo" || return 1
  TMPDIR="$tmp" bash -c '
    . "$1/scripts/collector-functions.sh"
    SURFACE_ROOT="$TMPDIR/repo"
    pin_git_surface
    mv "$CONFIG_FILE" "$TMPDIR/config.before"
    mv() { return 1; }
    ! check_git_surface || exit 2
    unset -f mv
    [ "$SURFACE_FAILED" -eq 1 ]
  ' _ "$plugin" 2> "$tmp/err" || rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$tmp/repo/.git/config" ] && grep -Fq 'cannot restore shared git config' "$tmp/err"
}
check 'failed config installation stays failed through cleanup' failed_config_restore

cleanup_after_live_failure() {
  local tmp="$work/tmp-cleanup" root="$work/linked-cleanup" admin rc=0
  admin="$(git -C "$root" rev-parse --absolute-git-dir)" || return 1
  TMPDIR="$tmp" bash -c '
    . "$1/scripts/collector-functions.sh"
    SURFACE_ROOT="$2"
    pin_git_surface
    PATH="$3:$PATH"
    printf "bad\n" > "$SURFACE_ROOT/.git"
    ! check_git_surface && [ "$SURFACE_FAILED" -eq 1 ] && [ -z "$SURFACE_LOSSES" ] || exit 2
    mv "$SURFACE_SNAPSHOTS/commondir" "$TMPDIR/saved"
    printf "late change\n" > "$SURFACE_GITDIR/commondir"
    ! check_git_surface cleanup || exit 2
    mv "$TMPDIR/saved" "$SURFACE_SNAPSHOTS/commondir"
  ' _ "$plugin" "$root" "$work/no-git" 2> "$tmp/err" || rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$tmp/git.called" ] && [ "$(grep -c 'snapshot missing.*/commondir$' "$tmp/err")" -eq 1 ] \
    && [ "$(grep -c 'only if the worktree needs repair' "$tmp/err")" -eq 1 ] \
    && cmp "$tmp/gitfile.before" "$root/.git" && [ "$(cat "$admin/commondir")" = 'late change' ]
}
check 'cleanup prints repairs after a live failure and skips a previously lost snapshot' cleanup_after_live_failure

repair_instructions() (
  . "$plugin/scripts/collector-git-surface.sh"
  SURFACE_ROOT="$work/repair" SURFACE_COMMON="$work/common dir" SURFACE_SNAPSHOTS="$work/missing"
  SURFACE_GITDIR="$SURFACE_COMMON/worktrees/nested/child"
  SURFACE_KIND=file SURFACE_FAILED=0 SURFACE_COMMONDIR_SHA=present
  mkdir -p "$SURFACE_ROOT" "$SURFACE_GITDIR" && printf 'untouched\n' > "$work/target" \
    && ln -s "$work/target" "$SURFACE_ROOT/.git" && ln "$work/target" "$SURFACE_GITDIR/commondir" || return 1
  ! snapshot_failure config 2> "$work/repairs" \
    && grep -F 'only if the worktree needs repair' "$work/repairs" | grep -Fq "$SURFACE_ROOT" && tail -n 2 "$work/repairs" | bash -e \
    && [ "$(cat "$work/target")" = untouched ] && [ ! -L "$SURFACE_ROOT/.git" ] \
    && [ "$(cat "$SURFACE_ROOT/.git")" = "gitdir: $SURFACE_GITDIR" ] \
    && [ "$(cat "$SURFACE_GITDIR/commondir")" = "$SURFACE_COMMON" ]
)
check 'repair commands replace links without touching their target and use the absolute common path for nested worktrees' repair_instructions

printf '\n# fixture drift\n' >> "$plugin/scripts/lib.sh"
stale_collect() {
  ! bash "$plugin/scripts/collect-review-evidence.sh" collect --repo-root "$repo" --pr 7 \
      --output "$work/stale" > "$work/stale.json" 2> "$work/stale.err" \
    && grep -q 'installed tribunal runner bundle failed integrity validation' "$work/stale.err"
}
check 'stale runner bundle is rejected during collection' stale_collect
printf 'Collector portability: %s PASS / %s FAIL\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
