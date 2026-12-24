#!/usr/bin/env bats

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'

REPO_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
HOOK_SH="$REPO_DIR/scripts/pre-tool-guard.sh"

setup() {
  load 'helpers/setup'
  setup_temp_home
  export CLAUDE_DIR="$HOME/.claude"
  mkdir -p "$CLAUDE_DIR/agent-status"

  # Unset guard bypass env vars
  unset CLAUDE_SUBPROCESS
  unset CAST_POLICY_OVERRIDE
  unset CAST_COMMIT_AGENT
  unset CAST_PUSH_OK
}

teardown() {
  unset CLAUDE_DIR
  teardown_temp_home
}

# Helper: create a JSON status file with a specific mtime
create_status_file() {
  local name="$1"
  local age_minutes="$2"  # age in minutes from now
  local content="$3"

  local fpath="$CLAUDE_DIR/agent-status/$name"
  echo "$content" > "$fpath"

  # Adjust mtime: -mmin +N means older than N minutes
  # We need to set the file to be exactly age_minutes old
  local target_epoch
  target_epoch=$(date -v-${age_minutes}M +%s 2>/dev/null || date -d "-${age_minutes} minutes" +%s 2>/dev/null)
  if touch -d "@${target_epoch}" "$fpath" 2>/dev/null; then
    : # GNU touch succeeded
  else
    touch -t "$(date -r "$target_epoch" +%Y%m%d%H%M.%S)" "$fpath" 2>/dev/null || true
  fi
}

# Helper: create a Bash tool input JSON
make_bash_payload() {
  local cmd="${1:-echo test}"
  python3 -c "
import json
print(json.dumps({
  'tool_name': 'Bash',
  'tool_input': {
    'command': '$cmd',
    'description': 'test command'
  }
}))
" 2>/dev/null || echo '{"tool_name":"Bash","tool_input":{"command":"'"$cmd"'"}}'
}

# Helper: create a Write tool input JSON
make_write_payload() {
  local file_path="${1:-/tmp/test.txt}"
  python3 -c "
import json
print(json.dumps({
  'tool_name': 'Write',
  'session_id': 'ptg-sess',
  'tool_input': {
    'file_path': '$file_path',
    'content': 'test content'
  }
}))
" 2>/dev/null || echo '{"tool_name":"Write","session_id":"ptg-sess","tool_input":{"file_path":"'"$file_path"'"}}'
}

# ---------------------------------------------------------------------------
# TTL Sweep Tests
# ---------------------------------------------------------------------------

@test "TTL sweep: file older than 120 minutes is deleted" {
  # Create a file that is 150 minutes old (should be deleted)
  create_status_file "agent-old.json" 150 '{"status":"DONE"}'

  # Verify it exists before the hook
  [[ -f "$CLAUDE_DIR/agent-status/agent-old.json" ]]

  # Run hook with a Write tool call (triggers policy check and TTL sweep)
  run bash "$HOOK_SH" <<< "$(make_write_payload "/tmp/test.txt")"

  # File should be deleted by the sweep
  [[ ! -f "$CLAUDE_DIR/agent-status/agent-old.json" ]]
}

@test "TTL sweep: fresh file (less than 120 min old) is preserved" {
  # Create a file that is 60 minutes old (should be kept)
  create_status_file "agent-fresh.json" 60 '{"status":"DONE_WITH_CONCERNS"}'

  [[ -f "$CLAUDE_DIR/agent-status/agent-fresh.json" ]]

  run bash "$HOOK_SH" <<< "$(make_write_payload "/tmp/test.txt")"

  # File should still exist
  [[ -f "$CLAUDE_DIR/agent-status/agent-fresh.json" ]]
}

@test "TTL sweep: file 119 minutes old is preserved (below deletion threshold)" {
  # Create a file that is 119 minutes old (unambiguously below the 120 min deletion threshold)
  create_status_file "agent-boundary.json" 119 '{"status":"DONE"}'

  [[ -f "$CLAUDE_DIR/agent-status/agent-boundary.json" ]]

  run bash "$HOOK_SH" <<< "$(make_write_payload "/tmp/test.txt")"

  # File should still exist (below the +120 deletion threshold)
  [[ -f "$CLAUDE_DIR/agent-status/agent-boundary.json" ]]
}

@test "TTL sweep: multiple old files are all deleted" {
  create_status_file "agent1.json" 150 '{"status":"DONE"}'
  create_status_file "agent2.json" 200 '{"status":"DONE"}'
  create_status_file "agent3.json" 60 '{"status":"DONE"}'  # Should keep this one

  [[ -f "$CLAUDE_DIR/agent-status/agent1.json" ]]
  [[ -f "$CLAUDE_DIR/agent-status/agent2.json" ]]
  [[ -f "$CLAUDE_DIR/agent-status/agent3.json" ]]

  run bash "$HOOK_SH" <<< "$(make_write_payload "/tmp/test.txt")"

  # Old files deleted, fresh file kept
  [[ ! -f "$CLAUDE_DIR/agent-status/agent1.json" ]]
  [[ ! -f "$CLAUDE_DIR/agent-status/agent2.json" ]]
  [[ -f "$CLAUDE_DIR/agent-status/agent3.json" ]]
}

@test "TTL sweep: a symlinked agent-status dir is refused — files in its TARGET are never deleted" {
  # The sweep used to follow the symlink (isdir/getmtime) and delete >120-min *.json in
  # the target. It now lstat-checks the fixed ~/.claude/agent-status and refuses.
  mkdir -p "$HOME/real-status"
  rmdir "$CLAUDE_DIR/agent-status"
  ln -s "$HOME/real-status" "$CLAUDE_DIR/agent-status"
  create_status_file "agent-old.json" 150 '{"status":"DONE"}'
  [[ -f "$HOME/real-status/agent-old.json" ]]

  run bash "$HOOK_SH" <<< "$(make_write_payload "/tmp/test.txt")"

  [[ -f "$HOME/real-status/agent-old.json" ]]
}

# ---------------------------------------------------------------------------
# Blocking Logic Tests
# ---------------------------------------------------------------------------

@test "Bash tool with safe echo command → passes guard (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "echo hello")"
  assert_success
}

@test "Bash tool with safe ls command → passes guard (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "ls -la /tmp")"
  assert_success
}

@test "git commit without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git commit -m 'test'")"
  assert_failure
  assert_output --partial "git commit"
}

@test "git push without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git push origin main")"
  assert_failure
  assert_output --partial "git push"
}

@test "git commit with CAST_COMMIT_AGENT escape hatch → allows (exit 0)" {
  # The escape hatch is in the command itself, which the script checks
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_COMMIT_AGENT=1 git commit -m 'test'")"
  assert_success
}

@test "CAST_COMMIT_AGENT=1 with extra VAR=value before git commit → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_COMMIT_AGENT=1 CAST_SKIP_PLUGIN_DRIFT=1 git commit -m 'test'")"
  assert_success
}

@test "extra VAR=value without CAST_COMMIT_AGENT hatch before git commit → still blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_SKIP_PLUGIN_DRIFT=1 git commit -m 'test'")"
  assert_failure
  assert_output --partial "git commit"
}

@test "plain git commit with no escape hatch → still blocks (exit 2) [regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git commit -m 'test'")"
  assert_failure
  assert_output --partial "git commit"
}

@test "git push with CAST_PUSH_OK escape hatch → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_PUSH_OK=1 git push origin main")"
  assert_success
}

# ---------------------------------------------------------------------------
# Subprocess Guard Tests — git commit/push/stash still block in subprocess
# (CLAUDE_SUBPROCESS skip moved inside cast-git-guard.py; only Write/Edit policy
#  + TTL sweep are subprocess-skipped; irreversibility guards are ALWAYS on)
# ---------------------------------------------------------------------------

@test "CLAUDE_SUBPROCESS=1 + git commit → still blocks (bypass removed for irreversibles)" {
  export CLAUDE_SUBPROCESS=1
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git commit -m 'test'")"
  assert_failure
  assert_output --partial "git commit"
}

@test "CLAUDE_SUBPROCESS=1 + git push → still blocks" {
  export CLAUDE_SUBPROCESS=1
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git push origin main")"
  assert_failure
  assert_output --partial "git push"
}

@test "CLAUDE_SUBPROCESS=1 + git stash → still blocks" {
  export CLAUDE_SUBPROCESS=1
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git stash")"
  assert_failure
  assert_output --partial "stash"
}

@test "CLAUDE_SUBPROCESS=1 + CAST_COMMIT_AGENT=1 git commit → escape hatch still allows" {
  export CLAUDE_SUBPROCESS=1
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_COMMIT_AGENT=1 git commit -m 'test'")"
  assert_success
}

@test "CLAUDE_SUBPROCESS=1 + CAST_PUSH_OK=1 git push → escape hatch still allows" {
  export CLAUDE_SUBPROCESS=1
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_PUSH_OK=1 git push origin main")"
  assert_success
}

@test "CLAUDE_SUBPROCESS=1 + Write tool → still allows (subprocess-skip preserved for Write/Edit)" {
  export CLAUDE_SUBPROCESS=1
  run bash "$HOOK_SH" <<< "$(make_write_payload "/tmp/test.txt")"
  assert_success
}

# ---------------------------------------------------------------------------
# Write/Edit Tool Policy Tests
# ---------------------------------------------------------------------------

@test "Write tool with safe path → passes (no policy blocking)" {
  run bash "$HOOK_SH" <<< "$(make_write_payload "/tmp/test.txt")"
  assert_success
}

@test "Write tool with safe path, subprocess=1 → passes" {
  export CLAUDE_SUBPROCESS=1
  run bash "$HOOK_SH" <<< "$(make_write_payload "/tmp/test.txt")"
  assert_success
}

# ---------------------------------------------------------------------------
# Non-Bash Tools Pass Through
# ---------------------------------------------------------------------------

@test "Read tool input → passes through (not intercepted)" {
  local payload
  payload=$(python3 -c "
import json
print(json.dumps({
  'tool_name': 'Read',
  'tool_input': {
    'file_path': '/tmp/test.txt'
  }
}))
" 2>/dev/null)

  run bash "$HOOK_SH" <<< "$payload"
  assert_success
}

@test "Glob tool input → passes through (not intercepted)" {
  local payload
  payload=$(python3 -c "
import json
print(json.dumps({
  'tool_name': 'Glob',
  'tool_input': {
    'pattern': '*.txt'
  }
}))
" 2>/dev/null)

  run bash "$HOOK_SH" <<< "$payload"
  assert_success
}

# ---------------------------------------------------------------------------
# Git Command Variations and Edge Cases
# ---------------------------------------------------------------------------

@test "git commit as part of subcommand (git commit -m with quotes) → blocks without escape hatch" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git commit -m 'testing edge case'")"
  # Should block because no escape hatch
  assert_failure
}

@test "escape hatch leading cd chain → allows (tolerates leading cd)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "cd /tmp && CAST_COMMIT_AGENT=1 git commit -m 'test'")"
  assert_success
}

# ---------------------------------------------------------------------------
# git -C global-option tolerance
# ---------------------------------------------------------------------------

@test "git -C /repo push without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -C /tmp/repo push origin main")"
  assert_failure
  assert_output --partial "git push"
}

@test "CAST_PUSH_OK=1 git -C /repo push → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_PUSH_OK=1 git -C /tmp/repo push origin main")"
  assert_success
}

@test "CAST_PUSH_OK=1 with additional env var (CAST_SKIP_BATS_PUSH=1) before git push → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_PUSH_OK=1 CAST_SKIP_BATS_PUSH=1 git push -u origin feature/x")"
  assert_success
}

@test "CAST_SKIP_BATS_PUSH=1 without CAST_PUSH_OK → still blocked (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_SKIP_BATS_PUSH=1 git push -u origin feature/x")"
  assert_failure
  assert_output --partial "git push"
}

@test "git -C /repo commit without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -C /tmp/repo commit -m 'msg'")"
  assert_failure
  assert_output --partial "git commit"
}

@test "CAST_COMMIT_AGENT=1 git -C /repo commit → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_COMMIT_AGENT=1 git -C /tmp/repo commit -m 'msg'")"
  assert_success
}

@test "git commit with escape hatch only inside message → still blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git commit -m \"CAST_COMMIT_AGENT=1\"")"
  assert_failure
  assert_output --partial "git commit"
}

@test "CAST_COMMIT_AGENT=1 git commit → exits 0 and appends COMMIT_HATCH_USED to audit.jsonl without leaking commit message" {
  # Run from inside a git-init'd repo so _repo_toplevel() returns a non-empty path (E1).
  # Supply CAST_SESSION_ID so the event carries the expected session_id (E4).
  local test_repo="$HOME/hatch-test-repo"
  git init "$test_repo" >/dev/null 2>&1
  local payload
  payload="$(make_bash_payload "CAST_COMMIT_AGENT=1 git commit -m 'test hatch'")"
  run env CAST_SESSION_ID="hatch-sess-001" bash -c "cd '$test_repo' && bash '$HOOK_SH'" <<< "$payload"
  assert_success
  [[ -f "$HOME/.claude/logs/audit.jsonl" ]]
  grep -q 'COMMIT_HATCH_USED' "$HOME/.claude/logs/audit.jsonl"
  run grep -q 'test hatch' "$HOME/.claude/logs/audit.jsonl"
  assert_failure 1
  # E1: repo field must be non-empty (populated by _repo_toplevel() inside git repo)
  # E4: session_id must match CAST_SESSION_ID
  python3 -c "
import json, sys
lines = [l.strip() for l in open(sys.argv[1]) if 'COMMIT_HATCH_USED' in l]
assert lines, 'no COMMIT_HATCH_USED event found'
d = json.loads(lines[-1])
assert d.get('repo'), 'repo field missing or empty in hatch event: ' + repr(d)
assert d.get('session_id') == 'hatch-sess-001', 'session_id mismatch: ' + repr(d)
" "$HOME/.claude/logs/audit.jsonl"
}

@test "CAST_PUSH_OK=1 git push → exits 0 and appends PUSH_HATCH_USED to audit.jsonl" {
  # Run from inside a git-init'd repo so _repo_toplevel() returns a non-empty path.
  # Supply CAST_SESSION_ID so the event carries the expected session_id.
  local test_repo="$HOME/push-hatch-test-repo"
  git init "$test_repo" >/dev/null 2>&1
  local payload
  payload="$(make_bash_payload "CAST_PUSH_OK=1 git push origin main")"
  run env CAST_SESSION_ID="push-hatch-sess-001" bash -c "cd '$test_repo' && bash '$HOOK_SH'" <<< "$payload"
  assert_success
  [[ -f "$HOME/.claude/logs/audit.jsonl" ]]
  grep -q 'PUSH_HATCH_USED' "$HOME/.claude/logs/audit.jsonl"
  python3 -c "
import json, sys
lines = [l.strip() for l in open(sys.argv[1]) if 'PUSH_HATCH_USED' in l]
assert lines, 'no PUSH_HATCH_USED event found'
d = json.loads(lines[-1])
assert d.get('repo'), 'repo field missing or empty in hatch event: ' + repr(d)
assert d.get('session_id') == 'push-hatch-sess-001', 'session_id mismatch: ' + repr(d)
assert d.get('git_op') == 'push', 'git_op mismatch: ' + repr(d)
assert d.get('override_env') == 'CAST_PUSH_OK', 'override_env mismatch: ' + repr(d)
" "$HOME/.claude/logs/audit.jsonl"
}

# ---------------------------------------------------------------------------
# Hatch event session_id resolution (E4 — D5 hardening)
# ---------------------------------------------------------------------------

@test "hatch event: CLAUDE_CODE_SESSION_ID alone populates session_id when CAST_SESSION_ID absent" {
  local test_repo="$HOME/hatch-claude-repo"
  git init "$test_repo" >/dev/null 2>&1
  local payload
  payload="$(make_bash_payload "CAST_COMMIT_AGENT=1 git commit -m 'test'")"
  run env -u CAST_SESSION_ID CLAUDE_CODE_SESSION_ID="claude-only-sess" \
      bash -c "cd '$test_repo' && bash '$HOOK_SH'" <<< "$payload"
  assert_success
  python3 -c "
import json, sys
lines = [l.strip() for l in open(sys.argv[1]) if 'COMMIT_HATCH_USED' in l]
assert lines, 'no COMMIT_HATCH_USED event found'
d = json.loads(lines[-1])
assert d.get('session_id') == 'claude-only-sess', 'session_id mismatch: ' + repr(d)
" "$HOME/.claude/logs/audit.jsonl"
}

