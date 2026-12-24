#!/bin/bash
# cast-precompact-guard.sh — PreCompact hook: RECORD ONLY, NEVER BLOCK.
# A blocked proactive compaction leaves the session uncompacted, and at the context limit the
# request fails. So this hook prints nothing on stdout and exits 0 on every path, and logs every
# event once through cast-precompact-log.py with one of these states (compaction_events.compaction_tier):
#   PreCompact          clean repo, manual or subagent compaction, or cwd is not in a repo
#   PreCompact:dirty    main-session auto compaction, the repo containing cwd has changes
#   PreCompact:unknown  main-session auto compaction, state unreadable (bad cwd or payload,
#                       missing lib, git status failed or timed out)
# Only the one repo containing the payload's cwd is examined. Subagent = non-blank string
# `agent_id` (Claude Code >= 2.1.323; in-process teammates carry it too).

if [ "${CLAUDE_SUBPROCESS:-0}" = "1" ]; then exit 0; fi

set -euo pipefail

mkdir -p "${HOME}/.claude/logs" 2>/dev/null || true
_log_error() { echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ERROR $0: $1" >> "${HOME}/.claude/logs/hook-errors.log" 2>/dev/null || true; }

# Shared hardened-git primitive (cast_git_safe, cast-hook-lib.sh). It is sourced in a child shell
# (see _repo_status). If the lib is missing we do NOT fall back to bare git: the state reads
# unknown.
_CAST_LIB="$(dirname "$0")/cast-hook-lib.sh"

# _repo_status <dir> — prints "clean", "dirty" or "unknown <rc|timeout>". git can block for ever
# (e.g. .git/config replaced by a FIFO) and macOS has no `timeout`, so a python parent runs
# cast_git_safe in its own process group and kills the whole group after 5 s. The child gets no
# stdin, only a private stdout pipe, and no inherited descriptors, so nothing left behind can hold
# the hook's output open. CAST_PRECOMPACT_GIT_TIMEOUT_S (tests) can only LOWER the bound.
_repo_status() {
  # shellcheck disable=SC2016 # $1/$2 belong to the child shell
  python3 -I -c '
import os, signal, subprocess, sys
try:
    limit = float(os.environ.get("CAST_PRECOMPACT_GIT_TIMEOUT_S", "5"))
except ValueError:
    limit = 5.0
if not 0 < limit <= 5:
    limit = 5.0
script = "set -uo pipefail; . \"$1\" || exit 3; cast_git_safe \"$2\" status --porcelain"
p = subprocess.Popen(["/bin/bash", "-p", "-c", script, "_", sys.argv[1], sys.argv[2]],
                     stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                     stderr=subprocess.DEVNULL, start_new_session=True)
try:
    out = p.communicate(timeout=limit)[0]
except subprocess.TimeoutExpired:
    try:
        os.killpg(p.pid, signal.SIGKILL)
    except OSError:
        pass
    try:
        p.communicate(timeout=1)
    except subprocess.TimeoutExpired:
        pass
    print("unknown timeout")
else:
    print("unknown %d" % p.returncode if p.returncode else "dirty" if out else "clean")
' "$_CAST_LIB" "$1" 2>/dev/null || echo "unknown watchdog"
}

INPUT="$(cat 2>/dev/null || true)"

# Python prints one of: "skip" (manual, subagent, not auto), "unknown" (unusable payload or cwd),
# or an existing absolute directory free of control characters ($(...) would strip a trailing
# newline and name a different directory).
TARGET="$(printf '%s' "$INPUT" | python3 -I -c '
import json, os, sys
d = json.loads(sys.stdin.buffer.read().decode("utf-8"))
a = d.get("agent_id")
c = d.get("cwd")
if d.get("trigger") != "auto" or (isinstance(a, str) and a.strip()):
    print("skip")
elif (isinstance(c, str) and c.startswith("/")
      and not any(ord(ch) < 32 or ord(ch) == 127 for ch in c) and os.path.isdir(c)):
    sys.stdout.buffer.write(os.fsencode(c))
else:
    print("unknown")
' 2>/dev/null || echo "unknown")"

STATE="PreCompact"
case "$TARGET" in
  skip) ;;
  /*)
    # Find the repo root by looking for .git upward, without running git. -e, not -d: a linked
    # worktree has a .git FILE.
    if DIR="$(cd -P -- "$TARGET" 2>/dev/null && pwd -P)"; then
      while [[ -n "$DIR" && ! -e "$DIR/.git" ]]; do DIR="${DIR%/*}"; done
      if [[ -n "$DIR" ]]; then
        # Hostile-repo hardening: this hook runs OUTSIDE the Bash sandbox over an agent-writable
        # repo, so git goes through cast_git_safe only.
        if [[ -r "$_CAST_LIB" ]]; then
          RESULT="$(_repo_status "$DIR")"
        else
          _log_error "cast-hook-lib.sh not loadable beside $0; repo state recorded as unknown"
          RESULT="unknown nolib"
        fi
        case "$RESULT" in
          clean) ;;
          dirty) STATE="PreCompact:dirty" ;;
          *)
            _log_error "git status failed (${RESULT#unknown }); repo state recorded as unknown"
            STATE="PreCompact:unknown"
            ;;
        esac
      fi
    else
      STATE="PreCompact:unknown"
    fi
    ;;
  *) STATE="PreCompact:unknown" ;;
esac

printf '%s' "$INPUT" | python3 -E -s "${HOME}/.claude/scripts/cast-precompact-log.py" "$STATE" >/dev/null 2>&1 || true

exit 0
