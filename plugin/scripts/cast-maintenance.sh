#!/usr/bin/env bash
# cast-maintenance.sh — Periodic CAST cleanup
# Run daily via cron or weekly via scheduled task
set -euo pipefail

CAST_DIR="${HOME}/.claude"
DB="${CAST_DIR}/cast.db"
LOG="${CAST_DIR}/logs/maintenance.log"

# shellcheck source=cast-sqlite-lib.sh
CAST_SCRIPTS_DIR="${CAST_SCRIPTS_DIR:-${CAST_DIR}/scripts}"
# Existence-checked before sourcing (do NOT collapse to
# `source X 2>/dev/null || source Y 2>/dev/null || true`): under `set -e`, bash 3.2
# treats `source` of a missing file as fatal even left-of-`||` — see cast-guard-lib.sh header.
_cast_sqlite_lib="${CAST_SCRIPTS_DIR}/cast-sqlite-lib.sh"
[[ -f "$_cast_sqlite_lib" ]] || _cast_sqlite_lib="$(dirname "$0")/cast-sqlite-lib.sh"
if [[ -f "$_cast_sqlite_lib" ]]; then
  # shellcheck source=cast-sqlite-lib.sh disable=SC1091
  source "$_cast_sqlite_lib" 2>/dev/null || true
fi
_cast_guard_lib="${CAST_SCRIPTS_DIR}/cast-guard-lib.sh"
[[ -f "$_cast_guard_lib" ]] || _cast_guard_lib="$(dirname "$0")/cast-guard-lib.sh"
if [[ -f "$_cast_guard_lib" ]]; then
  # shellcheck source=cast-guard-lib.sh disable=SC1091
  source "$_cast_guard_lib" 2>/dev/null || true
fi

log() { echo "[$(date -u '+%Y-%m-%dT%H:%M:%SZ')] $*" >> "$LOG"; }


# ---------------------------------------------------------------------------
# Source guard: allow tests to load the functions above without running the
# main execution body. Byte-identical launchd behavior when executed directly.
# ---------------------------------------------------------------------------
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
  # shellcheck disable=SC2317  # reachable when sourced: top-level return is valid there; || true guards the executed-context edge
  return 0 2>/dev/null || true
fi

# ---------------------------------------------------------------------------
# Main execution (only runs when executed, not when sourced)
# ---------------------------------------------------------------------------

log "Starting maintenance run"

# 1. (removed) Stale `agent_runs` reaping moved to scripts/cast-abandon-stale-runs.py.
#    Three uncoordinated reapers previously raced on `status='running'` + staleness,
#    so one event landed as 'abandoned' or 'failed' depending only on which fired
#    first. Single owner now writes 'abandoned' + abandoned_at + ended_at. (v10 I-2b)

# 1b. Mark stale running swarm sessions as ended (>1 day old)
stale_swarms=$(cast_sqlite "$DB" "SELECT COUNT(*) FROM swarm_sessions WHERE status='running' AND datetime(started_at) < datetime('now','-1 day');" 2>/dev/null || echo 0)
if [ "$stale_swarms" -gt 0 ]; then
  cast_sqlite "$DB" "UPDATE swarm_sessions SET status='ended', ended_at=strftime('%Y-%m-%dT%H:%M:%SZ','now') WHERE status='running' AND datetime(started_at) < datetime('now','-1 day');"
  log "Closed $stale_swarms stale swarm sessions"
fi

# 2. Prune event files older than 30 days (both .json and .jsonl.gz)
pruned=$(find "${CAST_DIR}/cast/events/" \( -name "*.json" -o -name "*.jsonl.gz" \) -mtime +30 -delete -print 2>/dev/null | wc -l | tr -d ' ')
log "Pruned $pruned event files (>30d)"

# 3. Prune agent-status files older than 24h (-mtime +0 means modified >24h ago)
pruned=$(find "${CAST_DIR}/agent-status/" -name "*.json" -mtime +0 -delete -print 2>/dev/null | wc -l | tr -d ' ')
log "Pruned $pruned status files (>24h)"

