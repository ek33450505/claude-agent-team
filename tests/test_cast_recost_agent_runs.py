#!/usr/bin/env python3
"""Tests for per-model cache_read_multiplier pricing.

Covers the shared formula/resolver in scripts/cast_usage_cost.py as recost uses them, the repo config/model-pricing.json
entries, the tiered-model skip, and that a dry run never writes the DB.

All DB/HOME use is isolated to temp dirs; nothing touches the real ~/.claude.
"""
import hashlib
import importlib.util
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

_REPO = Path(__file__).parent.parent
_SCRIPTS = _REPO / 'scripts'
if str(_SCRIPTS) not in sys.path:
    sys.path.insert(0, str(_SCRIPTS))

import cast_usage_cost as usage_cost  # noqa: E402

_RECOST_PATH = _SCRIPTS / 'cast-recost-agent-runs.py'
_spec = importlib.util.spec_from_file_location('cast_recost_agent_runs', _RECOST_PATH)
recost = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(recost)

FIXTURE = {
    '_default': {'cost_per_million_input': 3.0, 'cost_per_million_output': 15.0},
    'claude-opus-5-5': {'cost_per_million_input': 4.0, 'cost_per_million_output': 20.0,
                        'cache_read_multiplier': 0.05},
    'claude-fable-5-1': {'cost_per_million_input': 10.0, 'cost_per_million_output': 50.0,
                         'cache_read_multiplier': 0.025},
    'claude-sonnet-5-5': {'cost_per_million_input': 2.0, 'cost_per_million_output': 10.0,
                          'cache_read_multiplier': 0.05},
    # no cache_read_multiplier: exercises the 0.1x fallback
    'claude-haiku-5-5': {'cost_per_million_input': 0.1, 'cost_per_million_output': 0.5},
}


def _cost(models, model, *tokens):
    return usage_cost.compute_cost_usd(usage_cost.resolve_pricing_entry(models, model), *tokens)


def _expected(rin, rout, mult, tin=0, tout=0, cc=0, cr=0):
    return round((tin * rin + tout * rout + cc * rin * 1.25 + cr * rin * mult) / 1e6, 6)


class RecostCostTests(unittest.TestCase):
    def test_opus_5_5_cache_read_005(self):
        got = _cost(FIXTURE, 'claude-opus-5-5', 0, 0, 0, 1_000_000)
        self.assertEqual(got, 0.2)

    def test_fable_5_1_cache_read_0025(self):
        got = _cost(FIXTURE, 'claude-fable-5-1', 0, 0, 0, 1_000_000)
        self.assertEqual(got, 0.25)

    def test_sonnet_5_5_cache_read_005(self):
        got = _cost(FIXTURE, 'claude-sonnet-5-5', 0, 0, 0, 1_000_000)
        self.assertEqual(got, 0.1)

    def test_entry_without_multiplier_falls_back_to_01(self):
        got = _cost(FIXTURE, 'claude-haiku-5-5', 0, 0, 0, 1_000_000)
        self.assertEqual(got, 0.01)

    def test_unknown_model_uses_default_rates_and_01(self):
        got = _cost(FIXTURE, 'claude-nope', 1000, 1000, 1000, 1_000_000)
        self.assertEqual(got, _expected(3.0, 15.0, 0.1, 1000, 1000, 1000, 1_000_000))

    def test_cache_write_is_125x(self):
        got = _cost(FIXTURE, 'claude-opus-5-5', 0, 0, 1_000_000, 0)
        self.assertEqual(got, 5.0)


class RepoConfigTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.models = json.loads((_REPO / 'config' / 'model-pricing.json').read_text())['models']

    def test_opus_5_5(self):
        e = self.models['claude-opus-5-5']
        self.assertEqual((e['cost_per_million_input'], e['cost_per_million_output']), (4.0, 20.0))
        self.assertEqual(e['cache_read_multiplier'], 0.05)

    def test_sonnet_5_5(self):
        e = self.models['claude-sonnet-5-5']
        self.assertEqual((e['cost_per_million_input'], e['cost_per_million_output']), (2.0, 10.0))
        self.assertEqual(e['cache_read_multiplier'], 0.05)

    def test_haiku_5_5_has_own_entry_with_base_cache_multiplier(self):
        e = self.models['claude-haiku-5-5']
        self.assertIsNot(e, self.models['_default'])
        self.assertEqual((e['cost_per_million_input'], e['cost_per_million_output']), (0.1, 0.5))
        self.assertEqual((e['tier'], e['provider']), ('cloud', 'anthropic'))
        self.assertNotIn('cache_read_multiplier', e)  # standard 0.1x

    def test_real_config_prices_per_model(self):
        # sonnet-5-5 cache reads at 0.05x ($0.10/MTok); haiku-5-5 priced from its own
        # entry's base rates, not _default ($3/$15).
        self.assertEqual(_cost(self.models, 'claude-sonnet-5-5', 0, 0, 0, 1_000_000), 0.1)
        self.assertEqual(_cost(self.models, 'claude-haiku-5-5', 1_000_000, 1_000_000, 0, 0), 0.6)
        self.assertEqual(_cost(self.models, 'claude-haiku-5-5', 0, 0, 0, 1_000_000), 0.01)

    def test_haiku_5_5_long_prompt_tier(self):
        self.assertEqual(self.models['claude-haiku-5-5']['long_prompt'], {
            'threshold_tokens': 100000, 'cost_per_million_input': 0.5, 'cost_per_million_output': 2.5})

    def test_fable_and_mythos_5_1(self):
        for k in ('claude-fable-5-1', 'claude-mythos-5-1'):
            e = self.models[k]
            self.assertEqual((e['cost_per_million_input'], e['cost_per_million_output']), (10.0, 50.0))
            self.assertEqual(e['cache_read_multiplier'], 0.025)


