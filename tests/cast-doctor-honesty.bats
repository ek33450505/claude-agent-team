#!/usr/bin/env bats
# Tests for the cast doctor honesty surface (section 13)
# Encodes the honest-degradation contract: missing table = INFO, not green OK.

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'

REPO_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
CAST_BIN="$REPO_DIR/bin/cast"

# DDL for the three honesty tables (sourced from scripts/cast-db-init.sh)
# code_ref_checks was RETIRED in v9 Phase C U7b — removed from fixture.
_create_honesty_tables() {
  local db="$1"
  sqlite3 "$db" <<'SQL'
CREATE TABLE IF NOT EXISTS agent_hallucinations (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    session_id TEXT,
    agent_name TEXT NOT NULL,
    claim_type TEXT NOT NULL,
    claimed_value TEXT,
    actual_value TEXT,
    verified INTEGER DEFAULT 0,
    timestamp TEXT
);
CREATE TABLE IF NOT EXISTS completeness_events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    agent TEXT NOT NULL,
    truncated_at TEXT NOT NULL,
    snippet TEXT,
    severity TEXT DEFAULT 'MEDIUM',
    created_at TEXT DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE IF NOT EXISTS agent_protocol_violations (
    id           INTEGER PRIMARY KEY AUTOINCREMENT,
    session_id   TEXT,
    agent_type   TEXT NOT NULL,
    agent_id     TEXT,
    batch_id     INTEGER,
    violation    TEXT NOT NULL,
    pattern      TEXT,
    timestamp    TEXT NOT NULL,
    raw_excerpt  TEXT
);
SQL
}

# Minimal cast.db with the required tables that cast doctor checks before the
# honesty block (sessions, agent_runs, routing_events, etc.)
_create_minimal_core_tables() {
  local db="$1"
  sqlite3 "$db" <<'SQL'
CREATE TABLE IF NOT EXISTS sessions (id TEXT PRIMARY KEY, started_at TEXT, ended_at TEXT, model TEXT, project_dir TEXT, session_type TEXT, input_tokens INTEGER DEFAULT 0, output_tokens INTEGER DEFAULT 0, cache_read_tokens INTEGER DEFAULT 0, cache_write_tokens INTEGER DEFAULT 0, cost_usd REAL DEFAULT 0.0, duration_ms INTEGER, tool_uses INTEGER DEFAULT 0, outcome TEXT);
CREATE TABLE IF NOT EXISTS agent_runs (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT, agent_name TEXT, started_at TEXT, ended_at TEXT, status TEXT, duration_ms INTEGER, tool_uses INTEGER, outcome TEXT);
CREATE TABLE IF NOT EXISTS routing_events (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT, matched_route TEXT, event_type TEXT, data TEXT, timestamp TEXT);
CREATE TABLE IF NOT EXISTS agent_memories (id INTEGER PRIMARY KEY AUTOINCREMENT, agent_name TEXT, key TEXT, value TEXT, confidence REAL DEFAULT 1.0, last_validated_at TEXT, created_at TEXT, updated_at TEXT);
CREATE TABLE IF NOT EXISTS stream_events (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT, event_type TEXT, data TEXT, timestamp TEXT);
CREATE TABLE IF NOT EXISTS swarm_sessions (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, status TEXT, created_at TEXT);
CREATE TABLE IF NOT EXISTS teammate_runs (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT, teammate_name TEXT, started_at TEXT, status TEXT);
CREATE TABLE IF NOT EXISTS teammate_messages (id INTEGER PRIMARY KEY AUTOINCREMENT, run_id INTEGER, role TEXT, content TEXT, ts TEXT);
CREATE TABLE IF NOT EXISTS tool_call_failures (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT, tool_name TEXT, error TEXT, timestamp TEXT);
CREATE TABLE IF NOT EXISTS agent_truncations (id TEXT PRIMARY KEY, session_id TEXT, agent_name TEXT, truncated_at TEXT, severity TEXT, snippet TEXT);
CREATE TABLE IF NOT EXISTS injection_log (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT, injected_at TEXT, source TEXT, content_preview TEXT);
CREATE TABLE IF NOT EXISTS quality_gates (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT, gate_name TEXT, result TEXT, timestamp TEXT);
CREATE TABLE IF NOT EXISTS dispatch_decisions (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT, agent_name TEXT, reason TEXT, timestamp TEXT);
CREATE TABLE IF NOT EXISTS task_queue (id INTEGER PRIMARY KEY AUTOINCREMENT, task_name TEXT, agent TEXT, status TEXT, created_at TEXT, updated_at TEXT);
CREATE TABLE IF NOT EXISTS routines (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, agent TEXT, schedule TEXT, status TEXT, last_run TEXT);
CREATE TABLE IF NOT EXISTS incidents (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT, severity TEXT, description TEXT, timestamp TEXT);
CREATE TABLE IF NOT EXISTS plan_sessions (id INTEGER PRIMARY KEY AUTOINCREMENT, plan_file TEXT, status TEXT, started_at TEXT, ended_at TEXT);
CREATE TABLE IF NOT EXISTS memory_consolidation_runs (id INTEGER PRIMARY KEY AUTOINCREMENT, ran_at TEXT, merged_count INTEGER, pruned_count INTEGER);
CREATE TABLE IF NOT EXISTS archived_memories (id INTEGER PRIMARY KEY AUTOINCREMENT, agent_name TEXT, key TEXT, value TEXT, archived_at TEXT);
CREATE TABLE IF NOT EXISTS budgets (id INTEGER PRIMARY KEY AUTOINCREMENT, period TEXT, budget_usd REAL, spent_usd REAL, updated_at TEXT);
CREATE TABLE IF NOT EXISTS schema_migrations (version INTEGER PRIMARY KEY, applied_at TEXT);
SQL
}

