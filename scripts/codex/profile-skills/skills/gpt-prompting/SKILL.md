---
name: gpt-prompting
description: How to prompt and work as a GPT model in a Codex thread: state the goal and the done check first, give the output shape, keep a plan short, and pick a browser-safe video codec. Use before writing a long prompt, a brief for a sub-task, or a Higgsfield video for an HTML page.
---

# GPT and Codex prompting

Applies to every `codex_*` profile thread on a GPT model.

## Writing a prompt

- Lead with the outcome: what should exist when the work is done and how you will check it.
  Then the constraints, then the output shape. A short, specific brief beats a long persona.
- One structure per prompt: Markdown headers or XML-style tags, not both. Put each kind of
  input (code, logs, a reference page) in its own labelled block.
- Show the shape you want with one short example when the format matters.
- Say what to do, not only what to avoid ("two font families, body 13px or larger").
- Say how much you want back (a verdict in three lines, a full diff, a table). GPT follows a
  stated length and format closely, and fills a blank one with more than you need.

## Long context

- Point at files by path and read them when you need them; do not paste what a path can show.
- Quote the lines you rely on before you conclude from a large input, so the claim can be
  checked.
- Keep the instruction and its constraints in one place. A rule repeated in two blocks gets
  applied twice or in conflict.

## Planning and effort

- For a task with more than three steps, write the plan as a numbered list, do it, then check
  the result against the plan. For a small edit, just do it.
- Raise reasoning effort before switching to a bigger model. himmel runs Codex threads with an
  explicit per-thread effort.
- A failed check is a finding, not something to rephrase: say what failed, then fix it.
- When a tool or file is missing, say so and stop; do not invent its output.

## Skills and rules

- A profile carries the skills its role needs. A thread has a token budget for the skill list,
  so do not ask for a skill that is not listed.
- Read `AGENTS.md` for repository policy.
- Free Higgsfield generations run through the Higgsfield app tools in this thread (sign-in is
  the ChatGPT account). The `higgsfield` command line cannot spend free generations. Check the
  balance tool first and generate only inside the budget you were given.

## Video for a web page (Higgsfield)

Linux Chromium cannot decode HEVC. A Higgsfield `seedance_2_5` clip is HEVC, so a `<video>` tag
that points at it shows only its poster image.

- For a clip that plays straight from its URL, generate with `grok_video_v15` (H.264).
- For a `seedance_2_5` clip, transcode it first:
  `ffmpeg -i raw.mp4 -c:v libx264 -pix_fmt yuv420p -an -movflags +faststart out.mp4`
  (the `ffmpeg-skill` skill covers local cutting, looping and frame extraction).
- In a slide deck, set `muted = true` and call `play()` on `canplay`, so a remote clip does not
  stall on first view.