class SharedFormulaTests(unittest.TestCase):
    def test_helper_defaults_for_empty_entry(self):
        self.assertEqual(usage_cost.compute_cost_usd({}, 1000, 1000, 1000, 1_000_000),
                         _expected(3.0, 15.0, 0.1, 1000, 1000, 1000, 1_000_000))

    def test_per_model_multiplier(self):
        compute = usage_cost.compute_cost_usd
        self.assertEqual(compute(FIXTURE['claude-opus-5-5'], 0, 0, 0, 1_000_000), 0.2)
        self.assertEqual(compute(FIXTURE['claude-fable-5-1'], 0, 0, 0, 1_000_000), 0.25)


class NewModelAndFamilyFallbackTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.models = json.loads((_REPO / 'config' / 'model-pricing.json').read_text())['models']

    def _price(self, model, *tokens):
        return _cost(self.models, model, *tokens)

    def test_5_6_and_5_2_entries(self):
        for model, rin, rout, mult in (('claude-opus-5-6', 4.0, 20.0, 0.05),
                                       ('claude-sonnet-5-6', 2.0, 10.0, 0.05),
                                       ('claude-fable-5-2', 8.0, 40.0, 0.025),
                                       ('claude-mythos-5-2', 8.0, 40.0, 0.025)):
            with self.subTest(model=model):
                e = self.models[model]
                self.assertEqual((e['cost_per_million_input'], e['cost_per_million_output'],
                                  e['cache_read_multiplier']), (rin, rout, mult))
                self.assertEqual(self._price(model, 1000, 1000, 1000, 10**6),
                                 _expected(rin, rout, mult, 1000, 1000, 1000, 10**6))

    def test_resolution_table(self):
        # id -> table key it must resolve to
        table = {
            'claude-sonnet-5-5': 'claude-sonnet-5-5',  # exact beats newer family entry
            'claude-sonnet-9-9': 'claude-sonnet-5-6',
            'claude-sonnet-4-5-20250929': 'claude-sonnet-4-5',  # dated id -> its undated row
            'claude-opus-4-1-20250805': 'claude-opus-4-1',
            'claude-sonnet-9-9-20270101': 'claude-sonnet-5-6',  # unlisted even undated -> newest
            'claude-sonnet-6': 'claude-sonnet-5-6',
            'claude-opus-6-1-20270101': 'claude-opus-5-6',
            'claude-opus-5-7': 'claude-opus-5-6',
            'claude-haiku-9': 'claude-haiku-5-5',
            'claude-haiku-4-5-20251001': 'claude-haiku-4-5-20251001',
            'claude-fable-6': 'claude-fable-5-2',
            'claude-mythos-6-0': 'claude-mythos-5-2',
            'claude-saga-5-6': '_default',
            'claude-3-5-sonnet-20241022': '_default',
            'claude-opus': '_default',
            'claude-opus-5-6-extra': '_default',
            'gpt-5': '_default',
            '<synthetic>': '_default',
            '': '_default',
            None: '_default',
        }
        for model, key in table.items():
            with self.subTest(model=model):
                self.assertEqual(usage_cost.resolve_pricing_entry(self.models, model), self.models[key])

    def test_newest_is_numeric_and_date_is_not_a_minor(self):
        e = lambda r: {'cost_per_million_input': r, 'cost_per_million_output': r}
        models = {'_default': e(3.0), 'claude-opus-9': e(1.0), 'claude-opus-10': e(2.0),
                  'claude-sonnet-4-20250514': e(4.0), 'claude-sonnet-4-5': e(5.0)}
        resolve = usage_cost.resolve_pricing_entry
        self.assertEqual(resolve(models, 'claude-opus-11'), e(2.0))
        self.assertEqual(resolve(models, 'claude-sonnet-7'), e(5.0))
        self.assertEqual(resolve(models, 'claude-haiku-7'), e(3.0))


