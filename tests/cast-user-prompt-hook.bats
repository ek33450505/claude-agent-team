#!/usr/bin/env bats

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'

REPO_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
HOOK_SH="$REPO_DIR/scripts/cast-user-prompt-hook.sh"

make_payload() {
  local session_id="${1:-test-session-001}"
  local prompt="${2:-Hello, what can you do?}"
  python3 -c "
import json, sys
print(json.dumps({
    'hook_event_name': 'UserPromptSubmit',
    'session_id': sys.argv[1],
    'prompt':     sys.argv[2],
}))
" "$session_id" "$prompt"
}

setup() {
  load 'helpers/setup'
  setup_temp_home
  mkdir -p "$HOME/.claude/cast"
  unset CLAUDE_SUBPROCESS
  # Create a real cast.db with the routing_events schema for DB tests
  python3 -c "
import sqlite3, os
db = os.path.join(os.environ['HOME'], '.claude', 'cast.db')
con = sqlite3.connect(db)
con.execute('''CREATE TABLE IF NOT EXISTS routing_events (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  session_id TEXT, timestamp TEXT, prompt_preview TEXT,
  action TEXT, matched_route TEXT, match_type TEXT,
  pattern TEXT, confidence TEXT, project TEXT,
  event_type TEXT, data TEXT
)''')
con.commit(); con.close()
"
}

teardown() {
  teardown_temp_home
}

# ---------------------------------------------------------------------------
# 1. Happy path: valid JSON → exits 0
# ---------------------------------------------------------------------------

@test "valid UserPromptSubmit payload → exits 0" {
  run bash "$HOOK_SH" <<< "$(make_payload)"
  assert_success
}

# ---------------------------------------------------------------------------
# 2. Happy path: log entry created with correct fields
# ---------------------------------------------------------------------------

@test "valid payload → routing_events data has correct fields, no user-prompts.jsonl" {
  bash "$HOOK_SH" <<< "$(make_payload "sess-prompt-1" "Tell me about CAST")"
  python3 -c "
import sqlite3, os, json
db = os.path.join(os.environ['HOME'], '.claude', 'cast.db')
con = sqlite3.connect(db)
row = con.execute('SELECT data FROM routing_events WHERE session_id=?', ('sess-prompt-1',)).fetchone()
con.close()
assert row is not None, 'no routing_events row'
d = json.loads(row[0])
assert d.get('prompt_preview') == 'Tell me about CAST', f'preview={d.get("prompt_preview")}'
assert d.get('prompt_length')  == len('Tell me about CAST'), f'length={d.get("prompt_length")}'

print('ok')
"
  [ ! -e "$HOME/.claude/cast/user-prompts.jsonl" ]
}

# ---------------------------------------------------------------------------
# 3. Long prompt → prompt_preview capped at 120 chars
# ---------------------------------------------------------------------------

@test "prompt longer than 120 chars → prompt_preview capped at exactly 120" {
  local long_prompt
  long_prompt=$(python3 -c "print('A' * 200)")
  bash "$HOOK_SH" <<< "$(make_payload "sess-long" "$long_prompt")"
  python3 -c "
import sqlite3, os, json
db = os.path.join(os.environ['HOME'], '.claude', 'cast.db')
con = sqlite3.connect(db)
row = con.execute('SELECT data FROM routing_events WHERE session_id=?', ('sess-long',)).fetchone()
con.close()
assert row is not None, 'no routing_events row'
d = json.loads(row[0])
assert len(d.get('prompt_preview', '')) == 120, f'expected 120, got {len(d.get("prompt_preview", ""))}'
assert d.get('prompt_length') == 200, f'expected length 200, got {d.get("prompt_length")}'

print('ok')
"
}

# ---------------------------------------------------------------------------
# 5. Prompt exactly 120 chars → not truncated
# ---------------------------------------------------------------------------

@test "prompt exactly 120 chars → prompt_preview is full prompt" {
  local exact_prompt
  exact_prompt=$(python3 -c "print('B' * 120)")
  bash "$HOOK_SH" <<< "$(make_payload "sess-exact" "$exact_prompt")"
  python3 -c "
import sqlite3, os, json
db = os.path.join(os.environ['HOME'], '.claude', 'cast.db')
con = sqlite3.connect(db)
row = con.execute('SELECT data FROM routing_events WHERE session_id=?', ('sess-exact',)).fetchone()
con.close()
assert row is not None, 'no routing_events row'
d = json.loads(row[0])
assert len(d.get('prompt_preview', '')) == 120, f'got {len(d.get("prompt_preview", ""))}'

print('ok')
"
}

