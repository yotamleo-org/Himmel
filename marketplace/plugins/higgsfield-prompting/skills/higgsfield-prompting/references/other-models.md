# Veo, Grok, MiniMax, FLUX, Seedream, Ideogram and Recraft prompting notes

Quick per-model patterns for the other major engines in `higgsfield model list`. Always verify live
flags with `higgsfield model get <job_type>`.

## Models, credits & levels (synced 2026-12-14, CLI 1.2.2)

### Video

| `job_type` | Default credits | Resolution / Quality | Mode / Effort knobs | Duration & Audio |
|---|---:|---|---|---|
| `grok_video_v15_lite` | 5 | `480p`, **`720p`**, `1080p` | Fast H.264 web-safe video | `duration=5` |
| `minimax_hailuo` | 6 | `512`, **`768`**, `1080` | `variant`: `minimax`\|`minimax-fast`\|**`minimax-2.3`**\|`minimax-2.3-fast` | `duration`: **`6`**\|`10` |
| `grok_video` | 7.5 | default | Base Grok Video | `duration=5` |
| `minimax_h3` | 10 | **`2K`** | Fast physics video | `duration=5` |
| `veo3_1_lite` | 12 | default | Lighter Veo 3.1 | `duration`: `4`\|`6`\|**`8`**, `generate_audio=false` |
| `minimax_h3_max` | 12.5 | `480p`, **`768p`** | Max-quality MiniMax H3 | `duration=5` |
| `grok_video_v15` | 22.5 | `480p`, **`720p`**, `1080p` | Full H.264 web-safe video + spatial audio | `duration=5` |
| `flux_3_video` | 30 | **`720p`**, `1080p`, `2k`, `4k` | Seamless edits, text, lip-sync | `duration=5`, `generate_audio=true` |
| `veo3_1` | 32 | `quality`: **`basic`**\|`high`\|`ultra` | `variant`: **`veo-3-1-fast`**\|`veo-3-1-preview` | `duration`: `4`\|`6`\|**`8`** |

### Image

| `job_type` | Default credits | Resolution | Quality / Mode / Format knobs |
|---|---:|---|---|
| `gpt_image_2_5` | 0.25 | **`1k`**, `2k`, `4k` | `quality`: **`low`**\|`medium`\|`high`\|`xhigh`\|`max`; `variant`: **`flare`**\|`sunburst`; `background`: `auto`\|`opaque`\|`transparent` |
| `seedream_5_0_flash` | 0.5 | `1k`, `1.5k`, **`2k`** | Fast Seedream 5.0 |
| `gpt_image_2_6` | 0.75 | **`1k`**, `2k`, `4k` | `quality`: `auto`\|**`low`**\|`medium`\|`high`\|`xhigh`\|`max`; `output_format`: **`png`**\|`jpeg`\|`webp`\|`gif`\|`svg`; `background`: `transparent` |
| `flux_2` | 1 | **`1k`**, `2k` | `variant`: **`pro`**\|`flex`\|`max` |
| `flux_3_1_image` | 1 | **`1k`**, `2k`, `4k` | `mode`: `fast`\|**`quality`**; `output_format`: **`jpeg`**\|`png` |
| `seedream_v4_5` | 1 | default | `quality`: **`basic`**\|`high` |
| `seedream_v5_lite` | 1 | default | `quality`: **`basic`**\|`high` |
| `recraft_v4_1` | 1.25 | **`1k`**, `2k` | `model_type`: **`standard`**\|`vector`\|`utility`\|`utility_vector` |
| `flux_kontext` | 1.5 | default | Instruction-driven image editing |
| `seedream_5_5` | 1.5 | `1k`, `1.5k`, **`2k`**, `4k` | `background`: **`auto`**\|`transparent`\|`opaque` |
| `flux_3_image` | 2 | `768sq`, **`1k`**, `1.5k`, `2k`, `4k` | Standard FLUX 3 |
| `grok_image_2_0` | 2 | **`1k`**, `2k` | `quality`: `low`\|**`medium`** |
| `ideogram_4_6` | 2 | **`2k`**, `4k` | `quality`: `low`\|**`medium`**\|`high`; `magic_prompt`: **`auto`**\|`on`\|`off`; `background`: `transparent` |
| `seedream_v5_pro` | 2.5 | `1k`, `1.5k`, **`2k`** | High-fidelity Seedream 5.0 |
| `ideogram_4_5` | 6.25 | `1k`, **`2k`** | `quality`: `very_low`\|`low`\|`medium`\|**`high`**; `magic_prompt`: **`auto`**\|`on`\|`off` |
| `gpt_image_2` | 7 | `1k`, **`2k`**, `4k` | `quality`: `low`\|`medium`\|**`high`** (prefer `gpt_image_2_6` at 0.75 cr) |
| `ideogram_vector` | varies | default | `mode`: `simple`\|`default`; `operation`: `generate`\|`vectorize`; `quality`: `low`\|`medium`\|`high` |
| `recraft_v4_styles` | varies | **`1k`**, `2k` | `style_match`: **`precise`**\|`flexible` |

## Video engines

- **Google Veo (`veo3_1`, `veo3_1_lite`):** excels at atmospheric, large-scale scenes, global
  illumination, and single-pass native audio-video. Emphasize environment, weather, volumetric
  light, depth of field, and ambient soundscape.
- **Grok Video (`grok_video`, `grok_video_v15`, `grok_video_v15_lite`):** fast single-pass video
  plus spatial audio with strong zero-shot identity preservation from a single reference photo.
  Outputs **H.264**, so `grok_video_v15` plays straight from its URL in Linux Chromium without
  transcoding. Write natural-language scene + movement + matching soundscape + dynamic camera
  direction (dolly zoom, pan).
- **MiniMax Hailuo / H3 (`minimax_hailuo`, `minimax_h3`, `minimax_h3_max`):** fast generation
  with strong natural physics (liquids, cloth, momentum) and stylized character motion. Lead with
  crisp action beats and physical cause-and-effect.
- **FLUX 3 Video (`flux_3_video`, `flux_3_video_edit`):** strong seam continuity for continuation
  and edits, crisp on-screen text, and multilingual lip-sync. Specify exact on-screen text in
  quotes and keep continuation prompts aligned with the incoming shot's lighting and motion.

## Image engines

- **Seedream 5 (`seedream_v4_5`, `seedream_5_0_flash`, `seedream_v5_lite`, `seedream_v5_pro`,
  `seedream_5_5`):** unified generation and multi-round editing with strong physical/spatial
  reasoning. Write intention-aware natural sentences rather than tag soup; quote exact text to
  render and specify its placement; state untouched regions explicitly during iterative edits.
- **FLUX (`flux_2`, `flux_3_image`, `flux_3_1_image`, `flux_kontext`, `flux_2_pro_outpaint`):**
  follows natural-language photography descriptions accurately; for `flux_kontext` edits, describe
  the exact delta while naming what stays fixed.
- **GPT Image (`gpt_image_2`, `gpt_image_2_5`, `gpt_image_2_6`, `gpt_image_2_6_flare`):**
  follows structured instructions, UI mockups, and exact quoted labels reliably; state layout
  regions and color tokens explicitly.
- **Ideogram (`ideogram_4_5`, `ideogram_4_6`, `ideogram_4_6_precise_edit`, `ideogram_vector`) and
  Recraft (`recraft_v4_styles`, `recraft_v4_1`):** best for logos, badges, posters, clean vectors,
  and graphic systems. Put exact display text in quotes, specify flat/vector/editorial style, and
  limit palette colors explicitly.

Sources: Higgsfield AI blog and model pages (`https://higgsfield.ai/blog`).
