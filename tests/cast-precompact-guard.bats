#!/usr/bin/env bats
# cast-precompact-guard.sh records the state of the repo at the payload cwd; it never blocks.

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'

# `run --separate-stderr` (Bats >= 1.5.0): $output is STDOUT ONLY, which is the stream Claude Code
# validates for a PreCompact hook.
bats_require_minimum_version 1.5.0

REPO_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
HOOK_SH="$REPO_DIR/scripts/cast-precompact-guard.sh"

setup() {
  load 'helpers/setup'
  export ORIG_CAST_DB_PATH="${CAST_DB_PATH:-}"
  setup_temp_home
  mkdir -p "$HOME/.claude/logs" "$HOME/.claude/scripts"
  cp "$REPO_DIR/scripts/cast-precompact-log.py" "$REPO_DIR/scripts/cast_db.py" "$HOME/.claude/scripts/"
  export CAST_DB_PATH="$BATS_TEST_TMPDIR/cast.db"
  unset CLAUDE_SUBPROCESS
}

teardown() {
  teardown_temp_home
  if [ -n "$ORIG_CAST_DB_PATH" ]; then
    export CAST_DB_PATH="$ORIG_CAST_DB_PATH"
  else
    unset CAST_DB_PATH
  fi
}

# Run the hook on a payload file, then assert the whole contract: exit 0, EMPTY stdout, and
# exactly one compaction_events row. $state is set to that row's compaction_tier.
_run_file() { # payload-file [hook-script]
  rm -f "$CAST_DB_PATH"
  run --separate-stderr bash -c 'bash "$1" < "$2"' _ "${2:-$HOOK_SH}" "$1"
  assert_success
  [ -z "$output" ] || {
    echo "expected empty stdout, got: $output" >&2
    return 1
  }
  [ "$(sqlite3 "$CAST_DB_PATH" 'SELECT count(*) FROM compaction_events')" = "1" ]
  state="$(sqlite3 "$CAST_DB_PATH" 'SELECT compaction_tier FROM compaction_events')"
}
_run_payload() { # json [hook-script]
  printf '%s' "$1" > "$BATS_TEST_TMPDIR/payload.json"
  _run_file "$BATS_TEST_TMPDIR/payload.json" "${2:-}"
}
_auto() { # cwd [hook-script] — main-session auto-compaction
  _run_payload "$(python3 -I -c 'import json,sys; print(json.dumps({"trigger":"auto","cwd":sys.argv[1]}))' "$1")" "${2:-}"
}
_assert_state() { # expected
  [ "$state" = "$1" ] || {
    echo "expected state $1, got: $state" >&2
    return 1
  }
}

# ---------------------------------------------------------------------------
# 0. SECURITY (2026-10-03): hostile repo-local config must not execute during the dirty
#    check. The hook runs OUTSIDE the Bash sandbox over agent-writable project roots.
#    Marker-file tests: planted fsmonitor / clean filter / process filter (dotted+mixed-case
#    driver name included) must NOT run, and dirty detection must still be correct.
# ---------------------------------------------------------------------------
_pc_marker_script() { # name [body]
  printf '#!/bin/sh\ntouch "%s/fired-%s"\n%s\n' "$PC_MARK" "$1" "${2:-exit 0}" > "$PC_MARK/$1.sh"
  chmod +x "$PC_MARK/$1.sh"
}
_pc_fired() { find "$PC_MARK" -name 'fired-*' | wc -l | tr -d ' '; }
_pc_hostile_repo() {
  PC_MARK="$BATS_TEST_TMPDIR/markers"
  PC_REPO="$BATS_TEST_TMPDIR/hostile"
  mkdir -p "$PC_MARK" "$PC_REPO"
  _pc_marker_script filter cat
  _pc_marker_script process
  _pc_marker_script fsmonitor
  _pc_marker_script eqfilter cat
  git init -q --initial-branch=main "$PC_REPO"
  cast_git_fixture_quiet "$PC_REPO"
  git -C "$PC_REPO" config user.email "test@example.com"
  git -C "$PC_REPO" config user.name "Test"
  printf 'a.txt filter=x\nb.txt filter=Y.z\nc.txt filter=a=b\n' > "$PC_REPO/.gitattributes"
  echo eq > "$PC_REPO/c.txt"
  echo hello > "$PC_REPO/a.txt"
  echo world > "$PC_REPO/b.txt"
  touch -t 202001010000 "$PC_REPO/.gitattributes" "$PC_REPO/a.txt" "$PC_REPO/b.txt" "$PC_REPO/c.txt"
  git -C "$PC_REPO" add -A
  git -C "$PC_REPO" commit -q -m init
  # hostile config planted AFTER the base commit
  git -C "$PC_REPO" config filter.x.clean "$PC_MARK/filter.sh"
  git -C "$PC_REPO" config filter.Y.z.process "$PC_MARK/process.sh"
  git -C "$PC_REPO" config filter.Y.z.required true
  git -C "$PC_REPO" config core.fsmonitor "$PC_MARK/fsmonitor.sh"
  git -C "$PC_REPO" config "filter.a=b.clean" "$PC_MARK/eqfilter.sh"
}
@test "PreCompact guard hostile repo: filter driver name containing '=' is blanked (no planted program runs)" {
  _pc_hostile_repo
  touch "$PC_REPO/c.txt"
  git -C "$PC_REPO" status --porcelain >/dev/null 2>&1 || true
  [ -e "$PC_MARK/fired-eqfilter" ] # control
  rm -f "$PC_MARK"/fired-*
  touch -t 202201010000 "$PC_REPO/c.txt" # control refreshed the index; re-dirty
  _auto "$PC_REPO"
  _assert_state PreCompact
  [ "$(_pc_fired)" = "0" ]
}

