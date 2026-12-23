#!/usr/bin/env python3
"""cast-rebuild-agent-cost.py — rebuild agent_runs tokens and cost from subagent transcripts.

WHY THIS EXISTS
---------------
Older rows were recorded by adding usage once per content-block line, so their token
counts and cost_usd are about 2x too high, and some rows are NULL. The transcripts still
hold one message.id per API response, so the true figures can be recomputed with the same
accumulator and formula the live hook uses (cast_usage_cost.py).

A resumed agent has one row per leg and one cumulative transcript. Each response goes to
the last leg that had started by its timestamp; earlier or untimed responses go to the
first leg.

WHAT IS WRITTEN
---------------
The four token columns and cost_usd, plus model where it is NULL. Nothing else.
agent_runs_daily is not touched; --apply prints the cast-db-rollup.py command to run.

ACTIVE AGENTS are left alone. The live hook marks a row done (with ended_at) before it
writes that row's tokens, and its write is unguarded. So an agent is active when a row is
'running', a row's ended_at is within --active-minutes (or is in the future, or does not
parse), or its transcript changed within that window. The ended_at and transcript checks
never use less than 60 seconds, whatever --active-minutes says. ended_at is checked again
inside the write transaction, for --undo too. After COMMIT the written rows are read back;
if one differs, the report says "verified": false and the exit code is 1.

Rows that are skipped (no ids, no/ambiguous/oversized/unreadable transcript, no usage,
possibly still running, ...) keep their old, possibly inflated values.

Known limit: if an earlier leg's row is gone (pruned, or never recorded), its responses
are counted on the first leg that remains.

DESTRUCTIVE. --apply requires a successful cast-db-backup.py, then writes an undo file
beside the DB backups, then updates in one transaction that rolls back if anything it read
has changed: a row, an agent's set of rows or their 'running' state, or a transcript.
Default is a dry run that writes nothing.

cast-db-backup.py keeps ONE snapshot per day and overwrites it: a second --apply, or an
--undo --apply, on the same day replaces the snapshot taken before the first. The undo
file is what preserves the old values, so keep it.

UNDO works per agent. The undo file holds each row's old and new values; an agent is
restored only if every one of its rows in the file still holds the new (or already the
old) values, it has no rows that were not there at rebuild time, and none is running.
Otherwise all of that agent's rows are left alone and reported.

Usage:
  scripts/cast-rebuild-agent-cost.py                       # dry run
  scripts/cast-rebuild-agent-cost.py --apply               # backup, undo file, update
  scripts/cast-rebuild-agent-cost.py --undo FILE [--apply] # restore old values
  scripts/cast-rebuild-agent-cost.py --json                # machine-readable report
  --max-bytes N       skip transcripts larger than this (default 256 MB)
  --active-minutes N  skip agents that ended or wrote a transcript this recently
                      (default 10; never less than 60 seconds)

Exit: 0 on success or dry-run; 1 on backup failure, bad config, bad undo file, a row
changed under us, or DB error.
"""
import argparse
import glob
import importlib.util
import json
import os
import re
import shlex
import sqlite3
import stat
import subprocess
import sys
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

TOKEN_COLS = ('input_tokens', 'output_tokens', 'cache_read_input_tokens',
              'cache_creation_input_tokens')  # same order as the accumulator's 4-tuple
VALUE_COLS = TOKEN_COLS + ('cost_usd',)
# Same id shapes as cast_subagent_stop.py: they are interpolated into a glob.
_SESSION_ID_RE = re.compile(r'[A-Za-z0-9-]{1,64}')
_AGENT_ID_RE = re.compile(r'[A-Za-z0-9_-]{1,128}')
_TS_RE = re.compile(r'(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(?:\.(\d+))?(Z|[+-]\d\d:\d\d)')
_DEFAULT_MAX_BYTES = 256 * 1024 * 1024
_UNDO_TOOL = 'cast-rebuild-agent-cost'
_MIN_ACTIVE_SECONDS = 60
_INT_MIN, _INT_MAX = -2 ** 63, 2 ** 63 - 1


class Refused(Exception):
    """A reason to stop with exit 1; the message says what was (not) written."""


class UncertainCommit(Refused):
    """COMMIT raised and it cannot be confirmed whether it took effect."""


class Skip(Exception):
    """Leave this agent unchanged, counted under reason."""

    def __init__(self, reason: str) -> None:
        super().__init__(reason)
        self.reason = reason


def _safe(value) -> str:
    """value as one printable line: control and non-printable characters are escaped."""
    return ''.join(c if c.isprintable() else c.encode('unicode_escape').decode('ascii') for c in str(value))


