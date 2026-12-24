---
name: gpt-prompting
description: How to prompt and work as a GPT model in a Codex design or creative thread. Separate developer rules from the user's request, plan before editing, report the result first with its proof, and check UI quality (layout, hierarchy, spacing, contrast, responsive states) with a screenshot before saying done. Use before writing a long prompt or a brief for a sub-task, and before reporting a UI change as finished.
---

# GPT and Codex prompting

Applies to every `codex_design` and `codex_creative` thread. It replaces the Gemini guide
the Antigravity profiles carry.

## Developer rules and the user's request

- Keep two layers apart. Standing rules (role, tools, output format, limits) are developer
  instructions: write them once, first, as a short list. The task is the user message:
  the goal, the inputs, what done looks like.
- Do not repeat the standing rules inside each task, and do not hide a task requirement in
  the rules. When the two conflict, the standing rule wins; name the rule in one line and
  continue within it.
- When you brief a sub-task, give it both parts: the rules it must follow, then the task with
  its acceptance check. A fresh helper inherits nothing from this conversation.
- Put long source material (a file, a log, a spec) before the question, and end with the ask.
  Point at a file path instead of pasting what the helper can read.

## Plan before you edit

- For work with more than three steps or more than one file, write a short plan first: the
  outcome, the files you will change, and the check that proves it. Choose the
  implementation yourself within the brief's scope.
- When the work is already authorized and the plan is clear, go straight from the plan to
  execution and verification; do not wait for a second approval. A planning-only request
  ends at the plan, and required approvals and scope limits still apply.
- Make reasonable, reversible assumptions, say what they are, and keep going. Pause only at
  a required approval, a material ambiguity or the brief's stated stop (`Done when: ...`).
  When you brief a long sub-task, write that stop condition into it.
- For a small edit, skip the plan and do it.
- Read the existing code and styles first. Match the project's tokens, components and
  naming rather than inventing new ones.
- A failed check is a finding. Say what failed, fix the cause, run the check again. Do not
  reword the claim.

## Output

- Follow the requested format. Otherwise lead with the result, then proof a reader can trace
  (file, command or run), then material gaps: what you did not verify or what blocks. No
  recap, generic praise or speculative follow-ups. Write the final answer so it stands on
  its own once the progress updates collapse, and do not trim the proof to make it shorter.
- Use a list or a small table only when the content is a list or a comparison. One idea
  per paragraph otherwise.
- Name files and commands exactly. Do not narrate each step you took.
- Say plainly what is untested or assumed.

## UI design quality checks

A UI change is not done until you have looked at it. Run the page, take a screenshot at
desktop and at a narrow phone width, and check each of these:

1. Layout: nothing overlaps, overflows or clips; alignment follows one grid; content
   has a sensible reading order.
2. Hierarchy: one clear primary element per view; headings, body and captions are
   distinct in size and weight; the main action is the most prominent control.
3. Spacing: a consistent scale (for example multiples of 4 or 8 px); related items sit
   closer than unrelated ones; no cramped or empty gaps.
4. Contrast and accessibility: body text at least 4.5:1 against its background, large
   text and icons at least 3:1; every control reachable and visible by keyboard with a
   focus ring; images have alt text; tap targets at least 44 px.
5. Responsive states: test the narrow width, the wide width, long text, an empty state, a
   loading state, an error state and the hover, focus and disabled states of each control.
6. Motion: respect `prefers-reduced-motion`; nothing essential depends on an animation.
7. Fidelity: the result matches the reference or brief; fonts, colors and radii come from
   the project's tokens, not one-off values.

Report the screenshot paths and which of the seven checks you ran. If you could not
render the page, say so instead of claiming it looks right.

## Skills and tools

- A thread lists the skills its profile carries and the ones in the base Codex home; do not
  rely on one that is not listed.
- The profile carries `higgsfield-generate`, `higgsfield-faceless-video` and `higgsfield-prompting`;
  read `higgsfield-prompting` for general and per-model prompt guides before generating. The Higgsfield
  command line and the Higgsfield app tools both work from Codex. Use the skill that fits the brief.
- Linux Chromium cannot decode HEVC. For a clip a web page plays straight from its URL,
  generate H.264, or transcode first:
  `ffmpeg -i raw.mp4 -c:v libx264 -pix_fmt yuv420p -an -movflags +faststart out.mp4`.
