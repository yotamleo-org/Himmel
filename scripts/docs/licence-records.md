# Licence records

Licence texts and attribution tables kept for compliance and read by `scripts/docs/generate-credits.mjs`. The audit record that held them moved out of the repo; the shipped notices are in `THIRD-PARTY-NOTICES.md` and `LICENSE`.

## Docs-site transitive: `sharp` prebuilt binaries (LGPL-3.0-or-later, accepted)

`site/package-lock.json` resolves `sharp` 0.35.5 (Apache-2.0) as an
**optional** dependency of `astro`, which pulls its prebuilt platform packages
`@img/sharp-libvips-*` 1.3.4 (LGPL-3.0-or-later, the libvips build) and
`@img/sharp-{wasm32,win32-*}` 0.35.5 (Apache-2.0 AND LGPL-3.0-or-later). The
site does not use `astro:assets` image processing; `sharp` is only astro's
default image service, so it is a dev-time install artifact. The two LGPL
families are `@img/sharp-libvips` and `@img/sharp`:

- Nothing from these packages is copied into `site/dist/` (the deployed
  Pages artifact is static HTML/CSS/JS), and himmel does not redistribute the
  binaries: each contributor or CI run downloads them from npm unmodified.
- The LGPL obligations (notice, relinking) attach to whoever distributes the
  library; himmel neither modifies nor distributes it, so no obligation is
  triggered. Dropping it is not worth a lockfile override, since astro lists
  it as its own optional dependency.
- **Accepted** on 2026-10-23. Revisit if the site starts
  shipping processed images or a bundled `node_modules`.

## Docs-site bundle: `pele` (MIT, kepano)

`site/package.json` pins `pele` `1.13.0` exactly (devDependency, no
dependencies of its own; source `https://github.com/obsidianmd/pele`). It draws
the docs site's diagrams, and its lazy chunk is bundled into `site/dist/_astro/`,
so the deployed Pages artifact carries pele's code. Its licence text, which
also covers the Lucide `rotate-ccw` icon (ISC) in its zoom controls, is
reproduced here as the MIT licence requires:

```text
MIT License

Copyright (c) 2026 kepano

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

---

The reset icon of the zoom controls is "rotate-ccw" from Lucide v1.14.0
(https://lucide.dev), under the ISC License:

Copyright (c) 2026 Lucide Icons and Contributors

Permission to use, copy, modify, and/or distribute this software for any
purpose with or without fee is hereby granted, provided that the above
copyright notice and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
```

## Vendored skill: `unslop` (MIT, Lauren Tan)

Added 2026-09-17 (re-synced to the pinned commit below), the first single-file skill vendored outside
`marketplace/plugins/*`. Lives at `.claude/skills/unslop/SKILL.md`, sourced
from `cursor/plugins` (pstack) at pinned commit
`99743e9c151c8537cbbf1f98bb38f34ef3368453`, path
`pstack/skills/unslop/SKILL.md`. No `node_modules`/npm involvement: a
single vendored markdown file, MIT-licensed. Decision record:
`specs/adr/adr-unslop-skill.md` in the handover state repo.

MIT License text as it appeared at that commit
(`pstack/LICENSE`, unchanged between the two pins), reproduced here per the license's own attribution
requirement:

