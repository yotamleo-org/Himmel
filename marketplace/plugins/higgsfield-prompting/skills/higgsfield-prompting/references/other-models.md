# Veo, Grok, MiniMax, FLUX, Seedream, Ideogram and Recraft prompting notes

Quick per-model patterns for the other major engines in `higgsfield model list`. Always verify live
flags with `higgsfield model get <job_type>`.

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