class DryRunTests(unittest.TestCase):
    def test_dry_run_does_not_write_db(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = Path(tmp) / '.claude' / 'config'
            cfg.mkdir(parents=True)
            (cfg / 'model-pricing.json').write_text(json.dumps({'models': FIXTURE}))
            db = str(Path(tmp) / 'test.db')
            conn = sqlite3.connect(db)
            conn.execute(
                'CREATE TABLE agent_runs (id INTEGER PRIMARY KEY, model TEXT, input_tokens INTEGER, '
                'output_tokens INTEGER, cache_creation_input_tokens INTEGER, '
                'cache_read_input_tokens INTEGER, cost_usd REAL)')
            conn.executemany('INSERT INTO agent_runs VALUES (?,?,?,?,?,?,?)', [
                (1, 'claude-opus-5-5', 1000, 500, 2000, 100000, 0.001),
                (2, 'claude-sonnet-5-5', 1000, 500, 0, 0, None),
                (3, None, 10, 10, 0, 0, None),
            ])
            conn.commit()
            conn.close()
            before = hashlib.sha256(Path(db).read_bytes()).hexdigest()
            r = subprocess.run([sys.executable, str(_RECOST_PATH)], capture_output=True, text=True,
                               env={**os.environ, 'HOME': tmp, 'CAST_DB_PATH': db}, timeout=60)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn('claude-opus-5-5', r.stdout)
            self.assertIn('DRY RUN', r.stderr)
            self.assertEqual(hashlib.sha256(Path(db).read_bytes()).hexdigest(), before)


class TieredSkipTests(unittest.TestCase):
    """A row holds summed tokens, so a long-prompt tiered model cannot be repriced."""

    TIERED = dict(FIXTURE, **{'claude-haiku-5-5': {
        'cost_per_million_input': 0.1, 'cost_per_million_output': 0.5,
        'long_prompt': {'threshold_tokens': 100000, 'cost_per_million_input': 0.5,
                        'cost_per_million_output': 2.5}}})

    def _run(self, tmp, *args):
        cfg = Path(tmp) / '.claude' / 'config'
        cfg.mkdir(parents=True, exist_ok=True)
        (cfg / 'model-pricing.json').write_text(json.dumps({'models': self.TIERED}))
        db = str(Path(tmp) / 'test.db')
        if not os.path.exists(db):
            conn = sqlite3.connect(db)
            conn.execute(
                'CREATE TABLE agent_runs (id INTEGER PRIMARY KEY, model TEXT, input_tokens INTEGER, '
                'output_tokens INTEGER, cache_creation_input_tokens INTEGER, '
                'cache_read_input_tokens INTEGER, cost_usd REAL)')
            conn.executemany('INSERT INTO agent_runs VALUES (?,?,?,?,?,?,?)', [
                (1, 'claude-haiku-5-5', 200000, 500, 0, 0, 0.123),
                (2, 'claude-haiku-9', 10, 10, 0, 0, None),  # family fallback -> tiered entry
                (3, 'claude-opus-5-5', 1000, 500, 0, 0, 0.001),
            ])
            conn.commit()
            conn.close()
        r = subprocess.run([sys.executable, str(_RECOST_PATH), *args], capture_output=True, text=True,
                           env={**os.environ, 'HOME': tmp, 'CAST_DB_PATH': db,
                                'CAST_BACKUP_DIR': str(Path(tmp) / 'backups')}, timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r, db

    def test_json_and_text_report_the_skip(self):
        with tempfile.TemporaryDirectory() as tmp:
            r, _ = self._run(tmp, '--json')
            report = json.loads(r.stdout)
            self.assertEqual((report['skipped_tiered'], report['rows_to_update']), (2, 1))
            self.assertEqual(list(report['by_model']), ['claude-opus-5-5'])
            r, _ = self._run(tmp)
            self.assertIn('2 on a long-prompt tiered model', r.stdout)

    def test_apply_leaves_tiered_rows_and_reprices_others(self):
        with tempfile.TemporaryDirectory() as tmp:
            # --apply runs the sibling backup script against this temp HOME / temp DB.
            _, db = self._run(tmp, '--apply')
            conn = sqlite3.connect(db)
            got = dict(conn.execute('SELECT id, cost_usd FROM agent_runs').fetchall())
            conn.close()
            self.assertEqual(got, {1: 0.123, 2: None, 3: 0.014})


if __name__ == '__main__':
    unittest.main()
