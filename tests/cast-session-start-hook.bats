#!/usr/bin/env bats

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'

REPO_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
HOOK_SH="$REPO_DIR/scripts/cast-session-start-hook.sh"

make_payload() {
  local session_id="${1:-test-session-001}"
  local cwd="${2:-/tmp/test-project}"
  python3 -c "
import json, sys
print(json.dumps({
    'hook_event_name': 'SessionStart',
    'session_id': sys.argv[1],
    'cwd':        sys.argv[2],
}))
" "$session_id" "$cwd"
}

setup() {
  load 'helpers/setup'
  setup_temp_home
  mkdir -p "$HOME/.claude/cast"
  unset CLAUDE_SUBPROCESS
  unset CLAUDE_ENV_FILE
}

teardown() {
  teardown_temp_home
}

# ---------------------------------------------------------------------------
# 1. Happy path: valid JSON → exits 0
# ---------------------------------------------------------------------------

@test "valid SessionStart payload → exits 0" {
  run bash "$HOOK_SH" <<< "$(make_payload)"
  assert_success
}

# ---------------------------------------------------------------------------
# 2. Happy path: log file created with correct fields
# ---------------------------------------------------------------------------

@test "valid payload → exits 0, writes env vars, does NOT create session-starts.jsonl" {
  local env_file="$HOME/cast-env-valid.sh"
  export CLAUDE_ENV_FILE="$env_file"
  run bash "$HOOK_SH" <<< "$(make_payload "sess-abc" "/projects/foo")"
  assert_success
  grep -q "^CAST_SESSION_ID='sess-abc'$"        "$env_file"
  grep -q "^CAST_SESSION_CWD='/projects/foo'$"  "$env_file"
  [ ! -e "$HOME/.claude/cast/session-starts.jsonl" ]
}

# ---------------------------------------------------------------------------
# 3. Missing CLAUDE_ENV_FILE — still logs, skips env write
# ---------------------------------------------------------------------------

@test "no CLAUDE_ENV_FILE → exits 0, no error log, no session-starts.jsonl" {
  unset CLAUDE_ENV_FILE
  run bash "$HOOK_SH" <<< "$(make_payload "sess-noenv" "/tmp")"
  assert_success
  [ ! -e "$HOME/.claude/cast/session-starts.jsonl" ]
  [ ! -s "$HOME/.claude/logs/hook-errors.log" ]
}

# ---------------------------------------------------------------------------
# 5. CLAUDE_ENV_FILE set → env vars written to it
# ---------------------------------------------------------------------------

@test "CLAUDE_ENV_FILE set → writes CAST_SESSION_ID, CAST_SESSION_CWD, CAST_SESSION_START_TS" {
  local env_file="$HOME/cast-env.sh"
  export CLAUDE_ENV_FILE="$env_file"
  bash "$HOOK_SH" <<< "$(make_payload "sess-envtest" "/home/user/project")"
  [ -f "$env_file" ]
  grep -q "^CAST_SESSION_ID='sess-envtest'$"        "$env_file"
  grep -q "^CAST_SESSION_CWD='/home/user/project'$" "$env_file"
  grep -q "^CAST_SESSION_START_TS="              "$env_file"
}

# ---------------------------------------------------------------------------
# 6. Invalid JSON → exits 0 (never crash)
# ---------------------------------------------------------------------------

@test "invalid JSON input → exits 0 gracefully" {
  run bash "$HOOK_SH" <<< "not valid json {"
  assert_success
}

# ---------------------------------------------------------------------------
# 7. Empty input → exits 0
# ---------------------------------------------------------------------------

@test "empty input → exits 0" {
  run bash "$HOOK_SH" <<< ""
  assert_success
}

# ---------------------------------------------------------------------------
# 8. Multiple calls → env file appends, not overwrites
# ---------------------------------------------------------------------------

@test "two payloads → env file appended twice, no session-starts.jsonl" {
  local env_file="$HOME/cast-env-two.sh"
  export CLAUDE_ENV_FILE="$env_file"
  bash "$HOOK_SH" <<< "$(make_payload "sess-1" "/tmp/a")"
  bash "$HOOK_SH" <<< "$(make_payload "sess-2" "/tmp/b")"
  [ "$(grep -c '^CAST_SESSION_ID=' "$env_file")" -eq 2 ]
  [ ! -e "$HOME/.claude/cast/session-starts.jsonl" ]
}

# ---------------------------------------------------------------------------
# 9. OTEL export wiring removed — the hook no longer writes OTel vars even when an
# OTLP endpoint is set (CC >= 2.1.128 hooks don't inherit OTEL_*; 12-otel.json
# managed settings own those vars).
# ---------------------------------------------------------------------------

@test "OTEL_EXPORTER_OTLP_ENDPOINT set → hook writes no OTEL_/telemetry lines to env file" {
  local env_file="$HOME/otel-env.sh"
  export CLAUDE_ENV_FILE="$env_file"
  export OTEL_EXPORTER_OTLP_ENDPOINT="http://127.0.0.1:1"
  run bash "$HOOK_SH" <<< "$(make_payload "sess-otel" "/tmp")"
  unset OTEL_EXPORTER_OTLP_ENDPOINT
  assert_success
  [ -f "$env_file" ]
  run grep -c "OTEL_" "$env_file"
  [ "$output" = "0" ]
  run grep -c "CLAUDE_CODE_ENABLE_TELEMETRY" "$env_file"
  [ "$output" = "0" ]
}

# ---------------------------------------------------------------------------
# 10. OTEL export wiring — OTLP endpoint unset → telemetry stays off, no exporter written
# ---------------------------------------------------------------------------

