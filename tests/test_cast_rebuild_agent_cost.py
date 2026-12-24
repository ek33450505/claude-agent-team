#!/usr/bin/env python3
"""Tests for scripts/cast-rebuild-agent-cost.py.

Everything lives in a temp HOME with a temp CAST_DB_PATH and CAST_BACKUP_DIR;
the real ~/.claude and cast.db are never touched.
"""
import contextlib
import importlib.util
import io
import json
import os
import sqlite3
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from datetime import datetime, timezone
from pathlib import Path
from unittest import mock

REPO = Path(__file__).resolve().parent.parent
SCRIPT = REPO / 'scripts' / 'cast-rebuild-agent-cost.py'

PRICING = {'models': {
    'claude-opus-5': {'cost_per_million_input': 5.0, 'cost_per_million_output': 25.0},
    'claude-sonnet-5': {'cost_per_million_input': 2.0, 'cost_per_million_output': 10.0},
    'claude-haiku-5-5': {
        'cost_per_million_input': 1.0, 'cost_per_million_output': 5.0,
        'long_prompt': {'threshold_tokens': 1000, 'cost_per_million_input': 2.0,
                        'cost_per_million_output': 10.0}},
    '_default': {'cost_per_million_input': 3.0, 'cost_per_million_output': 15.0},
}}

COLS = ('input_tokens', 'output_tokens', 'cache_read_input_tokens',
        'cache_creation_input_tokens', 'cost_usd')
T0 = '2026-03-01T10:00:00Z'
T1 = '2026-03-01T11:00:00Z'
T2 = '2026-03-01T12:00:00Z'


def line(mid, ts, tin=100, tout=10, cr=0, cc=0, model='claude-opus-5'):
    msg = {'usage': {'input_tokens': tin, 'output_tokens': tout,
                     'cache_read_input_tokens': cr, 'cache_creation_input_tokens': cc}}
    if mid is not None:
        msg['id'] = mid
    if model is not None:
        msg['model'] = model
    obj = {'type': 'assistant', 'message': msg}
    if ts is not None:
        obj['timestamp'] = ts
    return json.dumps(obj)


def cost(tin, tout, cr=0, cc=0, rin=5.0, rout=25.0):
    return (tin * rin + tout * rout + cc * rin * 1.25 + cr * rin * 0.1) / 1_000_000


class Base(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name).resolve()
        self.home = self.tmp / 'home'
        (self.home / '.claude' / 'config').mkdir(parents=True)
        (self.home / '.claude' / 'logs').mkdir()
        (self.home / '.claude' / 'config' / 'model-pricing.json').write_text(json.dumps(PRICING))
        self.db = self.tmp / 'cast.db'
        self.backups = self.tmp / 'backups'
        con = sqlite3.connect(str(self.db))
        con.execute(
            'CREATE TABLE agent_runs (id INTEGER PRIMARY KEY, session_id TEXT, agent TEXT, '
            'model TEXT, started_at TEXT, ended_at TEXT, status TEXT, input_tokens INTEGER, '
            'output_tokens INTEGER, cache_read_input_tokens INTEGER, '
            'cache_creation_input_tokens INTEGER, cost_usd REAL, agent_id TEXT, '
            'tool_uses INTEGER, response TEXT)')
        con.commit()
        con.close()
        self.env = {'PATH': os.environ.get('PATH', '/usr/bin:/bin'), 'HOME': str(self.home),
                    'CAST_DB_PATH': str(self.db), 'CAST_BACKUP_DIR': str(self.backups)}

    # -- fixtures -----------------------------------------------------------
    def row(self, agent_id='a1', sid='s1', started=T0, status='DONE', model='claude-opus-5',
            tin=999, tout=999, cr=999, cc=999, usd=9.0):
        con = sqlite3.connect(str(self.db))
        cur = con.execute(
            'INSERT INTO agent_runs (session_id, agent, model, started_at, ended_at, status, '
            'input_tokens, output_tokens, cache_read_input_tokens, cache_creation_input_tokens, '
            'cost_usd, agent_id, tool_uses, response) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
            (sid, 'x', model, started, T0, status, tin, tout, cr, cc, usd, agent_id, 7, 'r'))
        con.commit()
        con.close()
        return cur.lastrowid

    def transcript(self, lines, agent_id='a1', sid='s1', project='p', workflow=None, age=3600):
        d = self.home / '.claude' / 'projects' / project / sid / 'subagents'
        if workflow:
            d = d / 'workflows' / workflow
        d.mkdir(parents=True, exist_ok=True)
        path = d / f'agent-{agent_id}.jsonl'
        path.write_text(''.join(x + '\n' for x in lines))
        when = time.time() - age
        os.utime(path, (when, when))
        return path

    # -- helpers ------------------------------------------------------------
    def run_tool(self, *args, rc=0):
        r = subprocess.run([sys.executable, str(SCRIPT), '--json', *args], env=self.env,
                           capture_output=True, text=True, timeout=120)
        self.assertEqual(r.returncode, rc, f'{r.stdout}\n{r.stderr}')
        self.stderr = r.stderr
        return json.loads(r.stdout) if r.stdout.strip() else {}

    def get(self, rid):
        con = sqlite3.connect(str(self.db))
        con.row_factory = sqlite3.Row
        out = dict(con.execute('SELECT * FROM agent_runs WHERE id=?', (rid,)).fetchone())
        con.close()
        return out

    def dump(self):
        con = sqlite3.connect(str(self.db))
        out = list(con.iterdump())
        con.close()
        return out

    def undo_files(self):
        return sorted(self.backups.glob('cast-agent-cost-undo-*.json')) if self.backups.is_dir() else []

    def assertRow(self, rid, tin, tout, cr=0, cc=0, usd=None):
        got = self.get(rid)
        self.assertEqual(tuple(got[c] for c in COLS[:4]), (tin, tout, cr, cc))
        self.assertAlmostEqual(got['cost_usd'], cost(tin, tout, cr, cc) if usd is None else usd, places=6)


