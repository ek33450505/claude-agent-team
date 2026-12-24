#!/usr/bin/env python3
"""Tests for scripts/cast_usage_cost.py (per-response pricing). Pure: no I/O beyond
reading the repo pricing config."""
import json
import sys
import unittest
from pathlib import Path
from unittest import mock

_REPO = Path(__file__).parent.parent
if str(_REPO / 'scripts') not in sys.path:
    sys.path.insert(0, str(_REPO / 'scripts'))

import cast_usage_cost as usage_cost  # noqa: E402

_HAIKU = 'claude-haiku-5-5'
_MODELS = json.loads((_REPO / 'config' / 'model-pricing.json').read_text())['models']


def _line(mid, tokens, model=_HAIKU, timestamp=None):
    msg = {'usage': dict(zip(('input_tokens', 'output_tokens', 'cache_read_input_tokens',
                              'cache_creation_input_tokens'), tokens))}
    if mid is not None:
        msg['id'] = mid
    if model is not None:
        msg['model'] = model
    obj = {'message': msg}
    if timestamp is not None:
        obj['timestamp'] = timestamp
    return obj


def _cost(tokens, model=_HAIKU, models=_MODELS):
    return usage_cost.response_cost_usd(models, model, tokens) * 1e6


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


def _run_cost(models, model, *tokens):
    """USD for summed tokens (input, output, cache_create, cache_read), no long-prompt tier."""
    return usage_cost.compute_cost_usd(usage_cost.resolve_pricing_entry(models, model), *tokens)


def _expected(rin, rout, mult, tin=0, tout=0, cc=0, cr=0):
    return round((tin * rin + tout * rout + cc * rin * 1.25 + cr * rin * mult) / 1e6, 6)


class TierTests(unittest.TestCase):
    def test_exactly_100000_is_the_lower_tier(self):
        # prompt = input + cache read + cache write
        self.assertAlmostEqual(_cost((40000, 1000, 50000, 10000)),
                               40000 * 0.1 + 1000 * 0.5 + 50000 * 0.01 + 10000 * 0.125)

    def test_100001_is_the_upper_tier_on_every_rate(self):
        self.assertAlmostEqual(_cost((40001, 1000, 50000, 10000)),
                               40001 * 0.5 + 1000 * 2.5 + 50000 * 0.05 + 10000 * 0.625)

    def test_output_tokens_do_not_count_toward_the_prompt(self):
        self.assertAlmostEqual(_cost((100000, 500000, 0, 0)), 100000 * 0.1 + 500000 * 0.5)

    def test_model_without_a_tier_is_flat(self):
        self.assertAlmostEqual(_cost((10**6, 0, 0, 0), 'claude-sonnet-5-6'), 2.0 * 10**6)

    def test_missing_or_malformed_tier_means_base_prices(self):
        base = {'cost_per_million_input': 0.1, 'cost_per_million_output': 0.5}
        good = {'threshold_tokens': 100000, 'cost_per_million_input': 0.5,
                'cost_per_million_output': 2.5}
        bad = [None, 'x', [], {}, 7]
        for key in good:
            bad.append({k: v for k, v in good.items() if k != key})
            for value in ('1', True, -1, float('nan'), float('inf'), None):
                bad.append(dict(good, **{key: value}))
        bad.append(dict(good, threshold_tokens=0))
        tokens = (200000, 1000, 0, 0)
        for tier in bad:
            with self.subTest(tier=tier):
                models = {_HAIKU: dict(base, long_prompt=tier)}
                self.assertAlmostEqual(_cost(tokens, models=models), 200000 * 0.1 + 1000 * 0.5)
        self.assertAlmostEqual(_cost(tokens, models={_HAIKU: base}), 200000 * 0.1 + 1000 * 0.5)

    def test_compute_cost_usd_ignores_the_tier(self):
        self.assertEqual(usage_cost.compute_cost_usd(_MODELS[_HAIKU], 10**6, 0, 0, 0), 0.1)


