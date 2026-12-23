#!/usr/bin/env bash
# Tribunal panel selection, risk tiers, backup legs, and provider availability probes.
# Sourced by scripts/lib.sh.

tribunal_deepseek_model() {
  printf '%s\n' "${TRIBUNAL_DEEPSEEK_MODEL:-deepseek-v4-pro}"
}

tribunal_vibe_model() {
  printf '%s\n' "${TRIBUNAL_VIBE_MODEL:-mistral-5-flash}"
}

mmo_vibe_exec() (  # DIR TIMEOUT ARG...
  if [ -n "$1" ]; then cd "$1" || return 1; fi
  tribunal_leg_env VIBE_HOME MISTRAL_API_KEY -- env VIBE_DISABLE_EXTERNAL_MONITORING=1 VIBE_EXPERIMENTAL_SHARED_APP_SERVER=0 \
    timeout -k 10 "$2" vibe "${@:3}"
)

# Drop vibe_* from this process (any case) except VIBE_HOME. ${name^^} follows
# the locale (tr_TR maps i to İ), so match the ASCII spelling.
tribunal_vibe_scrub_env() {
  local name
  local -a drop=()
  while IFS= read -r name; do
    [ "$name" = VIBE_HOME ] && continue
    case "$name" in
      [Vv][Ii][Bb][Ee]_*) drop+=("$name") ;;
    esac
  done < <(compgen -v)
  [ "${#drop[@]}" -eq 0 ] || unset "${drop[@]}"
}

# Empty VIBE_HOME falls back to $HOME/.vibe. A relative home is rewritten to an
# absolute path so the gate and the launch open the same directory.
tribunal_vibe_normalize_home() {
  if [ -n "${VIBE_HOME+x}" ] && [ -z "$VIBE_HOME" ]; then
    unset VIBE_HOME
    return 0
  fi
  if [ -n "${VIBE_HOME:-}" ] && [[ "$VIBE_HOME" != /* ]]; then
    export VIBE_HOME="$(cd -- "$VIBE_HOME" 2>/dev/null && pwd -P || printf '%s/%s' "$PWD" "$VIBE_HOME")"
  fi
}

# True when ${VIBE_HOME:-$HOME/.vibe}/.env holds a usable MISTRAL_API_KEY.
# The last assignment wins. A symlink is refused. Empty or whitespace-only
# values hold no key.
tribunal_vibe_dotenv_key() {
  local env_file="${VIBE_HOME:-${HOME}/.vibe}/.env"
  [ -f "$env_file" ] && [ -r "$env_file" ] && [ ! -L "$env_file" ] || return 1
  awk '
    { line = $0; sub(/\r$/, "", line) }
    {
      s = line; sub(/^[ \t]+/, "", s)
      sub(/^export[ \t]+/, "", s)
      if (s !~ /^MISTRAL_API_KEY([ \t]*=|$)/) next
      if (s !~ /=/) next
      val = s; sub(/^[^=]*=[ \t]*/, "", val)
      if (val ~ /^"/) {
        rest = substr(val, 2); pos = index(rest, "\"")
        if (pos == 0) next
        val = substr(rest, 1, pos - 1)
      } else if (val ~ /^'"'"'/) {
        rest = substr(val, 2); pos = index(rest, "'"'"'")
        if (pos == 0) next
        val = substr(rest, 1, pos - 1)
      } else {
        sub(/[ \t]+#.*$/, "", val)
        sub(/[ \t]+$/, "", val)
      }
      seen = 1; keyval = val
    }
    END { exit !(seen && keyval ~ /[^ \t]/) }
  ' "$env_file"
}

# MISTRAL_API_KEY in the environment shadows the file. A whitespace-only value
# is a failure even when .env holds a key.
tribunal_vibe_auth_available() {
  if [ -n "${MISTRAL_API_KEY:+x}" ]; then
    case "$MISTRAL_API_KEY" in
      *[![:space:]]*) return 0 ;;
    esac
    printf 'vibe is not configured: MISTRAL_API_KEY is set but blank (run `vibe --setup` once)\n'
    return 1
  fi
  if tribunal_vibe_dotenv_key; then
    return 0
  fi
  printf 'vibe is not configured: MISTRAL_API_KEY is unset and no key entry exists in ${VIBE_HOME:-$HOME/.vibe}/.env (run `vibe --setup` once)\n'
  return 1
}

# Non-empty when an explicit effort, panel row effort, or standalone risk tier overrides Vibe's inherited default.
tribunal_vibe_effort_hint() {
  if [ -n "${TRIBUNAL_VIBE_EFFORT+x}" ]; then
    if [ -n "$TRIBUNAL_VIBE_EFFORT" ] && [ "$TRIBUNAL_VIBE_EFFORT" != "-" ]; then
      printf '%s\n' "$TRIBUNAL_VIBE_EFFORT"
    fi
    return 0
  fi
  if [ "$#" -ge 1 ]; then
    if [ -n "$1" ] && [ "$1" != "-" ]; then
      printf '%s\n' "$1"
    fi
    return 0
  fi
  if [ "${TRIBUNAL_PANEL_SELECTED:-0}" != 1 ]; then
    tribunal_risk_tier 2>/dev/null || true
  fi
}

# Installed, authenticated, and a verified zero-price user route. Paid or
# unverified Vibe never counts toward panel seats or backup quorum. The scrub
# runs in a subshell so the caller keeps its own environment.
tribunal_vibe_available() {
  command -v vibe >/dev/null 2>&1 || { printf 'Vibe CLI (vibe) not on PATH\n'; return 1; }
  local model repo_dir row_eff effective_tier row_model route v_alias="" v_key="" v_backend="" v_catalog="" v_thinking="" err_note eff eff_hint
  model="${1:-$(tribunal_vibe_model)}"
  if [ "$#" -ge 2 ]; then
    repo_dir="$2"
  else
    repo_dir="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  fi
  row_eff="${3:-}"
  effective_tier="${4:-}"
  row_model="${5:-}"
  if [ "$#" -ge 3 ]; then
    eff_hint="$(tribunal_vibe_effort_hint "$row_eff")"
  else
    eff_hint="$(tribunal_vibe_effort_hint)"
  fi
  route="$(
    tribunal_vibe_scrub_env
    tribunal_vibe_normalize_home
    if ! auth_note="$(tribunal_vibe_auth_available)"; then
      printf '%s\n' "$auth_note"
      exit 1
    fi
    mmo_vibe_require_free_route_info "$model" "$repo_dir" "$eff_hint" 2>&1
  )" || { printf '%s\n' "$route"; return 1; }
  {
    IFS= read -r v_alias || true
    IFS= read -r v_key || true
    IFS= read -r v_backend || true
    IFS= read -r v_catalog || true
    IFS= read -r v_thinking || true
  } <<< "$route"
  eff="$(tribunal_vibe_effective_effort "$effective_tier" "$row_model" "$row_eff" "$model" "$v_alias" "$v_key" "$v_backend" "$v_catalog")"
  if ! err_note="$(tribunal_vibe_check_effort "$model" "$v_alias" "$v_key" "$v_backend" "$v_catalog" "$v_thinking" "$eff" 1)"; then
    printf '%s\n' "$err_note"
    return 1
  fi
}