def _log(msg: str) -> None:
    print(f'cast-rebuild-cost: {_safe(msg)}', file=sys.stderr)


def _db_path() -> Path:
    """Absolute path, resolved once; the backup child is handed exactly this."""
    raw = os.environ.get('CAST_DB_PATH') or os.path.join('~', '.claude', 'cast.db')
    return Path(os.path.abspath(os.path.expanduser(raw)))


def _load_rates() -> dict:
    path = Path.home() / '.claude' / 'config' / 'model-pricing.json'
    try:
        models = json.loads(path.read_text())['models']
    except (OSError, ValueError, KeyError, TypeError) as e:
        raise Refused(f'pricing config unreadable: {path} ({e})')
    if not isinstance(models, dict) or '_default' not in models:
        raise Refused(f'pricing config has no _default entry: {path}')
    return models


def _load_usage_cost():
    """The shared accumulator, resolver and formula, loaded by sibling realpath."""
    spec = importlib.util.spec_from_file_location(
        'cast_usage_cost', os.path.join(os.path.dirname(os.path.realpath(__file__)), 'cast_usage_cost.py'))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _backup_gate(db: Path = None) -> int:
    """Fail-closed: never rewrite a row without a successful backup of db first."""
    script = Path(__file__).resolve().parent / 'cast-db-backup.py'
    if not script.exists():
        _log(f'ERROR: backup script not found: {script} — refusing to write')
        return 1
    try:
        # sys._base_executable, not sys.executable: PYTHONEXECUTABLE overrides the latter even under -I and the child would EXECUTE it
        result = subprocess.run([sys._base_executable, '-I', str(script)], capture_output=True, text=True, timeout=600,
                                env=dict(os.environ, CAST_DB_PATH=str(db or _db_path())))
    except subprocess.TimeoutExpired:
        _log('ERROR: backup timed out after 600s — refusing to write')
        return 1
    except Exception as e:
        _log(f'ERROR: backup invocation failed: {e} — refusing to write')
        return 1
    if result.returncode != 0:
        _log(f'ERROR: backup exited {result.returncode} — refusing to write: {result.stdout.strip()[:300]}')
        return 1
    try:
        backup = json.loads(result.stdout.strip().splitlines()[-1])['backup_path']
        info = os.lstat(backup)
        if not (stat.S_ISREG(info.st_mode) and info.st_size > 0):
            raise ValueError(f'not a non-empty regular file: {backup}')
        if os.path.samefile(backup, db or _db_path()):
            raise ValueError(f'it is the database itself: {backup}')
    except (OSError, ValueError, TypeError, KeyError, IndexError) as e:
        _log(f'ERROR: backup reported success but has no usable file ({e}) — refusing to write')
        return 1
    _log(f'backup OK: {backup}')
    return 0


# -- activity ---------------------------------------------------------------

def _active_seconds(active_minutes: float) -> float:
    return max(_MIN_ACTIVE_SECONDS, active_minutes * 60)


def _activity(rows: list, window: float):
    """Why these rows of one agent may still be written to, else None."""
    if any(r['status'] == 'running' for r in rows):
        return 'running'
    for r in rows:
        if r['ended_at'] is None:
            continue
        ended = _parse_ts(r['ended_at'])
        if ended is None:
            return 'unreadable_ended_at'
        if (datetime.now(timezone.utc) - ended).total_seconds() < window:  # future included
            return 'recently_ended'
    return None


# -- transcripts ------------------------------------------------------------

def _find_transcript(sid, aid) -> str:
    """The one agent-<aid>.jsonl for this session; same rules as the hook's lookup."""
    if not isinstance(sid, str) or not isinstance(aid, str):
        raise Skip('invalid_id')
    if not _SESSION_ID_RE.fullmatch(sid) or not _AGENT_ID_RE.fullmatch(aid):
        raise Skip('invalid_id')
    base = os.path.expanduser(f'~/.claude/projects/*/{sid}/subagents')
    found = set(glob.glob(f'{base}/agent-{aid}.jsonl'))
    found.update(glob.glob(f'{base}/workflows/*/agent-{aid}.jsonl'))
    if not found:
        raise Skip('no_transcript')
    if len(found) > 1:
        raise Skip('ambiguous_transcript')
    return found.pop()