setup() {
  load 'helpers/setup'
  setup_temp_home  # sets HOME to a temp dir; exports ORIG_HOME
  mkdir -p "$HOME/.claude"
  export CAST_DB_PATH="$HOME/.claude/cast.db"
  export CLAUDE_SUBPROCESS=0
  # No CAST_AGENTS_DIR override: bin/cast now guards it (${CAST_AGENTS_DIR:-
  # ${HOME}/.claude/agents}), so leaving it unset lets doctor fall through to
  # its own default of ${HOME}/.claude/agents — i.e. this temp HOME's fixture
  # dir. Tests that need a populated roster mkdir -p + drop .md fixtures
  # there directly (see the protocol-violations roster-split tests below);
  # this keeps the suite hermetic instead of depending on the real repo's
  # agents/core contents. A prior version of this line pointed at
  # "$REPO_DIR/agents/core" but that override was silently ignored by
  # bin/cast (no guard existed) until 2026-08-14 — removed rather than kept,
  # since making it live here would break the empty-roster test below, which
  # needs an on-demand-empty directory that a real, always-populated repo
  # dir can't provide.
}

teardown() {
  teardown_temp_home
}

# ── Helper: run cast doctor and capture combined stdout+stderr ───────────────
_run_doctor() {
  run bash "$CAST_BIN" doctor 2>&1
}

# ── Test 1: Tables absent — no honesty tables provisioned ───────────────────
@test "tables absent: reports INFO 'no data yet' for each honesty table" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  # Do NOT create any of the three honesty tables

  _run_doctor

  # Should contain the INFO 'no data yet' pattern for all three honesty tables
  # (code_ref_checks was retired in v9 Phase C U7b)
  assert_output --partial "agent_hallucinations — no data yet"
  assert_output --partial "completeness_events — no data yet"
  assert_output --partial "agent_protocol_violations — no data yet"
}

@test "tables absent: does NOT print green OK for honesty tables" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  # Do NOT create any of the three honesty tables

  _run_doctor

  # Must not report a clean OK for these tables (that would be the deep-research bug)
  # (code_ref_checks was retired in v9 Phase C U7b)
  refute_output --partial "agent_hallucinations — none in last 7d"
  refute_output --partial "completeness_events — none in last 7d"
  refute_output --partial "agent_protocol_violations — none in last 7d"
}

# ── Test 2: DB unreadable — cast.db is not a valid SQLite file ───────────────
@test "unreadable db: cast doctor does not crash and honesty block reports unavailable" {
  # Overwrite cast.db with a non-sqlite file
  echo "notadb" > "$CAST_DB_PATH"

  # cast doctor will fail the first db accessibility check, but should
  # exit cleanly (not crash with unhandled error)
  run bash "$CAST_BIN" doctor 2>&1

  # The command must complete (exit may be non-zero due to db check failing,
  # but it must not produce an uncaught error / crash exit > 1 from bash -e)
  # We check that the output contains an 'unavailable' or error message,
  # and that it does NOT contain the green OK honesty lines.
  refute_output --partial "agent_hallucinations — none in last 7d"
  refute_output --partial "completeness_events — none in last 7d"
  # Output should mention cast.db is not accessible (from section 1 of doctor)
  assert_output --partial "cast.db not accessible"
}

# ── Test 3: Tables present, 0 rows — all-OK state ───────────────────────────
@test "present empty tables: reports OK 'none in last 7d' for each" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"
  # Tables exist but no rows inserted

  _run_doctor

  assert_output --partial "agent_hallucinations — none in last 7d"
  assert_output --partial "completeness_events — none in last 7d"
  assert_output --partial "agent_protocol_violations — none in last 7d"
  # code_ref_checks was retired in v9 Phase C U7b — not asserted
}

@test "present empty tables: does NOT show INFO 'no data yet'" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  _run_doctor

  refute_output --partial "agent_hallucinations — no data yet"
  refute_output --partial "completeness_events — no data yet"
  refute_output --partial "agent_protocol_violations — no data yet"
  # code_ref_checks was retired in v9 Phase C U7b — not asserted
}

# ── Test 4: Tables present and populated ────────────────────────────────────
@test "populated tables: reports WARN with count and per-agent breakdown" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  # Insert 2 hallucinations for code-writer (recent)
  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_hallucinations (agent_name, claim_type, claimed_value, actual_value, verified, timestamp)
VALUES ('code-writer', 'file_exists', '/some/file.ts', '[NOT FOUND]', 0, datetime('now', '-1 hour'));
INSERT INTO agent_hallucinations (agent_name, claim_type, claimed_value, actual_value, verified, timestamp)
VALUES ('code-writer', 'file_exists', '/other/file.ts', '[NOT FOUND]', 0, datetime('now', '-2 hours'));
SQL

  # Insert 1 completeness_event severity HIGH (recent)
  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO completeness_events (agent, truncated_at, snippet, severity)
VALUES ('debugger', datetime('now', '-30 minutes'), 'Status: ...', 'HIGH');
SQL

  _run_doctor

  # agent_hallucinations: 2 flagged, breakdown shows code-writer
  assert_output --partial "agent_hallucinations — 2 flagged"
  assert_output --partial "code-writer"

  # completeness_events: 1 flagged, HIGH severity
  assert_output --partial "completeness_events — 1 flagged"
  assert_output --partial "HIGH"
}

@test "populated hallucinations: does NOT report OK or 'none in last 7d'" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_hallucinations (agent_name, claim_type, claimed_value, actual_value, verified, timestamp)
VALUES ('code-writer', 'file_exists', '/some/file.ts', '[NOT FOUND]', 0, datetime('now', '-1 hour'));
SQL

  _run_doctor

  refute_output --partial "agent_hallucinations — none in last 7d"
  refute_output --partial "agent_hallucinations — no data yet"
}

@test "old rows outside 7d window are ignored: reports none in last 7d" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  # Insert a hallucination 8 days ago — outside the 7d window
  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_hallucinations (agent_name, claim_type, claimed_value, actual_value, verified, timestamp)
VALUES ('code-writer', 'file_exists', '/old/file.ts', '[NOT FOUND]', 0, datetime('now', '-8 days'));
SQL

  _run_doctor

  # Should show OK, not WARN — old row is outside the window
  assert_output --partial "agent_hallucinations — none in last 7d"
  refute_output --partial "agent_hallucinations — 1 flagged"
}