# Per-environment APPROVE floor (issue #519). Unset/empty ⇒ 2; otherwise an
# integer in 2..8 (eight legs exist, so a floor of 9 could never pass).
# A 1-leg APPROVE is never permitted.
tribunal_min_ok_legs() {
  local raw="${TRIBUNAL_MIN_OK_LEGS:-}"
  if [ -z "$raw" ]; then
    printf '%s\n' 2
    return 0
  fi
  case "$raw" in
    1)
      printf 'invalid TRIBUNAL_MIN_OK_LEGS value: 1 (a one-leg APPROVE is not allowed; want integer 2..8)\n' >&2
      return 1
      ;;
    [2-8]) printf '%s\n' "$raw"; return 0 ;;
  esac
  printf 'invalid TRIBUNAL_MIN_OK_LEGS value: %s (want integer 2..8)\n' "$raw" >&2
  return 1
}

# Selected panel size (environment only). Unset/empty ⇒ 3; otherwise 2..8
# (eight legs exist, so a panel of 9 could never seat).
tribunal_panel_size() {
  local raw="${TRIBUNAL_PANEL_SIZE:-}"
  if [ -z "$raw" ]; then
    printf '%s\n' 3
    return 0
  fi
  case "$raw" in
    [2-8]) printf '%s\n' "$raw"; return 0 ;;
  esac
  printf 'invalid TRIBUNAL_PANEL_SIZE value: %s (want integer 2..8)\n' "$raw" >&2
  return 1
}

