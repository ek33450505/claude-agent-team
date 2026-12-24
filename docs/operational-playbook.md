# CAST Operational Playbook

> Operational and recovery procedures moved off the always-on `working-conventions.md` surface
> (v7.5 Phase 1, 2026-06-09). These apply in specific situations — multi-terminal work, worktree
> recovery, branch grooming, pre-push CI checks, workflow closures — not every session.
> The behavioral core (Planning, Inline tier, Code Quality, Review Gate, Dispatch-Prompt Contract, Agent
> Turn Limits, Workflow Authoring, Irreversibility Interrupts, Testing, Commits, Context Management, Branch
> Naming, Stat/Fact, Finding Past Work and Memory Verification) stays in `rules/working-conventions.md`.
> The history and measurements behind those rules are here.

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

## Planning and Orchestration Cost

- Most coding work has limited parallelizable components, so a single agent is usually better. Multi-agent orchestration costs roughly 15x the tokens; reserve the `planner` → `/orchestrate` chain for work that genuinely fans out.
- Lighter planning leaves the `code-reviewer` gate in place: that is the Writer/Reviewer pattern.
- Applying trivial work inline also avoids the dispatch-spawned failure modes (turn-cap truncation, the nested-agent review hop).

## Review Gate: History

- **Why the dispatching session runs it.** An in-process teammate that tries gets *"In-process teammates cannot spawn background agents."* It does not depend on depth and no retry helps; confirmed 4/4 on 2026-08-15. Check with `grep -l '^background: true' agents/core/*.md`.
- **Why the diff is checked first.** A reviewer once returned *"APPROVED AS-IS, 15/15 passing"* for a change `grep` proved was never written.
- **Why the files are hashed.** A reviewer silently reverted the file it reviewed: clean `DONE`, `completions/cast.bash` back at `HEAD`, caught only by `git status` before commit (2026-08-15). The READ-ONLY sentence and the before/after hash both held on re-test.
- **Why concerns notes are read in full.** On 2026-08-15 three real defects surfaced only from implementers' concerns notes, while four `code-reviewer` passes over the same code found none. The reviewer reasons about the code; the implementer has just touched the data.
- **Rounds (G7, 2026-10-11).** Round 2+ finds real defects at about the round-1 rate (~8–9%), so keep `code-reviewer` per unit and scope re-reviews to the delta.
- **Security rounds.** On guard code later rounds found more (~25% against ~10% at round 1), because each fix opened a new hole. That is why rounds are not capped and why a new High caused by the previous fix means redesign.
- **Suite before round 2.** The full python suite and the self-lints caught 2 failures that four reviews missed (2026-10-10).

## Agent Turn Limits: Detail

- Every CAST agent has a `maxTurns` frontmatter cap, enforced by Claude Code (`grep '^maxTurns' agents/core/*.md`; for example bash-specialist 30, frontend-writer and backend-writer 80). An agent that hits it returns the output it has, marked partial, with a hint to continue it via SendMessage. Its notification says "stopped at its N-turn limit". There is no Status/Handoff block, and its `agent_runs` row stays `running` with no response (probed 2026-12-23, Claude Code 2.1.356).
- The cap is a runaway-loop guard. For large migrations or multi-file sweeps, split into smaller dispatches.
- `CLAUDE_CODE_SCRIPT_CAPS=100` (`managed-settings.d/00-env.json`) does not stop runaway agent loops: the variable takes a JSON object of per-script call limits and applies only with `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB` set. Rely on `maxTurns`.

## When an Agent Goes Quiet: Detail

