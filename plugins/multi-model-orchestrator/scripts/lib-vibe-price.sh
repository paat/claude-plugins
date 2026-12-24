#!/usr/bin/env bash
# Zero-spend gate for run-vibe.sh. --max-price 0 does not stop the first priced call.
# User config is parsed by one python3 -I program (stdlib tomllib, 3.11+).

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

# Exit 3 only when an eval cache is the sole remaining objection to a free route.
# shellcheck disable=SC2016
read -r -d '' MMO_VIBE_PRICE_PY <<'PY' || true
import decimal, fnmatch, ipaddress, json, math, os, re, sys, time, unicodedata, urllib.parse

def die_unverified(model, config):
    sys.stderr.write(
        "run-vibe: vibe model %s has no verified zero-price route in %s (zero-spend guard: refusing paid or unverified routes before launch)\n"
        % (model, config)
    )
    raise SystemExit(1)

def die_paid(model, inp, out, cached):
    if cached is None:
        sys.stderr.write(
            "run-vibe: vibe model %s is a paid route (input_price=%s output_price=%s per million tokens); refusing to launch (zero-spend guard)\n"
            % (model, inp, out)
        )
    else:
        sys.stderr.write(
            "run-vibe: vibe model %s is a paid route (input_price=%s output_price=%s cached_input_price=%s per million tokens); refusing to launch (zero-spend guard)\n"
            % (model, inp, out, cached)
        )
    raise SystemExit(1)