# PR risk tier (environment only, never from the reviewed repository): T1..T4, or
# empty when unset so standalone legs keep their CLI default effort and panel
# selection uses T2.
tribunal_risk_tier() {
  case "${TRIBUNAL_RISK:-}" in
    ''|T1|T2|T3|T4) printf '%s\n' "${TRIBUNAL_RISK:-}"; return 0 ;;
  esac
  printf 'invalid TRIBUNAL_RISK value: %s (want T1, T2, T3, or T4)\n' "$TRIBUNAL_RISK" >&2
  return 1
}

tribunal_vibe_is_mistral_5() {
  local cand base tail
  for cand in "$@"; do
    cand="${cand##*/}"
    cand="${cand,,}"
    for base in mistral-5-flash mistral-5-0-flash mistral-flash-5-0 mistral-5-nano mistral-5-0-nano mistral-nano-5-0; do
      [ "$cand" = "$base" ] && return 0
      case "$cand" in
        "$base"-*)
          tail="${cand#"$base"-}"
          case "$tail" in
            [0-9]*)
              case "$tail" in
                *[!0-9.-]*) ;;
                *) return 0 ;;
              esac
              ;;
          esac
          ;;
      esac
    done
  done
  return 1
}

# Resolve effective Vibe effort consistently for selection, backup checks, and execution.
tribunal_vibe_effective_effort() {
  local tier="$1" row_model="$2" row_effort="$3" model="$4"
  local v_alias="${5:-}" v_key="${6:-}" v_backend="${7:-}" v_catalog="${8:-}"
  if [ -n "${TRIBUNAL_VIBE_EFFORT+x}" ]; then
    if [ -n "$TRIBUNAL_VIBE_EFFORT" ] && [ "$TRIBUNAL_VIBE_EFFORT" != "-" ]; then
      printf '%s\n' "$TRIBUNAL_VIBE_EFFORT"
    fi
    return 0
  fi
  if [ -z "$row_effort" ] || [ "$row_effort" = "-" ]; then
    return 0
  fi
  if [ "$tier" = T2 ] && [ -n "$model" ] && [ -n "$row_model" ] && [ "$model" != "$row_model" ]; then
    if tribunal_vibe_is_mistral_5 "$model" "$v_alias" "$v_key" "$v_backend" "$v_catalog"; then
      if [ "$row_effort" = medium ]; then
        printf 'high\n'
      else
        printf '%s\n' "$row_effort"
      fi
      return 0
    elif [ -z "${TRIBUNAL_REVIEW_PANEL:-}" ] && tribunal_vibe_is_mistral_5 "$row_model" && [ "$row_effort" = high ]; then
      printf 'medium\n'
      return 0
    fi
  fi
  printf '%s\n' "$row_effort"
}

# Validate an explicit or inherited Vibe thinking effort against a resolved route.
# Pass standalone=1 to also check inherited want_thinking when effort is empty.
tribunal_vibe_check_effort() {
  local model="$1" want_alias="$2" want_key="$3" want_backend="$4" want_catalog="$5" want_thinking="$6" effort="${7:-}" standalone="${8:-0}"
  case "$effort" in
    ''|low|medium|high) ;;
    *)
      printf 'invalid TRIBUNAL_VIBE_EFFORT: %s (want low, medium, or high)\n' "$effort"
      return 1
      ;;
  esac
  local eff_check="$effort"
  if [ -z "$eff_check" ] && [ "$standalone" = 1 ]; then
    eff_check="$want_thinking"
  fi
  case "${eff_check,,}" in
    ''|low|high|max) return 0 ;;
    *)
      if tribunal_vibe_is_mistral_5 "$model" "$want_alias" "$want_key" "$want_backend" "$want_catalog"; then
        if [ -n "$effort" ]; then
          printf 'invalid TRIBUNAL_VIBE_EFFORT: %s is rejected by Mistral 5 (model %s); want low or high\n' "$effort" "$model"
        else
          printf 'inherited Vibe thinking=%s is rejected by Mistral 5 (model %s); pass TRIBUNAL_VIBE_EFFORT=low|high or update thinking in config.toml\n' "$eff_check" "$model"
        fi
        return 1
      fi
      return 0
      ;;
  esac
}

