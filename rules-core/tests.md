---
paths:
  - "tests/**"
  - "**/*.bats"
---

# Test File Conventions

- All shell tests use BATS (Bash Automated Testing System)
- Test assertions on `wc -l` output: use `$(wc -l < file)` (redirected form) to avoid macOS whitespace issues
- Numeric comparisons: strip whitespace with `| tr -d ' '` before comparing
- Each test file maps to one script in `scripts/` or `bin/`
- Use `@test "description" { ... }` blocks — one assertion focus per block
- Load helpers from `tests/helpers/setup.bash` (and the bats-support/bats-assert submodules in `tests/test_helper/`)
- Do NOT mock external dependencies in tests that must catch real integration failures
- Any test touching $HOME or ~/.claude MUST isolate via temp HOME (`setup_temp_home`/`teardown_temp_home` from tests/helpers/setup.bash). Tests operating on the real $HOME wiped the live runtime on 2026-06-02 and cause the recurring CI tests/hooks failures.
- Any test invoking a script that may emit a desktop notification, play a sound, or open a URL/app (`osascript`, `notify-send`, `terminal-notifier`, `open`) MUST PATH-shim that surface with a no-op stub in `setup()`. Tests must produce zero real GUI side effects — the GUI analogue of the temp-HOME isolation rule.
- Temp HOME isolates the FILESYSTEM but NOT the per-user launchd domain (`gui/$uid`). Any test that runs `install.sh` (or calls `launchctl load`/`bootstrap`) MUST NOT leak `com.cast.*` jobs into the real domain: install.sh skips all launchctl registration under a test/CI/temp HOME (`.cast-test-home` sentinel, `$HOME` under /var/folders, or `CI`/`CLAUDE_SUBPROCESS` set), and `teardown_temp_home` boots out any `com.cast.*` whose loaded path is under the temp HOME. A single leaked BATS run displaced 11 live daemons on 2026-06-26 (orphans hijack the real labels and silently disable live daemons).

## Gates, proxies and fixtures

- A new gate (lint, hook, CI check) isn't done until probed on its real default path: plant a violation, run with no env overrides, watch it bite. Passing only via the test/override path is false green (the blast-radius lint once scanned 0 files and exited 0, 2026-06-12)
- State what a passing check looks like while the bug is still present. If you cannot answer at once, you have built a proxy: a predicate that is exactly true and says nothing about the thing it stands in for. A false proxy fails loudly; a true one gives no signal. Past cases: `diff … | grep -c … || echo 0` under `pipefail` (`diff` exits 1 on success); a drift test asserting "output names the file" instead of "the report is well-formed"; a wait-loop that matched the continuation of the line it was waiting to see fixed
- Mutation-test every new gate or test: revert the fix, confirm the new test fails, restore, confirm it passes. An assertion that never fails is indistinguishable from one that cannot fail; this caught two weak tests on 2026-08-15
- A BATS fixture must never contain the `@test` token at any indentation. `cast-count-planned-tests.sh` counts only `^@test`, but CI's bats parses `^[[:space:]]*@test`, so an indented fixture `@test` becomes a declaration in the outer file, and two fixtures sharing a name abort the whole run (CI 2026-08-16; green locally on Bats 1.14.0). Fixtures need only the path literal the code greps for
- Anything wrapping a command can replace the exit status you meant to report. `make ci-local | tee log` read 0 over a run that ended `Error 1`; `make ci-local > log 2>&1` still read 0 because the final command was `echo "$?" | tee -a "$LOG"`. Use `cmd > log 2>&1; rc=$?`, echo `$rc` as a plain command, and never let a pipe be last. The background/task-notification wrapper is the same trap but not author-controlled: it reported "exit code 0" for a suite whose last line printed `BATS_RC=1`. Read TAP counts (`1..N`, `not ok`), never the summary. Assume the trap recurs in a new shape
- New BATS files using `date`/`stat`/`sed` get a Docker Ubuntu pass before push, not just macOS: BSD/GNU flag divergence (e.g. BSD-only `date -v`) breaks CI (2026-06-12)
- Regression coverage for the isolated-temp-HOME rule: `tests/cast-blast-radius-guard.bats` §3.8.A
