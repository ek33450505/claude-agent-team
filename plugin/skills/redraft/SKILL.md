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

- **`resume`:** find the open log: `plans/*-redraft/PROGRESS.md` in the main checkout, else `~/.claude/plans/<repo>/*-redraft/PROGRESS.md`. Two open logs: ask which. Read the repo's CLAUDE.md, and from the log only START HERE, "Must not break" and "Decisions and approvals". Run the Verify commands and continue from the next action. If that is a question to the user, ask it again; do not answer it yourself. If the repo disagrees with the log, trust the repo and correct the log. Never repeat a ticked checkpoint.
- **Nothing given:** ask which page or component.
- **Anything else:** look for an open log first, in the same places as for `resume`, then checkpoint 0. If the user asked for polish only, mark checkpoint 2 "skipped, polish only" with the user's words.

**Size.** A page gets at least six directions and three or four prototypes. A component gets three directions and two prototypes, and is always judged inside a real page as well as alone.

## Checkpoints

Tick one in the log only when its "done" test holds.

| # | Checkpoint | Done when |
|---|---|---|
| 0 | Baseline | Pictures at every size, and numbers, are in the plan folder; the "before" version can still be opened; any private data found is reported to the user |
| 1 | Critique | One merged, ranked list exists; each claim about a fact is marked checked or wrong |
| 2 | Directions | The user has picked, and the pick is logged in their words; or they asked for polish only |
| 3 | First draft | The pick is built properly, reviewed and committed, and you have looked at it at every size |
| 4 | Rounds | At least three rounds, and the last two were both clean |
| 5 | Hardening | Every line of [hardening.md](hardening.md) is passed, or listed as not checked with the reason |
| 6 | Review and PR | The user approved it on a real phone and a desktop, then gave the go; one PR is merged and production was checked |

### 0. Baseline
1. Read the repo's CLAUDE.md. Check the state of the main checkout, and which scheduled jobs or sessions use it. Leave it on its branch.
2. Create a worktree beside the repo on a new branch `redraft/<slug>`, from an up-to-date main branch.
3. Make the plan folder `plans/<date>-<slug>-redraft/` in the **main checkout**, so it outlives the worktree. If git does not ignore `plans/`, use `~/.claude/plans/<repo>/` instead. Copy [progress.md](progress.md) there as `PROGRESS.md`. Everything worth keeping goes in this folder, never only in a scratch folder.
4. Start a local server for the worktree. Prefer data that cannot be written to. If only production data will do, look only: never submit a form. Give the user the link early and say which version it shows.
5. Take pictures: `node <this skill's folder>/shoot.mjs <plan folder>/shots/00-baseline --url <url>`, plus `--selector <css>` for a component. If the project has no Playwright, point `--playwright` at one that does. Read the report line of every size, not only the exit code: `ok` false or `truncated` means the pictures are missing or incomplete (take them by hand, and say so), `sidewaysPx` above 0 means the page is wider than the screen, `scrolled: "inner"` means the page scrolls inside a panel, `mobileEmulationOff` means a too-wide phone page was retaken without phone emulation, and `unseen` names a part that was not photographed, even when `ok` is true. Look at the pictures full size, and use the live page too: stills hide bad motion.
6. Record load time, layout shift, page weight and page length from a production build.
7. Look at what the live page sends to the browser: HTML, scripts, data files. Critics who only look at the page will not see this. If it holds private data, tell the user at once and ask what to do. A fix is a separate change with its own go: do not start it, and do not hide it inside the redesign.

### 1. Critique
Write your own ranked list first. Then send fresh critics in parallel, using the prompts in [critics.md](critics.md): at least one design expert and one set of first-time visitors with jobs to do. Give them the page and one line on what the site is, never your list or a defense of the design. Merge everything into `CRITIQUE.md`: blocker, major, minor, and what to keep.