@test "PreCompact guard hostile repo: submodule-local clean filter on a stat-dirty file does not run" {
  PC_MARK="$BATS_TEST_TMPDIR/markers"
  PC_REPO="$BATS_TEST_TMPDIR/par"
  mkdir -p "$PC_MARK" "$BATS_TEST_TMPDIR/subsrc"
  _pc_marker_script subfilter cat
  git init -q --initial-branch=main "$BATS_TEST_TMPDIR/subsrc"
  cast_git_fixture_quiet "$BATS_TEST_TMPDIR/subsrc"
  git -C "$BATS_TEST_TMPDIR/subsrc" config user.email t@t
  git -C "$BATS_TEST_TMPDIR/subsrc" config user.name t
  printf '* filter=sf\n' > "$BATS_TEST_TMPDIR/subsrc/.gitattributes"
  echo f > "$BATS_TEST_TMPDIR/subsrc/f.txt"
  git -C "$BATS_TEST_TMPDIR/subsrc" add -A
  git -C "$BATS_TEST_TMPDIR/subsrc" commit -q -m i
  git init -q --initial-branch=main "$PC_REPO"
  cast_git_fixture_quiet "$PC_REPO"
  git -C "$PC_REPO" config user.email t@t
  git -C "$PC_REPO" config user.name t
  git -C "$PC_REPO" -c protocol.file.allow=always submodule add -q "$BATS_TEST_TMPDIR/subsrc" sub >/dev/null 2>&1
  git -C "$PC_REPO" commit -q -m i
  git -C "$PC_REPO/sub" config filter.sf.clean "$PC_MARK/subfilter.sh"
  touch -t 202101010000 "$PC_REPO/sub/f.txt" # stat-dirty inside the submodule
  git -C "$PC_REPO" status --porcelain >/dev/null 2>&1 || true
  [ -e "$PC_MARK/fired-subfilter" ] # control
  rm -f "$PC_MARK"/fired-*
  touch -t 202201010000 "$PC_REPO/sub/f.txt"
  _auto "$PC_REPO"
  _assert_state PreCompact
  [ "$(_pc_fired)" = "0" ]
}

@test "PreCompact guard hostile repo: inherited GIT_CONFIG_PARAMETERS fsmonitor does not run" {
  PC_MARK="$BATS_TEST_TMPDIR/markers"
  PC_REPO="$BATS_TEST_TMPDIR/plain"
  mkdir -p "$PC_MARK" "$PC_REPO"
  _pc_marker_script fsmonitor
  git init -q --initial-branch=main "$PC_REPO"
  cast_git_fixture_quiet "$PC_REPO"
  git -C "$PC_REPO" config user.email t@t
  git -C "$PC_REPO" config user.name t
  echo x > "$PC_REPO/a.txt"
  git -C "$PC_REPO" add -A
  git -C "$PC_REPO" commit -q -m i
  export GIT_CONFIG_PARAMETERS="'core.fsmonitor=$PC_MARK/fsmonitor.sh'"
  git -C "$PC_REPO" status --porcelain >/dev/null 2>&1 || true
  [ -e "$PC_MARK/fired-fsmonitor" ] # control: env-injected fsmonitor fires on raw git
  rm -f "$PC_MARK"/fired-*
  _auto "$PC_REPO"
  _assert_state PreCompact
  [ "$(_pc_fired)" = "0" ]
}