- Transport loss was observed 3 times in one session (2026-08-15): 2938, 3135 and 4151 characters of complete work the orchestrator never saw.
- Only ~79% of `DONE` runs carry a response, and no non-DONE run carries one (measured 2026-08-15 over the rolling 30d window; re-measure, don't cite). `(no response recorded)` is the correct output for the rest.
- Only ~1.5% of runs never end and `code-reviewer` averages 1.6 minutes. Misreading `running` as stalled once caused two agents to edit the same file. `tool_uses`, `branch` and `model` are written at completion, so they are empty mid-run by design.

## Dispatch-Prompt Contract: History

- **Zero-yield burn.** A bash-specialist read 8 files, wrote nothing and hit maxTurns: 95K tokens for no output. That was an authoring failure, not a cap failure. A skeleton written first leaves a salvageable artifact when a run is truncated. Agents enforce the other half (`cast-conventions` → Truncation Prevention: artifact-first and read-before-write refusal).
- **Unscoped commit (LF-5, 2026-07-01).** An unscoped dispatch swept `docs/decision-log.md` into an unrelated commit.
- **Whole-tree review (LF-9, 2026-07-01).** A reviewer shown the whole tree false-BLOCKs on other units' legitimate work.
- **Commit without a `task_id`.** It logs an expected "no approval record" WARN, which is informational.
- **Named dispatches.** Claude Code's docs say `name` is *"the value hooks receive as `agent_type`"*, and no key carries `subagent_type`, so `name: "fix-advisory"` lands in `agent_runs` / `agent_protocol_violations` unattributable (2026-08-14: 59 such violations in 7d buried the ~10 real ones).
- **Small mechanical tier.** Without the no-subagents clause, an agent burned its entire turn budget spawning a reviewer to approve a step it had never written to disk. Adding the clause fixed it at once.
- **test-runner isolation.** `test-runner`'s suite-timeout/kill path can reap co-scheduled sibling processes; a co-scheduled `code-reviewer` was killed this way on 2026-06-14.

## Workflow Stage Models and Cost Figures

- `agentType` supplies the roster agent's prompt, not its frontmatter model, so the roster's haiku assignments are discarded unless each stage pins its own. Built-in agents have no frontmatter at all, so an unpinned dispatch runs on the session model; a search agent on opus is pure waste. Never let a mechanical fan-out inherit opus. The `label` lets the record measure before and after.
- Enforced for repo workflows by `scripts/cast-lint-workflow-stage-models.py` (Self-Lints) and, since 2026-10-03, at runtime by the PreToolUse dispatcher, for inline `script` or `scriptPath`. Saved workflows run by `name` are not linted, and a `model:` passed via a variable or spread is denied, so use the opt-out there.
- **Measure, don't remember.** `com.cast.db-prune` prunes on `CAST_DB_PRUNE_DAYS` (default 90; OTLP tables 7), so the retained span is whatever survives that, not the window itself. A cited share is meaningless without the span it covers, and any figure written in a rule goes stale. Run `just -g window` first (it prints the real span), then `just -g cost`, `just -g model-mix`, `just -g cost-weekly`, `just -g model-drift`. Recipes live in `~/.config/just/justfile`.
- `/usage` and `/cost` feed the monthly cost re-evaluation.

## Memory Verification: History

- 2026-05-05: a 3-week-old auto-memory said `SessionStart read hook added 2026-04-26`, but the hook had never been wired. The intent was recorded; the wiring step never happened.

## Testing: Why Fixes Are Batched

- Test failures are fixed in batches before a version release because unrelated gate failures otherwise stall merges.

## Workflow Closures (Phase 5b)

- **Auto mode:** `defaultMode: "auto"` is set but has a session-start bug — use `--permission-mode auto` until upstream fixes it.
- **Routines:** Prefer `/schedule` over local cron for scheduled CAST jobs.
- **Forked subagents:** Use `scripts/cast-managed-agent.sh <agent> <prompt> --fork` to spawn agents on Anthropic infrastructure with `CLAUDE_CODE_FORK_SUBAGENT=1` set. Opt-in only (see `rules/managed-agents.md`); once opted in, use it instead of worktrees for parallel work — Managed Agents isolate execution on cloud infrastructure, eliminating filesystem contention. Cannot spawn sub-subagents — no nested orchestration.
- **Task Budgets:** Opus 4.7 API beta only — no Claude Code surface yet; revisit when GA.