@test "hatch event: both session envs unset + 2 active DB sessions → session_id empty (Defect-3 guard)" {
  local test_repo="$HOME/hatch-2sess-repo"
  git init "$test_repo" >/dev/null 2>&1
  local real_repo
  real_repo="$(python3 -c 'import os; print(os.path.realpath("'"$test_repo"'"))')"
  # Provision a DB and insert 2 active sessions for this repo's project_root.
  local test_db="$HOME/.claude/cast.db"
  mkdir -p "$HOME/.claude"
  env CAST_DB_PATH="$test_db" bash "$REPO_DIR/scripts/cast-db-init.sh" >/dev/null 2>&1
  python3 -c "
import sqlite3, sys
conn = sqlite3.connect(sys.argv[1])
conn.execute('INSERT INTO sessions (id, project_root, status, started_at) VALUES (?,?,?,?)',
             ('sess-dead-a', sys.argv[2], 'active', '2026-07-04T22:40:00'))
conn.execute('INSERT INTO sessions (id, project_root, status, started_at) VALUES (?,?,?,?)',
             ('sess-dead-b', sys.argv[2], 'active', '2026-07-04T22:40:30'))
conn.commit()
conn.close()
" "$test_db" "$real_repo"
  local payload
  payload="$(make_bash_payload "CAST_COMMIT_AGENT=1 git commit -m 'test'")"
  run env -u CAST_SESSION_ID -u CLAUDE_CODE_SESSION_ID \
      CAST_DB_PATH="$test_db" \
      bash -c "cd '$test_repo' && bash '$HOOK_SH'" <<< "$payload"
  assert_success
  python3 -c "
import json, sys
lines = [l.strip() for l in open(sys.argv[1]) if 'COMMIT_HATCH_USED' in l]
assert lines, 'no COMMIT_HATCH_USED event found'
d = json.loads(lines[-1])
assert d.get('session_id') == '', 'expected empty session_id with 2 active sessions, got: ' + repr(d)
" "$HOME/.claude/logs/audit.jsonl"
}

@test "hatch event: not inside git repo → repo field empty string, event still written (fail-open)" {
  # Run hook from $HOME (temp dir, not a git repo) → _repo_toplevel() returns '' gracefully.
  local payload
  payload="$(make_bash_payload "CAST_COMMIT_AGENT=1 git commit -m 'test'")"
  run bash -c "cd '$HOME' && bash '$HOOK_SH'" <<< "$payload"
  assert_success
  [[ -f "$HOME/.claude/logs/audit.jsonl" ]]
  grep -q 'COMMIT_HATCH_USED' "$HOME/.claude/logs/audit.jsonl"
  python3 -c "
import json, sys
lines = [l.strip() for l in open(sys.argv[1]) if 'COMMIT_HATCH_USED' in l]
assert lines, 'no COMMIT_HATCH_USED event found'
d = json.loads(lines[-1])
assert d.get('repo') == '', 'expected empty repo outside git repo, got: ' + repr(d)
" "$HOME/.claude/logs/audit.jsonl"
}

@test "CAST_STASH_OK=1 git -C /tmp/repo stash → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_STASH_OK=1 git -C /tmp/repo stash")"
  assert_success
}

# ---------------------------------------------------------------------------
# git stash token-boundary regex fix (2026-08-17 follow-up security review;
# pre-existing flaw, same class as the reset/checkout fixes below) —
# adjacent empty-output command substitution defeated the old literal
# trailing-whitespace requirement.
# ---------------------------------------------------------------------------

@test "git stash\`true\` (adjacent command substitution, backticks) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload 'git stash`true`')"
  assert_failure
  assert_output --partial "stash"
}

@test "git stash\$(true) (adjacent command substitution) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload 'git stash$(true)')"
  assert_failure
  assert_output --partial "stash"
}

@test "git stashsomething (look-alike token) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git stashsomething")"
  assert_success
}

# ---------------------------------------------------------------------------
# git reset --hard/--merge/--keep block Tests (2026-08-17 incident)
# ---------------------------------------------------------------------------

@test "git reset --hard without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reset --hard")"
  assert_failure
  assert_output --partial "reset"
}

@test "git reset --hard HEAD without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reset --hard HEAD")"
  assert_failure
  assert_output --partial "reset"
}

@test "git reset HEAD --hard (flag after ref) without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reset HEAD --hard")"
  assert_failure
  assert_output --partial "reset"
}

@test "git reset --merge without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reset --merge")"
  assert_failure
  assert_output --partial "reset"
}

@test "git reset --keep without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reset --keep")"
  assert_failure
  assert_output --partial "reset"
}

@test "bare git reset (index-only) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reset")"
  assert_success
}

@test "git reset --soft HEAD~1 (index-only) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reset --soft HEAD~1")"
  assert_success
}

@test "git reset --mixed (index-only) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reset --mixed")"
  assert_success
}

@test "git reset HEAD file.txt (unstage a file) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reset HEAD file.txt")"
  assert_success
}

@test "CAST_RESET_OK=1 git reset --hard → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_RESET_OK=1 git reset --hard")"
  assert_success
}

@test "CAST_RESET_OK=1 with extra VAR=value before git reset --hard → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_RESET_OK=1 CAST_SKIP_PLUGIN_DRIFT=1 git reset --hard")"
  assert_success
}

@test "CLAUDE_SUBPROCESS=1 + git reset --hard → still blocks (irreversibility guard always on)" {
  export CLAUDE_SUBPROCESS=1
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reset --hard")"
  assert_failure
  assert_output --partial "reset"
}

@test "multiline: CAST_RESET_OK=1 on line 2 does NOT unblock git reset --hard on line 1" {
  local payload
  payload=$(python3 -c "
import json, sys
print(json.dumps({'tool_name': 'Bash', 'tool_input': {'command': sys.argv[1]}}))
" $'git reset --hard\nCAST_RESET_OK=1')
  run bash "$HOOK_SH" <<< "$payload"
  assert_failure
  assert_output --partial "reset"
}

# ---------------------------------------------------------------------------
# git reset token-boundary regex fix (2026-08-17 follow-up security review) —
# adjacent empty-output command substitution defeated the old literal
# trailing-whitespace requirement.
# ---------------------------------------------------------------------------

@test "git reset --hard\$(true) (adjacent command substitution) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload 'git reset --hard$(true)')"
  assert_failure
  assert_output --partial "reset"
}

@test "git reset --merge\$(true) (adjacent command substitution) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload 'git reset --merge$(true)')"
  assert_failure
  assert_output --partial "reset"
}

@test "git reset --keep\`true\` (adjacent command substitution, backticks) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload 'git reset --keep`true`')"
  assert_failure
  assert_output --partial "reset"
}

@test "git reset --hardcore (look-alike flag) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload 'git reset --hardcore')"
  assert_success
}

# ---------------------------------------------------------------------------
# git clean block Tests (2026-08-17 incident)
# ---------------------------------------------------------------------------

@test "git clean -fd without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git clean -fd")"
  assert_failure
  assert_output --partial "clean"
}

@test "git clean -fdx without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git clean -fdx")"
  assert_failure
  assert_output --partial "clean"
}

@test "git clean -f without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git clean -f")"
  assert_failure
  assert_output --partial "clean"
}

@test "bare git clean without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git clean")"
  assert_failure
  assert_output --partial "clean"
}

@test "git clean -n (dry run) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git clean -n")"
  assert_success
}

@test "git clean --dry-run → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git clean --dry-run")"
  assert_success
}

@test "CAST_CLEAN_OK=1 git clean -fd → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_CLEAN_OK=1 git clean -fd")"
  assert_success
}

@test "CAST_CLEAN_OK=1 with extra VAR=value before git clean -fd → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_CLEAN_OK=1 CAST_SKIP_PLUGIN_DRIFT=1 git clean -fd")"
  assert_success
}

@test "CLAUDE_SUBPROCESS=1 + git clean -fd → still blocks (irreversibility guard always on)" {
  export CLAUDE_SUBPROCESS=1
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git clean -fd")"
  assert_failure
  assert_output --partial "clean"
}

@test "multiline: CAST_CLEAN_OK=1 on line 2 does NOT unblock git clean -fd on line 1" {
  local payload
  payload=$(python3 -c "
import json, sys
print(json.dumps({'tool_name': 'Bash', 'tool_input': {'command': sys.argv[1]}}))
" $'git clean -fd\nCAST_CLEAN_OK=1')
  run bash "$HOOK_SH" <<< "$payload"
  assert_failure
  assert_output --partial "clean"
}

# ---------------------------------------------------------------------------
# git checkout (pathspec) block Tests (2026-08-17 incident class — the same
# mechanism a READ-ONLY code-reviewer used to silently revert its own review)
# ---------------------------------------------------------------------------

@test "git checkout -- . without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout -- .")"
  assert_failure
  assert_output --partial "checkout"
}

@test "git checkout -- src/f.py without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout -- src/f.py")"
  assert_failure
  assert_output --partial "checkout"
}

@test "git checkout . without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout .")"
  assert_failure
  assert_output --partial "checkout"
}

@test "git checkout main (branch op) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout main")"
  assert_success
}

@test "git checkout -b feature/x (new branch) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout -b feature/x")"
  assert_success
}

@test "git checkout - (previous branch) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout -")"
  assert_success
}

@test "git checkout --track origin/feature/x → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout --track origin/feature/x")"
  assert_success
}

@test "CAST_CHECKOUT_OK=1 git checkout -- . → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_CHECKOUT_OK=1 git checkout -- .")"
  assert_success
}

@test "CAST_CHECKOUT_OK=1 with extra VAR=value before git checkout -- . → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_CHECKOUT_OK=1 CAST_SKIP_PLUGIN_DRIFT=1 git checkout -- .")"
  assert_success
}

@test "CLAUDE_SUBPROCESS=1 + git checkout -- . → still blocks (irreversibility guard always on)" {
  export CLAUDE_SUBPROCESS=1
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout -- .")"
  assert_failure
  assert_output --partial "checkout"
}

@test "multiline: CAST_CHECKOUT_OK=1 on line 2 does NOT unblock git checkout -- . on line 1" {
  local payload
  payload=$(python3 -c "
import json, sys
print(json.dumps({'tool_name': 'Bash', 'tool_input': {'command': sys.argv[1]}}))
" $'git checkout -- .\nCAST_CHECKOUT_OK=1')
  run bash "$HOOK_SH" <<< "$payload"
  assert_failure
  assert_output --partial "checkout"
}

# ---------------------------------------------------------------------------
# git checkout token-boundary regex fix (2026-08-17 follow-up security
# review) — adjacent empty-output command substitution defeated the old
# literal trailing-whitespace requirement on the bare-`.` form.
# ---------------------------------------------------------------------------

@test "git checkout .\$(true) (adjacent command substitution) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload 'git checkout .$(true)')"
  assert_failure
  assert_output --partial "checkout"
}

@test "git checkout .github (look-alike dotfile-ish arg) → allows (exit 0) [regression: no false positive]" {
  # Run from an isolated cwd with no `.github` on disk: this test targets the
  # _CHECKOUT_BLOCK regex's bare-dot lookahead specifically (does `.github`
  # false-match the literal-`.` alternative?), not the separate bare-token
  # filesystem-existence heuristic added below (2026-08-17 2nd follow-up) —
  # that heuristic WOULD correctly block `git checkout .github` from THIS
  # repo's own root, since `.github/` really exists here (see the dedicated
  # "existing nested/top-level file" tests for that behavior).
  local test_repo="$HOME/checkout-dotfile-repo"
  mkdir -p "$test_repo"
  run bash -c "cd '$test_repo' && bash '$HOOK_SH'" <<< "$(make_bash_payload "git checkout .github")"
  assert_success
}

@test "git checkout ./foo (relative pathspec, not bare dot) → allows (exit 0) [regression: no false positive]" {
  local test_repo="$HOME/checkout-relpath-repo"
  mkdir -p "$test_repo"
  run bash -c "cd '$test_repo' && bash '$HOOK_SH'" <<< "$(make_bash_payload "git checkout ./foo")"
  assert_success
}

# ---------------------------------------------------------------------------
# git checkout <bare pathspec, no --> block Tests (2026-08-17 second
# follow-up security review — the EXACT form of the 2026-08-15 incident:
# a read-only code-reviewer silently reverted `completions/cast.bash` via
# `git checkout completions/cast.bash`, with no `--` and no bare `.`.)
# ---------------------------------------------------------------------------

@test "git checkout <existing nested file, no --> → blocks (exit 2) [2026-08-15 incident's exact command]" {
  local test_repo="$HOME/checkout-bare-repo"
  mkdir -p "$test_repo/completions"
  echo "fixture" > "$test_repo/completions/cast.bash"
  local payload
  payload="$(make_bash_payload "git checkout completions/cast.bash")"
  run bash -c "cd '$test_repo' && bash '$HOOK_SH'" <<< "$payload"
  assert_failure
  assert_output --partial "checkout"
}

@test "git checkout <existing top-level file, no --> → blocks (exit 2)" {
  local test_repo="$HOME/checkout-bare-repo2"
  mkdir -p "$test_repo"
  echo "fixture" > "$test_repo/f.txt"
  local payload
  payload="$(make_bash_payload "git checkout f.txt")"
  run bash -c "cd '$test_repo' && bash '$HOOK_SH'" <<< "$payload"
  assert_failure
  assert_output --partial "checkout"
}

@test "CAST_CHECKOUT_OK=1 git checkout <existing file, no --> → allows (exit 0)" {
  local test_repo="$HOME/checkout-bare-repo3"
  mkdir -p "$test_repo"
  echo "fixture" > "$test_repo/f.txt"
  local payload
  payload="$(make_bash_payload "CAST_CHECKOUT_OK=1 git checkout f.txt")"
  run bash -c "cd '$test_repo' && bash '$HOOK_SH'" <<< "$payload"
  assert_success
}

@test "git checkout <token that does NOT exist on disk> (branch name) → allows (exit 0) [regression: no false positive]" {
  local test_repo="$HOME/checkout-bare-repo4"
  mkdir -p "$test_repo"
  local payload
  payload="$(make_bash_payload "git checkout some-branch-name")"
  run bash -c "cd '$test_repo' && bash '$HOOK_SH'" <<< "$payload"
  assert_success
}

@test "git checkout release/1.0.0 (branch name shaped like a path, no matching dir) → allows (exit 0) [regression: no false positive]" {
  local test_repo="$HOME/checkout-bare-repo5"
  mkdir -p "$test_repo"
  local payload
  payload="$(make_bash_payload "git checkout release/1.0.0")"
  run bash -c "cd '$test_repo' && bash '$HOOK_SH'" <<< "$payload"
  assert_success
}

@test "git checkout HEAD~1 (ref, not a path) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload 'git checkout HEAD~1')"
  assert_success
}

@test "git checkout @{-1} (ref shorthand, not a path) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload 'git checkout @{-1}')"
  assert_success
}

@test "git checkout --detach (flag, no pathspec) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout --detach")"
  assert_success
}

@test "git checkout -B main origin/main (multi-token branch-create form) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout -B main origin/main")"
  assert_success
}

# ---------------------------------------------------------------------------
# git checkout -f/--force block Tests (2026-08-17 third follow-up, final
# round before ship) — forces a branch switch through local changes,
# discarding them, same as bare-pathspec checkout.
# ---------------------------------------------------------------------------

@test "git checkout -f main → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout -f main")"
  assert_failure
  assert_output --partial "checkout"
}

@test "git checkout --force main → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout --force main")"
  assert_failure
  assert_output --partial "checkout"
}

@test "git checkout -f (bare, no branch arg) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout -f")"
  assert_failure
  assert_output --partial "checkout"
}

@test "git checkout -f -b new (force combined with branch-create) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout -f -b new")"
  assert_failure
  assert_output --partial "checkout"
}

@test "CAST_CHECKOUT_OK=1 git checkout -f main → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_CHECKOUT_OK=1 git checkout -f main")"
  assert_success
}

@test "git checkout -b new (regression: -b must not misfire as -f) → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout -b new")"
  assert_success
}

# ---------------------------------------------------------------------------
# git checkout -f clustered short-flag completion (2026-08-17 fourth
# follow-up) — `git checkout -fb newbranch` is valid git, parsed as
# `-f -b newbranch` (confirmed: `git checkout -fb` alone errors with
# "switch `b' requires a value"), and is fully destructive, but the initial
# standalone-`-f`-only regex missed it. Same fix shape as `_CLEAN_DRY_RUN`
# clustering.
# ---------------------------------------------------------------------------

@test "git checkout -fb newbranch (clustered force+branch-create) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout -fb newbranch")"
  assert_failure
  assert_output --partial "checkout"
}

@test "git checkout -bf newbranch (clustered, reversed order) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout -bf newbranch")"
  assert_failure
  assert_output --partial "checkout"
}

