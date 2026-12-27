# CHANGELOG

All notable changes to CAST are documented here. This project adheres to [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## [Unreleased]

## [10.14.0] — 2026-12-27

### Fixed
- **Agents that look at screenshots are now recorded in full.** The SubagentStop hook skipped every transcript over 20 MB, and
  pictures push transcripts well past that. Those runs had no cost, model, token counts, file list or recovered response. The
  limit is now 512 MB, with a time limit for files over 20 MB and a limit of 32 million characters per line. A read that stops
  early records nothing from the transcript, never a partial sum. `scripts/cast-rebuild-agent-cost.py` fills in older rows whose
  transcripts still exist.

### Changed
- **`/redraft` after its first complete run.** A new exit rule: at least two rounds, every blocker and major closed, then one new
  visitor repeats the main tasks on the final build. A size table fixes the number of prototypes, judges, critics and rounds for a
  page, a component or a polish. Writers use a mid-size model by default. Checks that were expensive to fail late moved to the
  first draft.
- `skills/redraft/shoot.mjs` takes `--launch-args=<list>` (six graphics switches) and reports which WebGL renderer was used.

## [10.13.0] — 2026-12-25

### Added
- **The `/redraft` skill** redesigns or polishes one web page or component. It treats the live version as a rough draft: critique,
  working prototypes ranked by blind judges, your pick, then rounds with new critics. It starts only when you type it, and it asks
  before every push, PR, merge and production change. `skills/redraft/shoot.mjs` takes the pictures with the project's own
  Playwright. The later rounds, hardening and release steps have not been used on real work yet; the skill says so.

### Changed
- **Egress notes appear only when a credential is involved.** Every plain `curl` and every MCP server missing from the policy
  used to add a warning to the session. Now only a credential file read, or a network command that names a credential file,
  does. The egress ledger still records the calls it recorded before, except a `Read` whose path is over 4096 characters.
- **`cast ask` finds archived handoffs.** The indexer also reads `resume-prompts/archive/<folder>/*.md`. When a handoff was
  moved, its old entry goes only if a file on disk holds exactly the same text. Re-indexing a file no longer touches the
  entries of another file whose name starts with the same path and a `#`.
- A gate agent that is cut off is resumed, and a cut-off reviewer is then split into smaller reviews. It is never replaced by
  a checklist. `researcher` and reviewers refuse fewer valid requests.
- The `morning-briefing` agent definition no longer bypasses permission prompts; the optional scheduled job still does. The wording
  on task sizing and error routing changed.
- `install.sh` deletes a retired hook script only after the settings merge, and only if `settings.json` no longer names it.
- **Shorter always-loaded rules.** `working-conventions.md` went from 23,474 to 13,592 bytes; history and cost recipes moved to
  `docs/operational-playbook.md`. The Python, shell and TypeScript rules now load only with matching files. Two rules changed
  meaning: GitHub's required checks must pass before a merge, and the "hard-won core" is now defined.

### Removed
- **Four hooks:** `cast-plan-resume-hook.sh` (SessionStart), `cast-task-created-hook.sh`, `cast-teammate-idle-hook.sh` and
  `cast-task-completed-hook.sh`. `teammate_runs` and `swarm_sessions` get no new rows. No table or row was dropped.
- 27 Neon tool names from the ask list. Wildcards in the same list already cover each one, so the prompts stay the same.
- **The managed-agents shim** (`cast-managed-agent.sh`) and the `cast dispatch` command. `cast dispatch` now exits 2 and
  says what to use. `cast eval run` and `cast eval record` now need `--output-file`. LLM judge graders need
  `CAST_EVAL_JUDGE_CMD`; without it they count as skipped or as an error, never as passed or failed.
  The `managed_agent_invocations` table and its rows are kept.
- **The automatic "auto-rule" memories.** `cast-memory-escalation.sh` counted words in code reviews at session end; its notes were never retrieved.
- Two dead settings: the `CAST_ORCHESTRATE_ACTIVE` switch in the post-tool hook, which nothing set, and
  `CLAUDE_CODE_SCRIPT_CAPS=100`, which limited nothing. The config-change guard still flags a project that sets the latter.
- **The `/plan` skill.** Claude Code has its own `/plan`, which enters plan mode. For large multi-agent work, use the
  `planner` agent and `/orchestrate`. The installer deletes `~/.claude/skills/plan`, after backing up the skills folder.

## [10.12.0] — 2026-12-24

### Changed
- **Past work is searched on demand.** A new rule, "Finding Past Work", tells Claude to search session handoffs and memories
  when a request depends on earlier work, and to fall back to `cast ask`.
- This repo's review rule: fix findings that affect correctness or security, and log the rest.

### Removed
- **The automatic memory recall on every prompt.** Measured on 78 real prompts, 16 of the 231 notes it showed were useful, and
  it stayed silent for 1 of the 52 prompts that needed nothing. The UserPromptSubmit hook still logs prompt metadata. The
  router's `retrieve-global` mode is gone. No table was dropped.

## [10.11.0] — 2026-12-23

### Changed
- **Sessions on 1M-context models now auto-compact near 400K tokens instead of 800K.** The shipped
  `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=80` is gone: on those models it replaced Claude Code's own window with 1M. The status
  line percentage counts against the new window. To compact later, start with `claude --autocompact 800k`, or save a window
  per model with `/autocompact`.
- **The compaction guard records instead of blocking.** Any dirty repo with a session in the last 24 hours, even an unrelated
  one, used to stop automatic compaction: the session then ran on uncompacted, and at the context limit the request
  failed. The hook now notes whether the current repo was dirty in `compaction_events.compaction_tier` (`PreCompact`,
  `PreCompact:dirty` or `PreCompact:unknown`). `CAST_EXTRA_PROJECT` and `CAST_PRECOMPACT_DB_TIMEOUT_MS` are gone.
- **`/orchestrate` asks before it runs a plan** the user has not already approved in the session.
- Rules: an agent that reaches its turn limit returns a partial result and can be resumed; Managed Agents are opt-in; the
  journal gets an entry every session; roster dispatches stay unnamed; compaction advice matches the 400K window.
- `email-drafter` returns its draft as text. It never had the Gmail tools its prompt named.

### Fixed
- **A folder name could run as a command.** The SessionStart hook wrote the working directory unquoted into the file that
  the shell loads before each command. Values are now always quoted.
- **CAST read a session id variable that Claude Code never sets.** `CLAUDE_SESSION_ID` is now `CLAUDE_CODE_SESSION_ID`
  throughout, so audit, provenance, acknowledgement and dispatch records written outside a hook payload carry the real
  session.
- **The journal reminder could block repeatedly after 18:00.** It now asks once per session, and again after a day if the
  session is still open.
- `test-runner` reported `BLOCKED` on an all-green BATS run, because its failure count came out as two lines. A run in
  which every test was skipped no longer counts as passed.
- `researcher` was told both to use and not to use web search; the writer agents' report template claimed a code review they
  cannot run; `/plan` left out the `target_branch` field that `/orchestrate` requires.

### Removed
- The `safety` section of `cast-otel-report.py`. Claude Code stopped sending `claude_code.safety_event` in 2.1.312;
  rejected tool calls are the `decision=reject` rows of the `tool_decision` section.

## [10.10.0] — 2026-12-23

### Changed
- **The shipped default model is the `sonnet` alias** instead of the pinned `claude-sonnet-5`, which had fallen two
  releases behind. New Sonnet versions now arrive with Claude Code. To pin one, set `"model"` in a personal settings
  fragment (see `docs/agents/AGENT-ROSTER.md`).
- The shipped top-level `effortLevel` is gone. Claude Code ignores it in user settings for Opus 5.5, Sonnet 5.5,
  Haiku 5.5, Fable 5.2 and newer models, which start at `medium` (Claude Code's model configuration docs, December 2026).
  Use `/effort` to save a level per model.

### Fixed
- **Every install erased the effort levels saved with `/effort`.** `cast-merge-settings.sh` rebuilds `settings.json` from
  fragments only; it now carries over each model's saved `effortLevel` and `autoCompactWindow` from the existing file, and
  the saved values win. Nothing else in the old file is kept, `maxEffortLevel` included, and anything dropped from
  `modelSettings` prints a warning.

### Removed
- **`scripts/cast-recost-agent-runs.py`.** It repriced `agent_runs` rows from their summed token totals, so it could not
  apply per-response pricing and would now overwrite better data. `cast-rebuild-agent-cost.py`, which rebuilds cost from
  transcripts, replaces it. The installer removes the installed copy.

## [10.9.2] — 2026-12-23

### Fixed
- **Subagent tokens and cost were recorded about 2x too high.** Claude Code writes one transcript line per content block
  and repeats the response's usage on each; the SubagentStop hook added every line. Usage is now counted once per
  `message.id`. Existing rows stay inflated until they are rebuilt (see `cast-rebuild-agent-cost.py` below), so do not
  compare cost figures across this version without rebuilding first.
- **Opus 5.6, Sonnet 5.6, Fable 5.2 and Mythos 5.2 had no price entry** and were billed at the $3/$15 default. All four are
  in `config/model-pricing.json`. An unlisted model now takes the price of its undated id, then of the newest listed model
  in its family, before the default; `cast doctor` still reports it.
- **Haiku 5.5 requests over 100,000 prompt tokens were priced at the base rate** instead of the 5x long-prompt rate. Cost
  is now computed per API response, which also prices runs that change model part-way.
- **Odd transcript data could drop a run's tokens and cost.** Malformed token values count as 0, lines that are not JSON
  objects are skipped, totals are kept within SQLite's integer range, and model ids are cleaned and capped at 128
  characters.
- **`cast doctor` missed the renamed usage-limit message.** Claude Code 2.1.312 calls the session limit the "5-hour limit";
  agents stopped by it were filed under another cause. Both forms are recognized.

### Added
- **`scripts/cast-rebuild-agent-cost.py`** recomputes the tokens and cost of existing `agent_runs` rows from the original
  transcripts. It previews by default. `--apply` requires a verified backup, writes an undo file, updates in one
  transaction and reads the rows back; `--undo FILE` restores agents whose rows still hold the rebuilt values. Agents that
  may still be active are skipped, and rows without a transcript are left as they are and counted. Afterwards run
  `scripts/cast-db-rollup.py` to refresh the daily totals.
- `scripts/cast_usage_cost.py`: the price lookup and per-response cost logic shared by the hook and the tools above.

### Changed
- `cast-recost-agent-runs.py` skips models with a long-prompt rate, because it only has per-row totals. Do not run it with
  `--apply` after a rebuild: it reprices a whole row at one model.

## [10.9.1] — 2026-11-22

### Security
- **Session-start resume injection could pick up another repo's handoff.** `cast-resume-inject-hook.sh` matched
  hand-written handoffs by filename prefix, so a repo named `cast` (or a clone named after the prefix of a real repo)
  received `cast-desktop` handoffs in its context. A handoff whose frontmatter has `repo:` is now injected only when it
  equals the repo name exactly; without `repo:`, a file that matches a longer known repo name (from `*-auto.md` files
  and other handoffs' `repo:` lines) is skipped. `repo:` values follow YAML comment and quoting rules
  (`repo: "cast" # note` is `cast`; a blank or comment-only value matches nothing). Limit: a handoff without `repo:` for
  a repo that has no auto file and no `repo:` handoff can still match a shorter-named repo, so give hand-written
  handoffs a `repo:` line.
- **A FIFO in `~/.claude/resume-prompts/` could hang session start.** Handoff files are now opened non-blocking and read
  only if they are regular files, which also closes an older race where the chosen file was checked with `-f` and then
  read with `cat`. Only regular files can be selected (symlinks, FIFOs and other special files can no longer hide an
  older valid handoff), and names containing a tab, a newline or invalid UTF-8 are skipped.
- **Smaller hardening in the same hook.** The injected body is capped at 64 KiB with a visible truncation note; an
  unreadable or empty chosen handoff is logged to `hook-errors.log` instead of failing silently; every log line is
  reduced to printable ASCII and capped at 1024 bytes; the `systemMessage` banner strips control and line-separator
  characters, as the session title already did; a tab in `$HOME` no longer truncates the handoff path; invalid UTF-8
  inside a handoff is replaced with U+FFFD.

### Fixed
- **Resume handoffs over 128 KiB were silently not injected on Linux.** `cast-resume-inject-hook.sh` passed the handoff
  body to Python in the `CAST_RI_BODY` environment variable, which hits Linux's 128 KiB per-string limit (E2BIG). The
  body now goes over a pipe, as the other hooks' payloads did in 10.9.0.
- **Git-guard tests failed on a busy machine.** The perf tests' tripwire was wall-clock time, and the review-gate tests
  left the guard's wall-clock budgets uncontrolled, so a healthy guard failed them under heavy CPU load. The tripwire
  now counts CPU time (with a 60 s wall-clock net for real hangs), the review-gate tests pin the budgets except the
  ones that test them, and the perf tests start no real `git` processes. Test-only; the guard is unchanged.
- **The review gate said "no matching code-reviewer approval" when the real problem was elsewhere.** When the gate ran
  out of time under load, could not verify the commit command's shape, or could not read git or its database, the BLOCK
  still told you to run `code-reviewer`. The message now names the actual cause and its remedy (retry, use the
  documented commit shape, or the gate error). A real reviewer block or missing review is always named first, with the
  unchanged message. Reasons and errors in the message are stripped of control characters. Every commit the gate
  blocked before is still blocked; only the text changed.

### Changed
- **The resume-inject hook starts Python once instead of twice.** Choosing, reading and formatting the handoff now
  happen in one new script, `scripts/cast-resume-inject.py`, called from a much smaller
  `cast-resume-inject-hook.sh`. Output is unchanged. If the `.py` is missing, the hook does nothing, as before.
  `install.sh` deploys the new file like every other `scripts/*.py`; reinstall to get it.

## [10.9.0] — 2026-11-22

**Upgrading:** run `bash install.sh`, then `cast rules sync --apply` so `~/.claude/rules/` picks up the rewritten
`python.md`, `working-conventions.md` and `tests.md`. To give the commit agent a personal default trailer, set
`co_author_trailer` in `~/.claude/cast.json` (it accepts a `{model}` placeholder).

### Fixed
- **Large hook payloads were silently dropped on Linux.** Ten hooks passed the JSON payload in the `CAST_INPUT`
  environment variable. Linux caps one env string at 128 KiB, so a long prompt, tool error or compaction payload made
  exec fail with E2BIG and the record was lost (macOS fails the same way above ~1 MiB of total environment). Hooks now
  read the payload from stdin, or from fd 3 where a heredoc holds stdin; no script reads or sets `CAST_INPUT`.
  Regression tests feed 1.5 MiB payloads to the tool-failure, user-prompt and precompact hooks.
- **A repo name could forge the resume-distillate fence.** The SessionStart resume hook put the raw repo directory name
  inside the trust-fence header, so a directory named like an opening tag could fake the fence. The header and the
  session title now use a copy limited to `[A-Za-z0-9._-]`; file lookup still uses the raw name.
- **Retiring Haiku 4.5 pins.** `cast-batch-dispatch.sh` and `cast-managed-agent.sh` default to `claude-haiku-5-5`, and
  `cast-upgrade-score.sh` uses the CLI's `haiku` alias.
- **The push agent could push a work repo.** It now stops with BLOCKED for `repo_class: work`, for a bitbucket.org
  origin with no repo_class, and when `.claude/cast.json` cannot be parsed; no flag overrides this. The planner no
  longer schedules a push batch for work repos.
- **Agent response caps conflicted with required output.** Each agent's cap now covers prose and findings only; the
  Status line, Handoff block, Work Log, Facts block and `json status` block are exempt and must not be trimmed.
- **commit.md asked for the "no approval record" WARN in the commit body**, contradicting working-conventions; it now
  stays in the agent's output. debugger gains `Write` so it can create the regression tests it is asked to write.

### Added
- **User-level commit trailer.** In personal repos without a repo-specific `co_author_trailer`, the commit agent falls
  back to `co_author_trailer` in `~/.claude/cast.json` (`"none"` omits it; `{model}` takes the session model named in
  the dispatch, never the agent's own). Work-repo omit rules still win.

### Changed
- **Prompt cleanup from Claude Code's prompt audit.** Agent and skill files lose incident history, frozen numbers,
  author notes, the speculative Advisor Tool sections, "haiku 4.5" pins and fixed read/batch caps; `/cast-audit` loses
  its unshipped scheduling sections; laconic's default level now defers to the output-style rules. rules-core drops
  its `MANDATORY:` and `HARD RULE (added <date>)` labels and the POLICY CHANGE banner without changing any rule, and
  the python rule now says to pass hook payloads on stdin or fd 3, never in an env var.

## [10.8.0] — 2026-11-20

**Upgrading:** run `bash install.sh`. Every `managed-settings.d` fragment shipped in the repo is now overwritten on
reinstall (a differing copy is backed up at mode 600), so hand edits to any shipped fragment (`00-env.json` through
`61-sandbox.json`) are reverted; keep personal overrides in a fragment that sorts last, such as
`90-personal-defaults.json`. The reinstall also removes the retired `cast-exec.sh`, the retired commands and skills,
and the old `commands/doctor.md`. CAST's health-check command is now `/cast-doctor`; `/doctor` is Claude Code's own.

### Fixed
- **Cost reports counted resumed subagents more than once.** A `SendMessage`-resumed subagent keeps its `agent_id`,
  and each leg gets its own `agent_runs` row, but every row stored the whole transcript's usage. Measured on a cast.db
  copy since 2026-10-01: `SUM(cost_usd)` read $5,924 against $3,506 when each agent is counted once, so cost reports
  and the budget check ran $2,418 (69%) above the true total. Each row now stores its own leg (the transcript total
  minus the earlier legs' sums, clamped at 0). History is not rewritten, so cost figures recorded before this release
  still carry the overcount. (#452)
- **Task tools were missing for `/orchestrate`.** Claude Code 2.1.233/2.1.268 stopped offering TaskCreate, TaskUpdate,
  TaskList and TodoWrite unless `CLAUDE_CODE_ENABLE_TODO_TOOLS=1` is set; `managed-settings.d` now sets it. The no-op
  `CLAUDE_CODE_MAX_SUBAGENTS_PER_SESSION` cap is dropped. (#452)
- **Memory recall ran on slash-command prompts.** Since Claude Code 2.1.299 `UserPromptSubmit` receives the unexpanded
  command text; the recall hook now skips command-shaped prompts. (#452)
- **Repo settings fragment changes never reached the live machine.** install.sh skipped existing fragments and only
  reported drift, so #452's env change never reached the live machine.
- **Agents were told to dispatch agents they cannot reach.** backend-writer, frontend-writer, debugger,
  bash-specialist, researcher, test-runner, release-notes, docs and commit instructed self-dispatch of code-reviewer,
  commit, push, planner or debugger, which subagents cannot do (no Agent tool at the spawn depth, background agents,
  a dispatcher-pinned index for commits). Read literally, `/orchestrate` then skipped the review gate. Agents now
  report a `## Recommended Next Agents` section and stop, and `/orchestrate` Step 4 runs an explicit review gate
  before a batch is marked complete. report-writer also loses its unused Agent tool. Found by Claude Code's
  built-in prompt audit.
- **Instruction files stated facts the repo contradicts**, among them researcher's knowledge cutoff, bash-specialist's
  guard recipe (the guard is `cast-git-guard.py`, the live hook `cast-pretool-dispatch.py`), `/orchestrate`'s expired
  2026-06-03 branch cutover (`target_branch` is now required), `/cast`'s agent count, skills `/morning` named that do
  not exist, and two rules-core facts (agent model counts, BATS helper path).

### Added
- **`scripts/cast-otel-report.py`**, a read-only report over the stored OTel events: tool decisions by permission mode,
  classifier verdict and decision; the 5-minute/1-hour cache-write split per day; hook output sizes and outputs
  persisted to file; workflow cost by `workflow.run_id`. `--json` always emits valid JSON. Claude Code 2.1.311 exports
  no `safety_event` on the logs pipeline here, so the report shows the reject count as a proxy.
- **Model switches are recorded.** A `PostModelSwitch` hook writes a `model_switch` row to `routing_events` (from and
  to model, source). It is async, fails open and never prints.
- **Sessions are named after their handoff.** The resume-inject hook sets `sessionTitle` to `<repo>: <handoff>` when it
  injects a hand-written handoff on a fresh startup; never on resume, clear or compact.

### Changed
- `commit` and `test-runner` run with `omitClaudeMd: true`; both carry their own safety rules.
- `!` command output stays context-only (`respondToBashCommands: false`).
- `/doctor` is renamed `/cast-doctor`. The `cast doctor` CLI is unchanged.
- The SessionStart hook no longer carries dead OTel wiring; OTel is configured by `cast-otel.sh`. (#452)

### Removed
- `cast exec` (never used): `cast exec` now exits 2 and points at `/orchestrate`. The repo-wide no-`--bare` guard test
  is kept as `tests/cast-no-bare.bats`.
- Commands `/feature`, `/secure` and `/test`, and skills `careful-mode`, `freeze-mode` and `wizard`, which
  `/skill-doctor` showed never used, and `ship` (one use in 151 days).
- The `/laconic`, `/merge`, `/orchestrate` and `/plan` command wrappers, which duplicated same-name skills; the
  skills stay invocable.

## [10.7.0] — 2026-10-30

**Upgrading:** run `bash install.sh`. It applies migration 039 (`cast-migrate.py --confirm`; `cast-db-init.sh` also
self-heals the two new columns) and delivers the new commit-agent instructions, so commit dispatches change. After the
upgrade the guard writes a decision row for each commit-agent commit that has a hook cwd and budget left, and
SubagentStart snapshots up to 32 worktrees
within its 2 s deadline.

### Fixed
- **The review-gate recorder never saw sibling worktrees.** Snapshots covered only the git toplevel of the session's
  cwd, so a review of a linked worktree (`git worktree add`) recorded nothing, and the clean main checkout produced
  "APPROVE not recorded: nothing stable" or a repo-wide BLOCK. In the WARN week, 344 of 389 gate decisions (88%) would
  have blocked. SubagentStart now snapshots every linked worktree: cwd first, then by index recency, at most 32,
  within the 2 s deadline. At SubagentStop:
  - an APPROVE binds only the worktrees the reviewer opened files in, taken from Read, Grep and Glob inputs in its
    transcript, with the cwd root as the fallback;
  - a BLOCKED verdict binds every candidate worktree when the transcript is unreadable or shows no such reads;
  - same-repo worktrees created during the review get stop-only BLOCK rows;
  - if that discovery is incomplete, the default repo also gets a repo-wide BLOCK.
- **A BLOCK on a clean tree became a repo-wide BLOCK.** When both snapshots exist and neither has a dirty file, a
  BLOCKED verdict now records nothing. With one snapshot missing, a BLOCKED verdict records a file-scoped row over that
  snapshot's dirty files. It degrades to a repo-scope BLOCK only when that set is empty or the write fails.
- **A BLOCK was permanent.** After a BLOCK, a fix and a re-review, every file the fix did not touch stayed blocked:
  306 of 917 blocked blobs were later approved unchanged. A BLOCK by reviewer type T on a blob is now cleared by a
  type-T APPROVE of the same blob that started after the BLOCK ended. APPROVE rows with implausible timestamps are
  ignored. A security BLOCK still needs a security APPROVE.
- **`cast review-gate` could print OK when the gate errored.** With `CAST_UNREVIEWED_OK` set, a spent budget or an
  unavailable DB still printed `review-gate OK`. A would-block line now reads WARN and carries `; error=<name>`
  (`budget`, `db-unavailable`). An unavailable DB without a hatch, which used to print OK, now prints WARN too. A
  git-diff failure or an internal exception prints `review-gate: error (<reason>)` instead.
- **The off-machine overlay backup has logged a failure on every run since 2026-08-22.** A secret-scan abort ran plain
  `git reset`, which left the mirror clone dirty, so every later `git pull --rebase` refused. `cast-overlay-sync.sh`
  now:
  - refuses an empty HOME;
  - unsets `GIT_DIR`, `GIT_WORK_TREE`, `GIT_INDEX_FILE`, `GIT_COMMON_DIR`, `GIT_OBJECT_DIRECTORY` and
    `GIT_ALTERNATE_OBJECT_DIRECTORIES`;
  - on an existing clone, checks before any git write that the clone is its own toplevel and that origin matches
    `CAST_OVERLAY_REPO` after URL normalisation. On a first run, `gh repo create` and the initial clone run before that
    check;
  - restores a dirty mirror with a gated `git reset --hard HEAD` before pulling, after a secret abort, and after a dry
    run. Untracked files are kept.
- **`cast doctor` showed a false `[ERR] TEAMMATE_CUSTOM_TYPE`.** Built-in teammates such as `general-purpose` never
  carry `customAgentType`, so a general-purpose fan-out tripped the check. It now judges only roster teammates.
  `finished` and `launchedWithDefaults` are known sidecar keys.

### Changed
- **The review gate runs inside the PreToolUse git guard (WARN).** On every commit made through the commit-agent hatch,
  the guard evaluates the staged content in-process and writes a `review_gate_decisions` row with `source='guard'`. It
  skips the row when the hook payload has no cwd, or when 0.05 s or less of budget remains; a spent gate budget
  writes an `error=budget` row. It never blocks in this release.
  - Inputs are fixed: the home directory comes from the passwd entry, and the DB and gate module sit at fixed paths.
    `HOME`, `CAST_DB_PATH` and `CAST_UNREVIEWED_OK` are not read from the environment; the hatch comes from the
    command's own leading assignment.
  - Commands the index check cannot vouch for are logged as unverifiable. That covers shell expansion characters,
    globs, quoted assignments, pipelines, multi-line commands, a commit that is not the first segment, pathspecs,
    options outside an allowlist such as `-a` and `--no-verify`, and redirects into `.git` or `~/.claude`. A test
    compares the parsed tokens with real bash argv, and with zsh argv when zsh is installed.
  - The gate's budget is 2 s from its own start, and never more than 4 s from guard entry, which keeps it below the
    dispatcher's 5 s timeout.
- **The commit agent no longer runs `cast review-gate`.** It must commit with
  `CAST_COMMIT_AGENT=1 git [-C <repo-root>] commit -F <msg-file>` as the first command segment. A docs-only or
  release-stamp commit adds `CAST_UNREVIEWED_OK=<one-word-reason>`.
- **Approvals bind the git file mode.** Migration 039 adds `review_snapshot_files.mode` and
  `review_gate_decisions.source`, and an APPROVE must match the staged mode. Rows written before 039 carry no mode, so
  they no longer approve a staged file with content. A staged deletion still matches a pre-039 deletion row, because
  the deletion check skips the mode.
- **The plugin/ and cast-stats.json exemption requires CAST's root commit.** File presence alone no longer makes a
  repository "CAST".
- **The gate's `evaluate()` fails closed.** Any error other than not-a-repo returns `would_block=1`.

### Added
- **`cast doctor` reports overlay freshness.** When the overlay log exists, a new `Overlay:` line warns if no
  successful sync is logged, or if the last one is older than `CAST_OVERLAY_MAX_AGE_HOURS` (default 72). It shows the
  newest error with non-printable characters replaced by `?`, cut to 120 characters.

## [10.6.1] — 2026-10-15

### Fixed
- **The review gate never ran from the commit agent.** v10.6.0 told the commit agent to run
  `python3 -I -E -s ~/.claude/scripts/cast-review-gate.py`. The PreToolUse protected-write guard blocks that command,
  so commits made by the agent wrote no `review_gate_decisions` row. A new `cast review-gate` subcommand runs the
  installed gate with `python3 -I -E -s` and passes `CAST_UNREVIEWED_OK` through; it ignores `CAST_SCRIPTS_DIR`, and
  prints a "not run" line and exits 0 when the script is missing. The commit agent now calls `cast review-gate`, which
  exists once the Homebrew `cast` is upgraded to this release; until then the agent records the gate as not run. The
  guard is unchanged. The gate is still WARN-only.
- **The SubagentStop hook could overrun its 15 s timeout.** Each git call in the full pass waited up to its own 5 s, so
  a hung git could get the hook killed before a reviewer's verdict was recorded. The full pass now has a 12 s budget:
  a stage that would start after it is skipped and logged, and git calls and the redaction subprocess fallback get
  only the time left. SQLite waits inside a running stage are not clamped, so the budget is not a hard cap. The
  review-record stage now runs right after the first two stages and is exempt from the skip, as is the final stage
  that emits the wrapper's tail block. With no time left the review-record stage skips git and still records a BLOCKED
  verdict, from the start snapshot's files when that snapshot lists any, otherwise as a repo-wide block row (or a
  review-unrecorded marker if that row's database write also fails); an APPROVE is not recorded in that case.
- **`cast doctor` reported `SIDECAR_NEW_KEYS: isFork`.** Claude Code now writes `"isFork": true` in fork subagent
  sidecars; the internals canary lists it as a known key.

### Changed
- **`cast-db-prune.py` prunes the review-gate tables.** At `CAST_DB_PRUNE_DAYS` (default 90) or `--days`, it deletes
  APPROVE rows from `review_snapshots` together with their `review_snapshot_files` rows (children first, in one
  transaction), and `review_gate_decisions` rows older than the same retention window. BLOCKED snapshots are kept: a
  recorded BLOCKED on a path and blob outranks an APPROVE for that same path and blob, so pruning one could turn a
  blocked file into an approved one. Pruning an old APPROVE can bring back an older repo-wide block that it had
  cleared; that errs toward blocking. The backup and rollup gates still run first.

## [10.6.0] — 2026-10-15

### Added
- **Reviewer runs now record what they reviewed.** Nothing tied a review to the code it covered: the commit approval
  gate accepted a same-session reviewer run from a finished-status `agent_runs` row, without checking the reviewer's
  decision. For `code-reviewer` and `security` runs, the SubagentStart hook snapshots the repo's dirty set (each path
  with its raw working-tree blob, deletions as `DELETED`), and the SubagentStop hook snapshots it again and parses the
  reviewer's final `Status:` and `Verdict:` lines (`review_snapshots` and `review_snapshot_files`, migration 037). An
  APPROVE records only the paths whose blob was unchanged between the two snapshots; a BLOCKED verdict records every
  regular-file and symlink path in the dirty set that either snapshot saw. Snapshots cover the dirty set only, so
  clean tracked files the reviewer read are not recorded. The verdict parser is default-deny: anything other than one
  strict `Verdict: APPROVE` next to a passing `Status:` line near the end of the report reads as BLOCKED. If a BLOCKED
  verdict cannot be recorded per file, a repo-wide block row or a side marker under
  `~/.claude/cast-state/review-unrecorded/` keeps it from being lost. A run whose roster identity cannot be verified
  records nothing. Reviewer identity is verified against the roster type Claude Code records in the subagent's
  sidecar; the dispatch name is only a pre-filter.
- **`code-reviewer` and `security` end their report with the `Status:` line and then exactly `Verdict: APPROVE` or
  `Verdict: BLOCKED`,** so the parser can read the verdict without parsing Markdown.
- **A commit-time review gate, in WARN mode.** `scripts/cast-review-gate.py` checks every staged path: its staged blob
  must equal its raw working-tree hash and match a `code-reviewer` APPROVE recorded for that repo, path and blob. A
  recorded BLOCKED from either reviewer on the same blob wins over an APPROVE. A repo-wide block (a degraded BLOCKED
  row or an unrecorded-review marker) holds until a later file-scoped review of that repo is recorded by either
  reviewer. Staged submodule pointers count as unreviewed. `plugin/` and `cast-stats.json` count as derived, and are
  not reviewed, in a repo that contains `agents/core/commit.md` and `scripts/cast_review_snapshot.py` (file presence
  only, not a trust check). A `security` APPROVE never stands in for the `code-reviewer` APPROVE.
  `CAST_UNREVIEWED_OK=<reason>` marks unreviewed paths as hatched (never blocked ones) and is recorded in `ack_events`
  (best-effort, only when it hatches at least one path). The gate prints one line and writes one
  `review_gate_decisions` row (migration 038) when the decision database is reachable. The commit agent runs it before
  each commit it makes and copies the line into its Work Log; a commit made outside the agent is not checked. Nothing
  blocks in this release; enforcement is a separate, later change.

### Removed
- **The session fallback of the commit approval gate.** `cast_check_approvals` approved a reviewer from a same-session
  `agent_runs` row that was fresh (`CAST_APPROVAL_WINDOW_MIN`) and not on a different branch (the branch check applied
  only when both branch names were known), with a DONE, DONE_WITH_CONCERNS or completed run status, but that status is
  the run's, not the reviewer's verdict. Its sticky rejection goes with it: a same-session BLOCKED `agent_runs` row
  now gives exit 1 (missing), not exit 2. Approvals now come only from a task's recorded review state; with no
  `task_id` the commit agent takes its WARN path and the review gate above records the result.
  `CAST_APPROVAL_WINDOW_MIN` is no longer read. `tests/cast-events-window-clamp.bats` is gone: its two cast-push
  audit-log tests moved to `tests/cast-push.bats`, and its other 14 tested the removed fallback and were deleted.
  `tests/cast-events.bats` drops 15 Tier 2 tests (7 `fallback:`, 8 `sticky:`) and gains 3 that pin the retirement; its
  Tier 1 `CAST_REVIEW_BLOCK_OK` tests remain.

## [10.5.1] — 2026-10-15

### Fixed
- **The nightly memory verifiers no longer resolve refs against `/`.** `cast-maintenance.sh` runs both verifiers under
  launchd, whose working directory is the filesystem root. `cast-verify-memories.py --apply` and the staleness sweep's
  `cast_memory_verifier.py` resolved a memory's relative refs against that directory, so a ref such as `etc/hosts`
  counted as present: the first bumped `verified_at`, the second skipped the confidence penalty. Both now skip the
  working-directory candidate when it is `/`. In `cast-verify-memories.py` the "as-given" step checks only absolute
  and `~` refs (relative ones go through the explicit working-directory root, so from a non-root directory a relative
  ref can now resolve under an earlier root and report a different root label; the verdict is the same), and the
  memory-file-dir root is made absolute, so a relative `--base-dir` cannot reintroduce the same lookup.
- **BATS fixtures no longer inherit git's hook environment.** When the suite runs from a git hook (the opt-in
  pre-push BATS gate goes through `tests/run.sh`), an inherited `GIT_DIR` and related variables override where a
  fixture's `git` commands look, so they can act on the outer repository instead of the fixture. `tests/run.sh` clears `GIT_DIR`, `GIT_WORK_TREE`, `GIT_INDEX_FILE`, `GIT_PREFIX`, `GIT_OBJECT_DIRECTORY`,
  `GIT_COMMON_DIR`, `GIT_ALTERNATE_OBJECT_DIRECTORIES`, `GIT_CONFIG_PARAMETERS` and `GIT_CONFIG_COUNT` once, before any
  test file runs.
- **Performance tests bound CPU time, with a wall-clock hang ceiling.** Their bounds were wall-clock, so load on a
  shared runner failed them while the code was fine: `install-integrity.bats` failed `bats-macos` on `main` after
  v10.4.1 (integrity checker 1611 ms against a 1500 ms bound; the same tree passed on the PR branch). Pure performance
  bounds in the integrity, git-guard, config-change, policy, protected-write and workflow-lint tests now measure CPU
  time including child processes, with the numbers unchanged, and each also asserts wall time under five times the
  bound so a regression that waits still fails; the exception is the protected-write test, which measures inside a
  child process and keeps its 60 s subprocess timeout as the wall guard. The
  health hook's end-to-end bound stays wall-clock because it guards user-facing latency, and tests that prove a
  timeout or kill fired, and the SIGALRM tripwires, are unchanged.

## [10.5.0] — 2026-10-15

### Removed
- **The SessionEnd session distiller and `cast memory review`.** The distiller extracted candidate memories from each
  session transcript into per-project `memory/_pending/` queues for review in the `cast memory review` TUI. Only the
  review TUI promoted candidates (`cast doctor` and the morning briefing just counted or listed them), and the review
  never happened: on 2026-10-15 the queues held 2228 candidate files across 32 projects, and `cast doctor` flagged the
  backlog on every run. Removed: `cast-session-distiller.py` and its block in `cast-session-end.sh`,
  `cast-memory-review.sh` with the `cast memory review` subcommand, the doctor "Pending memory review" check, the
  morning-briefing step that listed the queue, their tests, and their plugin copies. `cast memory review` now reports
  an unknown subcommand. `install.sh` removes the two retired scripts from `~/.claude/scripts/` on the next install.
  The existing `_pending/` queues are not touched by this release; each candidate file still names
  `cast memory review` in its header.

## [10.4.1] — 2026-10-14

### Fixed
- **A mid-run message no longer leaves a duplicate `agent_runs` row.** Claude Code fires `SubagentStart` again when a
  running agent is messaged, but fires one `SubagentStop`, so the start hook left a second `running` row that the
  reaper later marked `abandoned`. Over the 30 days to 2026-10-14, 125 of 254 abandoned rows duplicated a run that had
  finished, and `cast doctor` counted them as runs that stopped without a Status. The start hook now skips the insert
  while the `agent_id` already has a `running` row. If the reaper marks a resumed agent's row `abandoned` before its
  stop arrives, the stop reopens that agent's latest row only (compare-and-set, `duration_ms` cleared); an older row
  is never rewritten. A reopened row gets a NULL `duration_ms` and is left out of the slow-agent p95. The reaper's own
  flip is compare-and-set too, so a row closed between its read and its update stays closed.
- **Three `cast doctor` false positives.** The `tool_call_failures` line warned on any count; 78% of the 543 rows in
  the 7 days to 2026-10-14 (as measured that day) were ordinary Bash non-zero exits, so the line is now informational
  with a bash-exit / other breakdown. The orphaned-session check flagged transcripts that end in a normal `system`
  `turn_duration` or `away_summary` entry; all 7 live flags were of this kind. The claimed-work verifier wrote
  hallucination rows for read-only reviewers that list the files they reviewed (50 of the 69 flags `cast doctor`
  showed on 2026-10-14); it now skips an agent whose installed definition (`~/.claude/agents/<name>.md` only) grants
  none of Write, Edit, MultiEdit or NotebookEdit, and any `tools:` line it cannot parse strictly falls back to
  verification. The skip keys on the dispatch name, and a read-only agent that holds Bash can still create files, so
  those claims go unverified.
- **Stale memories are re-verified nightly.** The re-verifier existed but nothing ran it, so the stale count only
  grew. `cast-maintenance.sh` (daily, 03:47) now runs `cast-verify-memories.py --apply`, which bumps `verified_at`
  only for memories whose every cited path still resolves, and sets a `verified_by: cast-verify-memories.py
  (refs-resolved)` line in their frontmatter. Because it now runs unattended outside the sandbox: the only git call
  left is `ls-files` through `cast_git_safe`; the history lookup that classified refs to deleted files as RETIRED is
  removed (a planted repo config could run a program through `git log`), so those refs report as REF-BROKEN; a path
  still in the index but deleted from disk no longer counts as resolved, and when a memory's project directory cannot
  be decoded, a git-tracked match no longer falls back to the current directory's repo; files are read and written
  byte-exact (strict UTF-8, CRLF and file mode kept, frontmatter with any other line boundary skipped); and a file
  edited during the run is skipped rather than overwritten (a narrow window between the final re-read and the replace
  remains).
- **`/deep-research` runs again.** The Workflow stage-model guard denied it because each stage's model reaches
  `agent()` through a spread. The three helper calls carry `cast-lint: inherit-model` opt-outs, and the helper now
  throws when a caller omits `opts.model`; direct `agent()` calls still rely on the stage-model lint.

### Changed
- **Reviewers put the verdict on its own line.** `code-reviewer` wrote its verdict into the Handoff `status` field
  (`APPROVE`, `CHANGES_REQUESTED`), which the handoff parser rejects: 13 of 26 protocol violations in the 7 days to
  2026-10-14. `code-reviewer` and `security` now carry a `Verdict: APPROVE | BLOCKED` line in the Completion Report,
  directly after `Status:`, and a `BLOCKED` verdict requires `Status: BLOCKED`, because the commit gate reads only the
  Status line.

## [10.4.0] — 2026-10-14

### Removed
- **`CAST_DB_URL` is retired; `CAST_DB_PATH` is the only way to point CAST at a database.** The variable was only
  honoured when it held a `sqlite:///<path>` URL (other values were silently ignored), nothing in code or config set
  it (one doc example did; now removed), and apart from the prompt hook (through `cast_db`, since 10.3.2) the shell
  writers never read it, so setting it split the record across two databases. `cast_db._get_db_path` now raises
  `ValueError` ("CAST_DB_URL was retired in v10.4.0; set CAST_DB_PATH to the database file instead.") whenever it is
  non-empty, even alongside a valid `CAST_DB_PATH`; the never-raise wrappers (`db_write`, `db_query`, `db_execute`)
  log the refusal and write nothing, and `cast-ask-query` exits 1 with the same message. The ten scripts that carry
  their own copy of the resolver (`cast-memory-consolidate`, `-embed`, `-dream`, `-dream-review`, `-dream-promote`,
  `-validate`, `cast-migrate`, `cast-ledger`, `cast-record-review`, `cast-provenance-chain`) refuse it the same way,
  after any explicit `--db` override (`cast-migrate` has no `--db` flag and always refuses), so a stale value exits 1
  before any database is opened instead of falling through to the live one (`cast-memory-embed` resolves the path
  only under `--backfill`). `cast-provenance-chain append` stays non-fatal (it reports the error and exits 0 without
  writing). The prompt hook skips its `routing_events` row and logs the refusal. The hook validators still run hooks
  under `env -i` with an allowlist, so the variable never reaches the hooks they test.

### Fixed
- **The producer-contract check runs in pre-commit, not only in CI.** It pins writer line numbers in
  `config/producer-contract.json`, so an edit above a writer line passed locally and failed CI (#438). The installed
  pre-commit hook now runs `cast-producer-contract-check.py` as a blocking self-lint, skipped when a repo has no
  contract; `CAST_SKIP_SELF_LINTS=1` also skips it. The
  checker reads the repo from `CAST_REPO_ROOT` when set (it must be an absolute, existing directory, else exit 1),
  which is how the installed hook passes it. A writer path that is absolute or resolves outside the repo root
  (including through a symlink) is reported and never read; a non-string or unresolvable writer (for example one
  containing a NUL byte) is reported instead of crashing the check.

## [10.3.2] — 2026-10-13

### Fixed
- **The prompt hook resolves its DB through `cast_db`, like the Python writers (`scripts/cast-user-prompt-hook.sh`).**
  It read `CAST_DB_PATH` only, so with `CAST_DB_URL` set its `routing_events` rows went to a different database. When
  either variable is present it now calls `cast_db` (a `sqlite:///` `CAST_DB_URL` wins over `CAST_DB_PATH`, always
  validated). An empty `CAST_DB_PATH` is no longer treated as unset: it resolves to the working directory, which the
  allowlist normally refuses, so the row is skipped rather than written to the default DB. A refusal logs the variable
  name and the exception class, never the path or the prompt. The shell writers still read only `CAST_DB_PATH`.
- **`cast integrity` reports a new install's missing snapshot as INFO, like `cast doctor`**, and counts it as INFO, not
  WARN, in its summary line. The cast.db age logic moved unchanged into one helper, `_cast_db_age_hours`, which both
  commands use.
- **install.sh: three Lows from the v10.3 security review.** RunAtLoad detection no longer pipes PlistBuddy into
  `grep -q` under pipefail (a SIGPIPE could flip it); it compares the captured value to `true` exactly (no test: the
  PlistBuddy path has no seam). The PATH note no longer fires when `PATH` holds `~/.local/bin/` with a trailing slash.
  The UNMANAGED-file scan reads `find -H … -print0` with a NUL read, so a newline in a filename no longer splits into
  bogus names, and such a name always warns.
- **Test isolation (`tests/helpers/setup.bash`).** `setup_temp_home` clears an inherited `CAST_DB_PATH` and
  `CAST_DB_URL`, so a value from the calling shell does not reach hooks under test (a test that sets one explicitly
  still uses it). `teardown_temp_home` strips trailing slashes once, requires both the raw and the resolved path to be
  under a temp root, compares the real home in both forms, and refuses a HOME that is a symlink, so the path it deletes
  is the path it checked.

### Changed
- `rules-core/working-conventions.md`: commit dispatches are described as pre-staged by the dispatching session, which
  pins the staged diff with `git diff --cached | shasum -a 256`; the commit agent stages nothing and stops on a mismatch.

## [10.3.1] — 2026-10-13

### Fixed
- **Resume prompts no longer carry other repos' agent notes (`scripts/cast-resume-scaffold.py`).** §4 "Surfaced — NOT
  fixed" selected DONE_WITH_CONCERNS `agent_runs` rows by branch name only, and the `unknown`-branch fallback had no
  filter at all. Every repo has a `main`, so one repo's resume could carry another repo's agent responses. The query
  now joins `sessions` and keeps only runs whose session `project_root` is the repo root or a path under it
  (subdirectories, `.claude/worktrees/<x>`), on both paths. Runs with no `sessions` row are left out. Known limits: a
  session started inside a nested repo under this one still matches, and a cwd reached through a symlink of the repo
  root does not (omission only).

## [10.3.0] — 2026-10-13

### Added
- **Install integrity alarm (U6d, `scripts/cast-install-integrity.py`).** `install.sh` writes
  `~/.claude/install-manifest.sha256` (sha256 + mode of every deployed hook, script and config file).
  The SessionStart health hook checks it FIRST and `cast doctor` checks it in full. It alarms on a changed
  or deleted file, an unlisted file in a protected dir, a `core.hooksPath` that is not what install set or
  a config-based `hook.*` command (repo or other worktrees), interpreter env overrides (`PYTHONPATH`, `PYTHONSTARTUP`, `PYTHONPYCACHEPREFIX`,
  `PYTHONHOME`, `PYTHONUSERBASE`, `PYTHONEXECUTABLE`, `PYTHONINSPECT`), and any bytecode cache (default
  `__pycache__` or the Apple `pycache_prefix`, including a symlinked or non-regular one) that does not
  match its source. SessionStart verifies bytecode incrementally against a snapshot in
  `~/.claude/cast-state` (dir_fd writes, key includes ctime + inode, rotating start so no cache starves)
  and says SKIPPED loudly when it had no time; doctor ignores the snapshot. Children run from a trusted
  interpreter, never `sys.executable`; the hook reads the checker bounded and without following symlinks.
  A cache Python would reject (a timestamp header that no longer matches the source) is told apart from
  a forged one: `install.sh` now purges every cache of the deployed scripts after deploying, in
  `__pycache__` and in each interpreter's `pycache_prefix` (`cast-install-integrity.py --purge-caches`;
  unlink only, no symlink followed), so a stale cache found later alarms as `pyc-stale`. A hash-based
  cache with a wrong hash alarms as forged (Python can be told to load it unchecked).
  The Edit tool is now denied on `~/.claude/cast-state`, the manifest and
  `~/Library/{Caches/com.apple.python,Python,LaunchAgents}`. Accepted residuals: a forged snapshot hides
  a forged cache from SessionStart (not doctor) only if `cast-state` is writable, which the Bash write
  guard and the Edit deny now prevent; the checker attests itself; Homebrew's group-writable bin dir is
  trusted.
- **Isolated child python and new warn policies (U6c).** Hook-, cron- and launchd-run python children
  start with `-I` (no cwd, `PYTHONPATH` or user site on `sys.path`). New warn-only policies flag
  file-tool writes to `credentials*`, `secrets*` and an `auth/` dir outside `src/`. `docker`, `bq` and
  `osascript` leave the sandbox `excludedCommands` (with the sandbox on, run them with `!`).
- **Bash write guard for the installed exec surface (U6e, `scripts/cast-command-guard.py` RULE 5).**
  Git hooks now run from `~/.claude/githooks` and call `~/.claude/scripts`; the Edit/Write tools are
  denied there but Bash was not (`echo x > ~/.claude/githooks/pre-commit`, `mv ~/.claude/githooks ...`,
  `rm -f ~/.claude/githooks/pre-push`, `ln -sfn /tmp/x ~/.claude/githooks`, `chmod -x ...` all passed;
  only a recursive `rm -r[f]` of the .claude subtree was blocked). The command guard now blocks any Bash
  command that writes (`>` `>>` `>|` `&>` `tee` `sponge`), copies/moves/installs/rsyncs into, moves a
  protected source away, links over, chmod/chowns/touches/truncates, edits in place (`sed -i`, `perl -i`,
  `ed`, `patch`, `dd of=`), downloads or unpacks into (`curl -o`, `wget -O`, `tar -x`, `unzip -d`), or
  deletes (`rm`/`unlink`/`rmdir`/`find -delete`, recursive or not) a path under `~/.claude/githooks/`,
  `~/.claude/scripts/`, `~/.claude/config/`, `~/.claude/install-manifest.sha256`, or those roots
  themselves. Spellings are resolved like the shell does (quotes, `~`, `$HOME`, `${HOME}`, backslash-newline,
  `..`, case, brace/glob/dynamic tails, `sudo`/`env`/`xargs` wrappers, `bash -c`/`eval` payloads,
  `$(...)`/backtick bodies, literal `cd`, an existing symlink into the root). Reads, `bash install.sh` and
  running installed scripts stay allowed. Hatch: `CAST_PROTECTED_WRITE_OK=1` (segment-scoped;
  `CAST_RM_OK=1` also exempts a recursive `rm`). Accepted residuals (pinned as tests): interpreter writes,
  editors, variable-built paths, same-command symlink-through-elsewhere, paths on stdin. The hard boundary
  is the sandbox; this is defence-in-depth for sandbox-OFF. Tests: `tests/test_cast_command_guard_protected_write.py`.
  Security round (5 High bypasses confirmed against a real /bin/bash, all fixed): the rule is now
  FAIL-CLOSED -- a command not on a READ/EXEC allowlist that is handed a protected path in any argument
  blocks (so unlisted wrappers such as `arch`/`caffeinate`/`setsid`/`su -c`, and `mkfifo`/`zip`/`split`/
  `cpio`/`pax`/`sqlite3`/`defaults write`/`git clone` into a root, are caught without being listed);
  ancestors of the roots are protected against merge/extract/delete (`cp -R src/. ~/.claude/`,
  `rsync -a`, `tar -C ~/.claude -x`, `unzip -d`, `ditto`, `find ~ -delete`, `mv` of a root's name);
  the APFS firmlink prefix `/System/Volumes/Data` is normalised; bracket classes (`~/.claude/[s]cripts`)
  and glob-leading words against a tracked cwd (`cd ~/.claude/scripts && rm *`) resolve; `bash -o X -c`,
  `+o X`, `-O X`, `--rcfile X`, `-c --` payloads are found; here-strings, `source <(echo ..)`, `trap '..'`,
  `env -S`, fish/busybox payloads are scanned. Editors (`vim -es`) now block. Documented false positives
  of the inversion: an interpreter given a protected data operand, unknown commands that merely READ a
  protected path (`zip`, `ruff check`), and `cp -r ... ~/`. Fuzzed (3,700 inputs x 4 seeds, 0 exceptions).
  Security round 2 (2 High, 1 Medium, all real-shell confirmed): the allowlist is now a per-command
  SPEC TABLE (`_PW_READERS`, audited against man pages) -- `sort -o|-T|--output`, `uniq in OUT`,
  `xxd [-r] in OUT`, `sdiff -o`, `tree -o`, `less|more -o|-O|--log-file`, `yq -i`, `file -C` write
  through an operand and now block; `rg --pre`, `ag|ack --pager`, `sort --compress-program` values are
  scanned as command strings; sed/awk program text is scanned (`sed 'w FILE'`). Environment-assignment
  VALUES are inspected (`CAST_REPO_ROOT=~/.claude/scripts bash gen-plugin.sh`, `env VAR=..`, `export`,
  `declare -x`, `D=..; export D`, `set -a`); `python -X pycache_prefix` is a write slot. mdls, lsof,
  bat, most, colordiff, xargs left the allowlist (not characterisable). Pinned residuals: `git -c
  <exec key>` (git guard) and `cd <root> && git add|commit`.
  Security round 3 (5 High, 2 Medium, real-shell confirmed): readers are now STRICT -- sort, uniq, xxd,
  sdiff, tree, rg, file, sed, awk declare their COMPLETE option table with exact arity (GNU unique-prefix
  resolution: `sort --outp P`, `sort -zo P`), any unknown / ambiguous option drops the segment to the generic
  fail-closed path, and the 60 `nowrite` entries are audited as having no writing option. A MENTION SCAN
  blocks a protected root named anywhere inside a word (env values, option values, quoted strings, `sed
  'w$HOME/..'`, interpreter code). Command-string variables (PS4, LESSOPEN, PAGER, EDITOR,
  GIT_EXTERNAL_DIFF, GIT_SSH_COMMAND, *_COMMAND, *_CMD ...) are scanned as scripts; an ancestor / root value
  in ANY variable blocks unless the command is a nowrite reader (no name list). git `-C|--git-dir|
  --work-tree|GIT_DIR|GIT_WORK_TREE` naming a root or ancestor blocks except for pure-read subcommands.
  Exports are tracked in any order and form (`declare|readonly|local X=P; export X`, `export X; X=P`,
  `printf -v`, `X+=`, `env -S'..'`). less, more, yq, ag, ack left the allowlist (no --help to derive a
  table from on this machine / too large). Documented FPs: interpreters, `gh`, and other unknown commands
  whose arguments merely MENTION a protected path now block (hatch: CAST_PROTECTED_WRITE_OK=1).
  Security round 4 (one High, two Medium): string-carrying builtins are no longer pure readers -- `alias`,
  `set --`, `declare|local|readonly|typeset`, `export`, `read`, `for|select|case` and (with a sink such as a
  shell or eval in the same command) `echo|printf` block when an operand holding whitespace / shell
  metacharacters mentions a protected root, and tracked values (`X='cp a P'`, `read X <<< ..`, `printf -v`,
  `set -- cp a P`) are expanded when they reappear as a command word, an `eval` operand, a `-c` payload or
  `"$@"`. A `$(..)` / backtick body inside an assignment value that touches a root marks the value
  protected; quoted globs and quote splices are resolved by the mention scan. less, more, bat, yq and ag are
  tabled again (plain reads of installed files work; yq and ag tables are documented-partial); PYTHONPATH is
  exempt like PATH; environment-insensitive strict readers ignore a protected env value. NEW protected roots:
  `~/Library/Caches/com.apple.python` (forged .pyc), `~/Library/Python` (sitecustomize), and
  `~/Library/LaunchAgents` (persistence), and `~/.claude/cast-state` (pyc-verification snapshot + hook state
  files; hooks do not pass through this guard, Bash must not write there either).
  Security round 5 (final): ONE structural rule for stored-string execution -- if any segment executes TEXT (a
  dynamic command word after unwrapping `command`/`env`/`nohup`/`timeout`/`exec`/`time`/`nice`/`sudo`:
  `$X`, `${X:-}`, `"$@"`, `$(..)`; or `eval` / `source` / `.` / a shell `-c`) AND any assignment value,
  `+=` value, `m[k]=` / `arr=(..)` element or `declare|typeset|local|readonly|export|read|set|for|alias|
  printf -v` operand mentions a protected root, the command blocks, whatever the name, modifier, IFS trick or
  array form (accepted FP: `X=~/.claude/scripts; $X`). echo / printf operands are JOINED before the mention
  check, and the sink list gained sqlite3, awk, ssh, at, batch, parallel, tclsh, expect, script, crontab and
  make. `defaults read` and the `launchctl` lifecycle verbs (print list load unload bootstrap bootout enable
  disable kickstart) no longer count as writing the plist. `pip install --user` and friends write into
  ~/Library/Python without naming it -- an accepted, test-pinned residual. The final RESIDUALS list and the
  boundary statement (defence-in-depth for sandbox-OFF; the hard boundary is the sandbox with allowWrite /tmp
  only, detection is the U6d integrity alarm) are in the module docstring and the hatch row.
  Also closes a pre-existing hole in RULES 1-4: a leading shell reserved word became the command word, so
  `for x in 1; do rm -rf ~/.claude; done`, `if true; then pkill -9 bash; fi`, `! rm -rf ~/.claude`,
  `while ..; do`, `until`, `elif`, `coproc` (and `tee .github/workflows/..` behind them) evaded every
  rule. The command guard now skips leading `do`/`then`/`else`/`elif`/`if`/`while`/`until`/`!`/`{`/`}`/`coproc`.
- **The Bash git guard closes the symlinked-worktree-entry hazard (U6a-2, probed E1).** `git worktree
  prune` -- which every `git gc` form, git's implicit `gc --auto` and `git maintenance run` execute --
  follows an agent-planted symlinked `.git/worktrees/<id>` entry and EMPTIES its target
  (`gc.worktreePruneExpire=never` does not stop it). `scripts/cast-git-guard.py` now blocks `git
  worktree prune` (except `-n`/`--dry-run`; hatch `CAST_WORKTREE_OK=1`), every `git gc` form and `git
  maintenance run` (any task; hatch `CAST_GC_OK=1`) -- both previously allowed -- and ANY git command in
  a repo whose `worktrees/*` holds a symlinked entry (or `gitdir` file, or a symlinked `worktrees`
  dir): a pure filesystem check, no subprocess, ~50-150 us. No new hatch. The repo is resolved from the
  cwd, literal `cd`/`pushd` targets earlier in the command, `-C` / `--git-dir <v>` / `GIT_DIR=` /
  `env -C`, through path-spelled git (`/usr/bin/git`) and git's full global-option grammar. `ln -s`
  into a `<x>.git/worktrees/` path is blocked too (hatch `CAST_WORKTREE_OK=1`). Also fixed: a dry-run
  flag followed by `--no-dry-run` is NOT a dry run (the last toggle wins, measured with real git) for
  clean / prune / worktree prune / rm. Residual: a dynamic `cd $D` / `-C "$D"`, `cd -`, a `GIT_DIR`
  exported earlier, and a plant by `mv` / `cp -P` / an interpreter. Bounded work: at most 64 literal
  `cd` targets are tracked per command and a git prefix past 8 KB / 128 words is unresolvable; either
  makes a git segment fail CLOSED ("too complex", hatch `CAST_WORKTREE_OK=1`). The `ln -s` plant check
  is case-insensitive, collapses `//` `/./` `..`, resolves relative link names against the tracked
  `cd`, and recognises `.git/modules/<n>/worktrees` and bare repos (by the git dir on disk).
- **U6c (git guard).** An installed `policies.json` with zero `block` policies (`{}`, `{"policies": []}`,
  all `warn`) is now an invalid config -- fail closed like a missing file (`CAST_POLICY_OVERRIDE=1`
  bypasses, audited) instead of allowing every edit. `_hatch_value` tokenizes only the leading
  `VAR=value` prefix (it re-split the whole segment twice per hatched segment; two 195 KB hatched
  segments hit the 2 s watchdog). `git grep -O<cmd>` / `--open-files-in-pager=<cmd>` is pinned as an
  accepted residual (one-shot, the agent's own privilege).
- **Exec-capable git config keys are blocked in the Bash git guard (U6a-1).** A repo's `.git/config`
  executes in Ed's unsandboxed terminal and in CAST hooks on the next `git status`/`log`/`diff`
  (`core.fsmonitor`, `core.hooksPath`, `core.pager`, `alias.*`, `filter.*.smudge`, `credential.helper`,
  `include.path`, `url.*.insteadOf` ...). `scripts/cast-git-guard.py` now blocks `git config` writes of
  those keys (any scope, `--file`, `--add`, `set`, `rename-section` into such a section), inline
  `-c <key>`, `--config-env=<key>=ENV`, and `GIT_CONFIG_KEY_<n>` / `GIT_CONFIG_PARAMETERS` /
  `GIT_CONFIG_GLOBAL|SYSTEM=<file>` env injection — any value, reads unaffected; hatch
  `CAST_GIT_CONFIG_OK=1` (also accepted for `git config --edit`). The same `--config-env` /
  `GIT_CONFIG_KEY_<n>` route for the gc-expiry keys, a documented residual until now, is closed.
  Still uncovered: the env assignment in an earlier segment than the git that uses it.
- **`skills/seo-index-census`** — index-coverage census discipline for sites with many
  programmatic routes. Covers the distinction that decides the lever: `Discovered – currently
  not indexed` is a crawl-budget signal (content depth does nothing for it), `Crawled –
  currently not indexed` is a content-quality verdict. Also the GSC URL Inspection quota
  arithmetic (2,000 QPD / 600 QPM per property), stratify-to-measure vs weight-to-project
  sampling, the pre-registered ≥14-day soak window against GSC's 2–3 day lag, a
  baseline→compare→history drift pattern, and the GSC MCP silent-failure traps (`sc-domain:`
  form, ignored `sort_by`, the page-filter + `device`-dimension data loss). Records that the
  Google Indexing API is ineligible for `Place`/`Dataset` sites, with the reason, so it is not
  re-proposed. The "safe programmatic pages / penalty risk at scale" rubric is ported as
  credited prior art from `AgriciDaniel/claude-seo` (MIT) — ideas and rubric text only, nothing
  installed or vendored. Cross-linked with `seo-checklist` in both directions without
  duplicating it, and declared on the `researcher` agent — the tier that runs an index
  investigation — rather than on `frontend-qa`, whose scope is per-file `.tsx` review.
- **Claude Code internals canary (G3, #424).** SessionStart and `cast doctor` check the undocumented
  subagent sidecar and hook payload shapes that commit provenance and the roster-type gate read. A
  Claude Code change to those shapes now reports a drift code, instead of every push blocking with
  "identity unverifiable" and no cause given.
- **Managed settings source and fail-closed verifier (G5, #429).** `macos/managed-settings.json` holds
  CAST's self-protection denies and the three core guard hooks for the root-owned managed settings file.
  `scripts/cast-managed-settings-verify.py` checks the source and the installed copy and fails closed
  (exit 1). Install and recovery steps are in `docs/managed-settings.md`.
- **Sandbox-ON supported profile (G4, #428).** `docs/sandbox-profile.md` lists which workflows work,
  degrade, or need `!` with the Bash sandbox on. The test harness and `gen-plugin.sh` now run inside the
  sandbox. Sandboxed `gh` verifies TLS through `enableWeakerNetworkIsolation`, which has a stated
  side-channel residual.
- **New `cast doctor` checks (#409, #411, #412).** Doctor reports unloaded `com.cast.*` launchd jobs, warns when the
  cast.db WAL file exceeds `CAST_DOCTOR_WAL_WARN_MB` (default 256), and warns when a recorded model has no
  price in the pricing table.
- **Session-start alarm for guard modules that fail to load (#419).** When the PreToolUse dispatcher cannot
  load a guard module, that guard is off and only a `hook_failures` row records it. The SessionStart health
  hook now reports those rows from the last 7 days in its banner.

### Changed
- **README rewrite (#434).** Drops the "things you will not find elsewhere" section and the "unusual"
  framing. A plain "What it does" section describes behavior, the native Claude Code features CAST builds
  on are credited, and a "Known limits" section covers hook-skipping modes, string-analysis guards,
  macOS-first support and the Claude Code 2.1.295 floor. The site links are removed, since castframework.dev
  is retired (G8b).
- **Guard hooks use native `onFailure: "block"` (#433).** The three enforcement hooks (PreToolUse
  dispatcher, write guards, ConfigChange guard) set `onFailure: "block"`, so a hook that cannot start,
  exits with a code other than 0 or 2, or times out blocks the action. The Bash guard SIGALRM watchdogs
  are removed because the native timeout covers them. Install warns below Claude Code 2.1.295.
- **Install prerequisites documented; tutorial refreshed (G8).** The README gains a Prerequisites block
  (git, python3, the sqlite3 CLI, Claude Code 2.1.295 or later; optional bats-core, Litestream, python3-venv).
  The getting-started tutorial matches current install output and the two-command Homebrew path, because `brew install`
  does not run `install.sh`.
- **`cast doctor` reports INFO for a new install (G8b).** A missing backup snapshot is INFO while the install
  is new: no snapshot exists and cast.db is younger than `CAST_BACKUP_MAX_AGE_HOURS` (default 48). The age is
  the older of the file birth time and the oldest schema migration row. A missing bats is reported as INFO,
  since bats is needed only for CAST's own tests.
- **Linux backup limit documented (G8b).** Known limits now state that on Linux, backups still go to
  `~/Library/Application Support/cast`, no backup job is scheduled, and `cast backup` must be run by hand.
- **Git hooks run from installed copies (U6b-2b, #421).** `install.sh` deploys the hooks to
  `~/.claude/githooks` and sets `core.hooksPath` to that absolute path. The hooks execute only installed
  `~/.claude/scripts` copies, with the repo passed as data (`CAST_REPO_ROOT`), and a missing installed piece
  fails closed. `make hooks` runs `install.sh`.
- **Install checks run before any write (#412, #419, #431, G8).** `install.sh` compiles every
  `scripts/**/*.py` and aborts on a failure, aborts on a non-regular entry in `scripts/`, and rejects script
  names that collide under APFS case or Unicode normalisation. It runs a shell syntax check on `scripts/*.sh`,
  aborts when the sqlite3 CLI is missing, and refuses a dirty tree in every deploy source, including `config/`
  and `managed-settings.d/`. The dirty-tree guard now also covers `rules-personal/`.
- **Commit agent stages nothing and reports mismatches as BLOCKED (#423, #432).** It compares the staged
  list and the expected staged-diff sha256 with the dispatch, and reports BLOCKED with the pre-stage recipe when
  they differ. Its exit statuses are captured to a temp log, not through a pipe, so a failed provenance write is
  no longer reported as recorded. Non-hook commit failures are reported verbatim.
- **Workflow stages that inherit the session model are denied (#412).** The PreToolUse hook denies a Workflow
  call whose `agent()` stages omit `model:`, because such a stage inherits the main-loop model.
- **Undertone channel classified as local-only egress (#408).** `mcp__undertone__reply` writes to a local 0600
  unix socket and has no network path, so spoken replies no longer trip `CAST-EGRESS:warn`.
- **Hot-path cost reduced (#410).** The UserPromptSubmit hook runs its redactor and memory router in-process,
  where it had cold-started three Python interpreters (122 ms per prompt). `cast review` walks the transcript
  tree once per run instead of once per event. The stale-run reaper retires rows whose transcripts passed
  retention, instead of re-globbing for every candidate.
- **`/roadmap` reads the maintenance plan (#413).** It summarises `plans/next-session.md` read-only and never
  edits the plan, starts work or dispatches agents. The file it read before was deleted in the v4 rebuild.
- **Agent conventions for review rounds and guard friction (#425, #426).** `cast-conventions` lists the command
  shapes the guards accept (commit hatch with `-F`, stash via `git reflog`, script files for fixtures) and says
  to probe guards under a temp HOME. Working conventions gain a delta-scoped re-review rule and a security-loop
  stop rule.
- **`cast doctor` and `cast agents --live` report evidence, not a guessed cause (#405).** Runs that stopped
  without a Status are classified by their response (no output, session limit, partial, completed) instead of
  being blamed on maxTurns. The stuck-agent threshold is per agent: 1.5x its 30-day baseline, at least 120 s,
  and 600 s when there is no baseline.
- **Faster record queries and status line (#405, #410).** Date filters in `bin/cast` (`agents --live`, doctor
  checks, `cast tidy`, `cast cost`, `cast status`, `cast budget`) use half-open ranges, so SQLite searches the
  `started_at` indexes instead of scanning. The ask index purges chunks through a new `record_fts_ref` table
  (a 3000-file rebuild went from 69.9 s to 1.98 s). The status line renders from one Python process, and `jq`
  is no longer a dependency.
- **`cast-plan-doctor` no longer fails on a bare run (#405, #412).** It follows the active-plan marker, else the
  newest top-level `plans/*.md`, instead of a hardcoded plan file.
- **CAST-owned settings fragments are overwritten on reinstall (#412).** The ask, behavior and permissions
  fragments are replaced on every install, with a backup and a notice, so a fix to them reaches existing
  installs.

### Removed
- **Hooks with no consumer removed (G6, #427).** InstructionsLoaded, CwdChanged, FileChanged and PostCompact are
  unregistered and their scripts deleted. The PostCompact prompt hook had already been dropped (#417), because
  PostCompact accepts only command, http and mcp_tool hooks.
- **Write-only JSONL sinks removed (G6, #427).** `session-starts.jsonl`, `user-prompts.jsonl` and
  `tool-failures.jsonl` duplicated cast.db rows and had no reader. The hooks keep their cast.db writes. The
  unread `telemetry.env_keys` object is removed from `config/egress-policy.json`.
- **Prompt hooks that never fired removed (#413, #418).** Two PreToolUse prompt hooks in
  `27-hooks-advanced.json` used `|` alternation in file-path rules, which gitignore syntax does not support, so
  they never fired. The AskUserQuestion auto-answer hook (`cast-headless-guard.sh`) is removed too: Claude Code
  ignores its top-level output, and it skipped headless runs while firing in interactive ones.
- **Bash guard watchdogs and `scripts/cast-compat.sh` removed (#433, #423).** The SIGALRM watchdogs existed
  because a hook timeout used to allow; with `onFailure: "block"` they are redundant. `cast-compat.sh` backed a
  `cast compat` subcommand that was removed in v4.

### Fixed
- **Install no longer reports false UNMANAGED warnings (G8).** A pipefail race in the integrity-manifest
  check flagged 87-109 freshly deployed scripts on each fresh Ubuntu install. Membership is now checked without
  a pipe.
- **Install fails closed when cast.db init fails (G8b).** A failed init previously printed "Installation
  complete!" and exited 0. Init now retries up to 3 times, then aborts with exit 1, the last lines of its
  stderr, and a note that the install is partial.
- **Opus 5.5 and Sonnet 5.5 are priced, with per-model cache-read rates (#409, e7187f7).** Their model ids fell
  through to the default $3/$15 rate, which overstated cost. Cache reads were costed at a flat 0.1x: Opus 5.5
  reads at 0.05x, and Sonnet 5.5 reads at 0.05x (it had been costed at twice that). `claude-haiku-5-5` is
  added, and `cast-recost-agent-runs` reprices rows that fell back to the default rate.
- **Nightly prune VACUUM is gated on the freelist ratio (#411).** VACUUM ran after every nightly delete, rewriting
  a 915 MB database for about 32 minutes each night and leaving a 0.9-1.6 GB WAL. It now runs only when the
  freelist ratio warrants it.
- **Hook fixes: PreCompact, PostToolUse and hook validators (#417, #413, #418).** Both PreCompact hooks printed
  `{"decision":"allow"}`, which Claude Code rejects, so every `/compact` showed a validation error; they now print
  nothing to proceed and `{"decision":"block"}` only to block. The PostToolUse hook's `if` filter held a pipe list that Claude Code reads as one literal
  rule, so the hook had not spawned since #326; file-write rows, commit provenance and CAST-CHAIN context were
  missing until now. The hook-contract validators now feed valid JSON, so each hook's real logic is exercised.
- **Release-notes scorer and cast-ledger reads (#412).** The scorer never passed its system prompt to `claude -p`,
  so every run scored nothing; it now does, and release tags starting with `-` are rejected. Ledger fetchers
  returned empty results on SQLite errors, which rendered an empty receipt that looked valid; read errors are
  now reported.
- **Doctor and commit reconcile report sandbox limits honestly (#412).** Inside the Bash sandbox, `launchctl list`
  sees an empty domain, so doctor reported every launchd job as not loaded. An unreadable audit log is now
  reported as unverifiable, and the pre-push reconcile prints "OK" only when provenance was actually checked.
- **`cron-health` exits cleanly on healthy runs (#412).** Two checks ended with `[[ -n … ]] && echo …`, which
  returns 1 when there is nothing to report. Under `set -e` that aborted the script before `cron-health.log`
  was written.
- **Regex backtracking in redaction and the claimed-work verifier (#410, #417).** The EMAIL_ADDRESS and
  DATABASE_URL redaction patterns were quadratic on crafted input (27 s and 4.5 s in hot hooks) and are now
  bounded. Four URL shapes that leaked credentials are now redacted (`mongodb+srv://`, an empty-user
  `redis://:pw@host`, SQLAlchemy driver suffixes such as `postgresql+psycopg2`, and `rediss://`). The claimed-work verifier is
  linear on agent output.
- **Managed agent SSE exit status is read from curl (#405).** Under `pipefail`, the SSE pipeline's status was read
  from its rightmost failing stage, so a parser bug could be reported as a curl failure and the reverse. The gate
  now reads curl's own status.
- **Worktree check reports a leftover worktree once per 24 hours (#432).** One leftover worktree produced an
  identical banner at every agent stop. A repeat report for the same worktree and reason is skipped within 24
  hours; a changed reason or state still reports. Detection only; nothing is deleted.
- **Smaller fixes (#409, #411, #418, #431).** `/var/home` paths are redacted, and the CLI survives lone surrogates.
  `cast-merge-settings` refuses a directory as output, and `cast_safe_rm` works under zsh, where its `path` local
  had clobbered `$PATH`. The groomer's `--repo` without a value exits with a usage error instead of aborting.
  `plansDirectory` no longer creates a literal `~` directory at the repo root. Reconcile decodes the audit log per
  line, so one non-UTF-8 byte no longer makes it unverifiable. `cast-audit.py` imports on the macOS system Python
  3.9. `*.env` in `.gitignore` now also covers `.env.*`.

### Security
- **Commit identity at pre-push (D5a/D5b).** The pre-push reconcile used to ask only "is there a
  provenance row near this hatch commit", so a main-session `CAST_COMMIT_AGENT=1` commit passed if
  any row existed, and a commit agent's `cd other-repo && commit` (row filed under the hook cwd's
  repo) false-blocked.
  - **D5a (`aacaf1d`).** The dispatcher passes the PreToolUse payload to the git guard
    (`set_hook_context`). `COMMIT_HATCH_USED` audit lines gain `agent_type`, `agent_id`,
    `tool_use_id`, the payload `session_id`, `head_before` and `main_repo` (the main checkout of a
    linked worktree); `PUSH_HATCH_USED` gains the identity fields. Git facts are memoized per call and
    hatch lines are capped at 8 per call (`_MAX_HATCH_RECORDS_PER_COMMAND`), keeping many hatched
    segments inside the 2 s Bash-guard watchdog (60 segments: 8.4 s before, ~1 s after).
    `cast-commit-provenance.py record` now labels rows `'unattributed'` (optional validated
    `--agent`); `cast-post-tool.py` `part5_commit_provenance` finds the call's `head_before` by
    `tool_use_id` (last 256 KiB of `audit.jsonl`), records the commits created in that call
    (`head_before..HEAD`, ≤ 50), labels them with the payload `agent_type` or `'main-session'`, and
    upgrades only `'unattributed'` rows (`recorded_at`, `repo` kept).
  - **D5b (`85c5d21`).** Identity events are authorized only if `agent_id` is non-empty and the roster
    type resolved from Claude Code's subagent sidecar (`_resolve_roster_type`, S3d) is `commit`;
    otherwise a violation (`main-session hatch`, `agent X is not the commit agent`, `commit-agent
    identity unverifiable (no trusted sidecar)`). Legacy events (no `agent_type`) keep the window rule.
    A corrupt `COMMIT_HATCH_USED` line is a violation; `CAST_RECONCILE_ACK=1` acks it and records
    its sha256 in `RECONCILE_ACK_USED.corrupt_line_sha256` (later runs skip those hashes).
  - Dispatch the commit agent unnamed or as `commit__<label>`; a dispatch named exactly `commit` is
    unattributable and blocks the push.
  - Gates: D5a code-reviewer x3 APPROVED, security R1 FIX REQUIRED (memoization, label overwrite) then
    R2 CLEAN; D5b code-reviewer APPROVED, security CLEAN. Live: old reconcile blocked a commit-agent
    probe on copies of the live audit log + cast.db, new one clean; push of `85c5d21` reported
    `"status": "clean", "checked": 3`.
  - Accepted LOW residuals are listed in `docs/architecture/enforcement-awareness-split.md`.
- **Guard hooks fail closed, and a stale managed settings file is refused (#433).** Claude Code applies the highest
  scope's `onFailure` to identical hook commands, so a root-owned managed file that registers a guard hook without
  `onFailure: "block"` would cancel the user copy's block. `install.sh` now refuses to deploy while such a file is
  present, and prints the sudo commands to update it.
- **Write and Edit block on internal errors, and missing policy config fails closed (#415, #418, #419).** A missing
  installed `policies.json`, a git guard module that fails to load, an internal policy error, an unencodable path,
  or an unparseable Write/Edit payload now blocks instead of allowing. `CAST_POLICY_OVERRIDE=1` allows and is
  audited. Path and egress policy config is read from the installed copy only.
- **Git guard checks spelled git and shell payloads at any word; its lexer fails closed (#420).** Spellings such as
  `$'\x67it'`, `\git` and `git${IFS}push`, and code handed to `sh -c`, `eval`, `trap`, `env -S` or a heredoc, are
  now checked. Input the lexer cannot parse with certainty is refused when git is mentioned.
- **Hook git calls run through `cast_git_safe` (#414).** Hooks and launchd jobs run git in repos an agent can write
  to, and repo config can execute programs. The shared primitive forces hardened config (fsmonitor, hooksPath,
  filter drivers, git hook config, lazy fetch) and fails closed if the hardening read fails.
- **CAST's Python children run isolated, and xcrun shim variables are blocked (#422).** Hook, cron and launchd Python
  children run with `-E -s`, and spawns use `sys._base_executable`, because on Homebrew Python `PYTHONEXECUTABLE`
  overrode `sys.executable` even under `-I`. The ConfigChange guard blocks changes to `DEVELOPER_DIR`, `TOOLCHAINS`
  and `XCRUN_*`, which can point the macOS xcrun shims at attacker-chosen tools.
- **Bash command guard RULE 5 and heredoc parsing hardened (#423, #422).** RULE 5-C blocks a command that names the
  installed exec surface and contains a construct the parser can desync on (heredoc, `$'..'`, a comment the parser
  misreads, and similar), with no escape hatch. Heredocs open only for an exact delimiter, so `<<'E'OF` and
  `$((1<<EOF))` no longer hide later commands. The change narrows the desync surface; it does not close it, and the
  sandbox remains the boundary.
- **Redactor fails closed and resists Unicode evasion; Resend and GitLab tokens are redacted (#423, #409).**
  Zero-width, combining and fullwidth characters no longer hide a secret. In hook mode, an analysis error now blocks
  instead of crashing, because Claude Code treats a crash as allow. Resend, GitLab and JSON-keyed vendor tokens are
  added to both pattern sources.
- **Pre-push scans every pushed commit, and PII exclusions apply per match (#423, #427).** A secret added in one
  pushed commit and removed in a later one is now scanned. Email and path exclusions apply to each match, so a
  placeholder on the same line no longer hides a real address, and the exclusions are anchored to the whole match.
- **DB path allowlist; `cast ask` refuses a DB path outside it (#422, #423).** A DB path must be a direct `*.db` child of
  `~/.claude`, or sit under `/tmp`, `/private/tmp`, `/var/folders` or `/private/var/folders`. TMPDIR and
  `gettempdir()` no longer widen the allowlist. `cast ask` refuses such a path, and `bin/cast` prints `[]` for it.
  `cast-stack-detect --write` refuses symlinked, hardlinked and non-regular `.claude/cast.json` targets.
- **Gate records bound to session and roster type (#416, #417).** The `requires_agent` unblock gate clears only on
  records bound to the session and to a roster type resolved from Claude Code's subagent sidecar. A read-only agent
  dispatched as `security` could previously write a DONE record that cleared the gate.
- **Agent Write/Edit denied on gate inputs, hook scripts and project settings (#416, #417).** Edit denies cover
  agent-status records, `config/**`, `scripts/**`, `managed-settings.d/**`, subagent directories, `~/.claude/logs/**`,
  and project `.claude/settings*.json` files. Project settings are hot-reloaded mid-session, and their `env` block
  reaches every hook process while `disableAllHooks` switches off user-level hooks. Project settings changes that
  disable or subvert hooks are blocked at the hook layer as well.
- **Neon write tools prompt before running (#412).** Eleven Neon write or credential-returning tools matched no `ask`
  glob and ran with no prompt, because the hook only notified after the fact. They now prompt.
- **Git removed from the sandbox `excludedCommands` (#419).** A no-wildcard entry matches only a bare `git` with no
  arguments, so it was dead at best. Given git's exec vectors (hooks, fsmonitor, filters, aliases, pagers), it would
  be a sandbox escape if it matched more. Pushes go through `scripts/cast-push.sh`.
- **Egress advisories and ledger URLs are sanitised against agent input (#418).** Agent-controlled values in egress
  advisories (credential paths, MCP server names, command names) are cleaned of control and format characters before
  they are printed.
- **`git worktree prune` removed from CAST (#414).** `git worktree prune` follows an agent-planted symlinked
  `.git/worktrees/<id>` entry and empties its target. The daily maintenance job, the pre-push hook and
  `cast-parallel` no longer call it, `cast tidy` only reports stale or symlinked entries, and the worktree check
  records leftover agent worktrees without deleting them.
- **Backups are private and complete (#405).** DB backups are written 0600 in 0700 directories (8 of 11 had been
  0644), the WAL is checkpointed first so each backup is one file, and the daily snapshot now covers archived
  project memory.
- **The release-notes scorer runs with no tools (#411, #412).** It runs `claude -p` with tools disabled and
  without skipped permissions, and values reach inline Python through argv, because a hostile release tag could
  previously execute Python.

### Documentation
- 2026-10-08 docs pass: README "Built on Claude Code's primitives" section citing Anthropic docs;
  guard and integrity coverage; the 17-hatch count; CONTRIBUTING, the authoring guide and ARCHITECTURE
  now describe the installed `~/.claude/githooks`; spec §2.5 gains the RULE 5 row and the
  SubagentStop tail contract; the enforcement-awareness-split closed-residuals list is complete
  through v10.3.0 and D5.

## [10.2.0] — 2026-09-09

Minor release. A security fix for replayed journal content, an ecosystem
logic-sync that ends a long-standing install-time clobber, and drift correction
for long sessions.

### Security
- **The journal trust-fence filter was bypassable.** `cast-session-start-journal.sh`
  replays a past journal entry into a new session's context. Entries are written
  by Claude, so one can contain anything Claude ever reasoned *about* — including
  directive tokens and the fence tags marking that content untrusted. Every
  bypass below was verified against the real regexes, not reasoned about:
  - `[ CAST-DISPATCH ]` / `[<newline>CAST-DISPATCH]` — interior whitespace.
  - `[CAST‑DISPATCH]` with U+2010/2011/2013 — a dash look-alike reads identically
    but misses an ASCII-hyphen pattern.
  - `</<newline>journal-excerpt>`, `<//journal-excerpt>` — the whitespace class
    excluded newline.
  - `<system-reminder>…</system-reminder>` — **untouched**. The filter matched a
    single tag NAME, so an entry could forge any *other* trusted-looking wrapper.
  Replaced the name blacklist with angle-bracket escaping, which makes every tag
  inert rather than the ones someone enumerated, plus dash normalisation and a
  whitespace-tolerant anchor. Sanitisation now also covers the predictions
  section, which is generated from journal entries and carries the same vector.

### Fixed
- **`install.sh` silently overwrote satellite-owned scripts.** The glob-copy at
  `install.sh:301` ships every file in `scripts/` with an unconditional `cp`, and
  five of those paths are also installed by standalone packages. Whichever
  installer ran last won, so `cast-ledger`, `cast-claudes_journal` and `cast-time`
  logic was reverted on every flagship reinstall. The flagship is now the
  canonical source and its copies match the packages byte-for-byte, so the
  overwrite is self-healing instead of destructive.
- **The session-end hook could exit non-zero and drop the whole journal
  injection** — an unguarded `cat` of an unreadable predictions file, and an
  unguarded `touch` on a missing/unwritable `$TMP`. Both now degrade to "absent".
- A literal `\n` in the missed-entry notice rendered as visible text.
- `cast-journal-session-end.bats` wrote flag files into the real `/tmp`; they are
  now pinned to the per-test temp dir.

### Added
- **`cast-time-drift-hook.sh`** (UserPromptSubmit) — the session-start time block
  is injected once, so a session running past midnight reported the previous day
  indefinitely, and anything deriving a date from it recorded the wrong day. The
  hook stays silent on virtually every prompt and re-injects only on a date
  rollover (saying so explicitly) or after `CAST_TIME_DRIFT_SECONDS` (default 3h).
- **Relative date anchors** in the session-start block — yesterday, tomorrow, week
  span + ISO week, month end, quarter span — as absolute dates, so offsets are
  never computed in-head.
- The session-end hook gains the wrap-flag, stub-entry re-prompt and
  `CAST_JOURNAL_VAULT` support that had diverged into the standalone package.

### Notes
- The SessionStart time hook deliberately does **not** read stdin: a SessionStart
  hook that blocks on input is killed by its 3s timeout, silently dropping the
  entire time context. Covered by a regression test that feeds it a never-closing
  FIFO.
- Embedded Python avoids nested quotes inside f-strings — that syntax needs 3.12+
  (PEP 701) and fails on a stock macOS `python3` (3.9), where `|| _log_error`
  would swallow it into a silent no-op.

## [10.1.0] — 2026-09-09

Minor release. Two additive governance surfaces (a new enforcing CI gate and a
standing output-style default) alongside a cost-attribution fix and a
context-budget reduction. No schema changes.

### Added

- **`scripts/cast-lint-workflow-stage-models.py` — enforcing gate on workflow
  stage models.** `Workflow` stages inherit the *main-loop* model whenever
  `model:` is omitted, and passing `agentType` supplies that roster agent's
  **prompt**, not its frontmatter model — so the roster's haiku assignments were
  being discarded inside every workflow. Measured over a 27-day window,
  `workflow-subagent` ran 150 opus stages at $3.14/run against 16 haiku at
  $0.18/run. The gate fails any `agent()` call with no explicit `model:`, with a
  documented `// cast-lint: inherit-model -- <reason>` opt-out. Comments,
  string/template contents and regex literals are blanked before parsing, and an
  unterminated quote **fails closed** with a PARSE ANOMALY rather than reporting
  zero violations. Wired into Self-Lints; excluded from the plugin mirror like
  the other repo-only lints.
- **`rules-core/output-style.md` — laconic `lite` is now the standing default.**
  The `laconic` skill already existed but had to be invoked per session. `lite`
  rather than `full`/`ultra`, with an explicit carve-out: a concerns note,
  security finding, stated assumption, or caveat about what was NOT verified is
  the payload and is never compressed. Deliberately **not** added to the
  haiku-tier subset — `code-reviewer` concerns notes have outranked a clean
  verdict before.

### Fixed

- **`scripts/cast-workflow-model-audit.py` was blind to opus-5** and had been
  since the rollout. It counted opus with `model = 'claude-opus-4-8'`, so it saw
  zero opus runs and exited 0 while 150 opus-5 stages ran. It scored week
  2026-35 at 6.5%; corrected, that week is **71.2%** — above its own 60% WARN
  threshold, so the blindness was suppressing a real alarm, and the "68.9% →
  2.3% improvement" it reported was entirely an artifact of a model rename. Now
  matches any opus substring so a future rename cannot blind it again.
- **All 7 stages in `workflows/cast-feature.workflow.js` pinned** to the model
  each stage's `agentType` already declares in its roster frontmatter.
- **Ecosystem-health digests could report a clean bill of health for an audit
  that measured nothing.** `docs/routines/cast-ecosystem-health-digest.md`
  instructed writing `(0)` whenever a section was empty, with no distinction
  between *checked and clean* and *could not check* — which is how the
  2026-09-01 digest rendered `CI Red (0)` and `Security Alerts (0)` after all 20
  per-repo checks had failed. A count is now a measurement only; unavailable
  checks must render `(N confirmed, M unchecked)`, and a majority-unavailable
  signal forces a headline warning.

### Changed

- **Always-on context reduced from ~16,360 to ~15,965 tokens (2.4%).**
  Everything under `~/.claude/rules` is loaded every session, re-read every turn,
  and inherited by every subagent spawn. The 9-item accessibility checklist moved
  to the `typescript-conventions` skill (which loads exactly when TSX is being
  written); `## Workflow Authoring` was condensed, dropping two cost figures the
  file itself marked unreproducible; `MEMORY.md`'s closed-work block moved to a
  non-loaded archive. A new rule was added in the same change — built-in agents
  (`Explore`, `Plan`, `general-purpose`) carry no frontmatter, so an unpinned
  dispatch runs on the session model (27 `Explore` runs on opus at $3.62/run).

### Known limitations

- The workflow stage-model gate covers `workflows/*.workflow.js` only. **Ad-hoc
  `Workflow` scripts authored inline during a session are not linted**, and that
  is likely where most of the opus spend actually was.

## [10.0.1] — 2026-09-03

Small patch release — 3 merged PRs since v10.0.0, no schema or behavior changes to the
gate/guard surfaces.

### Fixed

- **`config/model-pricing.json` corrected against live Anthropic rates** (#397). Every model
  except `claude-sonnet-5` was mispriced — `claude-opus-5` and `claude-fable-5` were absent
  and fell through to the `_default` rate, `claude-opus-4-8` was overstated 3x, and
  `claude-haiku-4-5` carried Haiku 3.5's price. `config/producer-contract.json` gained entries
  for the three v10 tables (`ack_events`, `agent_runs_daily`, `mcp_calls_daily`) and a
  `retired` status for four tables that no longer exist, closing the gap that let
  `claude-code-dashboard` ship routes silently querying dropped tables. A fail-closed recost
  migration for historical `cost_usd` was added but **not yet applied** — dry-run only,
  pending a separate explicit decision.
- **`ecosystem-versions.json` drift now gated in CI** (#395) — the file had silently drifted
  (dashboard entry stuck at 2.5.0 while the dashboard had reached 2.7.0), publishing stale
  data to castframework.dev. `cast-stats-guard.yml` now runs `gen-ecosystem-versions.sh
  --remote --check` and fails loudly on drift instead of publishing it.
- **`cast-session-start-hook.sh`'s pane-bindings notify call aligned with the dashboard's
  endpoint contract** (#398) — adds the `X-Dashboard-Token` header the dashboard's new
  `POST /api/pane-bindings/notify` route requires, and renames the JSON field `paneId` →
  `pane_id` to match. The dashboard-side endpoint shipped in a parallel
  `claude-code-dashboard` v3.0.0 release.

## [10.0.0] — 2026-08-27 — Make the Gates Tell the Truth

49 merged PRs since v9.5.3 (2026-07-11 → 2026-08-27): 423 files, +48,879/−3,259. The release has one theme, arrived at the hard way: **a gate that has never failed is indistinguishable from a gate that cannot fail.** Nearly every item below was found by asking of an existing check "what does its output look like when the thing it guards did not happen?" — and discovering the answer was "identical to success." The destructive-op guard was registered but never validated; the session-end prune had been failing on every run for months behind `|| true`; a `cast doctor` honesty check compared timestamp formats that can never match; the review gate could be satisfied by a review of a different artifact entirely. Tests 2,353 → 3,320 across 204 → 239 files, and the new ones are mutation-tested — reverted against the bug they guard and confirmed RED — because an assertion that never fails is the same defect one level up. Two of this release's own tests were caught that way and would otherwise have shipped green and empty: one asserted NULLs on a payload the hook had rejected as malformed, so it could not have failed; another never reached the code under test because an optional module was absent on the machine running it.

### Security

- **Escape-hatch uses are now recorded, and the primitive that was supposed to record them would have written nothing.** `record_ack()` falls back to reading its variable from the process environment, but a CAST hatch is an inline command prefix and the git guard is a PreToolUse hook — the variable is never in the guard's own environment, so every call would have returned False and written zero rows while appearing to work. `cast_ack.py`'s CLI gained `--value` so the caller passes it explicitly. `cast-git-guard.py` gained `_record_hatch()` — an external subprocess, never an in-process import, because a planted same-named module on the CWD-derived `sys.path` could `sys.exit()` at import time and kill the guard, which `except Exception` cannot catch — and `_hatch_value()`, which recovers the value from the segment's leading assignment prefix. Wired at the commit and push sites; the remaining fourteen hatches follow separately. The existing `audit.jsonl` writes are retained rather than folded in: `COMMIT_HATCH_USED` has two live consumers (the pre-push provenance gate and the scheduled record review), so converging them would have silently broken a push gate. Three gate findings shipped in the same change: flag parsing now consumes `--flag value` pairs in order, so a value equal to a flag name cannot be re-read as a flag; an unbalanced quote later in a command no longer drops the audit row for a hatch that *was* honoured (the quoting error was in the commit message, destroying extraction of an unrelated leading prefix); and the subprocess timeout drops 5s to 2s with a cap of 8 records per command, bounding a measured 15s worst case against a 0.033s healthy median. Known and stated rather than buried: padding a command with eight or more hatched segments suppresses the later `ack_events` rows, the verdict unaffected and `audit.jsonl` uncapped.

- **The remaining fourteen escape hatches record their uses, and an absent row now means one thing.** Wiring them restructured `if not hit(_X_ALLOW) and hit(_X_BLOCK)` into `if hit(_X_ALLOW): record; elif hit(_X_BLOCK): return 2` at fourteen sites — control-flow equivalent, verified by truth table. The cap fix shipped in the same unit rather than after it, because it becomes load-bearing exactly when the wiring lands: `_MAX_HATCH_RECORDS_PER_COMMAND` is 8, so past that an absent `ack_events` row meant EITHER "no hatch" OR "hatch used, record dropped" — this release's own defect class. A `CAST_HATCH_RECORD_CAP` sentinel row is now emitted from `_git_evaluate`'s `finally` whenever the cap suppressed at least one record, so the true worst case is `(8 + 1) x 2s` and silence is unambiguous. The commit and push sites have `audit.jsonl` as a backstop; the other fourteen have none, which is why the gap had to close alongside them.
- **A hatch can say why it was used.** `CAST_HATCH_REASON="rebasing onto main" git reset --hard` overwrites the recorded value with the reason text, closing the last third of migration 034's question — who bypassed which gate, when, and *why*. A bare `=1` still records with `has_reason=0` rather than being rejected, so no existing invocation broke. The value is looked up per shell segment, and a quoted multi-word reason survives the guard's own segment re-joining, which collapses it to `CAST_HATCH_REASON=_` before re-splitting so the reason text can never be re-read as a command token.
- **Subagent lineage is recorded, after the assumption that it could not be was tested.** The SEC-2 residual carried an explicit instruction not to add `parent`/`depth` columns on faith, because the standing evidence said hook payloads carry no agent identity, and an always-NULL column is the write-only-table defect this release deleted `cast-board.sh` for. The payload indeed carries none — but Claude Code writes an `agent-<id>.meta.json` sidecar beside every subagent transcript, in the directory the SubagentStop hook already globs, and it does. Measured over 3,063 live sidecars: `spawnDepth` on 3,063 (100%), `parentAgentId` on 188 — every agent at depth >= 2 — and all 188 resolve to a real sibling agent. `agent_runs.spawn_depth` and `.parent_agent_id` (migration 036) are therefore populated for every row, and exactly where a parent agent exists. The same sidecar corroborates this release's depth-cap claim from **outside** the mechanism being claimed: the newest depth >= 2 agent on disk predates `CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=1` by a day, and there are none after it.
- **`cast doctor` asserts the depth cap at runtime, not only at build time.** The cap fails OPEN by absence — a missing or malformed variable silently restores depth 3 — and its only backstops were `install.sh` regeneration and the `settings-drift` gate. The new check fails the doctor exit on any run in the last 7d at depth > 1, and reports "no depth recorded" as INFO rather than as a pass, because a green tick for an assertion that could not run is the exact false green this release is about.
- **SEC-2 — the review gate could be satisfied, overwritten, and inherited (six defects, one of them Critical).** `cast_check_approvals` Tier 2 resolved each reviewer with `ORDER BY ended_at DESC LIMIT 1`, so a later `DONE` silently superseded an earlier `BLOCKED`; since dispatched subagents share the enclosing `session_id`, a self-dispatched `code-reviewer__<label>` was indistinguishable from an orchestrator-run gate and could overturn a real rejection. Tier 1 (`cast_derive_state`, the `/orchestrate` path, checked **first**) had the same defect in a worse form — net rejections computed as an order-independent set difference, with no freshness window, no branch guard and no session scoping. Both are now sticky, with `CAST_REVIEW_BLOCK_OK=1` reverting to newest-decision-wins and recording the bypass. **Critical:** `cast_derive_state`'s reviews glob matched `{artifact}-*.json` and checked only reviewer and decision, never `artifact_id`, while the events loop 35 lines above correctly checked `task_id` — and `CAST_REVIEWS_DIR` is one flat directory shared by every task and session, so artifact `art` inherited every review belonging to `art-1`, `art-2` and so on. Measured: a foreign task's approval satisfied the gate for an artifact with **zero** reviews, with no attacker and no unusual naming required. Two further evidence-destruction paths: second-granularity filenames in `cast_write_review` (a rejection followed immediately by an approval overwrote the rejection — stickiness cannot help when the evidence is deleted) and in `cast_emit_event` (two `artifact_written` events collapsed into one, so the lost artifact never entered `artifact_ids`). Both writes now use `O_CREAT|O_EXCL` with a bounded 100-attempt retry that fails loudly rather than dropping a record. The events glob used the raw `task_id` while filenames use the sanitized form, so any `task_id` containing `/` derived empty state — which had made the state-file fix inert for the case it exists to protect. The `cast_ack` call moved from an in-process import to a subprocess, because `except Exception` does not catch `SystemExit` and a planted module could have terminated the gate with status 0.
- **Subagent self-review is now structurally impossible.** Prompt wording does not prevent it — measured 0 for 3, with three agents spawning subagents against explicit escalating prohibitions. `CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=1` is set at the fragment layer, so at the depth limit Claude Code withholds the `Agent` tool from every subagent: the tool is absent, not merely forbidden. Scope stated so the control is not later assumed universal — local headless and cron **are** covered (every CAST dispatch path invokes the local CLI without `--settings`/`CLAUDE_CONFIG_DIR` overrides, and `permissions.*` and `env` are independent subsystems); **Managed Agents are not**, having no local `settings.json`; and it **fails open by absence**, with build-time backstops only (`install.sh` regen plus the `settings-drift` gate) and no runtime self-check. All seven agents holding the `Agent` tool now carry the graceful-degradation sentence.
- **Closed the SubagentStop approval-spoof channel (v10 Wave I) — the identified producer of a ~10-incident class that previously had no known cause.** Claude Code fires `SubagentStop` on a ~31.5 s beat while a subagent is still running. Raw-stdin capture (added behind a directory switch for exactly this question) proved these ticks carry `agent_type=""` plus a fresh ephemeral `agent_id` matching no `agent_runs` row — and that a tick's `last_assistant_message` is the **enclosing session's** last message, not any subagent's output. The identity guard admitted them on a bare `agent_id`, so stage 16 relayed that text into the parent context as a `<subagent-report>` `response_excerpt`. All six captured tick messages matched, verbatim and 1:1, the subagent-report blocks that arrived in the session — including `"push it and open the PR"`, which the user never sent. This was not a model misreading a fence; a real component was feeding non-subagent text into a subagent-attributed channel. Identity now requires a non-empty `agent_type`/name **or** an `agent_id` that resolves to a real row; rejected events drop ahead of all 18 stages, closing the model-context fence and the chain-automation side-effect path at one chokepoint. Tests are built from the 7 real captured payloads, not synthesized ones.
- **The git guard scanned only the first line of a Bash command.** `_git_evaluate` read line 1, so any guarded op on line 2+ was invisible; same-line `&&` and `;` chaining had always worked, and the newline was the whole bug. Widening the scan required suppressing prose, and **every suppression mechanism proved unsafe**: a heredoc detector missed `<<<` herestrings, `<<` inside quotes and `<<` after a trailing comment; its quote-parity replacement missed backslash-escaped quotes; and comment dropping fails open in whichever order it runs relative to continuation joining, because bash decides comment-hood word-wise during lexing. All of it was deleted — `_scannable_segments` now joins odd-count backslash continuations and splits on `;`, `&&`, `||`, `|`, and nothing else. Comments and heredoc bodies are scanned, so prose naming a guarded command blocks and needs that op's hatch: a hatchable false block was chosen deliberately over a silent bypass.
- **Quoting and global options each defeated the entire guard module.** Every BLOCK pattern matched a bare shell token, so quoting a subcommand or a destructive flag evaded it — 12 forms measured ALLOWED at HEAD across all 11 guarded ops, including the commit and push blocks. `_normalize_git_segment()` now `shlex`-tokenizes each shell segment and re-evaluates every pattern against the normalized form as well as the raw one, applying only when the segment's first non-assignment token is `git` (normalizing every segment was measured to newly block ordinary `rg`/`grep` searches with no working hatch). Separately, `_GIT_OPTS` was a regex allowlist of five global-option forms, so any legal option outside it broke the anchor between `git` and the subcommand and allowed **all 16** guarded ops — five distinct forms were measured at HEAD, and 14 more besides. A two-character option defeated the whole module. Fixed as a class rather than instance-by-instance: the normalizer walks the token list after `git`, dropping global-option tokens and their separate-token values, repairing all 16 ops without touching a single BLOCK regex. Extending the allowlist was rejected — an enumerated allowlist that fails open is what produced the bug. Absolute-path invocation (`/usr/bin/git`) is closed too.
- **Guarded thirteen destructive git ops that were entirely unguarded, each measured before a pattern was written.** The guard hard-blocked the commit, push and even the recoverable stash paths, while the commands that actually destroy uncommitted work were not covered — the gap that let a dispatched commit agent destroy a fully reviewed working-tree diff on 2026-08-17. New blocks, each with its own hatch and per-segment scoping: hard/merge/keep resets (`CAST_RESET_OK`), non-dry-run cleans (`CAST_CLEAN_OK`), pathspec and forced checkouts (`CAST_CHECKOUT_OK`), worktree restores (`CAST_RESTORE_OK`), discarding switches (`CAST_SWITCH_OK`), forced removals (`CAST_GIT_RM_OK`), branch delete/move/force (`CAST_BRANCH_OK`), forced worktree removal (`CAST_WORKTREE_OK`), ref deletion, stdin payloads and ref overwrites (`CAST_UPDATE_REF_OK`), history rewrites (`CAST_FILTER_BRANCH_OK`), and the recovery path itself — reflog expire/delete (`CAST_REFLOG_OK`), collection with an explicit prune date (`CAST_GC_OK`), and non-dry-run prunes (`CAST_PRUNE_OK`). Checkout path-vs-branch is not decidable by shape, so the bare-pathspec case mirrors git's own disambiguation and checks the token against disk — which blocks the exact command from the 2026-08-15 incident where a read-only reviewer silently reverted the file it was reviewing. Two ops on the deferred list were **measured not destructive** and deliberately left allowed with regression fences asserting they stay that way (a cached-only removal leaves the modified worktree file intact; a sparse-checkout set removes only committed content). Stdin ref payloads are denied by default because they arrive invisible to a command-line scanner — denying by default beat documenting a hole.
- **A brand-new hard-block shipped with a complete single-command bypass, found inside its own unit.** The forced-removal block's `--cached` exemption used a bare `\b`, which fires on any word/non-word transition, so a pathspec merely *starting* with `--cached` disabled the entire block. The same defect class had already been fixed twice in the same file (`prune(?![\w-])` against `prune-packed`, `filter-branch(?![\w-])`), each with a comment explaining it — and the new block was written alongside them and did not inherit the lesson. Now anchored to a real shell token, with four regression tests and a mutation test confirming they fail against the old pattern.
- **Three pre-existing guard defects fixed alongside, all confirmed live at HEAD:** escape hatches were never scoped to the command they attached to (`_git_evaluate` returned on the first matching ALLOW, so one hatch voided every later op on the same line — evaluation is now per shell segment, matching how a real shell scopes a `VAR=1` prefix); trailing-boundary patterns `(\s|$)` were bypassed by adjacent empty-output command substitution; and clustered short flags hid the destructive flag, so a dry-run clean was blocked while a forced checkout was allowed.
- **`cast exec` dispatched every agent with CAST's entire PreToolUse pipeline disabled — and had never worked.** Both dispatch sites passed `--bare`, which per the Claude Code docs skips "auto-discovery of hooks, skills, custom commands, subagents, plugins, MCP servers, auto memory, and CLAUDE.md" — so the git guard, destructive-op guard, egress sentinel and every record-feeding hook were absent, not merely a permission gate. Bare mode also "never reads OAuth credentials or the system keychain": measured, `claude --bare -p` returns rc=1 `Not logged in` against the real `$HOME` while the identical non-bare call authenticates, and `ANTHROPIC_API_KEY` is set nowhere — so every `cast exec` dispatch had been failing at auth for an unknown period, unnoticed. `--bare` removed from both sites, with a structural guard (`tests/cast-exec-no-bare.bats`) scanning every tracked `scripts/` and `plugin/scripts/` file via `git ls-files`, because prompt wording has a measured 0% success rate at preventing regressions in this repo.
- **Six credential patterns added to redaction, and three plaintext-leak paths closed.** New: `STRIPE_KEY`, `SLACK_TOKEN`, `NPM_TOKEN`, `SENDGRID_KEY`, `GOOGLE_API_KEY`, `GENERIC_SECRET` (which detects quoted-key and fat-arrow forms like `{"password": "x"}` that previously evaded entirely). Backtick-fenced values were missed; a case-insensitive `<...>` placeholder lookahead bypassed any `<word>`-prefixed value; and trim-below-floor discarded entities instead of keeping the untrimmed span.
- **Two redaction patterns were dead code behind the `_PII_CANDIDATES` fast path, and the guard for that could not catch either.** `AWS_ACCESS_KEY` (`AKIA[0-9A-Z]{16}`) requires no digit, but `AKIA` was not a trigger — so an all-letter key in text with no other trigger character was never scanned and passed through in full plaintext, for months. `PRIVATE_KEY` repeated the shape: the pattern accepts a `BEGIN`-prefixed header with no whitespace while the trigger required `BEGIN\s`. Neither was an oversight in the assertion — both were **sampling failures**, because the superset ratchet's sample per pattern was hand-chosen, and `AWS_ACCESS_KEY`'s sample was AWS's own example key whose stray `7` satisfied the `\d` trigger. Each sample is now derived from the pattern's own parse tree, preferring letters over digits at every choice point so it is adversarial by construction; all 23 patterns are machine-derivable and the exemption list is empty, with two drift guards keeping it that way. Also fixed: `redact_regex` spliced right-to-left using indices stale w.r.t. the already-mutated string, so an inner replacement that *grew* the text made the outer replacement slice too early and leak a plaintext tail — a database URL redacted to `<DATABASE_URL>ppdb`.
- **Redaction was persisting the plaintext it had just redacted, to a directory named `redact-maps`.** `cast-redact.py` attached the raw matched text to each entity as `original`, and `write_redact_map()` wrote that array verbatim to `~/.claude/logs/redact-maps/`. Nothing reads the field; nothing reads the directory at all — it is write-only, and `original_hash` is what correlation would use, so there was no retention-vs-exposure tradeoff being made. Found on disk: 210 map files, 150 holding plaintext (all `PHONE_NUMBER` false positives, 146 of them 10-digit epoch timestamps — so no credentials were exposed, but a real AWS key match would have been persisted identically). Stripped at the write site; the 150 files purged separately under a verified backup gate. Stage 6's handoff-block excerpt also failed **open**, storing unredacted text when redaction failed; it now omits the excerpt. Stage 16's `summary`/`concerns` remain fail-open, documented in place and rated Medium rather than quietly left.
- **Nine live bypasses closed across all three trust fences.** CAST has three hooks that inject external content behind a trust fence and neutralize the fence's own tag in the body — and each had a different subset right, which is what happens when one idea is reimplemented three times instead of shared. The `SessionStart` journal hook used the weak exact-string `.replace()` form: of five probes only the exact-case close tag was neutralized. Its directive neutralizer covered `DISPATCH|CHAIN|REVIEW` — 3 of the 27 `[CAST-*]` tokens in this repo, case-sensitively — missing `[CAST-HALT]` (hard-blocks a session) and `[CAST-ORCHESTRATE]`; the live journal already contained 6 such tokens. The resume-inject hook's neutralizer was likewise case-sensitive while live plan files contain `[CAST-CHAIN]` and `[CAST-BUDGET-HARD-LIMIT]`, and its `<resume-distillate>` fence neutralized **nothing** of its own tag, so a close tag in a plan file broke out and everything after it read as unfenced session context — a security review had cited that fence as independent protection, having verified it was present rather than that it held. Finally, all three used `</?TAG`, which requires the tag name immediately after `<` or `</`, so three whitespace-separated forms all escaped. Widened to `<[^\S\n]*/?[^\S\n]*TAG` after two wrong turns worth recording (`\s*` closes every bypass but matches newline, joining a bare `<` at end of line to a tag name on the next; `[ \t]*` fixes that and reopens four, because Python's `\s` also covers NBSP, em-space and form-feed). The tests are bidirectionally mutation-tested — every earlier version of this pattern passed its own tests, because each suite only checked the direction its author was worried about.
- **`db-reader` lost its `Write` grant.** It held `Write`+`Bash` behind a prose-only read-only contract with no technical backstop. The agent-type-keyed PreToolUse guard (the alternative remediation) was found **infeasible** and documented as such: PreToolUse payloads carry no agent identity (`agent_type` is SubagentStop-only, `subagent_type` is readable only at the orchestrator's dispatch, `CAST_AGENT_RUN_ID` has zero writers), so building it would be fake enforcement that silently no-ops under concurrency. The prose is now honest that Bash SQL discipline remains a prompt-level contract, not technically enforced.
- **Egress sentinel exfil-pipe detection is now shell-aware.** `_bash_network_hits()` used a naive whitespace split plus basename match, which under-detected (no segment awareness) and over-detected (a network binary named inside a quoted string false-positived). It now reuses `cast-command-guard.py`'s tokenizer, identifying a network binary as a segment's command word **or** one of its argument tokens — keeping recall for re-exec wrappers (`nohup`/`env`/`xargs`/`find -exec`) and command substitution while suppressing the quoted-string false positive. Falls back to the pre-fix split if the tokenizer cannot load; the sentinel stays fail-open and advisory. The residual — a network binary named inside a re-executed quoted string — is documented in the docstring rather than implied covered.
- **Neon MCP wired read-only, with writes gated behind a recorded hatch.** `?readonly=true` is enforced server-side by Neon, so the restriction holds in headless and cron contexts where local hooks are bypassed or absent, and `deniedMcpServers` blocks the full read-write endpoint (live-probe verified to block the read-write URL while sparing the read-only one, so the restriction survives a service rename). Branch deletes route through `scripts/cast-neon.sh`, which requires `CAST_NEON_BRANCH_DELETE_OK=1` and records the bypass via `cast_ack.py` — the first real caller of the recorded-hatch primitive. **Honest correction shipped in the same release:** the Neon MCP server reports write mode and exposes `delete_branch`, `delete_project`, `run_sql` and `reset_from_parent` *despite* `?readonly=true`, because the OAuth scope granted at connect time beats the URL parameter. Write tools stay usable but nothing lands silently: `permissions.ask` prompts on the write verbs and the PreToolUse dispatcher notifies and records, firing **before** the `CLAUDE_SUBPROCESS` early-return so a dispatched subagent is covered. Classification is fail-closed — the safe-read list is an exact enumeration, so any unrecognised tool is unsafe by default, and `get_connection_string` is classified as a credential rather than a read.
- **Four low-severity hardening fixes:** `cast-memory-consolidate.py`'s `SAFE_COL` regex `$` → `\Z` (`$` matches before a trailing newline); `cast-memory-embed.py` gained the `_is_safe_url()` SSRF gate its sibling already had; `api.anthropic.com` and `raw.githubusercontent.com` added to the egress safelist; and `.githooks/post-merge`'s `CAST_POST_MERGE_INSTALL_CMD` eval documented as accepted risk. Exception breadcrumbs in `cast-pretool-dispatch.py` and the handoff redaction path use `type(e).__name__` rather than `str(e)`, to avoid embedding user content from `subprocess.TimeoutExpired` or `json.JSONDecodeError`; two sibling sites deliberately keep `str(e)` because reducing them would make a silently-disabled security guard undiagnosable.

### Added

- **`ack_events` gained a reader in the same release that gave it a writer.** It is indexed into `record_fts` under `kind='hatch'`, so `cast ask` answers "which repo used `CAST_RESET_OK`" from the record. The reader belonged in the unit rather than in a backlog: a written-but-never-read table is precisely what `cast-board.sh` was, and a backlog is how that one survived three months.
- **`scripts/cast-check-derived-counts.sh`** — one sweep that RECOMPUTES every derived count in the repo and names the stale ones with the command that regenerates them: `cast-stats.json`, the README badges and sentinels, the skip ledger's call-site **and** file counts, the agent roster count in `CLAUDE.md`, and the completions dispatch-table literal, which appears both in an assertion and in a test *name* where drift is silent. It recomputes rather than proxying — a "has this file changed recently" heuristic is exactly true and says nothing about whether the number in it is right. Mutation-tested by planting a stale count in each of the five surfaces and confirming the sweep names it. Wired into `self-lints` as enforcing, because a release moves more derived counts at once than any other change.
- **`cast review <agent-name-or-prefix> [--last N] [--json]`** — reads agent output back from the record. Subagent final output is lost in transport between agent and orchestrator while `agent_runs.response` held the full text the whole time, and nothing in `bin/cast` read that column. Prints response plus status, tool_uses, duration, branch and model, newest first, with honest zero-handling: no rows → `No agent runs match` (exit 0); NULL or empty response → metadata header plus `(no response recorded)` rather than silent empty output.
- **`cast agents --live`** — distinguishes a slow agent from a dead one by listing in-flight runs with elapsed time. Elapsed is the only live signal; `tool_uses`, `branch` and `model` are written at completion and are empty mid-run by design, and the fixtures were corrected to model that real in-flight row shape (measured NULL in 84/84 running rows) after the shared seed had given them completion-time values.
- **`cast rules sync` / `cast rules status`** and `scripts/cast-rules-sync.sh` — a human-in-the-loop `rules-core/` → live delivery path, closing the gap left by `install.sh`'s skip-if-exists copy. Dry-run by default (IN-SYNC / WOULD-UPDATE / WOULD-CREATE with per-file diffs); `--apply` backs up fail-closed and confirms interactively, or requires `CAST_RULES_SYNC_ACK` non-interactively. Never syncs `*.md.template`. A defect found during independent verification — `sync` and `status` blocks were byte-identical, so `cast rules status --apply` could write to live rules despite its help text calling it a dry run — was fixed by routing both through one implementation with `status` guarding the flag. `resolve_repo_root()` requires a repo-only marker (both `rules-core/working-conventions.md` **and** `install.sh`), so the installed copy cannot sync a stale snapshot over hand-tuned live config.
- **`scripts/cast_ack.py` + the `ack_events` table (migration 034)** — makes escape-hatch bypasses a recorded primitive. CAST had nineteen hand-rolled hatches (`CAST_PUSH_OK`, the whole `CAST_SKIP_*` family, `CAST_RULES_*_ACK`) with inconsistent semantics and no recording, and every new guard added a twentieth; the record is the product, so a bypass that leaves no trace is a hole in it. Bare `=1` is accepted rather than rejected, recording `has_reason=0` with a one-line stderr nudge — requiring a reason would have broken every existing invocation for no gain over recording what was actually given. The property that mattered most is that **recording can never change whether a gate passes**: `record_ack()` cannot raise, the CLI always exits 0, the git subprocess has a 5 s timeout, and a missing or unwritable DB degrades to a no-op. Landed with no caller wired, deliberately, so the migration could soak.
- **`scripts/cast-db-rollup.py` + `agent_runs_daily` and `mcp_calls_daily` (migration 032)** — rolls up agent and MCP trends before the prune destroys them. `cast-db-prune.py` deleted raw rows on a rolling window with nothing aggregating first, which is exactly why the 2026-07-06 cost-audit figures are unreproducible. The rollup uses an authoritative-window rule rather than a blanket monotone guard: days strictly newer than the prune cutoff are deleted and rebuilt from raw, while the cutoff day and older are insert-only. A blanket guard was tried first and proved wrong — `agent_runs.status` is part of the aggregate key but is mutated in place by the stale-run sweeps, so a run inserted as `running` and later flipped to `abandoned` was recorded twice, permanently (measured `SUM(runs)=2` for one real run), and the regression test is mutation-tested against that exact scenario.
- **`tools/justfile` vendored into the repo**, installed by `install.sh`. It previously lived only at `~/.config/just/justfile` outside the repo, which is why adding the rollup tables could not update its readers in the same commit — leaving them silently reading raw `agent_runs` and truncating at the retention window. `cost`, `model-mix`, `cost-weekly` and `model-drift` now read the rollup using `SUM(cost_usd)/NULLIF(SUM(runs),0)` (never `AVG`, which would average pre-aggregated group sums) and never union raw with rollup (which would double-count recent days). `window` reports **both** the raw and rollup spans. Every rollup-backed recipe prints a freshness timestamp and a human-readable `rollup_age`, because the rollup refreshes once nightly so the current day is always partial; the age uses a `TIMESTAMPTZ` cast, since a naive `TIMESTAMP` cast silently drops the UTC `Z` and under-reports staleness by the local offset (measured 1097 s vs the true 15497 s — it would report a stale rollup as fresh). Uniquely among install steps this one **overwrites** rather than skip-if-exists, because skip-if-exists is precisely what previously meant a merged reader fix never reached the live file — but it backs up first and aborts the step if the backup cannot be written, writes atomically, skips a symlinked destination, and disambiguates same-second backup names. A new `cost-outliers` recipe flags agents whose per-run cost exceeds N× the median, with a minimum-runs floor and no cost literal baked in.
- **`scripts/cast-verify-memories.py` + `scripts/cast_memory_meta.py`** — re-verifies file-level `verified_at` instead of letting it rot. CAST had two staleness surfaces and only the DB one was maintained; the file surface was only ever flagged, never re-verified, so stale flags re-accumulated every ~30 days forever. Resolves the concrete refs each stale memory names and classifies REF-BROKEN / REFS-OK / NO-REFS / EPHEMERAL-ONLY; `--apply` bumps `verified_at` on REFS-OK only and writes `verified_by: cast-verify-memories.py (refs-resolved)` alongside it, because a refs-resolved check is a weaker claim than a human confirming the memory is still true and the record should say which one happened. Report-only by default and deliberately not wired into any scheduler — an unattended bump is a verification claim made with nobody watching.
- **`scripts/gen-completions.sh`** — generates the shell-completion subcommand lists from `bin/cast`'s dispatch table. `completions/cast.bash` was stranded on a pre-v7 vocabulary, offering 8 subcommands of which 4 do not exist (`run`, `queue`, `audit`, `daemon`) while omitting 35 real ones; the `cast memory` sub-subcommands offered 4 of 9. Both bash and zsh regions are now sentinel-bounded and generated, the dead subcommands and their completion functions are removed, and the generator fails closed on missing sentinels or unmapped zsh descriptions rather than omitting silently.
- **Two new lint ratchets.** `scripts/cast-lint-source-guard.sh` detects unguarded `source` calls (see Fixed); `scripts/cast-lint-bash32-parse.sh` runs `/bin/bash -n` — the real 3.2.57 on macOS — over every `#!`-bash script before the `act` loop, catching 3.2 parse errors locally instead of after a 47-minute CI round-trip. It states plainly that the check is weaker on Linux, where `/bin/bash` is 5.x and cannot see 3.2-only failures. Recorded honestly: the incident narrative blaming heredoc-inside-`$()` is empirically false — that construct parses cleanly under 3.2.57 — and the verified 3.2-only construct is `;;&` case fall-through, with the original failure's root cause left as *unknown* rather than replaced with a fresh guess.
- **`scripts/cast-rules-drift.sh`** — a read-only detector comparing all 11 repo `rules-core/*` files against live, classifying CORE / TEMPLATE / LIVE-ONLY / MISSING-LIVE, wired advisory-only into `cast-maintenance.sh`. Concrete motivating case: `tests.md` and `shell.md` gained a HARD RULE in PR #313 and live still lacked it seven weeks later with no detection.
- **`scripts/cast-producer-contract-check.py` + a `db-contract` CI step.** `producer-contract.json` declared 7 "live" tables whose writer scripts no longer existed after the `.sh`→`.py` stage consolidation — the audit found 3, the new validator surfaced 4 more.
- **`scripts/cast-test-coverage-advisory.sh`** — a non-blocking pre-commit advisory naming which existing `tests/*.bats` reference each staged file under `scripts/`, `bin/`, `.githooks/` or `completions/`, after a session shipped a defect to CI by running only the suites its change *added*. Matches on repo-relative path rather than basename for signal-to-noise (187 tests would match `bin/cast` by basename vs 35 by path), and always prints a scanned-file count so a silent scan looks distinct from a clean pass.
- **`scripts/cast-hook-lib.sh`** — shared `cast_hook_read_stdin()` / `cast_hook_db_path()`, with two hooks migrated as proof of concept.
- **MCP tool-call observability.** MCP calls were captured by name only; they now record `mcp_server`/`mcp_tool`, an `args_summary` (key names and value shapes only, never values), `outcome`/`error_preview`/`result_size`, and `is_cloud_bound` — derived from the canonical `config/egress-policy.json` rather than transport type, because transport is an unreliable signal (the policy documents that `github` runs over local stdio yet calls `api.github.com`). `error_preview` is sanitized through `cast-redact.py` before truncation and fails closed, dropped entirely rather than stored raw, because truncation is not redaction — GitHub PATs and AWS keys fit inside a 120-character cap. Gated strictly to `mcp__*` so the ~1,300/day non-MCP hot path is untouched. Also fixes `session_id` to read the hook payload before the env var: 98.8% of audit rows previously recorded `unknown` and were unjoinable to `sessions`/`agent_runs`.
- **Raw `SubagentStop` stdin capture behind a directory switch.** Enabled by creating `~/.claude/cast/debug/stdin-capture/` and disabled by removing it — no env plumbing and no settings change, so it cannot switch itself on. Off by default, capped, and verified local-only (both `cast-overlay-sync.sh` and `cast-snapshot.py` use explicit allowlists that exclude `cast/debug`). Cap handling degrades in two deliberately **opposite** directions because the failure costs differ: a malformed `CAST_STDIN_CAPTURE_MAX` degrades to the default and never to "off" (an empty capture dir would otherwise read as "no events observed" — a conclusion drawn from an instrument that was never running), while a malformed count degrades to the cap and never to 0. This is what made the Wave I spoof-channel finding provable rather than INFERRED.
- **`response_excerpt` on SubagentStop reports.** The hook shipped only regex-extracted `Summary:`/`Status:` markers and discarded the full response, so a report lacking those markers reached the orchestrator as an indistinguishable empty husk. Measured over 30 days on 2,437 runs with recorded responses: 21.1% shipped `status:"UNKNOWN"`, 41.4% shipped an empty summary, 19.0% shipped the total husk. The excerpt is capped (`CAST_STOP_RESPONSE_MAX`, default 2000, floor 20, ceiling 20000), redacted **before** truncation, fail-closed, and gated on empty-summary-or-UNKNOWN so a successful extraction does not suppress it. The `Summary:` regex is now anchored to line start — the old unanchored form let mid-sentence mentions hijack the field and left `**` cruft on the common bolded form (364 of 1,414 matches over 30 days). The emitted block carries a trust fence, stated honestly as advisory prompt text and not an enforced boundary.
- **Byte-budget hard ceiling for `rules-core`.** The lint became a two-tier gate: the soft target (`CAST_RULES_BYTE_BUDGET`, 36864) still prints ADVISORY and exits 0; a new hard ceiling (`CAST_RULES_BYTE_CEILING`, 45056) blocks and exits 1 unless `CAST_RULES_BUDGET_ACK` carries a non-empty reason, which is echoed verbatim — sanitized for display only, so embedded newlines and ANSI escapes cannot forge adjacent log lines while the decision logic still reads the raw value.
- **Two launchd observer jobs** — `com.cast.misfire-audit` (weekly, `misfire rank`) and `com.cast.looptrip-scan` (nightly 04:45, `looptrip scan`), both fail-open. `CLAUDE_CODE_MAX_SUBAGENTS_PER_SESSION` is pinned at the CLI's live default (200) as a runaway-fan-out backstop; an earlier draft also added `CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS`, which security review binary-verified does not exist and removed rather than ship an inert key on a protected surface.
- **`skills/seo-checklist`** — SEO/GEO reference skill (metadata, structured data, technical SEO, Core Web Vitals, `llms.txt`, LLM-quotable content structure), cross-referenced from a proportionate `frontend-qa` spot-check bullet. No new agent; `frontend-qa` remains a read-only per-file reviewer.

### Fixed

- **63% of every recorded protocol violation was a well-formed handoff.** `cast_handoff_parser` tolerated markdown in enum VALUES — `**DONE**` normalises to `DONE`, with a comment explaining that agents mean the plain token — and never applied the same tolerance to KEYS. So `**files_changed:** a.py` partitioned on the first `:` into the key `**files_changed` and the required field read as absent, and `files_changed:` with a bullet list beneath read as present-but-empty because the bullets carry no `:` of their own. Measured on the live table: 1,629 of 2,555 `agent_protocol_violations` rows, burying the real ones (`missing_field:blockers`, `invalid_value:status=APPROVED`) roughly 40:1. `_normalize_key()` now strips the decoration agents actually write — emphasis, list markers, JSON quotes — and folds whitespace to `_`; a list beneath a valueless key becomes that key's value. The tolerance cannot manufacture a pass: `files changed` maps onto the required field because that is plainly what was meant, while `files staged` becomes `files_staged` and stays the genuine violation it is, and a guard stops a bulleted `- **status:** DONE` being swallowed as another list entry, which would have destroyed a required field the fix exists to recover. Fixed in both copies — the inline fallback in `cast_subagent_stop.py` runs precisely when importing the canonical module has failed, so it cannot import it — with a parity test alongside the existing status-enum one. Replaying the 1,629 historical rows, 1,221 parse clean; the residual is dominated by `raw_excerpt` truncation in the replay itself. Historical rows are left alone by decision.
- **`cast verify-chain` reported tamper for 244 of 929 links, and not one was tamper.** Level-2 attestation re-derived `session_digest` from LIVE data, joining `sessions`, `agent_runs`, `file_writes`, `routing_events`, `quality_gates` and four integrity tables — none of which are immutable. `cast-db-prune` deletes `agent_runs` while `provenance_chain` is never pruned (the oldest surviving `agent_runs` row is 2026-07-28, and July links verified 40% broken against August's 9% — a cliff, not a coincidence), and `cost_usd`, `tool_uses`, `model` and `status` are backfilled at completion, which is why recent links broke too. A permanently 26%-red chain carries no information: an operator cannot separate a real edit from CAST's own writers, the same defect class as a gate that has never failed, in the mirror-image form of one that can never be green. `provenance_chain.receipt_json` (migration 035) now freezes the exact serialization the digest was taken over, so verification digests the stored payload — a question about the ledger, with one right answer. Live-data divergence is still checked but classified: fields written once at session start (`id`, `project`, `project_root`, `started_at`) cannot drift benignly and are still reported as tamper; everything else is reported as drift and passes. Dropping the live check entirely would have been a false-negative trade, and the pre-existing test that edits `sessions.project` to 'HACKED' is what caught that. Links predating the column report `unverifiable`, never BROKEN, and are not unguarded — level 1 covers every row — with `--require-attestation` for callers that need every link attestable.
- **`cast-ask-index.py --rebuild --kind K` deleted every kind and reindexed one.** The `--kind` filter was applied to the source list, but the `DELETE FROM record_fts` above it was unscoped and ran first: 18,162 rows across eight kinds stood to be destroyed to rebuild any one of them. A known sharp edge that became a likely one when the `hatch` source landed beside it and gave a routine reason to type the flag. The clear is now scoped when `--kind` is given and left unscoped when it is not — correct there, since every kind is being reindexed and an unscoped clear additionally sweeps kinds this version no longer produces. The identical unscoped `DELETE FROM record_embed` in `_embed_pending` is fixed the same way and is worse in kind, since those are Ollama embeddings the run does not recompute for the other kinds.
- **A lost subagent response is recovered from its own transcript.** Every path feeding `response_text` read the payload, so a transport loss left it empty, stage 16 emitted nothing, and the orchestrator saw a silence it could only resolve with a manual `cast review`. Measured over 14 days: 264 DONE runs stored no response, and all 264 had the transcript on disk. The reaper has always had a transcript recovery, but it targets `status IN ('failed','abandoned')`, so a DONE run was never a candidate. Stage 2 already reads the transcript line by line for token counts, so the last assistant turn is captured in that same pass and used only when the payload supplied nothing — tagged `[recovered-from-transcript]`, because its provenance differs from a message the agent actually handed back. `ctx.output_full` is deliberately untouched, so the truncation, completeness and protocol stages keep classifying the payload they were given.
- **Three documents told orchestrators not to run the review gate, on a premise this release made false.** The `cast-conventions` skill asserted that `test-writer`, `debugger`, `backend-writer` and `frontend-writer` "self-dispatch `code-reviewer` internally — do not double-dispatch from the main session", `code-reviewer.md` said "Do NOT dispatch from orchestrating session" for the same reason, and `planner.md`'s manifest template instructed `backend-writer` to dispatch the reviewer itself. At the spawn-depth limit the `Agent` tool is withheld from subagents entirely, and `code-reviewer` is declared `background: true`, which an in-process teammate cannot spawn at all — so an orchestrator following that instruction would have run the review gate **nowhere**. `test-writer.md` said nothing about dispatch at all, leaving the skill's incorrect claim as the only written statement about its gate; it now carries the contract.
- **`record_ack` returned False for three different outcomes and only one was benign** — the hatch was not used, `cast_db` was unavailable, or the write failed. The latter two now log to `~/.claude/logs/`; a legitimate bypass going unrecorded is exactly the hole the primitive exists to close, and it produced no signal anywhere. Exit status is unchanged at 0: recording must never alter whether a gate passes.
- **`commit.md`'s exit-code contract enumerated only 0/1/2**, so 127 (no `python3`), 126 or 137 fell through the prose, and the natural reading of "not 1 and not 2" is the dangerous one. Any other code is now explicitly BLOCKED — a gate that could not run has not passed.
- **The memory verifier called a generated mirror an ambiguity.** `plugin/` is regenerated from the repo, so every bundled file has a twin and a ref naming one matched twice by construction — `planner.md` resolved to two candidates that are the same file. Mirrors are now collapsed only when they are the sole cause of the tie; a ref with two genuine sources stays ambiguous and stays reported, because picking one is a guess. Of 38 stale memories the tool now classifies 8 RETIRED (each with the commit and date that deleted the file), 5 EPHEMERAL-ONLY, 9 REFS-OK, 2 NO-REFS, and leaves 13 for a human.
- **The bash-3.2 parse lint was correct, scanned the right file, and nothing ran it.** Its only caller was `make ci-local`, which needs Docker and act, so in practice it never ran — and it is deliberately excluded from CI for a sound reason: on Linux runners `/bin/bash` is 5.x and cannot see 3.2-only failures. It now runs in `.githooks/pre-push`, which is its real home, since macOS ships `/bin/bash` 3.2 while a bare `bash -n` here resolves to Homebrew 5.3. Verified by reintroducing the defect class it exists for — an apostrophe in a comment, inside a quoted heredoc, nested in `$( )` — where `bash -n` returned 0, `/bin/bash -n` found the error, and the lint blocked. On Linux it INFO-skips rather than passing, because a green result there would assert something that platform cannot test.

- **The hook-contract gate never executed the destructive-op guard it was supposed to validate.** `cast-validate-all-hooks.sh` resolved a hook command by stripping a leading `bash ` and taking everything before the first space. The guard is registered as `python3 ~/.claude/scripts/cast-pretool-dispatch.py`, so the strip yielded the bare word `python3`, failed an `-f` test, and was skipped with a WARN **while the gate exited 0** — and that hook enforces every irreversibility interrupt in the ledger. Arguments were discarded too, so `cast-audit-hook.sh` — registered twice, once `--mode pre` and once `--mode post` — was validated twice as `pre` and the PostToolUse contract was never exercised, while the summary counted never-executed hooks inside "validated N". All 29 CAST hooks are shell form per the docs, so the gate now invokes them the same way. Executability is decided by a pre-execution existence check, **not** by exit code: exit 2 is a legitimate PreToolUse block, and `python3 <missing.py>` exits 2 rather than 127, so an exit-code-only rule reports a missing script as ok. An unrunnable hook is now a FAIL, and executed vs skipped are reported separately.
- **The session-end prune had been failing on every run.** Three of the block's eight `DELETE`s targeted tables that do not exist (`stream_hook_events` was dropped by migration 015; `worktree_events` and `cast_events` have no `CREATE TABLE` anywhere in the repo), so `sqlite3` reported "no such table", continued, and exited 1 — with the status swallowed by `2>/dev/null || true`. A real prune failure from a locked or corrupt DB was indistinguishable from normal operation. The BATS fixture created all three tables in `setup()`, which is why this stayed green over a block that had been failing in production. Failures now capture the real exit code and log via `_log_error` while the block stays fail-open.
- **Nine timestamp comparisons were aimed a day off, and one `cast doctor` check could never fire.** Columns stored ISO-8601 `YYYY-MM-DDTHH:MM:SSZ` were compared raw against `sqlite3`'s space-separated `datetime('now',…)`; because `T` (0x54) sorts after ` ` (0x20), `<` under-matched and `>=` over-matched by up to a day. The "silent truncations (maxTurns)" doctor check compared raw `started_at`, so its stuck-running arm matched nothing and had **never once** reported a pre-reaper truncation — probed against a genuinely 3 h-stale row in production format, the raw compare matched 0 and the wrapped compare matched 1. Storage format was re-derived per column from the live DB rather than assumed: `dispatch_decisions.created_at`, `quality_gates.created_at` and `completeness_events.created_at` are genuinely space-format and are deliberately left raw. Wrapping also closed a pre-existing data-loss path — a row with an empty `started_at` previously satisfied the raw compare and was pruned regardless of age. **The pre-existing tests passed only because their fixtures stored space-separated timestamps rather than production ISO-T/Z**, so they never exercised the bug they appeared to cover.
- **Three uncoordinated stale-run reapers collapsed into one owner.** All three matched only `status='running'` plus staleness with no agent or session correlation, so whichever fired first won and the identical event — `SubagentStop` never firing — landed as `abandoned` or `failed` depending purely on timer phase. `cast-abandon-stale-runs.py` is now the sole reaper (the only one with transcript recovery, incident emission and a correct threshold), verified loaded and actively reaping in the real launchd domain before the other two were removed. The reaping `UPDATE` in `cast-session-end.sh` could never have done its job anyway — the ISO-vs-space compare above meant it reaped only rows from a strictly earlier UTC calendar date; re-adding that exact line as a mutation leaves the new regression test green, which is how the line was proven inert. Historical rows are deliberately left as-is because `status` is part of `agent_runs_daily`'s primary key and rewriting the 52 legacy `failed` rows would desync the rollup; readers accept both values. Its documented cadence had also been wrong since v9.5.2 (`StartInterval` moved to 7200 on 2026-07-09 and the prose was never updated) — and the replacement figure was wrong too: measured against the live record, 17 of 41 reaped rows (41%) exceeded the ~4 h worst case, max lag 18.8 h, with three rows sitting `running` for 59 h across a weekend. Cause: `RunAtLoad=false`, so a powered-off host neither sweeps nor catches up on boot. `RunAtLoad=true` gives one catch-up sweep, and the docstring now states ~4 h is a **floor**, not a bound.
- **`agent_runs` rows that can never be closed.** The SubagentStart hook inserted a row even when the payload carried no agent name, no `session_id` and no `agent_id`; such a row is unmatchable by the stop hook and sat `running` until a reaper aged it — 19 rows in the retained window, none ever DONE. The INSERT is now gated on agent identity, keeping the event file as the forensic trace. A second defect found while testing the first: **`IFS=$'\t' read` collapses an empty middle field**, because a lone tab is still IFS-whitespace, so a payload with an `agent_id` but no session parsed as `SESSION_ID=<agent_id>, AGENT_ID=''` — which both defeated the new gate (dropping a row that *was* closable) and wrote the `agent_id` into a column with an FK to `sessions(id)`. Emitter and reader moved to ASCII unit separator `0x1f`, which is non-whitespace and preserves empty fields. Session matching is now null-safe at all four `agent_runs` sites: the start hook wrote SQL NULL while the stop hook bound `''`, and `NULL = ''` is never true in SQLite — binding NULL is equally wrong, so the `IS` operator is used.
- **782 of 2,158 `dispatch_decisions` rows were stuck `pending`, and the naming convention was the cause.** Rows are written at `PreToolUse(Agent)` with `chosen_agent = tool_input["subagent_type"]` and closed at `SubagentStop` by matching that against the payload's `agent_type` — but when a dispatch carries a custom `name=`, Claude Code puts the **name** in `agent_type`, so the exact match never fired. The daily rate tracked `__`-naming adoption exactly (08-15 100%, 08-16 93.9%, 08-20 18.8%), and it was reproduced on live traffic rather than a fixture. Migration 033 adds a nullable `dispatch_name` column captured from `tool_input["name"]`, mirrored in `cast-db-init.sh` so fresh-install and migrated DBs cannot fork, with the INSERT falling back to the original 5-column form on an unmigrated DB — without which the swallowed `OperationalError` would have silently stopped recording **every** dispatch row. `dispatch_name` is charset-gated and screened through `cast-redact.py`, fail-closed to NULL, because the name charset is a superset of AWS-key and GitHub-PAT alphabets and cast.db can sync off-machine. The consumer half matches exactly on `dispatch_name` using `=` rather than `IS` (so a NULL can never be captured by the exact step), falling back to the FIFO `chosen_agent` match widened with `? LIKE chosen_agent || '\_\_%' ESCAPE '\'`. The `ESCAPE` is load-bearing, not decoration: `_` is a LIKE wildcard, so unescaped, `code-reviewerXY-unit-a` would match `chosen_agent` `code-reviewer` and close a different agent's row.
- **`__`-named reviewer dispatches could not satisfy the approval gate.** The dispatch-naming rule requires roster dispatches be named `<agent-type>__<label>`, but `cast_check_approvals`'s Tier-2 fallback matched the agent name by exact equality — so a reviewer dispatched as `code-reviewer__fix-x` could never satisfy a `code-reviewer` requirement, and the commit agent BLOCKed twice reporting a review as missing when it had run and passed. The gate did not fail open, but it named the wrong cause: an operator reading it concludes the reviewer never ran. Widened with an anchored `LIKE … ESCAPE`, escaping `\` then `%` then `_` — without which `code-reviewer2b` would satisfy a `code-reviewer` requirement.
- **Zero of 75 `failed`/`abandoned` runs preserved any output — 67 of them still had their full transcript on disk.** `SubagentStop` never fires on the abort path, and none of the stale-run sweeps ever touched `response`. Recovery is now an idempotent backfill keyed on **row state** rather than a step inside one sweep's flip, since three sweeps reach these rows and scoping to one would strand every row the others got first. It prefers the agent's last prose over its last tool call (taking the terminal message recovered a stray `git ls-remote` invocation while the agent's actual report sat in earlier text blocks — measured, not theorised), tags genuine `StructuredOutput` deliverables distinctly from an incidental terminal tool call, never overwrites a real response (guarded in both the SQL predicate and the Python), and degrades per-row so one bad file cannot stop the sweep. The explicit marker is kept for the 8 rows with no transcript, because an honest statement of absence beats silence. Measured against a copy of the live DB: 0 → 67 of 89 rows recover genuine prose, idempotent on a second run.
- **`agent_runs.response` was empty for 462 of 2,909 DONE runs (15.9%) — 99.6% of them Workflow stages whose terminal turn is a tool call.** `parse_input()` extracted only `type=="text"` blocks plus three flat fallback fields, none of which exist on a tool-call turn; the content sat intact in the transcript and was never looked at. Not a write failure — the same `UPDATE` wrote correct `tool_uses`, `cost_usd` and `model` for those rows. The terminal `tool_use` block's `input` is now recovered, tagged `[structured-output:<name>]` or `[last-tool-call:<name>]`. **Recovered content is fenced out of the verdict classifiers**: `output_full` feeds `compute_gate_match`, whose verdict flows to `CAST_GATE_MATCH` → a status file → `_agent_completed_this_session`, which clears `requires_agent` BLOCK policies for DONE — so recovering content without the fence meant an ordinary `{"status": "DONE"}` payload, or a shell command containing the word, would write a policy-clearing verdict the agent never gave. A `response_is_structured` flag excludes it, leaving classification bit-for-bit identical for every run.
- **Same-second event filenames silently overwrote each other.** All four event-filename builders used a second-resolution UTC stamp, reproduced directly: two back-to-back payloads left one file. The events directory is the forensic trace CAST falls back on when a DB row is absent, and it under-counted precisely during bursts — which is when anomalies arrive — so any figure derived by counting event files was a floor. A disambiguator is inserted between the leading timestamp and the existing suffix so the `%Y%m%dT%H%M%SZ` prefix stays byte-identical and leading, and every existing glob still matches.
- **`cast tidy` deleted `agent_runs` rows from the live record with no backup and no gate**, unattended nightly at 03:00 via launchd, with `--dry-run` opt-in so destructive was the default. A confirmation prompt would be the wrong shape — it would hang or be bypassed under launchd — so it mirrors `cast-db-prune.py`: run `cast-db-backup.py` first, delete only on exit 0, otherwise skip, log, and continue to exit 0 to preserve the launchd contract. The subprocess is bounded at 120 s in Python (no cast plist carries a timeout key and `KeepAlive` is false, so launchd would not reap a hung job, and `timeout(1)` is absent on stock macOS). Every malformed timeout value fails closed.
- **The prune now depends on the rollup, fail-closed.** `_pre_prune_rollup()` runs after the backup gate and before any delete; rollup failure skips all four delete steps and VACUUM, exits 0 to preserve the launchd contract, and names the DB-growth consequence in the ERROR log. It validates the payload (parseable JSON, dict, `dry_run is False`, four count keys present/int/non-bool/non-negative) and **scrubs `CAST_DB_ROLLUP_DRY_RUN` from the child environment** — an inherited dry-run made the real rollup write nothing, exit 0, and report would-be counts while the prune deleted the rows those counts described. Child output is escaped in both gates' ERROR logs so multi-line child errors cannot inject unprefixed lines into the prune log.
- **The memory verifier was calling refs broken that were sitting on disk — 63 of the 178 it flagged, a 35% false-positive rate.** A first version searched only cwd- and `$HOME`-relative paths (most of the misses were in `scripts/`); refs now resolve against an explicit, ordered, named root list so a REF-BROKEN claim is auditable. Two further gaps: `claude/`-prefix refs were never checked against the pseudo-namespace fallback, and repo-suffix matches resolved candidate paths that do not exist — multi-hit suffix matches are now reported ambiguous and stay REF-BROKEN rather than resolving to an unchecked guess. Separately, the project-dir encoding flattens `_` and `.` to `-` as well as `/`, so a directory named `report_v2.0` encodes as `report-v2-0` and never decoded; `decode_project_dir()` gained a bounded second pass (36 extra `isdir()` probes maximum, constant regardless of path depth — never an unbounded walk). And 33 refs pointed at ephemeral session artifacts destroyed by the 2026-06-02 and 2026-06-11 `~/.claude` wipes: those memories correctly recorded a pointer to something that later ceased to exist, which is not the memory rotting, so a new EPHEMERAL-ONLY class reports them separately and is never `--apply`-bump-eligible. Real corpus: 29/8/2 → 22 REF-BROKEN / 10 REFS-OK / 2 NO-REFS / 5 EPHEMERAL-ONLY.
- **`source X 2>/dev/null || true` aborted under Apple's bash 3.2.57.** With `set -e`, 3.2.57 treats `source <missing-file>` as fatal even as the left operand of `||` (bash 4+ does not), so every graceful-degradation source aborted on macOS whenever the lib was absent. 11 call sites across 10 scripts converted to the existence-guarded idiom; `cast-guard-lib.sh`'s header had been documenting the broken convention and was rewritten.
- **The Python unit suite was writing synthetic rows into the live `~/.claude/cast.db`** — measured `routing_events` +2 per full `unittest discover`, with 16 fixture rows accumulated over multiple runs. Root cause: six `tearDown` methods called `os.environ.pop('CAST_DB_PATH', None)` unconditionally, while two modules set `CAST_DB_PATH` at **module-import** time — so once popped by an early teardown, modules later in alphabetical discovery order silently fell back to the real DB. All six now save in `setUp` and restore in a `finally:`. A ratchet test sorted alphabetically last observes pollution from every other module and lints siblings for unguarded pop/del, reporting `file:line` — catching invisible leaks that row-delta symptoms would never surface.
- **`make ci-local` ran the BATS suite three times (~2.5 h) and could silently skip its only hook-contract coverage.** The `contract-test` and `hook-contract-validation` act jobs both declared `needs: bats`. `contract-test` is advisory-only by construction (`|| true` plus `continue-on-error: true`) and was dropped outright; `hook-contract-validation` is a real gate and was preserved as a direct command — but *after* the loop, so when `python-unit` (the loop's last job) failed, the loop's `exit 1` aborted make and the hook gate never ran, silently. Both now run directly **before** the loop as unsuppressed recipe lines. `python-unit` leaves act entirely: PyYAML is absent from `catthehacker/ubuntu:act-latest` but present on GitHub's `ubuntu-latest`, so under act it was permanently red for a reason unrelated to any regression — a gate you learn to ignore. Guarded by a hermetic ratchet that copies the real Makefile into a temp dir, stubs `act`/`docker`/the validator, and asserts the gate still runs when act fails.
- **Two generators could rewrite the wrong repository's tracked files.** `gen-completions.sh` and `gen-rules-manifest.sh` both resolved their root with a bare `cd "$(git rev-parse --show-toplevel)"`, which without `-C` resolves from the **caller's** cwd — so a copy run from inside a different repository would silently rewrite that repository's files. Both now anchor to their own location and fail closed when that directory is not inside a git repo. Two two-repo regression tests place a generator copy in repo A, run it with cwd set to unrelated repo B, and assert B's tracked sentinel is byte-for-byte untouched.
- **`gen-plugin.sh` bundled the working tree, not the index.** Anything untracked or gitignored under `skills/` or `commands/` was bundled into the committed `plugin/` mirror — live case: the third-party `skills/neon` and `skills/neon-postgres` installed via `npx skills` are gitignored, and a regeneration would have committed them into a public repo and moved the bundled skill count 18 → 20. Ignoring a path closed one route, not the class: both sites now source from `git ls-files`, which is also how `cast-stats-lib.sh` already counts skills — bundler and stats gate had been encoding one policy in two mechanisms that disagreed, and the disagreement was the bug. Fails closed on a git error or non-work-tree rather than falling back to a working-tree copy.
- **The resume distillate shipped `{{placeholder}}` slots into real resumes** — a continuity leak dressed as a continuity tool. §1, §4 and §5 are now populated at generation time from the record; where nothing is derivable it says so explicitly rather than emitting a placeholder or a confident guess. `agent_runs.status` never holds the literal `DONE_WITH_CONCERNS`, so concerns are detected from the `Status:` line in the recorded response. The test asserting placeholders were present is inverted to assert they are absent.
- **`cast_write_status()` failed under zsh**, where `status` is a reserved variable like `$?`. Renamed, with a regression test that runs under a real zsh subshell.
- **`cast doctor`'s redaction-failure check could never be cleared.** It counted `[REDACTION_FAILED]` marker rows with no `resolution_status` filter, so no operator action could clear it short of deleting incident rows — making the record lie to silence the monitor. It now counts only unresolved rows; triaged rows emit a visible `[ok]` line rather than silence; NULL/empty/unknown counts as unresolved; and SQL errors surface as INFO, never a false green. `CAST_SCRIPTS_DIR` and `CAST_AGENTS_DIR` were also silently ignoring every override — a documented `CAST_AGENTS_DIR` export in the doctor's own test file had been dead code for months.
- **The status enum rejected a valid contract value.** `NEEDS_CONTEXT` was added across the agent roster on 2026-07-10 but the validators in 5 locations were not updated, producing **41 rows of false-positive protocol violations** spanning 2026-07-02 to 2026-08-04 that marked compliant agents as violators. All copies updated, with a parity test to prevent divergence, and the parser now tolerates markdown emphasis and trailing prose. Separately, fail-closed redaction discarded its only diagnostic evidence along with the raw text, leaving two live incidents permanently unroot-causable; a content-free breadcrumb (exception class name, input byte length, hardcoded site label) now survives.
- **The `~/.claude/backups` advisory told operators to do something harmful** — migrate config snapshots into a DB-backup directory that contains zero `.db` files. Removed. The prune path in the same script now uses an explicit `20*-*` allowlist rather than a catch-all inside the twice-wiped `~/.claude`, and logs each path before deletion instead of swallowing `cast_safe_rm`'s refusal diagnostics.
- **`install.sh` printed "Skipped (exists)" for rules whether live was byte-identical or arbitrarily stale.** A report-only drift WARN now names the drifted files and points at `cast rules sync`. Skip-if-exists is deliberately unchanged — unattended overwrite of hand-tuned live rules is the wipe-class risk. `cast doctor`'s rules-drift check had a related defect: it iterates `~/.claude/rules-core/`, which `install.sh` populates with a hardcoded three-file subset, while the repo holds nine CORE files — so it was structurally blind to six of nine while printing an unqualified "in sync", a verdict that for those six **could not fail**. It now prints how many baseline files were actually compared.
- **`tests/run.sh` fell through to PASSTHRU on a bare positional argument**, silently running the full suite — the mechanism behind two `~/.claude` wipe incidents. Now fails closed. `run.sh` also gained a fresh-clone preflight that checks for `load.bash` in both bats submodules (an uninitialised submodule leaves an empty directory, which a bare `[[ -d ]]` would wrongly pass) and exits with the exact remedy — gated on `.gitmodules` presence so synthetic fixture repos are correctly exempt.
- **A BATS fixture must never contain the `@test` token at any indentation.** `cast-count-planned-tests.sh` counts only `^@test` while CI's bats parses `^[[:space:]]*@test`, so indenting a fixture's marker to satisfy the counter is exactly what makes bats read it as a declaration in the outer file — two fixtures sharing a name aborted the whole `make ci-local` run, green locally on Bats 1.14.0 which does not do this. Fixtures need only the path literals the code greps for.
- **Ref-overwrite guard tests leaned on ambient repo state.** Overwriting a ref is destructive only when the ref already exists, so the tests shelled out to `git rev-parse` in the process cwd and used this repo's `refs/heads/main` — which exists on a developer checkout but not in a detached CI checkout, so the guard correctly saw a ref *creation* and allowed it. The guard was right; the tests were not hermetic. Two sibling tests were worse than the red one: they asserted ALLOW, and in CI everything of that shape was allowed, so they passed for a reason unrelated to what they claimed to check.

### Changed

- **`code-writer` retirement completed across every surface.** The 22 → 27 roster split shipped in v9.5.3 left a ghost reference in enforcement config (`chain-map.json`, `agent-groups.json`, `ATTEST_ENFORCE_AGENTS`), validation, 8 agent definitions, 6 scripts, 2 skills, 2 commands, agent contracts, schemas, 11 docs files and the eval fixtures. `cast-validate.sh` Check 13 now cross-checks `agent-groups.json` against `ATTEST_ENFORCE_AGENTS` so this drift class cannot recur silently.
- **`rules-core/` reconciled with live in both directions.** The repo copy — which is the restore source after a wipe — had drifted stale in 7 of 10 hunks and would have reverted the BATS temp-`$HOME` rule from "permanent" back to "conditional on a pending fix", restored unreproducible cost figures that must not be re-cited, and re-added the github MCP that was explicitly removed. Three cases where live was the more accurate copy were absorbed the other way. New rules recorded from real failures this cycle: the `<agent-type>__<label>` dispatch-naming convention; the two causes of agent silence and how to tell them apart; checking `agents --live` before re-dispatching; the orchestrator-run review gate as the single documented path; the premise-vs-mechanism ("proxy") rule and the mutation-test rule; the `@test`-in-fixtures trap; and exit-code masking widened from `tee` specifically to **any pipeline as the last command**, after it was re-hit in a displaced form where a correctly-redirected run still reported 0 because the final command was `echo "$?" | tee -a "$LOG"`. The retention paragraph headed "Measure, don't remember" was itself remembering: it claimed a rolling 30-day window when `CAST_DB_PRUNE_DAYS` has defaulted to 90 since 2026-07-04, conflating the prune **window** with the **retained** span — a distinction that matters, because a v10 release criterion had been written as something nothing in a 30-day-deep DB could satisfy against a 90-day window.
- **OTEL retention default lowered 30 → 20 → 10 days**, and `CAST_PRUNE_OTEL_DAYS=10` pinned in `macos/cast-db-prune.plist` so the scheduled prune's window is deterministic rather than drifting with ambient env.
- **README rewritten for accuracy.** The project's thesis is honesty, which made its own unsupported claims the sharpest liability. Two independent fact-audits found three **false** claims (a "good first issues" invitation to a label with zero open issues, via a *closed* pinned issue; an `apt-get` package for bats that does not exist; a `rules-personal/` directory not in the repo), two **stale** ones (it told every visitor CAST had been in maintenance mode since v9.5 while 39 commits and ~42k insertions of v10 landed, the most recent the same day; and the 64.6% agent-spend figure that `rules-core/working-conventions.md` explicitly retracts with "Do not re-cite it" — the README was the last place citing it), and two unverifiable headline cost stats whose cited source contained none of the figures. The economics section now states its measurement window, says plainly that the figure is not reproducible today because retention pruned the rows, and publishes the `just -g window` / `cost` / `model-mix` recipes so a reader measures their own data instead of trusting a frozen literal. **The second audit found five further defects introduced by the rewrite itself** — an unsupported `cast doctor` claim, a false "the runner CI uses", a dangling concept-link, an illustrative figure that failed the tool's own integer arithmetic, and a demo block whose shape had drifted from real output. Prose down ~33% with every substantive claim retained.
- **`infra-writer` restructured** from a flat responsibilities list to a numbered workflow branching by artifact type, with a Status routing section naming four failure modes and their fallbacks — raising it 18 → 22 on the agent-quality rubric, so all 26 scored agents now clear 19. The rubric itself gained scores for the 13 previously-unscored agents and replaced its "all agents score 19+" hedge with the actual distribution.

### Removed

- **`scripts/cast-command-guard.sh`** — a 327-byte PreToolUse wrapper superseded by `cast-pretool-dispatch.py`, never wired (settings assert its absence), whose only added behavior was a `CLAUDE_SUBPROCESS=1` bypass the Python deliberately lacks. Removal was verified to **strengthen** enforcement. Three architecture docs that still described it as live were repointed, and the 97-call-site test suite retargeted. The canonical `CLAUDE_SUBPROCESS` ledger in `cast-protocol-spec.md` §2.5 and `docs/escape-hatches.md` were corrected in the same pass: both claimed the git guard and command guard **skip** under `CLAUDE_SUBPROCESS=1`, which is false and dangerous — someone could have "restored" a headless bypass as if it were spec. Those guards fire unconditionally; only Write/Edit-policy, egress and dispatch-capture skip.
- **`scripts/cast-stats.sh`** — zero callers repo-wide and in live `~/.claude`, and the measurement it carried was wrong: `--brief` counted event **files** as completed agent runs, reading 371 "agents today" against 153 real `agent_runs` rows, because most of those files are SubagentStop heartbeat ticks. Its own comment asserting otherwise was false. Deleted rather than fixed, since nothing consumed it. Noted honestly: the repo's orphan lint did not catch this because it matches a bare basename substring, so a comment mention counted as a caller (tracked as J-10).
- **`config/routing-table.json` retirement completed.** PR #152 deleted the file and its two readers in June but left three surfaces describing the dead mechanism plus a live artifact on every machine installed before then — including a false claim in `code-reviewer.md` that "routing-table post_chain fires code-reviewer and security in parallel", and an orphaned test fixture whose comment cited a "Check 11" that does not exist. `install.sh` gained the missing retirement line.

### Performance

- **Python cold-start consolidation.** The SessionStart hook went 3 synchronous `python3` heredoc blocks → 2 (the banner block stays separate for its distinct stdout contract); redundant `python3 -c` invocations were merged in `cast-exec.sh` (5 sites → fewer, via tab-separated single-spawn extraction), `cast-upgrade-check.sh` and `cast-managed-agent.sh`. Sites parsing distinct inputs at distinct control-flow points were deliberately left alone rather than restructured for a mechanical dedup. **The regression guard for this was itself false-green**: it counted only `python3 -c` and was blind to `python3 <<` / `python3 - <<` heredoc spawns; extending it surfaced three files with previously invisible heredoc debt, grandfathered at true counts.
- **`cast-mcp-server.py`** `_resource_schema` N+1 COUNT loop → 2 batched queries with per-table fallback, output shape preserved. **`cast-db-prune.py`** reclaims freed pages via VACUUM, guarded to run only when rows were actually deleted. **`cast-memory-validate.py`** and **`cast-db-routines.py`** cap unbounded `SELECT *` reads with defensive LIMITs and stderr cap-hit warnings, so truncation is never silent.

### Audit / process notes

- Three `/cast-audit` remediation batches landed (2026-07-22, and 2026-08-04 in three parts), plus a dedicated pass on `/doctor`'s own honesty surface and a Session E hook-surface audit that found the hook-contract gate defect above.
- **Test suite 2,353 → 3,244 across 204 → 236 files**; cast.db tables 39 → 42; skills 17 → 18. The counting mechanisms themselves drifted twice during the release: `docs/test-skip-ledger.md`'s file-count column is not enforced by `skip-ledger-drift.bats` (which checks only the call-site number) and drifted silently, and the pre-push stats gate does not cover the skip ledger at all — both recorded as an open derived-count sweep rather than papered over.
- **The pre-push PII gate and `ci-pii-scan.sh` do not agree, in both directions**, and both were tripped by legitimate test fixtures during this release: `ci-pii-scan.sh` flagged a low-entropy fake AWS key that `gitleaks` skipped, and `gitleaks` flagged a line the other passed. Every case was resolved by splitting the literal so no tracked line matches, never by an allowlist entry — an allowlist would blind both scanners to a real secret committed there later. One case is worth recording for why it surfaced late: a security gate ran `ci-pii-scan` over an earlier unit and passed **honestly**, because the offending fixture did not exist yet. A gate verdict covers the tree as it stood when it ran, so repo-wide gates need re-running after the **last** unit lands, not the first.
- `ruff` is pinned to `0.15.14` in `security-scan.yml`; the unpinned install floated to 0.16.0, whose new default rules failed `python-lint` repo-wide independent of any change here. Un-pinning is a tracked follow-up.

## [9.5.3] — 2026-07-11 — agent roster split + workflow-cost audit + CI hardening

Closes out the v9.5 line. Started as a review of whether any agent should escalate to Opus now that Sonnet 5 is the main-loop driver (answer: no — the escalation bar is irreversibility + infrequency, not raw capability, and only `migration-reviewer` clears it); grew into a full roster split plus two systemic bug fixes surfaced along the way.

### Changed
- **Agent roster split, 22 → 27 agents.** `code-writer` retired, split into `frontend-writer` + `backend-writer` (React/Vite/TS vs. Express/Node/SQLite). `docs` trimmed to README/doc-update only, spinning off `report-writer` (status/chain-summary reports) and `email-drafter` (email drafting + portfolio-sync). `researcher` trimmed to codebase/tech-research, spinning off `db-reader` (read-only SQL analysis — also fixes a stale reference in the personal rules config that named `db-reader` as an agent no longer wired). `devops` trimmed to CI/CD, spinning off `infra-writer` (Docker/Terraform/deployment/env-hygiene). Model tiering recomputed: Haiku 16 / Sonnet 10 / Opus 1 = 27. All cross-cutting surfaces (README, `docs/agents/AGENT-ROSTER.md`, agent-registry skill, plugin curation, eval fixtures) updated in step.

### Added
- **`scripts/cast-workflow-model-audit.py`** — fleet-level opus-share trend detector for the `Workflow`-tool cost lever (a 2026-07-06 fix added per-stage model guidance to `working-conventions.md`, but it was advisory-only with no enforcement). Wired into the existing weekly record-review report rather than a new schedule. Documented limitation: the SubagentStop hook doesn't expose per-stage labels, so this verifies fleet-level trend only, not true per-stage compliance.

### Fixed
- **`tests/rules-drift.bats` destructive test-isolation bug.** Its drift test mutated and `git checkout`'d the real tracked `rules-core/working-conventions.md` as its own cleanup — reverting any legitimate uncommitted edits present when the suite ran, not just its own scratch edit. Now isolated to a disposable `git worktree`.
- **`.githooks/pre-push` stats-drift gate gap.** CI's `stats-guard` workflow runs two checks (`gen-cast-stats.sh --check` for `cast-stats.json`, `gen-stats.sh --check` for README/`docs/*.md` sentinels); the pre-push hook only ever ran the first, so a clean local push could still fail CI — the root cause of a stats-guard failure recurring across several PRs. Hook now runs both checks inside the same per-pushed-SHA worktree.
- **3 CI regressions from the roster split, caught by the full BATS suite:** an eval-case ID collision (`frontend-writer` and `backend-writer` both shipped an eval case named `hallucination-claimed-file-write.yaml`, which `cast-eval-runner.py` resolves by filename stem across the whole tree — non-deterministic, resolved by renaming both to agent-scoped IDs); two stale hardcoded agent-count assertions (`tests/scripts/gen-plugin.bats`, `tests/cast-plugin-smoke.bats`, `tests/cast-stats.bats`); one stale reference to the retired `code-writer.md` in `tests/install-personal.bats`.

## [9.5.2] — 2026-07-09 — maintenance fixes (evening audit remediation)

Same-day follow-up to v9.5.1: an evening `/cast-audit` re-run (**0 HIGH after adversarial verification — third consecutive zero-HIGH audit**) plus remediation of every actionable finding it and the `/doctor` pass surfaced. Every unit individually code-reviewed; landed as one batched commit (per-unit commits were blocked by the plugin-drift × commit-hatch guard collision this release also fixes).

### Fixed
- **`cast-validate.sh` stale FTS5 check.** The doctor check validated the dead pre-B2 `agent_memories_fts` table and suggested an obsolete migration; it now checks `record_fts` (the table the B2 memory router actually uses) with a correct remediation hint.
- **Stale-run reaper cadence.** `com.cast.abandon-stale-runs` ran once daily at 04:00 while its staleness threshold is 2h, so stuck-`running` `agent_runs` rows sat visible up to 24h (the recurring "stuck rows WORSENED" audit alarm was this cadence mismatch, not a leak). Now `StartInterval 7200`.
- **`cast-git-guard.py` composed-hatch regexes.** `_COMMIT_ALLOW`/`_STASH_ALLOW` didn't tolerate additional `VAR=value` assignments between the hatch var and `git` (unlike `_PUSH_ALLOW`), making sanctioned hatches impossible to compose (e.g. `CAST_COMMIT_AGENT=1 CAST_SKIP_PLUGIN_DRIFT=1 git commit`). Discovered live when it blocked this release's own commit pipeline. 3 regression tests.

### Hardened
- **`cast-db-backup.py` retention.** Existing 7-daily/4-weekly retention gained `CAST_SNAPSHOT_KEEP` override, refuse-if-keep<1, strict filename-pattern + parent-dir containment before any delete, `-wal`/`-shm` sibling cleanup, and verify-new-snapshot-before-prune (fail-closed: on any doubt, skip pruning).

### Performance
- **SubagentStart hook: 3 python3 cold-starts → 1** (tab-separated single-spawn extraction); **SessionStart hook: 4 → 3** (the two unconditional hot-path spawns merged; conditional/differently-sourced spawns left intact). Zero behavioral drift, verified by review + 24 existing BATS tests.
- **Migration 031: `idx_agent_runs_started_at`** — `cast-record-review.py`'s 21-day cost-trend query no longer full-scans `agent_runs`. Mirrored in `cast-db-init.sh` (single source of truth). `cast-migrate.py` gained a narrowly-scoped `CREATE INDEX`+`no such column` idempotency-fallback branch (the same class any future index migration would hit).

### Added
- **3 new test suites (26 cases)** for previously-untested v9.5.1 surfaces: `cast-stale-memories.py` (9 — including the indented-`verified_at` parser-regression fixture), `.githooks/post-commit` (7 — fail-open contract proven: commit exits 0 across missing/crashing recorder and escape hatch), `cast-memory-dream-review.py` (10). Suite: 2300 → **2338** @tests / 203 files.
- **otel-collector chunked-framing regression test.** The evening audit's one HIGH candidate ("parse errors persist post-fix") was **refuted** by restart-boundary analysis — errors stop at exactly the first restart on `d86578e`'s fixed code, zero since; the failure signature is now pinned by a parser-level test.

### Audit / process notes
- Evening audit corrected two morning-report claims via live probes: the OTEL feed is **live** (+3.7k rows/day; "stopped 2026-07-02" was wrong — cast.db retention decision reopened) and the B3 dream pipeline was only half-untested (promote had 11 tests).
- Deferred with rationale (backlog): egress-sentinel TODO tracking (classifier denied issue-creation this session), cold-start hotspots in non-hot-path scripts (`cast-exec.sh`/`cast-upgrade-check.sh`/`cast-managed-agent.sh`), the ~40% script-coverage ratio, `12-otel.json` contradictory telemetry env pair, `eval-runner shell=True` (documented accepted risk).

## [9.5.1] — 2026-07-09 — v9.5 close-out (maintenance)

A same-day maintenance pass closing out v9.5: a fresh `cast-audit` (second consecutive zero-HIGH audit), memory-state reconciliation, and the fixes that audit and the first B5 record-review surfaced. No new capability — hardening, correctness, and the two long-pending D5 provenance fixes.

### Added
- **`.githooks/post-commit` — the D5 provenance recorder (finally shipped).** Records `commit_provenance` automatically on every in-session (`CLAUDECODE=1`) commit — the symmetric counterpart to the pre-push provenance gate, so commit-agent truncation or a classifier outage can no longer skip the record and cause a false pre-push block. Idempotent (`INSERT OR IGNORE`), always `exit 0` (never blocks the commit), no `CLAUDE_SUBPROCESS` guard-out (the commit agent is a subagent — exactly where the miss occurred). Human-terminal commits are silent no-ops. Approved by code-reviewer + security and live-verified recording its own commits.
- **Manifest-based agent-prune in `install.sh`.** Installs now track the set of CAST-installed agent basenames and remove agents retired from the roster on the next install, while never touching hand-made agents absent from the manifest. Closes the drift that left the P6-retired `perf-sentinel.md` lingering live (23 installed vs 22 canonical). Path-traversal-hardened on the manifest read.

### Changed
- **`commit` agent: classifier outage is now a HARD BLOCK.** A transiently-unavailable safety classifier makes the commit agent stop and report `BLOCKED`, never self-authorize the `CAST_COMMIT_AGENT=1` escape hatch. `CAST_COMMIT_AGENT=1` presupposes an already-passed gate; classifier-unavailable ≠ classifier-approved.

### Fixed
- **Stale-memory count unified.** `cast doctor` reported "none" while the SessionStart health surface reported ~12 — same stated definition, divergent results, because `bin/cast` matched `verified_at:` without stripping leading whitespace (the field is indented under `metadata:`). A shared `scripts/cast-stale-memories.py` scanner now backs both surfaces; they always agree (14). The distinct `confidence < 0.4` metric in `cast status` is intentionally left separate.
- **Record-review hallucination over-count (~30×).** The B5 record-review counted every `agent_hallucinations` row — including `verified=1` confirmed writes — as a hallucination, inflating `code-writer`'s file-write "hallucination" rate to ~86%. Added `AND verified = 0` (the true rate is ~3%, matching `cast doctor`), making the report's Mine→Propose section trustworthy.

### Performance / Hardening
- **Session distiller bounded read.** `cast-session-distiller.py` capped transcript reads at 20 MB (`CAST_DISTILLER_MAX_BYTES`) with JSONL-safe tail-truncation, removing an unbounded `f.read()` on SessionEnd transcripts that can reach 50–80 MB.
- **eval-runner `shell=True` documented as accepted-risk.** Investigated switching to `shell=False`; the grader corpus legitimately uses shell features (`|`, `&&`, `;`) across 10+ templates, so the existing `$`-expansion-rejection guard + `shlex.quote` on all substituted values (committed-template, non-runtime-user input) remain the mitigation, now documented inline.

### Investigated (no code change — documented finding)
- **`agent_runs.model` unreliability root-caused.** Pre-2026-07-02 rows with a NULL `agent_id` reflect the *main-loop* model bleeding in (no transcript was resolved), not the subagent's model — e.g. the haiku `commit` agent logged as `"sonnet"`. A blanket alias→resolved-ID backfill would corrupt these rows; the forward capture path is already correct now that `agent_id` is consistently supplied. The B5 model-tier proposals that compared a model against itself stay rejected.

## [9.5.0] — 2026-07-09 — The Record Runs the System

v9.5 is the last release under the optimization-sprint framing that began at v9.0 — after this, CAST enters maintenance mode. The theme: v9 built the record; v9.5 makes the system run on it. Three routines close the loop: a weekly memory-consolidation pass that was scheduled nowhere before, a main-loop model change that cuts the cost of everything Workflow-shaped inherits, and — the release's thesis — a weekly report that mines the record for its own maintenance and asks a human to approve or reject each line.

### Added
- **`cast-record-review.py` — the record-review loop (B5):** a read-only weekly report (`~/.claude/reports/cast-record-review-<date>.md`, launchd `com.cast.record-review`, Sundays 07:00, folding in a monthly deep pass on the first Sunday) across four sections — measure→tune (cost-per-success by agent×model, truncation rates, ceremony-mix drift), mine→propose (drafts eval cases from recurring `agent_hallucinations` / `agent_protocol_violations` patterns), friction mining (correlates hatch/override events against immediately-preceding guard blocks to surface false friction), and trend→alert (silent-producer detection, stale-run trend, cost-per-session trend). Every DB connection opens SQLite `mode=ro` — the script cannot write to `cast.db`. Nothing acts automatically; a human accepts or rejects each proposal and accepted ones land as normal reviewed units. The first report ran the day it shipped: 32 proposals from real 7-day data, two accepted and merged within hours — a `maxTurns` retune for `code-writer`/`code-reviewer` (both truncating at ~14% of runs) and a mandatory File Write Verification guard addressing CAST's single most common recorded hallucination (276/week — `code-writer` claiming a write a stale read never confirmed). The report also caught its own blind spot: it flagged that `agent_runs.model` mixes alias labels (`"sonnet"`) and resolved model IDs (`"claude-sonnet-4-6"`) for the same underlying model, and told the reader not to act on 8 of its own model-tier proposals until that's fixed first.
- **Confidence-gated memory lifecycle, scheduled (B3):** `cast-memory-consolidate.py` (decay/dedup/archive/promote) existed but ran on no schedule. It's now a weekly launchd job (`com.cast.memory-consolidate`, Sundays 05:30, ahead of the record-review pass) with its own fail-closed pre-run backup gate. Decay is now injection-usage-aware instead of age-only. Closed a 36-of-216-memory indexing gap where daily maintenance embedded memories but never wrote them into `record_fts` — the B2 injection path was silently unable to serve them.
- **Push-hatch audit logging:** the `CAST_PUSH_OK=1` escape hatch had no audit trail, unlike the equivalent commit hatch. `PUSH_HATCH_USED` events now write to `~/.claude/logs/audit.jsonl` — the first proposal B5's friction-mining section surfaced, shipped same day.

### Changed
- **Main-loop default → Claude Sonnet 5 (B6):** `managed-settings.d/16-model-defaults.json` now pins `claude-sonnet-5` (the explicit model ID, not the `sonnet` alias, so it can't silently drift) as the main-loop model — $2/$10 per million tokens against Opus 4.8's $15/$75, at documented near-Opus capability. Because Workflow/Explore/Plan/general-purpose subagents inherit the main-loop model, this directly targets the cost driver the B4 agent audit found: `workflow-subagent` was 64.6% of all recorded agent cost, roughly 69% of it Opus-by-inheritance. Effort default also stepped down from `xhigh` to `high` — Sonnet 5's documented default; `xhigh`/`max` stay reachable per session.
- **`maxTurns` +25% for `code-writer`** (80→100) **and `code-reviewer`** (40→50), plus the File Write Verification section in `code-writer`'s definition — both direct outputs of the first record-review report, not a guess.
- **Version → 9.5.0** (VERSION, `cast-stats.json`, plugin manifest). Maintenance mode begins: from here, changes need a case — bug fixes, the monthly audit and its remediation, security fixes, dependency/CI keep-green, and whatever the record-review loop proposes and a human accepts.

## [9.0.0] — 2026-07-01 — The Record That Acts

v9 is the release where CAST stops being write-only and starts *acting* — the record that built itself now informs the next decision. Five command tiers (`cost`, `predict`, `ask`, `feature`, `mcp`) read back from `cast.db` to shape agent routing, workflow composition, and cost analysis; a tamper-evident provenance chain guards the decision ledger; and an egress-audit log records the full surface of what left the machine. Ceremony right-sizing by blast radius matured the safety gates without loosening the ones that matter, and dead subsystems (`/swarm`) plus dead code were purged to sharpen the portable core. This is a major release: the canonical `cast.db` table count moved from 41 to 38, and the version bump reflects the new command surface.

### Added
- **`cast cost --by-task` / `--by-branch` / `--by-agent` (+ `--json`):** cost attribution reading the existing cost pipeline; reports tokens and dollars per unit of work; branch captured into `agent_runs` (F1).
- **`cast predict`:** record→decision loop — reads past `dispatch_decisions` outcomes plus per-agent success/cost to suggest routing and recall prior incidents. `cast.db` stops being write-only (F2).
- **`cast ask`:** FTS5 full-text search over the whole `cast.db` record (`--json`), scoped to a session or the entire ledger (A3).
- **`cast feature "<description>"`:** app-build Workflow engine — stack-adaptive decompose → per-unit gated build under the writer/reviewer discipline; predict/cost bookends; **never pushes** (F3).
- **`cast mcp serve`:** `cast.db` as a read-only MCP server — local stdio server (Python **stdlib only, no SDK dependency**), `mode=ro`, no arbitrary-SQL; 5 tools (decisions/incidents/cost/sessions/ask) + 5 resources; register with `claude mcp add cast-record -- cast mcp serve` (F4).
- **`cast ledger`:** signed per-session audit receipt (SHA-256, `--verify`, `mode=ro`) (A5).
- **`cast verify-chain` / `cast provenance`:** session-digest hash-chain over ledger digests — tamper-evident, never pruned, hardened against an empty-chain bypass (A7).
- **Egress Audit Record (log-only):** a PreToolUse egress sentinel logs WebFetch/WebSearch/MCP/Bash egress to `logs/egress.jsonl` (honest advisory log-only; MCP classified by server name). A managed-sandbox lockdown config was added but is documented as **INERT on macOS 26.5.1 / CC 2.1.195** (the sandbox engagement gate short-circuits) — the egress hook is the live audit layer (A1).
- **`cast doctor` model-retirement check (C9):** warns if a dispatched Claude tier (opus/sonnet/haiku) is absent from `/v1/models` (advisory, fail-open; no network call when `ANTHROPIC_API_KEY` is missing).

### Changed
- **The "record that acts" thesis — convergence audited against CAST itself** (the convergence-floor analysis): the durable value of the record is its cross-surface joins and governance-semantic content, established through a Phase-V audit (0 P0, 9 P1) (F5).
- **Ceremony right-sizing by blast radius (P-trust):** introduced an **Inline tier** — the main session may apply trivial doc/comment/non-protected-config edits inline (no specialist dispatch, no `code-reviewer`) when strict blast-radius criteria hold; everything touching code, enforcement/security/destructive config, the §1 hard-won core, or a guarding test keeps the full dispatch + `code-reviewer` (+ `security`) ceremony. Record-feeding cast.db hooks, irreversibility gates, the `commit` agent, destructive-test containment, and `test-runner` isolation are never relaxed (Subtraction Safety Gate).
- **`rules-core` byte-budget gate → advisory (P-trust):** `cast-lint-byte-budget.sh` reports the always-loaded rules size with an `ADVISORY` nudge but no longer blocks a commit (the hard limit was forcing lossy compaction of hard-won rules text).
- **`cast doctor` MCP check enumerates all local scopes** — settings.json + settings.local.json + `$PWD/.mcp.json` (Option-B). ⚠️ **Correction (v10, DOC-1):** this was false as shipped — Claude Code does not read `mcpServers` from `settings.json`/`settings.local.json` at all; the authoritative sources are `~/.claude.json` (both its top-level `mcpServers` and per-project `projects.<cwd>.mcpServers`) plus `.mcp.json`/`managed-mcp.json`. `~/.claude.json` was missing from the scan, so doctor could report "none configured" while servers were live. Fixed in v10 — see DOC-1 in the v10 entry.
- **Version → 9.0.0** (VERSION, `cast-stats.json`, plugin manifest). A self-maintaining `CAST_TEST_FILE_COUNT` stat replaces the previously hand-typed README test-file count.

### Removed
- **Retired the dormant `/swarm` subsystem** (B1): removed the `/swarm` skill, the `cast-swarm-{bootstrap,merge,teardown}` scripts, `swarm-configs/`, `docs/swarm.md`, and the swarm BATS tests. The `swarm_sessions` / `teammate_runs` / `teammate_messages` tables are retained as dormant historical record (the record is the product) — only the writers were removed, no `DROP TABLE`. All §1 containment guarantees were re-anchored to general guard tests before any deletion (Subtraction Safety Gate). Forward path: native `isolation: worktree` subagents + (experimental) Agent Teams.
- **Retired 3 writerless cast.db tables from canonical** — `stream_events`, `teammate_messages`, `code_ref_checks`; the canonical table count is now **38** (was 41). Tables kept dormant on the live DB; no `DROP TABLE`.
- **Removed dead code:** `cast-research-cache.py` (Claude Code's native WebFetch in-session cache covers it) and `cast-token-budget-check.py` (no wiring; native context indicators cover it).

### Fixed
- **★ Security — `CLAUDE_SUBPROCESS` guard-bypass (U6):** the PreToolUse guard skipped the git commit/push/stash and `rm -rf` destructive-command checks when `CLAUDE_SUBPROCESS=1` (set for every dispatched subagent) — so any subagent could bypass the irreversibility guards. Those guards are now hoisted **above** the subprocess skip in all paths; escape hatches preserved.
- **Fail-closed redaction** in dispatch and incident recording (a `[REDACTION_FAILED]` marker is stored, never the raw payload).
- **MCP server correctness:** connection-leak fix, unknown-tool → JSON-RPC `-32602`, and `initialize` protocolVersion negotiation.
- **F2 `dispatch_decisions` capture:** the hook matched tool name `Task` while the runtime names it `Agent`, so capture was silently dead — fixed and verified live.
- **Policy-gate completion-recording (P-trust):** review agents (`devops`/`security`) now write a per-agent completion record, so `block`-severity policies clear on a genuine reviewed `DONE` and stay blocked on `BLOCKED`/truncated reviews. The hard block is preserved.
- **Test-safety sweep:** temp-HOME isolation for tests that wrote the real `$HOME`; SQL-identifier hardening; GUI-side-effect shims; redaction-fixture PII hygiene.

## [8.0.0] — 2026-06-15 — Native CAST

v8 is a convergence release — *less bespoke, more platform.* CAST retires custom code where Claude Code now ships a native primitive, and ships as a native **plugin** (the breaking change behind the major bump). It is organized around two differentiating pillars: **local-first by construction** and **data integrity by construction**, both earned from repeated full `~/.claude` wipe incidents.

### Added
- **Native plugin packaging (dual-ship):** CAST ships both (a) a committed `plugin/` artifact installable via `claude --plugin-dir plugin` and (b) a marketplace-distributed plugin (`/plugin marketplace add ek33450505/claude-agent-team` → `/plugin install cast` → `/plugin enable cast@cast`). Both paths serve the same curated surface; `install.sh` stays authoritative for the runtime layer, and the `cast-hook-owner` sentinel prevents double-firing when both coexist. All native surfaces (agents, skills, slash commands, `command`-type PreToolUse hooks, stdio MCP with `${user_config.*}`, SessionStart bootstrap) are plugin-loadable. `claude plugin validate --strict` is wired into CI via the plugin drift gate. The curated build ships **17 lean agents** (+4 opt-in extras via `--with-extras`; `push`/`morning-briefing` excluded) of the 23 in the full install.
- **Data-integrity stack (Pillar 2):** Litestream continuous replication of `cast.db` to `~/Library/Application Support/cast/` (outside the `~/.claude` blast radius) + dated snapshots; the wipe canary relocated off the blast radius; a fail-closed migration backup-gate (`cast-migrate.py --confirm`); the `blast-radius-lint` ratchet; and a `cast integrity` read surface with a daily regression-aware monitor.
- **PreToolUse command-guard:** blocks `pkill`/`killall`/`kill -9` and `rm -rf` of protected roots from agents (the command-layer analogue of write-guards), exit 2, with `CAST_KILL_OK`/`CAST_RM_OK` escapes. Fires for native Agent-tool subagents.
- **Eval harness (`cast eval`):** an agent-behavior corpus mined from real CAST failures, three-outcome programmatic + LLM-judge graders, `pass@k`, and an `eval_runs` table — closing the largest documented gap versus Anthropic guidance. `cast eval run|list|report|record`; the `eval-writer` agent produces graders.
- **Typed Handoff contract:** `schemas/agent-handoff.json` (required `files_changed`/`status`/`blockers`) validated WARN-only in the SubagentStop hook (`cast_handoff_parser.py`), killing the silent-cascade-failure class.
- **Rules → on-demand skills:** language conventions (TypeScript, Python) demand-loaded as skills for plugin portability; behavioral and HARD-RULE files stay always-on (DUAL-KEEP).
- **Regenerable architecture diagram:** Mermaid source (`docs/architecture/cast-architecture.mmd`) + `scripts/gen-arch-diagram.sh`, replacing the hand-drawn SVG.
- **Plugin bootstrap smoke test:** `tests/cast-plugin-smoke.bats` proves the clean-machine bootstrap path (dirs, symlinks, `cast.db` init, 17 lean agents, idempotency, `plugin validate`) under an isolated temp HOME.

### Changed
- **Strategic pivot to "Native CAST":** v8 represents convergence toward Claude Code native capabilities (plugins, native agents, native skills, native hooks) over bespoke infrastructure. Remaining bespoke components (`cast.db`, SessionStart bootstrap, observability dashboards) stay in place where native equivalents don't yet exist.
- **Softened planner doctrine:** planning ceremony now matches task size — trivial → no plan; single-session → native plan mode (shift-tab); multi-file/multi-agent → the `planner`→`/orchestrate` chain. The fresh-context `code-reviewer` gate stays **mandatory**.
- **Portfolio README + architecture refresh:** the README leads with the two pillars and the full v8 surface; `docs/architecture/ARCHITECTURE.md` is rewritten to the v8 control plane.

### Fixed
- **protocol-spec:** reconciled stale `CLAUDE_SUBPROCESS` assumptions (the `agent-status-reader.sh` / §5.5 references) with the verified finding that native Agent-tool subagents run with `CLAUDE_SUBPROCESS` **unset**, so the enforcement guards fire for them.

---

## [7.4.1] — 2026-06-05

### Fixed
- `cast-parallel` `_db_log` silently dropped every parallel lifecycle event (passed nonexistent `--event`/`--message` flags to `cast-db-log.py`, which reads JSON from stdin); now pipes a valid `routing_events` JSON entry built via `json.dumps` with values passed through `os.environ`.

### Security/Safety
- **pre-push hook**: BATS test gate is now opt-in (set `CAST_RUN_BATS_PUSH=1`) and routes through the isolated `tests/run.sh` runner. Direct `bats tests/` invocation is the 2026-06-02 wipe vector (can delete `~/.claude/` if a test lacks proper isolation). Per the 2026-06-02 test policy, the full BATS suite is batched before releases, not gated per-push.

---

## [7.4.0] — 2026-06-05 — Audit, Convergence & Database Correctness

**Strategic focus:** Close out the security/recovery audit, settle `cast.db` as a single source of truth, and begin convergence toward native Claude Code — shipped as an accurate, release-ready cut.

### Security & Safety
- Emergency security hardening + PII scrub across hooks (#104)
- Removed the destructive test that wiped the live runtime; eliminated the worktree wipe vector and hardened the swarm-teardown `rmtree` guard (#106)
- Drove the 35 Docker-only BATS failures green (#108)
- git-agent reliability — `-C` guard tolerance + push-first ordering (#111)

### Database Correctness (cast.db)
- Endpoint hardening — silent-write fixes + phantom-table provisioning (#113)
- Settled `cast.db` to a single source of truth: `cast-db-init.sh` declares all 38 tables, idempotent init, `user_version=8` (#114)
- Systems-test pass — hook fixes, `cast-db-verify`, CI pins (#116)
- `cast-db-init.sh` made authoritative for `agent_runs.duration_ms` / `agent_runs.tool_uses` and `dispatch_decisions.outcome` (previously created only by runtime `ALTER`s); added a `cast-db-verify` C10 check so the drift cannot silently return

### Disaster Recovery
- Backup subsystem refresh (§3.9): on-disk dated snapshots (`cast-snapshot.py`, 7-day + 4-week retention) plus a version-controlled private GitHub overlay (`cast-overlay-sync.sh`), unified under `cast backup [--overlay]`, with a `cast doctor` backup-freshness check (#107). Deprecated the flawed release-asset backup (`cast-memory-backup.sh` → no-op stub)

### Native Convergence (Phases 9–15)
- Phase 9 + Phase 14 + phase3-tail fixes (#117)
- Convergence batch — Phases 9.5 / 10 / 11 / 12 / 15 (convergence markers + safe config; bespoke engines retained where native isn't ready yet) (#119)

### Documentation & Accuracy
- Phase 16a documentation audit + Anthropic job-search-readiness pass — 91 findings (#122)
- Regenerated the rules-core manifest after the convergence merge (#121)
- Removed the fictional "Agent Constellation Dashboard" from all docs; replaced with the real observability dashboards (claude-code-dashboard — React 19 + Vite + Express, ~21 cast.db-backed views; Cast Desktop — Tauri 2 native app, 11 views)

### Fixed
- SubagentStop truncation detector no longer false-flags workflow / built-in agents (`general-purpose`, `Explore`, `Plan`, …) that return StructuredOutput instead of a prose `Status:` block; real CAST roster agents are still checked

---

## [7.3.1] — 2026-05-26 — Literal-tilde Write Guard

**Strategic focus:** Mitigate an upstream Claude Code plan-mode harness bug that creates phantom literal-`~` directories under cwd when the harness joins a `~/.claude/plans/<name>.md` Plan File Info path with cwd before model dispatch (instead of expanding `~` to `$HOME` first).

### Added

- **`cast-tilde-write-guard.sh` PreToolUse hook** — blocks `Write`/`Edit` calls whose `tool_input.file_path` contains a literal `~` directory segment (e.g. `<cwd>/~/.claude/plans/foo.md`) and emits a corrective `$HOME`-prefixed path in stderr. Wired in `managed-settings.d/25-hooks-security.json` via the proven `matcher: "Write|Edit"` pattern (the bare `if: "Write|Edit"` form did NOT fire on plan-mode Write during validation — same pattern that works for `cast-stat-claim-guard`). Logs incidents to `~/.claude/logs/tilde-guard.log`. 7 BATS cases (`tests/cast-tilde-write-guard.bats`).

### Internal

- Local incident sweep (2026-05-26) found 26 phantom literal-`~` directories filesystem-wide and 7 trapped plan files (recovered to `~/.claude/plans/_recovered-tilde-bug-2026-05-26/`). Bug correlates with random-three-word plan filenames — older date-prefixed plans landed correctly, suggesting a concurrent upstream change in plan naming and path resolution. Upstream report pending at `github.com/anthropics/claude-code`.

---

## [7.3] — 2026-05-19 — Hook Safety & Observability Hardening

**Strategic focus:** Agent protocol reliability — enforce Handoff block contracts in multi-agent chains, prevent stale stash corruption in push workflow, and route API failures to dedicated observability table.

### Fixed

- **tool_call_failures table routing** — Agent API call failures are now routed to the dedicated `tool_call_failures` table in cast.db. Previously these errors were inconsistently logged or swallowed. Failure events are now queryable alongside other cast.db events for observability. (#82)
- **push-agent stash safety** — Blocked `git stash` operations at the hook layer to prevent the push agent from surfacing stale stashes from prior sessions. Also added PR lifecycle chain enforcement so the push agent cannot proceed past a dirty stash state. (#84)
- **agent Handoff block enforcement** — Safer baseline pattern for agent dispatch in multi-agent chains. Chains now enforce that every agent includes a `## Handoff` block (key-value pairs: `files_changed`, `status`, `blockers`) before passing context to the next agent. Prevents context loss in long orchestration chains. (#86)

### Internal

- Hook layer: stash guard script added to pre-push hooks.
- Agent definitions: Handoff block enforcement section added to multi-agent chain agents.
- cast.db schema: `tool_call_failures` table populated on agent API errors.

---

## [7.2] — 2026-05-17 — Post-v7.1 Cleanup

**Strategic focus:** Retire dead stub infrastructure, eliminate observability noise introduced by the v7.1 arc, and add regression coverage for the cast-doctor frontmatter scope fix.

### Fixed

- **Stop-hook spurious `hook_failures`** — removed `log_hook_failure` call for `agent_id` lookup miss in the truncation section of `cast-subagent-stop-hook.sh`. Root cause confirmed: `CLAUDE_SUBPROCESS=1` guard in the start-hook intentionally skips `agent_runs` writes for subprocess-mode agents; the stop-hook lookup miss was expected behavior, not a bug. 7 false-positive `hook_failures` rows from the 2026-05-16 session are now the last of their kind. (#80)

### Removed

- **`stream_hook_events` table retired** — 0 rows ever written, no writer, no reader. Removed from `cast-db-init.sh` (3 locations) and `cast_db.py` stub list. Migration 015 applied to live DB. (#80)

### Added

- **BATS regression test: cast-doctor frontmatter scope** — test 16 in `cast-doctor-expansion.bats` locks the v7.1 fix that skips uppercase files (e.g. `CAST_AGENT_CONVENTIONS.md`) during the agent frontmatter check. Prevents silent regression if the `if not fname[0].islower(): continue` guard is removed. (#80)

### Investigated / Documented (→ v7.3 backlog)

- **`compaction_events` confirmed healthy** — 452 rows since 2026-04-26; hook fires on every `/compact`. Minor data quality gap: `trigger` and `session_id` often `'unknown'` (PreCompact event JSON not fully surfaced via `CAST_INPUT`) → v7.3.
- **`agent_runs.prompt` NULL pattern** — 57% NULL in May 2026. Root cause: pre-`agent_id` INSERT path wrote `prompt`; new `agent_id`-aware paths don't. No current hook script writes `prompt` at SubagentStart time → v7.3.
- **`schema_migrations` dual-runner drift** — bash and python runners use incompatible schemas; migrations still apply correctly. Recommend porting python runner to bash schema format → v7.3.

---

## [7.1] — 2026-05-17 — cast.db Observability Remediation

**Strategic focus:** Observability hardening — wired silent-exception fallback logging, repaired schema drift in quality_gates, closed agent-truncation routing bugs, restored daily-briefing routine. Addresses 15+ findings from the 2026-05-16 audit (see [corrections file](~/.claude/plans/cast-agent-team-corrections-2026-05-16.md) for detailed evidence).

### Fixed

- **`log_hook_failure()` wired end-to-end** — all silent `except Exception: pass` blocks now route through `log_hook_failure()` in `cast_db.py:204`. Invisible hook failures surface in `hook_failures` table in real time. (#14)
- **`quality_gates` INSERT broken since migration 009** — column names mismatched with current schema (`gate_type` → `status_line`, old 5-column shape → new 8-column). Writes now land correctly with proper Status enum + contract_passed logic. (#7)
- **Stop hook mis-firing on main-session content** — precondition guard added; hook now exits early on `Stop` events (user responses), fires only on `SubagentStop` (agent terminations). Eliminates 81% of `agent_type='unknown'` false positives. (#8, #10)
- **`agent_truncations` now accurate** — agent_type lookup fallback extended to truncation-detection block; stalled agents are attributed correctly instead of as 'unknown'. (#10)
- **`agent_memories` schema drift** — `last_validated_at` and `retrieval_count` columns added via idempotent migration 013. Memory validation/consolidation sweeps no longer silently swallow `column not found` errors. (#2)
- **Daily-briefing routine restored** — underlying dispatcher failure from earlier schema change fixed; cron re-enabled and verified running successfully. (#19)
- **`compaction_events` writer re-enabled** — hook wiring verified and firing again after 8-day silence; compact operations now logged. (#15)
- **`injection_log` writer implemented** — memory-injection observability now functional; each fact injected to a prompt writes a scored row to `injection_log`. (#9)
- **Path-prefix validation in routines** — `cast-db-routines.py update-status` now validates `output_path` prefix before writing to DB; blocks writes outside `~/.claude/routines-output/`. (#22)

### Added

- **`docs/cast-db-schema-rationale.md`** — documents the three "dispatch" tables (hook_events vs orchestrate_invocations vs scheduled_dispatches), failure-tracking table pairs (truncations vs completeness_events; hallucinations vs code_ref_checks), and intentionally-dormant swarm tables. Cross-references audit findings. (#5, #6, #12, #21)
- **Migration 013** — `agent_memories` column additions, idempotent. (#2)
- **`cast-backfill-schema-migrations.py`** — one-time backfill of pre-009 migration history from filesystem + git log. Closes schema_migrations history gap. (#18)
- **Hook failure telemetry** — `hook_failures` table now populated; cast.db audit logs visible. Enables detection of future silent-exception bugs at observation time, not in post-mortem.

### Changed

- **`cast-subagent-stop-hook.sh`** — corrected column bindings in quality_gates INSERT; added SubagentStop precondition guard; extended agent_type fallback scope; wired log_hook_failure to 3 exception handlers. (#7, #8, #10, #14)
- **`cast-subagent-start-hook.sh`** — exception handler now routes through log_hook_failure. (#14)
- **`cast-memory-validate.py` + `cast-memory-consolidate.py`** — removed 10 silent-swallow blocks; all exception paths now log to hook_failures. (#14)
- **`cast_db.py`** — `ensure_schema_columns()` extended with agent_memories migration 013. (#2)
- **`cast-session-end.sh` + `cast-abandon-stale-runs.py`** — WHERE clauses audited and hardened to catch null-`session_id` stuck `running` rows; one-time cleanup sweep applied. (#4)
- **`agent_protocol_violations` and `unstaged_warnings` hooks** — verified firing; hooks re-tested after Phase D commit flurry. (#13)
- **`worktree_anomalies` hooks** — verified clean (code-modifying agents no longer spawn worktrees by design; zero rows is correct). (#16)

### Schema

- **`agent_memories`** — added `last_validated_at` TEXT, `retrieval_count` INTEGER DEFAULT 0 (migration 013, idempotent).
- **`schema_migrations`** — backfilled pre-009 history (one-time).
- **`hook_failures`** — now actively populated; serves as universal silent-exception telemetry sink.

### Tests

- 987 → 990 BATS tests passing (+3 new hook verification tests)

### Notes

- v7.1 closes all P0/P1 findings from the 2026-05-16 cast.db audit. P2 cleanup items (#3 token tracking, #11 agent reliability UI, #20 /db stub-badging) deferred to next phases (claude-agent-team P2 wave + cast-desktop next arc).
- The audit surfaced a meta-bug pattern: silent exception swallow + no fallback logging = systemic visibility loss. `log_hook_failure()` wiring prevents future silent-failure accumulation.
- Deferred to cast-desktop: `agent_hallucinations` reliability dashboard (#11); /db browser stub-badging for deferred tables (#20); Routines panel with failed-run visibility (#19 cast-desktop side).
- See `~/.claude/plans/cast-agent-team-corrections-2026-05-16.md` (full audit report) and `~/.claude/plans/2026-05-17-cast-db-remediation-v7.1.md` (remediation plan) for detailed evidence + fix rationale.

---

## [7.0] — 2026-05-11 — Backend Lockdown

**Strategic goal:** set CAST logic in stone so it "just works" — update occasionally with Anthropic updates, otherwise turn attention to v8 (desktop app) and other projects.

### Added
- **Routines framework (Phase 4.6)** — 11 scheduled/event-triggered autonomous agent jobs (`routines/*.yaml`). Cron + cast-managed-agent dispatch with `prompt_args` interpolation, `mcp_required` pre-flight checks, and a CLI surface (`cast routines list/trigger/enable/disable/validate/schedule`). Generalizes the JARVIS PA pattern. Authoring guide at `docs/routines.md`.
- **Truncation-resilient status emission (Phase 4.9)** — all code-modifying agents write `~/.claude/agent-status/<agent>-<ts>.json` BEFORE prose. Orchestrate skill falls back to file truth (mtime ≤ 300s) when prose Status is missing/truncated.
- **Test-gate authoritative file truth (Phase 4.11)** — test-runner writes raw ok/notok grep counts to status JSON; orchestrate skill trusts file over prose for test-runner specifically (closes the hallucination class observed 2026-05-11 where test-runner reported BLOCKED on a green suite).
- **Cast doctor expansion (Phase 6.5b)** — three new checks: agent frontmatter parses, MCP servers reachable, routines validate.
- **Incident corpus (Phase 6.5c)** — 17 historical problem-fix pairs backfilled into `cast.db incidents` table from journal + feedback memories + fix commits. Idempotent backfill script.
- **DB schema drift fix (Phase 4.10)** — `agent_truncations` CREATE TABLE added to `cast-db-init.sh` self-healing block. Stops the 1917-line flood of "no such table" errors in fresh BATS test environments.

### Changed
- **gen-stats.sh BATS guard (Phase 4.11)** — refuses to mutate `README.md` when `BATS_TEST_NAME`/`BATS_TEST_FILENAME`/`BATS_TMPDIR` is set. Eliminates the sentinel-leak class that has forced manual `git checkout -- README.md` reverts on every full-suite run.
- **bin/cast** — `CAST_REPO_DIR` now respects pre-set env var (was unconditionally overwritten, broke test isolation).
- **test-runner agent definition** — removed false "dispatches debugger automatically" claim (the agent's `tools:` field does not include Agent). Workflow now reports BLOCKED with failing test names; orchestrator dispatches debugger when needed.
- **7 code-modifying agent definitions** (api-contract, bash-specialist, dep-auditor, devops, frontend-qa, migration-reviewer, test-writer) — gained a "Status file write (MANDATORY — truncation resilience)" section.

### Tests
- 918 → 987 (+69 new BATS tests across Phases 4.6, 4.9, 4.10, 4.11, 6.5b, 6.5c)

### Notes
- v7 is the "set in stone" release: backend hardened, observability solidified, agent contracts file-resilient. v8 (Forge + dashboard + voice as a desktop app) gets the marketing push.

---

## [6.0] — 2026-04-16 — Strategic Evolution Sweep

**Strategic goals:** trust for 2000+ clones, maintenance cadence, subtract complexity, leverage current model capabilities.

### Added
- Clean-install CI matrix (ubuntu + macos) verifying every script referenced in settings.json exists post-install (.github/workflows/clean-install.yml)
- Pre-commit regression lints: python cold-start counter, SQL-injection pattern detector, orphan-script detector (.githooks/pre-commit + scripts/cast-lint-orphan-scripts.py)
- Agent Status JSON schema + stdlib validator (schemas/agent-status.json, scripts/cast-validate-status.py)
- All 29 core agent definitions now emit structured JSON status alongside human-readable Status block
- `/cast-audit` skill — monthly 4-parallel-researcher audit (bugs, security, performance, coverage) into dated reports
- `rules-personal/` + `agents/personal/` layered overlay pattern; `install.sh --personal` opts in

### Changed
- `rules/` renamed to `rules-core/` — core content ships to all clones; personal overlay is opt-in
- `portfolio-sync` agent moved from `agents/core/` to `agents/personal/` (maintainer-only)
- `config.sh.template` scrubbed to placeholders only (no real maintainer paths)
- Agent count: 31 → 29 (retired `orchestrator`, archived `claudes-journal-session-end` hookscript moved to personal)
- Documentation (docs/cast-protocol-spec.md, CHEATSHEET.md) updated to reflect skill-based `/orchestrate` dispatch

### Removed
- `agents/core/orchestrator.md` — subagent form cannot dispatch further agents (structural limitation); `/orchestrate` skill replaces it
- Orphan hook references in `settings.json`, `managed-settings.d/40-hooks-tasks.json`, `README.md` (cleanup from commit 83f01bc which deleted scripts but missed the configs)

### Security
- SESSION_ID SQL-injection fix shipped in commit 89a1dc4 (2026-04-16 tactical audit)

### Notes
- D5 decision: VERSION bumped to 6.0 due to structural changes (agent count, layered install, orchestrator retirement, orphan cleanup)
- Agent audit report: candidates (dep-auditor, task-triage, standup-writer, pr-narrator, email-drafter) assessed but all retained. Report at `~/.claude/reports/agent-dispatch-audit-2026-04-16.md`

---

## [6.0-patch] — 2026-04-16 — Tactical Audit Follow-up

### Security
- Fixed SESSION_ID SQL injection in cast-session-end.sh (HIGH)
- Removed eval fallback in cast-statusline.sh (HIGH)
- Routed prompt_preview through cast-redact.py (MEDIUM)
- Allowlisted column names from PRAGMA in cast-memory-consolidate.py (MEDIUM)

### Bug Fixes
- Committed missing claudes_journal-session-end.sh (fixes broken clean install)
- Committed engram-identity-start.sh and engram-session-end.sh to repo
- Added _log_error to cast-subagent-stop-hook.sh and cast-task-created-hook.sh
- Consolidated hook error logs to single hook-errors.log

### Performance
- Consolidated 13 python3 invocations in cast-audit-hook.sh (~40-140ms/Write)
- Consolidated 10 python3 invocations in post-tool-hook.sh (~140-280ms/PostToolUse)
- Added TTL cleanup for agent-status directory (120-min)
- Added indexes on sessions(project), sessions(started_at), agent_runs(project), routing_events(event_type)
- Added 30-day retention for 6 cast.db tables

### Tests
- Added BATS coverage for 4 previously-untested hooks: cast-session-end, pre-tool-guard, cast-subagent-start-hook, cast-headless-guard (+63 tests)
- Deleted dead tests/cast-litellm.bats
- Fixed bracket convention violations in 2 test files
- Updated post-tool-hook.bats test 12 after stdin-heredoc bug fix (consolidation)

### Cleanup
- Removed 3 dead installable scripts (cast-rtk-hook.sh, audit-context-size.sh, cast-compact-reminder-hook.sh)

---

## v5.0 — Swarm Control Plane (2026-04-10)

CAST becomes the control plane for Anthropic's native Agent Teams. Swarm orchestration, live agent visualization, and local model routing.

### Added
- **Agent Teams Integration** — CAST wraps Anthropic's teammate mode with composition, quality gates, and observability
- **`/swarm` skill** — Bootstrap parallel agent teams from YAML config files (`/swarm fullstack-team "task"`)
- **Swarm configs** — `fullstack-team.yml`, `review-team.yml`, `research-team.yml` with model routing options
- **`cast-swarm-bootstrap.sh`** — Creates git worktrees per teammate, seeds spawn preambles, logs to cast.db
- **`cast-swarm-merge.sh`** — Post-swarm merge with safety checks (refuses incomplete teammates)
- **`cast-swarm-teardown.sh`** — Emergency swarm cleanup with `--force` flag
- **cast.db v8 schema** — `swarm_sessions`, `teammate_runs`, `teammate_messages` tables with indexes
- **Ollama/LiteLLM model routing** — Route teammate agents to local models (`ollama:codellama`, `ollama:deepseek-coder`) for cost savings
- **Agent Constellation** — Live force-directed graph dashboard page showing all 17 agents with task satellite nodes (dashboard repo)

### Changed
- Hardened `cast-task-completed-hook.sh` — writes to `teammate_runs` and `teammate_messages` tables
- Hardened `cast-teammate-idle-hook.sh` — routes through `teammate_messages` instead of ad-hoc tables
- Expanded `cast-worktree-create-hook.sh` — handles `CAST_SWARM_ID` and `CAST_SPAWN_PREAMBLE` env vars
- `install.sh` syncs `swarm-configs/` and `skills/swarm/` to `~/.claude/`
- Version bump: `VERSION` → 5.0, `claude-plugin.json` → 5.0.0

## v4.4 — Token Efficiency (2026-04-06)

Systematic token cost optimization across all 17 agents.

### Changed
- Downgraded 6 agents from Sonnet to Haiku: test-writer, bash-specialist, merge, morning-briefing, docs, devops
- Lowered effort from medium to low for all 11 Haiku agents
- Compressed 4 boilerplate sections (Event Registration, Context Limit Recovery, Agent Memory, Status Block) into single compact Agent Protocol across all 17 agents (~210 tokens saved per agent)
- Added tiered orchestrator preamble: full context for implementation agents, minimal for lightweight agents
- Strengthened orchestrator output compression rules (100-word summaries, 30k token compaction trigger)

### Added
- Response Budget sections on all 17 agents (300/800/2000 token tiers)
- WebFetch Efficiency guidance in researcher agent
- `scripts/cast-research-cache.py` — URL result cache for researcher (1-hour TTL)
- Token Efficiency section in README documenting all optimizations

### Impact
- Estimated 25-40% reduction in monthly token spend
- Agent prompt inventory reduced by ~3,570 tokens total (-726 lines, +104 lines across 17 files)
- 6 fewer Sonnet invocations per typical workflow (3x cost reduction each)

---

## v4.3 — Memory Persistence (2026-04-05)

Four-tier implementation of persistent, searchable, scored agent memory.

### Added (Tier 1 — Foundation)
- FTS5 full-text search on `agent_memories` via `agent_memories_fts` virtual table with sync triggers
- `importance` and `decay_rate` columns on `agent_memories` with type-specific backfill
- Relevance scoring: weighted `0.4*recency + 0.3*importance + 0.3*fts_rank` formula
- Shared memory pool: `agent='shared'` convention for cross-agent visibility
- Procedural memory type (`type='procedural'`) for operational patterns
- 5 seeded procedural memories (BATS whitespace, push sandbox, orchestrator dispatch, hook repo sync, dashboard QA)
- Path-scoped rule files: `rules/tests.md`, `rules/scripts.md`, `rules/agents.md`
- `cast-memory-router.py` updated: `--mode retrieve`, `--agent`, `--type`, `--top-n` flags

### Added (Tier 2 — Semantic Search & Distillation)
- Hybrid semantic search via Ollama nomic-embed-text embeddings (768 dims)
- `cast-memory-embed.py` — embedding generator with BLOB storage
- `cast-session-distiller.py` — end-of-session extractor for decisions/patterns/failures
- Memory staleness validation: `cast-memory-validate.py` flags >30-day memories, verifies file/function references
- `cast-memory-schema-v3.py` — adds `embedding BLOB` column

### Added (Tier 3 — Architecture)
- `cast-mcp-memory-server.py` — MCP server wrapping agent_memories table
- `cast-memory-consolidate.py` — weekly dedup, decay, archive below threshold
- Agent preamble wiring: procedural memories auto-loaded at session start
- `cast-memory-schema-v4.py` — MCP server schema additions

### Added (Tier 4 — Distribution)
- README: Memory Persistence section with full schema/algorithm documentation
- Standalone `cast-memory` repo (`ek33450505/cast-memory`) with install.sh and Homebrew tap
- `homebrew-cast-memory` tap formula

---

## v4.2 — TUI Dashboard & Tidy (2026-04-03)

Two new user-facing subcommands and several fixes.

### Added
- `cast dash` — Textual-based terminal UI for live CAST observability. Shows active agents, today's stats with sparkline, recent runs table, and system health. Reads `cast.db` and `~/.claude/` directly. Requires `textual` (installed automatically by `install.sh`).
- `cast tidy` — cleanup subcommand with `--dry-run` flag. Prunes plans, events, logs, DB rows, and briefings older than `cleanupPeriodDays` (default: 14). Configured via `config/cast-cli.json`.
- `CHEATSHEET.md` — comprehensive quick-reference for all CAST commands, agents, hooks, and config paths.

### Fixed
- `settings.json`: corrected `spinnerVerbs` to object format (was array, caused parse error)
- Morning briefing agent: removed broken AppleScript, fixed `cast.db` path
- `cast-cron-setup.sh`: updated cron jobs to use `--agent` flag for proper agent dispatch
- `config.sh`: populated real project paths (was placeholder template values)

---

## v4.1 — Native Adoption (2026-04-02)

Adopt native Claude Code features, remove CAST overlap.

### Replaced
- `cast-cost-tracker.sh` removed — native `cost.total_cost_usd` field in statusline replaces it
- `cast-security-guard.sh` removed — security guard behavior migrated to sandbox `denyRead`/`denyWrite` rules in settings.json
- Prettier `PostToolUse` hook removed — Claude Code formats natively

### Deleted (dead routing scripts)
- `cast-route-install.sh` — model-based routing via agent frontmatter makes this obsolete
- `cast-route-review.sh` — same rationale
- `cast-routing-feedback.sh` — mismatch feedback loop no longer needed
- `cast-mismatch-analyzer.sh` — depended on deleted mismatch_signals table

### Added
- `cast-pre-compact-hook.sh` — `PreCompact` hook for dumb-zone detection
- `cast-statusline.sh` — surfaces native cost and token data in session statusline
- `settings.json` committed to repo for reproducible installs

### Agent Frontmatter
- `code-reviewer`: `background: true` added — runs without blocking the main session
- `morning-briefing`: `initialPrompt: "/morning"` added
- All agents: `effort` frontmatter verified across all 17 definitions

### Tests
- `cast-security-guard.bats` removed (9 tests for deleted script)
- **262 BATS tests passing (0 failures)**

---

## v4.0 — CAST Rebuild (2026-04-02)

Major cleanup removing accumulated rot from v1–v3.4. No new features — reduction only.

### Removals
- Deleted `observe-*` shadow system (7 scripts)
- Removed 21 hooks from settings.json; consolidated guard hooks with matchers
- Gutted `bin/cast`: removed daemon, airgap, profile, route-test, learn, compat, upgrade, queue, run, audit subcommands
- Removed 17 stale files: research/, scripts/archive/, templates, plist, requirements.txt
- Deleted 5 test files for removed features
- Removed `CLAUDE.md.template` (replaced by committed settings.json)

### Schema
- cast.db rebuilt at v7: dropped 5 empty tables (`task_queue`, `budgets`, `mismatch_signals`, `quality_gates`, `dispatch_decisions`)
- Added `batch_id` column to `agent_runs`
- Canonical tables: `sessions`, `agent_runs`, `routing_events`, `agent_memories`

### Reduced
- `bin/cast`: 2331 → 976 lines
- `install.sh`: 351 → 193 lines (removed templates, daemon, managed-settings merge)
- Hooks wired in settings.json: 33 → 15 (then 13 after v4.1)

### Added
- `cast agents` subcommand — reads agent frontmatter, lists roster
- `cast hooks` subcommand — reads settings.json, lists wired hooks
- `sessions.ended_at` UPDATE in `cast-session-end.sh`
- `batch_id` support in `cast-subagent-start-hook.sh`

### Tests
- Rewrote `cast-cli.bats` for v4 subcommands
- **271 BATS tests passing (0 failures)**

---

## v3.4 — Security & Portability Hardening (2026-04-02)

33-issue audit pass. No feature additions — hardening and correctness only.

### Security
- **S1** — `cast-permission-hook.sh` Python injection fix: user-controlled input now passed via argument vector, not string interpolation
- **S2** — `cast-merge-settings.sh` path injection fix: file paths are validated and quoted before use in shell expansions
- **S3** — `cast` CLI: `--model` flag added to allow explicit model override at invocation time

### Portability
- **P1** — All personal absolute-path (`/Users/<user>`) hardcodes replaced with `__HOME__` tokens throughout hook scripts and config files
- **P2** — `install.sh` now runs `sed` substitution on `__HOME__` tokens during plist install, enabling cross-user installation

### Settings Cleanup
- **SC1** — Removed invalid matchers and hooks from `settings.json` that referenced non-existent scripts or used unsupported hook syntax
- **SC2** — Pruned unconfirmed environment variables from settings to reduce noise and prevent unexpected behavior

### Metadata & Agents
- **M1** — `frontend-qa` agent added to `install.sh` sync list and `agents/core/`
- **M2** — `test-writer` model corrected from haiku to sonnet in frontmatter
- **M3** — Agent count updated to 17/17 across install.sh, README, and settings

### Daemon Cleanup
- **D1** — `cast-sync.sh` replaced `castd pause/resume` calls with `flock` lockfile pattern; no daemon dependency
- **D2** — `cast-notify.sh` stale daemon event references removed

### New Docs
- **DOC1** — `docs/native-tools-reference.md` added: 8 confirmed Claude Code native tools with parameter signatures and usage notes

### Test Suite
- 324 BATS tests passing (0 failures)

---

## v3.3 — Phase 11: Audit Hardening (2026-04-01)

### Code Fixes (C1–C8)

- **C1** — `cast-task-completed-hook.sh` added to repo and wired into `install.sh`
- **C2** — `cast-db-log.py` silent exceptions replaced with structured error logging to `~/.claude/logs/db-write-errors.log`
- **C3** — Orchestrator classifies TRUNCATED responses separately from BLOCKED; no cascade on truncation
- **C4** — All critical hook scripts gain `_log_error()` helper — no more silent failures
- **C5** — `cast-audit-hook.sh` PII enforcement is advisory by default; opt into strict mode via `CAST_PII_ENFORCEMENT=strict`; 9-pattern safelist added to suppress false positives
- **C6** — `cast-memory-write.sh` SQL injection fixed — `sed` string escaping replaced with Python parameterized queries
- **C7** — Orchestrator `TodoWrite` references replaced with `TaskCreate`/`TaskUpdate`
- **C8** — `docs.md` command fixed — `doc-updater` → `docs` agent name

### Hardening Fixes (H1–H9)

- **H1** — `install.sh` now syncs `agents/core/*.md` to runtime on every install
- **H2** — `cast-memory-backup.sh` now includes `cast.db`, `plans/`, and `auto-memory/` in backup tarball
- **H3** — `cast-agent-memory-init.sh` ghost agent list removed — dynamic discovery via `find ~/.claude/agents/`
- **H4** — `code-writer` and `devops` agents no longer self-dispatch review chains — use Recommended Next Agents pattern instead
- **H5** — Orchestrator checkpoint system added — plans survive session disconnects mid-execution
- **H6** — Orchestrator policy enforcement gate added — reads `config/policies.json` before each batch dispatch
- **H7** — `post-tool-hook.sh` exits non-zero on prettier crash or status file write failure
- **H8** — SQLite WAL mode enabled; subagent hooks retry up to 3× with backoff on `SQLITE_BUSY`
- **H9** — 4 runtime-only scripts committed to repo: `cast-ci-monitor.sh`, `cast-route-install.sh`, `cast-routing-feedback.sh`, `tidy.sh`

### Behavior Change

- **Approval gate removed** — Orchestrator no longer pauses for user confirmation before batch dispatch; queue display is informational only, execution is immediate

---

## 2026-03-31

### Schema v6 + SessionStart write (`e4019cb`)
- **Migrated:** cast.db v5 → v6: added `event_type` and `data` columns to `routing_events` table
- **Fixed:** Spurious `exit 0` in v4→v5 migration path that caused the migration to silently succeed without running
- **Updated:** Fresh-install `CREATE TABLE routing_events` now includes `event_type` and `data` columns
- **Added:** `cast-session-start-hook.sh` writes `INSERT OR IGNORE` into sessions table on SessionStart (GAP-005)
- **Schema version:** bumped to 6

---

- 2026-03-28: Add cast-archive.sh — automated Stop hook for ~/.claude/ file archiving and cast.db pruning

## Phase 5 (2026-03-22 to 2026-03-26)

### Merge Skill (`b2edc4c`)
- **New:** `skills/merge/` — reusable skill fragment for git merge, rebase, and conflict resolution scenarios
- **New:** Scenario detection logic routes to appropriate merge strategy based on conflict type
- **Added:** `merge` agent promoted to core tier; dispatch routing wired in routing-table.json

### Specialist Agents — 6 New Agents (`1c87077`)
- **New:** `frontend-designer` — production-grade UI and design systems (React, Vue, Tailwind, MUI, shadcn)
- **New:** `framework-expert` — framework-native implementation for Laravel, Django, Rails, React, Vue
- **New:** `pentest` — automated security scanning, dependency audits, OWASP scanning (reports only, no file writes)
- **New:** `infra` — Terraform/IaC and cloud resource provisioning (AWS, GCP, Azure)
- **New:** `db-architect` — schema design, migration authoring, query optimization (write-capable counterpart to `db-reader`)
- **Updated:** Agent registry in CLAUDE.md.template updated to 42 total agents

### Documentation Updates (`1c1eeae`)
- **Updated:** README to document v1.9.0 validation output and new check table
- **Added:** Stage 2.5 architecture diagram entry for semantic routing
- **Added:** Parallel post-chain protocol section
- **Added:** ACI reference sections

### Infrastructure Hardening (`232f212`)
- **New:** Dry-run mode — `CAST_DRY_RUN=1` bypasses all hook side effects for safe testing
- **New:** `stop-hook.sh` — runs at session end: routing feedback, project board derivation, agent memory seeding, temp file cleanup
- **New:** `cast-rollback.sh` — restores working tree to pre-batch state after orchestrator failures
- **New:** `cast-board.sh` — derives project board state from event log
- **Fixed:** Four identified gaps from code audit (see commit body for details)

### Agent Profiling (`13ce26e`, `341c947`)
- **Removed:** Stage 2.5 semantic routing — reserved for future Claude Embeddings API integration
- **New:** `cast-agent-stats.sh` — agent performance profiling: hit rate, BLOCKED rate, avg turn count per agent
- **New:** `cast-validate.sh` v1.9.0 — adds 4 new checks (8–11): route install script, stop-hook wiring, proposals schema, security post_chain
- **Note:** semantic routing infrastructure remains in codebase for future development

---

## v1.5.0 — Fix (2026-03-26)

### Stale Count Corrections
- **Fixed:** `install.sh` menu string updated from "36 agents, 26 commands, 9 skills" to "42 agents, 32 commands, 13 skills"
- **Fixed:** `README.md` installer example updated from "36 agents, 32 commands, 12 skills" to "42 agents, 32 commands, 13 skills"
- **Fixed:** `README.md` validation output example updated from "36 agents" to "42 agents"
- **Fixed:** `~/.claude/CLAUDE.md` — added missing `[CAST-DISPATCH-GROUP]` directive to Hook Directives section (version drift from CLAUDE.md.template)

---

## Phase 4 (2026-03-22)

### Universal Dispatcher
- **New:** `/cast <request>` command — analyzes user intent and dispatches specialist agents
- **Changed:** `route.sh` stripped to logging-only for observability (no more text injection or dispatch messages)
- **Changed:** `CLAUDE.md.template` compressed from 175 to ~75 lines (delegation protocol now implicit in /cast behavior)
- **Added:** BATS test suite for `route.sh` (16 tests covering all routing scenarios and edge cases)

### Pattern Matching Simplification
- **Removed:** Overly broad planner patterns (`implement`, `we need to`, `i want to`, etc.) — replaced by Claude NLU in /cast
- **Removed:** `spawn-mode` from `route.sh` (superseded by explicit `/cast` invocation)
- **Removed:** `post-write-review.sh` and `code-review-gate.sh` PostToolUse hooks (enforcement moved to user command)
- **Simplified:** Stop hook to one-line prompt (reduced unnecessary output)

### Architecture Shift
- **From:** regex pattern matching (90 patterns, 15 routes) + text injection enforcement
- **To:** Claude's native NLU via /cast + explicit user commands
- **Result:** `route.sh` now observation-only (logs to dashboard), dispatch is user-initiated and transparent

---

## Phase 2 (2026-03-21)

### Routing System
- **Fixed:** `route.sh` false-positive on internal Claude Code `<task-notification>` XML messages — they now exit cleanly with no output
- **Changed:** Routing hints now instruct Claude to **dispatch agents directly** (not ask-first). The routing loop goes from 4 steps → 1 step.
- **Added:** `no_match` action logged to `routing-log.jsonl` for tracking routing miss rate (future: triggers Haiku router agent when miss rate > 20%)
- **Added:** 4 new routing patterns: `e2e-runner` (playwright/e2e test), `build-error-resolver` (typescript/build errors), `presenter` (slide deck/presentation), `morning-briefing` (daily briefing/schedule)
- **Fixed:** `commit` pattern tightened — no longer fires on "commit to this approach" or similar phrases

### Agents
- **Hardened:** `doc-updater` — added output format section, diff preview workflow, error handling table (was 16/25, now 23/25)
- **Synced:** `e2e-runner` installed version updated to match repo source (generic stack discovery replaces hardcoded project names)
- **Updated:** Agent quality rubric — re-scored `presenter` (14→20), `browser` (16→20), `e2e-runner` (16→23), `doc-updater` (16→23)

### Discoverability
- **Added:** `/help` command — lists all installed agents with model, command, and trigger conditions; explains routing system; shows examples with cost hints

### Installer
- **Updated:** Post-install "Next steps" now includes `/help` and a routing test example

### Branding
- **Renamed:** Project is now officially **CAST — Claude Agent System & Team** (README title updated)
- **Added:** Honest comparison table vs. NanoClaw v2 and Ruflo v3
- **Updated:** Architecture diagram agent/command counts from 23 → 24
- **Updated:** Router section describes Phase 2 auto-dispatch behavior

---

## Phase 1 (2026-03-20)

- Initial release: 24 agents, 24 commands, 9 skills, 3 lifecycle hooks
- Hook-based routing with regex pattern matching + Opus escalation via `opus:` prefix
- Agent quality rubric (`docs/agent-quality-rubric.md`) — 5-dimension scoring
- Cross-platform support — macOS + Linux/WSL with graceful degradation for macOS-only skills
- Companion dashboard: [claude-code-dashboard](https://github.com/ek33450505/claude-code-dashboard)