def _read_usage(path: str, usage_cost, max_bytes: int, active_minutes: float):
    """(accumulator, (path, size, mtime_ns) at open): no-follow, regular file, line by line."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | getattr(os, 'O_NONBLOCK', 0))
    except OSError:
        raise Skip('unreadable')
    try:
        with os.fdopen(fd, 'rb') as f:  # owns fd, also when a check below raises
            info = os.fstat(f.fileno())
            if not stat.S_ISREG(info.st_mode):
                raise Skip('unreadable')
            if time.time() - info.st_mtime < _active_seconds(active_minutes):
                raise Skip('recently_modified')
            if info.st_size > max_bytes:
                raise Skip('oversized')
            acc = usage_cost.UsageAccumulator()
            left = max_bytes
            while True:
                raw = f.readline(left + 1)
                if not raw:
                    return acc, (path, info.st_size, info.st_mtime_ns)
                left -= len(raw)
                if left < 0:  # grew while being read
                    raise Skip('oversized')
                try:
                    obj = json.loads(raw.decode('utf-8', 'replace').strip())
                except (ValueError, RecursionError):
                    continue
                acc.add(obj)
    except OSError:
        raise Skip('unreadable')


def _parse_ts(value):
    """Aware UTC datetime for an ISO 8601 string with Z or an offset, else None."""
    match = _TS_RE.fullmatch(value) if isinstance(value, str) else None
    if not match:
        return None
    year, month, day, hour, minute, second, fraction, zone = match.groups()
    offset = timedelta()
    if zone != 'Z':
        offset = timedelta(hours=int(zone[1:3]), minutes=int(zone[4:6]))
        if zone[0] == '-':
            offset = -offset
    try:
        local = datetime(int(year), int(month), int(day), int(hour), int(minute), int(second),
                         int((fraction or '0')[:6].ljust(6, '0')), tzinfo=timezone.utc)
        return local - offset
    except (ValueError, OverflowError):
        return None


# -- compute ----------------------------------------------------------------

def _is_int(v) -> bool:
    return isinstance(v, int) and not isinstance(v, bool) and _INT_MIN <= v <= _INT_MAX


def _is_cost(v) -> bool:
    return _is_int(v) or (isinstance(v, float) and float('-inf') < v < float('inf'))


def _pricing_note(rates: dict, model, entry: dict):
    """How an unlisted model was priced, or None if it is listed."""
    if model in rates:
        return None
    for key, value in rates.items():
        if value is entry and key != '_default':
            undated = isinstance(model, str) and model.startswith(key + '-') and model[len(key) + 1:].isdigit()
            return f'{"undated id" if undated else "family"}: {key}'
    return '_default'


def _rebuild_agent(legs: list, rates: dict, usage_cost, opts, stats: dict):
    """([(row, new column values)], transcript stat) for one agent's legs, or raise Skip."""
    active = _activity(legs, _active_seconds(opts.active_minutes))
    if active:
        raise Skip(active)
    starts = [_parse_ts(r['started_at']) for r in legs]
    if any(s is None for s in starts):
        raise Skip('bad_started_at')
    starts = [s.replace(microsecond=0) for s in starts]
    if len(set(starts)) != len(starts):
        raise Skip('ambiguous_start')
    for r in legs:
        if (any(r[c] is not None and not _is_int(r[c]) for c in TOKEN_COLS)
                or (r['cost_usd'] is not None and not _is_cost(r['cost_usd']))
                or (r['model'] is not None and not isinstance(r['model'], str))):
            raise Skip('bad_column_type')
    ordered = sorted(zip(starts, (r['id'] for r in legs), legs))
    path = _find_transcript(legs[0]['session_id'], legs[0]['agent_id'])
    acc, seen_file = _read_usage(path, usage_cost, opts.max_bytes, opts.active_minutes)
    if not acc.has_usage:
        raise Skip('no_usage')

    sums = [[0, 0, 0, 0] for _ in ordered]
    costs = [0.0] * len(ordered)
    counts = [0] * len(ordered)
    first_models = [None] * len(ordered)
    unlisted, unparsed, untimed, early = {}, 0, 0, 0
    for record in acc.records:
        tokens, model, stamp, count = record[:4], record[4], record[5], record[6]
        when = _parse_ts(stamp)
        leg = 0
        if when is None:
            if stamp is None:
                untimed += count
            else:
                unparsed += count
        else:
            early += count if when < ordered[0][0] else 0
            # started_at is truncated to whole seconds, so <= keeps a response made
            # in the leg's first second in that leg.
            for i, (start, _, _) in enumerate(ordered):
                if start <= when:
                    leg = i
        priced_as = model or acc.model
        entry = usage_cost.resolve_pricing_entry(rates, priced_as)
        if 'cost_per_million_input' not in entry or 'cost_per_million_output' not in entry:
            raise Refused(f'pricing entry for {priced_as!r} has no rates; nothing was written')
        note = _pricing_note(rates, priced_as, entry)
        if note:
            unlisted[priced_as or '(no model)'] = note
        for i in range(4):
            sums[leg][i] += tokens[i] * count
        costs[leg] += usage_cost.response_cost_usd(rates, priced_as, tokens) * count
        counts[leg] += count
        first_models[leg] = first_models[leg] or model

    if tuple(sum(s[i] for s in sums) for i in range(4)) != acc.totals():
        raise Skip('leg_sum_mismatch')

    out = []
    for i, (_, _, row) in enumerate(ordered):
        if counts[i]:
            new = dict(zip(TOKEN_COLS, sums[i]))
            new['cost_usd'] = round(costs[i], 6)
            if row['model'] is None and (first_models[i] or acc.model):
                new['model'] = first_models[i] or acc.model
            if any(row[c] is None for c in VALUE_COLS):
                stats['legs_filled_from_null'] += 1
        else:
            new = {c: None if row[c] is None else 0 for c in VALUE_COLS}
            kept = all(row[c] is None for c in VALUE_COLS)
            stats['empty_legs_kept_null' if kept else 'empty_legs_zeroed'] += 1
        out.append((row, new))
    stats['unlisted_models'].update(unlisted)
    stats['unparsed_timestamps'] += unparsed
    stats['responses_without_timestamp'] += untimed
    stats['responses_before_first_leg'] += early
    return out, seen_file


