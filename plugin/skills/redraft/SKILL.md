---
name: redraft
description: Redesign or polish one page or component by treating the live version as a rough draft - critique, working prototypes, blind judging, then rounds with a new critic each time. Runs only when the user types /redraft.
argument-hint: "<page or component> | resume"
user-invocable: true
disable-model-invocation: true
---

# Redraft

Request: $ARGUMENTS

> Treat the current version as a rough working draft. Render it, zoom in, and fix whatever looks worst. When you think you're done, call that the first draft. Have a fresh subagent critique it like a picky expert, then take another full pass. Repeat with a new critic each time. At the end of each session, say what is still weak and what you couldn't check. Redesigns are allowed. Hold it from production, let the user check it locally, and merge one PR after several rounds.

## Hard stops

- **Starting this skill approves nothing outside the worktree.** "Merge one PR" in the brief is the goal, not an approval. A push, PR, merge, deploy, production write, or change to a CDN, DNS or shared service needs the user's explicit go for that action, on this page. An approval given for another page does not count. Log each approval in the user's words, with its limits.
- **The user picks the direction.** Praise is not a pick. Ask, and wait for an answer.
- **One page, one PR, one release, one open redraft per repo.** If a log in the plan folder has `Status: open` for something else, say so and stop.
- **Stay on this page.** A shared piece (header, footer, tokens) affects every page: ask before changing one, then check it on every page type.

## Start or resume

- **`resume`:** find the open log: `plans/*-redraft/PROGRESS.md` in the main checkout, else `~/.claude/plans/<repo>/*-redraft/PROGRESS.md`. Two open logs: ask which. Read the repo's CLAUDE.md, and from the log only START HERE, the ticked checkpoints, "Must not break" and "Decisions and approvals". Run the Verify commands and continue from the next action. If that is a question to the user, ask it again; do not answer it yourself. If the repo disagrees with the log, trust the repo and correct the log. Never repeat a ticked checkpoint.
- **Nothing given:** ask which page or component.
- **Anything else:** look for an open log first, in the same places as for `resume`, then checkpoint 0. If the user asked for polish only, mark checkpoint 2 "skipped, polish only" with the user's words.

**Size.** Tell the user which row applies before you start, and log it.

| Job | Directions | Prototypes | Blind judges | Critics per round | Rounds, then stop and ask |
|---|---|---|---|---|---|
| Page | 6 or more | 3 or 4 | 2 | 2 (expert, visitors) | 3; may leave after 2 |
| Component (judged inside a real page as well as alone) | 3 | 2 | 2 | 2 | 2 |
| Polish only | 0 | 0 | 0 | 2 | 2 (round 1 finds, round 2 confirms) |

## Checkpoints

Tick one in the log only when its "done" test holds.

| # | Checkpoint | Done when |
|---|---|---|
| 0 | Baseline | Pictures at every size, and numbers, are in the plan folder; the "before" version can still be opened; any private data found is reported to the user |
| 1 | Critique | One merged, ranked list exists; each claim about a fact is marked checked or wrong |
| 2 | Directions | The user has picked, and the pick is logged in their words; or they asked for polish only |
| 3 | First draft | The pick (polish only: the fixes for the ranked list) is built properly, reviewed and committed, and you have looked at it at every size |
| 4 | Rounds | At least two rounds, no blocker or major left open, the last check passed (or the user said to ship without it), and the user agrees |
| 5 | Hardening | Every line of [hardening.md](hardening.md) is passed, or listed as not checked with the reason |
| 6 | Review and PR | The user approved it on a real phone and a desktop, then gave the go; one PR is merged and production was checked |

