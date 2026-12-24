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
- **`Unlicense`** — a public-domain dedication (see the vendored Obsidian plugin
  below), imposing no conditions.

himmel's own packages are MIT, except `marketplace/plugins/telegram-himmel`, which
is an Apache-2.0 fork (see Vendored forks).

## Vendored Obsidian plugins

The `templates/luna-second-brain/` template ships a working Obsidian vault that
includes pre-built community plugins under `.obsidian/plugins/` (enabled by
default), plus one opt-in plugin vendored under `optional/plugins/`
(`github-sync`; not installed by default, see
`.obsidian/PLUGINS-SETUP.md`). Each retains its upstream `LICENSE` file in its
plugin directory; all are permissive.

| Plugin | Author | License |
|---|---|---|
| `calendar` | Liam Cain | MIT (© 2021 Liam Cain) |
| `dataview` | Michael Brenan | MIT (© 2021 Michael Brenan) |
| `github-sync` (opt-in) | Kevin Chin | MIT (© 2024 Kevin Chin) |
| `obsidian-banners` | Danny Hernandez | MIT (© 2021 Danny Hernandez) |
| `obsidian-local-rest-api` | Adam Coddington | MIT (© 2023 Adam Coddington) |
| `qmd-as-md-obsidian` | Daniel Borek | Unlicense (public domain) |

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

## Vendored skill content

`marketplace/plugins/lean-skills` copies skill directories
verbatim from two MIT-licensed upstreams, each under its own carried-forward
license file:

- 12 of 15 `skills/` directories from [`obra/superpowers`](https://github.com/obra/superpowers)
  @ 7.0.2 — `LICENSE.superpowers` (MIT, © 2025 Jesse Vincent).
- `skills/grilling` from [`mattpocock/skills`](https://github.com/mattpocock/skills)
  @ 1.3.2 — `LICENSE.mattpocock-skills` (MIT, © 2026 Matt Pocock).

`skills/context7-mcp` is himmel-authored (MIT, no upstream). See
`marketplace/plugins/lean-skills/README.md` and `VENDORED.md` for the
per-skill inventory and re-vendor procedure.

The index of what himmel vendors or takes inspiration from is [docs/credits.md](docs/credits.md).