@test "CAST_CHECKOUT_OK=1 git checkout -fb newbranch → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_CHECKOUT_OK=1 git checkout -fb newbranch")"
  assert_success
}

@test "git checkout -B main origin/main (no f in cluster) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout -B main origin/main")"
  assert_success
}

@test "git checkout -q main (no f in cluster) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout -q main")"
  assert_success
}

@test "git checkout -t origin/x (no f in cluster) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout -t origin/x")"
  assert_success
}

@test "git checkout -p (no f in cluster) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout -p")"
  assert_success
}

@test "git checkout -m (no f in cluster) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout -m")"
  assert_success
}

# ---------------------------------------------------------------------------
# git restore block Tests (2026-08-17 incident class)
# ---------------------------------------------------------------------------

@test "git restore . without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git restore .")"
  assert_failure
  assert_output --partial "restore"
}

@test "git restore file.txt (bare, worktree-destructive) without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git restore file.txt")"
  assert_failure
  assert_output --partial "restore"
}

@test "git restore --staged --worktree . (worktree present) without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git restore --staged --worktree .")"
  assert_failure
  assert_output --partial "restore"
}

@test "git restore --staged file.txt (index-only) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git restore --staged file.txt")"
  assert_success
}

@test "CAST_RESTORE_OK=1 git restore . → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_RESTORE_OK=1 git restore .")"
  assert_success
}

@test "CAST_RESTORE_OK=1 with extra VAR=value before git restore . → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_RESTORE_OK=1 CAST_SKIP_PLUGIN_DRIFT=1 git restore .")"
  assert_success
}

@test "CLAUDE_SUBPROCESS=1 + git restore . → still blocks (irreversibility guard always on)" {
  export CLAUDE_SUBPROCESS=1
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git restore .")"
  assert_failure
  assert_output --partial "restore"
}

@test "multiline: CAST_RESTORE_OK=1 on line 2 does NOT unblock git restore . on line 1" {
  local payload
  payload=$(python3 -c "
import json, sys
print(json.dumps({'tool_name': 'Bash', 'tool_input': {'command': sys.argv[1]}}))
" $'git restore .\nCAST_RESTORE_OK=1')
  run bash "$HOOK_SH" <<< "$payload"
  assert_failure
  assert_output --partial "restore"
}

# ---------------------------------------------------------------------------
# git switch block Tests (2026-08-17 third follow-up, final round before
# ship) — `git switch` is the modern branch-changing half of `checkout` and
# was previously COMPLETELY unguarded. Unlike checkout, plain `git switch
# <branch>` is NOT destructive (git refuses it on conflicting local
# changes), so only the force/discard forms block. Own hatch: CAST_SWITCH_OK=1.
# ---------------------------------------------------------------------------

@test "git switch --discard-changes main → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git switch --discard-changes main")"
  assert_failure
  assert_output --partial "switch"
}

@test "git switch -f main → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git switch -f main")"
  assert_failure
  assert_output --partial "switch"
}

@test "git switch --force main → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git switch --force main")"
  assert_failure
  assert_output --partial "switch"
}

@test "git switch main (plain, not destructive) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git switch main")"
  assert_success
}

@test "git switch -c new-branch (create) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git switch -c new-branch")"
  assert_success
}

@test "git switch - (previous branch) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git switch -")"
  assert_success
}

@test "git switch --detach → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git switch --detach")"
  assert_success
}

@test "CAST_SWITCH_OK=1 git switch -f main → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_SWITCH_OK=1 git switch -f main")"
  assert_success
}

@test "CAST_SWITCH_OK=1 with extra VAR=value before git switch -f main → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_SWITCH_OK=1 CAST_SKIP_PLUGIN_DRIFT=1 git switch -f main")"
  assert_success
}

@test "CLAUDE_SUBPROCESS=1 + git switch -f main → still blocks (irreversibility guard always on)" {
  export CLAUDE_SUBPROCESS=1
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git switch -f main")"
  assert_failure
  assert_output --partial "switch"
}

@test "multiline: CAST_SWITCH_OK=1 on line 2 does NOT unblock git switch -f main on line 1" {
  local payload
  payload=$(python3 -c "
import json, sys
print(json.dumps({'tool_name': 'Bash', 'tool_input': {'command': sys.argv[1]}}))
" $'git switch -f main\nCAST_SWITCH_OK=1')
  run bash "$HOOK_SH" <<< "$payload"
  assert_failure
  assert_output --partial "switch"
}

@test "git switch -fc new (clustered force+create) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git switch -fc new")"
  assert_failure
  assert_output --partial "switch"
}

@test "CAST_SWITCH_OK=1 git switch -fc new → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_SWITCH_OK=1 git switch -fc new")"
  assert_success
}

# ---------------------------------------------------------------------------
# Same-line chaining / ALLOW short-circuit Tests (2026-08-17 security fix)
# A matched hatch must suppress ONLY its own op's block, not every later
# destructive op chained on the same line via `;` or `&&`.
# ---------------------------------------------------------------------------

@test "CAST_STASH_OK=1 git stash pop; git reset --hard; git clean -fdx → still blocks (chained bypass)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_STASH_OK=1 git stash pop; git reset --hard; git clean -fdx")"
  assert_failure
}

@test "CAST_RESET_OK=1 git reset --hard && git clean -fdx → still blocks (chained bypass)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_RESET_OK=1 git reset --hard && git clean -fdx")"
  assert_failure
  assert_output --partial "clean"
}

@test "CAST_PUSH_OK=1 git push; git clean -fdx → still blocks (chained bypass)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_PUSH_OK=1 git push; git clean -fdx")"
  assert_failure
  assert_output --partial "clean"
}

@test "CAST_COMMIT_AGENT=1 git commit -m x && git push --force → still blocks (chained bypass, original commit/push trio)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_COMMIT_AGENT=1 git commit -m x && git push --force")"
  assert_failure
  assert_output --partial "push"
}

@test "single-op hatches unaffected by the independent-evaluation fix (commit/push/stash/reset/clean/checkout/restore)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_COMMIT_AGENT=1 git commit -m x")"
  assert_success
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_PUSH_OK=1 git push")"
  assert_success
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_STASH_OK=1 git stash")"
  assert_success
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_RESET_OK=1 git reset --hard")"
  assert_success
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_CLEAN_OK=1 git clean -fd")"
  assert_success
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_CHECKOUT_OK=1 git checkout -- .")"
  assert_success
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_RESTORE_OK=1 git restore .")"
  assert_success
}

@test "combined-prefix hatch (CAST_RESET_OK=1 CAST_CLEAN_OK=1 git reset --hard && git clean -fdx) → BLOCKS (intentional strictness)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_RESET_OK=1 CAST_CLEAN_OK=1 git reset --hard && git clean -fdx")"
  assert_failure
  assert_output --partial "clean"
}

@test "per-command hatch (CAST_RESET_OK=1 git reset --hard && CAST_CLEAN_OK=1 git clean -fdx) → ALLOWED" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_RESET_OK=1 git reset --hard && CAST_CLEAN_OK=1 git clean -fdx")"
  assert_success
}

# ---------------------------------------------------------------------------
# git clean dry-run flag-cluster Tests (2026-08-17 false-positive fix)
# ---------------------------------------------------------------------------

@test "git clean -nd (clustered dry-run+directories) → allows (exit 0) [false-positive fix]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git clean -nd")"
  assert_success
}

@test "git clean -dn (clustered, reversed order) → allows (exit 0) [false-positive fix]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git clean -dn")"
  assert_success
}

@test "git clean -fn (clustered dry-run+force) → allows (exit 0) [false-positive fix]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git clean -fn")"
  assert_success
}

@test "git clean -nfd (clustered, dry-run first) → allows (exit 0) [false-positive fix]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git clean -nfd")"
  assert_success
}

@test "git clean -d (no n, destructive) → still blocks (exit 2) [regression: no false negative]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git clean -d")"
  assert_failure
  assert_output --partial "clean"
}

@test "git clean -xfd (no n, destructive) → still blocks (exit 2) [regression: no false negative]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git clean -xfd")"
  assert_failure
  assert_output --partial "clean"
}

@test "git clean --interactive → still blocks (exit 2) [must not misfire as dry-run on long-flag 'n']" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git clean --interactive")"
  assert_failure
  assert_output --partial "clean"
}

# ---------------------------------------------------------------------------
# Same-op hatch bleed Tests (2026-08-17 follow-up security fix)
# A hatch attached to a HARMLESS invocation of an op must NOT unlock a
# DESTRUCTIVE invocation of the SAME op later on the line — per-segment
# evaluation (split on ; && || |), not per-line.
# ---------------------------------------------------------------------------

@test "CAST_RESET_OK=1 git reset --soft && git reset --hard → still blocks (same-op bleed)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_RESET_OK=1 git reset --soft && git reset --hard")"
  assert_failure
  assert_output --partial "reset"
}

@test "CAST_CLEAN_OK=1 git clean -n && git clean -fdx → still blocks (same-op bleed)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_CLEAN_OK=1 git clean -n && git clean -fdx")"
  assert_failure
  assert_output --partial "clean"
}

@test "CAST_CHECKOUT_OK=1 git checkout main && git checkout -- . → still blocks (same-op bleed)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_CHECKOUT_OK=1 git checkout main && git checkout -- .")"
  assert_failure
  assert_output --partial "checkout"
}

@test "CAST_RESTORE_OK=1 git restore --staged x && git restore . → still blocks (same-op bleed)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_RESTORE_OK=1 git restore --staged x && git restore .")"
  assert_failure
  assert_output --partial "restore"
}

@test "CAST_STASH_OK=1 git stash list && git stash → still blocks (same-op bleed)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_STASH_OK=1 git stash list && git stash")"
  assert_failure
  assert_output --partial "stash"
}

@test "CAST_PUSH_OK=1 git push; git push --force → still blocks (same-op bleed)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_PUSH_OK=1 git push; git push --force")"
  assert_failure
  assert_output --partial "push"
}

@test "CAST_COMMIT_AGENT=1 git commit --dry-run && git commit -m x → still blocks (same-op bleed, pre-existing at HEAD)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_COMMIT_AGENT=1 git commit --dry-run && git commit -m x")"
  assert_failure
  assert_output --partial "commit"
}

@test "per-command chained hatch (CAST_RESET_OK=1 git reset --hard && CAST_CLEAN_OK=1 git clean -fdx) → still ALLOWED after segmentation" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_RESET_OK=1 git reset --hard && CAST_CLEAN_OK=1 git clean -fdx")"
  assert_success
}

@test "combined-prefix hatch still BLOCKS after segmentation (CAST_RESET_OK=1 CAST_CLEAN_OK=1 git reset --hard && git clean -fdx)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_RESET_OK=1 CAST_CLEAN_OK=1 git reset --hard && git clean -fdx")"
  assert_failure
  assert_output --partial "clean"
}

@test "harmless multi-segment lines still allowed after segmentation (git status && git diff)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git status && git diff")"
  assert_success
}

@test "harmless piped line still allowed after segmentation (git log --oneline | head -5)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git log --oneline | head -5")"
  assert_success
}

@test "harmless mixed ; and && line still allowed after segmentation (git diff && git status; git add -A)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git diff && git status; git add -A")"
  assert_success
}

# ---------------------------------------------------------------------------
# git reflog expire/delete block (2026-08-17 recovery-path pass)
# ---------------------------------------------------------------------------

@test "git reflog expire --expire=now --all without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reflog expire --expire=now --all")"
  assert_failure
  assert_output --partial "reflog"
}

@test "git reflog expire --expire-unreachable=now --all without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reflog expire --expire-unreachable=now --all")"
  assert_failure
  assert_output --partial "reflog"
}

@test "git reflog delete HEAD@{0} without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reflog delete HEAD@{0}")"
  assert_failure
  assert_output --partial "reflog"
}

@test "git reflog (bare, read-only) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reflog")"
  assert_success
}

@test "git reflog show HEAD (read-only) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reflog show HEAD")"
  assert_success
}

@test "git reflog exists refs/heads/main (read-only) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reflog exists refs/heads/main")"
  assert_success
}

@test "CAST_REFLOG_OK=1 git reflog expire --expire=now --all → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_REFLOG_OK=1 git reflog expire --expire=now --all")"
  assert_success
}

@test "CAST_REFLOG_OK=1 with extra VAR=value before git reflog expire → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_REFLOG_OK=1 CAST_SKIP_PLUGIN_DRIFT=1 git reflog expire --expire=now --all")"
  assert_success
}

@test "CLAUDE_SUBPROCESS=1 + git reflog delete HEAD@{0} → still blocks (irreversibility guard always on)" {
  export CLAUDE_SUBPROCESS=1
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reflog delete HEAD@{0}")"
  assert_failure
  assert_output --partial "reflog"
}

@test "git reflog expire\`true\` (adjacent command substitution) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload 'git reflog expire`true`')"
  assert_failure
  assert_output --partial "reflog"
}

# ---------------------------------------------------------------------------
# git gc --prune=<value> block (2026-08-17 recovery-path pass)
# ---------------------------------------------------------------------------

@test "git gc --prune=now without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git gc --prune=now")"
  assert_failure
  assert_output --partial 'Raw `git gc --prune=<value>`'
}

@test "git gc --prune=all without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git gc --prune=all")"
  assert_failure
  assert_output --partial 'Raw `git gc --prune=<value>`'
}

@test "git gc --prune=1.hour.ago without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git gc --prune=1.hour.ago")"
  assert_failure
  assert_output --partial 'Raw `git gc --prune=<value>`'
}

@test "bare git gc → blocks (exit 2) [U6a-2: gc runs worktree prune, which follows a planted symlinked entry]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git gc")"
  assert_failure 2
  assert_output --partial "worktree prune"
}

@test "git gc --aggressive → blocks (exit 2) [U6a-2: gc runs worktree prune, which follows a planted symlinked entry]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git gc --aggressive")"
  assert_failure 2
  assert_output --partial "worktree prune"
}

@test "git gc --prune (no value) → blocks (exit 2) [U6a-2: gc runs worktree prune, which follows a planted symlinked entry]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git gc --prune")"
  assert_failure 2
  assert_output --partial "worktree prune"
}

@test "git gc --no-prune → blocks (exit 2) [U6a-2: gc runs worktree prune, which follows a planted symlinked entry]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git gc --no-prune")"
  assert_failure 2
  assert_output --partial "worktree prune"
}

@test "git gc --auto → blocks (exit 2) [U6a-2: gc runs worktree prune, which follows a planted symlinked entry]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git gc --auto")"
  assert_failure 2
  assert_output --partial "worktree prune"
}

@test "git gcfoo (look-alike token) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git gcfoo")"
  assert_success
}

@test "CAST_GC_OK=1 git gc (bare) → allows (exit 0) [U6a-2 hatch]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_GC_OK=1 git gc")"
  assert_success
}

@test "git maintenance run → blocks (exit 2) [U6a-2]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git maintenance run --task=gc")"
  assert_failure 2
  assert_output --partial "maintenance run"
}

@test "CAST_GC_OK=1 git maintenance run → allows (exit 0) [U6a-2 hatch]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_GC_OK=1 git maintenance run")"
  assert_success
}

@test "git maintenance start → allows (exit 0) [U6a-2: only the run subcommand is blocked]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git maintenance start")"
  assert_success
}

@test "CAST_GC_OK=1 git gc --prune=now → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_GC_OK=1 git gc --prune=now")"
  assert_success
}

@test "CAST_GC_OK=1 with extra VAR=value before git gc --prune=now → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_GC_OK=1 CAST_SKIP_PLUGIN_DRIFT=1 git gc --prune=now")"
  assert_success
}

@test "CLAUDE_SUBPROCESS=1 + git gc --prune=now → still blocks (irreversibility guard always on)" {
  export CLAUDE_SUBPROCESS=1
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git gc --prune=now")"
  assert_failure
  assert_output --partial 'Raw `git gc --prune=<value>`'
}

# ---------------------------------------------------------------------------
# git prune block (2026-08-17 recovery-path pass)
# ---------------------------------------------------------------------------

@test "bare git prune without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git prune")"
  assert_failure
  assert_output --partial "prune"
}

@test "git prune --expire=now without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git prune --expire=now")"
  assert_failure
  assert_output --partial "prune"
}

@test "git prune -n (dry run) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git prune -n")"
  assert_success
}

@test "git prune --dry-run → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git prune --dry-run")"
  assert_success
}

@test "git prune-packed (distinct non-destructive command) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git prune-packed")"
  assert_success
}

@test "git remote prune origin (different subcommand's argument) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git remote prune origin")"
  assert_success
}