class AccumulatorTests(unittest.TestCase):
    def _acc(self, lines):
        acc = usage_cost.UsageAccumulator()
        for line in lines:
            acc.add(line)
        return acc

    def test_once_per_id_last_line_wins_including_timestamp(self):
        acc = self._acc([_line('m1', (10, 1, 0, 0), timestamp='t1'),
                         _line('m1', (10, 9, 0, 0), timestamp='t2'),
                         _line(None, (1, 1, 1, 1)), _line(None, (1, 1, 1, 1))])
        self.assertEqual(acc.totals(), (12, 11, 2, 2))
        self.assertEqual(acc.records, [(1, 1, 1, 1, _HAIKU, None, 2), (10, 9, 0, 0, _HAIKU, 't1', 1)])

    def test_small_and_large_prompts_decided_per_response(self):
        # Two 60K prompts total 120K: still the base tier.
        small = self._acc([_line('m1', (60000, 0, 0, 0)), _line('m2', (60000, 0, 0, 0))])
        self.assertEqual(small.cost_usd(_MODELS), 0.012)
        mixed = self._acc([_line('m1', (60000, 0, 0, 0)), _line('m2', (200000, 0, 0, 0))])
        self.assertEqual(mixed.cost_usd(_MODELS), 0.106)

    def test_each_response_uses_its_own_model_else_the_first(self):
        acc = self._acc([_line('m1', (10**6, 0, 0, 0), 'claude-sonnet-5-6'),
                         _line('m2', (10**6, 0, 0, 0), 'claude-opus-5-6'),
                         _line('m3', (10**6, 0, 0, 0), None)])
        self.assertEqual(acc.model, 'claude-sonnet-5-6')
        self.assertEqual(acc.cost_usd(_MODELS), 8.0)

    def test_rounds_once_at_the_end(self):
        acc = self._acc([_line(None, (4, 0, 0, 0)) for _ in range(10)])
        self.assertEqual(acc.cost_usd(_MODELS), 0.000004)  # each alone rounds to 0

    def test_model_is_capped_and_junk_is_ignored(self):
        acc = self._acc([None, [], {}, {'message': 'x'}, {'message': {'usage': 'x'}},
                         _line('m1', (1, 1, 1, 1), 'x' * 500, timestamp=5)])
        self.assertEqual(acc.model, 'x' * 128)
        self.assertEqual(acc.records, [(1, 1, 1, 1, 'x' * 128, None, 1)])

    def test_top_level_usage_is_read(self):
        acc = self._acc([{'usage': {'input_tokens': 7}}])
        self.assertEqual(acc.totals(), (7, 0, 0, 0))
        self.assertIsNone(acc.model)


class HostileAndRebuildTests(unittest.TestCase):
    def _acc(self, lines):
        acc = usage_cost.UsageAccumulator()
        for line in lines:
            acc.add(line)
        return acc

    def test_price_entry_is_resolved_once_per_distinct_model(self):
        acc = self._acc([_line(None, (i, 0, 0, 0), 'claude-opus-9') for i in range(50)]
                        + [_line('m%d' % i, (1, 0, 0, 0), 'claude-sonnet-9') for i in range(50)])
        with mock.patch.object(usage_cost, 'resolve_pricing_entry',
                               wraps=usage_cost.resolve_pricing_entry) as resolve:
            acc.cost_usd(_MODELS)
        self.assertEqual(resolve.call_count, 2)

    def test_identical_lines_without_id_are_aggregated(self):
        acc = self._acc([_line(None, (60000, 1, 0, 0), timestamp='t%d' % i) for i in range(1000)])
        self.assertTrue(acc.has_usage)
        self.assertEqual(acc.records, [(60000, 1, 0, 0, _HAIKU, None, 1000)])
        self.assertEqual(acc.totals(), (60000000, 1000, 0, 0))
        # Tier is still per response: 1000 x 60K prompts stay at the base rate.
        self.assertEqual(acc.cost_usd(_MODELS), 6.0005)
        self.assertFalse(usage_cost.UsageAccumulator().has_usage)

    def test_totals_and_cost_do_not_build_the_record_list(self):
        acc = self._acc([_line('m1', (1, 1, 1, 1)), _line(None, (1, 1, 1, 1))])
        with mock.patch.object(usage_cost.UsageAccumulator, 'records',
                               new_callable=mock.PropertyMock, side_effect=AssertionError):
            self.assertTrue(acc.has_usage)
            self.assertEqual(acc.totals(), (2, 2, 2, 2))
            acc.cost_usd(_MODELS)

    def test_first_non_null_timestamp_is_kept_and_records_are_in_time_order(self):
        acc = self._acc([
            _line('late', (1, 0, 0, 0), timestamp='2026-01-03T00:00:00Z'),
            _line('early', (2, 0, 0, 0)),
            _line('null-a', (3, 0, 0, 0)),
            _line(None, (4, 0, 0, 0), timestamp='2026-01-09T00:00:00Z'),
            _line('null-b', (5, 0, 0, 0)),
            _line('early', (6, 0, 0, 0), timestamp='2026-01-01T00:00:00Z'),
            _line('early', (7, 0, 0, 0), timestamp='2026-01-05T00:00:00Z'),
            _line('late', (8, 0, 0, 0)),
        ])
        self.assertEqual([(r[0], r[5], r[6]) for r in acc.records], [
            (3, None, 1), (4, None, 1), (5, None, 1),
            (7, '2026-01-01T00:00:00Z', 1),
            (8, '2026-01-03T00:00:00Z', 1),
        ])

    def test_totals_are_clamped_to_sqlite_integer_range(self):
        big = 2 ** 53 - 1
        acc = self._acc([_line(None, (big, big, big, big))] * 1100)
        self.assertEqual(acc.totals(), (2 ** 63 - 1,) * 4)

    def test_lone_surrogate_in_model_is_replaced(self):
        acc = self._acc([_line('m1', (1, 0, 0, 0), 'claude-\ud800')])
        self.assertEqual(acc.model, 'claude-?')
        self.assertEqual(acc.records[0][4], 'claude-?')


