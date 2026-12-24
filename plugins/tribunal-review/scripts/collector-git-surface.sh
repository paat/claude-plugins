#!/usr/bin/env bash
# Hardened git wrapper and git-surface pinning, snapshotting, validation, and restoration.
# Sourced by scripts/collect-review-evidence.sh before lib.sh and untrusted repo operations.

# Also covers library helpers and traps; never exported to reviewer shells.
git() {
  check_git_surface || die "git surface validation failed"
  local target="$PWD" i
  local -a args=("$@")
  for ((i=0; i<${#args[@]}; i+=2)); do
    case "${args[$i]}" in
      -C) target="${args[$((i+1))]}" ;;
      -c) ;;
      *) break ;;
    esac
  done
  if [ "$SURFACE_PINNED" -eq 1 ] && [ "$target" = "$SURFACE_ROOT" ]; then
    local -x GIT_DIR="$SURFACE_GITDIR" GIT_COMMON_DIR="$SURFACE_COMMON" GIT_WORK_TREE="$SURFACE_ROOT"
  fi
  hardened_git "$@"
}

hardened_git() {
  local arg upload_pack=""
  local -a options=() invocation protections upload_invocation
  # Ignore external config and worktree attributes, including '=' driver names.
  invocation=(env GIT_NO_LAZY_FETCH=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    GIT_CONFIG_COUNT="$SAFE_DIRECTORY_COUNT" "${SAFE_DIRECTORY_ENV[@]+"${SAFE_DIRECTORY_ENV[@]}"}"
    git --attr-source=4b825dc642cb6eb9a060e54bf8d69288fbee4904)
  protections=(-c core.attributesFile=/dev/null -c core.fsmonitor=false -c core.hooksPath=/dev/null)
  while [ "${1:-}" = -c ] || [ "${1:-}" = -C ]; do
    options+=("$1" "$2"); shift 2
  done
  if [ "${1:-}" = clone ]; then
    shift
    # Local clone drops command-scope config in its upload-pack child.
    # Reapply the same pinned environment there, quoted for Git's POSIX shell.
    upload_invocation=(env)
    if [ -n "${GIT_DIR:-}" ]; then
      upload_invocation+=("GIT_DIR=$GIT_DIR" "GIT_COMMON_DIR=$GIT_COMMON_DIR")
    fi
    for arg in "${upload_invocation[@]}" "${invocation[@]}" "${protections[@]}" upload-pack; do
      upload_pack+="'${arg//\'/\'\\\'\'}' "
    done
    set -- clone "--upload-pack=$upload_pack" "$@"
    # The clone destination must not inherit the source repository's pins.
    invocation=(env -u GIT_DIR -u GIT_COMMON_DIR -u GIT_WORK_TREE "${invocation[@]}")
  fi
  "${invocation[@]}" "${options[@]+"${options[@]}"}" "${protections[@]}" "$@"
}

reject_uncontained_config() {
  local enabled rc entries
  entries="$(config_entries "$CONFIG_SNAPSHOT" "$SURFACE_CONFIG_SHA")" || die "cannot parse common repository config"
  printf '%s' "$entries" | jq -e 'keys | all(.[]; test("^(include|includeif)\\.") | not)' >/dev/null \
    || die "sealed collection does not support repository config include/includeIf directives; use a clone without them"
  enabled="$(git -C "$1" config --type=bool --get extensions.worktreeConfig)" || {
    rc=$?
    [ "$rc" -eq 1 ] || die "cannot read extensions.worktreeConfig"
  }
  [ "$enabled" != true ] || die "sealed collection does not support extensions.worktreeConfig (per-worktree config cannot be contained); disable it or run tribunal from a clone without it"
}