def _differs(row, new: dict) -> bool:
    for col, value in new.items():
        old = row[col]
        if col == 'cost_usd' and old is not None and value is not None:
            if abs(value - old) >= 1e-9:
                return True
        elif old != value:
            return True
    return False


def _read_rows(db: Path) -> list:
    conn = sqlite3.connect(db.resolve().as_uri() + '?mode=ro', uri=True, timeout=30)
    conn.row_factory = sqlite3.Row
    try:
        return [dict(r) for r in conn.execute(
            f'SELECT id, session_id, agent_id, model, status, started_at, ended_at, {", ".join(VALUE_COLS)} '
            'FROM agent_runs')]
    finally:
        conn.close()


def _compute(db: Path, opts):
    """(groups, report); writes nothing.

    One group per agent with something to change: session_id, agent_id, row_ids (every
    row it had when read), rows [{id, old, new}] and the transcript's stat.
    """
    rates = _load_rates()
    usage_cost = _load_usage_cost()
    rows = _read_rows(db)
    agents: dict = {}
    skipped: dict = {}
    mismatched = []

    def skip(reason: str, legs: list, n_agents: int = 1) -> None:
        s = skipped.setdefault(reason, {'agents': 0, 'rows': 0, 'usd': 0.0})
        s['agents'] += n_agents
        s['rows'] += len(legs)
        s['usd'] += sum(r['cost_usd'] for r in legs if _is_cost(r['cost_usd']))

    for r in rows:
        if r['session_id'] in (None, '') or r['agent_id'] in (None, ''):
            skip('no_ids', [r], 0)
        else:
            agents.setdefault((r['session_id'], r['agent_id']), []).append(r)

    stats = {'legs_filled_from_null': 0, 'empty_legs_kept_null': 0, 'empty_legs_zeroed': 0,
             'unparsed_timestamps': 0, 'responses_without_timestamp': 0,
             'responses_before_first_leg': 0, 'unlisted_models': {}}
    groups, to_change, unchanged, by_model = [], 0, 0, {}
    for (sid, aid), legs in agents.items():
        try:
            rebuilt, seen_file = _rebuild_agent(legs, rates, usage_cost, opts, stats)
        except Skip as e:
            skip(e.reason, legs)
            if e.reason == 'leg_sum_mismatch':
                mismatched.append(f'{sid}/{aid}')
            continue
        changed = []
        for row, new in rebuilt:
            if not _differs(row, new):
                unchanged += 1
                continue
            changed.append({'id': row['id'], 'old': {c: row[c] for c in new}, 'new': new})
            m = by_model.setdefault(new.get('model') or row['model'] or '(none)',
                                    {'rows': 0, 'old': 0.0, 'new': 0.0})
            m['rows'] += 1
            m['old'] += row['cost_usd'] or 0.0
            m['new'] += new['cost_usd'] or 0.0
        if changed:
            to_change += len(changed)
            groups.append({'session_id': sid, 'agent_id': aid, 'row_ids': [r['id'] for r in legs],
                           'rows': changed, 'transcript': seen_file})

    total_old = sum(v['old'] for v in by_model.values())
    total_new = sum(v['new'] for v in by_model.values())
    report = {
        'db': str(db), 'mode': 'rebuild', 'applied': False,
        'agents_seen': len(agents), 'rows_seen': len(rows),
        'rows_to_change': to_change, 'rows_unchanged': unchanged,
        'skipped': {k: dict(v, usd=round(v['usd'], 2)) for k, v in sorted(skipped.items())},
        'skipped_usd': round(sum(v['usd'] for v in skipped.values()), 2),
        **stats,
        'mismatched_agents': mismatched,
        'by_model': {
            k: {'rows': v['rows'], 'old_usd': round(v['old'], 2), 'new_usd': round(v['new'], 2),
                'delta_usd': round(v['new'] - v['old'], 2)}
            for k, v in sorted(by_model.items(), key=lambda kv: -abs(kv[1]['new'] - kv[1]['old']))
        },
        'total_old_usd': round(total_old, 2), 'total_new_usd': round(total_new, 2),
        'total_delta_usd': round(total_new - total_old, 2),
    }
    return groups, report


