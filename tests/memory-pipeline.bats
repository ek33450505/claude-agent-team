#!/usr/bin/env bats
# memory-pipeline.bats — BATS tests for Phase 3 memory write and read pipelines
#
# Test coverage:
#   - Task 3.1: SubagentStop hook writes ## Facts blocks to agent_memories
#   - Deduplication: duplicate Facts are updated, not inserted
#   - Schema resilience: graceful handling of missing agent_memories table

SCRIPT_DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TEST_DB="${BATS_TMPDIR}/test-cast-memory-${RANDOM}.db"
STOP_HOOK="${REPO_ROOT}/scripts/cast-subagent-stop-hook.sh"
ROUTER="${REPO_ROOT}/scripts/cast-memory-router.py"
INIT_SCRIPT="${REPO_ROOT}/scripts/cast-db-init.sh"

# Helper: build a valid SubagentStop JSON payload from a response string.
# Uses Python json.dumps to ensure multiline strings are properly escaped.
make_stop_payload() {
    local agent_type="${1:-test-agent}"
    local session_id="${2:-test-session-123}"
    local response_text="${3:-}"
    _AGENT_TYPE="$agent_type" _SESSION_ID="$session_id" _RESPONSE_TEXT="$response_text" \
    python3 -c "
import json, os
payload = {
    'agent_type': os.environ['_AGENT_TYPE'],
    'session_id': os.environ['_SESSION_ID'],
    'stop_reason': 'end_turn',
    'agent_response': {
        'content': [{'type': 'text', 'text': os.environ['_RESPONSE_TEXT']}]
    }
}
print(json.dumps(payload))
"
}

setup() {
    # Create a clean test DB for each test
    export CAST_DB_PATH="${TEST_DB}"
    rm -f "${TEST_DB}" 2>/dev/null || true
    mkdir -p "$(dirname "${TEST_DB}")"

    # Initialize schema
    if [ -f "${INIT_SCRIPT}" ]; then
        bash "${INIT_SCRIPT}" --db "${TEST_DB}" >/dev/null 2>&1 || true
    else
        # Minimal schema init if cast-db-init.sh is not available
        sqlite3 "${TEST_DB}" <<'SQL'
CREATE TABLE IF NOT EXISTS agent_memories (
    id INTEGER PRIMARY KEY,
    agent TEXT NOT NULL,
    project TEXT,
    type TEXT,
    name TEXT,
    description TEXT,
    content TEXT,
    created_at TEXT,
    updated_at TEXT,
    importance REAL DEFAULT 0.5,
    decay_rate REAL DEFAULT 0.0,
    valid_from TEXT,
    valid_to TEXT,
    superseded_by INTEGER,
    embedding BLOB,
    source_type TEXT,
    confidence REAL DEFAULT 1.0
);
CREATE VIRTUAL TABLE IF NOT EXISTS agent_memories_fts USING fts5(name, description, content);
SQL
    fi
}

