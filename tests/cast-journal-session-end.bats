#!/usr/bin/env bats
# Tests for scripts/cast-journal-session-end.sh (Stop hook — journal-vault reminder)
# Black-box subprocess tests: no source-script modifications. Covers the
# CLAUDE_SUBPROCESS guard, the today's-note short-circuit, the cancel-flag/
# session-marker state machine, the hour>=18 re-prompt threshold, and the Stop
# payload on stdin (stop_hook_active, session_id).
# `date` is PATH-shimmed (not the source script) so the hour-dependent branch
# is deterministic instead of depending on wall-clock time.
# The cancel/wrap/session flags live under $TMP, pinned to BATS_TEST_TMPDIR, which bats removes.

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'

REPO_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
SCRIPT="$REPO_DIR/scripts/cast-journal-session-end.sh"

setup() {
	load 'helpers/setup'
	setup_temp_home # sets HOME to a temp dir; exports ORIG_HOME

	# Flag files must not land in the real /tmp. The script resolves its flag
	# directory from TMP, so pin it to this test's private dir.
	export TMP="$BATS_TEST_TMPDIR"

	mkdir -p "$HOME/bin"
	cat >"$HOME/bin/date" <<'DATEEOF'
#!/bin/bash
# Stub date: deterministic values for the flags cast-journal-session-end.sh
# calls; delegates everything else to the real system date.
case "$1" in
  +%Y-%m-%d)
    echo "${TEST_STUB_TODAY:-2026-08-04}"
    ;;
  +%Y-%m)
    echo "${TEST_STUB_MONTH:-2026-08}"
    ;;
  +%H)
    echo "${TEST_STUB_HOUR:-12}"
    ;;
  -v-1d)
    if [ "$2" = "+%Y-%m-%d" ]; then
      echo "${TEST_STUB_YESTERDAY:-2026-07-31}"
    else
      /bin/date "$@"
    fi
    ;;
  -d)
    if [ "$2" = "yesterday" ] && [ "$3" = "+%Y-%m-%d" ]; then
      echo "${TEST_STUB_YESTERDAY:-2026-07-31}"
    else
      /bin/date "$@"
    fi
    ;;
  *)
    /bin/date "$@"
    ;;
esac
DATEEOF
	chmod +x "$HOME/bin/date"
	export PATH="$HOME/bin:$PATH"

	export TEST_STUB_TODAY="2026-08-$(printf '%02d' "${BATS_TEST_NUMBER:-1}")"
	export TEST_STUB_MONTH="2026-08"
	export TEST_STUB_YESTERDAY="2026-07-31"
	export TEST_STUB_HOUR="12"
	SID="cast-test-journal-${BATS_TEST_NUMBER:-0}-$$"
	MARKER="${TMP}/cast_journal_session_${SID}"
}

# One Stop event with a real payload on stdin.
stop_hook() { # [stop_hook_active] [session_id]
	printf '{"session_id":"%s","hook_event_name":"Stop","stop_hook_active":%s}' \
		"${2-$SID}" "${1:-false}" | bash "$SCRIPT"
}

teardown() {
	teardown_temp_home
}

# --- Subprocess guard ---

@test "journal-session-end: CLAUDE_SUBPROCESS=1 exits 0 with no output and no side effects" {
	run env CLAUDE_SUBPROCESS=1 bash "$SCRIPT" </dev/null
	assert_success
	[ -z "$output" ]
	[ ! -f "$MARKER" ]
	[ ! -d "$HOME/Documents/Claude" ]
}

# --- Today's note already has content ---

@test "journal-session-end: exits 0 with no block JSON when today's note already has content" {
	local note_dir="$HOME/Documents/Claude/${TEST_STUB_MONTH}"
	mkdir -p "$note_dir"
	echo "# Existing entry" >"${note_dir}/${TEST_STUB_TODAY}.md"

	run stop_hook
	assert_success
	[ -z "$output" ]
}

# --- No note, no cancel flag: first prompt of the day ---

@test "journal-session-end: no note and no cancel flag creates the flag and emits block JSON with the note path" {
	# The hook is deliberately quiet before 15:00 (see the time-of-day guard), so
	# the prompt path has to be exercised at an hour where it actually fires.
	export TEST_STUB_HOUR="19"
	run stop_hook
	assert_success
	assert_output --partial '"decision": "block"'
	assert_output --partial "${TEST_STUB_MONTH}/${TEST_STUB_TODAY}.md"
	[ -f "${TMP}/cast_journal_cancelled_${TEST_STUB_TODAY}" ]
}

# --- Cancel flag + session marker: already prompted this session ---

@test "journal-session-end: cancel flag + session marker present exits 0 without reprompting" {
	touch "${TMP}/cast_journal_cancelled_${TEST_STUB_TODAY}"
	touch "$MARKER"

	run stop_hook
	assert_success
	[ -z "$output" ]
}

