#!/usr/bin/env bash
# cast-journal-session-end.sh — prompt for per-date journal note in Obsidian vault on session close
# Hook event: Stop
# Timeout: 5 seconds
# Stop fires on every turn, so this prompts ONCE per session (marker keyed on the payload's
# session_id) and never when stop_hook_active is true. The marker ages out, so a session still
# open more than a day later is asked again, about that day's entry.

# --- Subprocess guard ---
if [[ "${CLAUDE_SUBPROCESS:-0}" == "1" ]]; then exit 0; fi

[[ -n "${HOME:-}" ]] || exit 0

set +e

# Payload from stdin. Python prints only sanitised tokens: "<0|1> <session_id>". No usable id
# becomes the fixed key "none", so a bad payload fails quiet rather than noisy.
INPUT="$(cat 2>/dev/null || true)"
PARSED="$(printf '%s' "$INPUT" | python3 -I -c '
import json, re, sys
d = json.loads(sys.stdin.buffer.read().decode("utf-8"))
s = d.get("session_id")
s = re.sub(r"[^A-Za-z0-9_-]", "", s)[:128] if isinstance(s, str) else ""
print("1" if d.get("stop_hook_active") is True else "0", s or "none")
' 2>/dev/null)"
[[ -n "$PARSED" ]] || PARSED="0 none"
STOP_HOOK_ACTIVE="${PARSED%% *}"
SESSION_ID="${PARSED#* }"
[[ "$STOP_HOOK_ACTIVE" == "1" ]] && exit 0

VAULT_DIR="${CAST_JOURNAL_VAULT:-$HOME/Documents/Claude}"
TODAY="$(date +%Y-%m-%d)"
YESTERDAY="$(date -v-1d +%Y-%m-%d 2>/dev/null || date -d 'yesterday' +%Y-%m-%d)"
MONTH="$(date +%Y-%m)"
MONTH_DIR="${VAULT_DIR}/${MONTH}"
TODAY_NOTE="${MONTH_DIR}/${TODAY}.md"
SCRATCH_FILE="${VAULT_DIR}/.scratch/${TODAY}.md"
# 10# forces base 10: `date +%H` zero-pads, and bash reads a leading zero as
# octal, so a bare "08"/"09" comparison errors with "value too great for base".
CURRENT_HOUR="$((10#$(date +%H)))"

mkdir -p "$MONTH_DIR" 2>/dev/null

# Configurable tmp base — allows tests to redirect flag paths via TMP env var
_TMP_BASE="${TMP:-${TMPDIR:-/tmp}}"
# Resolve symlinks for macOS compatibility (e.g., /tmp → /private/tmp)
_TMPDIR_REAL="$(realpath "$_TMP_BASE" 2>/dev/null || echo "$_TMP_BASE")"

# Cleanup cancel flags older than 1 day
find "$_TMPDIR_REAL" -maxdepth 1 -name "cast_journal_cancelled_*" -mtime +1 \
  -exec rm -f {} \; 2>/dev/null || true

# Cleanup wrap flags older than 1 day
find "$_TMPDIR_REAL" -maxdepth 1 -name "cast_journal_wrap_*" -mtime +1 \
  -exec rm -f {} \; 2>/dev/null || true

# Cleanup session markers older than 1 day (this also releases the shared "none" key)
find "$_TMPDIR_REAL" -maxdepth 1 -name "cast_journal_session_*" -mtime +1 \
  -exec rm -f {} \; 2>/dev/null || true

# Per-session marker: present means this session has already been prompted.
SESSION_MARKER="${_TMP_BASE}/cast_journal_session_${SESSION_ID}"
[[ -e "$SESSION_MARKER" ]] && exit 0

# Wrap-flag check: if user explicitly signaled session end, skip time/entry guards
WRAP_FLAG="${_TMP_BASE}/cast_journal_wrap_${TODAY}"
SKIP_GUARDS=0
[[ -f "$WRAP_FLAG" ]] && SKIP_GUARDS=1

# Time-of-day guard: if before 15:00 and not explicitly wrapping, exit
if [[ "$SKIP_GUARDS" -eq 0 && "$CURRENT_HOUR" -lt 15 ]]; then
  exit 0
fi

CANCEL_FLAG="${_TMP_BASE}/cast_journal_cancelled_${TODAY}"

# The cancel flag means a session was already prompted today: honor it when an entry exists or
# before 18:00.
if [[ -f "$CANCEL_FLAG" ]] && { [[ -s "$TODAY_NOTE" ]] || [[ "$CURRENT_HOUR" -lt 18 ]]; }; then
  exit 0
fi

if [[ -s "$TODAY_NOTE" ]]; then
  # An entry of 25 or more non-blank lines is enough; a shorter one is prompted after 18:00 only.
  ENTRY_LINES=$(grep -c '[^[:space:]]' "$TODAY_NOTE" 2>/dev/null)
  if [[ "${ENTRY_LINES:-0}" -ge 25 || "$CURRENT_HOUR" -lt 18 ]]; then
    exit 0
  fi
fi

# Record the prompt BEFORE making it; if it cannot be recorded, stay quiet rather than loop.
# noclobber: a planted symlink is neither followed to create a file nor truncated.
(
  set -C
  : >"$SESSION_MARKER"
) 2>/dev/null || exit 0

# Ask for a journal entry
# Write only when nothing is there: noclobber does not refuse a FIFO, and opening one blocks.
[[ -e "$CANCEL_FLAG" || -L "$CANCEL_FLAG" ]] || (
  set -C
  : >"$CANCEL_FLAG"
) 2>/dev/null || true

# Scratchpad distillation check (Phase 2)
SCRATCH_ADDENDUM=""
if [[ -f "$SCRATCH_FILE" ]] && [[ -s "$SCRATCH_FILE" ]]; then
  SCRATCH_ADDENDUM="\n\nYou have scratchpad notes from this session at ${SCRATCH_FILE}. Read them with the Read tool, distill key insights into today's journal entry, then you may stop."
fi

# Build prompt message based on whether this is a new entry or deepening a stub
if [[ -s "$TODAY_NOTE" ]]; then
  PROMPT_MESSAGE="Today's journal entry is still short. If this session's work is finished, add this session's entry to ~/Documents/Claude/${MONTH}/${TODAY}.md.\n\n---\n**Prev:** [[${YESTERDAY}]]\n\nWrap recurring concepts as [[wiki-links]] (e.g., [[CAST]], [[Engram]], [[Managed Agents]]) so they form topic hubs in the graph.${SCRATCH_ADDENDUM}\nThen you may stop."
else
  PROMPT_MESSAGE="There is no journal entry for today yet. If this session's work is finished, create ~/Documents/Claude/${MONTH}/${TODAY}.md using the Write tool.\n\nSuggested starter:\n# <Month Day, Year>\n\n<your reflection — first person, what was interesting/surprising/worth carrying forward>\n\n---\n**Prev:** [[${YESTERDAY}]]\n\nWrap recurring concepts as [[wiki-links]] (e.g., [[CAST]], [[Engram]], [[Managed Agents]]) so they form topic hubs in the graph.${SCRATCH_ADDENDUM}\nThen you may stop."
fi

export CAST_PROMPT_MESSAGE="$PROMPT_MESSAGE"
python3 -I <<'PYEOF'
import json, os
msg = os.environ.get("CAST_PROMPT_MESSAGE", "")
print(json.dumps({"decision": "block", "reason": msg}))
PYEOF

# Clean up wrap flag if it was set
rm -f "$WRAP_FLAG" 2>/dev/null || true

exit 0