# -- write ------------------------------------------------------------------

def _backup_dir() -> Path:
    """Same resolution as cast-db-backup.py."""
    return Path(os.environ.get('CAST_BACKUP_DIR', '~/Library/Application Support/cast/db-backups')).expanduser()


def _write_undo(directory: Path, payload: dict, now: datetime) -> Path:
    """Create the undo file exclusively (0600) and fsync it and its directory."""
    directory.mkdir(parents=True, exist_ok=True)
    path = directory / f'cast-agent-cost-undo-{now.strftime("%Y%m%dT%H%M%SZ")}.json'
    data = json.dumps(payload, allow_nan=False).encode('utf-8')
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    try:
        with os.fdopen(fd, 'wb') as f:
            os.fchmod(f.fileno(), 0o600)  # the umask may have narrowed the create mode
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        dir_fd = os.open(directory, os.O_RDONLY)
        try:
            os.fsync(dir_fd)
        finally:
            os.close(dir_fd)
    except BaseException:
        os.unlink(path)  # ours (O_EXCL), and incomplete or not durable
        raise
    return path


def _check_unchanged(conn, groups: list, window: float) -> None:
    """Inside the write transaction: same rows, none active, same transcripts."""
    current: dict = {}
    ids = sorted({g['agent_id'] for g in groups})
    for start in range(0, len(ids), 500):
        batch = ids[start:start + 500]
        marks = ', '.join('?' * len(batch))
        for rid, sid, aid, status, ended in conn.execute(
                'SELECT id, session_id, agent_id, status, ended_at FROM agent_runs '
                f'WHERE agent_id IN ({marks})', batch):
            current.setdefault((sid, aid), {})[rid] = {'status': status, 'ended_at': ended}
    for g in groups:
        key = (g['session_id'], g['agent_id'])
        why = None
        rows = current.get(key, {})
        active = _activity(list(rows.values()), window)
        if set(rows) != set(g['row_ids']):
            why = 'its set of rows changed'
        elif active:
            why = f'it may be active ({active})'
        elif g.get('transcript'):
            path, size, mtime_ns = g['transcript']
            try:
                info = os.lstat(path)
            except OSError:
                info = None
            if info is None or (info.st_size, info.st_mtime_ns) != (size, mtime_ns):
                why = 'its transcript changed'
        if why:
            raise Refused(f'agent {key[0]}/{key[1]}: {why} since it was read; '
                          'rolled back, nothing was written — rerun')


def _update(db: Path, groups: list, window: float, state: dict) -> None:
    """All rows in ONE transaction, each guarded by the old values it was read with.

    Raises UncertainCommit if COMMIT failed and may have taken effect; any other
    exception means nothing was written. Column names come only from this file's
    constants (rebuild) or from a validated undo file.

    state['may_be_committed'] is set before COMMIT and cleared only by a confirmed
    rollback; while it is set the undo file must be kept.
    """
    conn = sqlite3.connect(db.as_uri() + '?mode=rw', uri=True, timeout=30, isolation_level=None)
    try:
        conn.execute('BEGIN IMMEDIATE')
        try:
            _check_unchanged(conn, groups, window)
            # rows of a restored agent that are not rewritten must not move either
            for rid, values in (item for g in groups for item in g.get('guard', ())):
                guard = ''.join(f' AND {c} IS ?' for c in values)
                if not conn.execute(f'SELECT 1 FROM agent_runs WHERE id = ?{guard}',
                                    [rid] + list(values.values())).fetchone():
                    raise Refused(f'row id={rid} changed since it was read; '
                                  'rolled back, nothing was written — rerun')
            for row in (r for g in groups for r in g['rows']):
                rid, old, new = row['id'], row['old'], row['new']
                cols = [c for c in VALUE_COLS + ('model',) if c in new]
                assigns = ', '.join(f'{c} = ?' for c in cols)
                guard = ''.join(f' AND {c} IS ?' for c in cols)
                sql = f'UPDATE agent_runs SET {assigns} WHERE id = ?{guard}'
                params = [new[c] for c in cols] + [rid] + [old[c] for c in cols]
                if conn.execute(sql, params).rowcount != 1:
                    raise Refused(f'row id={rid} changed since it was read; '
                                  'rolled back, nothing was written — rerun')
            state['may_be_committed'] = True
            conn.execute('COMMIT')
        except BaseException as e:
            # A transaction still open proves nothing was committed once ROLLBACK succeeds.
            rolled_back = False
            if conn.in_transaction:
                try:
                    conn.execute('ROLLBACK')
                    rolled_back = True
                except sqlite3.Error:
                    pass
            if rolled_back:
                state['may_be_committed'] = False
            if state.get('may_be_committed'):
                raise UncertainCommit(f'COMMIT failed and its outcome is unknown ({e})')
            raise
    finally:
        try:
            conn.close()
        except Exception as e:  # must not turn a finished COMMIT into a failure
            _log(f'WARNING: closing the database failed: {e}')