# --- Cancel flag + note now filled in: honor the cancel ---

@test "journal-session-end: cancel flag present and note has content honors the cancel" {
	touch "${TMP}/cast_journal_cancelled_${TEST_STUB_TODAY}"
	local note_dir="$HOME/Documents/Claude/${TEST_STUB_MONTH}"
	mkdir -p "$note_dir"
	echo "# filled in" >"${note_dir}/${TEST_STUB_TODAY}.md"

	run stop_hook
	assert_success
	[ -z "$output" ]
}

# --- Hour-dependent re-prompt threshold ---

@test "journal-session-end: cancel flag present, no note, hour < 18 honors the cancel" {
	touch "${TMP}/cast_journal_cancelled_${TEST_STUB_TODAY}"
	export TEST_STUB_HOUR="09"

	run stop_hook
	assert_success
	[ -z "$output" ]
	[ -f "${TMP}/cast_journal_cancelled_${TEST_STUB_TODAY}" ]
}

@test "journal-session-end: cancel flag present, no note, hour >= 18 clears the flag and reprompts" {
	touch "${TMP}/cast_journal_cancelled_${TEST_STUB_TODAY}"
	export TEST_STUB_HOUR="19"

	run stop_hook
	assert_success
	assert_output --partial '"decision": "block"'
	[ -f "${TMP}/cast_journal_cancelled_${TEST_STUB_TODAY}" ]
}

# --- Time-of-day guard (added with the wrap-flag backport) ---

@test "journal-session-end: before 15:00 the hook stays quiet" {
	# Nagging for a journal entry at midday is noise; the hook waits until the
	# session is plausibly ending.
	export TEST_STUB_HOUR="12"
	run stop_hook
	assert_success
	[ -z "$output" ]
}

@test "journal-session-end: an explicit wrap flag overrides the time-of-day guard" {
	# /wrap means "I am ending the session now", so the hour no longer matters.
	export TEST_STUB_HOUR="09"
	touch "${TMP}/cast_journal_wrap_${TEST_STUB_TODAY}"
	run stop_hook
	rm -f "${TMP}/cast_journal_wrap_${TEST_STUB_TODAY}"
	assert_success
	assert_output --partial '"decision": "block"'
}

@test "journal-session-end: a zero-padded hour is compared in base 10, not octal" {
	# `date +%H` zero-pads. Bash reads a leading zero as octal, so a bare
	# "08"/"09" comparison dies with "value too great for base".
	for h in 08 09; do
		export TEST_STUB_HOUR="$h"
		run stop_hook
		assert_success
		[[ "$output" != *"value too great for base"* ]]
	done
}

# --- At most one prompt per session ---

@test "journal-session-end: a second stop of the same session with no note is silent after 18:00" {
	export TEST_STUB_HOUR="19"
	run stop_hook
	assert_success
	assert_output --partial '"decision": "block"'
	run stop_hook
	assert_success
	[ -z "$output" ]
}

@test "journal-session-end: a second stop of the same session with a short note is silent after 18:00" {
	export TEST_STUB_HOUR="19"
	local note_dir="$HOME/Documents/Claude/${TEST_STUB_MONTH}"
	mkdir -p "$note_dir"
	echo "# stub" >"${note_dir}/${TEST_STUB_TODAY}.md"
	run stop_hook
	assert_success
	assert_output --partial 'still short'
	rm -f "${TMP}/cast_journal_cancelled_${TEST_STUB_TODAY}" # the marker alone must hold
	run stop_hook
	assert_success
	[ -z "$output" ]
}

@test "journal-session-end: a wrap flag does not re-prompt a session already prompted" {
	export TEST_STUB_HOUR="19"
	run stop_hook
	assert_output --partial '"decision": "block"'
	touch "${TMP}/cast_journal_wrap_${TEST_STUB_TODAY}"
	run stop_hook
	assert_success
	[ -z "$output" ]
}

@test "journal-session-end: a quiet stop leaves no marker, so the session is still prompted later" {
	export TEST_STUB_HOUR="12"
	run stop_hook
	[ -z "$output" ]
	export TEST_STUB_HOUR="19"
	run stop_hook
	assert_output --partial '"decision": "block"'
}

@test "journal-session-end: stop_hook_active true is silent and leaves no marker" {
	export TEST_STUB_HOUR="19"
	run stop_hook true
	assert_success
	[ -z "$output" ]
	[ ! -f "$MARKER" ]
}

@test "journal-session-end: a different session is still prompted" {
	export TEST_STUB_HOUR="19"
	run stop_hook false first
	assert_output --partial '"decision": "block"'
	run stop_hook false second
	assert_output --partial '"decision": "block"'
}

