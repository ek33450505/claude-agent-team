# Redraft log: {{page or component}}

Status: open
<!-- open | closed. /redraft resume looks for "Status: open". -->

## START HERE
<!-- REPLACE this block at the end of every session; never add a second one. Under 40 lines. A new session reads this, "Must not break" and "Decisions and approvals", and nothing else in the log. -->
- **Updated:** {{date and time}}
- **Checkpoint:** {{number and name}}
- **Next action:** {{one concrete step}}
- **Then:** {{the two or three steps after it}}
- **Main checkout:** {{path}}, stays on `{{branch}}`. {{Jobs or sessions that use it.}}
- **Worktree:** {{path}}, branch `redraft/{{slug}}`, at `{{sha}}`, {{clean / what is uncommitted}}. Pushed: no.
- **Server:** `{{command}}` at {{url}}. "Before" version: {{how to open it}}.
- **Data:** {{read-only copy / production, look only}}
- **Direction:** {{not picked yet / the pick. Do not reopen.}}
- **Waiting for the user:** {{questions, or none}}
- **Verify:** `{{commands that show the state above is true, with the expected result}}`
- **Read before continuing:** {{at most three files, such as rounds/2.md}}

## Checkpoints
- [ ] 0 Baseline
- [ ] 1 Critique
- [ ] 2 Directions, user's pick
- [ ] 3 First draft
- [ ] 4 Rounds (minimum 3, last two clean)
- [ ] 5 Hardening
- [ ] 6 User's review, one PR

| Round | Commit | Design expert | Visitors | Above minor | Clean? | Details |
|---|---|---|---|---|---|---|

## Must not break
<!-- Features, links, figures, accessibility and search details that every version has to keep. -->

## Decisions and approvals
<!-- Newest first. The user's words, the date, and exactly what it covers. Praise is not a decision. -->

## Checks we rely on
| Check | What a pass would look like if the bug were still there |
|---|---|

## Sessions
<!-- Newest first, at most five lines each: what changed (commits), what is still weak, what could not be checked. -->