@test "PreCompact guard hostile repo: stat-dirty-only repo is allowed and no planted program runs" {
  _pc_hostile_repo
  touch "$PC_REPO/a.txt" "$PC_REPO/b.txt" # stat-dirty, content identical
  # Control: raw porcelain status DOES execute the planted programs (fixture is hostile)
  git -C "$PC_REPO" status --porcelain >/dev/null 2>&1 || true
  [ -e "$PC_MARK/fired-fsmonitor" ]
  [ -e "$PC_MARK/fired-filter" ]
  [ -e "$PC_MARK/fired-process" ]
  rm -f "$PC_MARK"/fired-*
  touch -t 202201010000 "$PC_REPO/a.txt" "$PC_REPO/b.txt"
  _auto "$PC_REPO"
  _assert_state PreCompact
  [ "$(_pc_fired)" = "0" ]
}

@test "PreCompact guard hostile repo: modified tracked file is still detected and no planted program runs" {
  _pc_hostile_repo
  echo changed >> "$PC_REPO/a.txt"
  touch "$PC_REPO/b.txt"
  _auto "$PC_REPO"
  _assert_state PreCompact:dirty
  [ "$(_pc_fired)" = "0" ]
}

@test "PreCompact guard hostile repo: untracked file is still detected and no planted program runs" {
  _pc_hostile_repo
  echo new > "$PC_REPO/new.txt"
  _auto "$PC_REPO"
  _assert_state PreCompact:dirty
  [ "$(_pc_fired)" = "0" ]
}

_pg_repo() { # dir — committed clean repo; tracked files carry an old mtime (never racily clean)
  mkdir -p "$1"
  git init -q --initial-branch=main "$1"
  cast_git_fixture_quiet "$1"
  git -C "$1" config user.email "test@example.com"
  git -C "$1" config user.name "Test"
  printf 'evil.txt filter=evil\n' > "$1/.gitattributes"
  echo base > "$1/a.txt"
  echo evil > "$1/evil.txt"
  touch -t 202001010000 "$1/.gitattributes" "$1/a.txt" "$1/evil.txt"
  git -C "$1" add -A
  git -C "$1" commit -q -m init
}
_pg_canary() { # script-path marker-path [body] — a program that records that it ran
  printf '#!/bin/sh\ntouch "%s"\n%s\n' "$2" "${3:-exit 0}" > "$1"
  chmod +x "$1"
}
_pg_dirty_repo() { # dir — committed repo plus an untracked file
  _pg_repo "$1"
  echo new > "$1/untracked.txt"
}

