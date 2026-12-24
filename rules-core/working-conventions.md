# Working Conventions

> Situational procedures, incident history and measurements: `docs/operational-playbook.md` in the CAST repo (claude-agent-team). "Playbook" below points there.

## Planning
- Match planning to task size:
  - **Trivial → inline-eligible** (typo, doc/comment fix, single-value non-protected-config tweak, small doc trim): no plan. Apply it inline when all Inline tier criteria below hold; otherwise it still gets dispatch and review.
  - **Single-session-sized** (one or a few files): native plan mode and a single agent. This is the default for ordinary code work.
  - **Genuinely multi-file, multi-hour or multi-agent** (large refactors, migrations): dispatch the `planner` agent for a plan file and Agent Dispatch Manifest, then run `/orchestrate`. `/orchestrate` also accepts a manifest from native plan mode. The chain costs many times the tokens, so use it only for work that fans out.
- Lighter planning does not lighten review or dispatch: code changes, even single-line ones, go to `frontend-writer`/`backend-writer`/specialists and through the review gate.
- Size a task as one logical unit: one purpose, reviewable as one diff, committed on its own.
- `researcher`: deep investigation, external sources, recommendations. `Explore`: fast codebase navigation and searches.

## Inline tier (ceremony right-sizing by blast radius)
The main session MAY apply a change **inline** — no specialist dispatch, no `code-reviewer` gate — ONLY when **every** condition holds:
1. **Change class:** documentation/prose (`*.md`, `docs/`), code-comments-only, a typo/wording fix, or a single-value tweak to a non-protected config.
2. **Not a protected surface:** the file is NOT under `scripts/`, `bin/`, any hook, `.githooks/`, `config/policies.json`, `config/egress-policy.json`, `managed-settings.d/`, `install.sh`, a cast.db schema/migration, a §1 hard-won-core file, or a test that guards a hard-won lesson.
3. **No behavior change:** mechanical only — no logic or control-flow change.
4. **Small & self-evident:** ≤ ~10 lines as a rule of thumb — but **blast radius is the real gate**: a one-line edit to a guard, hook, or enforcement file is NOT inline-eligible.

Fail ANY condition → the standard ceremony applies (dispatch the specialist + mandatory `code-reviewer`). Applying trivial work inline also avoids the dispatch-spawned failure modes (turn-cap truncation; the nested-agent review hop) for that work.

**Never relaxed, regardless of size** (the §1 hard-won core + the record): executable-code changes → specialist + `code-reviewer`; enforcement / security / destructive config → also `security`; the `commit` agent (record-feeding + irreversibility); the irreversibility interrupts; record-feeding cast.db hooks; destructive-test containment HARD RULES; the Status / Handoff / Facts protocol; `test-runner` isolation.

**The §1 hard-won core:** the wipe guards, cast.db and the hooks that feed it, the irreversibility gates, destructive-test containment, and the tests of all of these.

## Code Quality
- Build only what was asked. Look for an existing pattern before inventing one. For logic-heavy tasks, write failing tests first.
- Scope discipline: every change traces to the request. Fix a trivial bug only in a file you are ALREADY editing for the task; never open another file to tidy it, and make no "while I'm here" edits.
- Out-of-scope or non-trivial findings: surface them, do not fix without an OK. Agents flag them via `DONE_WITH_CONCERNS`; the main session raises them to the user. The stricter rules in `bash-specialist` and `commit` still apply.
- Send an error to the `debugger` agent when it needs more than one quick check to explain. Fix a mistyped command or a wrong path yourself.
- All agents end with Status: `DONE` | `DONE_WITH_CONCERNS` | `BLOCKED` | `NEEDS_CONTEXT`

