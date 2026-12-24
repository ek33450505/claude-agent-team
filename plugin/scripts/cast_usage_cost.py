#!/usr/bin/env python3
"""cast_usage_cost.py — price Claude usage from transcripts, one API response at a time.

Shared by scripts/cast_subagent_stop.py (live recording) and
scripts/cast-recost-agent-runs.py (resolver and formula); meant for reuse by a
history-rebuild tool. Pure: no I/O, nothing runs at import.

Why per response: some models bill a whole request at a higher rate once its prompt
(input + cache read + cache write tokens) passes a threshold, and a run can change
model part-way. Neither is recoverable from a run's summed token counts.

Rates come from config/model-pricing.json ("models" map), passed in by the caller.
A token 4-tuple is always (input, output, cache_read, cache_create).
"""

import re
from typing import List, Optional, Tuple

_MODEL_FAMILY_RE = re.compile(
    r"claude-(opus|sonnet|haiku|fable|mythos)-(\d{1,3})(?:-(\d{1,3}))?(?:-\d{8})?")
_MODEL_MAX_CHARS = 128
_TIMESTAMP_MAX_CHARS = 64
_SQLITE_INT_MAX = 2 ** 63 - 1
_USAGE_KEYS = ("input_tokens", "output_tokens",
               "cache_read_input_tokens", "cache_creation_input_tokens")


def resolve_pricing_entry(models: dict, model) -> dict:
    """Pricing entry for model: exact id, else that id without a trailing -YYYYMMDD,
    else the newest priced entry of the same family (highest (major, minor);
    missing minor = 0), else _default.
    """
    if model and model in models:
        return models[model]
    undated = re.sub(r"-\d{8}\Z", "", model) if isinstance(model, str) else None
    if undated and undated in models:
        return models[undated]
    match = _MODEL_FAMILY_RE.fullmatch(model) if isinstance(model, str) else None
    if match:
        priced = []
        for key in models:
            k = _MODEL_FAMILY_RE.fullmatch(key)
            if k and k.group(1) == match.group(1):
                priced.append(((int(k.group(2)), int(k.group(3) or 0)), key))
        if priced:
            return models[max(priced)[1]]
    return models.get("_default") or {}


def token_count(value) -> int:
    """A transcript token value, or 0 unless it is a non-bool int in [0, 2**53)."""
    if isinstance(value, int) and not isinstance(value, bool) and 0 <= value < 2 ** 53:
        return value
    return 0


def _clean(value, max_chars: int) -> Optional[str]:
    """value capped, with unencodable characters (lone surrogates) replaced so SQLite
    accepts it; None if not a string."""
    if not isinstance(value, str):
        return None
    return value[:max_chars].encode("utf-8", "replace").decode("utf-8")


def _raw_cost(entry: dict, total_input, total_output, cache_create, cache_read) -> float:
    """Unrounded Anthropic cost formula.

    5m cache write = 1.25x input; cache read = entry["cache_read_multiplier"] (default 0.1x).
    """
    rate_in = entry.get("cost_per_million_input", 3.0)
    rate_out = entry.get("cost_per_million_output", 15.0)
    read_mult = entry.get("cache_read_multiplier", 0.1)
    return (
        total_input * rate_in
        + total_output * rate_out
        + cache_create * rate_in * 1.25
        + cache_read * rate_in * read_mult
    ) / 1_000_000


def compute_cost_usd(entry: dict, total_input, total_output, cache_create, cache_read) -> float:
    """Cost at the entry's base rates, rounded to 6 decimals. Ignores any long-prompt tier."""
    return round(_raw_cost(entry, total_input, total_output, cache_create, cache_read), 6)


def _is_rate(value) -> bool:
    return (isinstance(value, (int, float)) and not isinstance(value, bool)
            and 0 <= value < float("inf"))


def _tiered_entry(entry: dict, prompt_tokens: int) -> dict:
    """entry with its "long_prompt" rates if prompt_tokens is OVER the threshold.

    A missing or malformed tier block returns the base entry.
    """
    tier = entry.get("long_prompt")
    if not isinstance(tier, dict):
        return entry
    threshold = tier.get("threshold_tokens")
    rate_in = tier.get("cost_per_million_input")
    rate_out = tier.get("cost_per_million_output")
    if not (_is_rate(threshold) and threshold > 0 and _is_rate(rate_in) and _is_rate(rate_out)):
        return entry
    if prompt_tokens <= threshold:
        return entry
    return dict(entry, cost_per_million_input=rate_in, cost_per_million_output=rate_out)


