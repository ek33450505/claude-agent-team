---
description: CAST roadmap command
---

Show CAST's open work from `plans/next-session.md` (maintenance mode — the backlog lives there).

## Usage

- `/roadmap` — Summarize open work
- `/roadmap next` — Show the NEXT ACTION and the protocol for running it

## Arguments

$ARGUMENTS

## Instructions

Read `~/Projects/personal/claude-agent-team/plans/next-session.md`. It is the only top-level `.md` in `plans/`. Completed history lives in `plans/archive/`; don't read the archive unless asked.

### No arguments — show the plan

Display concisely: the NEXT ACTION line, then one line per item under "Optional candidates", "Scheduled", "Ecosystem pass" and "Needs a decision from Ed". Label the last group as needing Ed's decision. End with: "Run /roadmap next for the next action."

### `/roadmap next`

Print the `▶ NEXT ACTION` line verbatim, then the **Per-unit protocol** section. Do not start work, start planning, or dispatch agents. The user decides when to start.

## Rules

- Read-only: never edit `plans/next-session.md` from this command. Its structure feeds `scripts/cast-resume-scaffold.py` (see the file's Resume-tooling contract).
- Never present an item under "Needs a decision from Ed" or "Optional candidates" as ready to build.
- If the file does not exist, output "No plan at plans/next-session.md." and stop.