# ---------------------------------------------------------------------------
# 6. Invalid JSON → exits 0 (never crash or block session)
# ---------------------------------------------------------------------------

@test "invalid JSON input → exits 0 gracefully" {
  run bash "$HOOK_SH" <<< "{ broken json ]["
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
# 8. Multiple calls → one DB row each
# ---------------------------------------------------------------------------

@test "two prompts → two routing_events rows, no user-prompts.jsonl" {
  bash "$HOOK_SH" <<< "$(make_payload "sess-a" "first prompt")"
  bash "$HOOK_SH" <<< "$(make_payload "sess-b" "second prompt")"
  run sqlite3 "$HOME/.claude/cast.db" "SELECT count(*) FROM routing_events WHERE session_id IN ('sess-a','sess-b')"
  assert_output "2"
  [ ! -e "$HOME/.claude/cast/user-prompts.jsonl" ]
}

# ---------------------------------------------------------------------------
# 9. Special chars in prompt → handled safely
# ---------------------------------------------------------------------------

@test "prompt with quotes and special chars → exits 0 and writes DB row" {
  local special_prompt="It's a \"test\" with \$pecial ch@rs & more"
  run bash "$HOOK_SH" <<< "$(make_payload "sess-special" "$special_prompt")"
  assert_success
  run sqlite3 "$HOME/.claude/cast.db" "SELECT count(*) FROM routing_events WHERE session_id='sess-special'"
  assert_output "1"
}

# ---------------------------------------------------------------------------
# 10. DB regression: routing_events row has prompt_preview, action, project
#     (regression for bug where only event_type was written — all other
#      columns were NULL)
# ---------------------------------------------------------------------------

@test "DB write: routing_events row includes prompt_preview, action, and project" {
  bash "$HOOK_SH" <<< "$(make_payload "sess-db-1" "Check the routing columns")"
  python3 -c "
import sqlite3, os
db = os.path.join(os.environ['HOME'], '.claude', 'cast.db')
con = sqlite3.connect(db)
row = con.execute(
    'SELECT event_type, prompt_preview, action, project FROM routing_events WHERE session_id=?',
    ('sess-db-1',)
).fetchone()
con.close()
assert row is not None, 'no row written to routing_events'
event_type, prompt_preview, action, project = row
assert event_type    == 'user_prompt_submit', f'event_type={event_type}'
assert prompt_preview is not None and len(prompt_preview) > 0, f'prompt_preview is NULL or empty'
assert prompt_preview == 'Check the routing columns', f'prompt_preview={prompt_preview}'
assert action         == 'user_prompt_submit', f'action={action}'
assert project        is not None and len(project) > 0, f'project is NULL or empty'
print('ok')
"
}

# ---------------------------------------------------------------------------
# 11. DB regression: prompt_preview is capped at 80 chars in the DB row
# ---------------------------------------------------------------------------

@test "DB write: prompt_preview in routing_events is capped at 80 chars" {
  local long_prompt
  long_prompt=$(python3 -c "print('X' * 200)")
  bash "$HOOK_SH" <<< "$(make_payload "sess-db-2" "$long_prompt")"
  python3 -c "
import sqlite3, os
db = os.path.join(os.environ['HOME'], '.claude', 'cast.db')
con = sqlite3.connect(db)
row = con.execute(
    'SELECT prompt_preview FROM routing_events WHERE session_id=?',
    ('sess-db-2',)
).fetchone()
con.close()
assert row is not None, 'no row written'
preview_len = len(row[0] or '')
assert preview_len == 80, f'expected 80, got {preview_len}'
print('ok')
"
}

# ---------------------------------------------------------------------------
# No recall: a prompt matching a stored memory adds nothing to the session
# ---------------------------------------------------------------------------

@test "ordinary prompt with a matching seeded memory → empty stdout, rc 0, one routing_events row" {
  # Seed through python3: the sqlite3 CLI on the macOS CI runner has no FTS5.
  python3 - "$HOME/.claude/cast.db" <<'PY'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.executescript("""
CREATE TABLE agent_memories (id INTEGER PRIMARY KEY, agent TEXT, type TEXT, name TEXT, content TEXT,
  description TEXT, confidence REAL, last_validated_at TEXT);
CREATE VIRTUAL TABLE record_fts USING fts5(kind, ref_id, title, body, mtype);
INSERT INTO agent_memories VALUES (1,'shared','reference','zebrafish-memory','zebrafish deploy notes','d',0.9,'2026-01-01');
INSERT INTO record_fts VALUES ('memory','1','zebrafish-memory','zebrafish deploy notes','reference');
WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<60)
INSERT INTO record_fts SELECT 'memory', 1000+i, 'noise-'||i, 'unrelated filler text', 'reference' FROM n;
""")
con.close()
PY
  local input="$BATS_TEST_TMPDIR/input.json"
  make_payload 'sess-norecall' 'please explain the zebrafish deploy notes' > "$input"

  run bash -c 'bash "$1" < "$2" 2>/dev/null' _ "$HOOK_SH" "$input"
  assert_success
  assert_output ""
  run sqlite3 "$HOME/.claude/cast.db" "SELECT count(*) FROM routing_events WHERE session_id='sess-norecall'"
  assert_output "1"
}

# ---------------------------------------------------------------------------
# P-6: redaction runs IN-PROCESS (no python subprocess spawns)
# ---------------------------------------------------------------------------

@test "in-process redaction: secret in prompt is redacted in routing_events (no jsonl sink)" {
  local key
  key="AKIA""IOSFODNN7EXAMPLE"   # built at runtime; never a literal secret in source
  bash "$HOOK_SH" <<< "$(make_payload "sess-redact-live" "my aws key is $key please keep it safe")"
  [ ! -e "$HOME/.claude/cast/user-prompts.jsonl" ]
  run sqlite3 "$HOME/.claude/cast.db" "SELECT prompt_preview || data FROM routing_events WHERE session_id='sess-redact-live'"
  assert_success
  refute_output --partial "$key"
  # redaction really ran (the row exists and the preview is non-empty)
  [ -n "$output" ]
}

@test "in-process redaction fail-closed: redact module missing → no DB row" {
  local d
  d="$(mktemp -d)"
  cp "$HOOK_SH" "$d/hook.sh"   # sibling cast-redact.py deliberately absent
  run bash "$d/hook.sh" <<< "$(make_payload "sess-nored" "some long enough prompt text here")"
  assert_success
  run sqlite3 "$HOME/.claude/cast.db" "SELECT count(*) FROM routing_events WHERE session_id='sess-nored'"
  assert_output "0"
  rm -rf "$d"
}

@test "in-process redaction fail-closed: redact module raises → no DB row" {
  local d
  d="$(mktemp -d)"
  cp "$HOOK_SH" "$d/hook.sh"
  printf 'raise RuntimeError("boom")\n' > "$d/cast-redact.py"
  run bash "$d/hook.sh" <<< "$(make_payload "sess-raise" "some long enough prompt text here")"
  assert_success
  run sqlite3 "$HOME/.claude/cast.db" "SELECT count(*) FROM routing_events WHERE session_id='sess-raise'"
  assert_output "0"
  rm -rf "$d"
}

@test "in-process redaction fail-closed: redact module exits nonzero → no write" {
  local d
  d="$(mktemp -d)"
  cp "$HOOK_SH" "$d/hook.sh"
  printf 'import sys\nprint("{\\"redacted_text\\": \\"x\\"}")\nsys.exit(3)\n' > "$d/cast-redact.py"
  run bash "$d/hook.sh" <<< "$(make_payload "sess-rc3" "some long enough prompt text here")"
  assert_success
  run sqlite3 "$HOME/.claude/cast.db" "SELECT count(*) FROM routing_events WHERE session_id='sess-rc3'"
  assert_output "0"
  rm -rf "$d"
}

@test "in-process redaction: hook spawns no python subprocesses" {
  # Structural: the subprocess spawns are gone from the hook.
  run grep -nE "subprocess\.|import subprocess|os\.system\(|os\.popen\(|Popen\(|check_output\(" "$HOOK_SH"
  assert_failure
}

@test "_run_inproc restores sys.path, os.environ, argv and evicts same-dir modules" {
  local d helper
  d="$(mktemp -d)"
  printf 'import sys, os\nsys.path.insert(0, "/probe-path")\nsys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))\nos.environ["PROBE_ENV"]="1"\nimport probe_mod\nprint("[]")\n' > "$d/stub.py"
  printf 'X = 1\n' > "$d/probe_mod.py"
  # Extract the helper block from the hook's python heredoc.
  python3 - "$HOOK_SH" "$d/helper.py" <<'PYX'
import sys
s = open(sys.argv[1]).read()
a = s.index("import runpy as _runpy")
b = s.index("return rc, out.getvalue()") + len("return rc, out.getvalue()")
open(sys.argv[2], "w").write("import os\n" + s[a:b] + "\n")
PYX
  run python3 - "$d" <<'PYX'
import sys, os
d = sys.argv[1]
exec(open(d + "/helper.py").read())
path0, env0, argv0 = sys.path[:], dict(os.environ), sys.argv[:]
rc, out = _run_inproc(d + "/stub.py", ["--x"], "", 5)
assert rc == 0 and out.strip() == "[]", (rc, out)
assert sys.path == path0, "sys.path leaked"
assert dict(os.environ) == env0, "env leaked"
assert sys.argv == argv0, "argv leaked"
assert "probe_mod" not in sys.modules, "module leaked"
print("ok")
PYX
  assert_success
  assert_output "ok"
  rm -rf "$d"
}

# ---------------------------------------------------------------------------
# CAST_DB_PATH override: the row lands in the override DB, the default DB is untouched
# ---------------------------------------------------------------------------

@test "CAST_DB_PATH override → routing_events row lands in override DB, default DB untouched" {
  local alt="$HOME/alt/override.db"
  mkdir -p "$(dirname "$alt")"
  sqlite3 "$alt" "CREATE TABLE routing_events (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT, timestamp TEXT, prompt_preview TEXT, action TEXT, matched_route TEXT, match_type TEXT, pattern TEXT, confidence TEXT, project TEXT, event_type TEXT, data TEXT);"
  # Remove the default DB that setup() created so "not created" is observable
  rm -f "$HOME/.claude/cast.db"
  CAST_DB_PATH="$alt" run bash "$HOOK_SH" <<< "$(make_payload override-sess 'Override db path prompt')"
  assert_success
  run sqlite3 "$alt" "SELECT COUNT(*) FROM routing_events WHERE session_id='override-sess' AND event_type='user_prompt_submit'"
  assert_output "1"
  [ ! -e "$HOME/.claude/cast.db" ]
}

@test "refused CAST_DB_PATH → exit 0, nothing written anywhere, refusal logged (class only, no path)" {
  # a db inside a ~/.claude subdirectory is refused by cast_db.validate_db_path
  local bad="$HOME/.claude/sub/x.db"
  rm -f "$HOME/.claude/cast.db"
  CAST_DB_PATH="$bad" run bash "$HOOK_SH" <<< "$(make_payload refused-sess 'Refused db path prompt')"
  assert_success
  [ ! -e "$bad" ]
  [ ! -e "$HOME/.claude/cast.db" ]
  run grep -F "CAST_DB_PATH refused — routing_events row skipped (ValueError)" "$HOME/.claude/logs/hook-errors.log"
  assert_success
  run grep -F "$bad" "$HOME/.claude/logs/hook-errors.log"
  assert_failure
}

# ---------------------------------------------------------------------------
# CAST_DB_URL (retired in v10.4.0): cast_db._get_db_path refuses it, so the hook skips the row
# ---------------------------------------------------------------------------

_mk_routing_db() {
  mkdir -p "$(dirname "$1")"
  sqlite3 "$1" "CREATE TABLE routing_events (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT, timestamp TEXT, prompt_preview TEXT, action TEXT, matched_route TEXT, match_type TEXT, pattern TEXT, confidence TEXT, project TEXT, event_type TEXT, data TEXT);"
}

@test "CAST_DB_URL only (retired) → refused, no row in URL DB or default DB, refusal logged" {
  local url_db="$HOME/alt/url.db"
  _mk_routing_db "$url_db"
  rm -f "$HOME/.claude/cast.db"
  run env -u CAST_DB_PATH CAST_DB_URL="sqlite:///$url_db" bash "$HOOK_SH" <<< "$(make_payload url-sess 'Url db prompt here')"
  assert_success
  run sqlite3 "$url_db" "SELECT COUNT(*) FROM routing_events"
  assert_output "0"
  [ ! -e "$HOME/.claude/cast.db" ]
  run grep -F "CAST_DB_URL refused — routing_events row skipped (ValueError)" "$HOME/.claude/logs/hook-errors.log"
  assert_success
}

@test "CAST_DB_URL and CAST_DB_PATH both set (retired URL) → refused, URL DB and PATH DB both get 0 rows" {
  local url_db="$HOME/alt/url.db" path_db="$HOME/alt/path.db"
  _mk_routing_db "$url_db"
  _mk_routing_db "$path_db"
  rm -f "$HOME/.claude/cast.db"
  CAST_DB_PATH="$path_db" CAST_DB_URL="sqlite:///$url_db" run bash "$HOOK_SH" <<< "$(make_payload both-sess 'Both set prompt here')"
  assert_success
  run sqlite3 "$url_db" "SELECT COUNT(*) FROM routing_events"
  assert_output "0"
  run sqlite3 "$path_db" "SELECT COUNT(*) FROM routing_events"
  assert_output "0"
  [ ! -e "$HOME/.claude/cast.db" ]
  run grep -F "CAST_DB_URL refused — routing_events row skipped (ValueError)" "$HOME/.claude/logs/hook-errors.log"
  assert_success
}

@test "refused CAST_DB_URL → exit 0, nothing written, refusal names CAST_DB_URL (class only, no path)" {
  local bad="$HOME/.claude/sub/x.db"
  rm -f "$HOME/.claude/cast.db"
  run env -u CAST_DB_PATH CAST_DB_URL="sqlite:///$bad" bash "$HOOK_SH" <<< "$(make_payload refusedurl-sess 'Refused url prompt here')"
  assert_success
  [ ! -e "$bad" ]
  [ ! -e "$HOME/.claude/cast.db" ]
  run grep -F "CAST_DB_URL refused — routing_events row skipped (ValueError)" "$HOME/.claude/logs/hook-errors.log"
  assert_success
  run grep -F "$bad" "$HOME/.claude/logs/hook-errors.log"
  assert_failure
}

@test "empty CAST_DB_PATH (present, CAST_DB_URL unset) → refused, default DB gets no row, refusal logged" {
  run env -u CAST_DB_URL CAST_DB_PATH="" bash "$HOOK_SH" <<< "$(make_payload emptypath-sess 'Empty path prompt here')"
  assert_success
  run sqlite3 "$HOME/.claude/cast.db" "SELECT COUNT(*) FROM routing_events WHERE session_id='emptypath-sess'"
  assert_output "0"
  run grep -F "CAST_DB_PATH refused — routing_events row skipped (ValueError)" "$HOME/.claude/logs/hook-errors.log"
  assert_success
}

@test "refused CAST_DB_URL with valid CAST_DB_PATH → no fallback, PATH DB gets 0 rows" {
  local path_db="$HOME/alt/path.db" bad="$HOME/.claude/sub/x.db"
  _mk_routing_db "$path_db"
  run env CAST_DB_PATH="$path_db" CAST_DB_URL="sqlite:///$bad" bash "$HOOK_SH" <<< "$(make_payload nofallback-sess 'No fallback prompt here')"
  assert_success
  run sqlite3 "$path_db" "SELECT COUNT(*) FROM routing_events"
  assert_output "0"
  [ ! -e "$bad" ]
}

@test "oversized (1.5 MiB) prompt payload still records a routing_events row (fd 3, not env)" {
  local tmpdir
  tmpdir="$(mktemp -d)"
  python3 -c "
import json
print(json.dumps({'hook_event_name': 'UserPromptSubmit', 'session_id': 'sess-huge', 'prompt': 'x' * (1536 * 1024)}))
" > "$tmpdir/input.json"

  run bash -c 'bash "$1" < "$2"' _ "$HOOK_SH" "$tmpdir/input.json"
  assert_success
  run sqlite3 "$HOME/.claude/cast.db" "SELECT count(*) FROM routing_events WHERE session_id='sess-huge'"
  assert_output "1"
  rm -rf "$tmpdir"
}