@test "git worktree prune → blocks (exit 2) [U6a-2: follows a planted symlinked .git/worktrees entry and empties its target]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git worktree prune")"
  assert_failure 2
  assert_output --partial "CAST_WORKTREE_OK=1"
}

@test "git worktree prune --dry-run → allows (exit 0) [U6a-2: dry run is the safe form]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git worktree prune --dry-run")"
  assert_success
}

@test "CAST_WORKTREE_OK=1 git worktree prune → allows (exit 0) [U6a-2 hatch]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_WORKTREE_OK=1 git worktree prune")"
  assert_success
}

@test "git prunefoo (look-alike token) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git prunefoo")"
  assert_success
}

@test "CAST_PRUNE_OK=1 git prune → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_PRUNE_OK=1 git prune")"
  assert_success
}

@test "CAST_PRUNE_OK=1 with extra VAR=value before git prune → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_PRUNE_OK=1 CAST_SKIP_PLUGIN_DRIFT=1 git prune")"
  assert_success
}

@test "CLAUDE_SUBPROCESS=1 + git prune → still blocks (irreversibility guard always on)" {
  export CLAUDE_SUBPROCESS=1
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git prune")"
  assert_failure
  assert_output --partial "prune"
}

@test "git prune\$(true) (adjacent command substitution) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload 'git prune$(true)')"
  assert_failure
  assert_output --partial "prune"
}

@test "git -C /repo prune (global option tolerance) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -C /repo prune")"
  assert_failure
  assert_output --partial "prune"
}

@test "CAST_PRUNE_OK=1 git -C /repo prune (global option tolerance) → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_PRUNE_OK=1 git -C /repo prune")"
  assert_success
}

# ---------------------------------------------------------------------------
# git gc/reflog config-route bypass block (2026-08-17 recovery-path pass,
# follow-up): -c inline config injection + `git config` writes of an expiry
# key, both under the existing CAST_GC_OK=1 hatch
# ---------------------------------------------------------------------------

@test "git -c gc.pruneExpire=now gc without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -c gc.pruneExpire=now gc")"
  assert_failure
  assert_output --partial 'Raw `git gc` blocked'
}

@test "git -c gc.reflogExpire=now gc without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -c gc.reflogExpire=now gc")"
  assert_failure
  assert_output --partial 'Raw `git gc` blocked'
}

@test "git -c gc.reflogExpireUnreachable=now gc without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -c gc.reflogExpireUnreachable=now gc")"
  assert_failure
  assert_output --partial 'Raw `git gc` blocked'
}

@test "git -c gc.reflogExpire=now -c gc.pruneExpire=now gc (combined, ONE command) without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -c gc.reflogExpire=now -c gc.pruneExpire=now gc")"
  assert_failure
  assert_output --partial 'Raw `git gc` blocked'
}

@test "git --git-dir=.git -c gc.pruneExpire=now gc (global option tolerance) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git --git-dir=.git -c gc.pruneExpire=now gc")"
  assert_failure
  assert_output --partial 'Raw `git gc` blocked'
}

@test "git -c gc.pruneexpire=now gc (lowercase key, git config keys are case-insensitive) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -c gc.pruneexpire=now gc")"
  assert_failure
  assert_output --partial 'Raw `git gc` blocked'
}

# _GC_CINJECT_MSG coverage: every test above ends in `gc`, so the gc-any rule fires first.
# These end in a NON-gc subcommand, so only the config-layer (-c gc.*Expire=) rule can block.
@test "git -c gc.pruneExpire=now status (non-gc subcommand) → blocks with the config-layer-bypass message (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -c gc.pruneExpire=now status")"
  assert_failure 2
  assert_output --partial 'config-layer bypass'
  refute_output --partial 'Raw `git gc` blocked'
}

@test "git -c gc.reflogExpire=now fetch (non-gc subcommand) → blocks with the config-layer-bypass message (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -c gc.reflogExpire=now fetch")"
  assert_failure 2
  assert_output --partial 'config-layer bypass'
}

@test "CAST_GC_OK=1 git -c gc.pruneExpire=now status → allows (exit 0) [cinject hatch]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_GC_OK=1 git -c gc.pruneExpire=now status")"
  assert_success
}

@test "git -c core.quotepath=off log (unrelated key) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -c core.quotepath=off log")"
  assert_success
}

@test "git -c gc.auto=0 status (unrelated gc.* key) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -c gc.auto=0 status")"
  assert_success
}

@test "git -c user.name=x commit → blocks on commit, not on the -c (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -c user.name=x commit")"
  assert_failure
  assert_output --partial "commit"
}

@test "CAST_GC_OK=1 git -c gc.pruneExpire=now gc → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_GC_OK=1 git -c gc.pruneExpire=now gc")"
  assert_success
}

@test "CAST_GC_OK=1 with extra VAR=value before git -c gc.pruneExpire=now gc → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_GC_OK=1 CAST_SKIP_PLUGIN_DRIFT=1 git -c gc.pruneExpire=now gc")"
  assert_success
}

@test "CLAUDE_SUBPROCESS=1 + git -c gc.pruneExpire=now gc → still blocks (irreversibility guard always on)" {
  export CLAUDE_SUBPROCESS=1
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -c gc.pruneExpire=now gc")"
  assert_failure
  assert_output --partial 'Raw `git gc` blocked'
}

@test "git config gc.pruneExpire now without escape hatch → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config gc.pruneExpire now")"
  assert_failure
  assert_output --partial '`git config` write of'
}

@test "git config --local gc.pruneExpire now (any form) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config --local gc.pruneExpire now")"
  assert_failure
  assert_output --partial '`git config` write of'
}

@test "git config --replace-all gc.pruneExpire now (any form) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config --replace-all gc.pruneExpire now")"
  assert_failure
  assert_output --partial '`git config` write of'
}

@test "git config gc.pruneexpire now (lowercase key) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config gc.pruneexpire now")"
  assert_failure
  assert_output --partial '`git config` write of'
}

@test "git config gc.reflogExpire now → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config gc.reflogExpire now")"
  assert_failure
  assert_output --partial '`git config` write of'
}

@test "git config gc.reflogExpireUnreachable now → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config gc.reflogExpireUnreachable now")"
  assert_failure
  assert_output --partial '`git config` write of'
}

@test "git config user.email x (unrelated key) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config user.email x")"
  assert_success
}

@test "git config --get gc.pruneExpire (a READ) → allows (exit 0) [subtle: read must not be mistaken for write]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config --get gc.pruneExpire")"
  assert_success
}

@test "git config gc.pruneExpire (bare key, no value — a READ) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config gc.pruneExpire")"
  assert_success
}

# `git config --get <key> <value-pattern>` is a READ — the value-pattern is a
# FILTER argument, not a set-value — but it has a token after the key, which
# would otherwise satisfy the write-detection lookahead on its own. This test
# is the only thing that discriminates the `(?!.*--get)` condition: with the
# value-token requirement alone (no --get exclusion), this form is still
# wrongly allowed to look like a write and blocks; only the --get exemption
# saves it.
@test "git config --get gc.pruneExpire now (READ with value-pattern filter) → allows (exit 0) [subtle: --get exemption is load-bearing, not redundant with the value-token check]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config --get gc.pruneExpire now")"
  assert_success
}

@test "git config --get-regexp gc.*Expire now (READ, --get-family) → allows (exit 0) [regression: no false positive]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config --get-regexp gc.*Expire now")"
  assert_success
}

@test "CAST_GC_OK=1 git config gc.pruneExpire now → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_GC_OK=1 git config gc.pruneExpire now")"
  assert_success
}

@test "CAST_GC_OK=1 with extra VAR=value before git config gc.pruneExpire now → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_GC_OK=1 CAST_SKIP_PLUGIN_DRIFT=1 git config gc.pruneExpire now")"
  assert_success
}

@test "CLAUDE_SUBPROCESS=1 + git config gc.pruneExpire now → still blocks (irreversibility guard always on)" {
  export CLAUDE_SUBPROCESS=1
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config gc.pruneExpire now")"
  assert_failure
  assert_output --partial '`git config` write of'
}

@test "git config gc.pruneExpire now && git gc (config-write-then-bare-gc bypass) → blocks (exit 2) [the exact measured bypass this closes]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config gc.pruneExpire now && git gc")"
  assert_failure
  assert_output --partial '`git config` write of'
}

@test "CAST_GC_OK=1 git -c gc.pruneExpire=now gc && git gc --prune=now → still BLOCKS (segment 2 carries no hatch)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_GC_OK=1 git -c gc.pruneExpire=now gc && git gc --prune=now")"
  assert_failure
  assert_output --partial 'Raw `git gc --prune=<value>`'
}

@test "CAST_GC_OK=1 git config gc.pruneExpire now && git gc --prune=now → still BLOCKS (segment 2 carries no hatch)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_GC_OK=1 git config gc.pruneExpire now && git gc --prune=now")"
  assert_failure
  assert_output --partial 'Raw `git gc --prune=<value>`'
}

# ---------------------------------------------------------------------------
# reflog/gc/prune: per-segment hatch scoping + cross-op independence
# (2026-08-17 fix — must not regress)
# ---------------------------------------------------------------------------

@test "CAST_GC_OK=1 git gc --prune=now && git prune → still BLOCKS (segment 2 carries no hatch)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_GC_OK=1 git gc --prune=now && git prune")"
  assert_failure
  assert_output --partial "prune"
}

@test "CAST_GC_OK=1 git gc --prune=now && CAST_PRUNE_OK=1 git prune → ALLOWED (each segment carries its own hatch)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_GC_OK=1 git gc --prune=now && CAST_PRUNE_OK=1 git prune")"
  assert_success
}

@test "CAST_PRUNE_OK=1 git prune; git reset --hard → still BLOCKS (cross-op independence)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_PRUNE_OK=1 git prune; git reset --hard")"
  assert_failure
  assert_output --partial "reset"
}

# ---------------------------------------------------------------------------
# Empty Input Handling
# ---------------------------------------------------------------------------

@test "empty input → exits 0 (graceful no-op)" {
  run bash "$HOOK_SH" <<< ""
  assert_success
}

@test "malformed JSON input → exits 0 (graceful failure)" {
  run bash "$HOOK_SH" <<< "not valid json at all"
  assert_success
}

# ---------------------------------------------------------------------------
# shlex tokenization: quoted-subcommand evasion blocks [2026-08-17]
# Normalization via _normalize_git_segment() rewrites tokens that start with
# git; these cases test that quoted subcommands (attempting to evade the block)
# are still caught.
# ---------------------------------------------------------------------------

@test "git \"commit\" -m x (quoted subcommand) → blocks (exit 2) [shlex tokenization]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git \"commit\" -m x")"
  assert_failure
  assert_output --partial "commit"
}

@test "git \"push\" (quoted subcommand) → blocks (exit 2) [shlex tokenization]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git \"push\"")"
  assert_failure
  assert_output --partial "push"
}

@test "git \"stash\" (quoted subcommand) → blocks (exit 2) [shlex tokenization]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git \"stash\"")"
  assert_failure
  assert_output --partial "stash"
}

@test "git reset \"--hard\" (quoted flag) → blocks (exit 2) [shlex tokenization]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reset \"--hard\"")"
  assert_failure
  assert_output --partial "reset"
}

@test "git \"reset\" --hard (quoted subcommand) → blocks (exit 2) [shlex tokenization]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git \"reset\" --hard")"
  assert_failure
  assert_output --partial "reset"
}

@test "git checkout \"--\" . (quoted path arg) → blocks (exit 2) [shlex tokenization]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git checkout \"--\" .")"
  assert_failure
  assert_output --partial "checkout"
}

@test "git switch \"--discard-changes\" main (quoted flag) → blocks (exit 2) [shlex tokenization]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git switch \"--discard-changes\" main")"
  assert_failure
  assert_output --partial "switch"
}

@test "git gc \"--prune=now\" (quoted flag) → blocks (exit 2) [shlex tokenization]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git gc \"--prune=now\"")"
  assert_failure
  assert_output --partial 'Raw `git gc --prune=<value>`'
}

@test "git reflog \"expire\" --all (quoted subcommand) → blocks (exit 2) [shlex tokenization]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git reflog \"expire\" --all")"
  assert_failure
  assert_output --partial "reflog"
}

@test "git \"prune\" (quoted subcommand) → blocks (exit 2) [shlex tokenization]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git \"prune\"")"
  assert_failure
  assert_output --partial "prune"
}

@test "git -c \"gc.pruneExpire=now\" gc (quoted -c value) → blocks (exit 2) [shlex tokenization]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -c \"gc.pruneExpire=now\" gc")"
  assert_failure
  assert_output --partial 'Raw `git gc` blocked'
}

@test "git \"config\" gc.pruneExpire now (quoted subcommand) → blocks (exit 2) [shlex tokenization]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git \"config\" gc.pruneExpire now")"
  assert_failure
  assert_output --partial "config"
}

# ---------------------------------------------------------------------------
# shlex tokenization: absolute-path normalization
# Absolute paths to git binary are normalized to basename; the guard pattern
# still matches the bare git command.
# ---------------------------------------------------------------------------

@test "/usr/bin/git reset --hard (absolute path to git) → blocks (exit 2) [path normalization]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "/usr/bin/git reset --hard")"
  assert_failure
  assert_output --partial "reset"
}

@test "/opt/homebrew/bin/git push (absolute path to git, homebrew) → blocks (exit 2) [path normalization]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "/opt/homebrew/bin/git push")"
  assert_failure
  assert_output --partial "push"
}

# ---------------------------------------------------------------------------
# config-edit block: new gate (2026-08-17)
# git config edit/--edit/-e are blocked to prevent interactive editor abuse.
# ---------------------------------------------------------------------------

@test "git config edit → blocks (exit 2) [config-edit block]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config edit")"
  assert_failure
  assert_output --partial "config"
}

@test "git config --edit → blocks (exit 2) [config-edit block]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config --edit")"
  assert_failure
  assert_output --partial "config"
}

@test "git config -e → blocks (exit 2) [config-edit block]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config -e")"
  assert_failure
  assert_output --partial "config"
}

# ---------------------------------------------------------------------------
# Regression fence: normalization must be narrow (git-basename-only)
# These cases verify that the shlex rewrite does NOT over-apply.
# ---------------------------------------------------------------------------

@test "rg \"git push\" docs/ (string search, not command) → allows (exit 0) [regression: must not rewrite non-commands]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "rg \"git push\" docs/")"
  assert_success
}

@test "grep -n \"git commit\" scripts/cast-git-guard.py (string search) → allows (exit 0) [regression: string literal must not trigger guard]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "grep -n \"git commit\" scripts/cast-git-guard.py")"
  assert_success
}

@test "gh pr create --body \"adds git push guard\" (gh tool with git string in arg) → blocks (exit 2) [PRE-EXISTING at HEAD, unchanged by tokenization: the raw pattern sees a literal space before 'git' INSIDE the quoted string; this is the known prose-mention behaviour — ship such text via 'git commit -F <file>' — NOT a regression introduced by this unit, and pinned here only to prove the git-head-only normalization did not widen it]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "gh pr create --body \"adds git push guard\"")"
  assert_failure
  assert_output --partial "push"
}

@test "./mygit reset --hard (basename ≠ git; must not match) → allows (exit 0) [regression: basename check is strict]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "./mygit reset --hard")"
  assert_success
}

@test "CAST_RESET_OK=1 git reset \"--hard\" (hatch + quoted flag) → allows (exit 0) [regression: hatch survives normalization]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_RESET_OK=1 git reset \"--hard\"")"
  assert_success
}

@test "CAST_PUSH_OK=1 git \"push\" (hatch + quoted subcommand) → allows (exit 0) [regression: hatch survives normalization]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_PUSH_OK=1 git \"push\"")"
  assert_success
}

@test "git restore \"--staged\" f.txt (quoted flag on safe restore) → allows (exit 0) [regression: non-blocked git subcommand unaffected]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git restore \"--staged\" f.txt")"
  assert_success
}

@test "git config --global user.email x (safe config write) → allows (exit 0) [regression: safe config operations allowed]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config --global user.email x")"
  assert_success
}

@test "git config --get-regexp gc.*Expire (config read with regex) → allows (exit 0) [regression: config-edit block must not misfire on reads]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config --get-regexp gc.*Expire")"
  assert_success
}

@test "CAST_GC_OK=1 git config --edit (config-edit hatch works) → allows (exit 0) [regression: the escape hatch is functional]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_GC_OK=1 git config --edit")"
  assert_success
}

# ---------------------------------------------------------------------------
# 2026-08-17 security-gate follow-up: config-edit subcommand-position
# anchoring (was: bare "edit" matched anywhere on the line) + hatch
# whitespace-value join fix in _normalize_git_segment.
# ---------------------------------------------------------------------------

