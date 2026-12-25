# Hardening checklist

Copy this into the plan folder. Mark each line **passed** (with the evidence), **not applicable**, or **not checked** (with the reason). "Not checked" goes into the report to the user.

## Truth
- [ ] Every figure on the page is computed or sourced, not typed in.
- [ ] The main figures agree with the same figures on other pages. If they measure different things, the page says so beside the number.
- [ ] Labels match what is counted: planned or real, all or only those with data, the date it happened or the date it was recorded.
- [ ] Empty, partial and failed data each show something honest, never a zero that looks real.

## Copying and abuse
Do this before the final build, and again whenever an endpoint, data file or limit is added. Have the repo's security reviewer check it.
- [ ] Write a short script against the local server, and measure how much of the data it collects in how many requests. Compare that with the live page. The new page must not make bulk copying easier.
- [ ] No private or paid field reaches the browser: check the HTML, the scripts, the data files and every response.
- [ ] Old data files that no page uses any more are gone.
- [ ] For each new limit, ask who could trip it on purpose. A site-wide limit that one person can use up is an off switch for everyone.
- [ ] Each limit still behaves safely when its counter or database is down, and when an answer comes from a cache.
- [ ] What visitors type does not end up in URLs, logs or shared caches, and the privacy page is still true.

## Everyone can use it
- [ ] An automated accessibility check in every state, not only on load.
- [ ] Keyboard only: order, visible focus, and focus is not lost after an action.
- [ ] A screen reader gets the same information as the picture or chart.
- [ ] 200% zoom, forced colors, reduced motion, print.
- [ ] Text contrast is computed, also over pictures. Color never carries meaning alone.
- [ ] Without JavaScript, and without any special graphics feature the page uses, the words and links still work.

## Every screen
- [ ] Chromium, Firefox and WebKit (`shoot.mjs --browser`).
- [ ] Just below and above every layout breakpoint, a short laptop screen, a very wide one and the smallest phone. Nothing scrolls sideways: compare `scrollWidth` with the width you set, never with `innerWidth`, which grows with the page in Chromium's phone emulation and hides the problem.
- [ ] A real phone. An emulator on a fast computer proves nothing about a slow phone.

## Speed and search
- [ ] A production build compared with the baseline: load time, layout shift, page weight, smoothness while scrolling. Not measured while another heavy job is running.
- [ ] Title, description, main heading, internal links and server-rendered text are kept, or changed on purpose.

## Tests and release
- [ ] The repo's full local checks pass on a clean checkout, with the data that CI has.
- [ ] Tests for the old version are updated or removed, and so is code that nothing uses any more.
- [ ] Release steps outside the PR (cache purge, firewall rule, data fix) are listed. Each needs its own go.