def _verify(db: Path, groups: list, report: dict, undo: bool, window: float) -> None:
    """Read the written rows back on a new read-only connection."""
    try:
        current = {r['id']: r for r in _read_rows(db)}
    except (sqlite3.Error, OSError) as e:
        # Nothing is known about the rows, so no claim that any was replaced.
        report['verified'] = False
        report['unverified_row_ids'] = []
        report['verify_error'] = _safe(e)
        _log(f'ERROR: the update was committed but could not be checked: {e}')
        return
    differ = sorted(r['id'] for g in groups for r in g['rows']
                    if r['id'] not in current or not _holds(current[r['id']], r['new']))
    report['verified'] = not differ
    if differ:
        report['unverified_row_ids'] = differ
        if undo:
            advice = ('they hold values written after the undo; do not rerun the rebuild to fix them; '
                      'inspect these rows by hand')
        else:
            advice = (f'a rerun repairs them once those agents have been inactive for {window / 60:g} minutes; '
                      'before that they are skipped as recently_ended')
        report['verify_advice'] = advice
        _log(f'ERROR: a later write replaced row ids {differ}: {advice}')


def _require_backup(db: Path) -> None:
    if _backup_gate(db) != 0:
        raise Refused('backup gate failed — nothing was written')


def _apply(db: Path, groups: list, report: dict, window: float) -> None:
    """Rebuild path: backup, undo file, update."""
    _require_backup(db)
    now = datetime.now(timezone.utc)
    payload = {
        'tool': _UNDO_TOOL, 'version': 2, 'created_at': now.strftime('%Y-%m-%dT%H:%M:%SZ'),
        'db': str(db.resolve()),
        'agents': [{k: g[k] for k in ('session_id', 'agent_id', 'row_ids', 'rows')} for g in groups],
    }
    try:
        undo = _write_undo(_backup_dir(), payload, now)
    except (OSError, ValueError) as e:
        raise Refused(f'cannot write the undo file ({e}) — nothing was written')
    state = {'may_be_committed': False}
    try:
        _update(db, groups, window, state)
    except UncertainCommit as e:
        report['undo_file'] = str(undo)
        raise Refused(f'{e}; check the rows. The undo file was KEPT: {undo}')
    except BaseException:
        if state['may_be_committed']:
            _log(f'UNDO FILE KEPT: {undo}')
        else:
            os.unlink(undo)  # nothing was written
        raise
    report['undo_file'] = str(undo)


# -- undo -------------------------------------------------------------------

def _no_duplicate_keys(pairs):
    out = dict(pairs)
    if len(out) != len(pairs):
        raise ValueError('duplicate key')
    return out


def _bad_constant(name):
    raise ValueError(f'non-finite number {name}')