load_safe_directories() {
  local scope values value rc
  if [ "$SURFACE_PINNED" -eq 1 ]; then
    local -x GIT_DIR="$SURFACE_GITDIR" GIT_COMMON_DIR="$SURFACE_COMMON"
  fi
  # Read only the operator's protected scopes, before any reviewer can change them.
  for scope in system global; do
    values="$(command git -C "$SURFACE_ROOT" config --"$scope" --includes --null --get-all safe.directory \
      | jq -Rs 'split("\u0000")[:-1]')" || {
      rc=$?
      [ "$rc" -eq 1 ] || die "cannot read protected safe.directory ($scope)"
    }
    while IFS= read -r -d '' value; do
      SAFE_DIRECTORY_ENV+=("GIT_CONFIG_KEY_$SAFE_DIRECTORY_COUNT=safe.directory"
        "GIT_CONFIG_VALUE_$SAFE_DIRECTORY_COUNT=$value")
      SAFE_DIRECTORY_COUNT=$((SAFE_DIRECTORY_COUNT + 1))
    done < <(printf '%s' "$values" | jq -j '.[] | ., "\u0000"')
  done
}

read_surface_file() {
  # Bound even the open: a live sibling can replace a checked path with a FIFO.
  timeout -k 1 2 bash -c '
    [ -f "$1" ] && [ ! -L "$1" ] || exit 1
    exec 3< "$1" || exit 1
    [ -f /proc/self/fd/3 ] || exit 1
    cat <&3
  ' _ "$1"
}

config_entries() {
  local copy rc=0
  copy="$(mktemp)" || return 1
  if read_surface_file "$1" > "$copy" \
    && { [ -z "${2:-}" ] || [ "$(sha_file "$copy")" = "$2" ]; }; then
    # Parse only the private copy; bypass the recursive surface guard.
    GIT_DIR="$SURFACE_GITDIR" GIT_COMMON_DIR="$SURFACE_COMMON" hardened_git config --file "$copy" --list --no-includes --null 2>/dev/null \
      | jq -Rs 'split("\u0000")[:-1] | group_by(split("\n")[0])
        | map({key:(.[0] | split("\n")[0]), value:.}) | from_entries' || rc=$?
  else rc=1; fi
  rm -f -- "$copy"
  return "$rc"
}

changed_config_keys() {
  local before after
  before="$(config_entries "$CONFIG_SNAPSHOT" "$SURFACE_CONFIG_SHA")" || return 1
  after="$(config_entries "$1")" || return 1
  printf '%s\n%s\n' "$before" "$after" | jq -s '
    .[0] as $before | .[1] as $after
    | [($before + $after | keys[]) | select($before[.] != $after[.])]'
}

