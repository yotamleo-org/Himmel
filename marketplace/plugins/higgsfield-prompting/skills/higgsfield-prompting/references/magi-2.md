# MAGI-2 prompting guide

Applies to `magi_2` (native audio-video generation, 4–30 seconds at up to 1080p, supporting
References — up to 10 images, 5 videos, 5 audio files — or start/end Frames).

## Model, credits & levels (synced 2026-12-14, CLI 1.2.2)

| `job_type` | Default credits | Resolution | Mode / Effort knobs | Duration & Audio |
|---|---:|---|---|---|
| `magi_2` | 12.5 | **`1080p`** | `enhance_prompt=false\|true` (keep `false` when passing an already-structured 6-part prompt) | `duration=5`, `generate_audio=true\|false` |

## Strict six-part order

Write MAGI-2 prompts like director's notes in this exact order so fixed details lock in before
motion and audio are generated:

1. **Subject** — who or what is on screen (age, clothing, key features).
2. **Scene** — environment, props, background, atmosphere.
3. **Action** — clear, visible movement in present tense.
4. **Light** — light source, direction, contrast, color tone.
5. **Camera** — framing and **one** camera move (do not stack competing camera moves).
6. **Sound (always last)** — ambient audio, specific SFX, and dialogue.

Putting fixed details (subject, scene, light) ahead of camera motion and sound keeps faces,
clothing, and backgrounds steady across the clip.

## Audio & dialogue rules

- **Always include a sound line** if audio is enabled; otherwise the model invents its own track.
- **Quote spoken dialogue word-for-word** and name who speaks and how (`She whispers calmly: "We leave at dawn."`).
- **Write `"no music"` explicitly** (or disable audio) whenever you want pure dialogue/foley without
  an AI-generated background score.

## Clips longer than 15 seconds

Break clips over 15 seconds into a **timed shot list** with explicit second ranges per shot so
pacing and cuts stay intentional:

```text
0-6s: [Subject, scene, action, light, camera, sound]
6-14s: [Cut / angle change, action, light, camera, dialogue/SFX]
14-22s: [Final beat, camera settle, closing sound]
```

Sources: Higgsfield AI — *MAGI-2 Prompt Guide* (`https://higgsfield.ai/blog`).
