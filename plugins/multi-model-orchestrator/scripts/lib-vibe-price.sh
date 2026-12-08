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
  printf 'run-vibe: vibe model %s is a paid route (input_price=%s output_price=%s per million tokens); refusing to launch (zero-spend guard)\n' \
    "$1" "$2" "$3" >&2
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

# Prints "input_price|output_price" for a model alias. Either side is empty when
# unknown. [[models]] matches on name or alias; [models.X] uses X as both.
# A catalog alias (home catalog cache) also matches the entry it resolves to.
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
  mmo_vibe_config_trusted "$config" || { printf '|\n'; return 0; }
  awk -v cand="$candidates" '
    function emit(  n, a) {
      n = name; a = alias
      sub(/^[ \t]+/, "", n); sub(/^[ \t]+/, "", a)
      if ((n != "" && index(cand, "|" n "|")) || (a != "" && index(cand, "|" a "|"))) {
        found_in = in_p; found_out = out_p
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
      in_section = 0; name = ""; alias = ""; in_p = ""; out_p = ""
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
    in_section && /^[ \t]*input_price[ \t]*=/ { v = $0; sub(/^[^=]*=/, "", v); in_p = tomlval(v); next }
    in_section && /^[ \t]*output_price[ \t]*=/ { v = $0; sub(/^[^=]*=/, "", v); out_p = tomlval(v); next }
    END { if (in_section) emit(); printf "%s|%s\n", found_in, found_out }
  ' "$config"
}

# Resolve the effective model and refuse unless both configured prices are zero.
# Prints the reason and returns 1 when the route must not launch.
mmo_vibe_require_free_route() {
  local requested="$1" home config catalog want prices in out
  home="${VIBE_HOME:-${HOME}/.vibe}"
  config="$home/config.toml"
  catalog="$home/model_catalog_cache.json"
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
  in="${prices%%|*}"
  out="${prices#*|}"
  if mmo_vibe_price_is_zero "$in" && mmo_vibe_price_is_zero "$out"; then
    return 0
  fi
  if [ -n "$in" ] && [ -n "$out" ]; then
    mmo_vibe_refuse_paid "$want" "$in" "$out"
  else
    mmo_vibe_refuse_unverified "$want" "$config"
  fi
  return 1
}
