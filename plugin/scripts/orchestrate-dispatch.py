#!/usr/bin/env python3
"""orchestrate-dispatch.py — CLI backend for the /orchestrate skill.

Subcommands:
  log-dispatch        Log plan session to cast.db (Step 2)
  log-quality-gate    Log agent contract validation result (Step 4)
  recent-status       Return fresh status from agent status file (Step 4 fallback)

All subcommands exit 0 even on internal error — the orchestrate flow must never
be blocked by a DB write failure.
"""

import argparse
import datetime
import json
import os
import re
import sys
import uuid
from pathlib import Path


def _setup_cast_db() -> None:
    """Insert ~/.claude/scripts into sys.path so cast_db is importable."""
    scripts_dir = str(Path.home() / '.claude' / 'scripts')
    if scripts_dir not in sys.path:
        sys.path.insert(0, scripts_dir)


def _now_utc() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


def _session_id(env_var: str = 'CAST_SESSION_ID') -> str:
    return (
        os.environ.get('CAST_SESSION_ID')
        or os.environ.get('CLAUDE_CODE_SESSION_ID')
        or 'unknown'
    )


# ---------------------------------------------------------------------------
# Subcommand: log-dispatch
# ---------------------------------------------------------------------------

def cmd_log_dispatch(plan: str, explicit_session_id: str = '') -> None:
    """Write plan_sessions row (Step 2 of orchestrate)."""
    _setup_cast_db()
    try:
        from cast_db import db_write, db_execute  # type: ignore
    except Exception as e:
        sys.stderr.write(f'[orchestrate-dispatch] import cast_db failed: {e}\n')
        sys.exit(0)

    session_id = explicit_session_id or _session_id()
    now = _now_utc()

    # dispatch_decisions write removed (S3): 3-way schema fork, run captured via plan_sessions; full reconcile deferred to S4

    try:
        db_execute('''
            CREATE TABLE IF NOT EXISTS plan_sessions (
                id         INTEGER PRIMARY KEY AUTOINCREMENT,
                session_id TEXT NOT NULL,
                plan_file  TEXT NOT NULL,
                started_at TEXT NOT NULL
            )
        ''')
        db_write('plan_sessions', {
            'session_id': session_id,
            'plan_file': plan,
            'started_at': now,
        })
    except Exception as e:
        sys.stderr.write(f'[orchestrate-dispatch] plan_sessions write failed: {e}\n')

    sys.exit(0)


# ---------------------------------------------------------------------------
# Subcommand: log-quality-gate
# ---------------------------------------------------------------------------

def _to_int(value: str, default: int = 0) -> int:
    """Parse value to int; return default on failure."""
    try:
        return int(value)
    except (TypeError, ValueError):
        return default


def cmd_log_quality_gate(
    batch_id: str,
    agent: str,
    status: str,
    contract_passed: str,
    retry_count: str,
) -> None:
    """Write a quality_gates row (Step 4 of orchestrate)."""
    _setup_cast_db()
    try:
        from cast_db import db_write, db_execute  # type: ignore
    except Exception as e:
        sys.stderr.write(f'[orchestrate-dispatch] import cast_db failed: {e}\n')
        sys.exit(0)

    session_id = os.environ.get('CAST_SESSION_ID') or os.environ.get('CLAUDE_CODE_SESSION_ID') or 'unknown'
    now = _now_utc()

    # Normalize status: strip optional "Status: " prefix that orchestrator LLMs sometimes
    # include verbatim (e.g. "Status: DONE" → "DONE"). C3 fix — column must hold enum only.
    _prefix = 'status:'
    if status.lower().startswith(_prefix):
        status = status[len(_prefix):].strip()

    # contract_passed allows the special sentinel -1 (file-recovered status)
    cp_int = _to_int(contract_passed, default=0)
    retry_int = _to_int(retry_count, default=0)

    # HONESTY-FIX: private CREATE TABLE formerly included batch_id, absent from the canonical
    # cast-db-init.sh quality_gates schema. When the table already existed (created by
    # cast-db-init.sh), CREATE IF NOT EXISTS was a no-op, then db_write silently returned False
    # because the column didn't exist. Fix: align with canonical schema — no batch_id.
    try:
        db_execute('''
            CREATE TABLE IF NOT EXISTS quality_gates (
                id               TEXT PRIMARY KEY,
                session_id       TEXT,
                agent_name       TEXT,
                timestamp        TEXT,
                status_line      TEXT,
                contract_passed  INTEGER,
                retry_count      INTEGER,
                gate_type        TEXT,  -- NULL here; no reader filters on gate_type (cast-dash/doctor query all rows)
                created_at       TEXT DEFAULT (datetime('now'))
            )
        ''')
        ok = db_write('quality_gates', {
            'id': str(uuid.uuid4()),
            'session_id': session_id,
            'agent_name': agent,
            'timestamp': now,
            'status_line': status,
            'contract_passed': cp_int,
            'retry_count': retry_int,
        })
        if not ok:
            sys.stderr.write('[orchestrate-dispatch] quality_gates write failed (db_write returned False)\n')
    except Exception as e:
        sys.stderr.write(f'[orchestrate-dispatch] quality_gates write failed: {e}\n')

    sys.exit(0)