# 3b. Per-session state of sessions that never fired SessionEnd (>7d). -type f skips symlinked
#     entries; a symlinked or foreign-owned state dir is left alone.
#     A session still open after 7 days restarts its uptime clock and its BLOCKED escalation count.
state_dir="${CAST_DIR}/cast-state"
if [[ -d "$state_dir" && ! -L "$state_dir" && -O "$state_dir" ]]; then
  pruned=$(find "$state_dir" -maxdepth 1 -type f \( -name "cast-blocked-*.count" -o -name "cast-session-start-*.epoch" \) \
    -mtime +7 -delete -print 2>/dev/null | wc -l | tr -d ' ')
  log "Pruned $pruned session state files (>7d)"
fi

# 4. (removed 2026-10-04) git worktree prune follows symlinked .git/worktrees entries and empties the target; cleanup is the groomer's job.

# 5. sessions.total_cost_usd dropped in migration 022 (wave-3); backfill removed

# 6. Rotate large log files (>512KB)
for logfile in "${CAST_DIR}"/logs/*.log; do
  if [ -f "$logfile" ] && [ "$(stat -f%z "$logfile" 2>/dev/null || stat -c%s "$logfile" 2>/dev/null)" -gt 524288 ]; then
    tail -1000 "$logfile" > "${logfile}.tmp" && mv "${logfile}.tmp" "$logfile"
    log "Rotated $(basename "$logfile")"
  fi
done

# 7. Run agent memory staleness sweep
if [[ -f "${CAST_DIR}/scripts/cast-memory-staleness-sweep.sh" ]]; then
  bash "${CAST_DIR}/scripts/cast-memory-staleness-sweep.sh" >> "${CAST_DIR}/logs/staleness-sweep.log" 2>&1 || true
  log "Ran memory staleness sweep"
fi

# 7.5 Re-verify stale memory FILES (verified_at) whose refs all still resolve
if [[ -f "${CAST_DIR}/scripts/cast-verify-memories.py" ]]; then
  python3 -E -s "${CAST_DIR}/scripts/cast-verify-memories.py" --apply >> "${CAST_DIR}/logs/memory-verify.log" 2>&1 || true
  log "Ran memory file re-verification (see logs/memory-verify.log)"
fi

# 8. Collect cookbook drift dispatch events
if [[ -f "${CAST_DIR}/scripts/cast-cookbook-drift.sh" ]]; then
  bash "${CAST_DIR}/scripts/cast-cookbook-drift.sh" >> "${CAST_DIR}/logs/cookbook-drift.log" 2>&1 || true
  log "Collected cookbook drift events"
fi

# 9. Snapshot Anthropic rate limits
if [[ -f "${CAST_DIR}/scripts/cast-rate-check.py" ]]; then
  python3 -E -s "${CAST_DIR}/scripts/cast-rate-check.py" >> "${CAST_DIR}/logs/rate-check.log" 2>&1 || true
  log "Ran rate-limit check (see logs/rate-check.log)"
fi

# 9.5 Index new memory/incident/distillate rows into record_fts so fresh facts become injectable
if [[ -f "${CAST_DIR}/scripts/cast-ask-index.py" ]]; then
  for _k in memory incident distillate; do
    python3 -E -s "${CAST_DIR}/scripts/cast-ask-index.py" --kind "$_k" >> "${CAST_DIR}/logs/ask-index.log" 2>&1 || true
  done
  log "Indexed injection kinds into record_fts (see logs/ask-index.log)"
fi

# 10. Embed pending record_fts rows for semantic search (local Ollama; fail-open if not running)
if [[ -f "${CAST_DIR}/scripts/cast-ask-index.py" ]]; then
  python3 -E -s "${CAST_DIR}/scripts/cast-ask-index.py" --embed >> "${CAST_DIR}/logs/ask-embed.log" 2>&1 || true
  log "Ran record_embed pass (see logs/ask-embed.log)"
fi

# 11. Detect rules-core drift: repo rules-core/ vs live ~/.claude/rules/ (advisory
# only — never abort maintenance on drift). See scripts/cast-rules-drift.sh header
# for why this can't just be bin/cast doctor (dormant until a tap release).
if [[ -f "${CAST_DIR}/scripts/cast-rules-drift.sh" ]]; then
  bash "${CAST_DIR}/scripts/cast-rules-drift.sh" >> "${CAST_DIR}/logs/rules-drift.log" 2>&1 || true
  log "Checked rules-core drift (see logs/rules-drift.log)"
fi

log "Maintenance complete"