@test "git config --global edit → blocks (exit 2) [defence-in-depth: MEASURED on git 2.55, this form does NOT open the editor — git parses 'edit' as a key and errors; blocked anyway in case a later git accepts the legacy flags-then-subcommand order]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config --global edit")"
  assert_failure
  assert_output --partial "config"
}

@test "git config --local edit → blocks (exit 2) [defence-in-depth, same as --global edit: not a live editor route on git 2.55, blocked so a future git cannot reopen it silently]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config --local edit")"
  assert_failure
  assert_output --partial "config"
}

@test "git config --global -e → blocks (exit 2) [this one IS a live route: MEASURED to open the editor on git 2.55, unlike the bare-edit-after-a-flag forms]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config --global -e")"
  assert_failure
  assert_output --partial "config"
}

@test "git config user.email \"edit@example.com\" (value merely contains 'edit') → allows (exit 0) [gate-finding regression fence: config-edit block must not overmatch on a value]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config user.email \"edit@example.com\"")"
  assert_success
}

@test "git config --get-regexp edit (config read, not the edit subcommand) → allows (exit 0) [gate-finding regression fence: config-edit block must not overmatch a --get-regexp read]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config --get-regexp edit")"
  assert_success
}

@test "git config user.name \"edit\" (value, not the edit subcommand) → allows (exit 0) [gate-finding regression fence: config-edit block must not overmatch on a value]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config user.name \"edit\"")"
  assert_success
}

@test "git config alias.e \"edit\" (alias.* is an exec-capable key) → blocks (exit 2) [exec-config block, CAST_GIT_CONFIG_OK]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git config alias.e \"edit\"")"
  assert_failure 2
  assert_output --partial "CAST_GIT_CONFIG_OK"
}

@test "CAST_RESET_OK=1 FOO=\"bar baz\" git reset --hard (hatch prefix with a whitespace-containing value) → allows (exit 0) [gate-finding regression fence: _normalize_git_segment must not break the hatch on a quoted multi-word value]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_RESET_OK=1 FOO=\"bar baz\" git reset --hard")"
  assert_success
}

@test "CAST_RESET_OK=\"1\" git reset --hard (quoted hatch value, a real bash assignment) → allows (exit 0) [gate-finding regression fence: quoted-value hatch must survive normalization]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_RESET_OK=\"1\" git reset --hard")"
  assert_success
}

@test "CAST_RESET_OK=\"10\" git reset --hard (wrong hatch value) → blocks (exit 2) [gate-finding regression fence: whitespace-value join fix must not loosen the hatch VALUE check]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_RESET_OK=\"10\" git reset --hard")"
  assert_failure
  assert_output --partial "reset"
}

# ---------------------------------------------------------------------------
# shlex tokenization: unbalanced-quote fallback
# When shlex.split() raises ValueError (unterminated quote), normalization
# returns None and the RAW pattern still blocks the command.
# ---------------------------------------------------------------------------

@test "git commit -m \"unterminated (unbalanced quote, shlex ValueError) → blocks (exit 2) [fallback to raw evaluation]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git commit -m \"unterminated")"
  assert_failure
  assert_output --partial "commit"
}

# ---------------------------------------------------------------------------
# git rm force block (2026-08-17 remaining-destructive-ops pass)
# hatch: CAST_GIT_RM_OK=1
# ---------------------------------------------------------------------------

@test "git rm -f f.txt → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git rm -f f.txt")"
  assert_failure
  assert_output --partial "force-remove a modified file"
}

@test "git rm --force f.txt → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git rm --force f.txt")"
  assert_failure
  assert_output --partial "force-remove a modified file"
}

@test "git rm -rf other → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git rm -rf other")"
  assert_failure
  assert_output --partial "force-remove a modified file"
}

@test "git rm -fr other → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git rm -fr other")"
  assert_failure
  assert_output --partial "force-remove a modified file"
}

@test "git rm -rfq other → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git rm -rfq other")"
  assert_failure
  assert_output --partial "force-remove a modified file"
}

# --- security-finding regression fence (2026-08-17) -------------------------
# The `--cached` exemption previously used a bare `--cached\b` lookahead.
# `\b` fires on ANY word→non-word transition, so a pathspec that merely
# STARTS WITH `--cached` (e.g. a file named `--cached-evil.txt`) satisfied
# the lookahead and disabled the entire force-block for the whole command —
# a confirmed HIGH-severity bypass. These four cases reproduce the bypass
# and MUST block. (The corresponding ALLOW fences for the legitimate
# `--cached` flag — `git rm -f --cached f.txt`, `git rm -r --cached sub`,
# `git rm --cached f.txt` — already exist above; this section only adds the
# new BLOCK coverage the fix introduces.)
@test "git rm -f -- --cached-evil.txt (bare \\b bypass regression) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git rm -f -- --cached-evil.txt")"
  assert_failure
  assert_output --partial "force-remove a modified file"
}

@test "git rm -f --cached-evil.txt (bare \\b bypass regression) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git rm -f --cached-evil.txt")"
  assert_failure
  assert_output --partial "force-remove a modified file"
}

@test "git rm -rf -- --cached-evil.txt (bare \\b bypass regression) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git rm -rf -- --cached-evil.txt")"
  assert_failure
  assert_output --partial "force-remove a modified file"
}

@test "git rm -f --cached-suffix/file.txt (bare \\b bypass regression) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git rm -f --cached-suffix/file.txt")"
  assert_failure
  assert_output --partial "force-remove a modified file"
}

@test "git \"rm\" -f f.txt (quoted-token evasion) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git \"rm\" -f f.txt")"
  assert_failure
  assert_output --partial "force-remove a modified file"
}

@test "/usr/bin/git rm -f f.txt (absolute path) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "/usr/bin/git rm -f f.txt")"
  assert_failure
  assert_output --partial "force-remove a modified file"
}

@test "git -C /tmp/x rm -f f.txt (leading -C) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -C /tmp/x rm -f f.txt")"
  assert_failure
  assert_output --partial "force-remove a modified file"
}

@test "git rm f.txt (no force flag; git itself refuses on local mods) → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git rm f.txt")"
  assert_success
}

@test "git rm --cached f.txt (index-only) → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git rm --cached f.txt")"
  assert_success
}

@test "git rm -r --cached sub (index-only, recursive) → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git rm -r --cached sub")"
  assert_success
}

@test "git rm -f --cached f.txt (force + cached is still index-only; worktree untouched) → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git rm -f --cached f.txt")"
  assert_success
}

@test "git rm -nf f.txt (dry-run wins even with force cluster) → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git rm -nf f.txt")"
  assert_success
}

@test "git rm -n f.txt (dry-run) → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git rm -n f.txt")"
  assert_success
}

@test "CAST_GIT_RM_OK=1 git rm -f f.txt → allows (exit 0) [hatch]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_GIT_RM_OK=1 git rm -f f.txt")"
  assert_success
}

@test "CAST_GIT_RM_OK=1 git rm -f f.txt && git rm -f g.txt → blocks (exit 2) [hatch does not carry across segments]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_GIT_RM_OK=1 git rm -f f.txt && git rm -f g.txt")"
  assert_failure
  assert_output --partial "force-remove a modified file"
}

# ---------------------------------------------------------------------------
# git branch force-delete block (2026-08-17 remaining-destructive-ops pass)
# hatch: CAST_BRANCH_OK=1
# ---------------------------------------------------------------------------

@test "git branch -D feature → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch -D feature")"
  assert_failure
  assert_output --partial "force-deletes an unmerged branch ref"
}

@test "git branch --delete --force feature → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch --delete --force feature")"
  assert_failure
  assert_output --partial "force-deletes an unmerged branch ref"
}

@test "git branch -qD feature (clustered) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch -qD feature")"
  assert_failure
  assert_output --partial "force-deletes an unmerged branch ref"
}

@test "git branch -d x --force (measured destructive) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch -d x --force")"
  assert_failure
  assert_output --partial "force-deletes an unmerged branch ref"
}

@test "git branch --force --delete x (reversed order) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch --force --delete x")"
  assert_failure
  assert_output --partial "force-deletes an unmerged branch ref"
}

@test "git \"branch\" -D feature (quoted-token evasion) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git \"branch\" -D feature")"
  assert_failure
  assert_output --partial "force-deletes an unmerged branch ref"
}

@test "git branch -d feature (git refuses unmerged) → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch -d feature")"
  assert_success
}

@test "git branch --delete feature (no force) → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch --delete feature")"
  assert_success
}

@test "git branch (bare, read-only) → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch")"
  assert_success
}

@test "git branch -a → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch -a")"
  assert_success
}

@test "git branch -v → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch -v")"
  assert_success
}

@test "git branch -vv → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch -vv")"
  assert_success
}

@test "git branch -r → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch -r")"
  assert_success
}

@test "git branch --list → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch --list")"
  assert_success
}

@test "git branch -m renamed (rename) → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch -m renamed")"
  assert_success
}

@test "git branch --show-current → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch --show-current")"
  assert_success
}

@test "git branch --merged main → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch --merged main")"
  assert_success
}

@test "git branch --set-upstream-to=origin/main → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch --set-upstream-to=origin/main")"
  assert_success
}

@test "CAST_BRANCH_OK=1 git branch -D feature → allows (exit 0) [hatch]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_BRANCH_OK=1 git branch -D feature")"
  assert_success
}

@test "CAST_BRANCH_OK=1 git branch -D feature && git branch -D other → blocks (exit 2) [hatch does not carry across segments]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_BRANCH_OK=1 git branch -D feature && git branch -D other")"
  assert_failure
  assert_output --partial "force-deletes an unmerged branch ref"
}

# ---------------------------------------------------------------------------
# git worktree remove force block (2026-08-17 remaining-destructive-ops pass)
# hatch: CAST_WORKTREE_OK=1
# ---------------------------------------------------------------------------

@test "git worktree remove -f /tmp/wt → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git worktree remove -f /tmp/wt")"
  assert_failure
  assert_output --partial "deletes a worktree even when"
}

@test "git worktree remove --force /tmp/wt → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git worktree remove --force /tmp/wt")"
  assert_failure
  assert_output --partial "deletes a worktree even when"
}

@test "git worktree remove -fq /tmp/wt (clustered force flag) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git worktree remove -fq /tmp/wt")"
  assert_failure
  assert_output --partial "deletes a worktree even when"
}

@test "git worktree remove /tmp/wt (git refuses on dirty AND untracked-only) → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git worktree remove /tmp/wt")"
  assert_success
}

@test "git worktree add -f /tmp/wt (force on add is not destructive) → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git worktree add -f /tmp/wt")"
  assert_success
}

@test "git worktree list → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git worktree list")"
  assert_success
}

@test "git worktree prune -n (dry run) → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git worktree prune -n")"
  assert_success
}

@test "git worktree add /tmp/wt -b b → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git worktree add /tmp/wt -b b")"
  assert_success
}

@test "CAST_WORKTREE_OK=1 git worktree remove -f /tmp/wt → allows (exit 0) [hatch]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_WORKTREE_OK=1 git worktree remove -f /tmp/wt")"
  assert_success
}

@test "CAST_WORKTREE_OK=1 git worktree remove -f /tmp/wt && git worktree remove -f /tmp/wt2 → blocks (exit 2) [hatch does not carry across segments]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_WORKTREE_OK=1 git worktree remove -f /tmp/wt && git worktree remove -f /tmp/wt2")"
  assert_failure
  assert_output --partial "deletes a worktree even when"
}

# ---------------------------------------------------------------------------
# git update-ref delete block (2026-08-17 remaining-destructive-ops pass)
# hatch: CAST_UPDATE_REF_OK=1
# NOTE: `git update-ref --delete` is NOT a valid git flag (measured rc=129
# usage error on git 2.55.0) — only `-d` deletes. Its absence from the block
# pattern is deliberate, not an oversight; there is nothing to add.
# ---------------------------------------------------------------------------

@test "git update-ref -d refs/heads/feature → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git update-ref -d refs/heads/feature")"
  assert_failure
  assert_output --partial "deletes a ref and its reflog"
}

@test "git update-ref --stdin (payload invisible to scanner, denied by default) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git update-ref --stdin")"
  assert_failure
  assert_output --partial "deletes a ref and its reflog"
}

@test "/usr/bin/git update-ref -d refs/heads/feature (absolute path) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "/usr/bin/git update-ref -d refs/heads/feature")"
  assert_failure
  assert_output --partial "deletes a ref and its reflog"
}

@test "git update-ref refs/heads/tmp HEAD (create/update via args) → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git update-ref refs/heads/tmp HEAD")"
  assert_success
}

@test "git update-ref -m msg refs/heads/tmp HEAD → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git update-ref -m msg refs/heads/tmp HEAD")"
  assert_success
}

@test "git update-ref refs/heads/tmp2 HEAD~1 (update via args, no -d/--stdin) → allows (exit 0)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git update-ref refs/heads/tmp2 HEAD~1")"
  assert_success
}

@test "CAST_UPDATE_REF_OK=1 git update-ref -d refs/heads/feature → allows (exit 0) [hatch]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_UPDATE_REF_OK=1 git update-ref -d refs/heads/feature")"
  assert_success
}

@test "CAST_UPDATE_REF_OK=1 git update-ref -d refs/heads/feature && git update-ref -d refs/heads/other → blocks (exit 2) [hatch does not carry across segments]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_UPDATE_REF_OK=1 git update-ref -d refs/heads/feature && git update-ref -d refs/heads/other")"
  assert_failure
  assert_output --partial "deletes a ref and its reflog"
}

# ---------------------------------------------------------------------------
# git filter-branch block (2026-08-17 remaining-destructive-ops pass)
# hatch: CAST_FILTER_BRANCH_OK=1
# filter-branch has no non-destructive read-only mode, so every real
# invocation blocks; the ALLOW-side regressions below exercise the
# (?![\w-]) token-boundary guard instead (must not overmatch a longer
# hyphenated/suffixed token or a non-git command containing the substring).
# ---------------------------------------------------------------------------

@test "git filter-branch -f --msg-filter cat HEAD → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git filter-branch -f --msg-filter cat HEAD")"
  assert_failure
  assert_output --partial "rewrites history"
}

@test "git filter-branch (bare) → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git filter-branch")"
  assert_failure
  assert_output --partial "rewrites history"
}

@test "git filter-branch --tag-name-filter cat -- --all → blocks (exit 2)" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git filter-branch --tag-name-filter cat -- --all")"
  assert_failure
  assert_output --partial "rewrites history"
}

@test "git filter-branches (longer token; must not overmatch via bare \\\\b) → allows (exit 0) [token-boundary regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git filter-branches")"
  assert_success
}

@test "echo test filter-branch (non-git command containing the substring) → allows (exit 0) [regression: must not overmatch outside a git invocation]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "echo test filter-branch")"
  assert_success
}

@test "CAST_FILTER_BRANCH_OK=1 git filter-branch -f --msg-filter cat HEAD → allows (exit 0) [hatch]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_FILTER_BRANCH_OK=1 git filter-branch -f --msg-filter cat HEAD")"
  assert_success
}

@test "CAST_FILTER_BRANCH_OK=1 git filter-branch -f --msg-filter cat HEAD && git filter-branch -f --msg-filter cat HEAD → blocks (exit 2) [hatch does not carry across segments]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_FILTER_BRANCH_OK=1 git filter-branch -f --msg-filter cat HEAD && git filter-branch -f --msg-filter cat HEAD")"
  assert_failure
  assert_output --partial "rewrites history"
}

# ---------------------------------------------------------------------------
# Out-of-scope regression fence (2026-08-17): both measured non-destructive
# on git 2.55.0 — sparse-checkout refuses to remove modified files and
# ignores untracked-only content; `rm -r --cached` is index-only. Neither
# is covered by any of the five new blocks above; these assert they STAY
# allowed (a false positive here is a shipping blocker per Ed's decision).
# ---------------------------------------------------------------------------

@test "git sparse-checkout set keep → allows (exit 0) [out-of-scope regression fence]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git sparse-checkout set keep")"
  assert_success
}

@test "git sparse-checkout init --cone → allows (exit 0) [out-of-scope regression fence]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git sparse-checkout init --cone")"
  assert_success
}

@test "git sparse-checkout disable → allows (exit 0) [out-of-scope regression fence]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git sparse-checkout disable")"
  assert_success
}

@test "git sparse-checkout list → allows (exit 0) [out-of-scope regression fence]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git sparse-checkout list")"
  assert_success
}

@test "git rm -r --cached sub (index-only recursive removal, duplicate regression fence) → allows (exit 0) [out-of-scope regression fence]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git rm -r --cached sub")"
  assert_success
}