# ── Test: protocol violations — roster vs unclassifiable split ──────────────
# Reporting-only regrouping of agent_protocol_violations by whether agent_type
# resolves against the installed .md roster (setup() points CAST_AGENTS_DIR at
# the real agents/core, so 'commit' and 'frontend-writer' are real roster
# agents; 'census-writer'/'lane-mi' are not — matching the ad-hoc Workflow
# agent names that motivated this split).
#
# NOTE: bin/cast:21 resolves CAST_AGENTS_DIR unconditionally to
# ${HOME}/.claude/agents — it does NOT honor a pre-exported override (no
# ${CAST_AGENTS_DIR:-default} guard), unlike CAST_REPO_DIR/CAST_DB_PATH. This
# file's setup() exports CAST_AGENTS_DIR="$REPO_DIR/agents/core", which is
# therefore a no-op for doctor. These tests build the fixture roster directly
# under ${HOME}/.claude/agents instead — the same workaround already used by
# tests/cast-doctor-expansion.bats. Flagged as a pre-existing concern in the
# handoff rather than fixed here (out of scope for this dispatch).
@test "protocol violations: known roster agent lands in 'roster agents' bucket" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  mkdir -p "${HOME}/.claude/agents"
  echo 'fixture' > "${HOME}/.claude/agents/commit.md"

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_protocol_violations (agent_type, violation, timestamp)
VALUES ('commit', 'missing_formality', datetime('now', '-1 hour'));
INSERT INTO agent_protocol_violations (agent_type, violation, timestamp)
VALUES ('commit', 'handoff_schema_violation', datetime('now', '-2 hours'));
SQL

  _run_doctor

  assert_output --partial "agent_protocol_violations — 2 flagged"
  assert_output --partial "roster agents: 2 flagged"
  assert_output --partial "commit"
}

@test "protocol violations: unknown agent_type lands in 'unclassifiable' bucket, not roster" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  # Roster must be non-empty for the split to activate; 'commit' is present
  # but unused here so the split runs against a real (if minimal) roster.
  mkdir -p "${HOME}/.claude/agents"
  echo 'fixture' > "${HOME}/.claude/agents/commit.md"

  # 'census-writer' is an ad-hoc Workflow agent name, not an installed roster agent
  sqlite3 "$CAST_DB_PATH" \
    "INSERT INTO agent_protocol_violations (agent_type, violation, timestamp) VALUES ('census-writer', 'missing_formality', datetime('now', '-1 hour'));"

  _run_doctor

  assert_output --partial "agent_protocol_violations — 1 flagged"
  assert_output --partial "unclassifiable (named dispatch or ad-hoc agent): 1 flagged"
  assert_output --partial "roster agents: 0 flagged"
  assert_output --partial "census-writer"
  # non-alarming: never given the Status contract, so never a WARN glyph tied to this bucket
  assert_output --partial "cannot attribute to a roster agent"
}

# ── '<agent-type>__<label>' convention (working-conventions.md, 2026-08-14) ──
# Roster dispatches SHOULD be named this way so a custom Agent-tool `name`
# (which overwrites agent_type in the hook payload) stays classifiable. The
# part before the FIRST '__' is matched against the roster; '__' alone is
# never trusted — only an actual roster match promotes the row.
@test "protocol violations: '__'-delimited dispatch resolves via its prefix (rule 2 match)" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  mkdir -p "${HOME}/.claude/agents"
  echo 'fixture' > "${HOME}/.claude/agents/backend-writer.md"

  sqlite3 "$CAST_DB_PATH" \
    "INSERT INTO agent_protocol_violations (agent_type, violation, timestamp) VALUES ('backend-writer__unit1-advisory', 'missing_formality', datetime('now', '-1 hour'));"

  _run_doctor

  assert_output --partial "agent_protocol_violations — 1 flagged"
  assert_output --partial "roster agents: 1 flagged"
  assert_output --partial "unclassifiable (named dispatch or ad-hoc agent): 0 flagged"
  assert_output --partial "backend-writer__unit1-advisory"
}

@test "protocol violations: '__'-prefix that does NOT match the roster falls through to unclassifiable (rule 2 non-match)" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  # Roster must be non-empty for the split to activate; 'backend-writer' is
  # present but irrelevant to 'not-an-agent' — the '__' must NOT be trusted
  # on its own.
  mkdir -p "${HOME}/.claude/agents"
  echo 'fixture' > "${HOME}/.claude/agents/backend-writer.md"

  sqlite3 "$CAST_DB_PATH" \
    "INSERT INTO agent_protocol_violations (agent_type, violation, timestamp) VALUES ('not-an-agent__some-label', 'missing_formality', datetime('now', '-1 hour'));"

  _run_doctor

  assert_output --partial "agent_protocol_violations — 1 flagged"
  assert_output --partial "roster agents: 0 flagged"
  assert_output --partial "unclassifiable (named dispatch or ad-hoc agent): 1 flagged"
  assert_output --partial "not-an-agent__some-label"
}

@test "protocol violations: historical agent_type with no '__' still classifies via verbatim match (rule 1 unaffected)" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  mkdir -p "${HOME}/.claude/agents"
  echo 'fixture' > "${HOME}/.claude/agents/commit.md"

  # No '__' anywhere — this is the pre-convention shape every existing row has.
  sqlite3 "$CAST_DB_PATH" \
    "INSERT INTO agent_protocol_violations (agent_type, violation, timestamp) VALUES ('commit', 'missing_formality', datetime('now', '-1 hour'));"

  _run_doctor

  assert_output --partial "agent_protocol_violations — 1 flagged"
  assert_output --partial "roster agents: 1 flagged"
  assert_output --partial "unclassifiable (named dispatch or ad-hoc agent): 0 flagged"
}