### 0. Baseline
1. Read the repo's CLAUDE.md. Check the state of the main checkout, and which scheduled jobs or sessions use it. Leave it on its branch.
2. Create a worktree beside the repo on a new branch `redraft/<slug>`, from an up-to-date main branch.
3. Make the plan folder `plans/<date>-<slug>-redraft/` in the **main checkout**, so it outlives the worktree. If git does not ignore `plans/`, use `~/.claude/plans/<repo>/` instead. Copy [progress.md](progress.md) there as `PROGRESS.md`. Everything worth keeping goes in this folder, never only in a scratch folder.
4. Start a local server for the worktree. Prefer data that cannot be written to. If only production data will do, look only: never submit a form. Log the one data copy every fact is checked against (path and date). Freeze the "before" version together with its data files, or a later repair in the worktree improves it silently.
5. Take pictures: `node <this skill's folder>/shoot.mjs <plan folder>/shots/00-baseline --url <url>`, plus `--selector <css>` for a component. If the project has no Playwright, point `--playwright` at one that does. Read the report line of every size, not only the exit code: `ok` false or `truncated` means the pictures are missing or incomplete (take them by hand, and say so), `sidewaysPx` above 0 means the page is wider than the screen, `scrolled: "inner"` means the page scrolls inside a panel, `mobileEmulationOff` means a too-wide phone page was retaken without phone emulation, and `unseen` names a part that was not photographed, even when `ok` is true. Look at the pictures full size, and use the live page too: stills hide bad motion.
   - For a page that uses WebGL, check `renderer`: with a software renderer (SwiftShader, llvmpipe) the page may show a simpler version that few visitors see. On macOS `--browser chromium --launch-args=--use-angle=metal,--enable-gpu,--ignore-gpu-blocklist` worked. For a named state of the page, run it again with that state's address and a new folder.
6. Record load time, layout shift, page weight and page length from a production build.
7. Look at what the live page sends to the browser: HTML, scripts, data files. Critics who only look at the page will not see this. If it holds private data, tell the user at once and ask what to do. A fix is a separate change with its own go: do not start it, and do not hide it inside the redesign.

### 1. Critique
Write your own ranked list first. Then send fresh critics in parallel, using the prompts in [critics.md](critics.md): at least one design expert and one set of first-time visitors with jobs to do. Give them the page and one line on what the site is, never your list or a defense of the design. Merge everything into `CRITIQUE.md`: blocker, major, minor, and what to keep.

### 2. Directions
1. Write down genuinely different directions, not versions of one. For a page include: one that keeps today's idea and makes it superb, one without its main feature, one much shorter, and one that is a tool rather than a story. For each: the idea, what a visitor gets in five seconds, the cost, the main risk.
2. Build the best ones as rough working prototypes with real data, on desktop and phone, outside the app's routes.
3. Give each prototype and the live version a neutral code name. Serve one port per candidate with the same path, and the original data for "before". Have fresh judges rank them blind ([critics.md](critics.md)): do not say which is live, or which one you or the user likes. Builders and judges each get a folder that holds only what they may read. Judges' output and tools stay **outside** the plan folder, because that folder holds the answers, and builders' pictures stay out of the served folders.
4. For a mix, turn the judges' findings into a written brief with a "must not be combined" list. A prototype made or mixed later gets a blind comparison too, on new tasks, never the ones it was built with, before anyone picks it.
5. Show the user all of them side by side with the judges' results and your recommendation, including where you disagree with either. Ask for the pick, with any privacy or data questions; show new legal wording word for word. A mix is a valid pick. A pick with a new idea or a long must-fix list is refined as a prototype before the real build.

### 3. First draft
Polish only has no pick: fix the blockers and majors in `CRITIQUE.md`, then whatever looks worst. Build in small units: one writer agent per unit with its own files, then the repo's reviewers, then a commit. If the draft is large enough to need a plan with several agents, have `planner` write it and run `/orchestrate`. **Look at the rendered page yourself after each unit.** Code reviewers cannot see it. For anything drawn or moving, look first, then code review, then commit. Draw a new data file once and look at it. Before the rest is built on top, do the "In the first draft" part of [hardening.md](hardening.md), and "copying and abuse" if the page gets a new endpoint, data file or limit.

### 4. Rounds
Tell the user first: new critics keep finding real things, scores do not simply rise, and rounds 2 and 3 usually still find something above minor. The critics are the short part: in the first complete run they took about 20 minutes a round, and the fixes and their reviews two hours or more.

