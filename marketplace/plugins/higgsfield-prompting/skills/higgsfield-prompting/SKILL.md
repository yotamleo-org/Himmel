---
name: higgsfield-prompting
description: "Use when writing image or video prompts for Higgsfield CLI models (Seedance, Kling, MAGI-2, HappyWan/Wan, Cinema Studio/Soul, Nano Banana, Veo, Grok, FLUX, Seedream)."
---

# Higgsfield prompting guide

Use this guide alongside `higgsfield-generate` before running `higgsfield generate create` or
`higgsfield generate workflow`. Read the matching per-model reference file below instead of using
one generic prompt style across every engine.

Source: [Higgsfield Creator Hub — How do I write a good prompt?](https://higgsfield.ai/creator-hub/help-center/getting-started/how-do-i-write-a-good-prompt)

Catalog snapshot: **2026-12-14** (`@higgsfield/cli` `1.2.2`, 54 tracked image/video models in
`scripts/models/higgsfield-models.json`). Check for newly shipped or retired models with
`bash scripts/models/check-higgsfield-models.sh --live`.

## Core prompting rules

- **Be specific, never vague.** Short generic prompts ("make it cinematic", "a cool car") leave the
  model guessing and cause drift. Name concrete subjects, clothing, textures, light sources, and
  camera framing.
- **Put fixed details first, motion last.** Layer single-shot prompts in order:
  1. **Subject:** who or what is in frame (age, appearance, clothing, expression, material).
  2. **Setting / environment:** exact location, background elements, weather, spatial layout.
  3. **Action / movement:** what happens in the shot (concrete verbs, not abstract moods).
  4. **Lighting & mood:** light source, direction, time of day, color temperature.
  5. **Camera & composition:** shot size, angle, lens, and one deliberate camera move.
  6. **Style / medium:** photography, 35mm film, 3D render, vector, anime.
  7. **Sound / audio (last, for audio-capable video models):** dialogue, SFX, or `"no music"`.
- **Keep single-shot prompts concise (~200 tokens or less).** Overloaded prompts split model
  attention and distort faces, hands, or geometry.
- **One task per prompt.** Keep camera motion in video prompts, character identity in `soul-id` or
  reference images, and lens/framing composition in image prompts.
- **Image-to-video (start/end frames or references):** describe **what changes and moves**, not the
  entire static input image. Re-describing the anchor frame fights the reference pixels.
- **Use built-in controls instead of fighting with prose:** inspect presets
  (`higgsfield preset list ...`), train a `soul-id` for recurring characters, or pass
  `--image` / start-end frame flags rather than re-describing faces every shot.

## Choose a model and read its guide

Inspect live parameters with `higgsfield model get <job_type>` and verify exact spend with
`higgsfield generate cost <job_type> ...` before generating. Default credits below are live CLI
defaults at 2026-12-14 (`draft`, `resolution`, `duration`, `quality`, and `thinking_level` change
spend—each reference lists every model's exact levels and credit cost).

| Need | Primary `job_type` ids (default credits) | Read first |
|---|---|---|
| Multi-shot story video, escalation arcs, multimodal refs | `seedance_2_0_mini` (5), `seedance_2_0` (22.5), `seedance_2_5` (35) | [Seedance](references/seedance.md) |
| Physics-heavy motion, Elements (3.0) or 30s + keyframes (4.0+) | `kling_o3_flf` (6.25), `kling3_0` (10), `kling_4_0_flash` (15), `kling_4_5_preview` (25), `kling4_0` (37.5) | [Kling](references/kling.md) |
| Native audio-video with quoted dialogue & director notes | `magi_2` (12.5) | [MAGI-2](references/magi-2.md) |
| Long multi-shot clips (up to 45s), bracketed SFX/dialogue, frames | `wan3_0` (7.5), `happy_wan` (10), `wan3_0_prime` (13.75), `happy_wan_prime` (15) | [HappyWan & Wan](references/happywan-wan.md) |
| Cinematographer shot briefs, lenses/halation, consistent characters | `text2image_soul_v2` (0.12), `soul_cinematic` (0.12), `soul_location` (0.12), `soul_cast` | [Cinema Studio & Soul](references/cinema-studio-soul.md) |
| Reasoning-heavy stills, UI/infographics, crisp typography, edits | `nano_banana_3` (0.5), `nano_banana_2_lite` (1), `nano_banana_2_1` (1.5), `nano_banana_pro` (2) | [Nano Banana](references/nano-banana.md) |
| Atmospheric/H.264 web video, fast physics, FLUX/Seedream/GPT/Ideogram | `grok_video_v15_lite` (5), `grok_video_v15` (22.5), `veo3_1_lite` (12), `veo3_1` (32), `flux_3_1_image` (1), `seedream_5_0_flash` (0.5), `seedream_5_5` (1.5), `gpt_image_2_5` (0.25), `gpt_image_2_6` (0.75), `ideogram_4_6` (2), `recraft_v4_1` (1.25) | [Veo, Grok, FLUX & Seedream](references/other-models.md) |

## CLI execution & web video rules

- **Parallel variants via CLI:** submit independent prompts with `higgsfield generate create ...`
  (without `--wait`), capture each `job_id`, then poll with `higgsfield generate wait <job_id>`.
- **Browser-safe video codec:** Linux Chromium cannot decode HEVC. `seedance_2_5` outputs HEVC, so
  a `<video>` element pointing at its raw URL shows only the poster frame.
  - For a clip played straight from its URL, generate with `grok_video_v15` (H.264).
  - For a `seedance_2_5` clip, transcode first:
    `ffmpeg -i raw.mp4 -c:v libx264 -pix_fmt yuv420p -an -movflags +faststart out.mp4`
    (drop `-an` and add `-c:a aac` if keeping audio).