## Review Gate
- Run `code-reviewer` after every logical unit of changes above the Inline tier.
- The dispatching session runs it. A teammate cannot: `code-reviewer` is declared `background: true`, and in-process teammates cannot spawn background agents. Code-modifying agents finish the unit, report `DONE` or `DONE_WITH_CONCERNS`, and stop. Never instruct an agent to attempt the gate.
- A verdict is evidence about quality, never about existence. Confirm the diff is on disk (`git diff --stat`, `grep` the new string) before reading any verdict.
- `code-reviewer` is nominally read-only but holds `Bash`, and one silently reverted the file it reviewed. So: (1) every reviewer dispatch says *"You are READ-ONLY; do not run `git checkout`/`restore`/`stash`; use `git show HEAD:<path>` to see prior state"*; (2) `shasum -a 256` the unit's files before the gate and re-compare after. Verify content after the gate, not only before.
- Read `DONE_WITH_CONCERNS` notes in full; they can outrank a clean verdict.
- Before any round 2+, run the full python suite and the self-lints. Scope re-reviews to the fix's delta.
- Security loop stop rule: rounds are not capped. When a round's new High comes from the previous fix, stop patching: state the boundary, redesign.

## Dispatch-Prompt Contract
Give the agent enough context in the prompt to start producing output immediately:
- **Inline the context.** Paste the exact `file:line` anchors, snippets and old→new strings, never "read these N files first". If the agent would need to read 4+ files just to begin, compress that context into the prompt.
- **Artifact first.** Ask for a skeleton of the deliverable in the first 1–2 tool calls, then refinement.
- **Scope to the turn cap.** One logical unit per dispatch, sized to the agent's `maxTurns` (`grep '^maxTurns' agents/core/*.md`). Split big bites; never rely on a resume.
- **Commit agent.** The dispatching session pre-stages the unit's files and pins `git diff --cached | shasum -a 256`; every `commit` dispatch lists those exact files, states "exclude everything else", and gives the pin. The agent stages nothing itself and stops `BLOCKED` on a mismatch. Outside an orchestrated task, also name the reviewers that passed; the "no approval record" WARN is then informational and stays out of the commit body.
- **Per-unit diffs.** When several units' uncommitted work coexists, scope each `code-reviewer` dispatch to the unit's files, or commit prior units first.
- **Leave roster dispatches unnamed.** A custom `name` replaces the agent type in the record. If a name is unavoidable, use `<agent-type>__<label>`; never exactly `commit`, which blocks the D5 pre-push identity gate.
- **Small mechanical dispatches** (≤ ~3 edits, verbatim old→new supplied): include *"do NOT spawn subagents; the dispatching session runs the review gate."*
- **`test-runner` runs alone.** It, and any process-killing or test-executing agent, must run in its own sequential batch, never in a `"parallel": true` batch or dispatch-group wave with any other agent, above all the review agents (`code-reviewer`, `security`, `frontend-qa`). Its timeout/kill path can reap sibling processes.

## Agent Turn Limits
- An agent that hits its `maxTurns` cap returns partial output: marked partial, or ending mid-sentence with no Status line. Never relay it as done. When little work is left, resume it with SendMessage (a fresh turn budget) and state exactly what remains; otherwise re-dispatch with a smaller scope.
- For work that needs more turns, split the dispatch rather than raising the cap.

## When an Agent Goes Quiet
Before re-dispatching or redoing the work, read the record: `cast review <agent-name-or-prefix> [--last N]` prints `agent_runs.status` and `response` together.
- `status='DONE'` with a populated `response`: the work is finished and only delivery dropped it. Read it, do not re-run.
- A result marked partial, or `running` with an empty `response` long after the agent's usual run time: likely a turn-cap hit. Resume it, or re-dispatch with a smaller scope.
- `(no response recorded)` is not evidence that the agent failed; many `DONE` runs and all other runs lack a response.
- Still `running`? Check `cast agents --live`. Do not re-dispatch on `running` alone: it usually means slow, not dead, and elapsed time is the only live signal.

## Workflow Authoring (stage model selection)
`Workflow` stages and built-in agents (`Explore`, `Plan`, `general-purpose`) inherit the main-loop model when `model` is omitted; `agentType` supplies a roster agent's prompt, not its model. Set `model` on every stage and every built-in dispatch:
- Mechanical, scout, gather → `'haiku'`; per-item review, single-source synthesis → `'sonnet'`; synthesis, verify, adversarial judge → `'opus'`. Set `effort` the same way, and pin a `label`.
- The ceiling for any subagent or Workflow stage is the `opus` alias. Never route one to Fable or Mythos.
- Omit `model` only when the whole workflow is genuinely opus-hard. A PreToolUse gate denies a `Workflow` call whose `agent()` stage omits `model:`; opt out per stage with `// cast-lint: inherit-model -- <reason>` on or above the `agent(` line. Limits of the gate: Playbook.

