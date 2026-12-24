#!/usr/bin/env python3
"""cast-precompact-log.py — observability logging for PreCompact events.
Reads the PreCompact JSON payload on stdin, writes compaction_events to cast.db.
Optional argv[1] is the repo state from cast-precompact-guard.sh, stored in compaction_tier.
Exits 0 always, logs all failures to hook_failures table.
"""

import json
import os
import sys
import uuid
from datetime import datetime, timezone

try:
    raw = "" if sys.stdin is None or sys.stdin.isatty() else sys.stdin.buffer.read().decode("utf-8", errors="replace")
except (OSError, ValueError, AttributeError):
    raw = ""
try:
    data = json.loads(raw) if raw else {}
except Exception:
    data = {}
# An unusable payload still gets its row, with trigger and session "unknown".
if not isinstance(data, dict):
    data = {}


def _text(key: str, default: str) -> str:
    value = data.get(key)
    if not isinstance(value, str):
        return default
    # A lone surrogate ("\ud800") cannot be stored and would drop the whole row.
    return value.encode("utf-8", "replace").decode("utf-8")


trigger = _text("trigger", "unknown")
session_id = _text("session_id", "unknown")
STATES = ("PreCompact", "PreCompact:dirty", "PreCompact:unknown")
tier = sys.argv[1] if len(sys.argv) > 1 and sys.argv[1] in STATES else "PreCompact"

now = datetime.now(timezone.utc)
iso_ts = now.strftime("%Y-%m-%dT%H:%M:%SZ")

# Write to cast.db (best-effort, errors logged to hook_failures)
try:
    sys.path.insert(0, os.environ.get('CAST_SCRIPTS_DIR', os.path.expanduser('~/.claude/scripts')))
    from cast_db import db_execute, db_write, log_hook_failure

    db_execute('''
        CREATE TABLE IF NOT EXISTS compaction_events (
            id TEXT PRIMARY KEY,
            session_id TEXT,
            timestamp TEXT,
            trigger TEXT,
            compaction_tier TEXT,
            transcript_path TEXT
        )
    ''')
    db_write('compaction_events', {
        'id': str(uuid.uuid4()),
        'session_id': session_id,
        'timestamp': iso_ts,
        'trigger': trigger,
        'compaction_tier': tier,
        'transcript_path': _text('transcript_path', ''),
    })
except Exception as e:
    try:
        sys.path.insert(0, os.environ.get('CAST_SCRIPTS_DIR', os.path.expanduser('~/.claude/scripts')))
        from cast_db import log_hook_failure
        log_hook_failure('cast-precompact-log.py:compaction_events', 1, str(e), session_id)
    except Exception:
        pass  # Fallback: silently fail, hook must not crash

sys.exit(0)