### 2. Directions
1. Write down genuinely different directions, not versions of one. For a page include: one that keeps today's idea and makes it superb, one without its main feature, one much shorter, and one that is a tool rather than a story. For each: the idea, what a visitor gets in five seconds, the cost, the main risk.
2. Build the best ones as rough working prototypes with real data, on desktop and phone, outside the app's routes.
3. Give each prototype and the live version a neutral code name. Have fresh judges rank them blind ([critics.md](critics.md)): do not say which is live, or which one you or the user likes. Give judges an output folder and tools **outside** the plan folder, because that folder holds the answers, and keep the builders' pictures out of the served folders.
4. A prototype made or mixed later gets a blind comparison too, before anyone picks it.
5. Show the user all of them side by side with the judges' results and your recommendation, including where you disagree with either. Ask for the pick. A mix is a valid pick.

### 3. First draft
Build in small units: one writer agent per unit with its own files, then the repo's reviewers, then a commit. If the draft is large enough to need a plan with several agents, have `planner` write it and run `/orchestrate`. **Look at the rendered page yourself after each unit.** Code reviewers cannot see it.

If the page gets a new endpoint, data file or limit, do the "copying and abuse" part of [hardening.md](hardening.md) now, before the rest is built on top of it.

### 4. Rounds
Each round:
1. Commit, then give the critics a **fixed build of that commit**. A page that reloads while someone edits it produces false findings.
2. Send a new design expert and new visitors. Never reuse a critic, and never tell them what earlier ones said.
3. Write `rounds/<n>.md`: each finding, its severity, and your ruling. Check every claim against the data before you act on it. A finding may be rejected only with evidence, written down.
4. Fix the worst first. Then take another full pass over the whole page, not only the list.
5. Take new pictures and compare them with the last round and the baseline. If something got worse, say so and undo it.

A round is **clean** when neither kind of critic finds anything above minor. A rejected finding does not count against it. Leave after at least three rounds, when the last two were both clean and you would choose this version over the live one at every size.

After round 5 without that, stop and show the user what is left. If a round only moves small things around, the idea is the limit: offer to go back to checkpoint 2.

### 5. Hardening
Work through [hardening.md](hardening.md). A fix that changes what a visitor sees sends you back for one more round.

### 6. Review and PR
Give the user the local link, before and after pictures, and what is still weak. Their approval of the page is not yet a go to publish: ask for the push and the PR by name. After that go: update from the main branch, run the repo's full local checks, push once, open one PR. The merge needs its own explicit go. Afterwards check production with a real request and new pictures, set `Status: closed` in the log, and ask before removing the worktree or branch.

## Checks that measure the right thing

For each check you rely on, write down what a pass would look like if the bug were still there. If a pass would look the same, the check proves nothing. Every test can be green while a number on the page contradicts the same number on another page, so compare key figures across the site.

## Agents

- Use the repo's own writers, reviewers and commit agent. Set a `model` on every dispatch: the strongest one you may use for critics and judges, a mid-size one for writers. Tell reviewers and critics that they are read-only, and compare file hashes before and after a review.
- Start big batches away from other heavy jobs on the machine. Stop only the processes you started, by id.

## End of a session

Stop at a clean point, never mid-work: at the end of a checkpoint or round, or at about half the context.

1. Commit. Back up the unpushed branch and the plan folder outside the repo: `git bundle create <backup folder>/<slug>-<date>.bundle <branch>`, and an archive of the plan folder. Check that the bundle verifies.
2. **Replace** START HERE in the log. Keep it under 40 lines, and move older detail to the round files.
3. Write the handoff from [handoff.md](handoff.md).
4. Tell the user, plainly: what got better, with before and after pictures; **what is still weak**, worst first; **what you could not check**, and why; and how to continue: `/redraft resume`.

Never call it finished because a list is empty. Say what a picky expert would still complain about.

## How far this is proven

Written on 2026-12-25 from one real page redesign. Checkpoints 0 to 3 and the first critics of round 1 had been used on real work. The later rounds, the exit rule, hardening and the final review had not. When a run shows that one of them works or fails, tell the user, so this section and the step can be corrected.