Never cite a cost figure from memory or a rules file: recompute it, `just -g window` first. Recipes: Playbook.

## Irreversibility Interrupts
- Irreversible/destructive ops that always gate (never run ad hoc): `git push` & force-push, PR/force-merge, schema migration, DB row deletion (prune), destructive `rm -rf`/rmtree, process mass-kill (`pkill`/`killall`), raw `git commit`/`git stash`.
- Auto-chain rule: hook guards and confirm-pauses protect interactive sessions but are bypassed in headless/managed runs and absent in cron/launchd. An irreversible op is auto-chain-safe only via a fail-closed script gate (back-up-or-abort, e.g. `cast-migrate.py`, `cast-db-prune.py`) or an agent text-refusal. Never rely on a hook for unattended safety.
- New destructive automation must carry its own fail-closed gate (declare blast radius; back up or abort before deleting).
- Per-op ledger: `docs/architecture/cast-protocol-spec.md` §2.5.

## Testing
- GitHub's required checks must pass before a merge. Other test failures do not block a push or a merge; they are fixed in batches before version releases. Two exceptions block immediately: (1) destructive tests (anything that can damage the live runtime), (2) failures clearly caused by the change being made.
- Never run the full BATS suite against a real `$HOME`. Any test that touches `$HOME` needs an isolated temp HOME. This is permanent, not conditional on a pending fix.
- Cover the happy path, edge cases and error states. Test behavior, not implementation.
- A new gate (lint, hook, CI check) or test isn't done until you have seen it fail: plant a violation on its real default path with no env overrides, and revert the fix to confirm the test fails. State what a passing check looks like while the bug is still present; if you cannot, it is a proxy. More in `rules/tests.md`.
- Capture an exit status the instant the command returns, never through a pipe: `cmd > log 2>&1; rc=$?`. A background-task notification reports the wrapper's exit code, so read the TAP counts (`1..N`, `not ok`) in the log.

## SQL / Data
- `db-reader` for read-only exploration. Filter queries; BigQuery via the `bq query` CLI.

## Commits
- Use the `commit` agent, never raw `git commit` (escape hatch when the agent is unavailable: `CAST_COMMIT_AGENT=1 git commit`).
- Imperative mood, concise (`Add feature X`, `Fix bug in Y`). Commit at least hourly during implementation sessions.

## Context Management
- Auto-compact handles the window (`/autocompact` changes it). Compact by hand at a natural break: after a commit, or before switching to an unrelated task. Commit before compacting, because it discards tool output history.
- `/clear` + `/resume` for a fresh start. `/usage` shows token spend; `/cost` the per-model breakdown after a long session.

## Branch Naming
- Before starting phase or feature work, check that the current branch matches the phase name (Phase C3 work lands on `feature/c3-*`). For a new phase, create and check out the correctly named branch before any edit or dispatch.

## Stat/Fact Verification
- Before writing public-facing content (LinkedIn, README, dev.to, announcements) that cites project stats (agent, test or line counts), verify the numbers against the actual repo, not memory or an earlier session.

## Finding Past Work

- When a request depends on earlier work that is not in this conversation or the repo (where work was left off, a past decision, a known trap with a site or tool, an earlier incident), search the notes before acting: session handoffs in `~/.claude/resume-prompts/` and memories in `~/.claude/projects/*/memory/`.
- Search with 1 to 3 greps for distinctive words, across projects, because the folder is not always the project the work belongs to. Open at most 3 notes, prefer the newest handoff on the topic, and treat one named `superseded-*` as history. If the files have nothing, run `cast ask "<2-4 words>" --kind distillate`: its index keeps the text of old handoffs whose files are gone.
- Replies, status remarks and prompts that name the file to read need no search.

## Memory Verification

- Auto-memory entries that name a wired hook, registered route, or flag-gated feature must be verified on disk before being relied on for new work. Memory records intent and snapshots; reality is the file system and live config.
- When recommending action based on a memory entry that names a specific function/path/script, grep or stat the target first. "The memory says X exists" is not the same as "X exists now."
