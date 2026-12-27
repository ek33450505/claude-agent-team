# Hardening checklist

Copy this into the plan folder. Mark each line **passed** (with the evidence), **not applicable**, or **not checked** (with the reason). "Not checked" goes into the report to the user.

## In the first draft
Do these in checkpoint 3 and repeat them at the end. Found late, they were expensive.
- [ ] Tap test at every touch size: for each visible control, the element at its middle and corners (`elementFromPoint`) is the control itself, and a larger tap area does not cover its neighbors. Pictures, keyboard tests and axe do not show this.
- [ ] Every filter is tried with a place or group already chosen. The same state reached by link, click, Back and closing a panel shows the same numbers.
- [ ] Anything that moves: compare before and after a drag, a slow zoom and a return, and count what changed that should not.
- [ ] Each new layout: open, close, Back, turn the phone. A panel that hides its overflow cannot slip when something inside gets focus.

## Truth
- [ ] Every figure on the page is computed or sourced, not typed in.
- [ ] A figure that describes a picture is counted from the picture, not from the program's own idea of it, in the hardest case (smallest area, least exact data).
- [ ] The main figures agree with the same figures on other pages. If they measure different things, the page says so beside the number.
- [ ] Labels match what is counted: planned or real, all or only those with data, the date it happened or the date it was recorded.
- [ ] Each sentence, read once: true in every case, "it", "all" and "none" point to the right thing, the date is the date of what it says, and the source uses the same word. Test sentences built from parts over all combinations and against the real data.
- [ ] Empty, partial and failed data each show something honest, never a zero that looks real.

## Copying and abuse
Do this before the final build, and again whenever an endpoint, data file or limit is added. Have the repo's security reviewer check it.
- [ ] Write a short script against the local server, and measure how much of the data it collects in how many requests. Compare that with the live page. The new page must not make bulk copying easier. Measure before choosing a limit, and write the numbers beside it.
- [ ] No private or paid field reaches the browser: check the HTML, the scripts, the data files and every response.
- [ ] After every fix: does the browser now send something new, to whom, and did the visitor ask for it?
- [ ] Old data files that no page uses any more are gone.
- [ ] For each new limit, ask who could trip it on purpose. A site-wide limit that one person can use up is an off switch for everyone.
- [ ] Each limit still behaves safely when its counter or database is down, and when an answer comes from a cache.
- [ ] What visitors type does not end up in URLs, logs or shared caches, and the privacy page is still true.

## Only if the page has it
- [ ] Search or input: a reviewer types a long list of real inputs through the real field (famous names, names that contain filter words, codes that do not exist, one name for two places, misspellings, half-typed names). A new way to read input may only add answers, never hide ones found before. Typed text survives "Done" on a phone keyboard.
- [ ] Data that loads: slow every request by 3 seconds once and read the page while it waits. No new heading sits over old rows, and a number is dropped when its question has changed.

## Everyone can use it
- [ ] An automated accessibility check in every state, not only on load.
- [ ] Keyboard only: order, visible focus, and focus is not lost after an action.
- [ ] A screen reader gets the same information as the picture or chart.
- [ ] 200% zoom, forced colors, reduced motion, print.
- [ ] Text contrast is computed, also over pictures. Color never carries meaning alone.
- [ ] Without JavaScript, and without any special graphics feature the page uses, the words and links still work.

## Every screen
- [ ] Chromium, Firefox and WebKit (`shoot.mjs --browser`).
- [ ] Just below and above every layout breakpoint, a short laptop screen, a very wide one and the smallest phone. Nothing scrolls sideways: compare `scrollWidth` with the width you set, never with `innerWidth`, which grows with the page in Chromium's phone emulation and hides the problem. In tables, keys and number columns, measure centers and edges.
- [ ] A real phone. An emulator on a fast computer proves nothing about a slow phone.

## Speed and search
- [ ] A production build compared with the baseline: load time, layout shift, page weight, smoothness while scrolling. Not measured while another heavy job is running; write the machine's load beside each measurement.
- [ ] Title, description, main heading, internal links and server-rendered text are kept, or changed on purpose.

## Tests and release
- [ ] The repo's full local checks pass on a clean checkout, with the data and the runtime version that CI has.
- [ ] Every version the page can show (no graphics card, reduced motion, touch, small screen) is listed with one test for each, and each new test was seen to fail on the old build.
- [ ] Tests for the old version are updated or removed, and so is code that nothing uses any more.
- [ ] Release steps outside the PR (cache purge, firewall rule, data fix) are listed. Each needs its own go.
