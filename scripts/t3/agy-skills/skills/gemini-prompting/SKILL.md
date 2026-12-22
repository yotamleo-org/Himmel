---
name: gemini-prompting
description: "Use when writing Gemini prompts, briefing Carbon, Neon or Helium, handling multimodal files, or choosing between Antigravity image generation and Higgsfield."
---

# Gemini and Antigravity prompting

Applies to every `antigravity_*` thread on Gemini 4 Carbon, Gemini 4 Neon or Gemini Helium.

## Writing a prompt

- Be direct. One clear instruction beats a long persona and a list of tricks; extra
  scaffolding makes Gemini over-analyse. State the goal, the constraints, the output shape.
- One structure per prompt: either Markdown headers or XML-style tags, not both.
- Show the shape you want with one or two short examples when the format matters.
- Gemini answers briefly by default. Ask for more detail only when you need it, and say how much.
- Name what to avoid as a positive instruction ("two font families, body 13px or larger")
  rather than a list of bans.
- Do not ask for step-by-step reasoning: Gemini 4 already thinks. On a hard problem, "think
  very hard" still helps. Tell it to say when information is missing rather than guess.

## Long context

- Put the documents, logs or code first and the question last. Start the last paragraph
  with an anchor such as "Based on the material above, ...".
- Quote the lines you rely on before drawing a conclusion from a large input.
- Do not paste what a file path can point to; read the file when you need it.

## Planning and effort

- For a task with more than three steps, write the plan as a numbered list first, then do it,
  then check the result against the plan. For a small edit, just do it.
- Match thinking effort to the task: raise effort before switching to a bigger model.
  Use low, medium or high on Carbon. Neon and Helium also support xhigh.
- A failed check is a finding, not something to rephrase: say what failed, then fix it.
- For agent work, keep going until the task is done and cap the retries of any one step.

For per-model prompting styles (Carbon, Neon, Helium), effort defaults, multimodal files,
sampling parameters, repeated prompt prefixes, and worked briefs, read
[Gemini 4 prompt design](references/gemini-4.md).

## Images (Antigravity `image-generator`)

For stills, icons, UI assets, transparent PNGs, and conversational single-element edits, use
Antigravity's native `image-generator` subagent before spending Higgsfield credits. Read
[Antigravity image generation](references/antigravity-image-generator.md) for the prompt order,
edit-locking pattern, the workspace guard note, and routing vs. Higgsfield.

## Skills and rules

- Skills are small and single-purpose. A thread lists only a limited number of skills, so a
  profile carries the ones its role needs; do not ask for a skill that is not listed.
- The always-on himmel rule is `GEMINI.md`. Read `AGENTS.md` for shared repository policy if absent from startup context.

## Video for a web page (Higgsfield)

For model-specific Higgsfield prompt syntax (Seedance, Kling, MAGI-2, HappyWan/Wan, Cinema Studio/Soul,
Nano Banana, Veo, Grok, FLUX, Seedream), read the `higgsfield-prompting` skill before generating.

Linux Chromium cannot decode HEVC. A Higgsfield `seedance_2_5` clip is HEVC, so a `<video>` tag
that points at it shows only its poster image.

- For a clip that plays straight from its URL, generate with `grok_video_v15` (H.264).
- For a `seedance_2_5` clip, transcode it first:
  `ffmpeg -i raw.mp4 -c:v libx264 -pix_fmt yuv420p -an -movflags +faststart out.mp4`
  (a silent-video recipe: `-an` drops the audio track).
- In a slide deck, set `muted = true` and call `play()` on `canplay`, so a remote clip does not
  stall on first view.