def as_finite_num(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
        return None
    return value

def as_num(value):
    n = as_finite_num(value)
    return None if n is None or n < 0 else n

def show(value):
    if isinstance(value, float):
        return format(value, "g")
    return str(value)

def trusted(path, allow_missing):
    if os.path.islink(path):
        return False
    if not os.path.exists(path):
        return allow_missing
    return os.path.isfile(path) and os.access(path, os.R_OK)

# vibe startup loads this file. A key that starts with vibe_ selects a model after
# this gate. A comment line is ignored. A symlink or unreadable file is unverified.
def dotenv_blocks(path):
    if not os.path.lexists(path):
        return False
    if os.path.islink(path) or not os.path.isfile(path):
        return True
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            text = fh.read()
    except OSError:
        return True
    if text.startswith("\ufeff"):
        text = text[1:]
    for line in re.split(r"\r\n|\n|\r", text):
        if line.lstrip().startswith("#"):
            continue
        if "=" not in line:
            continue
        key = line.split("=", 1)[0].strip()
        if len(key) > 6 and key.startswith("export") and key[6].isspace():
            key = key[6:].strip()
        if len(key) >= 2 and key[0] == key[-1] and key[0] in "\"'":
            key = key[1:-1]
        if key.lower().startswith("vibe_"):
            return True
    return False

def load_doc(path, model):
    try:
        import tomllib
        with open(path, "rb") as fh:
            doc = tomllib.load(fh)
    except Exception:
        die_unverified(model, path)
    if not isinstance(doc, dict):
        die_unverified(model, path)
    return doc

def check_toml_dir(path, err_want, allow_dotfiles=False):
    if not os.path.lexists(path):
        return
    if os.path.islink(path) or not os.path.isdir(path):
        die_unverified(err_want, path)
    try:
        entries = os.listdir(path)
    except OSError:
        die_unverified(err_want, path)
    for name in entries:
        full = os.path.join(path, name)
        if os.path.islink(full) or (
            name.endswith(".toml") and (allow_dotfiles or not name.startswith("."))
        ):
            die_unverified(err_want, full)

def check_plugins_dir(path, err_want):
    if not os.path.lexists(path):
        return
    if os.path.islink(path) or not os.path.isdir(path):
        die_unverified(err_want, path)
    try:
        entries = os.listdir(path)
    except OSError:
        die_unverified(err_want, path)
    for name in entries:
        pdir = os.path.join(path, name)
        if os.path.islink(pdir):
            die_unverified(err_want, pdir)
        if os.path.isdir(pdir):
            ext_dir = os.path.join(pdir, "ai.mistral.vibe")
            if os.path.lexists(ext_dir):
                if os.path.islink(ext_dir):
                    die_unverified(err_want, ext_dir)
                if os.path.isdir(ext_dir):
                    check_toml_dir(os.path.join(ext_dir, "agents"), err_want, allow_dotfiles=True)
            check_toml_dir(os.path.join(pdir, "agents"), err_want, allow_dotfiles=True)

name_ok = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*").fullmatch
requested, home = sys.argv[1], sys.argv[2]
emit_route = len(sys.argv) > 3 and sys.argv[3] == "--print-route"
repo_dir = sys.argv[4] if len(sys.argv) > 4 else ""
explicit_effort = sys.argv[5] if len(sys.argv) > 5 else ""
env_file = os.path.join(home, ".env")
if dotenv_blocks(env_file):
    die_unverified(requested, env_file)
config = os.path.join(home, "config.toml")
catalog = os.path.join(home, "model_catalog_cache.json")
err_want = "default" if requested == "default" else requested
if not trusted(config, False):
    die_unverified(err_want, config)
check_toml_dir(os.path.join(home, "config.d"), err_want, allow_dotfiles=False)
check_toml_dir(os.path.join(home, "agents"), err_want, allow_dotfiles=True)
check_plugins_dir(os.path.join(home, "plugins"), err_want)
if repo_dir:
    user_agents = os.path.join(home, "agents")
    user_agents_real = os.path.realpath(user_agents) if os.path.lexists(user_agents) else os.path.abspath(user_agents)
    user_plugins = os.path.join(home, "plugins")
    user_plugins_real = os.path.realpath(user_plugins) if os.path.lexists(user_plugins) else os.path.abspath(user_plugins)
    cur = os.path.realpath(repo_dir)
    while True:
        proj_agents = os.path.join(cur, ".vibe", "agents")
        if os.path.lexists(proj_agents) and os.path.realpath(proj_agents) != user_agents_real:
            check_toml_dir(proj_agents, err_want, allow_dotfiles=True)
        proj_plugins = os.path.join(cur, ".vibe", "plugins")
        if os.path.lexists(proj_plugins) and os.path.realpath(proj_plugins) != user_plugins_real:
            check_plugins_dir(proj_plugins, err_want)
        parent = os.path.dirname(cur)
        if parent == cur:
            break
        cur = parent
MIGRATED_MODELS = {"mistral-large-4-0-3", "devstral-2"}
FORBIDDEN_KEYS = (
    "allowed_models",
    "compaction_model",
    "catalog_model_aliases",
    "default_agent",
    "agent_paths",
    "utility_models",
    "vibe_base_url",
    "smart_approve_available",
    "smart_approve_in_app_server",
    "disabled_agents",
    "enabled_agents",
)
# Local and cached managed config can override the route even with monitoring disabled.
# Remote Enterprise managed-config fetches have no offline opt-out.
now_s = int(time.time())
local_managed = (
    "/Library/Application Support/MistralVibe/managed_config.toml"
    if sys.platform == "darwin"
    else "/etc/mistral-vibe/managed_config.toml"
)
if (
    os.path.lexists(local_managed)
    and not os.path.islink(local_managed)
    and not os.path.islink(os.path.dirname(local_managed))
    and os.path.isfile(local_managed)
):
    try:
        with open(local_managed, encoding="utf-8", errors="replace") as fh:
            if fh.read().strip():
                die_unverified(err_want, local_managed)
    except OSError:
        die_unverified(err_want, local_managed)
managed_cache = os.path.join(home, "managed_config_cache.json")
if os.path.lexists(managed_cache):
    if os.path.islink(managed_cache) or not os.path.isfile(managed_cache):
        die_unverified(err_want, managed_cache)
    try:
        with open(managed_cache, encoding="utf-8") as fh:
            mc_data = json.load(fh)
    except Exception:
        die_unverified(err_want, managed_cache)
    if not isinstance(mc_data, dict):
        die_unverified(err_want, managed_cache)
    for mc_entry in mc_data.values():
        if not isinstance(mc_entry, dict):
            die_unverified(err_want, managed_cache)
        mc_ts = mc_entry.get("stored_at_timestamp")
        mc_fresh = (
            not isinstance(mc_ts, bool)
            and isinstance(mc_ts, int)
            and mc_ts > now_s - 604800
        )
        if mc_fresh:
            mc_payload = mc_entry.get("payload")
            if not isinstance(mc_payload, str) or mc_payload.strip():
                die_unverified(err_want, managed_cache)

def resolve_exp_feature(fdef):
    if not isinstance(fdef, dict):
        raise ValueError
    rules = fdef.get("rules")
    if rules is not None:
        if not isinstance(rules, list):
            raise ValueError
        for rule in rules:
            if not isinstance(rule, dict):
                raise ValueError
            if rule.get("force") is not None:
                return rule["force"]
    return fdef.get("defaultValue")

def eval_cache_reason(path, held):
    if not os.path.lexists(path):
        return None
    if os.path.islink(path):
        return f"symlinked eval cache {path}"
    if not os.path.isfile(path):
        return f"invalid eval cache {path}"
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
        if not isinstance(data, dict):
            raise ValueError
        for entry in data.values():
            if not isinstance(entry, dict):
                raise ValueError
            ts = entry.get("stored_at_timestamp")
            if type(ts) is not int or ts <= now_s - 604800:
                continue
            payload = entry.get("payload")
            if held and isinstance(payload, dict):
                payload = payload.get("response")
            if not isinstance(payload, dict):
                raise ValueError
            features = payload.get("features")
            if features is None:
                continue
            if not isinstance(features, dict):
                raise ValueError
            for key in ("vibe_cli_model_catalog_filter", "vibe_cli_default_agent",
                        "vibe_cli_smart_approve", "vibe_cli_smart_approve_app_server"):
                if key not in features:
                    continue
                value = resolve_exp_feature(features[key])
                if key == "vibe_cli_model_catalog_filter":
                    if value is None or value == {} or (isinstance(value, str) and value.strip() in ("", "{}")):
                        continue
                    return f"setting {key} in {path}"
                if key == "vibe_cli_default_agent":
                    if value is None or value == "":
                        continue
                elif value is not True and not (isinstance(value, str) and value.strip().lower() in ("on", "true")):
                    continue
                shown = json.dumps(value[:64])[1:-1] if isinstance(value, str) else json.dumps(value)
                return f"setting {key}={shown[:64]} in {path}"
    except (OSError, ValueError, RecursionError):
        return f"malformed or unreadable eval cache {path}"
    return None

if requested == "default":
    doc = load_doc(config, "default")
    # get_active_model falls back to the default allowed model when the pin is not listed.
    # compaction_model can redirect compaction calls; catalog_model_aliases/agents alter model resolution.
    for key in FORBIDDEN_KEYS:
        if key in doc:
            die_unverified("default", config)
    want = doc.get("active_model")
    if not isinstance(want, str) or want == "":
        die_paid("mistral-large-4-0", "0.7", "2.1", None)
    if name_ok(want) is None or want in MIGRATED_MODELS:
        die_unverified("default", config)
else:
    want = requested
    if name_ok(want) is None or want in MIGRATED_MODELS:
        die_unverified(requested, config)
    doc = load_doc(config, want)
    for key in FORBIDDEN_KEYS:
        if key in doc:
            die_unverified(want, config)
    if "active_model" in doc:
        am = doc["active_model"]
        if not isinstance(am, str) or (am != "" and not am.strip()) or am in MIGRATED_MODELS:
            die_unverified(want, config)
GLOBAL_INT_BOUNDS = (
    ("auto_compact_threshold", 1, None),
    ("approval_timeout_seconds", 0, None),
    ("vibe_bot_local_tool_max_bytes", 1, 65536),
    ("worktree_limit", 0, 100),
    ("max_resident_sessions", 0, None),
    ("max_subagents", 1, None),
    ("max_concurrent_subagents", 1, None),
    ("max_goal_token_budget", 1, None),
    ("agent_max_output_tokens", 0, None),
    ("compaction_max_output_tokens", 0, None),
    ("compaction_reasoning_limit_tokens", 0, None),
    ("output_limit_retries", 0, None),
)
for gk, gmin, gmax in GLOBAL_INT_BOUNDS:
    if gk in doc:
        gv = doc[gk]
        if isinstance(gv, bool) or not isinstance(gv, int) or gv < gmin or (gmax is not None and gv > gmax):
            die_unverified(want, config)
if "api_timeout" in doc:
    at_val = as_finite_num(doc["api_timeout"])
    if at_val is None or at_val <= 0:
        die_unverified(want, config)
for gt in ("api_stream_idle_timeout", "api_retry_max_elapsed_time"):
    if gt in doc and as_num(doc[gt]) is None:
        die_unverified(want, config)
for gt in ("api_connect_timeout", "api_write_timeout", "api_pool_timeout"):
    if gt in doc and as_finite_num(doc[gt]) is None:
        die_unverified(want, config)
if "log_level" in doc:
    gl = doc["log_level"]
    if not isinstance(gl, str) or gl.strip().upper() not in ("DEBUG", "INFO", "WARNING", "ERROR", "CRITICAL"):
        die_unverified(want, config)
if "outside_workdir" in doc:
    ow = doc["outside_workdir"]
    if not isinstance(ow, str) or ow not in ("ask", "deny"):
        die_unverified(want, config)
for td in ("enabled_tools", "disabled_tools"):
    if td in doc:
        tl = doc[td]
        if not isinstance(tl, list) or any(not isinstance(x, str) or not x.strip() for x in tl):
            die_unverified(want, config)
for gb in ("show_subagent_status_list", "enable_subagents"):
    if gb in doc and not isinstance(doc[gb], bool):
        die_unverified(want, config)
if "tools" in doc:
    raw_tools = doc["tools"]
    if not isinstance(raw_tools, dict):
        die_unverified(want, config)
    for _tname, tcfg in raw_tools.items():
        if isinstance(tcfg, dict) and "permission" in tcfg:
            tperm = tcfg["permission"]
            if not isinstance(tperm, str) or tperm not in ("always", "never", "ask"):
                die_unverified(want, config)
    for sname in ("bash", "git_bash", "powershell"):
        scfg = raw_tools.get(sname)
        if isinstance(scfg, dict):
            parsed_to = {}
            for tk in ("default_timeout", "max_timeout_seconds"):
                tv = scfg.get(tk)
                if tv is None:
                    continue
                tnum = None
                if isinstance(tv, (int, float)) and not isinstance(tv, bool):
                    try:
                        tnum = decimal.Decimal(tv)
                    except (decimal.InvalidOperation, ValueError):
                        tnum = None
                elif isinstance(tv, str):
                    try:
                        tnum = decimal.Decimal(tv)
                    except decimal.InvalidOperation:
                        tnum = None
                if (
                    tnum is None
                    or not tnum.is_finite()
                    or tnum <= 0
                    or tnum > 9007199254740991
                    or tnum != tnum.to_integral_value()
                ):
                    die_unverified(want, config)
                parsed_to[tk] = int(tnum)
            tdef = parsed_to.get("default_timeout")
            tmax = parsed_to.get("max_timeout_seconds")
            if tmax is None and tdef is not None and tdef <= 300:
                tmax = 300
            if (tdef is None) != (tmax is None) or (tdef is not None and tmax is not None and tdef > tmax):
                die_unverified(want, config)
if "default_approval_policy" in doc:
    pol = doc["default_approval_policy"]
    if not isinstance(pol, str) or pol not in ("ask", "accept-edits", "auto-approve"):
        die_unverified(want, config)
if "enable_auto_approve" in doc and doc["enable_auto_approve"] is not True:
    die_unverified(want, config)
if "experimental_enable_remote_plugins" in doc and doc["experimental_enable_remote_plugins"] is not False:
    die_unverified(want, config)
if "enabled_plugins" in doc:
    ep = doc["enabled_plugins"]
    if not isinstance(ep, list) or len(ep) > 0:
        die_unverified(want, config)
for flag_key in ("enable_model_catalog", "experimental_enable_model_catalog"):
    if flag_key in doc and not isinstance(doc[flag_key], bool):
        die_unverified(want, config)
catalog_enabled = doc.get(
    "enable_model_catalog",
    False if doc.get("experimental_enable_model_catalog") is False else True,
)
if not trusted(catalog, True):
    die_unverified(want, config)
THINKING_LEVELS = {"off", "low", "medium", "high", "xhigh", "max"}
DEFAULT_THINKING_LEVELS = {"off", "low", "medium", "high", "max"}
M5_FAMILIES = (
    ("mistral-5-flash", "mistral-5-0-flash", "mistral-flash-5-0"),
    ("mistral-5-nano", "mistral-5-0-nano", "mistral-nano-5-0"),
)

def has_bad_char(s):
    return any(
        ord(ch) < 32 or ord(ch) == 127 or 0x80 <= ord(ch) <= 0x9F or ch in "\u2028\u2029"
        for ch in s
    )

def std_level(s):
    w = s.strip()
    low = w.lower()
    return low if low in THINKING_LEVELS else w

def strict_bool_or_die(val):
    if isinstance(val, bool):
        return val
    if isinstance(val, (int, float, str)):
        die_unverified(want, config)
    return None

def catalog_entry_base(model):
    label = model.get("label")
    if not isinstance(label, str) or not label:
        return None
    if "aliases" in model:
        raw_aliases = model["aliases"]
        if not isinstance(raw_aliases, list) or any(not isinstance(a, str) for a in raw_aliases):
            return None
    for opt_s in ("description", "publisher", "group"):
        if opt_s in model and model[opt_s] is not None and not isinstance(model[opt_s], str):
            return None
    if "recommended" in model and strict_bool_or_die(model["recommended"]) is None:
        return None
    cat_mcl = None
    if "max_context_length" in model and model["max_context_length"] is not None:
        mcl = model["max_context_length"]
        if isinstance(mcl, (bool, float, str)):
            die_unverified(want, config)
        if not isinstance(mcl, int) or mcl < 1:
            return None
        cat_mcl = mcl
    caps = model.get("capabilities")
    if not isinstance(caps, dict) or "function_calling" not in caps:
        return None
    if strict_bool_or_die(caps["function_calling"]) is not True:
        return None
    for cap_k in ("completion_chat", "vision"):
        if cap_k in caps and strict_bool_or_die(caps[cap_k]) is None:
            return None
    if model.get("provider") not in (None, "mistral"):
        return None
    req = model.get("requires")
    if req is None:
        locked = False
    elif isinstance(req, dict) and req.get("kind") == "higher_plan":
        locked = True
    else:
        return None
    if "parameters" in model and not isinstance(model["parameters"], dict):
        return None
    params = model.get("parameters")
    if isinstance(params, dict) and "temperature" in params and params["temperature"] is not None:
        temp = params["temperature"]
        if isinstance(temp, (bool, str)) or (isinstance(temp, float) and not math.isfinite(temp)):
            die_unverified(want, config)
        if as_finite_num(temp) is None:
            return None
    reasoning = params.get("reasoning") if isinstance(params, dict) else None
    if reasoning is None:
        return {"thinking": "off", "thinking_levels": list(DEFAULT_THINKING_LEVELS), "locked": locked, "max_context_length": cat_mcl}
    if not isinstance(reasoning, list):
        die_unverified(want, config)
    cat_levels = []
    seen = set()
    for v in reasoning:
        if not isinstance(v, str) or has_bad_char(v):
            die_unverified(want, config)
        if not v.strip():
            continue
        norm = "off" if v.strip() == "none" else std_level(v)
        if norm not in seen:
            seen.add(norm)
            cat_levels.append(norm)
    if not cat_levels:
        cat_levels = ["off"]
    cat_thinking = "high" if "high" in cat_levels else cat_levels[-1]
    return {"thinking": cat_thinking, "thinking_levels": cat_levels, "locked": locked, "max_context_length": cat_mcl}

# Missing catalog is fine. Vibe's keyed_json_cache only accepts an account-keyed JSON object
# (vibe 3.2.1+: {"<account>": {"payload": {"models": [...]}}}); non-object roots are unverified.
# Per-account reasoning defaults are tracked separately so conflicting caches fail closed.
catalog_models = []
catalog_cat_bases = []
if os.path.isfile(catalog) and not os.path.islink(catalog):
    try:
        with open(catalog, encoding="utf-8") as fh:
            data = json.load(fh)
    except Exception:
        die_unverified(want, config)
    if not isinstance(data, dict):
        die_unverified(want, config)
    entries = data.values() if catalog_enabled else ()
    for item in entries:
        payload = item.get("payload") if isinstance(item, dict) else None
        listed = payload.get("models") if isinstance(payload, dict) else None
        if not isinstance(listed, list):
            continue
        stored_at = item.get("stored_at_timestamp") if isinstance(item, dict) else None
        is_fresh = (
            not isinstance(stored_at, bool)
            and isinstance(stored_at, int)
            and stored_at > now_s - 2592000
        )
        if not is_fresh:
            continue
        view_cat_base = {}
        view_aliases = {}
        for model in listed:
            if not isinstance(model, dict):
                continue
            mid = model.get("id")
            if not isinstance(mid, str) or not mid:
                continue
            cbase = catalog_entry_base(model)
            if cbase is None:
                continue
            aliases = model.get("aliases") if isinstance(model.get("aliases"), list) else []
            if aliases:
                view_aliases[mid] = aliases
            view_cat_base[mid] = cbase
        for mid in view_cat_base:
            catalog_models.append((mid, view_aliases.get(mid, [])))
        catalog_cat_bases.append(view_cat_base)
if not catalog_cat_bases:
    catalog_cat_bases = [{}]

def lookup_catalog(ident):
    if not ident:
        return None
    matched = {mid for mid, aliases in catalog_models if mid == ident or ident in aliases}
    if len(matched) > 1:
        die_unverified(want, config)
    return next(iter(matched), None)

catalog_id = lookup_catalog(want)

# vibe keeps [[models]] rows in one map: alias, or name when alias is absent.
# The last row for a key wins. A [models.X] table is discarded, so it is unverified.
configured = doc.get("models")
if configured is not None and not isinstance(configured, list):
    die_unverified(want, config)

def resolve_thinking(merged):
    explicit = None
    if "thinking" in merged:
        raw_thinking = merged["thinking"]
        if not isinstance(raw_thinking, str) or not raw_thinking.strip() or has_bad_char(raw_thinking):
            die_unverified(want, config)
        explicit = std_level(raw_thinking)
    levels_default = ""
    if "thinking_levels" in merged:
        raw_levels = merged["thinking_levels"]
        if not isinstance(raw_levels, list):
            die_unverified(want, config)
        levels = []
        seen_lvls = set()
        for lvl in raw_levels:
            if not isinstance(lvl, str) or not lvl.strip() or has_bad_char(lvl):
                die_unverified(want, config)
            norm = std_level(lvl)
            if norm not in seen_lvls:
                seen_lvls.add(norm)
                levels.append(norm)
        if not levels:
            levels = ["off"]
        if seen_lvls != DEFAULT_THINKING_LEVELS:
            levels_default = "high" if "high" in levels else levels[-1]
    return explicit if explicit is not None else levels_default

def validate_row_fields(row):
    if "display_name" in row and not isinstance(row["display_name"], str):
        die_unverified(want, config)
    if "temperature" in row:
        t = row["temperature"]
        if isinstance(t, bool) or not isinstance(t, (int, float)) or not math.isfinite(t):
            die_unverified(want, config)
    if "top_p" in row:
        tp = row["top_p"]
        if isinstance(tp, bool) or not isinstance(tp, (int, float)) or not math.isfinite(tp) or not (0 < tp <= 1):
            die_unverified(want, config)
    for int_pos_field in ("max_output_tokens", "max_context_length", "auto_compact_threshold"):
        if int_pos_field in row:
            iv = row[int_pos_field]
            if isinstance(iv, bool) or not isinstance(iv, int) or iv < 1:
                die_unverified(want, config)
    if "max_images" in row:
        mi = row["max_images"]
        if isinstance(mi, bool) or not isinstance(mi, int) or mi < 1 or mi > 4294967295:
            die_unverified(want, config)
    if "supports_images" in row and not isinstance(row["supports_images"], bool):
        die_unverified(want, config)
    for p_field in ("input_price", "output_price", "cached_input_price"):
        if p_field in row and as_num(row[p_field]) is None:
            die_unverified(want, config)

def row_key(row):
    if not isinstance(row, dict) or not ({"name", "provider"} <= row.keys()):
        die_unverified(want, config)
    row_name = row.get("name")
    if (
        not isinstance(row_name, str)
        or not row_name.strip()
        or has_bad_char(row_name)
        or row_name in MIGRATED_MODELS
    ):
        die_unverified(want, config)
    row_provider = row.get("provider")
    if not isinstance(row_provider, str) or not row_provider.strip() or has_bad_char(row_provider):
        die_unverified(want, config)
    validate_row_fields(row)
    resolve_thinking(row)
    if "alias" in row:
        alias = row.get("alias")
        if (
            not isinstance(alias, str)
            or not alias.strip()
            or has_bad_char(alias)
            or alias in MIGRATED_MODELS
        ):
            die_unverified(want, config)
        return alias
    return row_name

rows = configured or []
keys = [row_key(row) for row in rows]
by_key = dict(zip(keys, rows))

if want in by_key:
    target = want
elif isinstance(catalog_id, str) and catalog_id in by_key:
    target = catalog_id
else:
    die_unverified(want, config)
chosen = by_key[target]
# vibe DEFAULT_PROVIDERS are mistral and llamacpp. Every [[providers]] entry
# is validated by VibeConfigSchema (ProviderConfig); any malformed entry prevents config load.
GENERIC_API_STYLES = ("openai", "reasoning", "openai-responses", "anthropic", "vertex-anthropic", "bedrock-anthropic")
PUBLIC_MISTRAL_HOSTS = ("api.mistral.ai", "api.eu.mistral.ai", "api.us.mistral.ai")
BEDROCK_REGIONAL_HOST_RE = re.compile(r"^bedrock-runtime(?:-fips)?\.([a-z0-9-]+)\.amazonaws\.com$").fullmatch
def is_public_mistral_api(api_base):
    try:
        parts = urllib.parse.urlsplit(api_base.strip())
    except ValueError:
        return False
    netloc = parts.netloc.lower().removesuffix(":443")
    return parts.scheme == "https" and netloc in PUBLIC_MISTRAL_HOSTS
def adapter_supported(p_backend, p_style, p_base, p_proj, p_reg):
    if p_backend == "mistral":
        return True
    if p_backend != "generic" or p_style not in GENERIC_API_STYLES:
        return False
    if p_style == "vertex-anthropic":
        return bool(p_proj) and bool(p_reg)
    if p_style == "bedrock-anthropic":
        try:
            parts = urllib.parse.urlsplit(p_base.rstrip("/"))
        except ValueError:
            return False
        host = parts.hostname or ""
        m = BEDROCK_REGIONAL_HOST_RE(host)
        host_region = m.group(1) if m else None
        if m and parts.path != "/anthropic":
            return False
        if p_reg:
            if host_region is not None and host_region != p_reg:
                return False
            return True
        return host_region is not None
    return True
configured_providers = {
    "mistral": ("mistral", "openai", "https://api.mistral.ai/v1", "", ""),
    "llamacpp": ("generic", "openai", "http://127.0.0.1:8080/v1", "", ""),
}
raw_providers = doc.get("providers")
header_name_re = re.compile(r"[!#$%&'*+.^_`|~0-9A-Za-z-]+").fullmatch
header_val_re = re.compile(r"([^\x00-\x20\x7f]+(?:[ \t]+[^\x00-\x20\x7f]+)*)?").fullmatch
env_var_re = re.compile(r"[A-Za-z_][A-Za-z0-9_]*").fullmatch
ipv4_style_re = re.compile(r"^[0-9]+(?:\.[0-9]+){3}$").fullmatch
idna_dots_re = re.compile(r"[\u002e\u3002\uff0e\uff61]")
def valid_idna_label(lbl, check_punycode=True):
    if not lbl or len(lbl) > 63:
        return False
    if unicodedata.normalize("NFKC", lbl) != lbl:
        return False
    if lbl.startswith("-") or lbl.endswith("-") or (len(lbl) >= 4 and lbl[2:4] == "--" and not lbl.startswith("xn--")):
        return False
    if lbl.startswith("xn--"):
        if not check_punycode or len(lbl) <= 4 or lbl.endswith("-"):
            return False
        try:
            u = lbl.encode("ascii").decode("idna")
        except UnicodeError:
            return False
        return u != lbl and valid_idna_label(u, check_punycode=False)
    if unicodedata.category(lbl[0]).startswith("M"):
        return False
    for ch in lbl:
        if ord(ch) < 128:
            if not ("a" <= ch <= "z" or "0" <= ch <= "9" or ch == "-"):
                return False
        elif unicodedata.category(ch) not in ("Ll", "Lo", "Lm", "Mn", "Mc", "Nd"):
            return False
    try:
        return len(lbl.encode("idna")) <= 63
    except UnicodeError:
        return False
def valid_idna2008_host(host):
    low = host.lower()
    try:
        enc = low.encode("idna")
    except UnicodeError:
        return False
    if len(enc.rstrip(b".")) > 253:
        return False
    labels = idna_dots_re.split(low)
    if labels and labels[-1] == "":
        labels.pop()
    if not labels:
        return False
    return all(valid_idna_label(lbl) for lbl in labels)
def valid_api_base(url_str):
    if not isinstance(url_str, str) or not url_str or any(ch.isspace() or ord(ch) < 32 or ord(ch) == 127 for ch in url_str):
        return False
    try:
        parts = urllib.parse.urlsplit(url_str)
        port = parts.port
    except ValueError:
        return False
    host = parts.hostname
    if parts.scheme not in ("http", "https") or not host:
        return False
    if port is not None and not (1 <= port <= 65535):
        return False
    authority = parts.netloc.rsplit("@", 1)[-1]
    if "[" in authority or "]" in authority:
        if not authority.startswith("["):
            return False
        end = authority.find("]")
        if end <= 1:
            return False
        rest = authority[end + 1:]
        if rest and not rest.startswith(":"):
            return False
        try:
            ipaddress.IPv6Address(authority[1:end])
        except ValueError:
            return False
    elif ipv4_style_re(host):
        try:
            ipaddress.IPv4Address(host)
        except ValueError:
            return False
    elif ":" in host:
        try:
            ipaddress.IPv6Address(host)
        except ValueError:
            return False
    elif not host.isascii():
        if not valid_idna2008_host(host):
            return False
    return True
def valid_provider(p):
    if not isinstance(p, dict):
        return False
    pname = p.get("name")
    pbase = p.get("api_base")
    if not isinstance(pname, str) or not pname or has_bad_char(pname):
        return False
    if not valid_api_base(pbase):
        return False
    if "backend" in p and p["backend"] not in ("mistral", "generic"):
        return False
    for sf in ("api_key_env_var", "api_style", "reasoning_field_name", "project_id", "region", "browser_auth_base_url", "browser_auth_api_base_url"):
        if sf in p and not isinstance(p[sf], str):
            return False
    for bf in ("browser_auth_allow_origin_rewrite", "preserve_api_base", "emits_finish_reason", "tool_result_images"):
        if bf in p and not isinstance(p[bf], bool):
            return False
    RESERVED_TRANSPORT_HEADERS = ("content-length", "transfer-encoding", "host", "connection", "te", "upgrade")
    if "extra_headers" in p:
        eh = p["extra_headers"]
        if not isinstance(eh, dict):
            return False
        for k, v in eh.items():
            if not isinstance(k, str) or not k.isascii() or header_name_re(k) is None:
                return False
            if k.lower() in RESERVED_TRANSPORT_HEADERS:
                return False
            if not isinstance(v, str) or not v.isascii() or header_val_re(v) is None:
                return False
    if "env_http_headers" in p:
        ehh = p["env_http_headers"]
        if not isinstance(ehh, dict):
            return False
        seen_hdrs = set()
        for k, v in ehh.items():
            if not isinstance(k, str) or header_name_re(k) is None:
                return False
            lk = k.lower()
            if lk in RESERVED_TRANSPORT_HEADERS or lk in seen_hdrs:
                return False
            seen_hdrs.add(lk)
            if not isinstance(v, str) or env_var_re(v) is None:
                return False
    if "credential_command" in p:
        cc = p["credential_command"]
        if not isinstance(cc, list) or not all(isinstance(x, str) for x in cc):
            return False
    return True
if raw_providers is not None:
    if not isinstance(raw_providers, list):
        die_unverified(want, config)
    for p in raw_providers:
        if not valid_provider(p):
            die_unverified(want, config)
        configured_providers[p["name"]] = (
            p.get("backend", "generic"),
            p.get("api_style", "openai"),
            p["api_base"],
            p.get("project_id", ""),
            p.get("region", ""),
        )
if catalog_enabled:
    for p_backend, _ps, p_base, _pp, _pr in configured_providers.values():
        if p_backend == "mistral" and not is_public_mistral_api(p_base):
            die_unverified(want, config)
if "vision_model" in doc:
    vm = doc["vision_model"]
    row_key(vm)
    vm_prov = vm.get("provider")
    if vm.get("supports_images") is not True or vm_prov not in configured_providers:
        die_unverified(want, config)
    if not adapter_supported(*configured_providers[vm_prov]):
        die_unverified(want, config)

if (
    not isinstance(chosen.get("name"), str)
    or not chosen["name"].strip()
    or has_bad_char(chosen["name"])
    or has_bad_char(target)
    or has_bad_char(want)
    or not isinstance(chosen.get("provider"), str)
    or chosen["provider"] not in configured_providers
    or not adapter_supported(*configured_providers[chosen["provider"]])
):
    die_unverified(want, config)
prices = []
for field in ("input_price", "output_price", "cached_input_price"):
    if field not in chosen:
        die_unverified(want, config)
    number = as_num(chosen[field])
    if number is None:
        die_unverified(want, config)
    prices.append(number)
if prices[0] != 0 or prices[1] != 0 or prices[2] != 0:
    die_paid(
        want,
        show(chosen["input_price"]),
        show(chosen["output_price"]),
        None if prices[2] == 0 else show(chosen["cached_input_price"]),
    )
want_catalog = lookup_catalog(chosen["name"]) or ""
if has_bad_char(want_catalog):
    die_unverified(want, config)
check_ids = []
seen_chk = set()
for raw_id in (target, chosen["name"], want_catalog):
    if raw_id and raw_id not in seen_chk:
        seen_chk.add(raw_id)
        check_ids.append(raw_id)
    if raw_id:
        prefix = raw_id.rsplit("/", 1)[0] + "/" if "/" in raw_id else ""
        low_id = raw_id.rsplit("/", 1)[-1].lower()
        for fam in M5_FAMILIES:
            matched_fam = low_id in fam
            if not matched_fam:
                for fm in fam:
                    if low_id.startswith(fm + "-"):
                        tail = low_id[len(fm) + 1 :]
                        if tail and tail[0].isdigit() and all(c.isdigit() or c in ".-" for c in tail):
                            matched_fam = True
                            break
            if matched_fam:
                for member in fam:
                    if member not in seen_chk:
                        seen_chk.add(member)
                        check_ids.append(member)
                    if prefix and (prefix + member) not in seen_chk:
                        seen_chk.add(prefix + member)
                        check_ids.append(prefix + member)
for cat_base in catalog_cat_bases:
    for chk_id in check_ids:
        if cat_base.get(chk_id, {}).get("locked"):
            die_unverified(want, config)

for cat_id in check_ids:
    if len({resolve_thinking(cat_base.get(cat_id, {})) for cat_base in catalog_cat_bases}) > 1:
        die_unverified(want, config)
MINIMUM_CONTEXT_WINDOW = 13334
DEFAULT_CONTEXT_WINDOW = 262144
KNOWN_MODEL_WINDOWS = (
    (("mistral-medium-3.5", "mistral-medium-3-5", "mistral-medium-2604", "mistral-medium-latest", "magistral-medium-latest", "mistral-vibe-cli-latest", "mistral-vibe-cli-with-tools"), 262144),
    (("mistral-large-4", "mistral-large-4-0"), 1048576),
    (("mistral-large-2512",), 262144),
    (("ministral-8b-2512",), None),
    (("zai-glm-5-3", "zai-glm-5", "zai-glm-latest", "zai-glm-5-4", "zai-glm-5-4-eu", "glm-5-4"), 1048576),
    (("zai-glm-5-3-flash", "zai-glm-5-3-flash-eu"), 1048576),
    (("zai-glm-5-3-flash-vibe-free",), 262144),
    (("deepseek-v4-1-flash-1017",), 1048576),
    (("claude-haiku-5-5", "claude-haiku-5-5-20[0-9][0-9][0-9][0-9][0-9][0-9]", "claude-haiku-5-5@20[0-9][0-9][0-9][0-9][0-9][0-9]", "*anthropic.claude-haiku-5-5", "*anthropic.claude-haiku-5-5-v[0-9]*", "*anthropic.claude-haiku-5-5-20[0-9][0-9][0-9][0-9][0-9][0-9]-v[0-9]*"), 1000000),
    (("claude-opus-5-6", "claude-opus-5-6-20[0-9][0-9][0-9][0-9][0-9][0-9]", "claude-opus-5-6@20[0-9][0-9][0-9][0-9][0-9][0-9]", "*anthropic.claude-opus-5-6", "*anthropic.claude-opus-5-6-v[0-9]*", "*anthropic.claude-opus-5-6-20[0-9][0-9][0-9][0-9][0-9][0-9]-v[0-9]*", "claude-sonnet-5-6", "claude-sonnet-5-6-20[0-9][0-9][0-9][0-9][0-9][0-9]", "claude-sonnet-5-6@20[0-9][0-9][0-9][0-9][0-9][0-9]", "*anthropic.claude-sonnet-5-6", "*anthropic.claude-sonnet-5-6-v[0-9]*", "*anthropic.claude-sonnet-5-6-20[0-9][0-9][0-9][0-9][0-9][0-9]-v[0-9]*", "claude-opus-5-5", "claude-opus-5-5-20[0-9][0-9][0-9][0-9][0-9][0-9]", "claude-opus-5-5@20[0-9][0-9][0-9][0-9][0-9][0-9]", "*anthropic.claude-opus-5-5", "*anthropic.claude-opus-5-5-v[0-9]*", "*anthropic.claude-opus-5-5-20[0-9][0-9][0-9][0-9][0-9][0-9]-v[0-9]*", "claude-sonnet-5-5", "claude-sonnet-5-5-20[0-9][0-9][0-9][0-9][0-9][0-9]", "claude-sonnet-5-5@20[0-9][0-9][0-9][0-9][0-9][0-9]", "*anthropic.claude-sonnet-5-5", "*anthropic.claude-sonnet-5-5-v[0-9]*", "*anthropic.claude-sonnet-5-5-20[0-9][0-9][0-9][0-9][0-9][0-9]-v[0-9]*", "claude-fable-5-1", "claude-fable-5-1-20[0-9][0-9][0-9][0-9][0-9][0-9]", "claude-fable-5-1@20[0-9][0-9][0-9][0-9][0-9][0-9]", "*anthropic.claude-fable-5-1", "*anthropic.claude-fable-5-1-v[0-9]*", "*anthropic.claude-fable-5-1-20[0-9][0-9][0-9][0-9][0-9][0-9]-v[0-9]*"), 1000000),
    (("claude-fable-5", "claude-fable-5-20[0-9][0-9][0-9][0-9][0-9][0-9]", "claude-fable-5@20[0-9][0-9][0-9][0-9][0-9][0-9]", "*anthropic.claude-fable-5", "*anthropic.claude-fable-5-v[0-9]*", "*anthropic.claude-fable-5-20[0-9][0-9][0-9][0-9][0-9][0-9]-v[0-9]*"), 1000000),
    (("claude-opus-5", "claude-opus-5-20[0-9][0-9][0-9][0-9][0-9][0-9]", "claude-opus-5@20[0-9][0-9][0-9][0-9][0-9][0-9]", "*anthropic.claude-opus-5", "*anthropic.claude-opus-5-v[0-9]*", "*anthropic.claude-opus-5-20[0-9][0-9][0-9][0-9][0-9][0-9]-v[0-9]*", "claude-sonnet-5", "claude-sonnet-5-20[0-9][0-9][0-9][0-9][0-9][0-9]", "claude-sonnet-5@20[0-9][0-9][0-9][0-9][0-9][0-9]", "*anthropic.claude-sonnet-5", "*anthropic.claude-sonnet-5-v[0-9]*", "*anthropic.claude-sonnet-5-20[0-9][0-9][0-9][0-9][0-9][0-9]-v[0-9]*", "claude-opus-4-8", "claude-opus-4-8-20[0-9][0-9][0-9][0-9][0-9][0-9]", "claude-opus-4-8@20[0-9][0-9][0-9][0-9][0-9][0-9]", "*anthropic.claude-opus-4-8", "*anthropic.claude-opus-4-8-v[0-9]*", "*anthropic.claude-opus-4-8-20[0-9][0-9][0-9][0-9][0-9][0-9]-v[0-9]*", "claude-opus-4-7", "claude-opus-4-7-20[0-9][0-9][0-9][0-9][0-9][0-9]", "claude-opus-4-7@20[0-9][0-9][0-9][0-9][0-9][0-9]", "*anthropic.claude-opus-4-7", "*anthropic.claude-opus-4-7-v[0-9]*", "*anthropic.claude-opus-4-7-20[0-9][0-9][0-9][0-9][0-9][0-9]-v[0-9]*"), 1000000),
    (("claude-opus-4-6", "claude-opus-4-6-20[0-9][0-9][0-9][0-9][0-9][0-9]", "claude-opus-4-6@20[0-9][0-9][0-9][0-9][0-9][0-9]", "*anthropic.claude-opus-4-6", "*anthropic.claude-opus-4-6-v[0-9]*", "*anthropic.claude-opus-4-6-20[0-9][0-9][0-9][0-9][0-9][0-9]-v[0-9]*", "claude-sonnet-4-6", "claude-sonnet-4-6-20[0-9][0-9][0-9][0-9][0-9][0-9]", "claude-sonnet-4-6@20[0-9][0-9][0-9][0-9][0-9][0-9]", "*anthropic.claude-sonnet-4-6", "*anthropic.claude-sonnet-4-6-v[0-9]*", "*anthropic.claude-sonnet-4-6-20[0-9][0-9][0-9][0-9][0-9][0-9]-v[0-9]*"), 1000000),
    (("claude-sonnet-4-5", "claude-sonnet-4-5-20[0-9][0-9][0-9][0-9][0-9][0-9]", "claude-sonnet-4-5@20[0-9][0-9][0-9][0-9][0-9][0-9]", "*anthropic.claude-sonnet-4-5", "*anthropic.claude-sonnet-4-5-v[0-9]*", "*anthropic.claude-sonnet-4-5-20[0-9][0-9][0-9][0-9][0-9][0-9]-v[0-9]*", "claude-haiku-4-5", "claude-haiku-4-5-20[0-9][0-9][0-9][0-9][0-9][0-9]", "claude-haiku-4-5@20[0-9][0-9][0-9][0-9][0-9][0-9]", "*anthropic.claude-haiku-4-5", "*anthropic.claude-haiku-4-5-v[0-9]*", "*anthropic.claude-haiku-4-5-20[0-9][0-9][0-9][0-9][0-9][0-9]-v[0-9]*"), 200000),
    (("gpt-6.3-astra", "gpt-6.3-astra-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]", "gpt-6.2-sol", "gpt-6.2-sol-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]", "gpt-6-astra", "gpt-6-astra-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]", "gpt-6.1-sol", "gpt-6.1-sol-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]"), 1050000),
    (("gpt-6-sol", "gpt-6-sol-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]", "gpt-6-luna", "gpt-6-luna-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]", "gpt-5.6-sol", "gpt-5.6-sol-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]", "gpt-5.6-terra", "gpt-5.6-terra-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]", "gpt-5.6-luna", "gpt-5.6-luna-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]"), 1050000),
    (("azure_ai/gpt-5.5", "azure_ai/gpt-5.5-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]"), 1050000),
    (("gpt-5.5", "gpt-5.5-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]", "gpt-5.4", "gpt-5.4-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]"), 1050000),
    (("gpt-5.5-pro", "gpt-5.5-pro-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]", "gpt-5.4-pro", "gpt-5.4-pro-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]"), 1050000),
    (("gpt-5-pro", "gpt-5-pro-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]"), 400000),
    (("gpt-5.2", "gpt-5.2-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]", "gpt-5.4-mini", "gpt-5.4-mini-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]"), 400000),
    (("gpt-5.2-pro", "gpt-5.2-pro-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]"), 400000),
    (("gpt-5", "gpt-5-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]"), 400000),
    (("gpt-5.6-cyber", "gpt-5.6-cyber-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]", "gpt-5-mini", "gpt-5-mini-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]", "gpt-5-nano", "gpt-5-nano-20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]"), 400000),
    (("gemini-4-neon", "gemini-4-hydrogen", "gemini-4-carbon", "gemini-4-argon"), 1048576),
)
def known_context_window(name):
    model_id = name.lower()
    tail = model_id.rsplit("/", 1)[-1]
    for pats, kw in KNOWN_MODEL_WINDOWS:
        for pat in pats:
            if fnmatch.fnmatchcase(model_id if "/" in pat else tail, pat):
                return True, kw
    return False, None
if "max_context_length" in chosen:
    if chosen["max_context_length"] < MINIMUM_CONTEXT_WINDOW:
        die_unverified(want, config)
    eff_windows = {chosen["max_context_length"]}
else:
    _, backend_kw = known_context_window(chosen["name"])
    backend_win = backend_kw if backend_kw is not None else DEFAULT_CONTEXT_WINDOW
    eff_windows = {backend_win}
    if want_catalog:
        cat_matched, cat_kw = known_context_window(want_catalog)
        if cat_matched:
            eff_windows.add(cat_kw if cat_kw is not None else DEFAULT_CONTEXT_WINDOW)
    for cat_base in catalog_cat_bases:
        for cid in {c for c in (target, chosen["name"], want_catalog) if c}:
            cv = cat_base.get(cid, {}).get("max_context_length")
            if cv is not None:
                if cv < MINIMUM_CONTEXT_WINDOW:
                    die_unverified(want, config)
                eff_windows.add(cv)
if "max_output_tokens" in chosen:
    mot = chosen["max_output_tokens"]
    if any(mot >= w for w in eff_windows):
        die_unverified(want, config)
local_thinking = resolve_thinking(chosen)
cat_thinkings = {resolve_thinking({**cat_base.get(target, {}), **chosen}) for cat_base in catalog_cat_bases}
if len(cat_thinkings) > 1:
    die_unverified(want, config)
view_thinkings = set(cat_thinkings)
if local_thinking:
    view_thinkings.add(local_thinking)
if not explicit_effort or explicit_effort in ("default", "-"):
    if len(view_thinkings) > 1:
        die_unverified(want, config)
want_thinking = next(iter(view_thinkings)) if len(view_thinkings) == 1 else next(iter(cat_thinkings))
# Verified 2026-12-23: with monitoring disabled a fresh app server skips both caches from the minimum version below.
if sys.argv[7:] != ["--skip-eval-caches"]:
    for exp_name in ("experiment_eval_cache.json", "experiment_held_eval_cache.json"):
        exp_file = os.path.join(home, exp_name)
        reason = eval_cache_reason(exp_file, exp_name == "experiment_held_eval_cache.json")
        if reason:
            print(f"run-vibe: vibe {reason} can change the route of model {err_want} "
                  f"(zero-spend guard: need vibe >= {sys.argv[6]} to ignore eval caches)", file=sys.stderr)
            raise SystemExit(3)

if emit_route:
    sys.stdout.write(
        want + "\n" + target + "\n" + chosen["name"] + "\n" + want_catalog + "\n" + want_thinking + "\n"
    )
PY

_mmo_vibe_check_free_route() {
  local requested="$1" repo_dir="$2" emit_flag="${3:-}" explicit_effort="${4:-}" home config project
  home="${VIBE_HOME:-${HOME}/.vibe}"
  config="$home/config.toml"
  if [ -n "$repo_dir" ] && project="$(mmo_vibe_project_config "$repo_dir")"; then
    printf 'run-vibe: refusing project vibe config %s (zero-spend guard: a .vibe/config.toml in the repository or an ancestor can set the model or its price)\n' \
      "$project" >&2
    return 1
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    printf 'run-vibe: vibe model %s has no verified zero-price route in %s (zero-spend guard: refusing paid or unverified routes before launch)\n' \
      "$requested" "$config" >&2
    return 1
  fi
  local minimum=3.2.8 reason rc=0
  local -a gate=(python3 -I -c "$MMO_VIBE_PRICE_PY" "$requested" "$home" "$emit_flag" "$repo_dir" "$explicit_effort" "$minimum")
  # Preserve the route on stdout and hold the refusal until the probe decides it.
  { reason="$("${gate[@]}" 2>&1 >&3)" || rc=$?; } 3>&1
  [ "$rc" -ne 0 ] || return 0
  if [ "$rc" -eq 3 ] && declare -F mmo_vibe_exec >/dev/null &&
      (set -o pipefail
       mmo_vibe_exec "$repo_dir" 10 --version </dev/null 2>/dev/null | python3 -I -c '
import re, sys
minimum = tuple(map(int, sys.argv[1].split(".")))
match = re.fullmatch(rb"(?:vibe\s+)?(\d+)\.(\d+)\.(\d+)", sys.stdin.buffer.read().strip())
sys.exit(0 if match and tuple(map(int, match.groups())) >= minimum else 1)
' "$minimum"); then
    "${gate[@]}" --skip-eval-caches || return 1
  else
    printf '%s\n' "$reason" >&2
    return 1
  fi
}

# Resolve the effective model and refuse unless the last matching [[models]] row is explicitly free.
# repo_dir is the repository root: a project .vibe/config.toml there or in any ancestor
# (other than the user config) can override the model, so it refuses before launch.
# Optional 3rd arg explicit_effort bypasses local-vs-catalog default thinking disagreement checks.
# Prints the reason and returns 1 when the route must not launch.
mmo_vibe_require_free_route() {
  _mmo_vibe_check_free_route "$1" "${2:-}" "" "${3:-}"
}

# Same zero-spend gate, plus prints up to 5 verified lines (want_alias, want_key, want_backend, want_catalog, want_thinking).
mmo_vibe_require_free_route_info() {
  _mmo_vibe_check_free_route "$1" "${2:-}" "--print-route" "${3:-}"
}