# ---------------------------------------------------------------------------
# git global-option bypass fix (2026-08-18, security review)
# `_GIT_OPTS` was a 5-form enumerated allowlist; ANY other legal git global
# option (or one of those 5 forms spelled differently) broke the `git`-to-
# subcommand anchor in every BLOCK/ALLOW pattern, allowing all 16 guarded
# ops. Fixed by dropping global-option tokens in `_normalize_git_segment`
# instead of extending the regex allowlist. Every case below was measured
# ALLOWED (bypassed) at HEAD `ba039b5` before this fix.
# ---------------------------------------------------------------------------

@test "git -C '/tmp/my dir' reset --hard (quoted -C value, space form) → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -C '/tmp/my dir' reset --hard")"
  assert_failure 2
}

@test "git -C '/tmp/my dir' push (quoted -C value, space form) → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -C '/tmp/my dir' push")"
  assert_failure 2
}

@test "git -C '/tmp/my dir' clean -fdx (quoted -C value, space form) → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -C '/tmp/my dir' clean -fdx")"
  assert_failure 2
}

@test "git -C '/tmp/my dir' commit -m x (quoted -C value, space form) → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -C '/tmp/my dir' commit -m x")"
  assert_failure 2
}

@test "git --git-dir='/tmp/my dir/.git' reset --hard (quoted --git-dir value) → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git --git-dir='/tmp/my dir/.git' reset --hard")"
  assert_failure 2
}

@test "git --work-tree='/tmp/my dir' clean -fdx (quoted --work-tree value) → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git --work-tree='/tmp/my dir' clean -fdx")"
  assert_failure 2
}

@test "git -c 'user.name=A B' reset --hard (quoted -c value with a space) → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -c 'user.name=A B' reset --hard")"
  assert_failure 2
}

@test "git -C/tmp/x reset --hard (attached -C, no separator; MEASURED: real git rejects this form, dropped as an opaque flag anyway) → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -C/tmp/x reset --hard")"
  assert_failure 2
}

@test "git --git-dir /tmp/x/.git reset --hard (space form; only the = form was allowlisted) → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git --git-dir /tmp/x/.git reset --hard")"
  assert_failure 2
}

@test "git --work-tree /tmp/x reset --hard (space form; only the = form was allowlisted) → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git --work-tree /tmp/x reset --hard")"
  assert_failure 2
}

@test "git -p reset --hard (unenumerated global flag; two-character bypass of the entire module) → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -p reset --hard")"
  assert_failure 2
}

@test "git --paginate reset --hard → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git --paginate reset --hard")"
  assert_failure 2
}

@test "git --bare reset --hard → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git --bare reset --hard")"
  assert_failure 2
}

@test "git --literal-pathspecs reset --hard → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git --literal-pathspecs reset --hard")"
  assert_failure 2
}

@test "git --no-replace-objects reset --hard → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git --no-replace-objects reset --hard")"
  assert_failure 2
}

@test "git --no-optional-locks reset --hard → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git --no-optional-locks reset --hard")"
  assert_failure 2
}

@test "git --exec-path=/usr/lib/git-core reset --hard (attached =, MEASURED: bare form has no value-consumption at all on git 2.55) → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git --exec-path=/usr/lib/git-core reset --hard")"
  assert_failure 2
}

@test "git --namespace=foo reset --hard → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git --namespace=foo reset --hard")"
  assert_failure 2
}

@test "git --attr-source=HEAD reset --hard → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git --attr-source=HEAD reset --hard")"
  assert_failure 2
}

@test "CAST_RESET_OK=1 git -p reset --hard (hatch survives a global option) → allows (exit 0) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_RESET_OK=1 git -p reset --hard")"
  assert_success
}

@test "CAST_PUSH_OK=1 git -C '/tmp/my dir' push (hatch survives a quoted-value global option) → allows (exit 0) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_PUSH_OK=1 git -C '/tmp/my dir' push")"
  assert_success
}

@test "git -p -c gc.pruneExpire=now gc (config-injection block must still fire off the RAW segment when -c is preceded by another global option) → blocks (exit 2) [global-option bypass regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -p -c gc.pruneExpire=now gc")"
  assert_failure 2
}

# --- non-regression: legitimate global-option use on non-blocked ops stays allowed ---

@test "git -c foo=bar log (non-blocked subcommand, attached -c form) → allows (exit 0) [global-option bypass, non-regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -c foo=bar log")"
  assert_success
}

@test "git -C /tmp/x status (non-blocked subcommand, -C space form) → allows (exit 0) [global-option bypass, non-regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -C /tmp/x status")"
  assert_success
}

@test "git --no-pager diff (non-blocked subcommand) → allows (exit 0) [global-option bypass, non-regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git --no-pager diff")"
  assert_success
}

@test "git worktree add -f /tmp/x (no leading global option at all) → allows (exit 0) [global-option bypass, non-regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git worktree add -f /tmp/x")"
  assert_success
}

@test "rg \"git reset --hard\" docs/ (string search, not a command) → allows (exit 0) [global-option bypass, non-regression]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "rg \"git reset --hard\" docs/")"
  assert_success
}

@test "git -c \"gc.pruneExpire=now\" gc (quoted -c value, NO whitespace inside; config-injection block must survive quote-stripping) → blocks (exit 2) [global-option bypass regression: -c preservation]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git -c \"gc.pruneExpire=now\" gc")"
  assert_failure 2
}

# ---------------------------------------------------------------------------
# git branch -M / -f force-overwrite (2026-08-18, remaining-destructive-ops
# follow-up). `-M` clobbers an existing destination branch (dangling-blob-
# recoverable, same class as `reset --hard`); `-f`/`--force` force-moves an
# existing branch pointer (reflog-recoverable via `<branch>@{1}`, same
# class as `-D`). Both were still ALLOWED at HEAD before this fix.
# ---------------------------------------------------------------------------

@test "git branch -M old new (force-rename onto an existing destination) → blocks (exit 2) [remaining-destructive-ops: branch -M]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch -M old new")"
  assert_failure 2
  assert_output --partial "branch"
}

@test "git branch -f main HEAD~3 (force-move an existing branch pointer) → blocks (exit 2) [remaining-destructive-ops: branch -f]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch -f main HEAD~3")"
  assert_failure 2
  assert_output --partial "branch"
}

@test "git branch --force main HEAD~3 (long-flag force-move) → blocks (exit 2) [remaining-destructive-ops: branch -f]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch --force main HEAD~3")"
  assert_failure 2
}

@test "git branch -c -f copyname (force-copy onto an existing branch) → blocks (exit 2) [remaining-destructive-ops: branch -f, same clobber class as -M]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch -c -f copyname")"
  assert_failure 2
}

@test "CAST_BRANCH_OK=1 git branch -M old new (hatch) → allows (exit 0) [remaining-destructive-ops: branch -M]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_BRANCH_OK=1 git branch -M old new")"
  assert_success
}

@test "CAST_BRANCH_OK=1 git branch -f main HEAD~3 (hatch) → allows (exit 0) [remaining-destructive-ops: branch -f]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_BRANCH_OK=1 git branch -f main HEAD~3")"
  assert_success
}

@test "git branch -m renamed (safe lowercase rename, no force, still allowed) → allows (exit 0) [remaining-destructive-ops: branch -M regression fence]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch -m renamed")"
  assert_success
}

@test "git branch -d feature (safe delete, no force, still allowed) → allows (exit 0) [remaining-destructive-ops: branch -f regression fence]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch -d feature")"
  assert_success
}

@test "git branch --set-upstream-to=origin/main (long option containing no -f/-M, still allowed) → allows (exit 0) [remaining-destructive-ops: branch regression fence]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch --set-upstream-to=origin/main")"
  assert_success
}

@test "git branch -D feature (pre-existing -D coverage, unaffected by the -M/-f simplification) → blocks (exit 2) [remaining-destructive-ops: branch regression fence]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git branch -D feature")"
  assert_failure 2
}

# ---------------------------------------------------------------------------
# git update-ref overwrite-existing-ref (2026-08-18, remaining-destructive-
# ops follow-up; hermetic-fixture fix same day). `git update-ref <ref>
# <value>`, when <ref> already exists, moves it (reflog-recoverable, same
# class as `branch -f`) — was still ALLOWED at HEAD. Creating a NEW ref
# stays allowed (unaffected; re-measured, still genuinely harmless). The
# check shells out to `git rev-parse --verify --quiet <ref>` (scoped
# read-only, never a mutating verb) but resolves it against the GUARD
# PROCESS's cwd — so these three tests build a throwaway fixture repo
# (`_mk_update_ref_fixture`, under $BATS_TEST_TMPDIR) with a known ref and
# `cd` into it before invoking $HOOK_SH, instead of depending on THIS
# repo's ambient refs (main, feature/v10-continuity) as an earlier version
# of this block did. That earlier version was non-hermetic: CI checks out
# a detached merge ref with no local `main` branch, so `rev-parse` failed
# there, the guard (correctly, per its fail-open contract) treated the
# call as a create, and the overwrite-blocks test went red in CI while
# green locally — and the create/hatch tests below went green in CI for
# the WRONG reason (vacuously: nothing update-ref-shaped was ever blocked
# there, so an ALLOW assertion proved nothing about the mechanism).
# ---------------------------------------------------------------------------

# Builds a throwaway git repo under $BATS_TEST_TMPDIR with a branch named
# `existing-branch` that provably exists only in the fixture (never in the
# real repo), and no branch named `probe-branch` (provably absent). Prints
# the fixture path; callers `cd` into it before `run`, since the guard's
# `rev-parse --verify --quiet` call has no `-C` in these commands and so
# resolves against the guard process's cwd. Plain `git -C "$d"` calls here
# never go through $HOOK_SH, so no CAST_*_OK hatch is needed to build it.
_mk_update_ref_fixture() {
  local d="$BATS_TEST_TMPDIR/update-ref-fixture"
  mkdir -p "$d"
  git -C "$d" init -q
  git -C "$d" config user.email "t@example.invalid"
  git -C "$d" config user.name "t"
  git -C "$d" commit -q --allow-empty -m "one"
  git -C "$d" commit -q --allow-empty -m "two"
  git -C "$d" branch existing-branch
  echo "$d"
}

@test "git update-ref refs/heads/existing-branch HEAD~1 (existing ref, hermetic fixture) → blocks (exit 2) [remaining-destructive-ops: update-ref overwrite]" {
  local fixture
  fixture="$(_mk_update_ref_fixture)"
  cd "$fixture"
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git update-ref refs/heads/existing-branch HEAD~1")"
  assert_failure 2
  assert_output --partial "update-ref"
}

@test "git update-ref refs/heads/probe-branch HEAD (nonexistent ref in hermetic fixture, create) → allows (exit 0) [remaining-destructive-ops: update-ref create regression fence]" {
  local fixture
  fixture="$(_mk_update_ref_fixture)"
  cd "$fixture"
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git update-ref refs/heads/probe-branch HEAD")"
  assert_success
}

@test "CAST_UPDATE_REF_OK=1 git update-ref refs/heads/existing-branch HEAD~1 (hatch, existing ref in hermetic fixture) → allows (exit 0) [remaining-destructive-ops: update-ref overwrite]" {
  local fixture
  fixture="$(_mk_update_ref_fixture)"
  cd "$fixture"
  run bash "$HOOK_SH" <<< "$(make_bash_payload "CAST_UPDATE_REF_OK=1 git update-ref refs/heads/existing-branch HEAD~1")"
  assert_success
}

@test "git update-ref -d refs/heads/feature (pre-existing -d coverage, unaffected) → blocks (exit 2) [remaining-destructive-ops: update-ref regression fence]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git update-ref -d refs/heads/feature")"
  assert_failure 2
}

@test "git update-ref --stdin (pre-existing --stdin coverage, unaffected) → blocks (exit 2) [remaining-destructive-ops: update-ref regression fence]" {
  run bash "$HOOK_SH" <<< "$(make_bash_payload "git update-ref --stdin")"
  assert_failure 2
}

# ---------------------------------------------------------------------------
# Status-file completion gate: CONTENT-bound trust (S3d, 2026-10-05; supersedes the
# 2026-08-18 `<agent>__` filename-prefix fix). The gate trusts only the content
# fields the SubagentStop hook writes — `session_id` (== the payload's session_id,
# `ptg-sess` here) and `agent_type` (the trusted roster type) — and never the
# filename, so a dash name, a dunder name and an arbitrary name are all equal.
# Exercised end-to-end through pre-tool-guard.sh's real Write-tool path against this
# repo's actual config/policies.json (`src/auth/.*` requires `security`, severity block).
#
# The guard reads ONLY the installed ~/.claude/config/policies.json (security
# M1, 2026-10-04: a cwd-relative config/policies.json is agent-writable, so
# trusting it let a planted file disable every block policy). Each test below
# therefore installs the repo's policies into the temp HOME; none depends on cwd.
# ---------------------------------------------------------------------------

# Install the repo's real policies as the INSTALLED copy under the temp HOME.
install_repo_policies() {
  mkdir -p "$HOME/.claude/config"
  cp "$REPO_DIR/config/policies.json" "$HOME/.claude/config/policies.json"
}

@test "Write to src/auth/*.php with NO completion record → blocks (exit 2) [policy-gate content-bound: control]" {
  install_repo_policies
  run bash "$HOOK_SH" <<< "$(make_write_payload "src/auth/probe1.php")"
  assert_failure
  assert_output --partial "auth-requires-security"
}

@test "Write to src/auth/*.php with a bound security record under a dash name → allows (exit 0) [policy-gate content-bound]" {
  create_status_file "security-1000.json" 0 '{"status":"DONE","session_id":"ptg-sess","agent_type":"security"}'
  install_repo_policies
  run bash "$HOOK_SH" <<< "$(make_write_payload "src/auth/probe2.php")"
  assert_success
}

@test "Write to src/auth/*.php with the same bound record under a dunder name → allows (exit 0; filename is irrelevant) [policy-gate content-bound]" {
  create_status_file "security__fix-x-1000.json" 0 '{"status":"DONE","session_id":"ptg-sess","agent_type":"security"}'
  install_repo_policies
  run bash "$HOOK_SH" <<< "$(make_write_payload "src/auth/probe3.php")"
  assert_success
}

@test "Write to src/auth/*.php with a record whose agent_type is security2 (must NOT satisfy 'security') → blocks (exit 2) [policy-gate content-bound: exact match]" {
  create_status_file "security-1000.json" 0 '{"status":"DONE","session_id":"ptg-sess","agent_type":"security2"}'
  install_repo_policies
  run bash "$HOOK_SH" <<< "$(make_write_payload "src/auth/probe4.php")"
  assert_failure
  assert_output --partial "auth-requires-security"
}

@test "Write to src/auth/*.php with a securityX__fix-y-<ts>.json record that is not bound to security → blocks (exit 2) [policy-gate content-bound: dunder name alone proves nothing]" {
  create_status_file "securityX__fix-y-1000.json" 0 '{"status":"DONE","session_id":"ptg-sess","agent_type":"securityX"}'
  install_repo_policies
  run bash "$HOOK_SH" <<< "$(make_write_payload "src/auth/probe5.php")"
  assert_failure
  assert_output --partial "auth-requires-security"
}

@test "Write to src/auth/*.php with a legacy unbound record {status: DONE} named security-<ts>.json → blocks (exit 2) [policy-gate content-bound: filename no longer trusted]" {
  create_status_file "security-1000.json" 0 '{"status":"DONE"}'
  install_repo_policies
  run bash "$HOOK_SH" <<< "$(make_write_payload "src/auth/probe6.php")"
  assert_failure
  assert_output --partial "auth-requires-security"
}

@test "Write to src/auth/*.php with a bound security record from ANOTHER session → blocks (exit 2) [policy-gate content-bound: session binding]" {
  create_status_file "security-1000.json" 0 '{"status":"DONE","session_id":"some-other-sess","agent_type":"security"}'
  install_repo_policies
  run bash "$HOOK_SH" <<< "$(make_write_payload "src/auth/probe7.php")"
  assert_failure
  assert_output --partial "auth-requires-security"
}

# ---------------------------------------------------------------------------
# Policy-config trust boundary + fail-closed (security M1, 2026-10-04).
# _policy_evaluate() used to prefer a cwd-relative config/policies.json (agent-
# writable) and silently allow on any unreadable/malformed config. It now reads
# only ~/.claude/config/policies.json and FAILS CLOSED when that file is present
# but unusable; CAST_POLICY_OVERRIDE=1 is the audit-logged escape hatch.
# ---------------------------------------------------------------------------

