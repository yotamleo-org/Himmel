# Cinema Studio and Soul prompting guide

Applies to image models `text2image_soul_v2`, `soul_cinematic`, `soul_cast`, `soul_location`,
`higgsfield soul-id` references, and workflows `cinematic_studio_video_4_0`,
`cinematic_studio_3_0`, `cinematic_studio_2_5`, `cinematic_studio_image`,
`cinematic_studio_soul_cast`, `cinematic_studio_soul_location`, and `soul_cinema_studio`.

## Models, credits & levels (synced 2026-12-14, CLI 1.2.2)

| `job_type` | Default credits | Quality / Levels | Notes |
|---|---:|---|---|
| `text2image_soul_v2` | 0.12 | `quality`: `1.5k`\|**`2k`** | Ultra-cheap photorealistic Soul 2.0 stills |
| `soul_cinematic` | 0.12 | `quality`: `1.5k`\|**`2k`** | Cinematographer optics / halation stills |
| `soul_location` | 0.12 | default | Locked location stills for multi-shot consistency |
| `soul_cast` | varies | requires character inputs | Turnaround sheets (check `higgsfield generate cost soul_cast ...`) |

## Drop buzzwords; write a cinematographer's 5-line shot brief

Avoid empty tokens like `"8K, masterpiece, hyper-cinematic, trending"`. Treat Soul and Cinema
Studio prompts as a five-part camera brief:

1. **Subject & blocking** — exact posture, placement in frame, gaze, wardrobe, physical action.
2. **Light (name light before mood)** — direction, hardness, source, time of day (`low sodium-vapor
   streetlight from camera left, wet asphalt bounce`).
3. **Lens & frame** — camera body, lens character, focal length, aperture, aspect ratio:
   - Camera bodies: modern digital, 35mm film, 8mm film, DV camcorder
   - Optics: clean sharp, anamorphic, vintage anamorphic, warm vintage, halation vintage
   - Aperture: `f/1.4` (shallow isolation) to `f/11` (deep focus); aspect e.g. `2.39:1`
4. **Palette** — concrete color relationships (or lock via **Soul HEX** / color transfer).
5. **Stock & texture** — fine 35mm grain, soft highlight roll-off, natural skin texture, minimal
   digital sharpening.

## Consistency workflows (prevent face and location drift)

- **Soul ID (`higgsfield soul-id create`):** train a persistent identity from multiple reference
  photos (`--soul-2` or `--soul-cinematic`). Once attached, keep your text prompt focused on
  action, lighting, and setting instead of re-describing facial geometry.
- **Soul Cast & Soul Location (`soul_cast`, `soul_location`):** generate turnaround sheets (front,
  side, back) and locked location stills first, then reuse them as references across multi-shot
  video cuts.
- **Motion presets:** use `higgsfield preset list soul-v2` or Cinema Studio's structured camera
  mechanics (dolly in, robot arm, POV, helicopter) instead of complex prose motion descriptions.

Sources: Higgsfield AI — *Cinema Studio Prompt Guide* and Soul 2.0 / Soul Cinema documentation
(`https://higgsfield.ai/blog`).