@test "protocol violations: roster and unclassifiable totals reconcile with the ungrouped total" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  mkdir -p "${HOME}/.claude/agents"
  echo 'fixture' > "${HOME}/.claude/agents/commit.md"
  echo 'fixture' > "${HOME}/.claude/agents/frontend-writer.md"

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_protocol_violations (agent_type, violation, timestamp) VALUES ('commit', 'missing_formality', datetime('now', '-1 hour'));
INSERT INTO agent_protocol_violations (agent_type, violation, timestamp) VALUES ('frontend-writer', 'missing_formality', datetime('now', '-1 hour'));
INSERT INTO agent_protocol_violations (agent_type, violation, timestamp) VALUES ('census-writer', 'missing_formality', datetime('now', '-1 hour'));
INSERT INTO agent_protocol_violations (agent_type, violation, timestamp) VALUES ('lane-mi', 'missing_formality', datetime('now', '-1 hour'));
SQL

  _run_doctor

  # ungrouped total = 4; roster (commit, frontend-writer) = 2; unclassifiable (census-writer, lane-mi) = 2
  assert_output --partial "agent_protocol_violations — 4 flagged"
  assert_output --partial "roster agents: 2 flagged"
  assert_output --partial "unclassifiable (named dispatch or ad-hoc agent): 2 flagged"
}

@test "protocol violations: empty roster directory reports split unavailable, never a false '0 roster violations'" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" \
    "INSERT INTO agent_protocol_violations (agent_type, violation, timestamp) VALUES ('commit', 'missing_formality', datetime('now', '-1 hour'));"

  # ${HOME}/.claude/agents exists but is empty — roster cannot be resolved,
  # so the split must degrade honestly instead of reading as "checked and clean".
  mkdir -p "${HOME}/.claude/agents"

  _run_doctor

  # Ungrouped total must still be visible so the numbers reconcile
  assert_output --partial "agent_protocol_violations — 1 flagged"
  # The split must say it could not be computed...
  assert_output --partial "roster split unavailable"
  assert_output --partial "showing ungrouped total only"
  # ...and must NEVER render as a green/zero roster bucket
  refute_output --partial "roster agents: 0 flagged"
}

# ── Test 7: redaction failures — WARN path ──────────────────────────────────
@test "redaction failures: WARN when [REDACTION_FAILED] row exists in dispatch_decisions" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  # Minimal fixture uses simplified dispatch_decisions schema; add prompt_snippet
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE dispatch_decisions ADD COLUMN prompt_snippet TEXT;" 2>/dev/null || true
  # incidents needs its redaction-check columns even with 0 rows, or the
  # per-row query errors out (see the "query error" test below)
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE incidents ADD COLUMN problem_summary TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE incidents ADD COLUMN fix_summary TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE incidents ADD COLUMN resolution_status TEXT;" 2>/dev/null || true

  # Plant a [REDACTION_FAILED] marker row
  sqlite3 "$CAST_DB_PATH" \
    "INSERT INTO dispatch_decisions (prompt_snippet) VALUES ('[REDACTION_FAILED]');"

  _run_doctor

  assert_output --partial "redaction failures recorded"
  assert_output --partial "cast-redact fell back to marker"
  assert_output --partial "dispatch_decisions: 1"
  assert_output --partial "incidents unresolved: 0"
}

@test "redaction failures: WARN when [REDACTION_FAILED] incident has an unresolved (open) status" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  # Minimal fixture uses simplified incidents schema; add redacted-text + resolution columns
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE incidents ADD COLUMN problem_summary TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE incidents ADD COLUMN fix_summary TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE incidents ADD COLUMN resolution_status TEXT;" 2>/dev/null || true

  # Plant a [REDACTION_FAILED] marker in problem_summary, explicitly unresolved
  sqlite3 "$CAST_DB_PATH" \
    "INSERT INTO incidents (problem_summary, resolution_status) VALUES ('[REDACTION_FAILED]', 'open');"

  _run_doctor

  assert_output --partial "redaction failures recorded"
  assert_output --partial "cast-redact fell back to marker"
  assert_output --partial "incidents unresolved: 1"
}

@test "redaction failures: NULL resolution_status counts as unresolved (WARN), never assumed triaged" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE incidents ADD COLUMN problem_summary TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE incidents ADD COLUMN fix_summary TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE incidents ADD COLUMN resolution_status TEXT;" 2>/dev/null || true

  # Plant a marker row and leave resolution_status NULL (never set)
  sqlite3 "$CAST_DB_PATH" \
    "INSERT INTO incidents (problem_summary) VALUES ('[REDACTION_FAILED]');"

  _run_doctor

  assert_output --partial "redaction failures recorded"
  assert_output --partial "incidents unresolved: 1"
  refute_output --partial "redaction failures triaged"
}

# ── Test 7f: redaction failures — triaged incidents get a visible, non-WARN line ──
@test "redaction failures: triaged (fixed/wont-fix) incidents do NOT warn but ARE reported" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE incidents ADD COLUMN problem_summary TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE incidents ADD COLUMN fix_summary TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE incidents ADD COLUMN resolution_status TEXT;" 2>/dev/null || true

  # Two marker rows, both triaged — one fixed, one wont-fix. Neither should
  # leave a WARN with no operator path to clear it short of deleting rows.
  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO incidents (problem_summary, resolution_status) VALUES ('[REDACTION_FAILED]', 'fixed');
INSERT INTO incidents (fix_summary, resolution_status) VALUES ('[REDACTION_FAILED]', 'wont-fix');
SQL

  _run_doctor

  # Must NOT render as a permanent WARN
  refute_output --partial "redaction failures recorded"
  # Must NOT go silent either — the record should read "this happened, it was triaged"
  assert_output --partial "redaction failures triaged"
  assert_output --partial "2 incident marker row(s) resolved"
}

# ── Test 7g: redaction failures — incidents query error must not render false green ──
@test "redaction failures: incidents query error surfaces as unavailable, not a false OK/green" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  # Deliberately do NOT add problem_summary/fix_summary/resolution_status —
  # the redaction incidents query will fail with 'no such column'.

  _run_doctor

  # Must not silently render as healthy (no WARN, no OK-triaged line built off a false 0)
  refute_output --partial "redaction failures recorded"
  refute_output --partial "redaction failures triaged"
  # Must surface the query failure explicitly instead of going silent
  assert_output --partial "unable to verify triage status"
}