def _load_undo(path: str, db: Path) -> list:
    """The agent groups of a strictly validated version 2 undo file."""
    def bad(why: str) -> Refused:
        return Refused(f'invalid undo file {path}: {why} — nothing was written')

    def check_values(rid, values) -> None:
        if not isinstance(values, dict) or set(values) - {'model'} != set(VALUE_COLS):
            raise bad(f'row {rid}: unexpected columns')
        if any(values[c] is not None and not _is_int(values[c]) for c in TOKEN_COLS):
            raise bad(f'row {rid}: token values must be integers or null')
        if values['cost_usd'] is not None and not _is_cost(values['cost_usd']):
            raise bad(f'row {rid}: cost_usd must be a number or null')

    try:
        with open(path, 'rb') as f:
            data = json.loads(f.read().decode('utf-8'), object_pairs_hook=_no_duplicate_keys,
                              parse_constant=_bad_constant)
    except (OSError, ValueError, RecursionError) as e:
        raise bad(str(e))
    if not isinstance(data, dict) or set(data) != {'tool', 'version', 'created_at', 'db', 'agents'}:
        raise bad('unexpected top-level keys')
    if data['tool'] != _UNDO_TOOL or data['version'] != 2 or not isinstance(data['agents'], list):
        raise bad('not a version 2 undo file of this tool')
    if data['db'] != str(db.resolve()):
        raise bad('it was written for a different database')
    seen_agents, seen_ids = set(), set()
    for group in data['agents']:
        if not isinstance(group, dict) or set(group) != {'session_id', 'agent_id', 'row_ids', 'rows'}:
            raise bad('unexpected keys in an agent')
        sid, aid = group['session_id'], group['agent_id']
        if not (isinstance(sid, str) and _SESSION_ID_RE.fullmatch(sid)
                and isinstance(aid, str) and _AGENT_ID_RE.fullmatch(aid)) or (sid, aid) in seen_agents:
            raise bad('agent ids must be valid and distinct')
        seen_agents.add((sid, aid))
        row_ids = group['row_ids']
        if (not isinstance(row_ids, list) or not all(_is_int(i) for i in row_ids)
                or len(set(row_ids)) != len(row_ids) or seen_ids & set(row_ids)):
            raise bad('row_ids must be distinct integers')
        seen_ids |= set(row_ids)
        if not isinstance(group['rows'], list):
            raise bad('rows must be a list')
        own = set()
        for row in group['rows']:
            if not isinstance(row, dict) or set(row) != {'id', 'old', 'new'}:
                raise bad('unexpected keys in a row')
            rid = row['id']
            if not _is_int(rid) or rid not in row_ids or rid in own:
                raise bad("row ids must be distinct integers listed in the agent's row_ids")
            own.add(rid)
            check_values(rid, row['old'])
            check_values(rid, row['new'])
            if ('model' in row['old']) != ('model' in row['new']):
                raise bad(f'row {rid}: old and new columns differ')
            if 'model' in row['old'] and (row['old']['model'] is not None
                                          or not isinstance(row['new']['model'], str)):
                raise bad(f'row {rid}: model is only ever filled from null')
    return data['agents']


def _holds(row: dict, values: dict) -> bool:
    return all(row[c] == v for c, v in values.items())


def _undo(db: Path, opts):
    """(groups, report) restoring an undo file, whole agents only."""
    saved = _load_undo(opts.undo, db)
    current: dict = {}
    for r in _read_rows(db):
        current.setdefault((r['session_id'], r['agent_id']), {})[r['id']] = r
    groups, to_change, unchanged, left = [], 0, 0, []
    for agent in saved:
        sid, aid = agent['session_id'], agent['agent_id']
        rows = current.get((sid, aid), {})
        restore, restored, why = [], 0, None
        if set(rows) - set(agent['row_ids']):
            why = 'new rows since the rebuild'
        else:
            why = _activity(list(rows.values()), _active_seconds(opts.active_minutes))
        for entry in agent['rows']:
            if why:
                break
            row = rows.get(entry['id'])
            if row is None:
                why = 'a row is gone'
            elif _holds(row, entry['old']):
                restored += 1
            elif _holds(row, entry['new']):
                restore.append({'id': entry['id'], 'old': entry['new'], 'new': entry['old']})
            else:
                why = 'a row changed since the rebuild'
        if why:
            left.append({'agent': f'{sid}/{aid}', 'reason': why,
                         'row_ids': sorted(e['id'] for e in agent['rows'])})
            continue
        unchanged += restored
        if restore:
            to_change += len(restore)
            rewritten = {r['id'] for r in restore}
            guard = [(rid, {c: row[c] for c in VALUE_COLS + ('model',)})
                     for rid, row in rows.items() if rid not in rewritten]
            groups.append({'session_id': sid, 'agent_id': aid, 'row_ids': list(rows), 'rows': restore,
                           'guard': guard})
    left_ids = sorted(i for a in left for i in a['row_ids'])
    report = {'db': str(db), 'mode': 'undo', 'applied': False, 'rows_to_change': to_change,
              'rows_unchanged': unchanged, 'rows_left_alone': len(left_ids),
              'left_alone_row_ids': left_ids, 'left_alone_agents': left}
    return groups, report


# -- report -----------------------------------------------------------------

