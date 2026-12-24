# CAST Agent Roster

> Canonical agent roster (referenced by README). See also: [Agent Contracts](agent-contracts.md) | [Quality Rubric](agent-quality-rubric.md)

27 core specialists. Each is a markdown file in `~/.claude/agents/` with YAML frontmatter defining model, memory, and isolation. Agent responses validate against JSON schemas in `schemas/` — status-block contract, work-log entries, and routing events are machine-readable for API pipelines and validation tools.

### Core Implementation & Review

| Agent | Model | MaxTurns | Purpose |
|---|---|---|---|
| `frontend-writer` | sonnet | 80 | Implementation specialist for frontend feature work, bug fixes, and planned changes |
| `backend-writer` | sonnet | 80 | Implementation specialist for backend feature work, bug fixes, and planned changes |
| `debugger` | sonnet | 50 | Debugging specialist for errors, test failures, and unexpected behavior |
| `planner` | sonnet | 20 | Planning specialist that converts feature requests into specs and ordered task breakdowns |
| `researcher` | sonnet | 40 | Multi-purpose research and analysis specialist for codebase exploration and synthesis |
| `db-reader` | sonnet | 25 | Read-only data-analysis specialist for SQL queries, data exploration, and reporting against BigQuery or SQLite |
| `security` | sonnet | 20 | Security review specialist for auth, input validation, secrets, and vulnerability audit |
| `code-reviewer` | haiku | 50 | Post-change code review — use immediately after writing or modifying code |
| `test-writer` | haiku | 50 | Test design specialist — writes test suites covering happy path, edge cases, and error states |
| `test-runner` | haiku | 20 | Test execution gate — runs the project test suite and gates the chain on real exit codes |
| `eval-writer` | sonnet | 25 | Eval and benchmark fixture author for Claude API and CAST agent prompts |
| `pr-reviewer` | sonnet | 25 | Holistic pull-request reviewer — reads full diff, commit history, and linked issues at PR-open time |
| `frontend-qa` | haiku | 20 | Frontend QA specialist for React/TypeScript — prop correctness, API contract alignment, a11y |

### Operations & Workflow

| Agent | Model | MaxTurns | Purpose |
|---|---|---|---|
| `commit` | haiku | 20 | Git commit specialist — stages and commits with semantic messages |
| `push` | haiku | 15 | Git push specialist — verifies branch safety and sets upstream |
| `merge` | haiku | 20 | PR lifecycle agent — git merges, rebases, conflict resolution |
| `devops` | haiku | 15 | CI/CD pipeline management and GitHub Actions workflow authoring |
| `infra-writer` | haiku | 20 | Docker/containerization, infrastructure-as-code (Terraform, CloudFormation stubs), deployment configuration, and environment management |
| `bash-specialist` | sonnet | 30 | Shell scripting specialist for CAST hook scripts, BATS tests, and automation |
| `docs` | haiku | 20 | Documentation specialist — README audits/rewrites and doc updates after code changes |
| `report-writer` | haiku | 20 | Status/chain-reporting specialist — weekly status updates, project health checks, multi-agent chain execution summaries |
| `email-drafter` | haiku | 15 | Email and portfolio-sync specialist — drafts Gmail messages for review (never sends) and syncs showcase repo READMEs with project state |
| `morning-briefing` | haiku | 25 | Daily briefing agent — gathers git activity, action items, and CAST health summary |
| `release-notes` | haiku | 15 | Release notes generator — structured changelogs from git commits |

### Specialist Review

| Agent | Model | MaxTurns | Purpose |
|---|---|---|---|
| `migration-reviewer` | opus | 20 | Database schema change reviewer — analyzes migration files for safety and rollback plans |
| `api-contract` | haiku | 20 | API contract guardian — detects breaking changes in REST endpoints |
| `dep-auditor` | haiku | 15 | Dependency auditor — reviews package changes for CVEs, licenses, version compatibility |

**Model tiering:** Haiku (16 agents) for review, commit, ops, and doc work (lowest cost); Sonnet (10 agents) for implementation, planning, and research (mid cost); Opus (1 agent) for high-stakes schema review (highest cost). Tiering scales cost savings across the swarm. Rates live in `config/model-pricing.json`.

**Note on turn budgets:** `code-reviewer` carries a maxTurns of 50 — notably higher than the 15–25 band most non-implementation agents occupy — which may correlate with its `background: true` frontmatter flag (background/async execution), though the exact rationale for this distinction is not documented elsewhere, so treat this as an observed asymmetry rather than a confirmed causal link.

**Main-loop default (inline session):** the `sonnet` alias, set in `managed-settings.d/16-model-defaults.json`. New Sonnet versions arrive automatically with Claude Code. That avoids a stale pin (the previous pinned ID had fallen two releases behind) at the price of a model change nobody picked; to prevent that, pin a full model ID in the personal fragment. Rates live in `config/model-pricing.json`; verify against <https://platform.claude.com/docs/en/about-claude/pricing> before changing them, never from memory.

**Personal override:** to run a different default locally, add a downstream-only fragment that sorts last, such as `~/.claude/managed-settings.d/90-personal-defaults.json` with `"model"`, `"effortLevel"` or `permissions.defaultMode`. `install.sh` leaves fragment names that are not in the repo alone, and the deep merge lets the last fragment win. The file takes effect on the next `install.sh` (or a manual `bash scripts/cast-merge-settings.sh`), because creating it does not rewrite `~/.claude/settings.json` by itself. The same rewrite discards a `/model` pick that Claude Code saved in the `"model"` key there (it does this since 2.1.153, per its changelog), so put a lasting model choice in the personal fragment. Per-model effort saved by `/effort` (under `modelSettings`) is kept across installs. A top-level `"effortLevel"` in that user settings file is ignored by Opus 5.5, Sonnet 5.5, Haiku 5.5, Fable 5.2 and newer models (source: Claude Code's model configuration docs, December 2026). A level you saved for a model wins over a level later shipped in a fragment, except `maxEffortLevel`, which only fragments can set.

**Manual escalation:** `/model opus` for the hardest reasoning tasks, Opus being the subagent ceiling; `/model fable` for the very hardest **solo** work only (no fan-outs — see warning below).

> **⚠ Workflow / Explore / Plan / general-purpose subagents INHERIT the main-loop model.** A `/model fable` session that fans out a Workflow spawns *Fable* subagents — which violates the "no Fable dispatches / Opus is the subagent ceiling" rule. Keep `/model fable` to solo work only; for fan-outs stay on Sonnet or Opus (or set per-agent model overrides in the Workflow script). `migration-reviewer` is unaffected — its frontmatter `model: opus` is explicit and does not inherit from the main-loop setting.