# ── Test 8: redaction failures — quiet pass ──────────────────────────────────
@test "redaction failures: silent when no [REDACTION_FAILED] rows exist" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  # Add prompt_snippet column (minimal fixture omits it)
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE dispatch_decisions ADD COLUMN prompt_snippet TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE incidents ADD COLUMN problem_summary TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE incidents ADD COLUMN fix_summary TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE incidents ADD COLUMN resolution_status TEXT;" 2>/dev/null || true

  # Plant a normal (non-marker) row
  sqlite3 "$CAST_DB_PATH" \
    "INSERT INTO dispatch_decisions (prompt_snippet) VALUES ('normal prompt snippet');"

  _run_doctor

  refute_output --partial "redaction failures recorded"
  refute_output --partial "cast-redact fell back to marker"
  refute_output --partial "redaction failures triaged"
  refute_output --partial "unable to verify triage status"
}

# ── Test 5: silent truncations (maxTurns) — WARN path ───────────────────────
@test "silent truncations: WARN when stuck-running row older than 2h exists" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  # The minimal DDL uses agent_name; add the production column names idempotently
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN abandoned_at TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN response TEXT;" 2>/dev/null || true

  # Insert a row stuck in running state for 3h (pre-reaper, not yet abandoned);
  # response left NULL — this is the genuine no_output/maxTurns signature.
  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, started_at, status)
VALUES ('test-writer', datetime('now', '-3 hours'), 'running');
SQL

  _run_doctor

  assert_output --partial "agent runs that stopped without Status — 1 in last 7d"
  assert_output --partial "test-writer"
  assert_output --partial "likely maxTurns cap hit"
}

# ── Test 6: silent truncations (maxTurns) — OK path ─────────────────────────
@test "silent truncations: OK when no qualifying rows exist" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  # Add production column names the minimal DDL omits (idempotent)
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN abandoned_at TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN response TEXT;" 2>/dev/null || true

  # Insert a recent running row (only 30 minutes old — within the 2h threshold)
  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, started_at, status)
VALUES ('code-writer', datetime('now', '-30 minutes'), 'running');
SQL

  _run_doctor

  assert_output --partial "agent runs that stopped without Status — none in last 7d"
  refute_output --partial "agent runs that stopped without Status — 1 in last 7d"
}

# ── Test 5b: silent truncations — ISO-T/Z stuck-running row (raw-compare regression) ──
# Production writes started_at as ISO-8601 with a 'T' separator
# (YYYY-MM-DDTHH:MM:SSZ), not sqlite3's own space-separated datetime() format
# that Test 5 above happens to use. A raw string compare against
# datetime('now',...) never matches a same-day 'T'-separated timestamp
# ('T' 0x54 sorts after ' ' 0x20), so the WHERE clause must wrap started_at
# in datetime(...) to normalize it. This is the assertion that fails on the
# pre-fix raw-compare WHERE clause.
@test "silent truncations: WARN when stuck-running row is 3h-stale in ISO-T/Z format" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN abandoned_at TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN response TEXT;" 2>/dev/null || true

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, started_at, status)
VALUES ('test-writer', strftime('%Y-%m-%dT%H:%M:%SZ', 'now', '-3 hours'), 'running');
SQL

  _run_doctor

  assert_output --partial "agent runs that stopped without Status — 1 in last 7d"
  assert_output --partial "test-writer"
  assert_output --partial "likely maxTurns cap hit"
}

# ── Test 5c: silent truncations — legacy 'failed' reaper rows (backward-compat arm) ──
# Before v10 I-2b, two reapers wrote status='failed' (not 'abandoned') for the
# same silent-truncation event. Those historical rows are left untouched and
# must still surface here, keyed on ended_at (ISO-T/Z), which most of them have.
@test "silent truncations: WARN when legacy status='failed' row has ended_at within 7d" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN abandoned_at TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN response TEXT;" 2>/dev/null || true

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, started_at, ended_at, status)
VALUES ('debugger', strftime('%Y-%m-%dT%H:%M:%SZ', 'now', '-2 days', '-1 hour'),
        strftime('%Y-%m-%dT%H:%M:%SZ', 'now', '-2 days'), 'failed');
SQL

  _run_doctor

  assert_output --partial "agent runs that stopped without Status — 1 in last 7d"
  assert_output --partial "debugger"
}

# ── Test 5d: silent truncations — fresh ISO-T/Z running row still discriminates ──
# Guards against a fix that over-corrects into matching everything: a 30-minute-old
# running row in the real ISO-T/Z production format must NOT be reported.
@test "silent truncations: OK when fresh ISO-T/Z running row is within the 2h threshold" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN abandoned_at TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN response TEXT;" 2>/dev/null || true

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, started_at, status)
VALUES ('code-writer', strftime('%Y-%m-%dT%H:%M:%SZ', 'now', '-30 minutes'), 'running');
SQL

  _run_doctor

  assert_output --partial "agent runs that stopped without Status — none in last 7d"
  refute_output --partial "agent runs that stopped without Status — 1 in last 7d"
}

# ── Test 5e: silent truncations — cause classification by `response` content ──
# The count was never wrong; the ATTRIBUTION was. Most abandoned/failed rows
# carry a populated response ending in a plan session-limit message, which is
# NOT a maxTurns cap hit and is not fixed by narrowing dispatch scope.
@test "silent truncations: session-limit response classifies as session_limit, not maxTurns" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN abandoned_at TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN response TEXT;" 2>/dev/null || true

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, abandoned_at, status, response)
VALUES ('workflow-subagent', datetime('now', '-1 day'), 'abandoned',
        'Working on the fix now. You''ve hit your session limit · resets 6:10pm (America/New_York)');
SQL

  _run_doctor

  assert_output --partial "agent runs that stopped without Status — 1 in last 7d"
  assert_output --partial "session_limit"
  assert_output --partial "hit the plan 5-hour (session) limit"
  refute_output --partial "likely maxTurns cap hit"
}

