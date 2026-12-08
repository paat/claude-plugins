#!/usr/bin/env bash
# Zero-spend gate for run-vibe.sh. --max-price 0 does not stop the first priced call.

mmo_vibe_price_is_zero() {
  case "$1" in
    0|0.*) case "$1" in *[!0.]*) return 1 ;; *) return 0 ;; esac ;;
    *) return 1 ;;
  esac
}

mmo_vibe_config_trusted() {
  local config="$1"
  [ ! -L "$config" ] && [ -f "$config" ] && [ -r "$config" ]
}

# A missing catalog is fine. A symlink, directory, or unreadable file is not.
mmo_vibe_catalog_trusted() {
  local catalog="$1"
  if [ -L "$catalog" ]; then
    return 1
  fi
  if [ -e "$catalog" ] && { [ ! -f "$catalog" ] || [ ! -r "$catalog" ]; }; then
    return 1
  fi
  return 0
}

mmo_vibe_model_name_ok() {
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]
}

mmo_vibe_refuse_paid() {
  if [ -n "${4:-}" ]; then
    printf 'run-vibe: vibe model %s is a paid route (input_price=%s output_price=%s cached_input_price=%s per million tokens); refusing to launch (zero-spend guard)\n' \
      "$1" "$2" "$3" "$4" >&2
  else
    printf 'run-vibe: vibe model %s is a paid route (input_price=%s output_price=%s per million tokens); refusing to launch (zero-spend guard)\n' \
      "$1" "$2" "$3" >&2
  fi
}

mmo_vibe_refuse_unverified() {
  printf 'run-vibe: vibe model %s has no verified zero-price route in %s (zero-spend guard: refusing paid or unverified routes before launch)\n' \
    "$1" "$2" >&2
}