class RebuildTests(Base):
    def test_repeated_message_ids_counted_once(self):
        rid = self.row()
        self.transcript([line('m1', '2026-03-01T10:00:01.000Z', cr=5, cc=7)] * 3)
        self.run_tool('--apply')
        self.assertRow(rid, 100, 10, 5, 7)

    def test_two_legs_split_and_first_second_stays_in_leg(self):
        first = self.row(started=T0)
        second = self.row(started=T1)
        self.transcript([
            line('m1', '2026-03-01T10:00:00.500Z', tin=1),
            line('m2', '2026-03-01T10:59:59.999Z', tin=2),
            line('m3', '2026-03-01T11:00:00.000Z', tin=4),
            line('m4', '2026-03-01T11:00:00.700Z', tin=8),
        ])
        self.run_tool('--apply')
        self.assertRow(first, 3, 20)
        self.assertRow(second, 12, 20)

    def test_three_legs_inserted_out_of_order(self):
        c = self.row(started=T2)
        a = self.row(started=T0)
        b = self.row(started=T1)
        self.transcript([
            line('m0', '2026-03-01T09:00:00.000Z', tin=1),
            line('m1', None, tin=2),
            line('m2', '', tin=4),
            line(None, None, tin=8),
            line(None, None, tin=8),
            line('m3', '2026-03-01T11:30:00.000Z', tin=32),
            line('m4', '2026-03-01T13:00:00.000Z', tin=64),
        ])
        report = self.run_tool('--apply')
        self.assertRow(a, 23, 50)
        self.assertRow(b, 32, 10)
        self.assertRow(c, 64, 10)
        self.assertEqual(report['responses_before_first_leg'], 1)

    def test_timestamps_compared_as_instants_not_strings(self):
        first = self.row(started=T0)
        second = self.row(started=T1)
        self.transcript([line('m1', '2026-03-01T13:00:01.000+02:00', tin=5)])
        self.run_tool('--apply')
        self.assertEqual(self.get(first)['input_tokens'], 0)
        self.assertEqual(self.get(second)['input_tokens'], 5)

    def test_null_legs_filled_and_empty_legs(self):
        nul = dict(tin=None, tout=None, cr=None, cc=None, usd=None)
        first = self.row(started=T0, model=None, **nul)
        empty_null = self.row(started=T1, model=None, **nul)
        empty_vals = self.row(started=T2)
        self.transcript([line('m1', '2026-03-01T10:00:01.000Z')])
        report = self.run_tool('--apply')
        self.assertRow(first, 100, 10)
        self.assertEqual(self.get(first)['model'], 'claude-opus-5')
        self.assertEqual([self.get(empty_null)[c] for c in COLS + ('model',)], [None] * 6)
        self.assertRow(empty_vals, 0, 0, usd=0.0)
        self.assertEqual(report['legs_filled_from_null'], 1)
        self.assertEqual(report['empty_legs_kept_null'], 1)
        self.assertEqual(report['empty_legs_zeroed'], 1)

    def test_long_prompt_tier_is_per_response(self):
        rid = self.row(model='claude-haiku-5-5')
        h = 'claude-haiku-5-5'
        self.transcript([line('m1', None, tin=900, model=h), line('m2', None, tin=900, model=h),
                         line('m3', None, tin=600, cr=300, cc=200, model=h)])
        self.run_tool('--apply')
        want = (2 * cost(900, 10, rin=1.0, rout=5.0) + cost(600, 10, 300, 200, rin=2.0, rout=10.0))
        self.assertRow(rid, 2400, 30, 300, 200, usd=want)

    def test_mixed_models_and_unlisted_reported(self):
        rid = self.row()
        self.transcript([
            line('m1', None, model='claude-opus-5'),
            line('m2', None, model='claude-sonnet-5'),
            line('m3', None, model=None),
            line('m4', None, model='claude-opus-4-9'),
            line('m5', None, model='mystery-model'),
        ])
        report = self.run_tool('--apply')
        want = (3 * cost(100, 10) + cost(100, 10, rin=2.0, rout=10.0)
                + cost(100, 10, rin=3.0, rout=15.0))
        self.assertRow(rid, 500, 50, usd=want)
        self.assertEqual(report['unlisted_models'], {
            'claude-opus-4-9': 'family: claude-opus-5', 'mystery-model': '_default'})

    def test_workflow_layout_found(self):
        rid = self.row()
        self.transcript([line('m1', None)], workflow='wf1')
        self.run_tool('--apply')
        self.assertRow(rid, 100, 10)

    def test_report_totals_and_rollup_command(self):
        self.row(usd=9.0)
        self.transcript([line('m1', None, tin=1_000_000, tout=0)])
        report = self.run_tool()
        self.assertEqual((report['agents_seen'], report['rows_seen'], report['rows_to_change']), (1, 1, 1))
        self.assertEqual(report['by_model']['claude-opus-5'],
                         {'rows': 1, 'old_usd': 9.0, 'new_usd': 5.0, 'delta_usd': -4.0})
        self.assertEqual((report['total_old_usd'], report['total_new_usd']), (9.0, 5.0))
        applied = self.run_tool('--apply')
        self.assertIn('cast-db-rollup.py', applied['rollup_command'])
        self.assertIn('--db', applied['rollup_command'])

    def test_text_report(self):
        self.row()
        self.row(agent_id='gone', usd=2.5)
        self.transcript([line('m1', None)])
        r = subprocess.run([sys.executable, str(SCRIPT)], env=self.env, capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('claude-opus-5', r.stdout)
        self.assertIn('no_transcript', r.stdout)
        self.assertIn('keep their old, possibly inflated', r.stdout)
        self.assertIn('2.50', r.stdout)


class SkipTests(Base):
    def assertSkipped(self, reason, *args, rows=1):
        before = self.dump()
        report = self.run_tool('--apply', *args)
        self.assertEqual(report['skipped'][reason]['rows'], rows, report['skipped'])
        self.assertEqual(report['rows_to_change'], 0)
        self.assertEqual(self.dump(), before)
        self.assertEqual(self.undo_files(), [])
        return report

    def test_null_ids(self):
        self.row(agent_id=None, usd=1.0)
        self.row(sid=None, usd=2.0)
        report = self.assertSkipped('no_ids', rows=2)
        self.assertEqual(report['skipped_usd'], 3.0)

    def test_invalid_id_is_never_globbed(self):
        self.row(agent_id='*')
        self.transcript([line('m1', None)])
        self.assertSkipped('invalid_id')

    def test_no_transcript(self):
        self.row()
        self.assertSkipped('no_transcript')

    def test_duplicate_transcripts_are_ambiguous(self):
        self.row()
        self.transcript([line('m1', None)])
        self.transcript([line('m2', None)], project='q')
        self.assertSkipped('ambiguous_transcript')

    def test_symlinked_transcript_refused(self):
        self.row()
        real = self.tmp / 'elsewhere.jsonl'
        real.write_text(line('m1', None) + '\n')
        os.utime(real, (time.time() - 3600,) * 2)
        d = self.home / '.claude' / 'projects' / 'p' / 's1' / 'subagents'
        d.mkdir(parents=True)
        (d / 'agent-a1.jsonl').symlink_to(real)
        self.assertSkipped('unreadable')

    def test_non_regular_transcript_refused(self):
        self.row()
        d = self.home / '.claude' / 'projects' / 'p' / 's1' / 'subagents'
        d.mkdir(parents=True)
        os.mkfifo(d / 'agent-a1.jsonl')
        self.assertSkipped('unreadable')

    def test_oversized(self):
        self.row()
        self.transcript([line('m1', None)] * 20)
        self.assertSkipped('oversized', '--max-bytes', '200')

    def test_no_usage(self):
        self.row()
        self.transcript(['{"type":"user"}', 'not json'])
        self.assertSkipped('no_usage')

    def test_running_row_skips_whole_agent(self):
        self.row()
        self.row(started=T1, status='running')
        self.transcript([line('m1', None)])
        self.assertSkipped('running', rows=2)

    def test_recently_modified_and_flag(self):
        rid = self.row()
        self.transcript([line('m1', None)], age=60)
        self.assertSkipped('recently_modified')
        self.run_tool('--apply', '--active-minutes', '0')
        self.assertRow(rid, 100, 10)

    def test_bad_started_at(self):
        self.row(started='yesterday')
        self.transcript([line('m1', None)])
        self.assertSkipped('bad_started_at')

    def test_bad_column_type(self):
        self.row(tin='lots')
        self.transcript([line('m1', None)])
        self.assertSkipped('bad_column_type')

    def test_leg_sum_mismatch(self):
        # 1100 x (2**53 - 1) overflows SQLite's range, so totals() clamps and the sums differ.
        self.row()
        self.transcript([line(None, None, tin=2 ** 53 - 1)] * 1100)
        report = self.assertSkipped('leg_sum_mismatch')
        self.assertEqual(report['mismatched_agents'], ['s1/a1'])


class ApplyTests(Base):
    def seed(self):
        self.ids = [self.row(started=T0, model=None, usd=None, tin=None),
                    self.row(started=T1), self.row(agent_id='b2', usd=1.25)]
        self.transcript([line('m1', '2026-03-01T10:00:01.000Z'),
                         line('m2', '2026-03-01T11:00:01.000Z')])
        self.transcript([line('m3', None)], agent_id='b2')

    def test_dry_run_writes_nothing(self):
        self.seed()
        before, raw = self.dump(), self.db.read_bytes()
        report = self.run_tool()
        self.assertFalse(report['applied'])
        self.assertEqual(report['rows_to_change'], 3)
        self.assertEqual(self.dump(), before)
        self.assertEqual(self.db.read_bytes(), raw)
        self.assertFalse(self.backups.exists())

    def test_backup_failure_writes_nothing(self):
        self.seed()
        self.backups.write_text('a file, not a directory')
        before = self.dump()
        report = self.run_tool('--apply', rc=1)
        self.assertIn('backup', report['error'])
        self.assertEqual(self.dump(), before)

    def test_undo_file_contents_and_mode(self):
        self.seed()
        olds = {i: self.get(i) for i in self.ids}
        report = self.run_tool('--apply')
        files = self.undo_files()
        self.assertEqual([str(f) for f in files], [report['undo_file']])
        self.assertRegex(files[0].name, r'^cast-agent-cost-undo-\d{8}T\d{6}Z\.json$')
        self.assertEqual(stat.S_IMODE(files[0].stat().st_mode), 0o600)
        data = json.loads(files[0].read_text())
        self.assertEqual(data['version'], 2)
        rows = {r['id']: r for g in data['agents'] for r in g['rows']}
        self.assertEqual(sorted(rows), sorted(self.ids))
        self.assertEqual(sorted(i for g in data['agents'] for i in g['row_ids']), sorted(self.ids))
        for rid, entry in rows.items():
            written = set(COLS) | ({'model'} if olds[rid]['model'] is None else set())
            self.assertEqual(set(entry), {'id', 'old', 'new'})
            self.assertEqual((set(entry['old']), set(entry['new'])), (written, written))
            new = self.get(rid)
            for c in written:
                self.assertEqual((entry['old'][c], entry['new'][c]), (olds[rid][c], new[c]))

    def test_only_allowed_columns_change(self):
        self.seed()
        olds = {i: self.get(i) for i in self.ids}
        self.run_tool('--apply')
        for rid, old in olds.items():
            new = self.get(rid)
            changed = {k for k in old if old[k] != new[k]}
            self.assertTrue(changed)
            self.assertLessEqual(changed, set(COLS) | {'model'})

    def test_second_run_changes_nothing(self):
        self.seed()
        self.run_tool('--apply')
        after = self.dump()
        report = self.run_tool('--apply')
        self.assertEqual((report['rows_to_change'], report['rows_unchanged']), (0, 3))
        self.assertEqual(self.dump(), after)
        self.assertEqual(len(self.undo_files()), 1)

    def test_undo_round_trip(self):
        self.seed()
        before = self.dump()
        undo = self.run_tool('--apply')['undo_file']
        after = self.dump()
        dry = self.run_tool('--undo', undo)
        self.assertEqual((dry['applied'], dry['rows_to_change']), (False, 3))
        self.assertEqual(self.dump(), after)
        self.assertTrue(self.run_tool('--undo', undo, '--apply')['applied'])
        self.assertEqual(self.dump(), before)

    def test_undo_backup_failure_writes_nothing(self):
        self.seed()
        undo = Path(self.run_tool('--apply')['undo_file'])
        moved = self.tmp / 'undo.json'
        moved.write_bytes(undo.read_bytes())
        blocker = self.tmp / 'blocker'
        blocker.write_text('x')
        self.env['CAST_BACKUP_DIR'] = str(blocker)
        after = self.dump()
        self.run_tool('--undo', str(moved), '--apply', rc=1)
        self.assertEqual(self.dump(), after)

    def test_hostile_undo_files(self):
        self.seed()
        good = json.loads(Path(self.run_tool('--apply')['undo_file']).read_text())
        after = self.dump()

        def mutate(fn):
            data = json.loads(json.dumps(good))
            fn(data)
            return json.dumps(data)

        agent = lambda d: d['agents'][0]
        first = lambda d: agent(d)['rows'][0]
        # the row of agent b2, whose old cost is 1.25
        marker = '"cost_usd": 1.25'
        cases = {
            'sql in key': mutate(lambda d: first(d)['old'].update({'cost_usd = 0; DROP TABLE agent_runs; --': 1})),
            'extra row key': mutate(lambda d: first(d).update(status='x')),
            'no new values': mutate(lambda d: first(d).pop('new')),
            'float id': mutate(lambda d: first(d).update(id=1.0)),
            'string id': mutate(lambda d: first(d).update(id='1 OR 1=1')),
            'duplicate id': mutate(lambda d: agent(d)['rows'].append(first(d))),
            'duplicate agent': mutate(lambda d: d['agents'].append(agent(d))),
            'bad agent id': mutate(lambda d: agent(d).update(agent_id='*')),
            'row not in row_ids': mutate(lambda d: agent(d).update(row_ids=[12345])),
            'bool row_ids': mutate(lambda d: agent(d)['row_ids'].append(True)),
            'extra agent key': mutate(lambda d: agent(d).update(table='x')),
            'other db': mutate(lambda d: d.update(db='/nonexistent/cast.db')),
            'extra top key': mutate(lambda d: d.update(table='sessions')),
            'version 1': mutate(lambda d: d.update(version=1)),
            'old model text': mutate(lambda d: first(d)['old'].update(model='x') or first(d)['new'].update(model='y')),
            'model only in new': mutate(lambda d: (first(d)['old'].pop('model', None), first(d)['new'].update(model='y'))),
            'nan': mutate(lambda d: None).replace(marker, '"cost_usd": NaN'),
            'duplicate key': mutate(lambda d: None).replace(marker, '"cost_usd": 0, ' + marker),
            'not json': '{',
            'not object': '[]',
        }
        for side in ('old', 'new'):
            for name, column, value in (('extra column', 'status', 'x'), ('string token', 'input_tokens', '1'),
                                        ('bool token', 'input_tokens', True), ('huge int', 'input_tokens', 2 ** 70),
                                        ('string cost', 'cost_usd', '1')):
                cases[f'{side} {name}'] = mutate(lambda d: first(d)[side].update({column: value}))
            cases[f'{side} missing column'] = mutate(lambda d: first(d)[side].pop('cost_usd'))
        cases['new model not text'] = mutate(lambda d: [r['new'].update(model=5) for g in d['agents']
                                                        for r in g['rows'] if 'model' in r['new']])
        self.assertIn(marker, mutate(lambda d: None))
        path = self.tmp / 'hostile.json'
        for name, text in cases.items():
            with self.subTest(name):
                path.write_text(text)
                self.run_tool('--undo', str(path), '--apply', rc=1)
                self.assertIn('invalid undo file', self.stderr)
                self.assertEqual(self.dump(), after)


class InProcessTests(Base):
    def load(self):
        spec = importlib.util.spec_from_file_location('rebuild_mod', SCRIPT)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod

    def test_concurrent_change_rolls_back_everything(self):
        first = self.row()
        second = self.row(agent_id='b2')
        self.transcript([line('m1', None)])
        self.transcript([line('m2', None)], agent_id='b2')
        with mock.patch.dict(os.environ, self.env, clear=True):
            mod = self.load()

            def gate(*_):
                con = sqlite3.connect(str(self.db))
                con.execute('UPDATE agent_runs SET output_tokens=5 WHERE id=?', (second,))
                con.commit()
                con.close()
                return 0

            mod._backup_gate = gate
            out, err = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = mod.main(['--apply', '--json'])
        self.assertEqual(rc, 1)
        self.assertIn('changed since', err.getvalue())
        self.assertFalse(json.loads(out.getvalue())['applied'])
        self.assertEqual(self.get(first)['input_tokens'], 999)
        self.assertEqual(self.get(second)['input_tokens'], 999)
        self.assertEqual(self.get(second)['output_tokens'], 5)
        self.assertEqual(self.undo_files(), [])

    def test_undo_file_is_never_overwritten(self):
        mod = self.load()
        now = datetime(2026, 3, 1, 1, 2, 3, tzinfo=timezone.utc)
        path = mod._write_undo(self.backups, {'rows': []}, now)
        before = path.read_bytes()
        with self.assertRaises(OSError):
            mod._write_undo(self.backups, {'rows': [1]}, now)
        self.assertEqual(path.read_bytes(), before)

    def test_empty_string_timestamp_is_null_in_module(self):
        uc = self.load()._load_usage_cost()
        acc = uc.UsageAccumulator()
        acc.add(json.loads(line('m1', '')))
        self.assertIsNone(acc.records[0][5])
        acc.add(json.loads(line('m1', '2026-03-01T10:00:00.000Z')))
        self.assertEqual(acc.records[0][5], '2026-03-01T10:00:00.000Z')

class ReviewFixTests(Base):
    """Fixes for the review findings; in-process where a race has to be staged."""

    def load(self):
        spec = importlib.util.spec_from_file_location('rebuild_mod', SCRIPT)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod

    def sql(self, statement, *params):
        con = sqlite3.connect(str(self.db))
        con.execute(statement, params)
        con.commit()
        con.close()

    def two_legs(self):
        ids = (self.row(started=T0), self.row(started=T1))
        self.path = self.transcript([line('m1', '2026-03-01T10:00:01.000Z'),
                                     line('m2', '2026-03-01T11:00:01.000Z')])
        return ids

    def main(self, mod, *args):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = mod.main(list(args))
        return rc, out.getvalue(), err.getvalue()

    # -- 1: undo ------------------------------------------------------------
    def test_undo_leaves_agent_alone_after_change_to_one_leg(self):
        first, second = self.two_legs()
        other = self.row(agent_id='b2')
        self.transcript([line('m3', None)], agent_id='b2')
        undo = self.run_tool('--apply')['undo_file']
        self.sql('UPDATE agent_runs SET cost_usd=77 WHERE id=?', second)
        kept = [self.get(first), self.get(second)]
        report = self.run_tool('--undo', undo, '--apply')
        self.assertEqual([self.get(first), self.get(second)], kept)
        self.assertEqual(self.get(other)['input_tokens'], 999)
        self.assertEqual(report['rows_left_alone'], 2)
        self.assertEqual(report['left_alone_row_ids'], [first, second])
        self.assertEqual(report['rows_to_change'], 1)

    def test_undo_leaves_agent_alone_after_new_leg(self):
        first, second = self.two_legs()
        undo = self.run_tool('--apply')['undo_file']
        self.row(started=T2)
        before = self.dump()
        report = self.run_tool('--undo', undo, '--apply')
        self.assertEqual(self.dump(), before)
        self.assertEqual(report['left_alone_row_ids'], [first, second])

    def test_undo_leaves_agent_alone_when_a_row_is_gone(self):
        first, second = self.two_legs()
        undo = self.run_tool('--apply')['undo_file']
        self.sql('DELETE FROM agent_runs WHERE id=?', first)
        before = self.dump()
        report = self.run_tool('--undo', undo, '--apply')
        self.assertEqual(self.dump(), before)
        self.assertEqual(report['left_alone_row_ids'], [first, second])

    def test_undo_twice_counts_already_restored(self):
        self.two_legs()
        undo = self.run_tool('--apply')['undo_file']
        self.run_tool('--undo', undo, '--apply')
        report = self.run_tool('--undo', undo, '--apply')
        self.assertEqual((report['rows_to_change'], report['rows_unchanged'], report['rows_left_alone']), (0, 2, 0))

    def test_leftover_undo_file_from_a_crash_is_harmless(self):
        first, second = self.two_legs()
        with mock.patch.dict(os.environ, self.env, clear=True):
            mod = self.load()

            def crash(*_args, **_kwargs):
                raise SystemExit('killed')  # after the undo file, before any update

            with mock.patch.object(mod, '_update', crash), mock.patch.object(mod.os, 'unlink', lambda p: None):
                with self.assertRaises(SystemExit):
                    self.main(mod, '--apply')
        [leftover] = self.undo_files()
        before = self.dump()
        report = self.run_tool('--undo', str(leftover), '--apply')
        self.assertEqual(self.dump(), before)
        self.assertEqual(report['rows_to_change'], 0)

    # -- 2: failed commit ---------------------------------------------------
    def failing_commit(self, commit_first):
        real = sqlite3.connect

        class Proxy:
            def __init__(self, conn):
                self.conn = conn

            def execute(self, statement, *params):
                if statement == 'COMMIT':
                    if commit_first:
                        self.conn.execute('COMMIT')
                    raise sqlite3.OperationalError('disk I/O error')
                return self.conn.execute(statement, *params)

            def __getattr__(self, name):
                return getattr(self.conn, name)

        def connect(target, *args, **kwargs):
            conn = real(target, *args, **kwargs)
            return Proxy(conn) if 'mode=rw' in str(target) else conn

        self.two_legs()
        with mock.patch.dict(os.environ, self.env, clear=True):
            mod = self.load()
            with mock.patch.object(mod.sqlite3, 'connect', connect):
                return self.main(mod, '--apply', '--json')

    def test_commit_failure_with_confirmed_rollback_removes_undo_file(self):
        rc, _out, err = self.failing_commit(commit_first=False)
        self.assertEqual(rc, 1)
        self.assertIn('disk I/O error', err)
        self.assertEqual(self.undo_files(), [])
        self.assertEqual(self.get(1)['input_tokens'], 999)

    def test_uncertain_commit_keeps_undo_file_and_names_it(self):
        rc, out, err = self.failing_commit(commit_first=True)
        self.assertEqual(rc, 1)
        [kept] = self.undo_files()
        self.assertIn(str(kept), err)
        self.assertEqual(json.loads(out)['undo_file'], str(kept))

    # -- 3: changes between read and write ----------------------------------
    def race(self, interfere):
        self.two_legs()
        with mock.patch.dict(os.environ, self.env, clear=True):
            mod = self.load()

            def gate(*_):
                interfere()
                self.after_interference = self.dump()
                return 0

            mod._backup_gate = gate
            rc, _out, err = self.main(mod, '--apply')
        self.assertEqual(rc, 1, err)
        self.assertIn('rerun', err)
        self.assertEqual(self.dump(), self.after_interference)
        self.assertEqual(self.undo_files(), [])

    def test_row_inserted_between_read_and_write(self):
        self.race(lambda: self.row(started=T2))

    def test_status_turned_running_between_read_and_write(self):
        self.race(lambda: self.sql("UPDATE agent_runs SET status='running' WHERE id=1"))

    def test_transcript_grew_between_read_and_write(self):
        def grow():
            when = self.path.stat().st_mtime
            with self.path.open('a') as f:
                f.write(line('m9', None) + '\n')
            os.utime(self.path, (when, when))  # size alone must be enough
        self.race(grow)

    def test_transcript_touched_between_read_and_write(self):
        self.race(lambda: os.utime(self.path, (time.time() - 100,) * 2))

    # -- 4, 5, 6 ------------------------------------------------------------
    def test_tied_starts_are_skipped(self):
        self.row(started=T0)
        self.row(started='2026-03-01T10:00:00.500Z')
        self.transcript([line('m1', None)])
        before = self.dump()
        report = self.run_tool('--apply')
        self.assertEqual(report['skipped']['ambiguous_start']['rows'], 2)
        self.assertEqual(self.dump(), before)

    def test_responses_without_timestamp_counted(self):
        self.row()
        self.transcript([line('m1', None), line(None, None), line(None, None), line('m2', 'garbage'),
                         line('m3', '2026-03-01T10:00:01.000Z')])
        report = self.run_tool()
        self.assertEqual((report['responses_without_timestamp'], report['unparsed_timestamps']), (3, 1))
        r = subprocess.run([sys.executable, str(SCRIPT)], env=self.env, capture_output=True, text=True)
        self.assertIn('3 without a timestamp', r.stdout)

    def test_fractional_started_at_truncated_to_the_second(self):
        first = self.row(started=T0)
        second = self.row(started='2026-03-01T11:00:00.900Z')
        self.transcript([line('m1', '2026-03-01T11:00:00.100Z')])
        self.run_tool('--apply')
        self.assertEqual((self.get(first)['input_tokens'], self.get(second)['input_tokens']), (0, 100))

    # -- 7: backup target ---------------------------------------------------
    def test_tilde_db_path_is_backed_up_and_rebuilt(self):
        moved = self.home / 'tilde.db'
        self.row()
        self.transcript([line('m1', None)])
        self.db.rename(moved)
        self.db = moved
        self.env['CAST_DB_PATH'] = '~/tilde.db'
        report = self.run_tool('--apply')
        self.assertEqual(report['db'], str(moved))
        self.assertEqual(self.get(1)['input_tokens'], 100)
        [backup] = self.backups.glob('cast-db-*.db')
        self.assertGreater(backup.stat().st_size, 0)

    def test_backup_success_without_a_usable_file_writes_nothing(self):
        self.two_legs()
        before = self.dump()
        empty = self.tmp / 'empty.db'
        empty.write_bytes(b'')
        outputs = [json.dumps({'backup_path': str(self.tmp / 'missing.db')}),
                   json.dumps({'backup_path': str(empty)}), json.dumps({'backup_path': str(self.tmp)}),
                   json.dumps({'backup_path': None}), '[]', 'not json', '']
        for stdout in outputs:
            with self.subTest(stdout=stdout), mock.patch.dict(os.environ, self.env, clear=True):
                mod = self.load()
                done = subprocess.CompletedProcess([], 0, stdout=stdout, stderr='')
                with mock.patch.object(mod.subprocess, 'run', return_value=done):
                    rc, _out, _err = self.main(mod, '--apply')
                self.assertEqual(rc, 1)
                self.assertEqual(self.dump(), before)
                self.assertEqual(self.undo_files(), [])

    # -- 8: terminal output -------------------------------------------------
    def assertNoControls(self, text):
        self.assertEqual([c for c in text if not (c.isprintable() or c == '\n')], [])

    def test_escape_sequences_in_model_name_are_escaped(self):
        evil = 'evil\x1b[2J\x07\x7f\u202emodel'
        self.row(model=evil)
        self.transcript([line('m1', None, model=evil)])
        for args in ((), ('--json',)):
            r = subprocess.run([sys.executable, str(SCRIPT), *args], env=self.env, capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertNoControls(r.stdout + r.stderr)
            self.assertIn('evil', r.stdout)

    def test_escape_sequences_in_an_error_are_escaped(self):
        self.row()
        self.sql("UPDATE agent_runs SET model=CAST(X'1b5b324aff' AS TEXT)")
        r = subprocess.run([sys.executable, str(SCRIPT)], env=self.env, capture_output=True, text=True)
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn('ERROR', r.stderr)
        self.assertNotIn('Traceback', r.stderr)
        self.assertNoControls(r.stdout + r.stderr)

    # -- 9 ------------------------------------------------------------------
    def test_undo_path_printed_prominently(self):
        self.two_legs()
        r = subprocess.run([sys.executable, str(SCRIPT), '--apply'], env=self.env, capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        [undo] = self.undo_files()
        self.assertIn(f'UNDO FILE (keep this):\n  {undo}\n', r.stdout)

def stamp(seconds_ago):
    when = datetime.fromtimestamp(time.time() - seconds_ago, tz=timezone.utc)
    return when.strftime('%Y-%m-%dT%H:%M:%SZ')


class EnrichmentWindowTests(ReviewFixTests.__bases__[0]):
    """The hook marks a row done before it writes tokens; undo atomicity; post-commit safety."""

    load = ReviewFixTests.load
    sql = ReviewFixTests.sql
    two_legs = ReviewFixTests.two_legs
    main = ReviewFixTests.main

    def end(self, rid, value):
        self.sql('UPDATE agent_runs SET ended_at=? WHERE id=?', value, rid)

    def assertSkippedAs(self, reason, *args):
        before = self.dump()
        report = self.run_tool('--apply', *args)
        self.assertEqual(report['skipped'].get(reason, {}).get('rows'), 2, report['skipped'])
        self.assertEqual(self.dump(), before)

    def test_recent_ended_at_is_active_even_with_zero_window(self):
        first, _ = self.two_legs()
        self.end(first, stamp(30))
        self.assertSkippedAs('recently_ended', '--active-minutes', '0')

    def test_ended_at_respects_the_default_window(self):
        first, _ = self.two_legs()
        self.end(first, stamp(300))
        self.assertSkippedAs('recently_ended')
        self.assertEqual(self.run_tool('--active-minutes', '1')['rows_to_change'], 2)

    def test_transcript_floor_with_zero_window(self):
        self.row()
        self.row(started=T1)
        self.transcript([line('m1', None)], age=30)
        self.assertSkippedAs('recently_modified', '--active-minutes', '0')

    def test_future_ended_at_is_active(self):
        first, _ = self.two_legs()
        self.end(first, stamp(-86400))
        self.assertSkippedAs('recently_ended')

    def test_unparseable_ended_at_is_active(self):
        first, _ = self.two_legs()
        for value in ('soon', '', 12345):
            with self.subTest(value=value):
                self.end(first, value)
                self.assertSkippedAs('unreadable_ended_at')

    def test_null_ended_at_on_finished_row_is_not_active(self):
        first, _ = self.two_legs()
        self.end(first, None)
        self.assertEqual(self.run_tool()['rows_to_change'], 2)

    def interfered(self, interfere, *args):
        with mock.patch.dict(os.environ, self.env, clear=True):
            mod = self.load()

            def gate(*_):
                interfere()
                self.after_interference = self.dump()
                return 0

            mod._backup_gate = gate
            rc, _out, err = self.main(mod, '--apply', *args)
        self.assertEqual(rc, 1, err)
        self.assertIn('rerun', err)
        self.assertEqual(self.dump(), self.after_interference)

    def test_ended_at_becomes_recent_between_read_and_write(self):
        first, _ = self.two_legs()
        self.interfered(lambda: self.end(first, stamp(5)), '--active-minutes', '0')
        self.assertEqual(self.undo_files(), [])

    def test_undo_skips_recently_ended_agent(self):
        first, _ = self.two_legs()
        undo = self.run_tool('--apply')['undo_file']
        self.end(first, stamp(30))
        before = self.dump()
        report = self.run_tool('--undo', undo, '--apply', '--active-minutes', '0')
        self.assertEqual(self.dump(), before)
        self.assertEqual(report['rows_left_alone'], 2)

    def test_undo_ended_at_becomes_recent_between_read_and_write(self):
        first, _ = self.two_legs()
        undo = self.run_tool('--apply')['undo_file']
        self.interfered(lambda: self.end(first, stamp(5)), '--undo', undo)

    def test_undo_write_to_already_restored_row_rolls_back(self):
        first, second = self.two_legs()
        undo = self.run_tool('--apply')['undo_file']
        self.sql('UPDATE agent_runs SET input_tokens=999, output_tokens=999, cache_read_input_tokens=999, '
                 'cache_creation_input_tokens=999, cost_usd=9.0 WHERE id=?', first)
        self.interfered(lambda: self.sql('UPDATE agent_runs SET cost_usd=55 WHERE id=?', first), '--undo', undo)
        self.assertEqual(self.get(second)['input_tokens'], 100)

    def late_write(self, *args):
        """Run --apply with the hook's late token UPDATE landing right after COMMIT."""
        first, _second = self.two_legs()
        # the hook has marked the row done; its token UPDATE is still to come
        self.sql("UPDATE agent_runs SET status='DONE', ended_at=? WHERE id=?", stamp(3600), first)
        with mock.patch.dict(os.environ, self.env, clear=True):
            mod = self.load()
            real = mod._update

            def update_then_hook(*a):
                real(*a)
                self.sql('UPDATE agent_runs SET input_tokens=4242, cost_usd=42 WHERE id=?', first)

            with mock.patch.object(mod, '_update', update_then_hook):
                return (first,) + self.main(mod, '--apply', *args)

    def test_late_write_after_commit_is_reported(self):
        first, rc, out, err = self.late_write('--json')
        report = json.loads(out)
        self.assertEqual((rc, report['verified'], report['applied']), (1, False, True))
        self.assertEqual(report['unverified_row_ids'], [first])
        self.assertIn('a rerun repairs them', err)
        self.assertEqual([str(f) for f in self.undo_files()], [report['undo_file']])
        # the undo file name has one-second resolution and is never overwritten
        Path(report['undo_file']).rename(self.tmp / 'first-undo.json')
        self.run_tool('--apply')  # the rerun repairs it
        self.assertEqual(self.get(first)['input_tokens'], 100)

    def test_late_write_is_named_in_text_output(self):
        first, rc, out, err = self.late_write()
        self.assertEqual(rc, 1)
        self.assertIn(f'[{first}]', out + err)

    def test_clean_apply_is_verified(self):
        self.two_legs()
        report = self.run_tool('--apply')
        self.assertIs(report['verified'], True)
        self.assertIs(self.run_tool('--undo', report['undo_file'], '--apply')['verified'], True)

    def close_raising(self, error):
        real = sqlite3.connect

        class Proxy:
            def __init__(self, conn):
                self.conn = conn

            def close(self):
                self.conn.close()
                raise error

            def __getattr__(self, name):
                return getattr(self.conn, name)

        def connect(target, *args, **kwargs):
            conn = real(target, *args, **kwargs)
            return Proxy(conn) if 'mode=rw' in str(target) else conn

        self.two_legs()
        with mock.patch.dict(os.environ, self.env, clear=True):
            mod = self.load()
            with mock.patch.object(mod.sqlite3, 'connect', connect):
                return self.main(mod, '--apply', '--json')

    def test_close_error_after_commit_keeps_undo_file(self):
        rc, out, _err = self.close_raising(sqlite3.OperationalError('close failed'))
        self.assertEqual(len(self.undo_files()), 1)
        self.assertEqual(rc, 0)
        self.assertIs(json.loads(out)['verified'], True)

    def test_interrupt_in_close_after_commit_keeps_undo_file(self):
        with self.assertRaises(KeyboardInterrupt):
            self.close_raising(KeyboardInterrupt())
        self.assertEqual(len(self.undo_files()), 1)
        self.assertEqual(self.get(1)['input_tokens'], 100)

    def test_backup_path_that_is_the_database_is_refused(self):
        self.two_legs()
        before = self.dump()
        link = self.tmp / 'hardlink.db'
        os.link(self.db, link)
        for path in (self.db, link):
            with self.subTest(path=path.name), mock.patch.dict(os.environ, self.env, clear=True):
                mod = self.load()
                done = subprocess.CompletedProcess([], 0, stdout=json.dumps({'backup_path': str(path)}), stderr='')
                with mock.patch.object(mod.subprocess, 'run', return_value=done):
                    rc, _out, _err = self.main(mod, '--apply')
                self.assertEqual(rc, 1)
                self.assertEqual(self.dump(), before)

class VerifyMessageTests(EnrichmentWindowTests.__bases__[0]):
    """What is said after COMMIT, by outcome and mode."""

    load = ReviewFixTests.load
    sql = ReviewFixTests.sql
    two_legs = ReviewFixTests.two_legs
    main = ReviewFixTests.main

    def after_commit(self, *args, late_write=None, read_error=None):
        """main() with a write after COMMIT, or with the read-back raising."""
        with mock.patch.dict(os.environ, self.env, clear=True):
            mod = self.load()
            real_update, real_read = mod._update, mod._read_rows
            committed = []

            def update(*a):
                real_update(*a)
                committed.append(True)
                if late_write:
                    self.sql(*late_write)

            def read(db):
                if committed and read_error is not None:
                    raise read_error
                return real_read(db)

            self.out, self.err = io.StringIO(), io.StringIO()
            with mock.patch.object(mod, '_update', update), mock.patch.object(mod, '_read_rows', read), \
                    contextlib.redirect_stdout(self.out), contextlib.redirect_stderr(self.err):
                return mod.main(list(args))

    def test_failed_read_back_json(self):
        self.two_legs()
        error = sqlite3.OperationalError('disk \x1b[2J gone')
        self.assertEqual(self.after_commit('--apply', '--json', read_error=error), 1)
        report = json.loads(self.out.getvalue())
        self.assertEqual((report['applied'], report['verified'], report['unverified_row_ids']), (True, False, []))
        self.assertEqual(report['verify_error'], 'disk \\x1b[2J gone')
        self.assertEqual([str(f) for f in self.undo_files()], [report['undo_file']])
        self.assertIn('committed but could not be checked', self.err.getvalue())
        self.assertIn('disk \\x1b[2J gone', self.err.getvalue())
        self.assertNotIn('replaced', self.err.getvalue())

    def test_failed_read_back_text(self):
        self.two_legs()
        error = sqlite3.OperationalError('disk \x1b[2J gone')
        self.assertEqual(self.after_commit('--apply', read_error=error), 1)
        out = self.out.getvalue()
        self.assertIn('committed but could not be checked: disk \\x1b[2J gone', out)
        self.assertNotIn('replaced', out + self.err.getvalue())
        self.assertNotIn('\x1b', out + self.err.getvalue())
        self.assertEqual(len(self.undo_files()), 1)

    def test_replaced_rows_have_no_verify_error(self):
        first, _ = self.two_legs()
        write = ('UPDATE agent_runs SET cost_usd=42 WHERE id=?', first)
        self.assertEqual(self.after_commit('--apply', '--json', late_write=write), 1)
        self.assertNotIn('verify_error', json.loads(self.out.getvalue()))

    def test_rebuild_advice_names_the_window(self):
        for args, minutes in ((('--active-minutes', '7'), '7 minutes'), (('--active-minutes', '0'), '1 minutes')):
            with self.subTest(args=args):
                self.sql('DELETE FROM agent_runs')
                first, _ = self.two_legs()
                write = ('UPDATE agent_runs SET cost_usd=42 WHERE id=?', first)
                self.assertEqual(self.after_commit('--apply', *args, late_write=write), 1)
                for text in (self.out.getvalue(), self.err.getvalue()):
                    self.assertIn(f'a later write replaced row ids [{first}]', text)
                    self.assertIn(f'inactive for {minutes}', text)
                    self.assertIn('skipped as recently_ended', text)
                for undo in self.undo_files():
                    undo.unlink()

    def test_undo_advice(self):
        first, _ = self.two_legs()
        undo = self.run_tool('--apply')['undo_file']
        write = ('UPDATE agent_runs SET cost_usd=42 WHERE id=?', first)
        self.assertEqual(self.after_commit('--undo', undo, '--apply', late_write=write), 1)
        for text in (self.out.getvalue(), self.err.getvalue()):
            self.assertIn(f'a later write replaced row ids [{first}]', text)
            self.assertIn('they hold values written after the undo; do not rerun the rebuild to fix them; '
                          'inspect these rows by hand', text)
            self.assertNotIn('without --undo', text)
            self.assertNotIn('a rerun repairs', text)

    def test_rerun_waits_out_the_window_then_repairs(self):
        first, second = self.two_legs()
        write = ('UPDATE agent_runs SET input_tokens=4242, ended_at=? WHERE id=?', stamp(0), first)
        self.assertEqual(self.after_commit('--apply', late_write=write), 1)
        [undo] = self.undo_files()
        undo.rename(self.tmp / 'first-undo.json')  # one-second names
        inside = self.run_tool('--apply')
        self.assertEqual(inside['skipped']['recently_ended']['rows'], 2)
        self.assertEqual(self.get(first)['input_tokens'], 4242)
        self.sql('UPDATE agent_runs SET ended_at=? WHERE id=?', stamp(3600), first)
        self.assertIs(self.run_tool('--apply')['verified'], True)
        self.assertEqual(self.get(first)['input_tokens'], 100)

    def test_undo_path_logged_before_the_read_back(self):
        self.two_legs()
        with self.assertRaises(KeyboardInterrupt):
            self.after_commit('--apply', read_error=KeyboardInterrupt())
        [undo] = self.undo_files()
        self.assertIn(f'UNDO FILE (keep this): {undo}', self.err.getvalue())


if __name__ == '__main__':
    unittest.main()