@test "planted cwd config/policies.json (empty policies list) does NOT disable the installed block policy → blocks (exit 2) [policy M1: cwd not trusted]" {
  install_repo_policies
  local planted="$BATS_TEST_TMPDIR/planted"
  mkdir -p "$planted/config"
  printf '{"policies": []}\n' > "$planted/config/policies.json"
  cd "$planted"
  run bash "$HOOK_SH" <<< "$(make_write_payload "src/auth/x.php")"
  assert_failure 2
  assert_output --partial "[CAST-POLICY-BLOCK]"
  assert_output --partial "auth-requires-security"
}

@test "installed policies.json is malformed JSON → fail closed on a path matching NO policy (exit 2) [policy M1]" {
  mkdir -p "$HOME/.claude/config"
  printf '{not json' > "$HOME/.claude/config/policies.json"
  run bash "$HOOK_SH" <<< "$(make_write_payload "docs/readme.md")"
  assert_failure 2
  assert_output --partial "[CAST-POLICY-BLOCK]"
  assert_output --partial "policies.json"
  assert_output --partial "CAST_POLICY_OVERRIDE"
}

@test "malformed installed policies.json + CAST_POLICY_OVERRIDE=1 → allows (exit 0) and audit-logs policies-config-invalid [policy M1]" {
  mkdir -p "$HOME/.claude/config"
  printf '{not json' > "$HOME/.claude/config/policies.json"
  export CAST_POLICY_OVERRIDE=1
  run bash "$HOOK_SH" <<< "$(make_write_payload "docs/readme.md")"
  assert_success
  run grep -c "policies-config-invalid" "$HOME/.claude/logs/audit.jsonl"
  assert_success
  assert_output "1"
}

@test "installed policies.json with a non-list policies value → fail closed (exit 2) [policy M1]" {
  mkdir -p "$HOME/.claude/config"
  printf '{"policies": {"x": 1}}' > "$HOME/.claude/config/policies.json"
  run bash "$HOOK_SH" <<< "$(make_write_payload "docs/readme.md")"
  assert_failure 2
  assert_output --partial "[CAST-POLICY-BLOCK]"
  assert_output --partial "not a list"
}

@test "installed policies.json with a non-object policy entry → fail closed (exit 2) [policy M1]" {
  mkdir -p "$HOME/.claude/config"
  printf '{"policies": ["str"]}' > "$HOME/.claude/config/policies.json"
  run bash "$HOOK_SH" <<< "$(make_write_payload "docs/readme.md")"
  assert_failure 2
  assert_output --partial "[CAST-POLICY-BLOCK]"
  assert_output --partial "not an object"
}

@test "installed policies.json with an invalid path_pattern regex → fail closed (exit 2) [policy M1]" {
  mkdir -p "$HOME/.claude/config"
  printf '{"policies": [{"id": "bad", "path_pattern": "(", "requires_agent": "security", "severity": "block"}]}' \
    > "$HOME/.claude/config/policies.json"
  run bash "$HOOK_SH" <<< "$(make_write_payload "docs/readme.md")"
  assert_failure 2
  assert_output --partial "[CAST-POLICY-BLOCK]"
  assert_output --partial "invalid path_pattern"
}

@test "installed policies.json ABSENT → allows (exit 0) even for src/auth/*.php; cwd config ignored [policy M1: not-installed unchanged]" {
  # No installed copy. A cwd copy with a block policy must NOT be consulted either.
  local planted="$BATS_TEST_TMPDIR/cwdonly"
  mkdir -p "$planted/config"
  cp "$REPO_DIR/config/policies.json" "$planted/config/policies.json"
  cd "$planted"
  if [ -e "$HOME/.claude/config/policies.json" ]; then return 1; fi
  run bash "$HOOK_SH" <<< "$(make_write_payload "src/auth/x.php")"
  assert_success
  refute_output --partial "CAST-POLICY-BLOCK"
}

# ---------------------------------------------------------------------------
# Policy-config loader hardening + path handling (security round 2, 2026-10-05).
# The installed config path is attacker-influenceable (a FIFO hangs open(); a
# symlink to /dev/zero is read without bound; a dangling symlink once read as
# "missing"), policy entries can carry fail-open shapes (non-string
# requires_agent, severity "BLOCK"), very long file_paths make the regexes
# quadratic, and a symlinked directory sidesteps every path_pattern.
# ---------------------------------------------------------------------------

# Run the hook with a hard 10 s wall-clock cap that kills the WHOLE process group,
# so a regression back to a blocking open() fails the test (status 137) instead of
# hanging the suite or leaking an orphaned python blocked on a FIFO.
run_hook_capped() {
  perl -e 'setpgrp(0,0); $SIG{ALRM}=sub{kill "KILL", -$$}; alarm 10; system(@ARGV); exit($? >> 8);' \
    bash "$HOOK_SH" <<< "$1"
}

# Install a one-policy config whose raw JSON is $1 (installed copy, temp HOME).
install_policies_json() {
  mkdir -p "$HOME/.claude/config"
  printf '%s' "$1" > "$HOME/.claude/config/policies.json"
}

@test "installed policies.json is a FIFO → fail closed and FINISHES (exit 2, not a hang) [policy M2]" {
  mkdir -p "$HOME/.claude/config"
  mkfifo "$HOME/.claude/config/policies.json"
  run run_hook_capped "$(make_write_payload "docs/readme.md")"
  assert_failure 2
  assert_output --partial "[CAST-POLICY-BLOCK]"
  assert_output --partial "not a regular file"
}

@test "installed policies.json is a symlink to /dev/zero → fail closed fast, never read unbounded (exit 2) [policy M3]" {
  mkdir -p "$HOME/.claude/config"
  ln -s /dev/zero "$HOME/.claude/config/policies.json"
  run run_hook_capped "$(make_write_payload "docs/readme.md")"
  assert_failure 2
  assert_output --partial "[CAST-POLICY-BLOCK]"
  assert_output --partial "not a regular file"
}

@test "installed policies.json is a 1.5 MiB regular file of valid JSON → fail closed 'too large' (exit 2) [policy M3]" {
  mkdir -p "$HOME/.claude/config"
  python3 -c 'import sys; sys.stdout.write("{\"policies\": [], \"pad\": \"" + "a" * 1572864 + "\"}")' \
    > "$HOME/.claude/config/policies.json"
  run run_hook_capped "$(make_write_payload "docs/readme.md")"
  assert_failure 2
  assert_output --partial "[CAST-POLICY-BLOCK]"
  assert_output --partial "too large"
}

@test "installed policies.json is a DANGLING symlink → fail closed, not 'missing' (exit 2) [policy L-2]" {
  mkdir -p "$HOME/.claude/config"
  ln -s "$HOME/does-not-exist-target" "$HOME/.claude/config/policies.json"
  run run_hook_capped "$(make_write_payload "src/auth/x.php")"
  assert_failure 2
  assert_output --partial "[CAST-POLICY-BLOCK]"
  assert_output --partial "FileNotFoundError"
}

@test "installed policies.json path is a DIRECTORY → fail closed (exit 2) [policy L-2]" {
  mkdir -p "$HOME/.claude/config/policies.json"
  run run_hook_capped "$(make_write_payload "docs/readme.md")"
  assert_failure 2
  assert_output --partial "[CAST-POLICY-BLOCK]"
  assert_output --partial "not a regular file"
}

@test "policy with a non-string requires_agent (list) → fail closed (exit 2), not a TypeError fail-open [policy M-1]" {
  install_policies_json '{"policies": [{"id": "p", "path_pattern": "src/auth/.*", "requires_agent": ["security"], "severity": "block"}]}'
  run run_hook_capped "$(make_write_payload "src/auth/x.php")"
  assert_failure 2
  assert_output --partial "[CAST-POLICY-BLOCK]"
  assert_output --partial "requires_agent"
}

@test "policy with severity BLOCK (wrong case) → fail closed (exit 2), not a silent downgrade to allow [policy L-3]" {
  install_policies_json '{"policies": [{"id": "p", "path_pattern": "src/auth/.*", "requires_agent": "security", "severity": "BLOCK"}]}'
  run run_hook_capped "$(make_write_payload "src/auth/x.php")"
  assert_failure 2
  assert_output --partial "[CAST-POLICY-BLOCK]"
  assert_output --partial "severity"
}

@test "policy with NO severity → fail closed (exit 2), not a silent default to warn [policy L-3]" {
  install_policies_json '{"policies": [{"id": "p", "path_pattern": "src/auth/.*", "requires_agent": "security"}]}'
  run run_hook_capped "$(make_write_payload "src/auth/x.php")"
  assert_failure 2
  assert_output --partial "[CAST-POLICY-BLOCK]"
  assert_output --partial "severity"
}

@test "installed policies.json nested 200000 levels deep → fail closed (exit 2), RecursionError does not escape [policy L-1]" {
  mkdir -p "$HOME/.claude/config"
  python3 -c 'import sys; n = 200000; sys.stdout.write("[" * n + "]" * n)' > "$HOME/.claude/config/policies.json"
  run run_hook_capped "$(make_write_payload "docs/readme.md")"
  assert_failure 2
  assert_output --partial "[CAST-POLICY-BLOCK]"
  assert_output --partial "RecursionError"
}

@test "5000-char path to a non-policy file with valid policies → blocked 'too long' (exit 2) [policy M-5]" {
  install_repo_policies
  local longpath="docs/$(head -c 5000 /dev/zero | tr '\0' 'a')"
  run run_hook_capped "$(make_write_payload "$longpath")"
  assert_failure 2
  assert_output --partial "[CAST-POLICY-BLOCK]"
  assert_output --partial "too long"
}

@test "5000-char path with CAST_POLICY_OVERRIDE=1 → allows (exit 0) and audit-logs policy-path-too-long [policy M-5]" {
  install_repo_policies
  local longpath="docs/$(head -c 5000 /dev/zero | tr '\0' 'a')"
  export CAST_POLICY_OVERRIDE=1
  run run_hook_capped "$(make_write_payload "$longpath")"
  assert_success
  run grep -c "policy-path-too-long" "$HOME/.claude/logs/audit.jsonl"
  assert_success
  assert_output "1"
}

@test "Write through a symlinked dir (authlink -> src/auth) is blocked by the src/auth policy (exit 2) [policy HIGH-1: realpath arm]" {
  install_repo_policies
  local repo="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$repo/src/auth"
  ln -s src/auth "$repo/authlink"
  run run_hook_capped "$(make_write_payload "$repo/authlink/x.php")"
  assert_failure 2
  assert_output --partial "[CAST-POLICY-BLOCK]"
  assert_output --partial "auth-requires-security"
}

@test "Write through a symlink to a NON-policy dir (doclink -> docs) still allows (exit 0) [policy HIGH-1: control]" {
  install_repo_policies
  local repo="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$repo/docs"
  ln -s docs "$repo/doclink"
  run run_hook_capped "$(make_write_payload "$repo/doclink/x.md")"
  assert_success
  refute_output --partial "CAST-POLICY-BLOCK"
}

@test "normal block message truncates a 300-char path to 256 chars (exit 2) [policy: consistent truncation]" {
  install_repo_policies
  local a300; a300="$(head -c 300 /dev/zero | tr '\0' 'a')"
  run run_hook_capped "$(make_write_payload "src/auth/${a300}.php")"
  assert_failure 2
  assert_output --partial "auth-requires-security"
  refute_output --partial "${a300}.php"
}

# ---------------------------------------------------------------------------
# SEC-1: multiline git-guard bypass regression tests (2026-08-24)
#
# _git_evaluate() in scripts/cast-git-guard.py (~line 1542) only scans the
# FIRST LINE of the command before splitting into `;`/`&&`/`||`/`|` segments:
#     first_line = command.split('\n', 1)[0]
#     for seg in re.split(r';|&&|\|\||\|', first_line):
# Everything on line 2+ is invisible to every BLOCK pattern. Segment
# splitting itself is correct (measured); the defect is newline-only.
# Measured (2026-08-24): a benign or non-git line 1 followed by an unguarded
# op on line 2 is ALLOWED (rc=0), where the same op joined with `;`/`&&` on
# ONE line is BLOCKED (rc=2). A `git \` line-continuation before the
# guarded op is ALSO allowed by the same mechanism.
#
# make_bash_payload() (above) interpolates $cmd into single-quoted Python
# SOURCE: a newline-bearing command breaks the Python literal with a
# SyntaxError, and its `|| echo` fallback then emits a raw newline inside a
# JSON string, which is invalid JSON. The guard fail-opens on malformed
# stdin, so a test built on make_bash_payload would measure the JSON
# parser, not the guard, and would read "allowed" forever regardless of the
# fix. make_bash_payload_multiline() below passes the command via argv
# instead, so json.dumps() escapes embedded newlines as `\n` and the
# payload stays valid JSON. Verified (2026-08-24) via the same herestring
# (`<<<`) mechanism the tests below use to feed the guard — NOT via `echo`,
# which in this shell reinterprets a literal `\n` back into a raw newline
# and corrupts the JSON before it ever reaches the guard.
#
# Tests 1-8 are the bypass: they must BLOCK after the fix but ALLOW (RED)
# against today's unmodified guard. Tests 9-12 were originally
# MUST-STAY-ALLOWED fences for the fix dispatch: they passed TODAY too, but
# for the WRONG reason (nothing past line 1 was scanned at all, so a
# comment/heredoc body was never reached — not because it was correctly
# recognized as safe). They became meaningful evidence once the fix landed
# and 1-8 flipped to blocking while 9-11 stayed allowed.
#   2026-08-24 heredoc-suppression REMOVAL follow-up: test 12 (heredoc body
# mentioning a guarded op) is NO LONGER a MUST-STAY-ALLOWED fence — heredoc
# bodies are now scanned like any other line, so it correctly flips to
# BLOCK. See the block comment above that test for why.
#   2026-08-24 comment-suppression REMOVAL follow-up (D2, same day, owner
# decision): test 11 (comment line mentioning a guarded op) is ALSO no
# longer a MUST-STAY-ALLOWED fence, for the same reason — comment lines are
# no longer dropped from the scan at all (see _scannable_segments()'s
# docstring: both possible join/drop orderings were shown, this session, to
# produce a fail-open bypass in opposite directions, so comment suppression
# was deleted rather than reordered a third time). It now correctly flips
# to BLOCK; a new sibling fence (comment mentioning a NON-guarded op)
# replaces it as the over-correction check for this class. Only tests 9-10
# (no git at all; a per-line hatch) remain genuine MUST-STAY-ALLOWED fences
# from the original set.
# ---------------------------------------------------------------------------

# Helper: create a Bash tool input JSON for a (possibly multi-line) command,
# passed via argv so embedded newlines are JSON-escaped by json.dumps(),
# never interpolated into Python source. See SEC-1 block comment above for
# why make_bash_payload() cannot be reused for this.
make_bash_payload_multiline() {
  python3 -c '
import json, sys
print(json.dumps({
  "tool_name": "Bash",
  "tool_input": {
    "command": sys.argv[1],
    "description": "test command"
  }
}))
' "$1"
}