# Standalone reviewer effort for the risk tier; empty when TRIBUNAL_RISK is unset
# or when tribunal_select_panel already exported per-row efforts. Only Codex goes
# to xhigh, and only at T4: maximum-effort reviewers over-report speculative findings.
tribunal_risk_effort() {
  local tier model route="" v_alias="" v_key="" v_backend="" v_catalog=""
  tier="$(tribunal_risk_tier)" || return 1
  [ "${TRIBUNAL_PANEL_SELECTED:-0}" = 1 ] && return 0
  case "$tier" in
    '') ;;
    T1) printf 'low\n' ;;
    T2)
      if [ "${1:-}" = vibe ]; then
        model="${2:-$(tribunal_vibe_model)}"
        if [ "$#" -ge 6 ]; then
          v_alias="${3:-}"; v_key="${4:-}"; v_backend="${5:-}"; v_catalog="${6:-}"
        else
          route="$(tribunal_vibe_normalize_home; mmo_vibe_require_free_route_info "$model" "" "$tier" 2>/dev/null || true)"
          { IFS= read -r v_alias || true; IFS= read -r v_key || true; IFS= read -r v_backend || true; IFS= read -r v_catalog || true; } <<< "$route"
        fi
        if tribunal_vibe_is_mistral_5 "$model" "$v_alias" "$v_key" "$v_backend" "$v_catalog"; then
          printf 'high\n'
        else
          printf 'medium\n'
        fi
      else
        printf 'medium\n'
      fi
      ;;
    T3) if [ "${1:-}" = grok ]; then printf 'medium\n'; else printf 'high\n'; fi ;;
    T4) if [ "${1:-}" = codex ]; then printf 'xhigh\n'; else printf 'high\n'; fi ;;
  esac
}

# Backup leg order (environment override). When TRIBUNAL_BACKUP_LEGS is unset, uses
# the selection's remaining available rows (or deepseek when called standalone);
# empty or "off" disables backups. Prints one provider per line; duplicates are rejected.
tribunal_backup_legs() {
  if [ -z "${TRIBUNAL_BACKUP_LEGS+x}" ]; then
    if [ "${TRIBUNAL_PANEL_SELECTED:-0}" = 1 ]; then
      [ -z "${TRIBUNAL_SELECTED_BACKUPS:-}" ] || printf '%s\n' "$TRIBUNAL_SELECTED_BACKUPS"
    else
      printf '%s\n' deepseek
    fi
    return 0
  fi
  local raw="$TRIBUNAL_BACKUP_LEGS" leg seen=" "
  local -a legs=()
  [ -z "$raw" ] || [ "$raw" = off ] && return 0
  case "$raw" in
    *[[:space:]]*) printf 'invalid TRIBUNAL_BACKUP_LEGS value: whitespace is not allowed (comma-separated list)\n' >&2; return 1 ;;
    ,*|*,|*,,*) printf 'invalid TRIBUNAL_BACKUP_LEGS value: %s (want comma-separated providers or off)\n' "$raw" >&2; return 1 ;;
  esac
  IFS=, read -r -a legs <<< "$raw"
  for leg in ${legs[@]+"${legs[@]}"}; do
    case "$leg" in
      codex|gemini|deepseek|qwen|grok|muse|claude|vibe) ;;
      *) printf 'invalid TRIBUNAL_BACKUP_LEGS entry: %s (want codex, gemini, deepseek, qwen, grok, muse, claude, vibe, or off)\n' "$leg" >&2; return 1 ;;
    esac
    case "$seen" in *" $leg "*) printf 'duplicate TRIBUNAL_BACKUP_LEGS entry: %s\n' "$leg" >&2; return 1 ;; esac
    seen="$seen$leg "
    printf '%s\n' "$leg"
  done
}