# Top-level active_model only. Keys after the first table belong to that table.
mmo_vibe_active_model() {
  awk '
    function tomlval(raw,   v) {
      v = raw; sub(/^[ \t]+/, "", v); sub(/[ \t]+$/, "", v)
      if (v ~ /^".*"$/) { sub(/^"/, "", v); sub(/"$/, "", v) }
      else if (v ~ /^'"'"'.*'"'"'$/) { sub(/^'"'"'/, "", v); sub(/'"'"'$/, "", v) }
      else { sub(/[ \t]+#.*$/, "", v); sub(/[ \t]+$/, "", v) }
      return v
    }
    /^[ \t]*\[/ { exit }
    /^[ \t]*active_model[ \t]*=/ {
      v = $0; sub(/^[^=]*=/, "", v); found = tomlval(v)
    }
    END { printf "%s", found }
  ' "$1"
}

# User config is ${VIBE_HOME:-$HOME/.vibe}/config.toml, not a project file.
mmo_vibe_user_config_path() {
  printf '%s\n' "${VIBE_HOME:-${HOME}/.vibe}/config.toml"
}

mmo_vibe_same_path() {
  local a b
  a="$(readlink -f -- "$1" 2>/dev/null || printf '%s' "$1")"
  b="$(readlink -f -- "$2" 2>/dev/null || printf '%s' "$2")"
  [ "$a" = "$b" ]
}

# Nearest <dir>/.vibe/config.toml from repo_dir upward, skipping the user config.
# Prints the path and returns 0 when a project file exists (file, directory, or link).
mmo_vibe_project_config() {
  local dir="$1" user file
  [ -n "$dir" ] || return 1
  dir="$(readlink -f -- "$dir" 2>/dev/null || printf '%s' "$dir")"
  user="$(mmo_vibe_user_config_path)"
  while :; do
    file="$dir/.vibe/config.toml"
    if [ -e "$file" ] || [ -L "$file" ]; then
      if ! mmo_vibe_same_path "$file" "$user"; then
        printf '%s\n' "$file"
        return 0
      fi
    fi
    [ "$dir" = / ] && break
    dir="$(dirname -- "$dir")"
  done
  return 1
}

# One pipe-separated row per matching entry: input, output, cached, cached_set.
# cached_set is 1 when cached_input_price is present (unset falls back to input_price).
# [[models]] matches on name or alias; [models.X] uses X as both.
# A catalog alias (home catalog cache) also matches the entry it resolves to.
# Every match is printed; the caller refuses unless all of them are explicitly free.
mmo_vibe_model_prices() {
  local want="$1" home="$2" config catalog linked candidates
  config="$home/config.toml"
  catalog="$home/model_catalog_cache.json"
  candidates="|$want|"
  if [ -f "$catalog" ] && [ ! -L "$catalog" ] && [ -r "$catalog" ]; then
    linked="$(jq -r --arg w "$want" '
      [.[] | .payload.models[]? | select(.id == $w or ((.aliases // []) | index($w))) | .id, (.aliases[]?)]
      | unique | join("|")
    ' "$catalog" 2>/dev/null)" || linked=""
    [ -z "$linked" ] || candidates="$candidates$linked|"
  fi
  mmo_vibe_config_trusted "$config" || return 0
  awk -v cand="$candidates" '
    function emit(  n, a) {
      n = name; a = alias
      sub(/^[ \t]+/, "", n); sub(/^[ \t]+/, "", a)
      if ((n != "" && index(cand, "|" n "|")) || (a != "" && index(cand, "|" a "|"))) {
        printf "%s|%s|%s|%s\n", in_p, out_p, cached, cached_set
      }
    }
    function tomlval(raw,   v) {
      v = raw; sub(/^[ \t]+/, "", v); sub(/[ \t]+$/, "", v)
      if (v ~ /^".*"$/) { sub(/^"/, "", v); sub(/"$/, "", v) }
      else if (v ~ /^'"'"'.*'"'"'$/) { sub(/^'"'"'/, "", v); sub(/'"'"'$/, "", v) }
      else { sub(/[ \t]+#.*$/, "", v); sub(/[ \t]+$/, "", v) }
      return v
    }
    /^[ \t]*\[/ {
      if (in_section) emit()
      in_section = 0; name = ""; alias = ""; in_p = ""; out_p = ""; cached = ""; cached_set = 0
      if ($0 ~ /^[ \t]*\[\[[ \t]*models[ \t]*\]\]/) in_section = 1
      else if ($0 ~ /^[ \t]*\[models\./) {
        in_section = 1
        key = $0; sub(/^[ \t]*\[models\./, "", key); sub(/\][ \t]*$/, "", key)
        name = tomlval(key); alias = name
      }
      next
    }
    in_section && /^[ \t]*name[ \t]*=/ { v = $0; sub(/^[^=]*=/, "", v); name = tomlval(v); next }
    in_section && /^[ \t]*alias[ \t]*=/ { v = $0; sub(/^[^=]*=/, "", v); alias = tomlval(v); next }
    in_section && /^[ \t]*cached_input_price[ \t]*=/ { v = $0; sub(/^[^=]*=/, "", v); cached = tomlval(v); cached_set = 1; next }
    in_section && /^[ \t]*input_price[ \t]*=/ { v = $0; sub(/^[^=]*=/, "", v); in_p = tomlval(v); next }
    in_section && /^[ \t]*output_price[ \t]*=/ { v = $0; sub(/^[^=]*=/, "", v); out_p = tomlval(v); next }
    END { if (in_section) emit() }
  ' "$config"
}

# Resolve the effective model and refuse unless every matching entry is explicitly free.
# repo_dir is the repository root: a project .vibe/config.toml there or in any ancestor
# (other than the user config) can override the model, so it refuses before launch.
# Prints the reason and returns 1 when the route must not launch.
mmo_vibe_require_free_route() {
  local requested="$1" repo_dir="${2:-}" home config catalog want prices project
  local in out cached cached_set matched paid missing bad_in bad_out bad_cached cached_paid
  home="${VIBE_HOME:-${HOME}/.vibe}"
  config="$home/config.toml"
  catalog="$home/model_catalog_cache.json"
  if [ -n "$repo_dir" ] && project="$(mmo_vibe_project_config "$repo_dir")"; then
    printf 'run-vibe: refusing project vibe config %s (zero-spend guard: a .vibe/config.toml in the repository or an ancestor can set the model or its price)\n' \
      "$project" >&2
    return 1
  fi
  want="$requested"
  if [ "$requested" = default ]; then
    if ! mmo_vibe_config_trusted "$config"; then
      mmo_vibe_refuse_unverified default "$config"
      return 1
    fi
    want="$(mmo_vibe_active_model "$config")"
    if [ -z "$want" ]; then
      # vibe's built-in default is priced; a missing active_model is that model.
      mmo_vibe_refuse_paid mistral-large-4-0 0.7 2.1
      return 1
    fi
  fi
  if ! mmo_vibe_model_name_ok "$want"; then
    mmo_vibe_refuse_unverified "$requested" "$config"
    return 1
  fi
  if ! mmo_vibe_catalog_trusted "$catalog"; then
    mmo_vibe_refuse_unverified "$want" "$config"
    return 1
  fi
  prices="$(mmo_vibe_model_prices "$want" "$home")"
  matched=0
  paid=0
  missing=0
  bad_in=""
  bad_out=""
  bad_cached=""
  while IFS='|' read -r in out cached cached_set; do
    matched=$((matched + 1))
    if [ -z "$in" ] || [ -z "$out" ]; then
      missing=1
      continue
    fi
    cached_paid=0
    if [ "${cached_set:-0}" = 1 ] && ! mmo_vibe_price_is_zero "$cached"; then
      cached_paid=1
    fi
    if ! mmo_vibe_price_is_zero "$in" || ! mmo_vibe_price_is_zero "$out" || [ "$cached_paid" = 1 ]; then
      paid=1
      bad_in="$in"
      bad_out="$out"
      if [ "$cached_paid" = 1 ]; then
        bad_cached="$cached"
      else
        bad_cached=""
      fi
    fi
  done <<< "$prices"
  if [ "$paid" = 1 ]; then
    if [ -n "$bad_cached" ]; then
      mmo_vibe_refuse_paid "$want" "$bad_in" "$bad_out" "$bad_cached"
    else
      mmo_vibe_refuse_paid "$want" "$bad_in" "$bad_out"
    fi
    return 1
  fi
  if [ "$matched" -eq 0 ] || [ "$missing" = 1 ]; then
    mmo_vibe_refuse_unverified "$want" "$config"
    return 1
  fi
  return 0
}