@test "silent truncations: 5-hour-limit response classifies as session_limit, not maxTurns" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN abandoned_at TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN response TEXT;" 2>/dev/null || true

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, abandoned_at, status, response)
VALUES ('workflow-subagent', datetime('now', '-1 day'), 'abandoned',
        'Working on the fix now. You''ve hit your 5-hour limit · resets 6:10pm (America/New_York)');
SQL

  _run_doctor

  assert_output --partial "agent runs that stopped without Status — 1 in last 7d"
  assert_output --partial "session_limit   1"
  assert_output --partial "hit the plan 5-hour (session) limit"
  refute_output --partial "likely maxTurns cap hit"
}

@test "silent truncations: PARTIAL response with the 5-hour-limit message classifies as session_limit" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN abandoned_at TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN response TEXT;" 2>/dev/null || true

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, abandoned_at, status, response)
VALUES ('workflow-subagent', datetime('now', '-1 day'), 'abandoned',
        '[PARTIAL — recovered from transcript; SubagentStop never fired] You''ve hit your 5-hour limit · resets 6:10pm (America/New_York)');
SQL

  _run_doctor

  assert_output --partial "agent runs that stopped without Status — 1 in last 7d"
  assert_output --partial "session_limit   1"
  assert_output --partial "hit the plan 5-hour (session) limit"
  refute_output --partial "SubagentStop never fired"
}

@test "silent truncations: completed report merely mentioning the 5-hour limit is not session_limit" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN abandoned_at TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN response TEXT;" 2>/dev/null || true

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, abandoned_at, status, response)
VALUES ('researcher', datetime('now', '-1 day'), 'abandoned',
        'Report: usage resets under the 5-hour limit. Status: DONE');
SQL

  _run_doctor

  assert_output --partial "agent runs that stopped without Status — 1 in last 7d"
  assert_output --partial "completed       1"
  refute_output --partial "session_limit"
}

@test "silent truncations: NULL response classifies as no_output and gets maxTurns advice" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN abandoned_at TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN response TEXT;" 2>/dev/null || true

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, abandoned_at, status, response)
VALUES ('backend-writer', datetime('now', '-1 day'), 'abandoned', NULL);
SQL

  _run_doctor

  assert_output --partial "agent runs that stopped without Status — 1 in last 7d"
  assert_output --partial "no_output"
  assert_output --partial "likely maxTurns cap hit"
}

@test "silent truncations: '[NO RESPONSE' marker classifies as no_output, not completed" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN abandoned_at TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN response TEXT;" 2>/dev/null || true

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, abandoned_at, status, response)
VALUES ('debugger', datetime('now', '-1 day'), 'abandoned', '[NO RESPONSE recorded — reaped]');
SQL

  _run_doctor

  assert_output --partial "agent runs that stopped without Status — 1 in last 7d"
  assert_output --partial "no_output"
  assert_output --partial "likely maxTurns cap hit"
}

@test "silent truncations: '[PARTIAL' prefix classifies as partial" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN abandoned_at TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN response TEXT;" 2>/dev/null || true

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, abandoned_at, status, response)
VALUES ('frontend-writer', datetime('now', '-1 day'), 'abandoned',
        '[PARTIAL — recovered from transcript; SubagentStop never fired] Wrote 3 of 5 files.');
SQL

  _run_doctor

  assert_output --partial "agent runs that stopped without Status — 1 in last 7d"
  assert_output --partial "partial"
  assert_output --partial "SubagentStop never fired"
}

@test "silent truncations: mixed session-limit + no-output rows reconcile total and per-bucket counts" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN abandoned_at TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN response TEXT;" 2>/dev/null || true

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, abandoned_at, status, response)
VALUES ('workflow-subagent', datetime('now', '-1 day'), 'abandoned',
        'Done for now. You''ve hit your session limit · resets 6:10pm (America/New_York)');
INSERT INTO agent_runs (agent, abandoned_at, status, response)
VALUES ('code-writer', datetime('now', '-1 day'), 'abandoned', NULL);
SQL

  _run_doctor

  assert_output --partial "agent runs that stopped without Status — 2 in last 7d"
  assert_output --partial "no_output       1"
  assert_output --partial "session_limit   1"
}

# ── Test 8b: precedence lock — a row carrying BOTH markers must classify as
# session_limit, not partial. On the live DB, 423 of 432 qualifying rows
# carry BOTH the [PARTIAL prefix (SubagentStop never fired) AND a session
# session-limit message — they land in session_limit only because that WHEN
# arm precedes the [PARTIAL arm in the CASE statement. That precedence is
# correct (session limit is the actionable cause) but nothing asserted it;
# reordering the two arms would silently flip all 423 rows with every other
# test still green. This test is mutation-provable: swap the session_limit
# and partial WHEN arms and this test must fail.
@test "silent truncations: response carrying BOTH session-limit and PARTIAL markers classifies as session_limit (precedence lock)" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN abandoned_at TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN response TEXT;" 2>/dev/null || true

  # Exact production shape: the [PARTIAL prefix immediately followed by a
  # session-limit message in the same response string.
  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, abandoned_at, status, response)
VALUES ('workflow-subagent', datetime('now', '-1 day'), 'abandoned',
        '[PARTIAL — recovered from transcript; SubagentStop never fired] You''ve hit your session limit · resets 6:10pm (America/New_York)');
SQL

  _run_doctor

  assert_output --partial "agent runs that stopped without Status — 1 in last 7d"
  assert_output --partial "session_limit   1"
  assert_output --partial "hit the plan 5-hour (session) limit"
  refute_output --partial "partial"
}

# ── Test 8c: reconciliation — one row of each of the four buckets, counts
# must sum to the headline total. A row falling through every WHEN arm
# (impossible today since the ELSE arm catches everything, but this is the
# regression guard against a future arm reorder introducing a gap) cannot
# go silently missing from the per-bucket breakdown.
@test "silent truncations: one row per bucket (no_output, session_limit, partial, completed) reconciles total to per-bucket sum" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN abandoned_at TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN response TEXT;" 2>/dev/null || true

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, abandoned_at, status, response)
VALUES ('backend-writer', datetime('now', '-1 day'), 'abandoned', NULL);
INSERT INTO agent_runs (agent, abandoned_at, status, response)
VALUES ('workflow-subagent', datetime('now', '-1 day'), 'abandoned',
        'Done for now. You''ve hit your session limit · resets 6:10pm (America/New_York)');