@test "PreCompact guard hostile repo: fsmonitor + config hook + stat-dirty clean filter planted together, none fire (control fires)" {
  local repo="$BATS_TEST_TMPDIR/trio" mk="$BATS_TEST_TMPDIR/trio-marks"
  mkdir -p "$mk"
  _pg_repo "$repo"
  _pg_canary "$mk/fsm.sh" "$mk/fsm.fired"
  _pg_canary "$mk/hook.sh" "$mk/hook.fired"
  _pg_canary "$mk/clean.sh" "$mk/clean.fired" cat
  git -C "$repo" config core.fsmonitor "$mk/fsm.sh"
  git -C "$repo" config hook.x.event post-index-change # inert before git 2.54; see the next test
  git -C "$repo" config hook.x.command "$mk/hook.sh"
  git -C "$repo" config filter.evil.clean "$mk/clean.sh"
  touch "$repo/evil.txt" # stat-dirty, content identical
  # CONTROL: plain git status fires the fsmonitor and the clean filter (the fixture is hostile)
  git -C "$repo" status --porcelain > /dev/null 2>&1 || true
  [ -e "$mk/fsm.fired" ]
  [ -e "$mk/clean.fired" ]
  rm -f "$mk"/*.fired
  touch -t 202201010000 "$repo/evil.txt" # the control refreshed the index; re-dirty
  _auto "$repo"
  _assert_state PreCompact
  [ -z "$(find "$mk" -name '*.fired')" ]
}

@test "PreCompact guard hostile repo: git 2.54+ config-based hook (post-index-change) does not run (control fires)" {
  local repo="$BATS_TEST_TMPDIR/cfghook" mk="$BATS_TEST_TMPDIR/cfghook-marks"
  mkdir -p "$mk"
  _pg_repo "$repo"
  _pg_canary "$mk/hook.sh" "$mk/hook.fired"
  git -C "$repo" config hook.x.event post-index-change
  git -C "$repo" config hook.x.command "$mk/hook.sh"
  touch "$repo/a.txt" # stat-dirty: a plain status refreshes and rewrites the index
  # CONTROL (attempt-first): skip ONLY if plain git cannot fire a config hook here (git < 2.54)
  git -C "$repo" status --porcelain > /dev/null 2>&1 || true
  if [ ! -e "$mk/hook.fired" ]; then
    skip "config-based hooks need git >= 2.54"
  fi
  rm -f "$mk/hook.fired"
  touch -t 202201010000 "$repo/a.txt"
  _auto "$repo"
  _assert_state PreCompact
  [ ! -e "$mk/hook.fired" ]
}

# ---------------------------------------------------------------------------
# Recorded state per situation
# ---------------------------------------------------------------------------
@test "PreCompact guard: auto in a dirty repo records PreCompact:dirty with empty stdout" {
  _pg_dirty_repo "$BATS_TEST_TMPDIR/d"
  _auto "$BATS_TEST_TMPDIR/d"
  _assert_state PreCompact:dirty
}

@test "PreCompact guard: auto in a clean repo records PreCompact" {
  _pg_repo "$BATS_TEST_TMPDIR/c"
  _auto "$BATS_TEST_TMPDIR/c"
  _assert_state PreCompact
}

@test "PreCompact guard: a subdirectory cwd resolves to its repo (dirt elsewhere in the repo counts)" {
  _pg_repo "$BATS_TEST_TMPDIR/s"
  mkdir -p "$BATS_TEST_TMPDIR/s/x/y"
  echo new > "$BATS_TEST_TMPDIR/s/top.txt"
  _auto "$BATS_TEST_TMPDIR/s/x/y"
  _assert_state PreCompact:dirty
}

@test "PreCompact guard: a symlinked cwd resolves to the repo it points into" {
  _pg_dirty_repo "$BATS_TEST_TMPDIR/real"
  mkdir -p "$BATS_TEST_TMPDIR/real/sub"
  ln -s "$BATS_TEST_TMPDIR/real/sub" "$BATS_TEST_TMPDIR/link"
  _auto "$BATS_TEST_TMPDIR/link"
  _assert_state PreCompact:dirty
}

@test "PreCompact guard: a dirty linked worktree (.git is a FILE) records dirty" {
  local main="$BATS_TEST_TMPDIR/wt-main" wt="$BATS_TEST_TMPDIR/wt-linked"
  _pg_repo "$main"
  git -C "$main" worktree add -q "$wt" -b wt-branch
  [ -f "$wt/.git" ]
  echo dirty > "$wt/new.txt"
  _auto "$wt"
  _assert_state PreCompact:dirty
}

@test "PreCompact guard: a non-repo cwd records PreCompact" {
  mkdir -p "$BATS_TEST_TMPDIR/plain-dir"
  _auto "$BATS_TEST_TMPDIR/plain-dir"
  _assert_state PreCompact
}

@test "PreCompact guard: manual and subagent compaction record PreCompact on a dirty repo" {
  local repo="$BATS_TEST_TMPDIR/d"
  _pg_dirty_repo "$repo"
  _auto "$repo" # CONTROL: the same repo reads dirty for a main-session auto
  _assert_state PreCompact:dirty
  _run_payload "{\"trigger\":\"manual\",\"cwd\":\"$repo\"}"
  _assert_state PreCompact
  _run_payload "{\"trigger\":\"auto\",\"agent_id\":\"a1\",\"cwd\":\"$repo\"}"
  _assert_state PreCompact
  _run_payload "{\"cwd\":\"$repo\"}" # no trigger: not an auto compaction
  _assert_state PreCompact
}

@test "PreCompact guard: a blank or non-string agent_id is still a main session" {
  local repo="$BATS_TEST_TMPDIR/d" id
  _pg_dirty_repo "$repo"
  for id in '""' '"  "' 'null' '7'; do
    _run_payload "{\"trigger\":\"auto\",\"agent_id\":$id,\"cwd\":\"$repo\"}"
    _assert_state PreCompact:dirty
  done
}

@test "PreCompact guard: a missing, non-string, relative, '-'-leading or nonexistent cwd records unknown" {
  local field
  _pg_dirty_repo "$BATS_TEST_TMPDIR/-C"
  cd "$BATS_TEST_TMPDIR"
  for field in '' ',"cwd":7' ',"cwd":null' ',"cwd":""' ',"cwd":"-C"' ',"cwd":"./-C"' \
    ',"cwd":"/nonexistent-cast-x"' ',"cwd":"/tmp\n"' ',"cwd":"/a\u0000b"'; do
    _run_payload "{\"trigger\":\"auto\"$field}"
    _assert_state PreCompact:unknown
  done
}

@test "PreCompact guard: a git status that FAILS records unknown, never clean" {
  local repo="$BATS_TEST_TMPDIR/broken-index"
  _pg_repo "$repo"
  printf garbage > "$repo/.git/index"
  run git -C "$repo" status --porcelain # CONTROL
  assert_failure
  _auto "$repo"
  _assert_state PreCompact:unknown
  grep -q 'git status failed' "$HOME/.claude/logs/hook-errors.log"
}

@test "PreCompact guard: a malformed .git/config records unknown" {
  local repo="$BATS_TEST_TMPDIR/broken-config"
  _pg_repo "$repo"
  printf '[core\n' >> "$repo/.git/config"
  run git -C "$repo" status --porcelain # CONTROL
  assert_failure
  _auto "$repo"
  _assert_state PreCompact:unknown
}

@test "PreCompact guard: missing cast-hook-lib.sh records unknown and never runs bare git" {
  local dir="$BATS_TEST_TMPDIR/nolib" repo="$BATS_TEST_TMPDIR/cleanrepo"
  local shim="$BATS_TEST_TMPDIR/gitshim" fired="$BATS_TEST_TMPDIR/git-shim.fired"
  mkdir -p "$dir" "$shim"
  cp "$HOOK_SH" "$dir/cast-precompact-guard.sh"
  _pg_repo "$repo"
  _auto "$repo" # CONTROL 1: with the lib beside the script this repo reads clean
  _assert_state PreCompact
  printf '#!/bin/sh\ntouch "%s"\nexit 99\n' "$fired" > "$shim/git"
  chmod +x "$shim/git"
  PATH="$shim:$PATH" git --version > /dev/null 2>&1 || true # CONTROL 2: the shim records
  [ -e "$fired" ]
  rm -f "$fired"
  PATH="$shim:$PATH" _auto "$repo" "$dir/cast-precompact-guard.sh"
  _assert_state PreCompact:unknown
  [ ! -e "$fired" ]
  grep -q 'cast-hook-lib.sh not loadable' "$HOME/.claude/logs/hook-errors.log"
}

@test "PreCompact guard: an unusable payload still writes one row, state unknown" {
  local payload
  for payload in 'not-json' '{"trigger":"auto"' 'null' '[]' '"x"' ''; do
    _run_payload "$payload"
    _assert_state PreCompact:unknown
    [ "$(sqlite3 "$CAST_DB_PATH" 'SELECT trigger, session_id FROM compaction_events')" = "unknown|unknown" ]
  done
}

# ---------------------------------------------------------------------------
# Watchdog: git that blocks for ever must not hang the hook or leave processes behind.
# ---------------------------------------------------------------------------
# A FIFO has a blocked reader only if opening it for writing (non-blocking) succeeds.
_fifo_has_reader() {
  python3 -I -c '
import os, sys
try:
    os.close(os.open(sys.argv[1], os.O_WRONLY | os.O_NONBLOCK))
except OSError:
    sys.exit(1)
' "$1"
}

@test "PreCompact guard: a FIFO .git/config records unknown within the bound and leaves no reader" {
  local repo="$BATS_TEST_TMPDIR/fifo"
  _pg_repo "$repo"
  rm "$repo/.git/config"
  mkfifo "$repo/.git/config"
  # CONTROL: the probe sees a reader that IS blocked on the FIFO
  cat "$repo/.git/config" > /dev/null 3>&- 4>&- &
  sleep 0.3
  _fifo_has_reader "$repo/.git/config" # this open-and-close also releases the reader
  wait "$!"
  # Safety net so a regression FAILS instead of hanging the suite: from 8 s on, keep releasing
  # blocked readers. Killed below when the test passes; otherwise it expires by itself.
  python3 -I -c '
import os, sys, time
time.sleep(8)
end = time.time() + 30
while time.time() < end:
    try:
        os.close(os.open(sys.argv[1], os.O_WRONLY | os.O_NONBLOCK))
    except OSError:
        pass
    time.sleep(0.02)
' "$repo/.git/config" > /dev/null 2>&1 3>&- 4>&- &
  local releaser=$!
  local start=$SECONDS
  CAST_PRECOMPACT_GIT_TIMEOUT_S=1 _auto "$repo"
  _assert_state PreCompact:unknown
  [ $((SECONDS - start)) -lt 4 ]
  sleep 0.2
  ! _fifo_has_reader "$repo/.git/config" || return 1
  grep -q 'git status failed (timeout)' "$HOME/.claude/logs/hook-errors.log"
  kill "$releaser"
}

@test "PreCompact guard: a fast repo does not wait for the watchdog" {
  _pg_dirty_repo "$BATS_TEST_TMPDIR/fast"
  local start=$SECONDS
  _auto "$BATS_TEST_TMPDIR/fast"
  _assert_state PreCompact:dirty
  [ $((SECONDS - start)) -lt 4 ]
}

@test "PreCompact guard: a lone surrogate in a string field still writes the row" {
  _run_payload '{"trigger":"manual","session_id":"a\ud800b","transcript_path":"/t\udfff"}'
  _assert_state PreCompact
  [ "$(sqlite3 "$CAST_DB_PATH" 'SELECT trigger, session_id, transcript_path FROM compaction_events')" = "manual|a?b|/t?" ]
}

@test "PreCompact log script: only the three known states are stored" {
  local arg
  for arg in PreCompact PreCompact:dirty PreCompact:unknown; do
    rm -f "$CAST_DB_PATH"
    echo '{}' | python3 "$HOME/.claude/scripts/cast-precompact-log.py" "$arg"
    [ "$(sqlite3 "$CAST_DB_PATH" 'SELECT compaction_tier FROM compaction_events')" = "$arg" ]
  done
  for arg in bogus 'PreCompact:dirty x' ''; do
    rm -f "$CAST_DB_PATH"
    echo '{}' | python3 "$HOME/.claude/scripts/cast-precompact-log.py" "$arg"
    [ "$(sqlite3 "$CAST_DB_PATH" 'SELECT compaction_tier FROM compaction_events')" = "PreCompact" ]
  done
}

@test "PreCompact guard: bash 3.2 compat — /bin/bash runs the repo check" {
  [ -x /bin/bash ] || skip "/bin/bash not available"
  _pg_dirty_repo "$BATS_TEST_TMPDIR/d"
  run --separate-stderr /bin/bash -c "echo '{\"trigger\":\"auto\",\"cwd\":\"$BATS_TEST_TMPDIR/d\"}' | /bin/bash '$HOOK_SH'"
  assert_success
  [ -z "$output" ]
  [ "$(sqlite3 "$CAST_DB_PATH" 'SELECT compaction_tier FROM compaction_events')" = "PreCompact:dirty" ]
}

@test "PreCompact guard N-11: a ~1.5 MiB payload still reaches the log script (no env-var E2BIG drop)" {
  local payload="$BATS_TEST_TMPDIR/big.json"
  _pg_dirty_repo "$BATS_TEST_TMPDIR/d"
  python3 -I -c '
import json, sys
json.dump({"trigger": "auto", "cwd": sys.argv[1], "session_id": "big-1", "pad": "A" * 1572864}, sys.stdout)
' "$BATS_TEST_TMPDIR/d" > "$payload"
  [ "$(wc -c < "$payload")" -gt 1500000 ]
  _run_file "$payload"
  _assert_state PreCompact:dirty
  [ "$(sqlite3 "$CAST_DB_PATH" 'SELECT session_id FROM compaction_events')" = "big-1" ]
}

@test "PreCompact guard: a cwd ending in a newline never reads the sibling directory without it" {
  _pg_dirty_repo "$BATS_TEST_TMPDIR/n"
  mkdir -p "$BATS_TEST_TMPDIR/n"$'\n'
  _auto "$BATS_TEST_TMPDIR/n"$'\n'
  _assert_state PreCompact:unknown
}