```
MIT License

Copyright (c) 2026 Lauren Tan

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Vendored skill: `technical-writing` (MIT, Lauren Tan)

Added 2026-10-27. Lives at
`.claude/skills/technical-writing/SKILL.md`, sourced from `cursor/plugins`
(pstack) at pinned commit `99743e9c151c8537cbbf1f98bb38f34ef3368453`, path
`pstack/skills/technical-writing/SKILL.md`. A single vendored markdown file:
the upstream body verbatim under one header naming the source and pin, with
the frontmatter `description` shortened to the skill cap. The
docs reviewer cites it as its NIT-only generic layer. Its licence is the same
`pstack/LICENSE` at the same commit, reproduced in full under `unslop` above.

## Vendored plugin: `pstack` (MIT, Lauren Tan)

`marketplace/plugins/pstack/` distributes thirteen skills
(`arena`, `correct`, `blast-radius`, `create-verification-skill`,
`maintain-verification-skill`, `benchmark-checklist`,
`principle-explain-the-number`, `in-your-own-words`, `statechart`,
`create-formal-verification-skill`, `maintain-formal-verification-skill`, `reframe`, `sharpen`),
including statechart's runtime, tests and fixtures, plus the Claude Code harness
mapping, sourced from `cursor/plugins` at pinned commit
`0b46ec399d55f2829e88822998f53b84944837d3`, path `pstack/`; reframe alone uses
`ee0b0d82edfc0b352f78943a4703b7866d0f98e6` (unchanged license). The inventory and
per-file hashes in `marketplace/plugins/pstack/VENDORED.md` record the pin and
deviations. The separate `unslop`, `no-comments` and `comment-sicko` copies
above remain at `99743e9c`. Never
sourced from the `michael-denyer/pstack-claude` fork. Opt-in, off in every worker
profile.
The [principles digest](../../docs/tool-adoption/pstack-principles-digest.md) restates
principles in our wording and vendors no files.

MIT License text as it appeared at that commit (`pstack/LICENSE`), reproduced
here per the license's own attribution requirement:

```
MIT License

Copyright (c) 2026 Lauren Tan

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Vendored plugin: `humanizer` (MIT, Siqi Chen)

Added 2026-10-16. `marketplace/plugins/humanizer/`, one skill
(`humanizer`) sourced from `blader/humanizer` at pinned commit
`a32f24407364c74c812b43c15926d638bee1e072`. The `SKILL.md` header names the
pin and its deviations (an added `disable-model-invocation: true`
frontmatter line, and the pattern sections moved into `references/` files
beside it). Opt-in, off in every profile.

MIT License text as it appeared at that commit (`LICENSE`), reproduced here
per the license's own attribution requirement:

```
MIT License

Copyright (c) 2025 Siqi Chen

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Vendored plugin: `domain-modeling` (MIT, Matt Pocock)

Added 2026-10-17. `marketplace/plugins/domain-modeling/`, one
skill (`domain-modeling`) sourced from `mattpocock/skills` at pinned commit
`49dd158d1076134a641b33efb035946536778336`, path
`skills/engineering/domain-modeling/`. The `SKILL.md` header names the pin and
its deviations (output retargeted at `docs/glossary.md`). On in the `design`
profile only.

MIT License text as it appeared at that commit (`LICENSE`), reproduced here
per the license's own attribution requirement:

```
MIT License

Copyright (c) 2026 Matt Pocock

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Vendored skill: `test-audit` (MIT, OpenClaw Foundation)

Added 2026-09-24. Lives at `.claude/skills/test-audit/`
(`SKILL.md` adapted, with its deviations listed in its own header;
`CAMPAIGN.md` verbatim), sourced from `openclaw/openclaw` at pinned commit
`1370643e394f956dfae2e42f43ee030b0072434b`, path
`.agents/skills/test-audit/`. The GitHub API reports the repo licence as
`NOASSERTION` because the `LICENSE` file carries a trailing third-party-notices
line; the file itself is the MIT text. No `node_modules`/npm involvement.

MIT License text as it appeared at that commit (`LICENSE`), reproduced here
per the license's own attribution requirement:

```text
MIT License

Copyright (c) 2026 OpenClaw Foundation

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```


## Vendored clip scanner: `skills_guard` (MIT, Nous Research)

`marketplace/plugins/obsidian-triage/tools/vendor/hermes-guard/` holds
`tools/skills_guard.py`, `tools/skills_guard_credentials.py` and
`approval/threat_patterns.py`, copied verbatim from
`NousResearch/hermes-agent` at pinned commit
`b15b1618534a3ae6ae334320a86e7e1141fc865e`. No file is edited;
`tools/second-opinion.py` overrides `model_provider_key_names` at run time,
because that function reads Hermes modules that are not copied.

MIT License text as it appeared at that commit (`LICENSE`), reproduced here
per the license's own attribution requirement:

