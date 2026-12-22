# Antigravity image generation (`image-generator`)

Antigravity ships a native `image-generator` subagent (powered by Google's Nano Banana series)
that generates or edits images from a brief and returns saved workspace file paths.

## How to invoke

Call `invoke_subagent` with `TypeName: "image-generator"`, a short `Role`, and a concrete brief in
`Prompt` including the target output path if needed.

- **Guardrail note:** in a himmel workspace with the `antigravity_orchestration` workflow guard
  on, the hook adapter lets `invoke_subagent` start `image-generator` or `research` in any
  `Workspace` mode; any other type needs `Workspace: branch`. A leaf session (for example
  Helium at `low`) still follows the shared rule that leaf helpers never delegate.

## Priority-ordered prompt structure

Order details from most important to least important—earlier clauses carry the highest weight.
Write natural-language creative briefs rather than keyword tag soup:

`Subject → Action / relationship → Setting → Style / medium → Composition & camera → Lighting & color → Constraints`

- **Subject:** who or what is in frame (exact count, materials, proportions, shapes).
- **Action / relationship:** pose, interaction, or spatial relationship between elements.
- **Setting:** environment, surface, background simplicity, time of day.
- **Style / medium:** commercial studio photography, flat editorial illustration, 3D render, UI icon.
- **Composition & camera:** framing (close-up, isometric, centered), angle, lens, depth of field.
- **Lighting & color:** light direction, soft/hard shadow quality, exact brand hex codes (`#1626C7`).
- **Constraints:** explicit exclusions (`no watermark, no extra objects, clean margins`) and any
  exact quoted text to render verbatim.

## Edit, don't re-roll

When a generated image is mostly right, send a focused follow-up edit instead of regenerating from
scratch:

- Change **one element at a time**.
- Explicitly **lock** everything that must stay unchanged (camera angle, pose, lighting, typography):
  > "Keep the exact camera angle, lighting, bottle shape, and label typography unchanged. Change only the backdrop to brushed warm slate and add a subtle contact shadow underneath."

## Practical Antigravity workflows

- **Transparent PNGs:** request a clean subject on a true transparent PNG background for icons,
  badges, and UI cutouts; inspect the saved file before shipping.
- **Brand & UI consistency:** reference an existing workspace screenshot or design spec and state
  exact hex codes, font feel, and quiet margin zones.
- **SVG or multi-layer assets:** where you need vector or animated layers, treat generation as a
  workflow—generate clean separated transparent layers (or a high-contrast reference) and validate
  the saved output files rather than assuming direct editable SVG/layered-file export.

## When to use `image-generator` vs. Higgsfield

- **Use Antigravity `image-generator`** when available for fast stills, app icons, UI illustrations,
  transparent PNGs, and conversational single-element edits without spending external credits.
- **Use Higgsfield CLI (`higgsfield-generate` + `higgsfield-prompting`)** for video generation,
  3D models, Soul ID character consistency across scenes, Cinema Studio workflows, or when you
  explicitly need another engine (Seedance, Kling, MAGI-2, HappyWan/Wan, FLUX, Seedream, Ideogram,
  Recraft).

Sources: [Google Antigravity — Nano Banana 3](https://antigravity.google/blog/nano-banana-3/).