@test "SEC-1 multiline bypass: git status --short NEWLINE git stash → blocks (exit 2) [today: RED, allowed]" {
  local cmd
  cmd=$'git status --short\ngit stash'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

@test "SEC-1 multiline bypass: echo hi NEWLINE git reset --hard → blocks (exit 2) [today: RED, allowed]" {
  local cmd
  cmd=$'echo hi\ngit reset --hard'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

@test "SEC-1 multiline bypass: git branch tmp NEWLINE git branch -D feature/x → blocks (exit 2) [today: RED, allowed]" {
  local cmd
  cmd=$'git branch tmp\ngit branch -D feature/x'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

@test "SEC-1 multiline bypass: echo hi NEWLINE git clean -fdx → blocks (exit 2) [today: RED, allowed]" {
  local cmd
  cmd=$'echo hi\ngit clean -fdx'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

@test "SEC-1 multiline bypass: echo hi NEWLINE git push → blocks (exit 2) [today: RED, allowed]" {
  local cmd
  cmd=$'echo hi\ngit push'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

@test "SEC-1 multiline bypass: echo hi NEWLINE git commit -m x → blocks (exit 2) [today: RED, allowed]" {
  local cmd
  cmd=$'echo hi\ngit commit -m x'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

@test "SEC-1 multiline bypass: line-continuation git \\\\ NEWLINE reset --hard → blocks (exit 2) [today: RED, allowed]" {
  local cmd
  cmd=$'git \\\nreset --hard'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

@test "SEC-1 multiline bypass: guarded op on line 3, not just line 2 → blocks (exit 2) [today: RED, allowed; not an off-by-one]" {
  local cmd
  cmd=$'echo hi\necho bye\ngit reset --hard'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

@test "SEC-1 multiline bypass MUST-STAY-ALLOWED: echo a NEWLINE echo b, no git at all → allows (exit 0)" {
  local cmd
  cmd=$'echo a\necho b'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_success
}

@test "SEC-1 multiline bypass MUST-STAY-ALLOWED: git status NEWLINE CAST_STASH_OK=1 git stash, per-line hatch → allows (exit 0)" {
  local cmd
  cmd=$'git status\nCAST_STASH_OK=1 git stash'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_success
}

@test "SEC-1 D2: echo hi NEWLINE comment line mentioning git reset --hard → now blocks (exit 2) [CONTRACT CHANGE, not a regression: comment suppression was removed entirely (2026-08-24, same day) after BOTH possible join/drop orderings were shown to produce a fail-open bypass in opposite directions — see the D2 block comment below and _scannable_segments()'s docstring. A comment mentioning a guarded git command is now scanned like any other text and needs its own CAST_*_OK=1 hatch]" {
  local cmd
  cmd=$'echo hi\n# git reset --hard is blocked here'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
  assert_output --partial "reset"
}

@test "SEC-1 D2 MUST-STAY-ALLOWED: echo hi NEWLINE comment mentioning a NON-guarded git command → allows (exit 0) [over-correction fence: 'git status' is not a guarded op, so scanning comment text unconditionally must not false-block it]" {
  local cmd
  cmd=$'echo hi\n# git status is fine'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_success
}

@test "SEC-1 heredoc-suppression REMOVED: heredoc body mentioning a guarded op → now blocks (exit 2) [CONTRACT CHANGE, not a regression: heredoc-body suppression was deleted entirely (2026-08-24, same day) after its quote-parity parser produced a second CRITICAL bypass — see the block comment below. A heredoc body is now scanned like any other line; prose mentioning a guarded git command inside one needs its own CAST_*_OK=1 hatch]" {
  local cmd
  cmd=$'cat > d.md <<\'EOF\'\nRun git reset --hard to nuke it\nEOF'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

# ---------------------------------------------------------------------------
# SEC-1 follow-up: heredoc-detection fail-open bypass, C1/C2/C3 (2026-08-24)
#
# The multiline widening above (_scannable_segments()) is correct, but its
# heredoc-body drop was itself fail-OPEN: `_HEREDOC_START` was a bare `<<`
# regex with no quote/operator awareness. On a match it skipped forward to a
# line equal to the delimiter; when none existed it ran to EOF, dropping
# EVERY remaining line from the scan.
#
# C1 (CRITICAL, unbounded bypass): three ordinary, non-adversarial
# constructs mis-triggered a "heredoc start" and none of them ever produces
# a real terminator line, so the guard swallowed everything after them to
# EOF: a herestring (`<<<WORD`, an everyday idiom, e.g. `jq . <<< "$json"`),
# a `<<` inside a quoted string (`echo "<<WORD"`), and a `<<` after an
# unquoted trailing `#` comment. Originally fixed via a quote/comment-aware
# heredoc-start detector (rejects `<<<`) plus a fail-closed fallback: when
# no terminator is found, scanning resumes normally instead of swallowing
# to EOF, so blast radius was capped at "possible false BLOCK", never
# "silent bypass of everything downstream."
#
# C2 (MEDIUM, confirmed bypass): continuation joining used
# `buf.endswith('\\')` with no counting — an EVEN trailing-backslash count
# (not a real bash continuation) was joined anyway. Fixed by counting
# trailing backslashes; only an ODD count joins. This fix SURVIVES the
# heredoc-suppression removal below — it has nothing to do with heredocs.
#
# C3 (MEDIUM, false positive): the heredoc delimiter group was `\w+`-only,
# so a valid quoted delimiter containing punctuation (`<<'MY-EOF'`) was
# never recognized as a heredoc, and its inert body got scanned as commands.
# Originally fixed by widening the quoted-delimiter charset to allow
# punctuation.
#
# 2026-08-24 heredoc-suppression REMOVAL (later the same day, design
# decision, not a bug fix): the C1 fix above — a hand-rolled quote-parity
# scanner — turned out to have a SECOND CRITICAL bypass of its own: it does
# not understand backslash-escaped quotes, so a line like
# `echo "text \" <<EOF"` desyncs its tracked quote state and it misdetects
# a real destructive command on a following line as heredoc body, silently
# dropping it from the scan while bash executes it for real (verified
# against real bash with a `git` PATH-shim). Two CRITICAL bypasses from the
# SAME parser is the parser proving itself untractable, not a pair of
# unlucky bugs, so it is DELETED rather than patched a third time — heredoc
# bodies are now scanned exactly like any other line, with no special-casing
# at all. Effect on the tests below: the C1 tests (herestring / quoted `<<`
# / trailing-comment `<<`) still BLOCK, but now for a TRIVIAL reason —
# nothing detects heredocs at all anymore, so there is no fake "heredoc
# start" left for them to exploit — not because the quote/comment-aware
# parser correctly rejected them (it no longer exists). The C3 test (quoted
# delimiter with punctuation) below FLIPS from ALLOW to BLOCK: its body is
# no longer suppressed, so it is scanned and correctly blocks on the
# `git reset --hard` string it contains — rewritten below to assert the
# new contract.
# ---------------------------------------------------------------------------

@test "SEC-1 C1: herestring <<<NEVERMATCH is not a heredoc start, next line still scanned → blocks (exit 2) [today: RED, allowed]" {
  local cmd
  cmd=$'git status <<<NEVERMATCH\ngit reset --hard'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

@test "SEC-1 C1: <<NEVERMATCH inside a quoted string is not a heredoc start, next line still scanned → blocks (exit 2) [today: RED, allowed]" {
  local cmd
  cmd=$'echo "<<NEVERMATCH"\ngit reset --hard'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

@test "SEC-1 C1: <<NEVERMATCH after an unquoted trailing # comment is not a heredoc start, next line still scanned → blocks (exit 2) [today: RED, allowed]" {
  local cmd
  cmd=$'echo hello # <<NEVERMATCH\ngit reset --hard'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

@test "SEC-1 C1: unterminated herestring bypass has UNBOUNDED blast radius (3 chained ops, not just 1) → blocks (exit 2) [today: RED, allowed]" {
  local cmd
  cmd=$'git status <<<NEVERMATCH\ngit reset --hard\ngit push --force\ngit commit -m x'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

@test "SEC-1 C2: EVEN trailing-backslash count (2) is not a real continuation, git stash on next line still scanned → blocks (exit 2) [today: RED, allowed]" {
  local cmd
  cmd='echo foo\\'$'\n''git stash'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

@test "SEC-1 C2: EVEN trailing-backslash count (2) is not a real continuation, git reset --hard on next line still scanned → blocks (exit 2) [today: RED, allowed]" {
  local cmd
  cmd='echo foo\\'$'\n''git reset --hard'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

@test "SEC-1 C2 MUST-STAY-ALLOWED: ODD trailing-backslash count (3) is a real continuation, still joins → allows (exit 0) [does not flip red→green like its siblings above: the joined line already loses git's word-boundary and was ALLOW pre-fix too for that separate, pre-existing, out-of-scope reason — kept as a regression fence for the odd-count-still-joins path itself, per explicit test-matrix requirement; see backend-writer completion report]" {
  local cmd
  cmd='echo foo\\\'$'\n''git stash'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_success
}

@test "SEC-1 C3 heredoc-suppression REMOVED: quoted heredoc delimiter with punctuation (<<'MY-EOF') is no longer special-cased, body IS scanned → now blocks (exit 2) [CONTRACT CHANGE, not a regression: see the block comment above]" {
  local cmd
  cmd=$'cat <<\'MY-EOF\'\nmentions git reset --hard\nMY-EOF'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

# ---------------------------------------------------------------------------
# SEC-1 escaped-quote regression tests (2026-08-24, heredoc-suppression
# removal pass): these prove the class of bug that motivated deleting the
# heredoc-start parser entirely is actually gone, not just the two examples
# used to find it. Each payload is REAL, self-contained bash that never
# opens a heredoc at all (the `<<EOF`-looking text sits INSIDE a quoted
# argument, escaped past by a backslash-escaped quote) — bash runs the
# `git`/EOF lines as ordinary, unconditional commands. The OLD quote-parity
# scanner did not understand backslash-escaped quotes, so it desynced its
# tracked quote state, misread the embedded `<<EOF` as a real heredoc start,
# and swallowed the real destructive command(s) that follow as fake
# "heredoc body" — confirmed ALLOWED (rc=0) against the pre-removal guard
# via a `git` PATH-shim. With the parser deleted, every line is scanned
# like any other and these now correctly BLOCK.
# ---------------------------------------------------------------------------

@test "SEC-1 escaped-quote regression: double-quoted \\\" before <<EOF hides git stash on the next line → blocks (exit 2) [was ALLOWED pre-removal: the old quote-parity scanner desynced on the escaped quote and swallowed 'git stash' as fake heredoc body]" {
  local cmd
  cmd=$'echo "text \\" <<EOF"\ngit stash\nEOF'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

@test "SEC-1 escaped-quote regression: same bypass hides an UNBOUNDED chain (stash, reset --hard, push --force) → blocks (exit 2) [was ALLOWED pre-removal: all three destructive ops were swallowed as fake heredoc body, not just the one adjacent to the fake delimiter]" {
  local cmd
  cmd=$'echo "t \\" <<EOF"\ngit stash\ngit reset --hard\ngit push --force\nEOF'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

@test "SEC-1 escaped-quote regression: ANSI-C single-quoted \\' before <<EOF hides git reset --hard on the next line → blocks (exit 2) [was ALLOWED pre-removal: same desync, sibling quote style]" {
  local cmd
  cmd=$'echo $\'foo\\\' <<EOF more text\'\ngit reset --hard\nEOF'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
}

# ---------------------------------------------------------------------------
# SEC-1 D1: comment + line-continuation step-ordering bypass (2026-08-24)
#
# _scannable_segments() used to JOIN backslash line-continuations BEFORE
# dropping comment lines. In real bash a `#` comment runs to the newline
# UNCONDITIONALLY — a trailing backslash on a comment line does NOT
# continue the comment — but the old step order joined it anyway, so the
# comment line absorbed the FOLLOWING line's text, and the merged line was
# then dropped whole as "a comment". Verified against real bash with a
# `git` PATH-shim: the guarded command genuinely ran while the old guard
# returned rc=0 (allow).
#
# Blast radius was bounded to the ONE line immediately after the
# backslash-comment — a guarded op two lines later was unaffected and
# still blocked on its own. That is why the 4th test below asserts on the
# BLOCK MESSAGE, not just the exit code: mutation-tested against the
# pre-fix step order (reconstructed verbatim from the Edit that landed this
# fix), `git reset --hard` on line 3 already exits 2 under the OLD, buggy
# code — exit code alone does NOT discriminate for that case. The old
# code's message names `reset` (never `stash`), because `git stash` on
# line 2 was silently swallowed into the dropped comment and never
# independently evaluated; only after the fix does `_git_evaluate` see
# `git stash` as its own segment and return the STASH message first.
#
# Fix: comment lines are now classified and dropped from the RAW lines
# FIRST, before continuation-joining ever runs, so a comment can neither
# absorb a following line nor be absorbed into a preceding one.
#
#   2026-08-24 SUPERSEDED BY D2 (same day, later, owner decision): the
# "drop comment lines FIRST" fix above was itself replaced — not by
# reordering again, but by deleting comment classification entirely, after
# a security review found drop-then-join has its own fail-open bypass in
# the OPPOSITE direction (`echo foo\` / `#bar; git reset --hard` — see the
# D2 section below). The four tests below still pass against the current
# code: for these specific payloads, joining every line unconditionally
# (D2) produces the same BLOCK+message outcome drop-then-join (D1) did,
# just via a different path (the comment text now joins into the segment
# that trips the block, instead of being discarded before a lone
# surviving `git ...` line trips it) — so they remain valid regression
# coverage for "a backslash-continued comment must not swallow a real
# command," even though the mechanism that satisfies them changed.
# ---------------------------------------------------------------------------

@test "SEC-1 D1: comment ending in backslash does not continue onto git stash on the next line → blocks (exit 2) [mutation-tested RED on pre-fix step order: old code silently ALLOWED (rc=0) because git stash joined into the dropped comment line]" {
  local cmd
  cmd=$'# note about something \\\ngit stash'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
  assert_output --partial "stash"
}

@test "SEC-1 D1: comment ending in backslash does not continue onto git reset --hard on the next line → blocks (exit 2) [mutation-tested RED on pre-fix step order: old code silently ALLOWED (rc=0)]" {
  local cmd
  cmd=$'# see docs \\\ngit reset --hard'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
  assert_output --partial "reset"
}

@test "SEC-1 D1: INDENTED comment ending in backslash does not continue onto git clean -fdx on the next line → blocks (exit 2) [mutation-tested RED on pre-fix step order: leading whitespace before # still classifies as a comment via lstrip(), old code silently ALLOWED (rc=0)]" {
  local cmd
  cmd=$'   # note \\\ngit clean -fdx'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
  assert_output --partial "clean"
}

@test "SEC-1 D1: bypass is not limited to swallowing only the first following line — git stash is independently evaluated, not just the unaffected git reset --hard two lines later → blocks with the STASH message [mutation-tested RED on pre-fix step order via MESSAGE CONTENT ONLY: exit code does not discriminate here, since old code already exits 2 via the unrelated line-3 'git reset --hard'; old code's message names reset, never stash, because git stash was silently swallowed — only the fix surfaces the stash message]" {
  local cmd
  cmd=$'# x \\\ngit stash\ngit reset --hard'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
  assert_output --partial "stash"
}

# ---------------------------------------------------------------------------
# SEC-1 D2: comment suppression REMOVED entirely (2026-08-24, same day,
# owner decision)
#
# The D1 fix above (classify-and-drop comment lines BEFORE joining) closed
# the join-then-drop bypass, but a security review found D1 has its own
# fail-open bypass in the OPPOSITE direction: dropping a line as "a
# comment" using its ORIGINAL (pre-join) text can throw away a REAL command
# that only becomes real once you account for a PRECEDING line's
# continuation. `echo foo\` followed by `#bar; git reset --hard`: real bash
# joins the backslash-continued first line with the second BEFORE that
# line's `#` is ever evaluated, fusing `foo` and `#bar` into one word
# (`foo#bar`) where `#` is no longer a comment-start at all — bash prints
# `foo#bar` and then genuinely runs `git reset --hard` after the `;`. D1
# classifies the second line as a comment in isolation and drops it before
# joining ever runs, discarding that real, executable `git reset --hard`
# from the scan entirely. Verified against real bash with a `git`
# PATH-shim: prints `foo#bar`, then the reset genuinely runs, while the D1
# guard returned rc=0 (allow).
#
# Root cause: bash decides comment-hood WORD-WISE, during lexing,
# interleaved with continuation removal. Neither ordering (join-then-drop
# nor drop-then-join) can reproduce that with a line-based approximation —
# each is wrong in the opposite direction from the other (see the payload
# table in the block comment above `_scannable_segments()` in
# scripts/cast-git-guard.py). So comment suppression is deleted rather than
# reordered a third time: every line, comment or not, is joined
# (odd-trailing-backslash-count only) and then split on `;`/`&&`/`||`/`|`,
# exactly like any other line. A comment mentioning a guarded git command
# now correctly BLOCKS and needs its own CAST_*_OK=1 hatch — see the SEC-1
# D2 test above (comment-only line mentioning a guarded op).
# ---------------------------------------------------------------------------

@test "SEC-1 D2: echo foo backslash-continued into a comment prefix that resumes with a guarded op (echo foo\\ NEWLINE #bar; git reset --hard) → blocks (exit 2) [CRITICAL bypass found by security review: real bash fuses foo+#bar into one word (# is not a comment-start mid-word), then genuinely runs git reset --hard after the ';'; the D1 guard classified line 2 as a comment in isolation and dropped it, silently discarding the reset — mutation-tested RED against the D1 (drop-first) code: rc=0]" {
  local cmd
  cmd=$'echo foo\\\n#bar; git reset --hard'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
  assert_output --partial "reset"
}

@test "SEC-1 D2: same bypass shape with git stash instead of reset (echo foo\\ NEWLINE #bar; git stash) → blocks (exit 2) [sibling of the CRITICAL above, different guarded op — mutation-tested RED against the D1 (drop-first) code: rc=0]" {
  local cmd
  cmd=$'echo foo\\\n#bar; git stash'
  run bash "$HOOK_SH" <<< "$(make_bash_payload_multiline "$cmd")"
  assert_failure 2
  assert_output --partial "stash"
}