def _print_report(report: dict) -> None:
    if report['mode'] == 'undo':
        print(f"undo: {report['rows_to_change']} rows to restore, {report['rows_unchanged']} already "
              f"restored, {report['rows_left_alone']} left alone")
        for a in report['left_alone_agents']:
            print(f"left alone {_safe(a['agent'])} ({a['reason']}): row ids {a['row_ids']}")
    else:
        print(f"{'model':<30}{'rows':>7}{'old $':>12}{'new $':>12}{'delta':>12}")
        print('-' * 73)
        for m, v in report['by_model'].items():
            print(f"{_safe(m):<30}{v['rows']:>7}{v['old_usd']:>12.2f}{v['new_usd']:>12.2f}{v['delta_usd']:>+12.2f}")
        print('-' * 73)
        print(f"{'TOTAL':<30}{report['rows_to_change']:>7}{report['total_old_usd']:>12.2f}"
              f"{report['total_new_usd']:>12.2f}{report['total_delta_usd']:>+12.2f}")
        print(f"\nseen: {report['agents_seen']} agents, {report['rows_seen']} rows; "
              f"{report['rows_to_change']} to change, {report['rows_unchanged']} unchanged")
        print(f"legs: {report['legs_filled_from_null']} filled from NULL; with no responses, "
              f"{report['empty_legs_kept_null']} kept NULL and {report['empty_legs_zeroed']} set to 0")
        print(f"responses on the first leg: {report['responses_before_first_leg']} dated before it, "
              f"{report['responses_without_timestamp']} without a timestamp, "
              f"{report['unparsed_timestamps']} with an unparseable one")
        for reason, s in report['skipped'].items():
            print(f"skipped {reason}: {s['agents']} agents, {s['rows']} rows, ${s['usd']:.2f}")
        print(f"Skipped rows keep their old, possibly inflated values: ${report['skipped_usd']:.2f} in total")
        for model, how in sorted(report['unlisted_models'].items()):
            print(f'unlisted model {_safe(model)} priced by {_safe(how)}')
        for agent in report['mismatched_agents']:
            print(f'LEG SUM MISMATCH (skipped): {_safe(agent)}')
    if 'verify_error' in report:
        print(f"NOT VERIFIED: the update was committed but could not be checked: {report['verify_error']}")
    elif report.get('verified') is False:
        print(f"NOT VERIFIED: a later write replaced row ids {report['unverified_row_ids']}: "
              f"{report['verify_advice']}")
    if report.get('undo_file'):
        print(f"\n==== UNDO FILE (keep this):\n  {_safe(report['undo_file'])}\n====")
    if report.get('rollup_command'):
        print(f"now run: {_safe(report['rollup_command'])}")


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter,
                                 allow_abbrev=False)
    ap.add_argument('--apply', action='store_true', help='write (requires a successful backup)')
    ap.add_argument('--undo', metavar='FILE', help='restore old values from an undo file')
    ap.add_argument('--json', action='store_true', help='emit a machine-readable report on stdout')
    ap.add_argument('--max-bytes', type=int, default=_DEFAULT_MAX_BYTES, metavar='N',
                    help='skip transcripts larger than this (default %(default)s)')
    ap.add_argument('--active-minutes', type=float, default=10, metavar='N',
                    help='skip agents that ended or wrote a transcript this recently '
                         '(default %(default)s; at least 60 seconds)')
    opts = ap.parse_args(argv)

    db = _db_path()
    if not db.is_file():
        _log(f'ERROR: cast.db not found at {db}')
        return 1

    report, rc = {'db': str(db), 'applied': False}, 0
    try:
        groups, report = _undo(db, opts) if opts.undo else _compute(db, opts)
        count = report['rows_to_change']
        if opts.apply:
            window = _active_seconds(opts.active_minutes)
            if groups and opts.undo:
                _require_backup(db)
                _update(db, groups, window, {})
            elif groups:
                _apply(db, groups, report, window)
            report['applied'] = True
            # said before the read-back, so an interrupt there still shows the path
            _log(f'rewrote {count} rows')
            if report.get('undo_file'):
                _log(f"UNDO FILE (keep this): {report['undo_file']}")
            _verify(db, groups, report, bool(opts.undo), window)
            if not report['verified']:
                rc = 1
            rollup = Path(__file__).resolve().parent / 'cast-db-rollup.py'
            report['rollup_command'] = ' '.join(
                shlex.quote(a) for a in ('python3', str(rollup), '--db', str(db.resolve())))
        else:
            _log(f'DRY RUN — {count} rows would change; pass --apply to write')
    except (Refused, sqlite3.Error, OSError) as e:
        _log(f'ERROR: {e}')
        report['error'] = str(e)
        rc = 1

    if opts.json:
        print(json.dumps(report, indent=2).replace('\x7f', '\\u007f'))  # json leaves DEL raw
    elif 'mode' in report:
        _print_report(report)
    return rc


if __name__ == '__main__':
    sys.exit(main())