```text
MIT License

Copyright (c) 2025 Nous Research

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Credits metadata

[Credits](../../docs/credits.md) is generated from the marketplace manifest, fork adapter
registry and this table. This is the supplement for attribution fields those
registries do not carry, not a second inventory: `plugin:` and `fork:` keys
must name a live registry entry; `skill:` rows list the standalone vendored
skill families. `—` means use the registry field. Manifest URLs, licences and
remote pins win over supplements; fork upstreams, roles and pin sites always
come from the adapter registry. In-tree pin links point to the maintained
vendoring record instead of duplicating its revision here.

Licence declarations below come from the retained local licence files,
marketplace descriptions and upstream repository licence metadata read on
2026-10-22. `home-assistant.io/LICENSE.md` declares CC-BY-NC-SA-4.0 despite
GitHub reporting NOASSERTION. `animejs-skills` declares no licence; its row is
an explicit unknown, not permission to vendor it. Anthropic's skills have
per-skill terms, including source-available document skills, not a blanket
Apache licence. These rows do not extend the npm compatibility verdict above
to every registered repository; dormant and contribution-only forks are not
claims that their code is distributed in himmel.

Regenerate and check with `node scripts/docs/generate-credits.mjs` and
`node scripts/docs/generate-credits.mjs --check`.

<!-- credits-metadata:start -->
| Item | Source | Author | Licence | Pin |
|---|---|---|---|---|
| plugin:luna-correlate | https://github.com/yotamleo-org/Himmel/tree/main/marketplace/plugins/luna-correlate | — | MIT | In-tree |
| plugin:himmel-ops | https://github.com/yotamleo-org/Himmel/tree/main/marketplace/plugins/himmel-ops | — | MIT | In-tree |
| plugin:himmel-guard | https://github.com/yotamleo-org/Himmel/tree/main/marketplace/plugins/himmel-guard | — | MIT | In-tree |
| plugin:himmel-bus | https://github.com/yotamleo-org/Himmel/tree/main/marketplace/plugins/himmel-bus | — | MIT | In-tree |
| plugin:handover | https://github.com/yotamleo-org/Himmel/tree/main/marketplace/plugins/handover | — | MIT | In-tree |
| plugin:telegram-himmel | https://github.com/anthropics/claude-plugins-official/tree/main/external_plugins/telegram | — | — | [Fork record](../marketplace/plugins/telegram-himmel/README.md) |
| plugin:qmd | https://github.com/tobi/qmd | — | — | [Fork pin](../scripts/lib/qmd-bin.sh) |
| plugin:obsidian-triage | https://github.com/yotamleo-org/Himmel/tree/main/marketplace/plugins/obsidian-triage | — | MIT | In-tree |
| plugin:lean-skills | https://github.com/obra/superpowers , https://github.com/mattpocock/skills | — | — | [Per-family pins](../marketplace/plugins/lean-skills/VENDORED.md) |
| plugin:pstack | https://github.com/cursor/plugins/tree/main/pstack | — | — | [Vendoring pin](../marketplace/plugins/pstack/VENDORED.md) |
| plugin:humanizer | https://github.com/blader/humanizer | — | — | [Vendoring pin](../marketplace/plugins/humanizer/VENDORED.md) |
| plugin:domain-modeling | https://github.com/mattpocock/skills | — | — | [Vendoring pin](../marketplace/plugins/domain-modeling/VENDORED.md) |
| plugin:plannotator-effective-html | — | — | MIT | — |
| plugin:impeccable | — | — | Apache-2.0 | — |
| plugin:emilkowalski-skills | — | — | MIT | — |
| plugin:ui-ux-pro-max | — | — | MIT | — |
| plugin:taste-skill-core | — | — | MIT | — |
| plugin:animejs-skills | — | — | Unknown (not declared upstream) | — |
| plugin:gsap-skills | — | — | MIT | — |
| plugin:lottie-motion-design | — | — | MIT | — |
| plugin:motion-lexicon | — | — | MIT | — |
| plugin:threejs-skills | — | — | MIT | — |
| plugin:ai-image-prompts | — | — | MIT | — |
| plugin:platform-design-skills | — | — | MIT | — |
| plugin:diagram-design | — | — | MIT | — |
| plugin:archify | https://github.com/tt-a1i/archify | tt-a1i | Apache-2.0 (historical MIT preserved in LICENSE-MIT) | 61a8366a3cb50b2c6c69a0b9570adce324bcce15 |
| plugin:builder-visual | — | — | MIT | — |
| plugin:higgsfield-skills | https://github.com/higgsfield-ai/skills | Higgsfield AI | MIT | 27000402070db19d958789d05b3b52b6f4718d7c |
| plugin:higgsfield-prompting | https://higgsfield.ai/creator-hub/help-center/getting-started/how-do-i-write-a-good-prompt | Higgsfield AI / yotamleo (guide) | MIT | In-tree |
| plugin:frontend-slides | — | — | MIT | — |
| plugin:design-dna | — | — | MIT | — |
| plugin:anydesign | — | — | MIT | — |
| plugin:popular-web-designs | — | — | MIT | — |
| plugin:design-md | — | — | MIT | — |
| plugin:hermes-artifact-design | — | — | MIT | — |
| plugin:anthropic-design-skills | — | — | Mixed: Apache-2.0 design skills; source-available docx/pdf/pptx/xlsx (per-skill LICENSE.txt) | — |
| plugin:hallmark | — | — | MIT | — |
| plugin:cook | https://github.com/Leonxlnx/cook | Leonxlnx | MIT | — |
| plugin:unslop-ui | — | — | CC-BY-4.0 | — |
| plugin:shadcn-mcp | https://github.com/shadcn-ui/ui | shadcn / yotamleo (wrapper) | — | [Runtime pin](../marketplace/plugins/shadcn-mcp/.mcp.json) |
| skill:gemini-frontend-design | https://github.com/google-gemini/demolab | Google | Apache-2.0 | cd0c1f8540c0186ec9592af972a0700fa20909d4 |
| skill:remotion-create + remotion-render | https://github.com/remotion-dev/skills | Remotion | None declared; Remotion itself is under the Remotion License | 10b5cd071dbddba63e0cf14f651a0dea529eae53 |
| skill:unslop | https://github.com/cursor/plugins/tree/main/pstack | Lauren Tan | MIT | 99743e9c151c8537cbbf1f98bb38f34ef3368453 |
| skill:technical-writing | https://github.com/cursor/plugins/tree/main/pstack | Lauren Tan | MIT | 99743e9c151c8537cbbf1f98bb38f34ef3368453 |
| skill:no-comments + comment-sicko | https://github.com/cursor/plugins/tree/main/pstack | Lauren Tan | MIT | 99743e9c151c8537cbbf1f98bb38f34ef3368453 |
| skill:test-audit | https://github.com/openclaw/openclaw | OpenClaw Foundation | MIT | 1370643e394f956dfae2e42f43ee030b0072434b |
| skill:writing-for-agents | https://github.com/mattpocock/skills | Matt Pocock | MIT | 49dd158d1076134a641b33efb035946536778336 |
| fork:yotamleo-org/qmd | — | Tobi Lütke | MIT | — |
| fork:yotamleo-org/graphify | — | Graphify-Labs | Apache-2.0 | — |
| fork:yotamleo-org/obsidian-skills | — | Steph Ango | MIT | — |
| fork:yotamleo-org/twitter-cli | — | public-clis | Apache-2.0 | — |
| fork:yotamleo-org/claude-obsidian | — | AgriciDaniel | MIT | — |
| fork:yotamleo-org/codex-plugin-cc | — | OpenAI | Apache-2.0 | — |
| fork:yotamleo-org/effective-html | — | plannotator | MIT | — |
| fork:yotamleo-org/claude-hud | — | Jarrod Watts | MIT | — |
| fork:yotamleo-org/claude-statusline | — | Kamran Ahmed | MIT | — |
| fork:yotamleo-org/claude-squad | — | smtg-ai | AGPL-3.0 | — |
| fork:yotamleo-org/hermes-agent | — | NousResearch | MIT | — |
| fork:yotamleo-org/caveman | — | JuliusBrussee | Apache-2.0 | — |
| fork:yotamleo-org/codex | — | OpenAI | Apache-2.0 | — |
| fork:yotamleo-org/core | — | Home Assistant contributors | Apache-2.0 | — |
| fork:yotamleo-org/home-assistant.io | — | Home Assistant contributors | CC-BY-NC-SA-4.0 | — |
| fork:yotamleo-org/claude-video | — | bradautomates | MIT | — |
| fork:yotamleo-org/obsidian-second-brain | — | eugeniughelbur | MIT | — |
<!-- credits-metadata:end -->

<!-- credits-passages:start -->
| What | Source | Author | Licence | How used | Where |
|---|---|---|---|---|---|
| Grill rounds that minerva Stage 1a runs | https://github.com/mattpocock/skills | Matt Pocock | MIT | vendored | marketplace/plugins/himmel-ops/skills/minerva/SKILL.md |
| Base and graft, minerva Stage 1 | https://github.com/cursor/plugins/tree/99743e9c151c8537cbbf1f98bb38f34ef3368453/pstack/skills/arena | Lauren Tan | MIT | inspired by | marketplace/plugins/himmel-ops/skills/minerva/SKILL.md |
| Docs form exemplar: T3 Code | https://github.com/pingdotgg/t3code | pingdotgg | MIT | inspired by | marketplace/plugins/himmel-ops/skills/docs-reviewer/SKILL.md |
| Docs form exemplar and the errors check | https://github.com/garrytan/gstack | Garry Tan | MIT | inspired by | marketplace/plugins/himmel-ops/skills/docs-reviewer/SKILL.md |
| Docs form exemplar and the command-comment check | https://github.com/NousResearch/hermes-agent | NousResearch | MIT | inspired by | marketplace/plugins/himmel-ops/skills/docs-reviewer/SKILL.md |
| Docs form exemplar: skills repo | https://github.com/mattpocock/skills | Matt Pocock | MIT | inspired by | marketplace/plugins/himmel-ops/skills/docs-reviewer/SKILL.md |
| Docs form exemplar: pstack | https://github.com/cursor/plugins/tree/main/pstack | Lauren Tan | MIT | inspired by | marketplace/plugins/himmel-ops/skills/docs-reviewer/SKILL.md |
| Docs form exemplars: grok-voice, orchestrate | https://github.com/cursor/plugins | cursor | Not established | inspired by | marketplace/plugins/himmel-ops/skills/docs-reviewer/SKILL.md |
| Generalised wiki lint | https://github.com/AgriciDaniel/claude-obsidian | AgriciDaniel | MIT | inspired by | marketplace/plugins/obsidian-triage/skills/vault-lint/SKILL.md |
| Animation frequency rule | https://x.com/emilkowalski/status/2110429909160264027 | Emil Kowalski | Not established | inspired by | marketplace/plugins/shadcn-mcp/skills/motion-budget/SKILL.md |
| Log-normal estimate model | https://erikbern.com/2019/04/15/why-software-projects-take-longer-than-you-think-a-statistical-model.html | Erik Bernhardsson | Not established | inspired by | marketplace/plugins/himmel-ops/skills/effort-assess/SKILL.md |
| Review grading by the intended case and declining what the goal does not need (tstack sol-loop, babysit-pr) | https://github.com/t3dotgg/tstack/tree/7de017b3fc9d50c03cf3ecb98fb71e0ca65a78bd | Theo Browne | MIT | inspired by | .claude/commands/pr-check.md |
| Keep the credit when taking over a PR (tstack modernize, takeover) | https://github.com/t3dotgg/tstack/tree/7de017b3fc9d50c03cf3ecb98fb71e0ca65a78bd | Theo Browne | MIT | inspired by | docs/handover/worker-brief-template.md |
| Keep the credit when taking over a PR, generated brief text (tstack modernize, takeover) | https://github.com/t3dotgg/tstack/tree/7de017b3fc9d50c03cf3ecb98fb71e0ca65a78bd | Theo Browne | MIT | inspired by | scripts/handover/chief-kit/gen-briefs.py |
| Callout format and comment style for agent-authored PR comments (tstack leaving-pr-comments) | https://github.com/t3dotgg/tstack/tree/7de017b3fc9d50c03cf3ecb98fb71e0ca65a78bd | Theo Browne | MIT | inspired by | docs/handover/worker-sections/shell-and-tests.md |
| AI-first vault rule hook, ported with two added lines (obsidian-second-brain validate-ai-first.sh, v0.18.1) | https://github.com/eugeniughelbur/obsidian-second-brain | Eugeniu Ghelbur | MIT | vendored | marketplace/plugins/obsidian-triage/hooks/validate-ai-first.sh |
| The /read-link command's UX, from /x-read in obsidian-second-brain | https://github.com/eugeniughelbur/obsidian-second-brain | Eugeniu Ghelbur | MIT | inspired by | marketplace/plugins/obsidian-triage/commands/read-link.md |
<!-- credits-passages:end -->