teardown() {
    # Clean up test DB
    rm -f "${TEST_DB}" 2>/dev/null || true
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 1: SubagentStop hook writes Facts block to agent_memories
# ──────────────────────────────────────────────────────────────────────────────

@test "SubagentStop hook: Facts block writes to agent_memories" {
    local response='Status: DONE

## Facts
name: test-fact-one | type: project | content: This is a test fact about the project.
name: user-pref | type: feedback | content: User prefers terse responses.

## Work Log
- Did something
'

    # Build valid JSON payload (heredoc expansion creates invalid JSON with literal newlines)
    local payload
    payload=$(make_stop_payload "test-agent" "test-session-123" "$response")

    # Run the hook
    export CAST_DB_PATH="${TEST_DB}"
    echo "$payload" | bash "${STOP_HOOK}" >/dev/null 2>&1

    # Verify facts were written to agent_memories
    local count=$(sqlite3 "${TEST_DB}" "SELECT COUNT(*) FROM agent_memories WHERE agent='test-agent'")
    [ "$count" -eq 2 ] || { echo "Expected 2 facts, got $count"; exit 1; }

    # Verify fact details
    local fact1=$(sqlite3 "${TEST_DB}" "SELECT name, type, content FROM agent_memories WHERE name='test-fact-one'")
    [[ "$fact1" =~ "test-fact-one" ]] || { echo "Fact test-fact-one not found"; exit 1; }
    [[ "$fact1" =~ "project" ]] || { echo "Fact type not project"; exit 1; }

    local fact2=$(sqlite3 "${TEST_DB}" "SELECT name, type FROM agent_memories WHERE name='user-pref'")
    [[ "$fact2" =~ "user-pref" ]] || { echo "Fact user-pref not found"; exit 1; }
    [[ "$fact2" =~ "feedback" ]] || { echo "Fact type not feedback"; exit 1; }
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 2: Deduplication — second run with same agent+name updates, not inserts
# ──────────────────────────────────────────────────────────────────────────────

@test "Memory pipeline: deduplication by (agent, name)" {
    # Write initial facts
    local response1='## Facts
name: dup-test | type: project | content: Version 1 of this fact.
'

    local payload1
    payload1=$(make_stop_payload "agent-x" "session-1" "$response1")

    export CAST_DB_PATH="${TEST_DB}"
    echo "$payload1" | bash "${STOP_HOOK}" >/dev/null 2>&1

    local count1=$(sqlite3 "${TEST_DB}" "SELECT COUNT(*) FROM agent_memories WHERE agent='agent-x' AND name='dup-test'")
    [ "$count1" -eq 1 ] || { echo "Expected 1 initial row, got $count1"; exit 1; }

    local content1=$(sqlite3 "${TEST_DB}" "SELECT content FROM agent_memories WHERE agent='agent-x' AND name='dup-test'")
    [[ "$content1" =~ "Version 1" ]] || { echo "Content not Version 1"; exit 1; }

    # Second run with same agent+name, different content
    local response2='## Facts
name: dup-test | type: project | content: Version 2 of this fact.
'

    local payload2
    payload2=$(make_stop_payload "agent-x" "session-2" "$response2")

    echo "$payload2" | bash "${STOP_HOOK}" >/dev/null 2>&1

    # CURRENT-row count: exactly 1 row with valid_to IS NULL (dedup intent preserved)
    local count2=$(sqlite3 "${TEST_DB}" "SELECT COUNT(*) FROM agent_memories WHERE agent='agent-x' AND name='dup-test' AND valid_to IS NULL")
    [ "$count2" -eq 1 ] || { echo "Expected 1 current row (valid_to IS NULL), got $count2"; exit 1; }

    # CURRENT content must be updated to Version 2
    local content2=$(sqlite3 "${TEST_DB}" "SELECT content FROM agent_memories WHERE agent='agent-x' AND name='dup-test' AND valid_to IS NULL")
    [[ "$content2" =~ "Version 2" ]] || { echo "Current content not updated to Version 2"; exit 1; }

    # HISTORY preservation: total count is 2 (old superseded row + new current row)
    local total_count=$(sqlite3 "${TEST_DB}" "SELECT COUNT(*) FROM agent_memories WHERE agent='agent-x' AND name='dup-test'")
    [ "$total_count" -eq 2 ] || { echo "Expected 2 total rows (history preserved), got $total_count"; exit 1; }

    # Old superseded row still contains Version 1 (audit trail proof that old content was NOT destroyed)
    local old_content=$(sqlite3 "${TEST_DB}" "SELECT content FROM agent_memories WHERE agent='agent-x' AND name='dup-test' AND valid_to IS NOT NULL")
    [[ "$old_content" =~ "Version 1" ]] || { echo "Old superseded row does not contain Version 1"; exit 1; }
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 4: Graceful handling of missing agent_memories table
# ──────────────────────────────────────────────────────────────────────────────

@test "Memory write: gracefully handles missing agent_memories table" {
    # Create empty DB with no tables
    rm -f "${TEST_DB}"
    sqlite3 "${TEST_DB}" "SELECT 1;" >/dev/null 2>&1

    local response='## Facts
name: should-not-error | type: project | content: Test content.
'

    local payload=$(cat <<EOF
{
    "agent_type": "test-agent",
    "session_id": "session-123",
    "stop_reason": "end_turn",
    "agent_response": {
        "content": [
            {"type": "text", "text": "$response"}
        ]
    }
}
EOF
)

    # Hook should not crash even though table is missing
    export CAST_DB_PATH="${TEST_DB}"
    echo "$payload" | bash "${STOP_HOOK}" >/dev/null 2>&1
    # If we get here without error, test passes
    [ $? -eq 0 ] || { echo "Hook crashed on missing table"; exit 1; }
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 5: Fact validation — invalid type/name/slug rejected silently
# ──────────────────────────────────────────────────────────────────────────────

@test "Memory write: rejects invalid fact formats (bad type, empty name, invalid slug)" {
    local response='## Facts
name: valid-fact | type: project | content: Valid fact content.
name: bad slug! | type: project | content: Name has invalid characters.
name: another-fact | type: invalid_type | content: Invalid type value.
name:  | type: project | content: Empty name field.
'

    local payload
    payload=$(make_stop_payload "test-agent" "session-123" "$response")

    export CAST_DB_PATH="${TEST_DB}"
    echo "$payload" | bash "${STOP_HOOK}" >/dev/null 2>&1

    # Only the valid fact should be written
    local count=$(sqlite3 "${TEST_DB}" "SELECT COUNT(*) FROM agent_memories WHERE agent='test-agent'")
    [ "$count" -eq 1 ] || { echo "Expected 1 valid fact, got $count"; exit 1; }

    local name=$(sqlite3 "${TEST_DB}" "SELECT name FROM agent_memories WHERE agent='test-agent'")
    [ "$name" = "valid-fact" ] || { echo "Expected name 'valid-fact', got '$name'"; exit 1; }
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 6: user_profile type support in write and retrieve pipelines
# ──────────────────────────────────────────────────────────────────────────────

@test "Memory pipeline: user_profile type is accepted and stored" {
    local response='## Facts
name: user-work-hours | type: user_profile | content: Ed works 9am-6pm ET.
'

    local payload
    payload=$(make_stop_payload "test-agent" "session-123" "$response")

    export CAST_DB_PATH="${TEST_DB}"
    echo "$payload" | bash "${STOP_HOOK}" >/dev/null 2>&1

    # Verify user_profile fact was written
    local fact_type=$(sqlite3 "${TEST_DB}" "SELECT type FROM agent_memories WHERE name='user-work-hours'")
    [ "$fact_type" = "user_profile" ] || { echo "Expected type 'user_profile', got '$fact_type'"; exit 1; }
}