@test "OTEL_EXPORTER_OTLP_ENDPOINT unset → telemetry stays off, no exporter written" {
  local env_file="$HOME/otel-env-off.sh"
  export CLAUDE_ENV_FILE="$env_file"
  unset OTEL_EXPORTER_OTLP_ENDPOINT
  bash "$HOOK_SH" <<< "$(make_payload "sess-off" "/tmp")"
  run grep -q "OTEL_METRICS_EXPORTER" "$env_file"
  assert_failure 1
  run grep -q "CLAUDE_CODE_ENABLE_TELEMETRY" "$env_file"
  assert_failure 1
}

# ---------------------------------------------------------------------------
# 11. Missing/empty session_id → INSERT is skipped (NULL PK guard)
# Phase 5 Wave 2: sessions writer must NOT insert when id is empty/missing.
# ---------------------------------------------------------------------------

@test "payload missing session_id → no sessions row inserted" {
  bash "$HOOK_SH" <<< '{"cwd": "/tmp/project"}'
  local count
  count=$(sqlite3 "$CAST_DB_PATH" "SELECT COUNT(*) FROM sessions;" | tr -d ' ')
  [[ "$count" -eq 0 ]]
}

@test "payload with empty-string session_id → no sessions row inserted" {
  bash "$HOOK_SH" <<< '{"session_id": "", "cwd": "/tmp/project"}'
  local count
  count=$(sqlite3 "$CAST_DB_PATH" "SELECT COUNT(*) FROM sessions;" | tr -d ' ')
  [[ "$count" -eq 0 ]]
}

# ---------------------------------------------------------------------------
# 12. The env file is sourced by a shell: payload values must stay data
# ---------------------------------------------------------------------------

# $1 = the shell that sources the env file. Claude Code may use bash or zsh.
_assert_hostile_values_stay_data() {
  local shell="$1" env_file="$HOME/env-hostile.sh" marker="$HOME/marker"
  local cwd="$HOME/a dir/\$(touch $marker)"$'\n'"it's x:=nosuchcmd /y/a:=nosuchcmd"
  export CLAUDE_ENV_FILE="$env_file"
  run bash "$HOOK_SH" <<< "$(make_payload "=nosuchcmd" "$cwd")"
  assert_success

  # Lines before the last: values in the sourcing shell. Last: what a child process inherits.
  run env -u CAST_SESSION_ID -u CAST_SESSION_CWD "$shell" -c '
    source "$1" || exit $?
    printf "%s\n%s\n" "$CAST_SESSION_ID" "$CAST_SESSION_CWD"
    bash -c '"'"'printf "child=%s" "${CAST_SESSION_ID-unset}"'"'"'
  ' _ "$env_file"
  assert_success
  [ ! -e "$marker" ]
  [ "$output" = "=nosuchcmd"$'\n'"$cwd"$'\n'"child=unset" ]
}

@test "hostile values → bash sources the env file: nothing runs, round-trips, not exported" {
  _assert_hostile_values_stay_data /bin/bash
}

@test "hostile values → zsh sources the env file: nothing runs, round-trips, not exported" {
  command -v zsh >/dev/null 2>&1 || skip "zsh binary not installed"
  _assert_hostile_values_stay_data zsh
}

@test "lone surrogate in the payload → older CAST_SESSION_ID does not stay in force" {
  local env_file="$HOME/env-surrogate.sh"
  export CLAUDE_ENV_FILE="$env_file"
  printf 'CAST_SESSION_ID=older\n' > "$env_file"
  bash "$HOOK_SH" <<< '{"session_id":"new\ud800","cwd":"/tmp/\udcff"}'
  run env -u CAST_SESSION_ID -u CAST_SESSION_CWD /bin/bash -c 'source "$1" || exit $?; printf "%s|%s" "$CAST_SESSION_ID" "$CAST_SESSION_CWD"' _ "$env_file"
  assert_success
  assert_output "new?|/tmp/?"
}

@test "NUL in the payload → stripped, env file still sources under /bin/bash" {
  local env_file="$HOME/env-nul.sh"
  export CLAUDE_ENV_FILE="$env_file"
  bash "$HOOK_SH" <<< '{"session_id":"sess\u0000nul","cwd":"/tmp/a\u0000b"}'
  [ "$(LC_ALL=C tr -dc '\000' < "$env_file" | wc -c | tr -d ' ')" -eq 0 ]
  run env -u CAST_SESSION_ID -u CAST_SESSION_CWD /bin/bash -c 'source "$1" || exit $?; printf "%s|%s" "$CAST_SESSION_ID" "$CAST_SESSION_CWD"' _ "$env_file"
  assert_success
  assert_output "sessnul|/tmp/ab"
}

# ---------------------------------------------------------------------------
# 13. No usable session_id → an EMPTY assignment: the file is appended to, so
# omitting the line would leave an earlier session's id in force.
# ---------------------------------------------------------------------------

@test "no usable session_id → clears an older CAST_SESSION_ID so the fallback applies" {
  local env_file="$HOME/env-noid.sh" payload
  export CLAUDE_ENV_FILE="$env_file"
  for payload in '{"cwd":"/tmp"}' '{"session_id":"","cwd":"/tmp"}' '{"session_id":null,"cwd":"/tmp"}' \
                 '{"session_id":5,"cwd":"/tmp"}' '{"session_id":["x"],"cwd":"/tmp"}'; do
    printf 'CAST_SESSION_ID=older\n' > "$env_file"
    bash "$HOOK_SH" <<< "$payload"
    run env -u CAST_SESSION_ID bash -c 'source "$1"; printf "%s" "${CAST_SESSION_ID:-fallback}"' _ "$env_file"
    echo "payload=$payload got=$output"
    [ "$output" = "fallback" ]
  done
}