INSERT INTO agent_runs (agent, abandoned_at, status, response)
VALUES ('frontend-writer', datetime('now', '-1 day'), 'abandoned',
        '[PARTIAL — recovered from transcript; SubagentStop never fired] Wrote 3 of 5 files.');
INSERT INTO agent_runs (agent, abandoned_at, status, response)
VALUES ('code-reviewer', datetime('now', '-1 day'), 'abandoned', 'Full response recorded. Status: DONE');
SQL

  _run_doctor

  assert_output --partial "agent runs that stopped without Status — 4 in last 7d"
  assert_output --partial "no_output       1"
  assert_output --partial "session_limit   1"
  assert_output --partial "partial         1"
  assert_output --partial "completed       1"
}

# ── Test 9: cast status with nonexistent cast.db ──────────────────────────────
@test "cast status: nonexistent cast.db outputs 'cast.db not found' in Spend line" {
  # CAST_DB_PATH set in setup() but we intentionally do NOT create the db file
  run env CAST_DB_PATH="$BATS_TEST_TMPDIR/nope.db" bash "$CAST_BIN" status

  assert_success
  assert_output --partial "cast.db not found"
}

# ── Test 10: cast status with unreadable cast.db ─────────────────────────────
@test "cast status: chmod 000 cast.db outputs 'present but unreadable' in Spend line" {
  if [ "$(id -u)" -eq 0 ]; then
    skip "chmod-000 unreadable simulation requires non-root"
  fi

  # Create and then make unreadable
  _create_minimal_core_tables "$CAST_DB_PATH"
  chmod 000 "$CAST_DB_PATH"

  run env CAST_DB_PATH="$CAST_DB_PATH" bash "$CAST_BIN" status

  assert_success
  assert_output --partial "present but unreadable"
}

# ── Test 11: cast memory list with missing cast.db ────────────────────────────
@test "cast memory list: missing cast.db fails with 'cast.db not found' and init hint" {
  # CAST_DB_PATH intentionally not created
  run env CAST_DB_PATH="$BATS_TEST_TMPDIR/nope.db" bash "$CAST_BIN" memory list

  assert_failure
  assert_output --partial "cast.db not found"
  assert_output --partial "cast-db-init.sh"
}

# ── Test 12: cast memory list with unreadable cast.db ─────────────────────────
@test "cast memory list: chmod 000 cast.db fails with 'present but unreadable' hint" {
  if [ "$(id -u)" -eq 0 ]; then
    skip "chmod-000 unreadable simulation requires non-root"
  fi

  # Create tables then make unreadable
  _create_minimal_core_tables "$CAST_DB_PATH"
  chmod 000 "$CAST_DB_PATH"

  run env CAST_DB_PATH="$CAST_DB_PATH" bash "$CAST_BIN" memory list

  assert_failure
  assert_output --partial "present but unreadable"
  assert_output --partial "allowRead"
}

# ── Test 13: cast-validate.sh FTS5 honesty - missing cast.db ──────────────────
@test "cast-validate.sh FTS5: missing cast.db outputs 'cast.db not found'" {
  # HOME points to temp dir with no .claude subdirectory
  run env HOME="$BATS_TEST_TMPDIR/home" bash "$REPO_DIR/scripts/cast-validate.sh" 2>&1

  # Do NOT assert overall exit code; other checks may warn/fail
  # Only check for the FTS5 substring
  assert_output --partial "FTS5: cast.db not found"
}

# ── Test 14: cast-validate.sh FTS5 honesty - unreadable cast.db ───────────────
@test "cast-validate.sh FTS5: chmod 000 cast.db outputs 'present but unreadable'" {
  if [ "$(id -u)" -eq 0 ]; then
    skip "chmod-000 unreadable simulation requires non-root"
  fi

  # Create .claude dir and unreadable cast.db
  local test_home="$BATS_TEST_TMPDIR/home"
  mkdir -p "$test_home/.claude"
  local test_db="$test_home/.claude/cast.db"

  # Create a minimal sqlite3 db then make unreadable
  sqlite3 "$test_db" "CREATE TABLE t (id INT);" 2>/dev/null
  chmod 000 "$test_db"

  run env HOME="$test_home" bash "$REPO_DIR/scripts/cast-validate.sh" 2>&1

  # Do NOT assert overall exit code
  assert_output --partial "FTS5: cast.db present but unreadable"
}

# ── Test 15: spend-consistency — divergence IS detected ──────────────────────
# arm A (production shape): started_at >= today AND < tomorrow (half-open range)
# arm B (tolerant reference): date(trim(replace(replace(started_at,'T',' '),'Z','')))
# A leading-whitespace timestamp sorts BEFORE the range's lower bound (space
# 0x20 < '2' 0x32) so arm A misses it, while arm B's trim() still catches it —
# this is the divergence the check now exists to surface.
@test "spend-consistency: leading-whitespace row diverges the two arms and WARNs" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN cost_usd REAL;" 2>/dev/null || true

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, started_at, cost_usd)
VALUES ('code-reviewer', strftime('%Y-%m-%dT%H:%M:%SZ', 'now'), 1.0);
INSERT INTO agent_runs (agent, started_at, cost_usd)
VALUES ('code-reviewer', ' ' || strftime('%Y-%m-%dT%H:%M:%SZ', 'now'), 2.0);
SQL

  _run_doctor

  assert_output --partial "spend-consistency"
  assert_output --partial "mismatch >\$0.01"
  # The two reported figures must actually differ, not just the WARN label.
  assert_output --partial "RANGE=\$1.0000 TOLERANT=\$3.0000"
}

