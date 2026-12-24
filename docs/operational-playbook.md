# CAST Operational Playbook

> Operational and recovery procedures moved off the always-on `working-conventions.md` surface
> (v7.5 Phase 1, 2026-06-09). These apply in specific situations — multi-terminal work, worktree
> recovery, branch grooming, pre-push CI checks, workflow closures — not every session.
> The behavioral core (Planning, Code Quality, Testing, Commits, Context Management, Branch Naming,
> Stat/Fact and Memory Verification) stays in `rules/working-conventions.md`.

## Worktree Recovery

- `backend-writer`, `frontend-writer`, `debugger`, `test-writer`, `security`, and `frontend-qa` no longer auto-isolate into git worktrees (`isolation: worktree` removed from frontmatter). The agent runs in the orchestrator's working tree.
- A `SubagentStop` detection hook (`cast-subagent-worktree-check.sh`) fires after every dispatch of these agents. If the harness still spawns a worktree as a side effect, the hook only detects it and never deletes anything: a clean one gets `ℹ AGENT-WORKTREE LEFT BEHIND (clean)` (remove it with `cast clean --apply --worktrees`), a dirty or untracked-file one escalates (banner: `⚠ AGENT-WORKTREE DETECTED (DIRTY)`). All anomalies log to `cast.db worktree_anomalies`.
- If the dirty banner appears, copy the listed files from the worktree path to the active branch, then `git worktree remove --force --force <path>`.
- Always verify agent-reported file changes by reading the files after the agent completes.

## Troubleshooting

- `claude --safe-mode` (or `CLAUDE_CODE_SAFE_MODE=1`, Claude Code 2.1.169+) starts a session with CLAUDE.md, plugins, skills, hooks and MCP servers disabled, so you can tell whether a problem comes from CAST or from Claude Code. Note that it also disables CAST's guard hooks for that session.

## Multi-Terminal Coordination

When running more than one terminal on the same repo simultaneously:

- **Explicit stage lists:** Never use `git add -A` or `git add .` — always stage by explicit file path. This prevents Terminal B from committing files that Terminal A is mid-edit on.
- **Pull before push:** `git pull --rebase origin <branch>` before every push. If the rebase fails, resolve; never force-push shared history.
- **Pre-commit status check:** Run `git status` immediately before staging to surface any cross-stream artifacts (unexpected modifications or untracked files from the other terminal's agent work).
- **Sequential push order is the proven safe pattern:** Finish Terminal A's entire commit chain, push it, then Terminal B rebases and pushes. Parallel pushes to the same branch cause race-condition overwrites.
- **Parallel research dispatches are safe:** Read-only agent work (researcher, code-reviewer) can run in parallel across terminals without coordination. Writes must be sequential.
- **No cross-terminal agent scope overlap:** If Terminal A owns a file, Terminal B agents must not touch it, even to "fix" adjacent issues. Scope creep from one terminal's agents is the primary cause of mid-session reverts.

## Post-Push CI Verification

- After pushing commits that could affect CI, check for hardcoded absolute paths, platform-specific modules (e.g., FTS5 on macOS runners), and stale version lookups after package renames.
- Run the test suite locally with CI-equivalent paths before pushing when possible (with an ISOLATED temp HOME — never the real one).

### Known flake: `bats-macos` — recognise it, do not bisect it

**Signature.** The `bats-macos` job fails with one large contiguous block (~96 assertions) of
`no such table: agent_memories`, spread across ~10 unrelated test files. Every other job is green.

**Proven a flake three ways** (2026-08): an isolation re-run passed; the identical SHA was green on
`main`; and the failing files share no code path with each other or with the change under test.

**Action:** re-run the job. Do not bisect, do not "fix" the listed tests, and do not chase
`agent_memories` schema initialisation — a fresh runner clears it. Only treat it as real if the
failures are NOT this shape (scattered, few, or naming a table other than `agent_memories`).

⚠️ **`bats-macos` lives in the `Test Installer` workflow (`.github/workflows/test-installer.yml`),
NOT in `BATS Tests` (`.github/workflows/bats-ci.yml`).** A `gh run list` line reading
*"BATS Tests: success"* says nothing at all about macOS. Check the job explicitly:

```bash
gh run view <run-id> --json jobs --jq '.jobs[] | select(.name|test("macos")) | {name, conclusion}'
```

## Branch & Worktree Hygiene

- **Grooming policy:**
  - `worktree-agent-*` branches older than 7 days are candidates for deletion.
  - `feature/*` and `fix/*` branches that are merged into `main` AND whose remote tracking ref is `[gone]` are candidates for deletion.
- **Hard whitelist (never deleted):** `main`, `feat/*`, `feature/cast-v7-*`, any branch currently checked out in a worktree.
- **Manual usage:**
  - `cast clean` — dry-run preview (default, no changes made)
  - `cast clean --apply` — delete stale branches
  - `cast clean --apply --worktrees` — delete stale branches and prune dead worktree directories
- **Weekly automated dry-run report:** `scripts/cast-branch-groomer-schedule.sh` writes a dated report to `~/.claude/reports/branch-grooming-<date>.md`. Review the report, then run `cast clean --apply` when ready.
- **Hard rule:** Any agent or skill that creates a branch or worktree MUST clean up on success. The groomer is a safety net, not the primary cleanup mechanism. Orphaned branches from failed or abandoned agent runs must be cleaned manually.
- **CI contract validation:** The `hook-contract-validation` job in `.github/workflows/bats-ci.yml` validates `hookSpecificOutput` format. Non-spec output is a hard CI fail — fix before pushing.

## Committing a `gen-plugin.sh` change (two-step recipe)

The pre-commit drift check runs the INSTALLED `check-plugin-drift.sh`, which runs the INSTALLED `gen-plugin.sh`. A staged generator is never executed, so an agent cannot swap the generator to get past the check. As a result, a generator change can't be committed in the same commit as output that depends on it. Split it:

1. **Commit A:** the `gen-plugin.sh` change, plus anything whose plugin output the OLD generator already produces correctly. Keep new files the change exists for (for example a new script in `EXCLUDE_SCRIPTS`) untracked, and park them in a temp dir outside the repo (`mktemp -d`), so `install.sh` sees a clean tree.
2. `bash install.sh`, then `cmp scripts/gen-plugin.sh ~/.claude/scripts/gen-plugin.sh`.
3. **Commit B:** restore and stage the dependent files, then regenerate (`bash scripts/gen-plugin.sh "$PWD/plugin"`) and commit. The drift check now runs the new generator.

Never use `CAST_SKIP_PLUGIN_DRIFT` for this. A staged-generator exception was considered and dropped (2026-10-09) because it narrows the check.

## Workflow Closures (Phase 5b)

- **Auto mode:** `defaultMode: "auto"` is set but has a session-start bug — use `--permission-mode auto` until upstream fixes it.
- **Routines:** Prefer `/schedule` over local cron for scheduled CAST jobs.
- **Forked subagents:** Use `scripts/cast-managed-agent.sh <agent> <prompt> --fork` to spawn agents on Anthropic infrastructure with `CLAUDE_CODE_FORK_SUBAGENT=1` set. Opt-in only (see `rules/managed-agents.md`); once opted in, use it instead of worktrees for parallel work — Managed Agents isolate execution on cloud infrastructure, eliminating filesystem contention. Cannot spawn sub-subagents — no nested orchestration.
- **Task Budgets:** Opus 4.7 API beta only — no Claude Code surface yet; revisit when GA.