# ---------------------------------------------------------------------------
# Subcommand: recent-status
# ---------------------------------------------------------------------------

def cmd_recent_status(agent: str, max_age: int) -> None:
    """Print the status field from the most recent fresh status file, or nothing."""
    status_dir = Path.home() / '.claude' / 'agent-status'
    # Match the bare agent's status files AND its `<agent>__<label>` dispatch-naming
    # variant (working-conventions.md dispatch-naming rule) by an EXACT filename
    # grammar, not a prefix glob: `<agent>[__<label>]-<ts>[-<pid>-<hex>].json` where
    # <ts> is `YYYYmmddTHHMMSSZ` (cast_write_status) or bare digits (legacy). A prefix
    # glob let `--agent code` match `code-reviewer-<ts>.json`. DISPLAY-ONLY: nothing
    # here gates anything.
    name_re = re.compile(
        re.escape(agent) + r'(?:__[A-Za-z0-9_-]+)?-(?:\d{8}T\d{6}Z|\d+)(?:-\d+-[0-9a-f]+)?\.json'
    )
    try:
        names = os.listdir(status_dir)
    except OSError:
        sys.exit(0)
    files = [str(status_dir / n) for n in names if name_re.fullmatch(n)]
    if not files:
        sys.exit(0)

    def _mtime(f):
        try:
            return os.path.getmtime(f)
        except OSError:
            return 0.0

    files.sort(key=_mtime, reverse=True)
    # Second check on the PARSED identity: when the record carries an `agent` field it
    # must be this agent or its `<agent>__<label>` variant (the filename is only a
    # prefilter). A record without the field (or unreadable) is trusted on its name.
    most_recent = None
    for f in files:
        try:
            with open(f) as fh:
                rec_agent = json.load(fh).get('agent')
        except Exception:
            rec_agent = None
        if isinstance(rec_agent, str) and rec_agent and not (
            rec_agent == agent or rec_agent.startswith(agent + '__')
        ):
            continue
        most_recent = f
        break
    if most_recent is None:
        sys.exit(0)

    try:
        file_mtime = int(os.path.getmtime(most_recent))
    except OSError:
        sys.exit(0)

    now = int(datetime.datetime.now(datetime.timezone.utc).timestamp())
    age = now - file_mtime
    if age > max_age:
        sys.exit(0)

    try:
        with open(most_recent) as fh:
            data = json.load(fh)
        status_value = data.get('status', '')
        if status_value:
            print(status_value)
    except Exception:
        pass  # unreadable file → print nothing

    sys.exit(0)


# ---------------------------------------------------------------------------
# Argument parsing + dispatch
# ---------------------------------------------------------------------------

def main() -> None:
    parser = argparse.ArgumentParser(
        description='orchestrate-dispatch — CAST /orchestrate skill backend'
    )
    subparsers = parser.add_subparsers(dest='command', required=True)

    # log-dispatch
    p_ld = subparsers.add_parser('log-dispatch', help='Log plan_sessions row')
    p_ld.add_argument('--plan', required=True, help='plan file path')
    p_ld.add_argument('--session-id', default='', dest='session_id',
                      help='explicit session ID (falls back to CAST_SESSION_ID/CLAUDE_CODE_SESSION_ID env)')

    # log-quality-gate
    p_qg = subparsers.add_parser('log-quality-gate', help='Log quality_gates row')
    p_qg.add_argument('--batch-id', required=True, dest='batch_id')
    p_qg.add_argument('--agent', required=True)
    p_qg.add_argument('--status', required=True)
    p_qg.add_argument('--contract-passed', required=True, dest='contract_passed')
    p_qg.add_argument('--retry-count', required=True, dest='retry_count')

    # recent-status
    p_rs = subparsers.add_parser('recent-status', help='Return fresh status from status file')
    p_rs.add_argument('--agent', required=True)
    p_rs.add_argument('--max-age', type=int, default=300, dest='max_age',
                      help='Maximum file age in seconds (default: 300)')

    args = parser.parse_args()

    try:
        if args.command == 'log-dispatch':
            cmd_log_dispatch(args.plan, args.session_id)
        elif args.command == 'log-quality-gate':
            cmd_log_quality_gate(
                args.batch_id,
                args.agent,
                args.status,
                args.contract_passed,
                args.retry_count,
            )
        elif args.command == 'recent-status':
            cmd_recent_status(args.agent, args.max_age)
    except Exception as e:
        sys.stderr.write(f'[orchestrate-dispatch] unhandled error: {e}\n')
        sys.exit(0)


if __name__ == '__main__':
    main()