# ── Test 16: spend-consistency — agreement passes (OK, not WARN) ─────────────
@test "spend-consistency: well-formed rows only agree and report OK" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN cost_usd REAL;" 2>/dev/null || true

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, started_at, cost_usd)
VALUES ('code-reviewer', strftime('%Y-%m-%dT%H:%M:%SZ', 'now'), 1.0);
INSERT INTO agent_runs (agent, started_at, cost_usd)
VALUES ('backend-writer', strftime('%Y-%m-%dT%H:%M:%SZ', 'now', '+1 hour'), 2.0);
SQL

  _run_doctor

  assert_output --partial "spend-consistency"
  assert_output --partial "RANGE ≈ TOLERANT, within \$0.01"
  refute_output --partial "mismatch >\$0.01"
}

# ── Test 17: spend-consistency — honest degradation preserved (no data → INFO) ──
@test "spend-consistency: no cost data today reports INFO, never a false OK or WARN" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN cost_usd REAL;" 2>/dev/null || true
  # No rows inserted at all — no cost data for today on either arm.

  _run_doctor

  assert_output --partial "spend-consistency: no cost data today"
  refute_output --partial "RANGE ≈ TOLERANT"
  refute_output --partial "mismatch >\$0.01"
}

# ── Test 18: spend-consistency — tomorrow's row excluded from both arms ──────
@test "spend-consistency: a row dated tomorrow is not counted by either arm" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN cost_usd REAL;" 2>/dev/null || true

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, started_at, cost_usd)
VALUES ('code-reviewer', strftime('%Y-%m-%dT00:00:00Z', 'now', '+1 day'), 999.0);
SQL

  _run_doctor

  # Tomorrow's row is invisible to both arms, so this is indistinguishable
  # from "no cost data today" — never a false OK, and never counted into WARN.
  assert_output --partial "spend-consistency: no cost data today"
  refute_output --partial "999"
}

# ── Test 19: spend-consistency — bare-date tomorrow row excluded, no WARN ────
# Regression lock for the plain-date-bound fix: production (cast status
# ~L453) binds bare `YYYY-MM-DD` strings, not `YYYY-MM-DDT00:00:00`. A
# malformed row whose started_at is exactly tomorrow's bare date
# ("2026-09-16", no time component) must compare `"2026-09-16" < "2026-09-16"`
# → False → excluded by arm A. A `T00:00:00`-suffixed upper bound would
# instead compare `"2026-09-16" < "2026-09-16T00:00:00"` → True (string
# prefix) → incorrectly INCLUDED, diverging from arm B and producing a false
# WARN. Both arms must agree this row does not count.
@test "spend-consistency: bare-date tomorrow row (no time component) is excluded, no WARN" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  _create_honesty_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN agent TEXT;" 2>/dev/null || true
  sqlite3 "$CAST_DB_PATH" "ALTER TABLE agent_runs ADD COLUMN cost_usd REAL;" 2>/dev/null || true

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO agent_runs (agent, started_at, cost_usd)
VALUES ('code-reviewer', strftime('%Y-%m-%d', 'now', '+1 day'), 777.0);
SQL

  _run_doctor

  assert_output --partial "spend-consistency: no cost data today"
  refute_output --partial "mismatch >\$0.01"
  refute_output --partial "777"
}

# ── tool_call_failures: ordinary Bash non-zero exits are INFO with a breakdown ─
# Measured 2026-10-14: ~78% of 7d tool_call_failures are `Exit code N` Bash
# errors at a steady weekly volume, so the line is INFO (never contributes to
# "Some checks need attention") and splits bash exits from everything else.
@test "tool_call_failures: shows INFO with bash/other breakdown, never WARN" {
  _create_minimal_core_tables "$CAST_DB_PATH"

  sqlite3 "$CAST_DB_PATH" <<'SQL'
INSERT INTO tool_call_failures (session_id, tool_name, error, timestamp) VALUES
 ('s1','Bash','Exit code 1', strftime('%Y-%m-%dT%H:%M:%SZ','now','-3 hours')),
 ('s1','Bash','Exit code 127', strftime('%Y-%m-%dT%H:%M:%SZ','now','-2 hours')),
 ('s1','Bash','Exit code 2', strftime('%Y-%m-%dT%H:%M:%SZ','now','-90 minutes')),
 ('s1','Read','File does not exist', strftime('%Y-%m-%dT%H:%M:%SZ','now','-1 hours')),
 ('s1','Read','Exit code 5 (not a Bash failure)', strftime('%Y-%m-%dT%H:%M:%SZ','now','-30 minutes')),
 ('s1','Bash','Exit code 9', strftime('%Y-%m-%dT%H:%M:%SZ','now','-20 days'));
SQL

  _run_doctor

  assert_output --partial "[--] tool_call_failures (last 7d): 5 (bash non-zero exit 3"
  assert_output --partial "other 2)"
  assert_output --partial "most recent: Read"
  refute_output --regexp '\[!!\] tool_call_failures'
}

# If the bash sub-query fails, say so instead of printing a fake "bash 0" split.
@test "tool_call_failures: bash sub-query failure prints 'breakdown unavailable'" {
  _create_minimal_core_tables "$CAST_DB_PATH"
  sqlite3 "$CAST_DB_PATH" "INSERT INTO tool_call_failures (session_id, tool_name, error, timestamp) VALUES ('s1','Bash','Exit code 1', strftime('%Y-%m-%dT%H:%M:%SZ','now','-1 hours'));"

  # PATH shim: real sqlite3 for everything except the Bash-exit COUNT query.
  local real_sqlite shim="$BATS_TEST_TMPDIR/shim"
  real_sqlite="$(command -v sqlite3)"
  mkdir -p "$shim"
  {
    printf '#!/bin/bash\n'
    printf 'case "$*" in *"Exit code"*) exit 1 ;; esac\n'
    printf 'exec "%s" "$@"\n' "$real_sqlite"
  } > "$shim/sqlite3"
  chmod +x "$shim/sqlite3"

  run env PATH="$shim:$PATH" bash "$CAST_BIN" doctor 2>&1
  assert_output --partial "[--] tool_call_failures (last 7d): 1 (breakdown unavailable)"
  refute_output --partial "bash non-zero exit 0"
}