tribunal_deepseek_available() {
  command -v dsh >/dev/null 2>&1 || { printf 'dsh CLI not on PATH\n'; return 1; }
  if [ -n "${DEEPSEEK_API_KEY:+present}" ] \
    || awk '
      /^refs:[[:space:]]*$/ { refs=1; next }
      /^[^[:space:]#]/ { refs=0 }
      refs && /^[[:space:]]+DEEPSEEK_API_KEY:[[:space:]]*/ {
        sub(/^[[:space:]]+DEEPSEEK_API_KEY:[[:space:]]*/, "")
        sub(/[[:space:]]+#.*$/, "")
        sub(/[[:space:]]+$/, "")
        if ($0 != "" && $0 != "\"\"" && $0 != "\047\047" && $0 != "null" && $0 != "~" && $0 !~ /^#/) found=1
      }
      END { exit !found }
    ' "${DSH_HOME:-${HOME}/.dsh}/.credentials.yaml" 2>/dev/null \
    || grep -q '^DEEPSEEK_API_KEY=.' "${DSH_HOME:-${HOME}/.dsh}/.env" 2>/dev/null; then
    return 0
  fi
  printf 'MISSING_CREDENTIAL: DEEPSEEK_API_KEY is not set and no dsh credential key entry exists\n'
  return 1
}

# A zero-byte OAuth token is not a sign-in: real agy prints
# "Authentication required" and waits for login. Selection and execution share
# this check so an empty token never takes a reviewer seat and never shadows
# a configured GEMINI_API_KEY.
tribunal_gemini_token_usable() {
  local token="${HOME:-}/.gemini/antigravity-cli/antigravity-oauth-token"
  [ -n "${HOME:-}" ] && [ ! -L "$token" ] && [ -f "$token" ] && [ -s "$token" ]
}

tribunal_gemini_available() {
  if tribunal_gemini_token_usable; then
    return 0
  fi
  if [ -n "${GEMINI_API_KEY:+present}" ]; then
    return 0
  fi
  printf 'agy is not signed in and GEMINI_API_KEY is unset\n'
  return 1
}

tribunal_backup_installed() {
  case "$1" in
    codex) command -v codex >/dev/null 2>&1 ;;
    claude) command -v claude >/dev/null 2>&1 && tribunal_claude_authenticated ;;
    grok) command -v grok >/dev/null 2>&1 && tribunal_grok_authenticated ;;
    muse) command -v muse >/dev/null 2>&1 ;;
    deepseek) tribunal_deepseek_available >/dev/null ;;
    gemini) command -v agy >/dev/null 2>&1 && tribunal_gemini_available >/dev/null ;;
    qwen) command -v qwen >/dev/null 2>&1 ;;
    vibe) tribunal_vibe_available >/dev/null ;;
    *) return 1 ;;
  esac
}

