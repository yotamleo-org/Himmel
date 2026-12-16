# Kling prompting guide

Applies to `kling3_0`, `kling3_0_turbo`, `kling_o3_image_reference`, `kling_o3_flf`,
`kling_video_edit`, `kling4_0`, `kling_4_0_flash`, `kling_4_5_preview`, and workflow
`kling3_0_motion_control`.

## Models, credits & levels (synced 2026-12-14, CLI 1.2.2)

| `job_type` | Default credits | Resolution / Tier | Mode / Effort knobs | Duration & Audio |
|---|---:|---|---|---|
| `kling_o3_image_reference` | 6.25 | `mode`: **`std`**\|`pro`\|`4k` | Omni image-reference control | `duration=5`, `sound=on\|off` |
| `kling_o3_flf` | 6.25 | `mode`: **`std`**\|`pro`\|`4k` | Omni first/last frame bridge | `duration=5`, `sound=on\|off` |
| `kling3_0_turbo` | 7.5 | **`720p`**, `1080p` | Fast Kling 3.0 tier | `duration=5` |
| `kling3_0` | 10 | `mode`: **`std`**\|`pro`\|`4k` | Elements + physics motion | `duration=5`, `sound=on\|off` |
| `kling_4_0_flash` | 15 | **`720p`** | `mode`: `text-to-video`\|`image-to-video`\|`reference-to-video`\|`video-edit` | `duration=10` |
| `kling_4_5_preview` | 25 | `480p`, **`1080p`** | `draft=false\|true`; `prompt_mode`: `director`\|`precision` | `duration=10` |
| `kling4_0` | 37.5 | `720p`, **`1080p`**, `4k` | `dynamic_range`: `sdr`\|`hdr`; `mode`: `text-to-video`\|`image-to-video`\|`reference-to-video`\|`video-edit` | `duration=10` |

Use `kling_4_0_flash` (15 cr) or `kling_4_5_preview` with `draft=true` to test framing before paying 37.5 cr on `kling4_0`.

## Choosing between Kling 3.0 and Kling 4.0+

- **Kling 3.0 (`kling3_0`, `kling3_0_turbo`, `kling_o3_*`):** best for clips up to **15 seconds**,
  up to 5 shots, physics-aware cloth/hair/water motion, native audio, and **Elements** to hold
  character identity steady across cuts.
- **Kling 4.0 / 4.5 (`kling4_0`, `kling_4_0_flash`, `kling_4_5_preview`):** best for longer
  sequences up to **30 seconds**, precise micro-control with up to **10 keyframes**, expanded
  reference sets (up to 15 references), multi-shot storytelling, native stereo audio, and
  post-generation clip edits.

## Prompt structure

Layer prompts with concrete filmmaking language rather than generic adjectives:

1. **Subject:** exact appearance, wardrobe, posture, and expression.
2. **Environment & lighting:** spatial layout, background depth, light source, atmosphere.
3. **Timed action blocks (for multi-shot or beat-driven clips):** use explicit second ranges:
   ```text
   0.0s to 3.6s — Medium three-quarter shot: barista pours steamed milk into a ceramic cup, soft window key light, subtle steam rising.
   3.6s to 7.0s — Slow push-in to macro close-up on latte art forming; shallow depth of field, warm ambient cafe murmur.
   ```
4. **Camera & optics:** specify shot size, angle, lens feel (`35mm`, `85mm`, `anamorphic`, `shallow
   depth of field`), and one clear track (`slow dolly-in`, `tracking left`, `static tripod hold`).

## Editing & reference rules

- For `kling_o3_flf` (first/last frame) and image-to-video, focus the prompt on the **motion bridge**
  connecting the frames rather than repeating static background details.
- For sequential panels (manga/webtoon/storyboard to video) in Kling 4.0, pair keyframe inputs with
  short quoted dialogue lines tied to each time window.

Sources: Higgsfield AI — *Kling 4.0 and 3.0 Prompt Guide: 10 Prompts and Settings That Work*
(`https://higgsfield.ai/blog`).