@test "journal-session-end: no usable session id shares the key none (one prompt, then quiet)" {
	export TEST_STUB_HOUR="19"
	run bash "$SCRIPT" <<<'not-json'
	assert_success
	assert_output --partial '"decision": "block"'
	[ -f "${TMP}/cast_journal_session_none" ]
	run bash "$SCRIPT" </dev/null
	assert_success
	[ -z "$output" ]
}

@test "journal-session-end: a hostile session_id writes no file outside the temp dir" {
	export TEST_STUB_HOUR="19"
	export TMP="$BATS_TEST_TMPDIR/a/b"
	# Make the traversal reachable: "cast_journal_session_../../x" resolves only if this exists.
	mkdir -p "$TMP/cast_journal_session_.."
	run stop_hook false '../../x'
	assert_success
	assert_output --partial '"decision": "block"'
	[ -f "$TMP/cast_journal_session_x" ]
	[ ! -e "$BATS_TEST_TMPDIR/a/b/x" ]
	[ ! -e "$BATS_TEST_TMPDIR/a/x" ]
}

@test "journal-session-end: an over-long session_id is cut to 128 characters" {
	export TEST_STUB_HOUR="19"
	local long short
	long="$(printf 'a%.0s' $(seq 1 400))"
	short="$(printf 'a%.0s' $(seq 1 128))"
	run stop_hook false "$long"
	assert_output --partial '"decision": "block"'
	[ -f "${TMP}/cast_journal_session_${short}" ]
}

@test "journal-session-end: an unwritable marker stays silent rather than looping" {
	[ "$(id -u)" -ne 0 ] || skip "root ignores directory permissions"
	export TEST_STUB_HOUR="19"
	mkdir -p "$BATS_TEST_TMPDIR/ro"
	chmod 500 "$BATS_TEST_TMPDIR/ro"
	export TMP="$BATS_TEST_TMPDIR/ro"
	run stop_hook
	chmod 700 "$TMP"
	assert_success
	[ -z "$output" ]
}

@test "journal-session-end: the prompt is conditional on finished work, with no skip wording" {
	export TEST_STUB_HOUR="19"
	run stop_hook
	assert_output --partial "work is finished"
	refute_output --partial "Before closing"
	refute_output --partial "more to say"
}

# --- Planted symlinks and marker age-out ---

@test "journal-session-end: a dangling symlink planted as the session marker creates nothing" {
	export TEST_STUB_HOUR="19"
	ln -s "$BATS_TEST_TMPDIR/victim" "$MARKER"
	run stop_hook
	assert_success
	[ -z "$output" ]
	[ ! -e "$BATS_TEST_TMPDIR/victim" ]
}

@test "journal-session-end: a dangling symlink planted as the cancel flag creates nothing" {
	export TEST_STUB_HOUR="19"
	ln -s "$BATS_TEST_TMPDIR/victim" "${TMP}/cast_journal_cancelled_${TEST_STUB_TODAY}"
	run stop_hook
	assert_success
	assert_output --partial '"decision": "block"'
	[ ! -e "$BATS_TEST_TMPDIR/victim" ]
}

@test "journal-session-end: a cancel flag swapped for a symlink never truncates its target" {
	export TEST_STUB_HOUR="19"
	echo keep >"$BATS_TEST_TMPDIR/victim"
	ln -s "$BATS_TEST_TMPDIR/victim" "${TMP}/cast_journal_cancelled_${TEST_STUB_TODAY}"
	run stop_hook
	assert_success
	[ "$(cat "$BATS_TEST_TMPDIR/victim")" = "keep" ]
}

@test "journal-session-end: a session marker older than a day is aged out" {
	export TEST_STUB_HOUR="19"
	touch -t 202001010000 "$MARKER" "${TMP}/cast_journal_session_none"
	run stop_hook
	assert_output --partial '"decision": "block"'
	[ ! -e "${TMP}/cast_journal_session_none" ]
}

@test "journal-session-end: a FIFO planted as the cancel flag does not hang the hook" {
	export TEST_STUB_HOUR="19"
	local flag="${TMP}/cast_journal_cancelled_${TEST_STUB_TODAY}"
	mkfifo "$flag"
	# Safety net so a regression FAILS instead of hanging the suite: from 6 s on, open a reader.
	python3 -I -c '
import os, sys, time
time.sleep(6)
end = time.time() + 20
while time.time() < end:
    try:
        os.close(os.open(sys.argv[1], os.O_RDONLY | os.O_NONBLOCK))
    except OSError:
        pass
    time.sleep(0.02)
' "$flag" >/dev/null 2>&1 3>&- 4>&- &
	local releaser=$!
	local start=$SECONDS
	run stop_hook
	assert_success
	assert_output --partial '"decision": "block"'
	[ $((SECONDS - start)) -lt 4 ]
	kill "$releaser"
}