pin_git_surface() {
  local root_git="$SURFACE_ROOT/.git" kind common root_file=null commondir=null config
  [ ! -L "$root_git" ] || die "symbolic root git path: $root_git"
  if [ -d "$root_git" ]; then kind=directory
  elif [ -f "$root_git" ]; then kind=file
  else die "root git path is not a directory or gitfile: $root_git"; fi
  # Resolve only before legs launch; subsequent resolution checks use no Git.
  SURFACE_GITDIR="$(real_dir "$(hardened_git -C "$SURFACE_ROOT" rev-parse --absolute-git-dir)")"
  common="$(hardened_git -C "$SURFACE_ROOT" rev-parse --git-common-dir)"
  case "$common" in /*) ;; *) common="$SURFACE_ROOT/$common" ;; esac
  SURFACE_COMMON="$(real_dir "$common")"
  SURFACE_SNAPSHOTS="$(mktemp -d)"
  if [ "$kind" = file ]; then root_file="$(snapshot_surface_file "$root_git" root.git)"; fi
  if [ -e "$SURFACE_GITDIR/commondir" ] || [ -L "$SURFACE_GITDIR/commondir" ]; then
    commondir="$(snapshot_surface_file "$SURFACE_GITDIR/commondir" commondir)"
  fi
  CONFIG_FILE="$SURFACE_COMMON/config"
  config="$(snapshot_surface_file "$CONFIG_FILE" config)"
  CONFIG_SNAPSHOT="$SURFACE_SNAPSHOTS/config"
  SURFACE_STATE="$(jq -nc --arg kind "$kind" --arg root_id "$(stat -c '%d:%i' -- "$root_git")" \
    --arg git_dir "$SURFACE_GITDIR" --arg git_id "$(stat -c '%d:%i' -- "$SURFACE_GITDIR")" \
    --arg common_dir "$SURFACE_COMMON" --arg common_id "$(stat -c '%d:%i' -- "$SURFACE_COMMON")" \
    --argjson root_file "$root_file" --argjson commondir "$commondir" --argjson config "$config" \
    '{schema:"tribunal-git-surface/v2",root_git:{kind:$kind,identity:$root_id,file:$root_file},
      git_dir:$git_dir,git_dir_identity:$git_id,common_dir:$common_dir,common_dir_identity:$common_id,
      commondir:$commondir,config:$config}')"
  set_surface_identities
  SURFACE_PINNED=1
  check_git_surface || die "cannot pin git surface"
}

snapshot_surface_file() {
  local file="$SURFACE_SNAPSHOTS/$2" sha bytes mode
  [ -f "$1" ] && [ ! -L "$1" ] || die "git surface is not a regular file: $1"
  cp -p -- "$1" "$file" && sha="$(sha_file "$file")" && bytes="$(bytes_file "$file")" \
    && mode="$(stat -c '%a' -- "$file")" || die "cannot snapshot git surface: $1"
  jq -nc --arg sha256 "$sha" --argjson bytes "$bytes" --arg mode "$mode" '{sha256:$sha256,bytes:$bytes,mode:$mode}'
}

snapshot_failure() {
  local common="$SURFACE_COMMON"
  [[ " ${SURFACE_LOSSES:-} " != *" $1 "* ]] || return 1
  printf 'tribunal evidence: git surface snapshot missing, unreadable or corrupt: %s/%s\n' "${2:-$SURFACE_SNAPSHOTS}" "$1" >&2
  if [ -z "${SURFACE_LOSSES:-}" ] && [ "$SURFACE_KIND" = file ]; then
    printf 'Run these commands only if the worktree needs repair and %s still belongs to this worktree.\n' "$SURFACE_ROOT" >&2
    printf "rm -f -- %q && (set -C; printf '%%s\\\\n' 'gitdir: %s' > %q)\n" \
      "$SURFACE_ROOT/.git" "${SURFACE_GITDIR//\'/\'\\\'\'}" "$SURFACE_ROOT/.git" >&2
    if [ "$SURFACE_COMMONDIR_SHA" != - ]; then
      if [ "${SURFACE_GITDIR%/*}" = "$SURFACE_COMMON/worktrees" ]; then common=../..; fi
      printf "rm -f -- %q && (set -C; printf '%%s\\\\n' %q > %q)\n" \
        "$SURFACE_GITDIR/commondir" "$common" "$SURFACE_GITDIR/commondir" >&2
    fi
  fi
  SURFACE_LOSSES+=" $1"
  SURFACE_FAILED=1
  return 1
}

check_surface_snapshot() {
  same_surface_file "$SURFACE_SNAPSHOTS/$1" "$2" || snapshot_failure "$1" "${3:-}"
}

same_surface_dir() {
  [ -d "$1" ] && [ ! -L "$1" ] \
    && [ "$(stat -c '%d:%i' -- "$1")" = "$2" ] && [ "$(real_dir "$1")" = "$1" ]
}

same_surface_file() {
  local digest
  digest="$(read_surface_file "$1" | sha256sum)" && [ "${digest%% *}" = "$2" ]
}

original_gitfile_for_repair() {
  local gitfile target
  [ "$1" = "$SURFACE_ID" ] || return 1
  gitfile="$(read_surface_file "$SURFACE_ROOT/.git")" || return 1
  [[ "${gitfile,,}" = "gitdir: "* ]] || return 0
  target="${gitfile#*: }"
  target="${target%$'\r'}"
  [ -n "$target" ] || return 0
  [[ "$target" = /* ]] || target="$SURFACE_ROOT/$target"
  [ ! -d "$target" ] || [ "$target" -ef "$SURFACE_GITDIR" ]
}

move_surface_obstruction() {
  local path="$1" aside
  [ -d "$path" ] && [ ! -L "$path" ] || return 0
  case "$path" in "$SURFACE_COMMON/config"|"$SURFACE_GITDIR/commondir") ;; *) return 1 ;; esac
  same_surface_dir "$SURFACE_GITDIR" "$SURFACE_GITDIR_ID" \
    && same_surface_dir "$SURFACE_COMMON" "$SURFACE_COMMON_ID" || return 1
  aside="$(mktemp -d -- "$path.tribunal-aside.XXXXXX")" || return 1
  if ! mv -T -- "$path" "$aside"; then
    rmdir -- "$aside"
    return 1
  fi
  printf 'tribunal evidence: moved obstructing directory %s to %s\n' "$path" "$aside" >&2
}

restore_surface_file() {
  local path="$1" snapshot="$SURFACE_SNAPSHOTS/$2" mode digest replacement
  IFS=$'\t' read -r mode digest < <(printf '%s' "$SURFACE_STATE" | jq -r --arg key "$2" \
    '(if $key == "root.git" then .root_git.file else .[$key] end) | [.mode,.sha256] | @tsv') || return 1
  # Preserve the pinned gitfile inode; replace other paths without following links.
  if [ "$2" = root.git ] && [ -f "$path" ] && [ ! -L "$path" ] \
    && [ "$(stat -c '%d:%i' -- "$path")" = "$SURFACE_ID" ]; then
    replacement="$(mktemp)" || return 1
    # Keep an open copy independent of the snapshot path through validation and write.
    {
      if ! read_surface_file "$snapshot" > "$replacement"; then
        rm -f -- "$replacement"
        snapshot_failure "$2"
        return 1
      fi
      rm -f -- "$replacement" || return 1
      [ "$(sha_file /proc/self/fd/0)" = "$digest" ] || { snapshot_failure "$2"; return 1; }
      chmod u+w -- "$path" && cat > "$path" && chmod "$mode" "$path"
    } < "$replacement"
    return $?
  fi
  replacement="$(mktemp "$(dirname "$path")/.tribunal-restore.XXXXXX")" || return 1
  if ! read_surface_file "$snapshot" > "$replacement" || [ "$(sha_file "$replacement")" != "$digest" ]; then
    rm -f -- "$replacement"
    snapshot_failure "$2"
    return 1
  fi
  if chmod "$mode" "$replacement" && move_surface_obstruction "$path" \
    && mv -fT -- "$replacement" "$path"; then return 0; fi
  rm -f -- "$replacement"
  return 1
}

check_git_surface() {
  local problem="" root_git git_ok=0 common_ok=0 root_bad=0 commondir_bad=0 rc=0
  local root_id source="${2:-}"
  [ "$SURFACE_FAILED" -eq 0 ] || [ "${1:-}" = cleanup ] || return 1
  [ "$SURFACE_PINNED" -eq 1 ] || [ "${1:-}" = load ] || return 0
  root_git="$SURFACE_ROOT/.git"
  if same_surface_dir "$SURFACE_GITDIR" "$SURFACE_GITDIR_ID"; then git_ok=1; fi
  if same_surface_dir "$SURFACE_COMMON" "$SURFACE_COMMON_ID"; then common_ok=1; fi
  root_id="$(stat -c '%d:%i' -- "$root_git" 2>/dev/null)" || root_id=""
  if [ "$root_id" != "$SURFACE_ID" ] || [ -L "$root_git" ]; then
    root_bad=1
  elif [ "$SURFACE_KIND" = directory ]; then
    [ -d "$root_git" ] && [ "$(real_dir "$root_git")" = "$SURFACE_GITDIR" ] || root_bad=1
  else
    same_surface_file "$root_git" "$SURFACE_ROOT_SHA" || root_bad=1
  fi
  if [ "$root_bad" -eq 1 ]; then problem="$root_git (original $SURFACE_KIND changed)"
  elif [ "$git_ok" -eq 0 ]; then problem="$SURFACE_GITDIR (git-dir identity or realpath changed)"
  elif [ "$common_ok" -eq 0 ]; then problem="$SURFACE_COMMON (common-dir identity or realpath changed)"; fi
  if [ "$git_ok" -eq 1 ]; then
    if [ "$SURFACE_COMMONDIR_SHA" != - ]; then
      same_surface_file "$SURFACE_GITDIR/commondir" "$SURFACE_COMMONDIR_SHA" || commondir_bad=1
    elif [ -e "$SURFACE_GITDIR/commondir" ] || [ -L "$SURFACE_GITDIR/commondir" ]; then commondir_bad=1; fi
    if [ "$commondir_bad" -eq 1 ]; then
      problem="${problem:+$problem; }$SURFACE_GITDIR/commondir (resolution changed)"
    fi
  fi
  # After stopping reviewers, retry only resolution repairs. The restore checks
  # the bytes again, and a latched failure must never reach Git.
  if [ "$SURFACE_FAILED" -eq 0 ]; then
    check_surface_snapshot config "$SURFACE_CONFIG_SHA" "$source" || rc=1
    if [ -z "$problem" ] && [ "$rc" -eq 0 ]; then
      check_live_config || rc=1
    elif [ "$common_ok" -eq 1 ] && ! same_surface_file "$CONFIG_FILE" "$SURFACE_CONFIG_SHA"; then
      printf 'tribunal evidence: shared git config also changed or unreadable: %s (not restored, inspect before using Git)\n' "$CONFIG_FILE" >&2
    fi
    if [ "$SURFACE_KIND" = file ]; then check_surface_snapshot root.git "$SURFACE_ROOT_SHA" "$source" || rc=1; fi
    if [ "$SURFACE_COMMONDIR_SHA" != - ]; then
      check_surface_snapshot commondir "$SURFACE_COMMONDIR_SHA" "$source" || rc=1
    fi
  fi
  if [ -n "$problem" ]; then
    printf 'tribunal evidence: git surface changed: %s\n' "$problem" >&2
    SURFACE_FAILED=1
    [ "$git_ok" -eq 1 ] && [ "$common_ok" -eq 1 ] || return 1
    # Another checkout may have taken this path since the failure or collection.
    if [ "$root_bad" -eq 1 ] && [ "$SURFACE_KIND" = file ] && [[ " $SURFACE_LOSSES " != *" root.git "* ]]; then
      # Another checkout may have taken this path since the failure or collection.
      if [[ ${1:-} = cleanup || ( -n "$source" && -n "$SURFACE_LOSSES" ) ]] \
        && ! original_gitfile_for_repair "$root_id"; then
        printf 'tribunal evidence: skipped gitfile restore: %s (cannot rule out a replacement worktree; verify checkout ownership before repairing)\n' "$root_git" >&2
      else
        restore_surface_file "$root_git" root.git || printf 'cannot restore gitfile: %s\n' "$root_git" >&2
      fi
    fi
    if [ "$commondir_bad" -eq 1 ] && [[ " $SURFACE_LOSSES " != *" commondir "* ]]; then
      if [ "$SURFACE_COMMONDIR_SHA" != - ]; then
        restore_surface_file "$SURFACE_GITDIR/commondir" commondir \
          || printf 'cannot restore commondir: %s\n' "$SURFACE_GITDIR/commondir" >&2
      else
        rm -f -- "$SURFACE_GITDIR/commondir" || printf 'cannot remove planted commondir: %s\n' "$SURFACE_GITDIR/commondir" >&2
      fi
    fi
  fi
  [ "$SURFACE_FAILED" -eq 0 ] && [ "$rc" -eq 0 ]
}

check_live_config() {
  local changes config_copy
  config_copy="$(mktemp "$SURFACE_SNAPSHOTS/config.XXXXXX")" || {
    [ -d "$SURFACE_SNAPSHOTS" ] || snapshot_failure config
    return 1
  }
  if read_surface_file "$CONFIG_FILE" > "$config_copy"; then
    if [ "$(sha_file "$config_copy")" = "$SURFACE_CONFIG_SHA" ]; then
      rm -f -- "$config_copy"
      return 0
    fi
    if changes="$(changed_config_keys "$config_copy")"; then
      rm -f -- "$config_copy"
      # Upstream tracking writes from concurrent operator sessions are legitimate.
      printf '%s' "$changes" | jq -e 'all(.[]; startswith("branch."))' >/dev/null && return 0
      changes="$(printf '%s' "$changes" | jq -r '.[:20][]')"
    else
      changes='config key names unavailable (cannot parse config)'
    fi
  else
    changes='config path is missing, symbolic, not a regular file, or cannot be read within the deadline'
  fi
  rm -f -- "$config_copy"
  if ! restore_surface_file "$CONFIG_FILE" config; then
    SURFACE_FAILED=1
    printf 'cannot restore shared git config: %s\n' "$CONFIG_FILE" >&2
    return 1
  fi
  printf 'tribunal evidence: shared git config changed: %s (restored)\n%s\n' "$CONFIG_FILE" "$changes" >&2
  return 1
}

load_git_surface() {
  local manifest="$1" name metadata file source
  SURFACE_STATE="$(jq -c .git_surface "$manifest")"
  SURFACE_ROOT="$(jq -r .repository.root "$manifest")"
  SURFACE_GITDIR="$(printf '%s' "$SURFACE_STATE" | jq -r .git_dir)"
  SURFACE_COMMON="$(printf '%s' "$SURFACE_STATE" | jq -r .common_dir)"
  set_surface_identities
  source="$(dirname "$manifest")/git-surface"
  if [ -L "$source" ] || [ ! -d "$source" ]; then
    snapshot_failure git-surface "${source%/*}" || die "git surface snapshots missing or symbolic: $source"
  fi
  # Leave unusable copies absent so check_git_surface can still repair the other files.
  SURFACE_SNAPSHOTS="$(mktemp -d)"
  for name in root.git commondir config; do
    metadata="$(printf '%s' "$SURFACE_STATE" | jq -c --arg key "$name" \
      'if $key == "root.git" then .root_git.file else .[$key] end')"
    [ "$metadata" != null ] || continue
    file="$source/$name"
    [ -f "$file" ] && [ ! -L "$file" ] || continue
    if ! cp -- "$file" "$SURFACE_SNAPSHOTS/$name" \
      || [ "$(sha_file "$SURFACE_SNAPSHOTS/$name")" != "$(printf '%s' "$metadata" | jq -r .sha256)" ] \
      || [ "$(bytes_file "$SURFACE_SNAPSHOTS/$name")" != "$(printf '%s' "$metadata" | jq -r .bytes)" ]; then
      rm -f -- "$SURFACE_SNAPSHOTS/$name"
    fi
  done
  CONFIG_FILE="$SURFACE_COMMON/config"; CONFIG_SNAPSHOT="$SURFACE_SNAPSHOTS/config"
  # A rejected load must not retry repairs from the EXIT trap.
  check_git_surface load "$source" || die "git surface validation failed; collection rejected"
  SURFACE_PINNED=1
}

set_surface_identities() {
  SURFACE_LOSSES=""
  IFS=$'\t' read -r SURFACE_KIND SURFACE_ID SURFACE_GITDIR_ID SURFACE_COMMON_ID \
    SURFACE_ROOT_SHA SURFACE_COMMONDIR_SHA SURFACE_CONFIG_SHA < <(
    printf '%s' "$SURFACE_STATE" | jq -r '[.root_git.kind,.root_git.identity,.git_dir_identity,.common_dir_identity,
      (.root_git.file.sha256 // "-"),(.commondir.sha256 // "-"),.config.sha256] | @tsv')
}
