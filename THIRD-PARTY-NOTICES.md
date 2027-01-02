# Third-Party Notices

himmel is licensed under the [MIT License](LICENSE). This file attributes the
third-party code it depends on or vendors.

## npm dependencies

himmel's Node packages (every committed `package.json` under `scripts/`,
`plugins/`, `marketplace/plugins/` and `site/`) declare their dependencies in
`package.json`; the dependencies themselves are **not redistributed in this
repository** — they are fetched by the package manager and each carries its own
license.

The pre-push gate `scripts/hooks/check-npm-licenses.sh` fails the push when a
production dependency of an npm-managed package carries a license outside this
allowlist. A package managed with Bun (a `bun.lock` and no `package-lock.json`)
is skipped by that gate:

```
MIT  ISC  BSD-2-Clause  BSD-3-Clause  Apache-2.0  CC0-1.0  Unlicense  0BSD  Python-2.0  PSF-2.0
```

Two allowlist tags worth a note, both permissive:

- **`PSF-2.0`** — `argparse` (a transitive dependency of `js-yaml` in
  `marketplace/plugins/obsidian-triage/tools`). The PSF License is permissive
  and GPL-compatible.
- **`Unlicense`** — a public-domain dedication,
  imposing no conditions.

himmel's own packages are MIT, except `marketplace/plugins/telegram-himmel`, which
is an Apache-2.0 fork (see Vendored forks).

## Vendored forks

These are minimal forks of Anthropic's `claude-plugins-official` content, kept
under their upstream **Apache-2.0** license:

- `marketplace/plugins/telegram-himmel` — see its `LICENSE` and `NOTICE`.
- `scripts/cr/floor-reviewer.md` — the `code-reviewer` agent of `pr-review-toolkit`
  (`anthropics/claude-plugins-official`, Apache-2.0, © Anthropic), modified by
  himmel: no confidence floor and a verify-before-critical
  rule. See `scripts/cr/LICENSE-floor-reviewer` (Apache-2.0 text) and
  `scripts/cr/NOTICE-floor-reviewer`.

## Vendored clip scanner

`marketplace/plugins/obsidian-triage/tools/vendor/hermes-guard/` holds three
files copied verbatim from [hermes-agent](https://github.com/NousResearch/hermes-agent)
(**MIT**, (c) 2025 Nous Research) at commit
`b15b1618534a3ae6ae334320a86e7e1141fc865e`: `tools/skills_guard.py`,
`tools/skills_guard_credentials.py` and `approval/threat_patterns.py`. Its
`LICENSE` file is copied beside them.

## Vendored fonts

The config UI serves two typefaces from `scripts/config-ui/public/fonts/`, both under the
**SIL Open Font License 1.1**:

- **Familjen Grotesk**, © 2021 The Familjen Grotesk Project Authors. Licence text:
  `scripts/config-ui/public/fonts/OFL-familjen-grotesk.txt`.
- **IBM Plex Mono**, © 2017 IBM Corp., with the reserved font name "Plex". The style sheet
  names it "Himmel Mono". Licence text: `scripts/config-ui/public/fonts/OFL-ibm-plex.txt`.

## Product logos in the web UI

`scripts/config-ui/public/logos.js` holds the logos of Telegram, GitHub, Jira and
Obsidian as paths from [Simple Icons](https://github.com/simple-icons/simple-icons)
16.42.0 (**CC0-1.0**), and the flame symbol of Firecrawl, unchanged, from its
[brand page](https://www.firecrawl.dev/press-brand). They only name the product a setting is about. The logos
and names are trademarks of their owners; himmel is not made, endorsed or
sponsored by them. Every other sign in that file is himmel's own.

## Controls of the setup pages

`scripts/config-ui/public/basecoat-core.min.js` and `basecoat-select.min.js` are copied unchanged from
[Basecoat](https://github.com/hunvreus/basecoat) 1.5.3; `basecoat.css` there is the part of its stylesheet
for buttons, fields and the select, bound to himmel's colours, and `check.svg` is its check sign. Its license:

```text
MIT License

Copyright (c) 2025 Ronan Berder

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

## Vendored skill content

`marketplace/plugins/lean-skills` copies skill directories
verbatim from two MIT-licensed upstreams, each under its own carried-forward
license file:

- 12 of 15 `skills/` directories from [`obra/superpowers`](https://github.com/obra/superpowers)
  @ 7.1.0 — `LICENSE.superpowers` (MIT, © 2025 Jesse Vincent).
- `skills/grilling` from [`mattpocock/skills`](https://github.com/mattpocock/skills)
  @ `558baad362` — `LICENSE.mattpocock-skills` (MIT, © 2026 Matt Pocock).

`skills/context7-mcp` is himmel-authored (MIT, no upstream). See
`marketplace/plugins/lean-skills/README.md` and `VENDORED.md` for the
per-skill inventory and re-vendor procedure.

The index of what himmel vendors or takes inspiration from is [docs/credits.md](docs/credits.md).
