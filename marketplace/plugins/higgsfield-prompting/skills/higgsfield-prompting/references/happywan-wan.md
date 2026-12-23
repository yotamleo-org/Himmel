# HappyWan and Wan prompting guide

Applies to `happy_wan`, `happy_wan_prime`, `wan2_6`, `wan2_7`, `wan3_0`, and `wan3_0_prime`.

## Models, credits & levels (synced 2026-12-14, CLI 1.2.2)

| `job_type` | Default credits | Resolution | Mode / Effort knobs | Duration & Audio |
|---|---:|---|---|---|
| `wan2_6` | 7.5 | `quality`: **`720p`**\|`1080p` | Legacy Wan 2.6 | `duration`: **`5`**\|`10`\|`15` |
| `wan2_7` | 7.5 | **`720p`**, `1080p` | First/last frame & multi-ref | `duration=5` |
| `wan3_0` | 7.5 | `480p`, **`720p`**, `1080p` | Standard Wan 3.0 | `duration=5`, `generate_audio=true` |
| `happy_wan` | 10 | `480p`, **`720p`**, `1080p` | `mode`: `generate`\|`video_edit`\|`video_extend` | `duration=5`, `generate_audio=true` |
| `wan3_0_prime` | 13.75 | `480p`, **`720p`**, `1080p` | Higher-fidelity Wan 3.0 | `duration=5`, `generate_audio=true` |
| `happy_wan_prime` | 15 | `480p`, **`720p`**, `1080p` | Higher-fidelity HappyWan (`generate`\|`video_edit`\|`video_extend`) | `duration=5`, `generate_audio=true` |

## HappyWan (`happy_wan`, `happy_wan_prime`)

Supports 2–45 second clips (up to 1080p) across four modes: **References**, **Frames**, **Edit**,
and **Extend**.

### Prompt order

Write in this sequence:

`Subject → Setting → Action → Camera → Sound → Lighting → Style`

### Multi-shot timing & inline notation

- For clips with cuts, assign explicit time ranges to every shot so they sum to the chosen duration
  (up to 45s).
- Use HappyWan's structured inline cues when audio or text matters:
  - **Sound effects** in curly braces: `{rain pattering on glass}`, `{ceramic cup clinks}`
  - **Non-verbal vocal cues** in angle brackets: `<soft sigh>`, `<quiet laugh>`
  - **Dialogue** with speaker and tone markers beside the spoken line
  - **On-screen text** in quotation marks with explicit placement (`"OPEN 24H" in glowing red neon above the doorway`)

## Wan 2.6 / 2.7 / 3.0 (`wan2_6`, `wan2_7`, `wan3_0`, `wan3_0_prime`)

Supports 2–15 second HD clips (up to 1080p) with first/last frame control, multi-reference inputs,
instruction-based editing, 9-grid inputs, and native synchronized audio.

- Best for controlled product reveals, clean scene transitions, and deliberate camera trajectories.
- When passing start and end frames, keep the prompt focused on the **transition motion and camera
  path** between frame A and frame B rather than restating static object details.
- For instruction-based edits, state explicitly what changes and what stays locked.

Sources: Higgsfield AI — *HappyWan Prompt Guide* and Wan 2.7 / 3.0 guides (`https://higgsfield.ai/blog`).
