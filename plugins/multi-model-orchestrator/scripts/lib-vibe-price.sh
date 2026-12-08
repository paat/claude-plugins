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

# argv: requested-model home. Exit 0 when every matching entry is numerically free.
# shellcheck disable=SC2016
read -r -d '' MMO_VIBE_PRICE_PY <<'PY' || true
import json, os, re, sys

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

def as_num(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    return value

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

# vibe startup loads this file. A key containing vibe_ selects a model after this
# gate. A symlink or unreadable file is unverified.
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
        if "=" not in line:
            continue
        key = line.split("=", 1)[0].strip()
        if len(key) > 6 and key.startswith("export") and key[6].isspace():
            key = key[6:].strip()
        if len(key) >= 2 and key[0] == key[-1] and key[0] in "\"'":
            key = key[1:-1]
        if "vibe_" in key.lower():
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

name_ok = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*").fullmatch
requested, home = sys.argv[1], sys.argv[2]
env_file = os.path.join(home, ".env")
if dotenv_blocks(env_file):
    die_unverified(requested, env_file)
config = os.path.join(home, "config.toml")
catalog = os.path.join(home, "model_catalog_cache.json")
if not trusted(config, False):
    die_unverified("default" if requested == "default" else requested, config)
if requested == "default":
    doc = load_doc(config, "default")
    # get_active_model falls back to the default allowed model when the pin is not listed.
    if "allowed_models" in doc:
        die_unverified("default", config)
    want = doc.get("active_model")
    if not isinstance(want, str) or want == "":
        die_paid("mistral-large-4-0", "0.7", "2.1", None)
    if name_ok(want) is None:
        die_unverified("default", config)
else:
    want = requested
    if name_ok(want) is None:
        die_unverified(requested, config)
    doc = load_doc(config, want)
    if "allowed_models" in doc:
        die_unverified(want, config)
if not trusted(catalog, True):
    die_unverified(want, config)
cands = {want}
# Missing catalog is fine. A regular readable file that is not a JSON list is unverified.
if os.path.isfile(catalog) and not os.path.islink(catalog):
    try:
        with open(catalog, encoding="utf-8") as fh:
            data = json.load(fh)
    except Exception:
        die_unverified(want, config)
    if not isinstance(data, list):
        die_unverified(want, config)
    for item in data:
        payload = item.get("payload") if isinstance(item, dict) else None
        models = payload.get("models") if isinstance(payload, dict) else None
        if not isinstance(models, list):
            continue
        for model in models:
            if not isinstance(model, dict):
                continue
            mid = model.get("id")
            aliases = model.get("aliases") if isinstance(model.get("aliases"), list) else []
            if mid == want or want in aliases:
                if isinstance(mid, str):
                    cands.add(mid)
                for alias in aliases:
                    if isinstance(alias, str):
                        cands.add(alias)

def idents(key, entry):
    # resolve_model_name keys self.models by alias, or by the [models.X] table key.
    # The backend `name` is not a lookup key.
    found = []
    if isinstance(key, str):
        found.append(key)
    if isinstance(entry, dict):
        val = entry.get("alias")
        if isinstance(val, str) and val not in found:
            found.append(val)
    return found

rows = []
models = doc.get("models")
items = []
if isinstance(models, list):
    items = [(None, entry) for entry in models]
elif isinstance(models, dict):
    items = list(models.items())
for key, entry in items:
    if not any(ident in cands for ident in idents(key, entry)):
        continue
    if isinstance(entry, dict):
        rows.append(entry)
paid = None
missing = not rows
for entry in rows:
    if "input_price" not in entry or "output_price" not in entry:
        missing = True
        continue
    inp, out = as_num(entry["input_price"]), as_num(entry["output_price"])
    has_cached = "cached_input_price" in entry
    # Omitted cached_input_price inherits the built-in rate (for example 0.07).
    cached = as_num(entry["cached_input_price"]) if has_cached else None
    if inp is None or out is None or not has_cached or cached is None:
        missing = True
        if inp is not None and out is not None and (
            inp != 0 or out != 0 or (cached is not None and cached != 0)
        ):
            paid = (show(entry["input_price"]), show(entry["output_price"]),
                    show(entry["cached_input_price"]) if has_cached and cached not in (None, 0) else None)
        continue
    if inp != 0 or out != 0 or cached != 0:
        paid = (show(entry["input_price"]), show(entry["output_price"]),
                show(entry["cached_input_price"]) if cached != 0 else None)
if paid:
    die_paid(want, paid[0], paid[1], paid[2])
if missing:
    die_unverified(want, config)
PY

# Resolve the effective model and refuse unless every matching entry is explicitly free.
# repo_dir is the repository root: a project .vibe/config.toml there or in any ancestor
# (other than the user config) can override the model, so it refuses before launch.
# Prints the reason and returns 1 when the route must not launch.
mmo_vibe_require_free_route() {
  local requested="$1" repo_dir="${2:-}" home config project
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
  python3 -I -c "$MMO_VIBE_PRICE_PY" "$requested" "$home" || return 1
}