def _entry_cost(entry: dict, tokens) -> float:
    """Unrounded cost of one response on an already resolved entry."""
    total_input, total_output, cache_read, cache_create = tokens
    entry = _tiered_entry(entry, total_input + cache_read + cache_create)
    return _raw_cost(entry, total_input, total_output, cache_create, cache_read)


def response_cost_usd(models: dict, model, tokens: Tuple[int, int, int, int]) -> float:
    """Unrounded cost of ONE API response; sum these and round once.

    tokens = (input, output, cache_read, cache_create).
    """
    return _entry_cost(resolve_pricing_entry(models, model), tokens)


class UsageAccumulator:
    """Feed parsed transcript objects to add(); read model, has_usage, totals(),
    cost_usd() and, for a history rebuild, records.

    A transcript has one line per content block, each repeating the response's
    message.id and usage: one record is kept per string id (the last line's usage and
    model win; the first non-null timestamp is kept). Lines without a string id each
    count, stored only as a count per distinct (tokens, model).
    """

    __slots__ = ("model", "_seen")

    def __init__(self) -> None:
        self.model: Optional[str] = None  # first model seen on a usage line
        # One dict so that insertion order is first-seen order across both kinds:
        #   message.id (str)                  -> (input, output, cache_read, cache_create, model, timestamp)
        #   (input, output, cache_read,
        #    cache_create, model) (no id)     -> number of such lines
        self._seen: dict = {}

    def add(self, obj) -> None:
        if not isinstance(obj, dict):
            return
        msg = obj.get("message")
        if not isinstance(msg, dict):
            msg = {}
        usage = msg.get("usage") if isinstance(msg.get("usage"), dict) else obj.get("usage")
        if not isinstance(usage, dict):
            return
        model = _clean(msg.get("model"), _MODEL_MAX_CHARS)
        key = tuple(token_count(usage.get(k)) for k in _USAGE_KEYS) + (model,)
        mid = msg.get("id")
        if isinstance(mid, str) and mid:
            previous = self._seen.get(mid)
            stamp = previous[5] if previous else None
            if stamp is None:
                stamp = _clean(obj.get("timestamp"), _TIMESTAMP_MAX_CHARS) or None  # "" is null
            self._seen[mid] = key + (stamp,)
        else:
            self._seen[key] = self._seen.get(key, 0) + 1
        if not self.model and model is not None:
            self.model = model

    @property
    def has_usage(self) -> bool:
        return bool(self._seen)

    def _iter(self):
        """(record or aggregate key, count) pairs, first-seen order, without copying.

        Items 0-4 of the first element are input, output, cache_read, cache_create, model.
        """
        for key, value in self._seen.items():
            if isinstance(key, str):
                yield value, 1
            else:
                yield key, value

    @property
    def records(self) -> List[tuple]:
        """For a history rebuild: a new list of 7-tuples

            (input, output, cache_read, cache_create, model, timestamp, count)

        Tokens are PER RESPONSE: multiply by count. A record with a message.id has
        count 1. No-id aggregates have timestamp None. model is None if the line had
        none (price it with self.model). Order: timestamp None first, then by
        timestamp string; ties in first-seen order.
        """
        out = [value + (1,) if isinstance(key, str) else key + (None, value)
               for key, value in self._seen.items()]
        out.sort(key=lambda r: (r[5] is not None, r[5] or ""))
        return out

    def totals(self) -> Tuple[int, int, int, int]:
        """Summed (input, output, cache_read, cache_create), clamped to SQLite's range."""
        sums = [0, 0, 0, 0]
        for record, count in self._iter():
            for i in range(4):
                sums[i] += record[i] * count
        return tuple(min(v, _SQLITE_INT_MAX) for v in sums)

    def cost_usd(self, models: dict) -> float:
        """Each response priced with its own model (else the run's first); rounded once."""
        entries: dict = {}  # model -> resolved entry
        total = 0.0
        for record, count in self._iter():
            model = record[4] or self.model
            if model not in entries:
                entries[model] = resolve_pricing_entry(models, model)
            total += _entry_cost(entries[model], record[:4]) * count
        return round(total, 6)
