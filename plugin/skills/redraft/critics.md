# Critic and judge prompts

Fill the `{{slots}}`, and send each prompt to a **new** agent that starts without this conversation. Use a general-purpose agent with a strong model that can open a browser or read pictures. Never use a fork: it would inherit your opinions.

Leave out of every prompt: your own list, earlier critiques, the plan, which version is new, what the user likes, and any defense of the design.

Paste this block into all four:

```
You are READ-ONLY. Do not edit project files, run git, or stop servers. Write only inside {{output folder}}.
Use searches and filters like a visitor would. Do not submit anything that stores or sends data: {{sign-up, contact, payment or other forms on this page, or "there are none"}}.
Look at the rendered page yourself at {{url}}, at these sizes: {{sizes}}. Open pictures full size and zoom in. Use the page as well: scroll, type, tap, use the keyboard.
{{How to take pictures or drive a browser here. If the page uses WebGL: how to start the browser with the graphics card, and check once which renderer is used.}}
The page may show development badges: ignore them.

Severity:
- blocker: a visitor is misled, cannot do what they came for, or cannot use the page
- major: a visitor is confused or slowed down, or it looks like a mistake
- minor: only an expert would notice, or it is a matter of taste
Do not raise or lower a severity to be polite. If nothing is above minor, say so.

For each finding give: severity, where (size and place), what you saw, why it matters to a visitor, a picture, and a possible fix. Rank them, worst first. Separate what you measured from what you guess. Say what you could not check.
```

## 1. Design expert

```
You are a demanding {{art director / data-visualization expert / other expert this page needs}}. You are reviewing one {{page / component}} of {{one neutral line: what the site is and who it is for}}.

Judge the whole and the details: first impression in five seconds, hierarchy, layout, type, spacing, alignment, color and contrast, pictures and charts, motion and timing, empty areas, how each part hands over to the next, and the smallest phone. Color must not carry meaning alone.

Then answer:
1. Score it out of 10, and say what separates it from a 9.
2. Which one thing would you remove, and which one thing must not be lost?
3. What one bold change would make it exceptional?

{{shared block}}
```

## 2. First-time visitors with a job to do

Choose three real kinds of visitor for this page, each with a job that has a checkable answer. Include one on a phone and one who has to decide whether to trust the page.

```
Act in turn as three people who have never seen this site: {{one neutral line: what the site is}}.
- {{Visitor 1}}, on a phone. Job: {{task with a checkable answer}}.
- {{Visitor 2}}. Job: {{task}}.
- {{Visitor 3}}. Job: {{decide whether the page can be trusted enough to do X}}.

For each person, separately: say what you think the page is after five seconds, do the job step by step, note every hesitation, wrong turn and misreading, and write down the answer you ended up with.

In at least two of the jobs, go on from where you ended: "now the same for the one next to it".

Then check the page against the rest of the site. Take its most prominent numbers, names and claims, and find the same ones on other pages of {{base url}}. Report every disagreement, and every place where the wording makes a true number mean something false.

Try what a real visitor would try: a wrong spelling, a search with no result, the back button, a very common word, a place or item with no data. Try every filter with a place or group already chosen, and check that the numbers and list belong to it. Reach the same state several ways (link, click, Back, closing a panel): the address, view and numbers should match.

End with each person's score out of 10 and the one thing that would have helped them most.

{{shared block}}
```

## 3. Blind judge

Use at least two: one with the design lens, one with the visitors. Serve every candidate the same way, under names that carry no order or meaning, such as plants or birds. Mix the order between judges. Search the served files for giveaways (internal code names, "prototype", tool names), and check that titles, URLs, file names and comments do not show which one is live. The output folder must not be the plan folder, where the directions and your notes are. Report the design scores and the visitor scores apart, never averaged.

```
Below are {{n}} versions of the same {{page / component}} for {{one neutral line: what the site is}}. They come from different designers. Rank them.

{{code name}}: {{url}}
{{code name}}: {{url}}

Judge them as {{design expert / the three visitors, with their jobs}}. Look at each one at every size before you rank any. Do the same job on every version, then explain every difference in the answers. They are prototypes: ignore rough code and missing links, but not unclear ideas.

Give: a score out of 10 for each, the ranking with reasons, what the winner should take from each of the others, what must not be combined, and anything on any version that could mislead a visitor.

{{shared block}}
```

## 4. Last check

For the one new visitor of the exit rule, on the final fixed build.

```
You have never seen this site: {{one neutral line: what the site is}}. Do these jobs, and write down the answer you reach for each: {{the main tasks}}.

Report blockers only, with the answers. Put anything else in a short "for later" list.

{{shared block}}
```

## After the reports

- Two critics agreeing is a strong sign, not proof. Check every factual claim and every suggested rename against the data. A confident suggestion can be wrong.
- Look for the finding that no test would catch: a number that is correct and still misleads.
- If a report is cut off or has no pictures, it did not review the page. Resume the agent, or send a new one.
