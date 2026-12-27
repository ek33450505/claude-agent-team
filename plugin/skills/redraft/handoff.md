# Handoff template

One handoff file per redraft. Update the same file each session, because the running state is in `PROGRESS.md`. If the `tin-can` skill is installed, follow it for the file name, the location and the launch line; otherwise save it to `~/.claude/resume-prompts/<date>-<repo>-<slug>-redraft.md`.

A new session cannot start `/redraft` by itself, so the KICKOFF names the skill file to read.

```markdown
---
repo: {{repository directory name}}
---
# Handoff: redraft of {{page or component}}

## KICKOFF
The user started this redraft with /redraft and is continuing it.
1. Read `{{absolute path to the redraft SKILL.md}}`, above all its Hard stops.
2. In `{{absolute path to PROGRESS.md}}`, read START HERE, the ticked checkpoints, "Must not break" and "Decisions and approvals".
3. Run its Verify commands, then do its next action. Do not restart finished checkpoints.

## State
See START HERE. Worktree `{{path}}`, branch `redraft/{{slug}}`. Nothing is pushed.
Backup: `{{path to the bundle and the plan folder archive}}`.

## Next steps
See START HERE.

## Constraints
- No push, PR, merge or production change without the user's explicit go. Approvals so far: {{none / quoted, with their limits}}.
- {{Rules for this page that are not in the repo's CLAUDE.md.}}

## Verification
{{The same commands as in START HERE, with expected results.}}
```