# Select the active review panel and backup order from review-panel.tsv for the
# effective risk tier (default T2). Exports TRIBUNAL_<P>=on|off for all 8 providers
# and TRIBUNAL_<P>_MODEL / TRIBUNAL_<P>_EFFORT for selected and backup rows unless
# already set by the operator. Sets TRIBUNAL_SELECTED_PANEL_SIZE,
# TRIBUNAL_SELECTED_PANEL_JSON, TRIBUNAL_SELECTED_BACKUPS, TRIBUNAL_EXPLICIT_OFF
# and TRIBUNAL_VIBE_UNAVAILABLE_REASON.
tribunal_select_panel() {
  TRIBUNAL_VIBE_UNAVAILABLE_REASON=""
  local tier effective_tier panel_size panel_file explicit_backups=0 tab=$'\t'
  local p upper toggle_var toggle_val model_var effort_var eff_model eff_effort
  local line lineno=0 row_tier row_provider row_model row_effort
  local seen_rows=" " forced_set=" " explicit_off=" " avail_set=" " selected_set=" "
  local -a row_providers=() selected_list=() backup_list=() explicit_backup_list=()
  local -A row_models=() row_efforts=()

  tier="$(tribunal_risk_tier)" || return 1
  effective_tier="${tier:-T2}"
  panel_size="$(tribunal_panel_size)" || return 1
  panel_file="${TRIBUNAL_REVIEW_PANEL:-$TRIBUNAL_LIB_DIR/review-panel.tsv}"
  if [ ! -f "$panel_file" ] || [ ! -r "$panel_file" ]; then
    printf 'invalid TRIBUNAL_REVIEW_PANEL: %s is missing or unreadable\n' "$panel_file" >&2
    return 1
  fi

  for p in codex gemini deepseek qwen grok muse claude vibe; do
    upper="${p^^}"
    toggle_var="TRIBUNAL_${upper}"
    toggle_val="${!toggle_var:-}"
    case "$toggle_val" in
      '') ;;
      auto)
        if [ "$p" != gemini ] && [ "$p" != vibe ]; then
          printf 'invalid %s value: auto (only TRIBUNAL_GEMINI and TRIBUNAL_VIBE accept auto; want on or off)\n' "$toggle_var" >&2
          return 1
        fi
        ;;
      on) forced_set="${forced_set}${p} " ;;
      off) explicit_off="${explicit_off}${p} " ;;
      *)
        printf 'invalid %s value: %s (want on, off, or auto)\n' "$toggle_var" "$toggle_val" >&2
        return 1
        ;;
    esac
  done

  if [ -n "${TRIBUNAL_BACKUP_LEGS+x}" ]; then
    explicit_backups=1
    local backup_out
    backup_out="$(tribunal_backup_legs)" || return 1
    if [ -n "$backup_out" ]; then
      mapfile -t explicit_backup_list <<< "$backup_out"
    fi
  fi

  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    line="${line%$'\r'}"
    if [[ "$line" =~ ^[[:space:]]*(#|$) ]]; then
      continue
    fi
    if [[ ! "$line" =~ ^([^$tab]+)$tab([^$tab]+)$tab([^$tab]+)$tab([^$tab]+)$ ]]; then
      printf 'invalid review panel row at %s:%d (want 4 tab-separated columns)\n' "$panel_file" "$lineno" >&2
      return 1
    fi
    row_tier="${BASH_REMATCH[1]}"
    row_provider="${BASH_REMATCH[2]}"
    row_model="${BASH_REMATCH[3]}"
    row_effort="${BASH_REMATCH[4]}"
    case "$row_tier" in
      T1|T2|T3|T4) ;;
      *)
        printf 'invalid review panel row at %s:%d (bad tier: %s)\n' "$panel_file" "$lineno" "$row_tier" >&2
        return 1
        ;;
    esac
    case "$row_provider" in
      codex|gemini|deepseek|qwen|grok|muse|claude|vibe) ;;
      *)
        printf 'invalid review panel row at %s:%d (bad provider: %s)\n' "$panel_file" "$lineno" "$row_provider" >&2
        return 1
        ;;
    esac
    if [[ ! "$row_model" =~ ^[A-Za-z0-9._/-]+$ ]]; then
      printf 'invalid review panel row at %s:%d (bad model: %s)\n' "$panel_file" "$lineno" "$row_model" >&2
      return 1
    fi
    if [ "$row_effort" != "-" ] && [[ ! "$row_effort" =~ ^[a-z]+$ ]]; then
      printf 'invalid review panel row at %s:%d (bad effort: %s)\n' "$panel_file" "$lineno" "$row_effort" >&2
      return 1
    fi
    [ "$row_tier" = "$effective_tier" ] || continue
    case "$seen_rows" in *" $row_provider "*) continue ;; esac
    seen_rows="${seen_rows}${row_provider} "
    row_providers+=("$row_provider")
    row_models["$row_provider"]="$row_model"
    row_efforts["$row_provider"]="$row_effort"
  done < "$panel_file"

  for p in ${row_providers[@]+"${row_providers[@]}"}; do
    case "$explicit_off" in *" $p "*) continue ;; esac
    if [ "$p" = vibe ]; then
      # The panel row's model and effective effort (matching execution semantics).
      command -v vibe >/dev/null 2>&1 || continue
      if TRIBUNAL_VIBE_UNAVAILABLE_REASON="$(tribunal_vibe_available "${TRIBUNAL_VIBE_MODEL:-${row_models[vibe]}}" \
          "$(git rev-parse --show-toplevel 2>/dev/null || true)" "${row_efforts[vibe]}" "$effective_tier" "${row_models[vibe]}")"; then
        avail_set="${avail_set}${p} "
      fi
    elif tribunal_backup_installed "$p"; then
      avail_set="${avail_set}${p} "
    fi
  done

  local forced_count=0 remaining_seats=0
  for p in codex gemini deepseek qwen grok muse claude vibe; do
    case "$forced_set" in *" $p "*) forced_count=$((forced_count + 1)) ;; esac
  done
  if [ "$panel_size" -gt "$forced_count" ]; then
    remaining_seats=$((panel_size - forced_count))
  fi

  for p in ${row_providers[@]+"${row_providers[@]}"}; do
    case "$forced_set" in
      *" $p "*)
        selected_set="${selected_set}${p} "
        selected_list+=("$p")
        continue
        ;;
    esac
    case "$avail_set" in
      *" $p "*)
        if [ "$remaining_seats" -gt 0 ]; then
          selected_set="${selected_set}${p} "
          selected_list+=("$p")
          remaining_seats=$((remaining_seats - 1))
        else
          backup_list+=("$p")
        fi
        ;;
    esac
  done

  for p in codex gemini deepseek qwen grok muse claude vibe; do
    case "$forced_set" in
      *" $p "*)
        case "$selected_set" in
          *" $p "*) ;;
          *)
            selected_set="${selected_set}${p} "
            selected_list+=("$p")
            ;;
        esac
        ;;
    esac
  done

  if [ "$explicit_backups" -eq 1 ]; then
    backup_list=()
    for p in ${explicit_backup_list[@]+"${explicit_backup_list[@]}"}; do
      case "$selected_set" in
        *" $p "*) continue ;;
      esac
      backup_list+=("$p")
    done
  fi
  local active_or_backup=" $selected_set"
  for p in ${backup_list[@]+"${backup_list[@]}"}; do
    active_or_backup="${active_or_backup}${p} "
  done

  for p in codex gemini deepseek qwen grok muse claude vibe; do
    upper="${p^^}"
    case "$selected_set" in
      *" $p "*) export "TRIBUNAL_${upper}=on" ;;
      *) export "TRIBUNAL_${upper}=off" ;;
    esac
    case "$active_or_backup" in
      *" $p "*)
        model_var="TRIBUNAL_${upper}_MODEL"
        effort_var="TRIBUNAL_${upper}_EFFORT"
        row_model="${row_models[$p]:-}"
        row_effort="${row_efforts[$p]:-}"
        if [ -n "${!model_var:-}" ]; then
          export "$model_var=${!model_var}"
        elif [ -n "$row_model" ]; then
          export "$model_var=$row_model"
        fi
        if [ "$p" = vibe ]; then
          local vibe_route="" v_alias="" v_key="" v_backend="" v_catalog="" vibe_eff="" row_eff_hint=""
          if [ -z "${!effort_var+x}" ] && [ "$effective_tier" = T2 ] && [ -n "${!model_var:-}" ] && [ "${!model_var}" != "$row_model" ]; then
            row_eff_hint="$(tribunal_vibe_effort_hint "$row_effort")"
            vibe_route="$(
              tribunal_vibe_scrub_env
              tribunal_vibe_normalize_home
              mmo_vibe_require_free_route_info "${!model_var}" "$(git rev-parse --show-toplevel 2>/dev/null || true)" "$row_eff_hint" 2>/dev/null || true
            )"
            { IFS= read -r v_alias || true; IFS= read -r v_key || true; IFS= read -r v_backend || true; IFS= read -r v_catalog || true; } <<< "$vibe_route"
          fi
          vibe_eff="$(tribunal_vibe_effective_effort "$effective_tier" "$row_model" "$row_effort" "${!model_var:-}" "$v_alias" "$v_key" "$v_backend" "$v_catalog")"
          if [ -n "$vibe_eff" ]; then
            export "$effort_var=$vibe_eff"
          else
            unset "$effort_var"
          fi
        elif [ -n "${!effort_var+x}" ]; then
          if [ -n "${!effort_var}" ] && [ "${!effort_var}" != "-" ]; then
            export "$effort_var=${!effort_var}"
          else
            unset "$effort_var"
          fi
        elif [ -n "$row_effort" ] && [ "$row_effort" != "-" ]; then
          export "$effort_var=$row_effort"
        fi
        ;;
    esac
  done

  local panel_json="[]"
  for p in ${selected_list[@]+"${selected_list[@]}"}; do
    upper="${p^^}"
    model_var="TRIBUNAL_${upper}_MODEL"
    effort_var="TRIBUNAL_${upper}_EFFORT"
    eff_model="${!model_var:-${row_models[$p]:-default}}"
    eff_effort="${!effort_var:-}"
    [ "$eff_effort" != "-" ] || eff_effort=""
    panel_json="$(printf '%s' "$panel_json" | jq -c \
      --arg provider "$p" --arg model "$eff_model" --arg effort "$eff_effort" \
      '. + [{provider:$provider,model:$model,effort:(if $effort == "" then null else $effort end)}]')"
  done

  TRIBUNAL_EXPLICIT_OFF="$explicit_off"
  TRIBUNAL_SELECTED_PANEL_SIZE="$panel_size"
  TRIBUNAL_SELECTED_PANEL_JSON="$panel_json"
  if [ "${#backup_list[@]}" -gt 0 ]; then
    TRIBUNAL_SELECTED_BACKUPS="$(printf '%s\n' "${backup_list[@]}")"
  else
    TRIBUNAL_SELECTED_BACKUPS=""
  fi
  export TRIBUNAL_PANEL_SELECTED=1
}