Each round:
1. Commit. Run the repo's full suite, browser tests included, on clean test data and with the runtime version its CI uses: a covered main button was once found only at the very end.
2. Give the critics a **fixed build of that commit**: `git worktree add --detach <folder> <commit>`, built there (`git archive` leaves out `export-ignore` files). A page that reloads while someone edits it produces false findings.
3. Compute the true answers to the visitors' tasks, and keep them out of the visitors' folder. Send a new design expert and new visitors. Never reuse a critic, and never tell them what earlier ones said.
4. Write `rounds/<n>.md`: each finding, its severity, and your ruling. Check every claim against the data before you act on it. A finding may be rejected only with evidence, written down.
5. Fix the worst first, with one owner per file: a writer who needs a change in another writer's file asks that writer. Every fix is reviewed on a wide sample of real cases, not a handful. The reviewer judges a frozen copy, so the next writer can start. Commit each approved part. After a layout fix, repeat the main path at that size: open, go in, one item, back. On the second fault from the same small piece of logic, take it out, or derive the value from the present state instead of remembering it.
6. Take another full pass over the whole page. Take new pictures and compare them with the last round and the baseline. If something got worse, say so and undo it.

**Leave only when all of these hold:**
- There were at least two rounds.
- Every blocker and major is fixed and the fix reviewed by someone who did not write it, or rejected with written evidence, or accepted by the user. A rejected finding does not count.
- Then one new visitor, who has seen nothing before, repeats the main tasks on the final fixed build and finds no blocker ([critics.md](critics.md), "Last check"). It is a short check, not a new round: a fix can cause the next blocker, and a reviewer who sees only the change misses it. If it finds a blocker, fix it, have the fix reviewed and send another new visitor; if that one finds a blocker too, stop and ask. "Ship" does not skip this check unless the user says so.
- You would choose this version over the live one at every size, and the user agrees.

If they do not hold after the last round in the size table, stop and ask: ship, one more round, or back to checkpoint 2 (polish only: a redesign is the next step). Ask again after each extra round. If a round only moves small things around, the idea is the limit.

### 5. Hardening
Work through [hardening.md](hardening.md). A fix that changes what a visitor sees gets the same short check by one new visitor.

### 6. Review and PR
Give the user the local link, before and after pictures, and what is still weak. Their approval of the page is not yet a go to publish: ask for the push and the PR by name. After that go: update from the main branch, run the repo's full local checks, push once, open one PR. The merge needs its own explicit go. A go given ahead ("merge on green") is logged with its conditions and what it does not cover, and is void if a condition changes. Afterwards check production with a real request and new pictures, set `Status: closed` in the log, and ask before removing the worktree or branch.

## Talking with the user

Give links while things are being built, saying which version each shows, with two or three things to try. Log praise, notes and decisions apart. If the user is away or in a hurry, collect open questions into one set, each with a recommended answer. The hard stops stay exactly as strict.

## Checks that measure the right thing

For each check you rely on, note in the round file what a pass would look like if the bug were still there. If a pass would look the same, the check proves nothing. Every test can be green while a number on the page contradicts the same number on another page, so compare key figures across the site.

## Agents

- Use the repo's own writers, reviewers and commit agent. Set a `model` on every dispatch. Critics, judges and the last check get the strongest one you may use: they are a small part of the cost (6% in the first complete run). Writers get a mid-size one, and the strongest only for a unit that failed once or has a stated reason, written in the log. Writers and code reviews were about two thirds of the cost, so give a new task to a fresh writer when the old one's context is large.
- Tell reviewers and critics that they are read-only, and compare file hashes before and after a review.
- A finished agent without a report: read its record before running it again. After a lost connection: check branch, staged files and servers, then continue the same agents. Start big batches away from other heavy jobs on the machine. Stop only the processes you started, by id.

## End of a session

Stop at a clean point, never mid-work: at the end of a checkpoint or round, or at about half the context.

1. Commit. Back up the unpushed branch and the plan folder outside the repo: `git bundle create <backup folder>/<slug>-<date>.bundle <branch>`, and an archive of the plan folder. Check that the bundle verifies.
2. **Replace** START HERE in the log. Keep it under 40 lines, and move older detail to the round files.
3. Write the handoff from [handoff.md](handoff.md).
4. Tell the user, plainly: what got better, with before and after pictures; **what is still weak**, worst first; **what you could not check**, and why; and how to continue: `/redraft resume`.

Never call it finished because a list is empty. Say what a picky expert would still complain about.

## How far this is proven

Checkpoints 0 to 6 were used completely on one page redesign (2026-12-26/27), up to the merge. The old exit rule could not be reached in three rounds, so it was replaced; the new one, the size table and the giveaway search have not been tried. Also not tried: a component, polish only, a repo without agents. When a run shows that a step works or fails, tell the user, so this section and the step can be corrected.
