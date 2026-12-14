# Nano Banana prompting guide

Applies to `nano_banana`, `nano_banana_flash` (Nano Banana 2), `nano_banana_2_lite`,
`nano_banana_2_1`, `nano_banana_3`, and `nano_banana_pro` (plus specialist variants
`nano_banana_2_ai_stylist`, `nano_banana_2_relight`, `nano_banana_2_skin_enhancer`,
`nano_banana_2_shots`).

## Leverage reasoning and spatial logic

Nano Banana Pro / 2 / 3 use a reasoning core that understands **semantic grids, exact counts,
layout anchors, and typography**. Write clear directives instead of keyword lists:

1. **Subject** — concrete object/person, materials, exact count.
2. **Composition & layout** — framing (`wide-angle`, `macro`, `isometric`, `centered`, `rule of
   thirds`) and spatial anchors (`logo in bottom-right footer`, `quiet top-left negative space`).
3. **Action / pose** — exact interaction or placement.
4. **Setting** — environment, surface texture, background simplicity.
5. **Lighting & style** — commercial studio, soft window light, editorial 35mm, vector illustration.
6. **Constraints** — explicit preservation or exclusion rules (`no watermark, no extra objects, no
   garbled text`).

## Typography & infographics

- Put every word to render verbatim inside **quotes** and specify where it sits:
  `Floating frosted glass card displaying "99.9% Uptime" in clean geometric sans-serif.`
- For transparent or cutout assets (Nano Banana 3), specify explicit transparent background / PNG
  intent alongside clean edges.

## Image-to-image & multi-reference edits

State **what stays 100% locked** before stating what changes:

```text
Keep the person and product from the uploaded image 100% unchanged (face, proportions, clothing, label text).
Change: replace the background with a sunlit concrete loft and match rim lighting and contact shadows.
Constraints: no watermark, no extra people, no altered typography.
```

## Fast iteration loop

Draft layout and prompt structure at lower resolution (1K) first; once composition and text read
cleanly, re-run at 2K or 4K for the final asset.

Sources: Higgsfield AI — *Nano Banana Pro Prompt Guide & Templates* and Nano Banana 3 guides
(`https://higgsfield.ai/blog`).