class CacheRateTests(unittest.TestCase):
    def test_opus_5_5_cache_read_005(self):
        got = _run_cost(FIXTURE, 'claude-opus-5-5', 0, 0, 0, 1_000_000)
        self.assertEqual(got, 0.2)

    def test_fable_5_1_cache_read_0025(self):
        got = _run_cost(FIXTURE, 'claude-fable-5-1', 0, 0, 0, 1_000_000)
        self.assertEqual(got, 0.25)

    def test_sonnet_5_5_cache_read_005(self):
        got = _run_cost(FIXTURE, 'claude-sonnet-5-5', 0, 0, 0, 1_000_000)
        self.assertEqual(got, 0.1)

    def test_entry_without_multiplier_falls_back_to_01(self):
        got = _run_cost(FIXTURE, 'claude-haiku-5-5', 0, 0, 0, 1_000_000)
        self.assertEqual(got, 0.01)

    def test_unknown_model_uses_default_rates_and_01(self):
        got = _run_cost(FIXTURE, 'claude-nope', 1000, 1000, 1000, 1_000_000)
        self.assertEqual(got, _expected(3.0, 15.0, 0.1, 1000, 1000, 1000, 1_000_000))

    def test_cache_write_is_125x(self):
        got = _run_cost(FIXTURE, 'claude-opus-5-5', 0, 0, 1_000_000, 0)
        self.assertEqual(got, 5.0)


class RepoConfigTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.models = _MODELS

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
        self.assertEqual(_run_cost(self.models, 'claude-sonnet-5-5', 0, 0, 0, 1_000_000), 0.1)
        self.assertEqual(_run_cost(self.models, 'claude-haiku-5-5', 1_000_000, 1_000_000, 0, 0), 0.6)
        self.assertEqual(_run_cost(self.models, 'claude-haiku-5-5', 0, 0, 0, 1_000_000), 0.01)

    def test_fable_and_mythos_5_1(self):
        for k in ('claude-fable-5-1', 'claude-mythos-5-1'):
            e = self.models[k]
            self.assertEqual((e['cost_per_million_input'], e['cost_per_million_output']), (10.0, 50.0))
            self.assertEqual(e['cache_read_multiplier'], 0.025)


class SharedFormulaTests(unittest.TestCase):
    def test_helper_defaults_for_empty_entry(self):
        self.assertEqual(usage_cost.compute_cost_usd({}, 1000, 1000, 1000, 1_000_000),
                         _expected(3.0, 15.0, 0.1, 1000, 1000, 1000, 1_000_000))


class NewModelAndFamilyFallbackTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.models = _MODELS

    def _price(self, model, *tokens):
        return _run_cost(self.models, model, *tokens)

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


if __name__ == '__main__':
    unittest.main()
