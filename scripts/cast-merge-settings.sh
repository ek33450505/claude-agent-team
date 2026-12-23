#!/bin/bash
# cast-merge-settings.sh — CAST managed-settings.d/ fragment merger
# Reads all *.json fragments from ~/.claude/managed-settings.d/ in lexicographic order,
# deep-merges them (hooks arrays concatenated, all other keys merged), and writes the
# result to ~/.claude/settings.json (or the path given as $1).
#
# One key is carried over from an existing output file: "modelSettings", where
# Claude Code saves per-model levels (/effort, /model) and /autocompact windows.
# It is rebuilt from an allowlist, never copied: only effortLevel and
# autoCompactWindow, for at most 100 well-formed model names. maxEffortLevel is a
# policy cap and comes from fragments only. A carried value wins over a fragment's.
# Nothing else from the old file survives, and nothing in it can fail the merge:
# anything unreadable, oversized (over 5 MB), malformed or dropped prints one
# WARNING to stderr and the merge is written without it.
#
# Usage:
#   cast-merge-settings.sh [output_path]
#
# Exit codes:
#   0 — success
#   1 — fragment dir missing or no fragments found
#   2 — invalid JSON in a fragment (output NOT written)
#   3 — merged output failed JSON validation

set -euo pipefail

OUTPUT="${1:-${HOME}/.claude/settings.json}"

# Fail closed: a directory as output would make the final mv drop the temp file inside it.
if [[ -d "$OUTPUT" ]]; then
  echo "[cast-merge-settings] ERROR: output path is a directory: $OUTPUT" >&2
  exit 1
fi
FRAGMENT_DIR="${HOME}/.claude/managed-settings.d"

if [ ! -d "$FRAGMENT_DIR" ]; then
  echo "[cast-merge-settings] ERROR: fragment dir not found: $FRAGMENT_DIR" >&2
  exit 1
fi

# Collect fragments in sort order
FRAGMENTS=()
while IFS= read -r -d '' f; do
  FRAGMENTS+=("$f")
done < <(find "$FRAGMENT_DIR" -maxdepth 1 -name '*.json' -print0 | sort -z)

if [ ${#FRAGMENTS[@]} -eq 0 ]; then
  echo "[cast-merge-settings] ERROR: no *.json fragments found in $FRAGMENT_DIR" >&2
  exit 1
fi

# Validate all fragments before merging
# Fragments are passed as argv (not string interpolation) to avoid path injection.
for f in "${FRAGMENTS[@]}"; do
  if ! python3 -I - "$f" <<'PYEOF' 2>/dev/null
import json, sys
json.load(open(sys.argv[1]))
PYEOF
  then
    echo "[cast-merge-settings] ERROR: invalid JSON in fragment: $f — aborting, output not written" >&2
    exit 2
  fi
done

# Deep-merge fragments using Python
MERGED=$(python3 -I - "$OUTPUT" "${FRAGMENTS[@]}" <<'PYEOF'
import json
import os
import re
import sys

def merge(base, override):
    """Deep-merge override into base. Hooks arrays are concatenated. All other keys are merged recursively.

    IMPORTANT — last-fragment-wins for non-hooks keys:
    permissions.allow and permissions.deny are plain arrays (not hooks), so they follow
    the standard dict-override path: the LAST fragment that defines a given key wins and
    REPLACES (does not concatenate) any earlier value for that key.
    Consequence: deny rules must stay in a single fragment (11-deny.json) and allow rules
    in a single fragment (10-permissions.json). A second fragment that also defines
    permissions.deny would silently override the first — the earlier deny rules would be
    dropped without warning.
    """
    if not isinstance(base, dict) or not isinstance(override, dict):
        return override
    result = dict(base)
    for key, val in override.items():
        if key == "hooks" and isinstance(val, dict) and isinstance(result.get("hooks"), dict):
            # Merge hooks dicts: concatenate arrays for each event key
            merged_hooks = dict(result["hooks"])
            for event, arr in val.items():
                if event in merged_hooks:
                    merged_hooks[event] = merged_hooks[event] + arr
                else:
                    merged_hooks[event] = arr
            result["hooks"] = merged_hooks
        elif key in result and isinstance(result[key], dict) and isinstance(val, dict):
            result[key] = merge(result[key], val)
        else:
            result[key] = val
    return result

EFFORT_LEVELS = ("low", "medium", "high", "xhigh")
MODEL_NAME = re.compile(r"[A-Za-z0-9._:/@\[\]-]{1,128}")
MAX_MODELS = 100
MAX_OLD_BYTES = 5 * 1024 * 1024

def warn(message):
    print(f"[cast-merge-settings] WARNING: {message}", file=sys.stderr)

def allowed_values(values):
    """Return only the keys of one model entry that may be carried over."""
    kept = {}
    if values.get("effortLevel") in EFFORT_LEVELS:
        kept["effortLevel"] = values["effortLevel"]
    window = values.get("autoCompactWindow")
    if window == "auto" or (type(window) is int and 100000 <= window <= 10000000):
        kept["autoCompactWindow"] = window
    return kept

def saved_model_settings(path):
    """Return the existing output file's allowlisted modelSettings; never raises Exception."""
    try:
        # isfile first: opening a FIFO would block.
        if not os.path.isfile(path):
            return {}
        if os.path.getsize(path) > MAX_OLD_BYTES:
            raise ValueError("file is larger than 5 MB")
        with open(path, encoding="utf-8-sig") as f:
            old = json.load(f)
        if not isinstance(old, dict):
            raise ValueError("top level is not an object")
        if "modelSettings" not in old:
            return {}
        saved = old["modelSettings"]
        if not isinstance(saved, dict):
            raise ValueError("modelSettings is not an object")
        carried, dropped = {}, False
        for name, values in saved.items():
            if not (MODEL_NAME.fullmatch(name) and isinstance(values, dict)):
                dropped = True
                continue
            kept = allowed_values(values)
            dropped = dropped or len(kept) != len(values)
            if kept and len(carried) < MAX_MODELS:
                carried[name] = kept
            elif kept:
                dropped = True
        if dropped:
            warn(f"some saved modelSettings were not carried over from {path}")
        return carried
    except Exception as exc:
        warn(f"saved modelSettings not carried over from {path}: {type(exc).__name__}: {exc}")
        return {}

output, files = sys.argv[1], sys.argv[2:]
combined = {}
for fpath in files:
    with open(fpath) as f:
        fragment = json.load(f)
    combined = merge(combined, fragment)

saved = saved_model_settings(output)
if saved:
    models = combined.get("modelSettings")
    models = dict(models) if isinstance(models, dict) else {}
    for name, values in saved.items():
        base = models.get(name)
        models[name] = {**base, **values} if isinstance(base, dict) else values
    combined["modelSettings"] = models

print(json.dumps(combined, indent=2))
PYEOF
)

# Validate merged output
if ! echo "$MERGED" | python3 -I -m json.tool > /dev/null 2>&1; then
  echo "[cast-merge-settings] ERROR: merged output is invalid JSON — output not written" >&2
  exit 3
fi

# Write atomically via temp file
TMP_OUT=$(mktemp "${OUTPUT}.tmp.XXXXXX")
echo "$MERGED" > "$TMP_OUT"
mv "$TMP_OUT" "$OUTPUT"

echo "[cast-merge-settings] merged ${#FRAGMENTS[@]} fragments → $OUTPUT"
