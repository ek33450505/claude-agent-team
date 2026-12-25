---
paths:
  - "**/*.sh"
  - "**/*.bash"
  - "**/*.bats"
  - "bin/**"
  - ".githooks/**"
---

# Shell Script Conventions

- All scripts: `set -euo pipefail` after guards
- CAST hooks: check `CLAUDE_SUBPROCESS` guard first, exit 0 for subprocesses
- Error logging: `_log_error()` function writing to `~/.claude/logs/hook-errors.log`
- Read stdin: `INPUT="$(cat 2>/dev/null || true)"` — never fail on empty stdin
- Hook output: use `hookSpecificOutput` JSON format for structured feedback
- Exit codes: 0 = pass/continue, 2 = block (PreToolUse hooks only)
- BATS tests: use `@test` annotations, `setup()` and `teardown()` for fixtures
- BATS tests that touch $HOME MUST use an isolated temp HOME (setup_temp_home pattern) — a test that operates on the real $HOME can destroy the live runtime (this happened 2026-06-02).
- BATS tests that run `install.sh` (or any `launchctl load`/`bootstrap`) MUST NOT leak `com.cast.*` jobs into the real per-user launchd domain — `$HOME` does not isolate launchd. install.sh guards launchctl under a test/CI/temp HOME (`.cast-test-home` sentinel); `teardown_temp_home` boots out leaked jobs. (Sibling of the temp-HOME rule; a leak displaced 11 live daemons 2026-06-26.)
- BATS tests invoking scripts that emit desktop notifications / sounds / open URLs MUST PATH-shim that surface (osascript/notify-send/terminal-notifier/open) with a no-op stub — never fire real GUI side effects (GUI analogue of the temp-HOME rule).
- BATS assertions: prefer `assert_output`, `assert_success`, `assert_failure`
- ShellCheck clean: no warnings in CI
- Quote all variables: `"$var"` not `$var`
- Use `[[ ]]` for conditionals, not `[ ]`
