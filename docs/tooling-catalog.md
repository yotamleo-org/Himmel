# Tooling Catalog

All tools, scripts, plugins, skills, hooks, and integrations in active use.

---

## Claude Code

**What:** Anthropic's CLI for Claude. Core development environment.
**Config:** `~/.claude/settings.json`
**Key settings:**
- `statusLine.command` — shell command that renders the status bar
- `hooks` — PreToolUse, UserPromptSubmit, SessionStart hooks
- `enabledPlugins` — map of plugin IDs → enabled
- `extraKnownMarketplaces` — additional plugin registries beyond the official one

**Project-level override:** `.claude/settings.json` in any repo root overrides global settings for that project. Used for testing statusline changes without touching global config.

**Permission system:** `.claude/settings.json` carries `permissions.allow` and `permissions.deny` arrays for the project. `deny` takes precedence over `allow` — always blocks even if user requests it.

<!-- BEGIN GENERATED permissions -->
_Generated from `.claude/settings.json` by `scripts/docs/gen-tooling-catalog.sh`. Edit those files, not this table._

`permissions.deny` (52 entries, always blocked; entries for platforms himmel no longer supports are left out):

```text
Bash(git push --force)
Bash(git push --force *)
Bash(git push -f*)
Bash(git push --mirror*)
Bash(git push --delete*)
Bash(git push origin --delete*)
Bash(git reset --hard*)
Bash(git clean -f*)
Bash(git clean -d*)
Bash(git checkout -- *)
Bash(git rebase -i *)
Bash(git filter-branch *)
Bash(git reflog delete *)
Bash(rtk git push --force)
Bash(rtk git push --force *)
Bash(rtk git push -f*)
Bash(rtk git push --mirror*)
Bash(rtk git push --delete*)
Bash(rtk git reset --hard*)
Bash(rtk git clean -f*)
Bash(rtk git clean -d*)
Bash(gh repo delete *)
Bash(gh release delete *)
Bash(gh api*graphql*mutation*)
Bash(gh api*graphql*@*)
Bash(gh api*graphql*--input*)
Bash(gh api*graphql*$*)
Bash(rtk gh api*graphql*mutation*)
Bash(rtk gh api*graphql*@*)
Bash(rtk gh api*graphql*--input*)
Bash(rtk gh api*graphql*$*)
Bash(gh api*mutation*graphql*)
Bash(gh api*@*graphql*)
Bash(gh api*--input*graphql*)
Bash(gh api*$*graphql*)
Bash(rtk gh api*mutation*graphql*)
Bash(rtk gh api*@*graphql*)
Bash(rtk gh api*--input*graphql*)
Bash(rtk gh api*$*graphql*)
Bash(rm -r *)
Bash(rm -R *)
Bash(rm -rf *)
Bash(rm -Rf *)
Edit(.claude/worktrees/**/.env)
Edit(.claude/worktrees/**/.env.local)
Edit(.claude/worktrees/**/.env.*.local)
Edit(.claude/worktrees/**/.env.bak)
Edit(.claude/worktrees/**/.env.backup)
Edit(.claude/worktrees/**/.git/**)
Bash(rm -fr *)
Bash(rm -Fr *)
Bash(rm --recursive *)
```

`permissions.allow` has 187 entries; read them in `.claude/settings.json`.
<!-- END GENERATED permissions -->

---

## Plugins

Official plugins and himmel's opt-in kits are listed below. **Tier** is the
two-tier plugin profile — ALWAYS (installed + enabled
in the base profiles), ON-DEMAND (available, off by default —
`plugin-profile.sh enable <spec>`). Availability and activation are distinct:
retained cache artifacts are available even when no current install-registry
record remains. The installation inventory below is the checked source of
truth for presence; named profiles can still opt in. Full detail:
[configuration.md §4.7](configuration.md#47-plugin-profile--two-tiers-one-toggle).

Official-marketplace plugins (hand-written: they have no manifest in this repo):

| Plugin | What it does | Tier |
|--------|-------------|------|
| `context7` | Fetches current library/framework docs on demand (MCP server) | ON-DEMAND |
| `code-review` | Code review agent with severity-tagged findings | ON-DEMAND — cached, off by default |
| `code-simplifier` | Simplifies recently written code for clarity/maintainability | ON-DEMAND — cached, off by default |
| `skill-creator` | Creates new custom skills | ON-DEMAND — cached, off by default |
| `github` | GitHub integration (issues, PRs, repos) | ON-DEMAND — cached, off by default |
| `feature-dev` | Feature development workflow (explorer, architect, reviewer agents) | ON-DEMAND — cached, off by default |
| `claude-md-management` | Manages CLAUDE.md files across projects | ON-DEMAND — cached, off by default |
| `security-guidance` | Security analysis and guidance | ON-DEMAND — cached, off by default (retired in favor of the automated review gate — see [new-machine.md §6](setup/new-machine.md#security-guidance--recommended-off)) |
| `commit-commands` | Git commit helpers and conventions | ON-DEMAND — cached, off by default |
| `claude-code-setup` | Setup assistant for new Claude Code environments | ON-DEMAND — cached, off by default |
| `pr-review-toolkit` | PR review tools (code, tests, types, silent failures, comments) | ON-DEMAND — cached, off by default (`/pr-check` dispatches it only with `CR_CLAUDE_AGENTS=1`) |
| `playwright` | Browser automation via Playwright MCP | ON-DEMAND |
| `ralph-loop` | Autonomous loop execution | ON-DEMAND — cached, off by default |
| `typescript-lsp` | TypeScript language server integration | ON-DEMAND |
| `pyright-lsp` | Python type checking via Pyright | ON-DEMAND — cached, off by default |
| `frontend-design` | Anthropic's frontend-design skill (official marketplace, local-path entry) | ON-DEMAND — `design` profile only; already cached; activation remains per profile |

himmel marketplace plugins, one row per entry of `marketplace/.claude-plugin/marketplace.json`:

<!-- BEGIN GENERATED plugins-himmel -->
_Generated from `marketplace/.claude-plugin/marketplace.json`, `scripts/lanes/plugin-profiles.json` by `scripts/docs/gen-tooling-catalog.sh`. Edit those files, not this table._ The description is the manifest's first sentence; the full text is in the manifest.

| Plugin | What it does | Source and pin | Tier | Enabled in profile |
|--------|--------------|----------------|------|--------------------|
| `ai-image-prompts` | Offline AI image prompt library lookups (312 MB clone, no key). | `youmind-openlab/ai-image-prompts-skill` sha `db76a5f777` | ON-DEMAND | `design-imagegen` |
| `animejs-skills` | anime.js skill (single root SKILL.md). | `BowTiedSwan/animejs-skills` sha `cf2bed8d66` | ON-DEMAND | `design-motion` |
| `anthropic-design-skills` | anthropics/skills: the whole upstream skills/ dir loads (a marketplace skills list cannot subset it), including the source-available docx/pdf/pptx/xlsx; the design ones are theme-factory, brand-guidelines, canvas-design. | `anthropics/skills` sha `c82f95bc9d` | ON-DEMAND | `design-reference` |
| `anydesign` | Capture a site into a design system (capture_site.py needs Playwright). | `uxKero/anydesign` tag `v0.6.0` | ON-DEMAND | `design-reference` |
| `builder-visual` | Builder.io skills: all upstream skills load, including visual-plan and visual-recap. strict:true because upstream ships a plugin.json: strict:false plus a marketplace skills list is a manifest conflict that loads nothing. | `BuilderIO/skills` sha `19f45ceeab` | ON-DEMAND | `design`, `design-diagram` |
| `cook` | Cook Loop: long autonomous iteration of a visual build against reference images with a quality bar (single root SKILL.md, one local node script, no network). | `Leonxlnx/cook` sha `b23cac6fd9` | ON-DEMAND | `design` |
| `design-dna` | Design-DNA extraction from reference URLs/screenshots (local node scripts). | `zanwei/design-dna` sha `593e39bc9e` | ON-DEMAND | `design-reference` |
| `design-md` | Hermes-bundled design skill design-md: author, lint and export Google's DESIGN.md token spec (the spec is Apache-2.0, google-labs-code/design.md; the skill is Hermes-authored MIT). | `NousResearch/hermes-agent` tag `v2026.9.24`, path `skills/creative/design-md` | ON-DEMAND | `design-reference` |
| `diagram-design` | Diagram design skill + 5 slash commands (upstream plugin manifest). | `cathrynlavery/diagram-design` sha `d493a68c76` | ON-DEMAND | `design-diagram` |
| `domain-modeling` | One skill from mattpocock/skills, pinned at 49dd158d1076134a641b33efb035946536778336 (domain-modeling: keep docs/glossary.md to one definition per term). | in this repo: `marketplace/plugins/domain-modeling/`, version `0.1.3` | ON-DEMAND | `design` |
| `emilkowalski-skills` | Emil Kowalski's design-engineering and animation skills: all 15 upstream skills load (the web ones, including animation-performance, plus animate-expo, mobile-native, write-swift; a marketplace skills list cannot exclude any). | `emilkowalski/skills` sha `f2a50de0df` | ON-DEMAND | `design-motion` |
| `find-docs` | /find-docs: current library, framework and API documentation lookup through the Context7 CLI. | `upstash/context7` sha `1a77754d9e`, path `skills/find-docs` | ON-DEMAND | `user` |
| `frontend-slides` | HTML presentation generator with the bold template pack (upstream plugin manifest, git-subdir). deploy.sh / export-pdf.sh run only when asked. | `zarazhangrui/frontend-slides` tag `v2.1.0`, path `plugins/frontend-slides` | ON-DEMAND | `design-slides` |
| `graphify` | graphify knowledge-graph skill (Graphify-Labs/graphify, Apache-2.0). | in this repo: `marketplace/plugins/graphify/`, version `0.1.1` | ON-DEMAND | `auditor`, `user` |
| `gsap-skills` | Official GreenSock GSAP skills (core, timeline, ScrollTrigger, plugins, utils, react, frameworks, performance). strict:true because upstream ships a plugin.json (strict:false plus a marketplace skills list is a manifest conflict that loads nothing). | `greensock/gsap-skills` sha `aed9cfd327` | ON-DEMAND | `design-motion` |
| `hallmark` | Hallmark design skill (90 MB clone). | `Nutlope/hallmark` sha `04977e15f3` | ON-DEMAND | `design-trial` |
| `handover` | Handover tracking system — manages epics, tasks, standalones, and session handovers | in this repo: `marketplace/plugins/handover/`, version `2.0.25` | ALWAYS (floor) | all |
| `hermes-artifact-design` | Hermes-bundled design skill claude-design: one-off HTML design artifacts (landing, deck, prototype) in CLI/API mode, by BadTechBandit. | `NousResearch/hermes-agent` tag `v2026.9.24`, path `skills/creative/claude-design` | ON-DEMAND | `design-reference` |
| `higgsfield-skills` | Higgsfield image and video generation skills; they drive the `higgsfield` CLI through Bash (the operator installs the CLI and signs in: `npm i -g @higgsfield/cli@1.2.2`, `higgsfield auth login`); the skills' own `curl \| sh` CLI bootstrap is unpinned and must never be run, install only by npm. | `higgsfield-ai/skills` sha `2700040207` | ON-DEMAND | `design-imagegen` |
| `himmel-bus` | Local chained message bus between himmel sessions (chief, workers, paired judge): send and read tools over a stdio MCP server plus the `bus` CLI. | in this repo: `marketplace/plugins/himmel-bus/`, version `0.4.43` | ON-DEMAND | none |
| `himmel-guard` | Standalone himmel safety guards, installable with no himmel checkout. | in this repo: `marketplace/plugins/himmel-guard/`, version `0.1.16` | ON-DEMAND | `user` |
| `himmel-ops` | Harness-meta operational skills for himmel. | in this repo: `marketplace/plugins/himmel-ops/`, version `0.4.273` | ALWAYS (floor) | all |
| `humanizer` | One opt-in skill from blader/humanizer, pinned at a32f24407364c74c812b43c15926d638bee1e072 (/humanizer: rewrite AI-sounding prose). disable-model-invocation; no hooks, agents or scripts. | in this repo: `marketplace/plugins/humanizer/`, version `0.1.5` | ON-DEMAND | none |
| `i-have-adhd` | ayghri/i-have-adhd's Claude Code plugin, copied verbatim at commit 1ecea199: one disable-model-invocation skill (/i-have-adhd) that shapes output for an ADHD reader, plus a SessionStart hook that injects it only when ~/.claude/.i-have-adhd-always exists. | in this repo: `marketplace/plugins/i-have-adhd/`, version `0.4.5` | ON-DEMAND | `telegram` |
| `impeccable` | Design fluency for frontend work: 1 skill with 23 commands and 4 agents. | `pbakaus/impeccable` tag `skill-v4.13.2`, path `plugin` | ON-DEMAND | `design` |
| `lean-skills` | The subset of upstream skills himmel actually invokes, copied verbatim so a session lists 14 skills instead of the 26 that superpowers@claude-plugins-official and mattpocock-skills@claude-plugins-official bring between them. | in this repo: `marketplace/plugins/lean-skills/`, version `0.2.17` | ALWAYS (base), dropped in `chief`, `chief-relay`, `code`, `code-ui`, `console-judge`, `maintainer-hooks`, `readiness`, `release-manager`, `signer`, `t3-relay`, `worker-bus`, `worker-e2e`, `worker-eval`, `worker-impl`, `worker-vm` | all |
| `lottie-motion-design` | LottieFiles motion-design skill. | `lottiefiles/motion-design-skill` sha `d77a9fc8cb` | ON-DEMAND | `design-motion` |
| `luna-correlate` | Offline health-factor correlation MCP (Posture A). | in this repo: `marketplace/plugins/luna-correlate/`, version `0.2.19` | ON-DEMAND | none |
| `motion-lexicon` | Motion vocabulary skill (feeling to recipe); complements the emil skills. | `Ryan-yang125/motion-lexicon` tag `v6.0.0` | ON-DEMAND | `design-motion` |
| `obsidian-triage` | Autonomous triage + cross-clip synthesis for Obsidian Web Clipper output. | in this repo: `marketplace/plugins/obsidian-triage/`, version `0.2.214` | ON-DEMAND | `lane-content`, `telegram` |
| `plannotator-effective-html` | Effective HTML annotation/plugin tooling. | `yotamleo-org/effective-html` sha `7aa4900cb2` | ON-DEMAND | `design` |
| `platform-design-skills` | Platform design guidelines skills (all 8 upstream platforms load; a marketplace skills list cannot subset them). | `ehmo/platform-design-skills` sha `38dad6e1e3` | ON-DEMAND | `design-a11y` |
| `popular-web-designs` | Hermes-bundled design skill popular-web-designs: 54 brand design systems (Stripe, Linear, Vercel, ...) as HTML/CSS, templates sourced from VoltAgent/awesome-design-md (MIT). | `NousResearch/hermes-agent` tag `v2026.9.24`, path `skills/creative/popular-web-designs` | ON-DEMAND | `design-reference` |
| `pstack` | Twelve opt-in skills from cursor/plugins pstack, including /reframe, /sharpen, /statechart, /create-formal-verification-skill and /maintain-formal-verification-skill. | in this repo: `marketplace/plugins/pstack/`, version `0.2.1` | ON-DEMAND | `user` |
| `qmd` | Local markdown search plugin re-pointed at a SHARED HTTP MCP server (http://localhost:8181/mcp) instead of a per-session stdio server, so every Claude session addresses ONE qmd index runtime. | in this repo: `marketplace/plugins/qmd/`, version `0.1.64` | ALWAYS (floor) | all |
| `shadcn-mcp` | shadcn/ui registry MCP server for the design profile. | in this repo: `marketplace/plugins/shadcn-mcp/`, version `0.2.3` | ON-DEMAND | `design` |
| `taste-skill-core` | Taste Skill: all 13 upstream skills (taste-skill, redesign-skill, output-skill, soft/minimalist/brutalist, imagegen and image-to-code sets, brandkit, stitch). strict:true because upstream ships a plugin.json: with strict:false plus a marketplace skills list Claude Code reports a manifest conflict and loads nothing, and the upstream default skills/ directory always loads in full, so a skills subset never restricted anything. | `Leonxlnx/taste-skill` sha `952435f63a` | ON-DEMAND | `design`, `design-imagegen`, `design-reference` |
| `telegram-himmel` | Telegram channel plugin with the getUpdates poller gated behind TELEGRAM_OWN_POLLER=1, so only the designated owner session polls and ad-hoc claude windows can't steal the single bot-token poll slot. | in this repo: `marketplace/plugins/telegram-himmel/`, version `0.0.26` | ON-DEMAND | none |
| `threejs-skills` | Three.js skills (animation, fundamentals, geometry, interaction, lighting, loaders, materials, postprocessing, shaders, textures). | `CloudAI-X/threejs-skills` sha `0e181866f0` | ON-DEMAND | `design-3d` |
| `ui-ux-pro-max` | UI/UX design intelligence (7 skills, local BM25 search script, no network). | `nextlevelbuilder/ui-ux-pro-max-skill` tag `v2.15.0` | ON-DEMAND | `design` |
| `unslop-ui` | Turns vibecoded, AI-looking UI into a designed interface with its own character (one skill, upstream plugin manifest). | `heydamir/unslop` sha `8091f22aaf` | ON-DEMAND | `design` |
<!-- END GENERATED plugins-himmel -->

Evaluated for the design kit and NOT added (static review only: the
usage POC was not run, because external code runs VM-first and no VM was free):
`alchaincyf/huashu-design` v3.0.0 (MIT; Chinese-language skill, HTML prototypes,
decks and MP4/GIF/PPTX export that need Playwright, pptxgenjs and sharp installed;
overlaps `impeccable`, `frontend-design` and `hermes-artifact-design`) and
`alchaincyf/huashu-motion` v0.3.1 (MIT; motion-graphics skill whose `bin/om` runs
the repo's own `cli/om.js`, needs Node 22, Chrome and ffmpeg, bundles GSAP under its
no-charge licence, one unlicensed cartoon likeness, macOS-tested only; a `git-subdir`
cache of `skills/huashu-motion` would lack `cli/` and fall back to an unpinned
`npx --yes huashu-motion`, so it would need a whole-repo `url` source). Re-evaluate
after a VM render POC shows value over `motion-lexicon` and the emil skills.

`plugin-dev`, `agent-sdk-dev`, `hookify`, and `playground` are cached and
available off by default, not absent. `atlassian@claude-plugins-official` is
not installed. See the full re-enable table in
[new-machine.md §6](setup/new-machine.md#lean-profile--disabled-by-default-enable-on-need).

### Dormant profile candidates

Keep these installs. Candidate names below describe future profiles, not
implemented profiles or permission to enable a plugin. The existing resolver's
live installed-ID overlay leaves all four off in managed profiles; operator is
the existing unmanaged sentinel. This change does not restore dormant IDs to
`plugin-profiles.json`: doing that also requires updating the old catalog-absence
assertions in its test (the chief deferred that scope). Until that follow-up,
these names are documentation candidates, not `--add-plugins` catalog members.
Pins are refreshed adoption targets, **not** claims that the local install was
updated. `scripts/plugin-upstreams.json` tracks these standalone targets in the
drift report; no marketplace install source or live setting is changed.

<!-- BEGIN GENERATED plugins-dormant -->
_Generated from `scripts/plugin-upstreams.json` by `scripts/docs/gen-tooling-catalog.sh`. Edit those files, not this table._

| Plugin | Upstream | Tracks | Refreshed target pin |
|--------|----------|--------|----------------------|
| `coderabbit` | `coderabbitai/skills` | HEAD | `ccdf8e7ddf` |
| `mattpocock-skills` | `mattpocock/skills` | HEAD | `f72828b196` |
| `superpowers` | `obra/superpowers` | release `v7.0.2` | `22f0b463e7` |
<!-- END GENERATED plugins-dormant -->

These are `@claude-plugins-official` installs, available and off by default.
Candidate profiles (names only, none implemented): `superpowers` → `workflow-full`
(upstream workflow kit, alternative to lean-skills); `mattpocock-skills` →
`typescript-coach` (TypeScript/workflow coaching); `coderabbit` →
`review-coderabbit` (optional keyed review skills; credential decision remains open).

`scroll-world@scroll-world` also remains installed and off by default.

The `coderabbit` plugin entry above is a Claude Code plugin install, tracked
for the lean-floor reconcile like any other — it is unrelated to the
CodeRabbit GitHub App review integration. That integration is on **neither**
tier — the CLI path is retired; the GitHub App
is the only CodeRabbit surface himmel uses.

---

## Plugins (third-party marketplaces)

Installed via `extraKnownMarketplaces` in `settings.json`.

> **Staying current:** `bash scripts/check-plugin-drift.sh` reports
> upstream drift for every externally-sourced plugin himmel ships — the
> SHA-pinned remotes in `marketplace.json` (pin vs upstream HEAD) and the
> vendored forks (`UPSTREAM_PIN` sha vs the upstream file fetched via `gh api`).
> Fail-open when gh is absent; exit 2 on drift (cadence-armable). Run it on
> demand or arm it like `pipeline-cadence`. It also scans
> every third-party pin in the repo (`scripts/upstreams/pin-scan.py`): npm/bun
> dependencies at their lockfile version, pre-commit revs, the gitleaks `ver=`
> literal, workflow `pip install pkg==ver` pins and `OXLINT_VERSION=` in
> `scripts/hooks`. Discovery is by scanning, so a new pin is watched with no
> registry edit; a bump held back on purpose goes in
> `scripts/upstreams/pin-holds.json` (reads `HELD` until upstream ships
> something newer than the release reviewed).
>
> **CI tool pins:** every CI tool version is exact, with one owner
> per pin. CI's bun is the repo-root `.bun-version` (every `setup-bun` step uses
> `bun-version-file`, so setup-bun builds the release URL instead of listing bun's
> tags through api.github.com, whose 503 killed jobs before any test ran); the
> `bun-ci` row in `scripts/upstreams.json` (`tag_prefix: bun-v`) lets the nightly
> `/drift-fix` bump it. Dependabot owns npm manifests and workflow `uses:`
> (`.github/dependabot.yml` records the split), so pin-scan no longer reports
> actions. Left floating on purpose: `setup-node` `'22'` (an LTS line, not an
> exact version, with no drift row able to track a major line), `npm i -g npm@^11`
> (a deliberate floor), `apt-get install at` and the runner-image
> shellcheck (the image owns it).

> **Boundary ownership:** which optimizer owns which token boundary (rtk vs
> MCP-output vs cache vs routing) is governed by
> [`docs/token-economy.md`](token-economy.md) — one
> optimizer per boundary; adoption changes gate on a measured real-session
> delta.

### Checked installation inventory

Observed 2026-10-02 on the operator station. `INSTALLED` means an install
registry record **or** a retained version directory in the plugin cache; it
says nothing about enabled state, effective project scope, or pin freshness.
`NOT INSTALLED` entries are available catalog candidates without either.
Legacy split/design marketplace artifacts remain explicitly listed while
cached; listing them does not enable them.

Compare a station observation (read-only, no network):

```bash
bash scripts/check-tooling-catalog.sh --installed ~/.claude/plugins/installed_plugins.json --cache ~/.claude/plugins/cache
```

For CI, `scripts/test-check-tooling-catalog.sh` supplies the independent
2026-10-02 snapshot as JSON in a temporary directory; the existing shell runner
automatically discovers the suite. Refresh the snapshot and this inventory
together after an intentional installation change. A JSON array of full IDs
can also be passed to `--installed` for a hermetic observation.

<!-- plugin-installation-inventory -->
| Plugin ID | Installation |
|-----------|--------------|
| `agent-sdk-dev@claude-plugins-official` | INSTALLED |
| `ai-image-prompts@himmel` | INSTALLED |
| `animejs-skills@himmel` | INSTALLED |
| `anthropic-design-skills@himmel` | INSTALLED |
| `anydesign@himmel` | INSTALLED |
| `atlassian@claude-plugins-official` | NOT INSTALLED |
| `builder-visual@himmel` | INSTALLED |
| `claude-code-setup@claude-plugins-official` | INSTALLED |
| `claude-md-management@claude-plugins-official` | INSTALLED |
| `claude-obsidian@himmel` | INSTALLED |
| `code-review@claude-plugins-official` | INSTALLED |
| `code-simplifier@claude-plugins-official` | INSTALLED |
| `coderabbit@claude-plugins-official` | INSTALLED |
| `codex@openai-codex` | INSTALLED |
| `commit-commands@claude-plugins-official` | INSTALLED |
| `context7@claude-plugins-official` | INSTALLED |
| `design-dna@himmel` | INSTALLED |
| `diagram-design@himmel` | INSTALLED |
| `emilkowalski-skills@himmel` | INSTALLED |
| `feature-dev@claude-plugins-official` | INSTALLED |
| `frontend-design@claude-plugins-official` | INSTALLED |
| `frontend-slides@himmel` | INSTALLED |
| `github@claude-plugins-official` | INSTALLED |
| `gopls-lsp@claude-plugins-official` | INSTALLED |
| `gsap-skills@himmel` | INSTALLED |
| `hallmark@himmel` | INSTALLED |
| `handover@himmel` | INSTALLED |
| `higgsfield-skills@himmel` | NOT INSTALLED |
| `himmel-ops@himmel` | INSTALLED |
| `hookify@claude-plugins-official` | INSTALLED |
| `i-have-adhd@himmel` | NOT INSTALLED |
| `impeccable@himmel` | INSTALLED |
| `lean-skills@himmel` | INSTALLED |
| `lottie-motion-design@himmel` | INSTALLED |
| `luna-correlate@himmel` | INSTALLED |
| `mattpocock-skills@claude-plugins-official` | INSTALLED |
| `mcp-server-dev@claude-plugins-official` | INSTALLED |
| `motion-lexicon@himmel` | INSTALLED |
| `obsidian-triage@himmel` | INSTALLED |
| `obsidian@obsidian-skills` | INSTALLED |
| `plannotator-effective-html@himmel` | INSTALLED |
| `platform-design-skills@himmel` | INSTALLED |
| `playground@claude-plugins-official` | INSTALLED |
| `playwright@claude-plugins-official` | INSTALLED |
| `plugin-dev@claude-plugins-official` | INSTALLED |
| `pr-review-toolkit@claude-plugins-official` | INSTALLED |
| `pstack@himmel` | NOT INSTALLED |
| `pyright-lsp@claude-plugins-official` | INSTALLED |
| `qmd@himmel` | INSTALLED |
| `qmd@qmd` | NOT INSTALLED |
| `ralph-loop@claude-plugins-official` | INSTALLED |
| `rust-analyzer-lsp@claude-plugins-official` | INSTALLED |
| `scroll-world@scroll-world` | INSTALLED |
| `security-guidance@claude-plugins-official` | INSTALLED |
| `shadcn-mcp@himmel` | INSTALLED |
| `skill-creator@claude-plugins-official` | INSTALLED |
| `superpowers@claude-plugins-official` | INSTALLED |
| `taste-skill-core@himmel` | INSTALLED |
| `taste-skill-imagegen@himmel` | INSTALLED |
| `taste-skill-styles@himmel` | INSTALLED |
| `telegram-himmel@himmel` | INSTALLED |
| `telegram@claude-plugins-official` | INSTALLED |
| `threejs-skills@himmel` | INSTALLED |
| `typescript-lsp@claude-plugins-official` | INSTALLED |
| `ui-ux-pro-max@himmel` | INSTALLED |
| `ui-ux-pro-max@ui-ux-pro-max-skill` | INSTALLED |
| `watch@claude-video` | INSTALLED |
<!-- /plugin-installation-inventory -->

### qmd (`tobi/qmd`)

**Tier:** ALWAYS (`qmd@himmel` — the local clone below, installed + enabled on every himmel machine; also one of the three harness-operational plugins `plugin-profile.sh disable` refuses).
**What:** Local search engine over markdown documents. BM25 keyword search (lex), semantic vector search (vec), and hypothetical document search (hyde).
**MCP server:** `plugin:qmd:qmd` — exposes `query`, `get`, `multi_get`, `status` tools. The plugin tier IS the MCP tier: disabling `qmd@himmel` disables this server.
**Usage:** Searching local knowledge base, notes, docs.

**CLI install (pinned):** the standalone `qmd` CLI
installs from a **local clone of the carried fork `yotamleo-org/qmd`** until
tobi/qmd#1029 is fixed upstream (two commits on `tobi/qmd` main
that make the launcher forward signals to bun, upstream PR tobi/qmd#1030;
`qmd_install` re-points an existing clone's origin in place, and the repo, ref
and clone dir are overridable with `QMD_FORK_REPO` / `QMD_FORK_REF` /
`QMD_FORK_DIR`), pinned to an
immutable commit SHA (the literal lives in `_qmd_fork_ref`; read it there
rather than copying it here) rather than a mutable branch, via `scripts/lib/qmd-bin.sh`'s `qmd_install` (clone → fetch/checkout
the pinned SHA → `bun install && bun run build` → junction/symlink onto the
bun-global `@tobilu/qmd` path) — never upstream `bun add -g @tobilu/qmd`,
which EPERM-wedges on this project's machines and bun blocks its postinstall
script. `adopt.sh`/`setup.sh` both call this. Idempotent; overridable via `QMD_FORK_REPO` /
`QMD_FORK_REF` / `QMD_FORK_DIR`.

**Shared HTTP singleton:** himmel vendors `qmd@himmel`
(`marketplace/plugins/qmd/`, a thin fork of upstream `qmd@qmd`) whose only
delta is that the `qmd` MCP server is declared as an HTTP endpoint
(`{"type":"http","url":"http://localhost:8181/mcp"}`) instead of a per-session
stdio process. All Claude sessions address **one** `qmd mcp --http --daemon` on
`localhost:8181`, so the read-only index runtime is loaded once, not N times.
The skill (`qmd:qmd`) and tool prefix (`mcp__plugin_qmd_qmd__*`) keep the same
name/prefix as upstream (one `allowed-tools` line added — see the plugin
README's fork-delta section).
- **Daemon lifecycle:** the plugin ships its own SessionStart hook
  (`marketplace/plugins/qmd/hooks/hooks.json` invoking
  `${CLAUDE_PLUGIN_ROOT}/scripts/ensure-qmd-daemon.sh`), so it runs from ANY
  session in ANY repo where the plugin is enabled — not just himmel checkouts.
  It probes the endpoint and starts the daemon if it is dead (idempotent; the
  start is bounded by `timeout(1)` so a hung start cannot stall SessionStart;
  a non-qmd listener on 8181 fails loudly as a port collision instead of
  counting as alive). Over `QMD_RSS_CEILING_MB` (default 4096) RSS it
  recycles the daemon in a detached child, one recycle per lock and cooldown
  (doctor `C45-qmd-daemon` reports RSS + uptime). Stop the daemon with `qmd mcp stop`.
  It resolves qmd as `bun <bun-global dist/cli/qmd.js>` first:
  the bun bin shim honors the CLI's node shebang and hands the daemon to
  node, where qmd needs the better-sqlite3 native binding (bun-side qmd uses
  `bun:sqlite`) — a binding bun's install blocks by default and that breaks
  again on every node ABI bump.
- **Freshness:** the index is sqlite+WAL, read per query, so docs added by the
  existing `qmd update` cadence are served by the running daemon immediately —
  no daemon restart or watch mechanism, cadence unchanged.
- **Blast radius:** a shared-daemon crash affects every session's qmd. Accepted
  for a read-only index — a connect failure surfaces loudly in `/mcp`, never as
  a silent empty index.

### claude-obsidian (plugin)

**Tier:** ON-DEMAND (`claude-obsidian@himmel` — installed, disabled by default; `plugin-profile.sh enable claude-obsidian`).
**What:** Obsidian vault companion skills — setup, scaffolding, wiki management, ingestion, search.
**Skills:**

| Skill | Trigger | Purpose |
|-------|---------|---------|
| `claude-obsidian:wiki` | `/wiki`, "set up wiki", "obsidian vault", "second brain" | Bootstrap vault, scaffold structure, check state |
| `claude-obsidian:wiki-ingest` | "ingest", "batch ingest", multiple files | Parallel ingestion of sources into vault |
| `claude-obsidian:wiki-lint` | "lint the wiki", "health check", "find orphans" | Vault health audit |
| `claude-obsidian:save` | "save to vault", "add this to obsidian" | Save conversation content to vault |
| `claude-obsidian:canvas` | "create canvas", "visualize as canvas" | Build Obsidian canvas files |
| `claude-obsidian:autoresearch` | "research and save", "research into vault" | Research + auto-save to vault |
| `claude-obsidian:wiki-query` | "query the wiki", "search vault" | Search across vault |

**MCP server:** `obsidian-vault` (uvx mcp-obsidian) — tools: `list_files_in_vault`, `get_file_contents`, `append_content`, `patch_content`, `simple_search`, `complex_search`, `delete_file`, `get_recent_changes`. The plugin tier IS the MCP tier: disabling `claude-obsidian@himmel` disables this server.

---

### obsidian-second-brain (REMOVED)

Removed from the himmel marketplace and from every profile. The Telegram bridge
and `lane-content` loaded it on every spawn for about 2.4k-3.5k tokens, and it
earned nothing: 0 skill calls in 457 bridge runs over 30 days, and `lane-content`
was never launched. Its one used piece, the MIT `validate-ai-first.sh`
PostToolUse write hook, now ships in `obsidian-triage` (`hooks/validate-ai-first.sh`,
licence header kept). The upstream project is still credited in
[credits.md](credits.md). Nothing in himmel enables it any more. If a plugin
copy is still installed on a machine, uninstall it (`claude plugin uninstall
obsidian-second-brain@himmel`). A user-scope clone under `~/.claude/skills/`
is not a plugin and that command does not touch it: move the directory out of
`~/.claude/skills/` by hand.

**Research toolkit:** was never adopted; the decision record is
`specs/adr/adr-obsidian-second-brain-research-toolkit.md` in the handover state
repo.

---

### obsidian-skills (`kepano/obsidian-skills`)

**What:** Skills for working with Obsidian vaults — reading notes, searching, creating entries.

### openai-codex (codex plugin)

**Tier:** ON-DEMAND (`codex@openai-codex` — installed, disabled by default; `plugin-profile.sh enable codex`). The codex worker lanes need the plugin INSTALLED for its cached companion script, never enabled.
**What:** The OpenAI codex companion plugin — the codex CLI runtime, the `codex:codex-rescue` / `codex:setup` skills, and the `codex-companion.mjs` script under `$HOME/.claude/plugins/cache/openai-codex/codex/<version>/` (the version segment drifts on plugin update — glob-resolve it, never hardcode).

<!-- mem:9c89869c803e -->
**Tiered vendor posture:** large established
vendors — the codex plugin, the claude CLI, hermes (see the hermes pin revert
precedent, #1929) — deliberately track upstream LATEST, with our last
reviewed version as an informal floor, never locked to a himmel fork/pin;
upstream is already ≥ v1.0.6 here, so no pin or drift mechanism is needed.
Smaller community plugins (claude-obsidian, qmd) keep the opposite posture —
pin-or-better plus a drift advisory (`scripts/check-plugin-drift.sh` /
`scripts/plugin-upstreams.json`) — claude-obsidian is the exemplar (a plain
pin since its fork was retired at v2.2.0; qmd is the remaining
fork). The
SessionEnd `Hook cancelled` 5s-timeout noise is tracked upstream
at openai/codex-plugin-cc#474. The `yotamleo/codex-plugin-cc` fork and tag
`v1.0.6-himmel.1` remain parked, unreferenced by any marketplace entry.

**RETIRED:** the companion's `adversarial-review` mode was integrated into `/pr-check` step 3.1 as an availability-gated extra cross-model pass, dormant until its removal; removed 2026-09-29 (same OpenAI subscription usage budget as the panel `codex` critic, 6 % agreed vs 23 %).
**Codex reasoning-effort knob:** `scripts/codex/dispatch-codex-exec.sh`
accepts an optional `--reasoning-effort <none|low|medium|high|xhigh|max>` passthrough
(translated internally to `-c model_reasoning_effort=<value>`). Its default model
now follows the codex critic in `scripts/cr/critics.json`; explicit
model overrides remain unchanged.
**Astra effort compatibility follow-up:** the shared filter still
accepts `none`; this follow-up leaves that enum and explicit-override behavior intact.
The recorded Astra migration guidance recommends `low` instead of `none`/`minimal`;
use `low` or `medium` with Astra pending model-aware effort validation. The live
Astra surfaces (`~/.codex/config.toml`, `scripts/cr/critics.json`) are already at
`medium`/unset.

### himmel (local directory marketplace)

**Source:** `<himmel-path>/marketplace/`
**Registered via:** `extraKnownMarketplaces.himmel` in `~/.claude/settings.json`
**Plugins:**

#### handover (`handover@himmel`)

**Tier:** ALWAYS — installed + enabled on every himmel machine; one of the three harness-operational plugins `plugin-profile.sh disable` refuses.
**What:** Session handover and work tracking system for Claude Code. Operationalizes `handovers/<USER_SLUG>/` via a skill.
**Skill:** `handover:handover` — invoke with phrases like "new epic", "new task", "end session", "update status"
**Skill file:** `marketplace/plugins/handover/skills/handover/SKILL.md`
**Commands:**

| Command | What it does |
|---------|-------------|
| `new-epic <name>` | Creates epic dir with all 7 files from templates, increments counter |
| `new-task <epic-id> <name>` | Creates task dir, updates epic master-plan + context |
| `new-standalone <name>` | Creates standalone dir with brief/bugs/reviewer-notes |
| `update-status` | Regenerates `status.md` by scanning current epic/standalone dirs |
| `end-session [id]` | Creates `next-session-N.md` (sequential, never overwrites) with cold-start prompt |

**Session files:** `next-session-1.md`, `next-session-2.md` ... (append-only, highest = latest).
**Tracking root:** `handovers/<USER_SLUG>/` — all state is versioned markdown.

#### obsidian-triage (`obsidian-triage@himmel`)

**Tier:** ON-DEMAND — installed, disabled by default; `plugin-profile.sh enable obsidian-triage`. The luna clip pipeline doesn't need it enabled here: `scripts/luna/pipeline-cadence.sh` force-enables it per run via a `--settings` fragment.
**What:** Batch tooling for luna vault maintenance — harvest, triage, dedup, enrich, component-scan, and the telegram ingestion entry point. Skills invoke tools in `marketplace/plugins/obsidian-triage/tools/`.
**Skills:**

<!-- BEGIN GENERATED skills-obsidian-triage -->
_Generated from `marketplace/plugins/obsidian-triage/skills/*/SKILL.md` by `scripts/docs/gen-tooling-catalog.sh`. Edit those files, not this table._

| Skill | What it does |
|-------|--------------|
| `obsidian-triage:contra` | Use to contrast recent luna notes with past views, or explore analogies between technical and personal notes. |
| `obsidian-triage:grow-feed-log` | Record grow-tent feeding, watering or nutrient-label details from Telegram in the feeding log. Use when a message reports a feed or watering. |
| `obsidian-triage:luna-ingest` | Use when saving GitHub repos or issues, or bitbucket.org repos, issues or PRs, as structured luna notes. |
| `obsidian-triage:luna-upgrade-all` | Upgrade many luna-second-brain vaults to the current himmel template, dry-run first, per-vault confirm. Use when several vaults need the update. |
| `obsidian-triage:luna-upgrade` | Use when checking or upgrading one luna-second-brain vault to the current himmel template. |
| `obsidian-triage:luna-vitals-extract` | Use to backfill salus health series for one luna time-bucket — writes a per-bucket review artifact, never 50-Vitals/. |
| `obsidian-triage:roadmap-clips` | Use when the operator wants a cross-source roadmap from the luna vault — writes a 60-Maps/ note. Proposals only. |
| `obsidian-triage:telegram-clip` | Save Telegram text, links or forwards as general luna clips. Use when filing a Telegram message as a clip; feeding records go to grow-feed-log. |
| `obsidian-triage:vault-lint` | Use to lint a vault, run a health check, or find orphans and broken wikilinks. Report-only, any Obsidian vault. |
<!-- END GENERATED skills-obsidian-triage -->

The clipper-pipeline stages (harvest, triage, synthesize, archive) are slash **commands**, listed in [`commands-catalog.md`](commands-catalog.md), not SKILL.md-backed skills.

| Tool | What it does |
|------|-------------|
| `component-scan.mjs` | gh-API deep repo component scanner for `luna-ingest --deep`. Inventories skills/commands/agents/tools/plugin manifests; upserts a cross-repo-deduped `30-Resources/Components/` library. No clone — gh tree + raw reads only. |
| `telegram-clip.mjs` | Telegram → `Clippings/` ingestion entry point. Maps one message (text / bare URL / forward) to a Web-Clipper-shaped clip note so `harvest-clips` ingests it; classifies by URL host, preserves sender/ts/msg-id provenance, idempotent per message-id. Pure Node, no runtime deps (the test uses the vendored `js-yaml`). |
| `roadmap-aggregate.mjs` | Read-only cross-source roadmap-item aggregator for `roadmap-clips`. Scans daily-note action items, `_deferred.md` backlog, synthesis proposals, promotion candidates, and the component inventory; emits a JSON item inventory the skill clusters into a sequenced 60-Maps roadmap. Pure Node, no runtime deps. |
| `clip-lookup.mjs` (+ `clip-lookup-cli.mjs`, `is-thin-cli.mjs`) | Single source of truth for *"is this URL already harvested (and enriched) in the vault?"* — filesystem-only canonical-URL/status-id match plus a per-type `isThinClipBody` thinness predicate. `telegram-clip.mjs` (`alreadyFiledByUrl`) and `dedup-sweep.mjs` (`indexVault`) derive their URL key from it; `/read-link` and `harvest-clips` shell out to the CLIs. No vault → returns `null` (never throws), so callers degrade to live fetch. Pure Node, no runtime deps. |
| `follow-list-score.mjs` (+ `lib/follow-{roster,dossier,verify,screen,score}.mjs`) | Evidence-first X/Twitter follow-list scorer: pure-code `gather` (per-handle evidence dossier — corpus, account fetch via the spike-A fxtwitter endpoint, claim extraction/verification, injection screen), a manual `judge-prep` → Claude judge pass scored against `follow-judge-charter.md`, and pure-code `assemble` (deterministic composite/tier math + `follow-overrides.json` whitelist/exclude, writes `ai-x-follow-list.md` + `ai-x-follow-scores.md`). Judge pass is interactive/subagent only — never headless `claude -p`. See `marketplace/plugins/obsidian-triage/tools/README.md`. |

#### luna-correlate (`luna-correlate@himmel`)

**Tier:** ON-DEMAND — installed, disabled by default; `plugin-profile.sh enable luna-correlate`.
**What:** Offline health-factor correlation MCP. Correlates personal health series (sleep, HRV, resting HR) against public environmental factors (geomagnetic Kp, lunar phase, daylight hours) and a gated country-level grid fetcher for location factors (barometric pressure, pollen, PM2.5 air quality). Boundary B+C: only `factors.cache` touches the network; all joins and computations are offline. Outputs are candidate signals only — never a diagnosis, never causation.

**M3 operator-facing tool:** `signals.dashboard` — lag-swept (±3 days default), best-lag-per-pair, Benjamini-Hochberg FDR-controlled (q=0.1) analysis over device series × factors. Writes `dashboard.md` + `dashboard.json` to `LUNA_SIGNALS_DIR` (must be set; a salus vault's `60-Signals/` by convention).

**MCP tools:** `factors.cache` (network, gated), `series.load`, `correlate`, `signals.report`, `signals.dashboard` (all offline).
**Offline factors:** `kp` (GFZ Potsdam, CC BY 4.0), `lunar_phase` (astronomical formula, zero network), `daylight` (bbox-centroid latitude, zero network). Location factors (`pressure`, `pollen`, `aq`) via Open-Meteo, opt-in via `LUNA_REGION_BBOX`.
**Plugin path:** `marketplace/plugins/luna-correlate/`

#### himmel-ops (`himmel-ops@himmel`)

**Tier:** ALWAYS — installed + enabled on every himmel machine; one of the three harness-operational plugins `plugin-profile.sh disable` refuses.
**What:** Harness-meta operational skills for himmel.
**Skills:**

<!-- BEGIN GENERATED skills-himmel-ops -->
_Generated from `marketplace/plugins/himmel-ops/skills/*/SKILL.md` by `scripts/docs/gen-tooling-catalog.sh`. Edit those files, not this table._

| Skill | What it does |
|-------|--------------|
| `himmel-ops:docs-reviewer` | Review a docs PR against the operator's recorded docs remarks. Use when a PR changes README, site/ or docs/ pages. |
| `himmel-ops:effort-assess` | Estimate a ticket's or version's effort as a log-normal record. Use when sizing a ticket at dispatch or checking a version fits. |
| `himmel-ops:memory-compound` | Use when memory nears the first 200 lines or 25 KB, whichever comes first — compound it into qmd notes |
| `himmel-ops:minerva` | Idea to reviewed spec and plan: grill, brainstorm, critic, spec, plan. Use when asked to design, build or stress-test an idea before code. |
| `himmel-ops:pr-check` | Local code review of a non-himmel repo's branch through the himmel CR runbook. Use when an adopted repo needs /pr-check before its PR opens. |
| `himmel-ops:release-manager` | Rule version intake, reversion, discharge; status, burn-down, READY. Use when placing a ticket in a release or asking how a version stands. |
| `himmel-ops:stuck-playbook` | Use when a himmel guardrail blocks you. |
| `himmel-ops:ticket-standard` | Check a ticket draft has its seven sections, plan, done condition and proof. Use when about to file a Jira ticket. |
| `himmel-ops:vm` | Start, stop and snapshot test VMs, run the VM e2e, arm claude on one. Use when a check needs a test VM rather than the station. |
<!-- END GENERATED skills-himmel-ops -->

**Commands** (see also [commands-catalog.md](commands-catalog.md)):

<!-- BEGIN GENERATED commands-himmel-ops -->
_Generated from `marketplace/plugins/himmel-ops/commands/*.md` by `scripts/docs/gen-tooling-catalog.sh`. Edit those files, not this table._

| Command | Arguments | What it does |
|---------|-----------|--------------|
| `/chief` | `new\|next [--bucket <slug>] [--name <slug>] [--arm] [--dry-run] [--doc <path>] [--model <m>] [--project <dir>]` | Any repo; start or hand over a chief. |
| `/cloud-route` | `HIMMEL-<n> [HIMMEL-<n> ...]` | Pick tickets for the cloud lane. |
| `/fanout` | `[work items, one per line or a numbered list]` | Fan out work to lanes by type. |
| `/himmel-doctor` |  | Diagnose himmel harness health. |
| `/himmel-report` |  | Report a wrong himmel refusal or review point. |
| `/himmel-update-all` | `[--check] [--vault <path>] [--template-dir <path>]` | Update the himmel harness and the luna vault together. |
| `/himmel-update` |  | Update this himmel checkout. |
<!-- END GENERATED commands-himmel-ops -->

**Hooks:**

<!-- BEGIN GENERATED hooks-himmel-ops -->
_Generated from `marketplace/plugins/himmel-ops/hooks/hooks.json` by `scripts/docs/gen-tooling-catalog.sh`. Edit those files, not this table._

| Event | Matcher | Script | Mode |
|-------|---------|--------|------|
| PreToolUse | `Skill` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` |  |
| PreToolUse | `Skill` | `marketplace/plugins/himmel-ops/hooks/inject-minerva-critic.sh` |  |
| PreToolUse | `Bash` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| PreToolUse | `Bash` | `scripts/hooks/block-docker-privesc.sh` | optional |
| PreToolUse | `Bash` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| PreToolUse | `Bash` | `scripts/hooks/block-infra-destroy.sh` | optional |
| PreToolUse | `Bash` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| PreToolUse | `Bash` | `scripts/hooks/block-merged-pr-commit.sh` | optional |
| PreToolUse | `Bash` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| PreToolUse | `Bash` | `scripts/hooks/block-unresolved-cr-merge.sh` | optional |
| PreToolUse | `Bash\|mcp__.*` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | fail-closed when `HIMMEL_WORKER=1`, optional |
| PreToolUse | `Bash\|mcp__.*` | `scripts/hooks/block-worker-write-fence.sh` | fail-closed when `HIMMEL_WORKER=1`, optional |
| PreToolUse | `Bash` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| PreToolUse | `Bash` | `scripts/hooks/block-graphify-egress.sh` | optional |
| PreToolUse | `Bash` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| PreToolUse | `Bash` | `scripts/hooks/block-rogue-codex-exec.sh` | optional |
| PreToolUse | `Edit\|Write\|MultiEdit\|NotebookEdit\|Bash` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | fail-closed when `HIMMEL_LESSON_LOOP=1`, optional |
| PreToolUse | `Edit\|Write\|MultiEdit\|NotebookEdit\|Bash` | `scripts/hooks/block-lesson-enforcement-writes.sh` | fail-closed when `HIMMEL_LESSON_LOOP=1`, optional |
| PreToolUse | `Agent` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| PreToolUse | `Agent` | `scripts/hooks/guard-implementor-dispatch.sh` | optional |
| PreToolUse | `Agent` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | fail-closed when `HIMMEL_CONSOLE=1`, optional |
| PreToolUse | `Agent` | `scripts/hooks/guard-chief-dispatch.sh` | fail-closed when `HIMMEL_CONSOLE=1`, optional |
| PreToolUse | `Agent` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| PreToolUse | `Agent` | `scripts/hooks/guard-subagent-model.sh` | optional |
| PreToolUse | `Agent\|mcp__t3-code__delegate_task` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| PreToolUse | `Agent\|mcp__t3-code__delegate_task` | `scripts/hooks/guard-retask-channel.sh` | optional |
| PreToolUse | `Bash` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | fail-closed when `HIMMEL_CONSOLE=1`, optional |
| PreToolUse | `Bash` | `scripts/hooks/guard-chief-foreground.sh` | fail-closed when `HIMMEL_CONSOLE=1`, optional |
| PreToolUse | `Bash` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | fail-closed when `HIMMEL_CONSOLE=1`, optional |
| PreToolUse | `Bash` | `scripts/hooks/guard-chief-kill.sh` | fail-closed when `HIMMEL_CONSOLE=1`, optional |
| PreToolUse | `Bash\|mcp__.*[Aa][Gg][Ee][Nn][Tt][-_][Nn][Aa][Tt][Ii][Vv][Ee].*` | `marketplace/plugins/himmel-ops/hooks/block-agent-native-egress.sh` |  |
| PreToolUse | `Bash\|Edit\|Write\|MultiEdit\|NotebookEdit\|mcp__.*` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` |  |
| PreToolUse | `Bash\|Edit\|Write\|MultiEdit\|NotebookEdit\|mcp__.*` | `marketplace/plugins/himmel-ops/hooks/guard-judge-writes.sh` |  |
| PreToolUse | `Bash\|Edit\|Write\|MultiEdit\|NotebookEdit\|mcp__.*` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` |  |
| PreToolUse | `Bash\|Edit\|Write\|MultiEdit\|NotebookEdit\|mcp__.*` | `marketplace/plugins/himmel-ops/hooks/guard-rm-writes.sh` |  |
| PreToolUse | `Bash` | `marketplace/plugins/himmel-ops/hooks/block-busy-loop.sh` |  |
| PreToolUse | `Bash\|Grep\|mcp__.*qmd.*` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` |  |
| PreToolUse | `Bash\|Grep\|mcp__.*qmd.*` | `marketplace/plugins/himmel-ops/hooks/block-vault-sweep.sh` |  |
| PreToolUse | `WebFetch` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` |  |
| PreToolUse | `WebFetch` | `marketplace/plugins/himmel-ops/hooks/redirect-webfetch-walled-hosts.sh` |  |
| PreToolUse | `mcp__t3-code__t3_background_wait\|mcp__t3-code__t3_thread_send` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` |  |
| PreToolUse | `mcp__t3-code__t3_background_wait\|mcp__t3-code__t3_thread_send` | `marketplace/plugins/himmel-ops/hooks/steer-t3-tool-calls.sh` |  |
| PreToolUse | `WebSearch\|WebFetch` | `marketplace/plugins/himmel-ops/hooks/block-token-shaped-web-query.sh` |  |
| PreToolUse | `*` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | fail-closed when `HIMMEL_READINESS=1`, optional |
| PreToolUse | `*` | `scripts/hooks/guard-readiness-tools.sh` | fail-closed when `HIMMEL_READINESS=1`, optional |
| PreToolUse | `*` | `marketplace/plugins/himmel-ops/hooks/peer-taint-gate.sh` |  |
| SessionStart | `(all)` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| SessionStart | `(all)` | `scripts/hooks/inject-where-are-we.sh` | optional |
| SessionStart | `(all)` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| SessionStart | `(all)` | `scripts/hooks/inject-doc-freshness.sh` | optional |
| SessionStart | `(all)` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| SessionStart | `(all)` | `scripts/hooks/inject-worktree-nudge.sh` | optional |
| SessionStart | `(all)` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| SessionStart | `(all)` | `scripts/hooks/record-hook-integrity.sh` | optional |
| SessionStart | `(all)` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| SessionStart | `(all)` | `scripts/hooks/record-primary-baseline.sh` | optional |
| SessionStart | `(all)` | `marketplace/plugins/himmel-ops/hooks/peer-taint-resume.sh` |  |
| SessionStart | `(all)` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | fail-closed when `HIMMEL_READINESS=1`, optional |
| SessionStart | `(all)` | `scripts/hooks/readiness-session.sh` | fail-closed when `HIMMEL_READINESS=1`, optional |
| SessionEnd | `(all)` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| SessionEnd | `(all)` | `scripts/hooks/refresh-where-are-we-on-end.sh` | optional |
| SessionEnd | `(all)` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| SessionEnd | `(all)` | `scripts/hooks/jira-nudge-on-end.sh` | optional |
| SessionEnd | `(all)` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| SessionEnd | `(all)` | `scripts/hooks/telegram-session-end.sh` | optional |
| SessionEnd | `(all)` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | fail-closed when `HIMMEL_READINESS=1`, optional |
| SessionEnd | `(all)` | `scripts/hooks/readiness-session.sh` | fail-closed when `HIMMEL_READINESS=1`, optional |
| Notification | `(all)` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| Notification | `(all)` | `scripts/hooks/telegram-notification.sh` | optional |
| PostToolUse | `*` | `marketplace/plugins/himmel-ops/hooks/peer-taint-mark.sh` |  |
| PostToolUse | `*` | `marketplace/plugins/himmel-ops/hooks/phi-read-mark.sh` |  |
| PostToolUse | `Agent\|mcp__t3-code__delegate_task` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` | optional |
| PostToolUse | `Agent\|mcp__t3-code__delegate_task` | `scripts/hooks/guard-retask-channel.sh` | optional |
| PostToolUseFailure | `*` | `marketplace/plugins/himmel-ops/hooks/peer-taint-mark.sh` |  |
| PostToolUseFailure | `*` | `marketplace/plugins/himmel-ops/hooks/phi-read-mark.sh` |  |
| PostToolUseFailure | `Bash` | `marketplace/plugins/himmel-ops/hooks/lib/himmel-scope.sh` |  |
| PostToolUseFailure | `Bash` | `marketplace/plugins/himmel-ops/hooks/suggest-missing-path.sh` |  |
<!-- END GENERATED hooks-himmel-ops -->

**Minerva hook:** `inject-minerva-critic.sh` (the PreToolUse `Skill` hook in the table above) injects the minerva critic loop when `lean-skills:brainstorming`/`lean-skills:writing-plans` fires without `/minerva`, and routes `lean-skills:grilling` into minerva Stage 1a. The match is namespace-agnostic (substring on `brainstorming`/`writing-plans`), so retained `superpowers:` aliases still trigger it. Warn-only, fail-open; kill switch `MINERVA_HOOK_DISABLE=1`.
**Plugin path:** `marketplace/plugins/himmel-ops/`

---

## Project skills and agents (`.claude/skills/`, `.claude/agents/`)

`unslop`, `no-comments`, `technical-writing`, `test-audit` and `writing-for-agents`
(skills) and `brief-drafter`, `comment-sicko`, `edit-runner`, `judge`,
`judge-ro`, `page-reviewer` and `ticket-auditor` (agents) are project-scoped by design: they load
only in a session opened in this repo and are not entries in
`marketplace/.claude-plugin/marketplace.json`. A profile can only select a
plugin, so a skill that a profile must enable moves into a plugin instead
(as `domain-modeling` did).

### writing-for-agents (`.claude/skills/writing-for-agents/`)

**What:** Vendored `mattpocock/skills` skill (MIT, pinned `49dd158d1076134a641b33efb035946536778336`) on cutting and tightening agent-facing docs. User-invoked (`disable-model-invocation`), 0 listing tokens. POC use: `/writing-for-agents find ways to cull my global steering files`, read-only, proposal only. Complements `claude-md-audit` (rubric check of a changed CLAUDE.md) and `prose-audit` (mechanical prose to script); neither culls sediment or no-ops across the steering set. `scripts/cleanup/steering-cull-cadence.sh` runs it weekly, read-only, once armed ([cadences.md](cadences.md)).

---

## Hooks

Defined in `~/.claude/settings.json`. Run as shell commands at specific Claude Code lifecycle events.

### PreToolUse — RTK hook (via guard wrapper)

```
bash "<himmel>/scripts/hooks/rtk-hook-guard.sh"
```
Runs before every `Bash` tool call. Delegates to `rtk hook claude`, which
rewrites commands transparently for token savings — EXCEPT `find` commands
carrying compound predicates (`-not`/`-exec`/`-o`/`!`/parens): those pass
through unrewritten because `rtk find` rejects them at runtime.

---

## himmel-doctor (`scripts/himmel-doctor.sh`)

The `/himmel-doctor` diagnostic. Read-only except `--fix`. Checks (a subset —
`scripts/himmel-doctor.sh` is the source of truth for the full check set, where C28 is retired and ids are not renumbered): C1-guardrail
user-level guardrail-hook node path (+ `--fix` re-bake; the old C1-node check was
retired earlier and the ids were NOT renumbered), C2 shadowed claude-obsidian, C3 dirty
single-writer luna vault, C4 Bitbucket-remote-where-`gh`-fails, C5 repo not in the
handover registry, C6 PATH-fragile bare-interpreter MCP servers (uvx/bun — same
GUI-launch failure class as the node hook), C7 lingering merged-PR worktrees, C8
stale pipeline-cadence runners, C9 auto-arm scheduler backend (reads
`scripts/lib/scheduler-backend.sh`; never sudos), C129 periodic state-store freshness
(`scripts/lib/state-health-registry.tsv`: FAIL when a store is past its limit or its writer's last run failed),

**Cadence runner format twins are platform-specific:**
`cadence_runner_stamp` (`scripts/lib/cadence-format.sh`, shared by C8 above and
`himmel-update`'s post-pull STALE nudge) reads only the runner extension the
CURRENT platform actually executes — `.sh` on Linux/macOS; the `.bat` twin is a
leftover of the dropped Windows support and is never read. A cadence copied between stations leaves a dormant,
never-regenerated twin on whichever platform doesn't arm it; that twin is
invisible to the staleness probe on purpose, so it can never pin a false-stale
floor on the platform that actually runs the cadence.

Prints a severity-grouped report (FAIL/WARN/INFO); `--file-issue
[--repo owner/name]` files ONE deduped consolidated public GitHub issue (resolves
the repo from `--repo` → `$HIMMEL_DOCTOR_ISSUE_REPO` → github origin). Exit 1 on any
FAIL. Tests: `scripts/test-himmel-doctor{,-b,-c}.sh` (three parts sharing `scripts/tests/testlib-himmel-doctor.sh`), `scripts/lib/test-{resolve,run}-node.sh`.

---

## Memory-capture audit (`scripts/memory/audit-memory-capture.sh`)

Decoupled, standalone detector for the auto-memory capture discipline (Task 5) — it deliberately does NOT ride the memory-compound cadence (compound now runs weeks-to-months apart, so a detector riding it would grow its own latency in proportion to the design working). Reads the deny/write log appended by `scripts/hooks/guard-memory-capture.sh` (`MEMORY_CAPTURE_LOG`, default `$MEMDIR/.capture-log.jsonl`). Checks: **orphaned denies** — a fact the hook denied and the model never re-landed in the substrate (windowed to a trailing epoch window via `MEMORY_AUDIT_WINDOW_DAYS` so a reworded/re-landed fact stops ringing once its deny ages out; WARNs rather than silently reporting clean when denies exist but the substrate is unresolvable — LUNA_VAULT_PATH → `<home>/Documents/luna` fallback, P2-13/P2-14); **unreachable topic files** — a topic file not reachable from `MEMORY.md` by links through any store file, so a hub's sub-files count as reachable (Rev2: topic files ARE the design, so the old ">2 topic files = drift" check is inverted); **line-count tripwire** (net pointer-line growth in-window); **index budget + over-length-line discipline**; and a best-effort **qmd `luna` collection-freshness** check (skips cleanly when qmd is absent or `MEMORY_AUDIT_SKIP_QMD=1`). Exit 0 clean / 1 findings / 2 cannot run (a missing memory dir included); bash 3.2-safe, no `date -d`. Tests: `scripts/memory/test-audit-memory-capture.sh`.

Two modes serve the memory-compound pass (the store is `$MEMDIR`, else the per-project dir derived by `scripts/lib/memory-slug.sh`, the one shared slug rule):

- `--structure` runs the structure checks instead of the capture ones: over-cap topic files (8192 B), files unreachable from `MEMORY.md`, dead `[title](file.md)` links and dead `[[wikilinks]]` (counted per occurrence, links and wikilinks inside code spans and fences ignored; the counts match the P0 baseline link script), the load limit (first 200 lines or 25 KB, 60 pointer lines), a stale-file WARN, and a one-line summary. It exits 2 when dead wikilinks exist and the vault is unresolvable.
- `--lost-lines <snapshot-dir>` prints every non-blank, non-frontmatter line of the snapshot that no current file holds (a line that only moved prints nothing), count on stderr; exit 1 if any, 2 when the snapshot dir is missing. With `--explained <file>` (one `<exact lost line> :: <reason, where the fact now lives>` per entry, split at the last ` :: `; an entry with no reason explains nothing; a missing or empty-named file exits 2) it prints only the unexplained lines and exits 0 when every lost line is explained. Without `--explained` the output and exit codes are unchanged. `--explained` without `--lost-lines` exits 2. Both `--lost-lines` and `--structure` strip a trailing CR before comparing.

`scripts/memory/memory-snapshot.sh` backs a compaction pass with a rollback that never clobbers another writer: `take <dir>` copies every top-level store file (not `.capture-log.jsonl`) with a sha256 manifest; `verify <dir>` prints one line per changed, added or deleted file (exit 1 if any); `restore <before-dir> --expect <checkpoint-dir>` restores the files the pass changed, moves the files it added to `<before-dir>.removed-<UTC ts>/` (never deletes), leaves any file another writer touched since the checkpoint as a printed conflict (exit 1), and lists files added since the checkpoint. Hashing goes through `scripts/lib/sha256-bin.sh`. Tests: `scripts/memory/test-memory-snapshot.sh`.

---

## Tool-call census (`scripts/observability/tool-call-census.sh`)

Answers the operator's named observability blind spot — per-session tool-call and error volume — without any live instrumentation, because session transcripts already record every `tool_use` and every `tool_result`. Reads `~/.claude/projects/<slug>/**/*.jsonl` (`--projects-dir` / `CLAUDE_PROJECTS_DIR` override) — including the nested `<session-id>/subagents/agent-*.jsonl` transcripts newer Claude Code writes, whose tool calls are attributed to the spawning project, not to a phantom `subagents` one — windowed by transcript mtime (`--since`, default `24h`) and optionally scoped to one project (`--project <slug>`), and merges one JSON line per session into `~/.himmel/tool-call-census.jsonl` (`--out` / `HIMMEL_TOOL_CENSUS`): `{session_id, project, started_at, ended_at, tool_calls:{<tool>:{calls,errors}}, total_calls, total_errors, denials:{<class>:n}}`. MCP tools keep their namespaced names (`mcp__qmd__query`), so per-server health falls out of the same map. Rows are keyed by `session_id` and **replaced** on re-run, so a session that was still growing when last scanned is refreshed rather than duplicated. The merge is single-writer — it claims `<out>.lock` by atomic `mkdir` and refuses (rc 2) rather than racing a concurrent run — and prunes rows past a 14-day retention window (`HIMMEL_TOOL_CENSUS_RETAIN_DAYS`) so the file the exporter re-parses every scrape stays bounded. Denial classes are a first-line prefix/keyword classifier over the error text — the hook name for a `PreToolUse:… hook error:` result, plus `auto-mode-classifier`, `user-rejected`, and `hook-unclassified`; a plain tool failure counts as an error, never as a denial. Pure reader: no transcript writes, no network, no process control. Lean-invoke (no cadence wired yet). The flow exporter reads the census file passively and exposes `himmel_tool_calls_total{tool,project}`, `himmel_tool_errors_total{tool,project}`, and `himmel_tool_denials_total{class,project}` folded over the last 24h — window-folded counters with the same reset caveat as `flow_run_outcome_total` — plus the distinct-session gauges `himmel_tool_denial_sessions{guard,project}`, `himmel_tool_denial_max_per_session{guard,project}` and `himmel_tool_sessions{project}` that say what share of sessions each guard denied. Tests: `scripts/observability/test-tool-call-census.sh` (synthetic transcripts only) plus the census cases in `scripts/observability/flow-exporter.test.ts`.

---

## fetch-url (`scripts/web/fetch-url.sh`)

`bash scripts/web/fetch-url.sh '<url>'` fetches a pasted link as text. Hosts in
`scripts/web/walled-hosts.conf` (x.com, twitter.com, mobile.twitter.com,
instagram.com, reddit.com, redd.it — the file's one line) go through Scrapling's stealth fetcher
(`~/.himmel/scrapling-venv`, no cookies, never a Chrome profile): X prints
author, handle, date, each post's text in order and media URLs; Instagram prints
the `og:` tags; Reddit prints the thread's rendered text (cookieless). Any other host is a plain GET rendered to text. Exit: 0 ok, 2
usage, 3 scrapling missing (install hint on stderr), 4 fetch failed (status on
stderr). Companion PreToolUse hook `scripts/hooks/redirect-webfetch-walled-hosts.sh`
(matcher `WebFetch`) denies WebFetch on a walled host and prints that exact
command; fail-open, bypass `HIMMEL_WEBFETCH_WALLED_OK=1` in the launching shell.
Suites: `scripts/web/test-fetch-url.sh`,
`scripts/hooks/test-redirect-webfetch-walled-hosts.sh`. Codex has no WebFetch
tool, so `.codex/hooks.json` carries no twin.

## research path (`scripts/web/research/research_path.py`)

Pieces of the research path: a relevance floor (the
primary entity must appear in a result's title or snippet), a search ladder
whose header names the rung that answered (rungs are injected callables, never
a silent fall-through), a dated-in-window check with a dated-share report (an
unknown date stays unknown, never in-window), and the keyless Reddit lane:
`reddit_rung(query, fetch_html, fetch_json)` discovers threads through the
www.reddit.com site search, enriches the top ones from the shreddit thread page
(score, comment count, top comments) and backfills scores from Arctic Shift.
The rung is bound to the operator's own query and refuses any other
(`docs/internals/egress-matrix.md`, "Reviewed outside the matrix"). Only
`fetch_reddit_html` (Scrapling, venv from `fetch-url.sh`) and `fetch_arctic_json`
touch the network, each pinned to one host. One entry function,
`research(query, entity, rungs, now, days=30)`. Lean-invoke: no CLI or skill wiring until the research-path
decision picks one. Suite: `scripts/web/research/test-research-path.sh`, which
runs `scripts/web/research/test_research_path.py`.

## worker-pr-open (`scripts/lanes/worker-pr-open.sh`)

Fixed-literal PR-publish utility: `worker-pr-open.sh <title-file> <body-file>
[--base <branch>]` reads title/body from files and opens or updates a PR
through the forge seam (`forge_pr_find_open` / `forge_pr_create` /
`forge_pr_set_body` in `scripts/lib/forge.sh`) — idempotent (updates an
existing open PR's body instead of opening a second one), refuses on `main`,
with no upstream, or with an empty body file, and prints exactly one line on
success: `PR <number> <url> <head-sha>`. The point:
a worker's Bash command is always this same short two-file-path literal no
matter what the PR body says, so the body text — the thing the auto-mode
classifier reacts to — never appears in the command a worker
types; it only ever reaches `gh`/`bb` as an argv element of the child process
the forge seam execs. No retry logic (that's the stuck-playbook's job). Tests:
`scripts/lanes/test-worker-pr-open.sh` (hermetic — a `GH_CMD` stub records argv
to a file; asserts the body reaches `gh` only via `--body`, never via the
utility's own two-file-path invocation).

---

## auto-arm scheduler backend (`scripts/lib/scheduler-backend.sh`)

Pure, sourceable, bash-3.2-safe detection/remediation lib whose status mirrors
what `arm-resume.sh` actually selects (linux=`at`+atd else crontab,
macos=crontab) so the usage-cap auto-resume can't silently no-op on a
missing/dead backend. `scheduler_backend_os` / `_status` (`ok|ok-cron|disabled|
missing`) / `_remediation`. Consumed by `/himmel-doctor` C9 and the installers.
Enable lives in installers (needs sudo): `ubuntu.sh` installs+enables `at`/atd;
**`scripts/machine-setup/macos.sh`** (ALPHA, unvalidated — adopters validate +
file issues) wires the statusline + auto-arm hook + verifies crontab, reusing the
idempotent `scripts/lib/register-auto-arm-hook.sh`. Tests:
`scripts/lib/test-scheduler-backend.sh`, `scripts/machine-setup/test-macos.sh`,
`scripts/lib/test-register-auto-arm-hook.sh`, macOS cases in `scripts/handover/test-arm-resume.sh`.

---

## Shared home/vault resolution (`scripts/lib/resolve-user-home.sh`)

Sourced-only, bash-3.2-safe lib exporting `resolve_user_home` (the user home:
`$HOME`, then `/tmp` as the last resort; a `USERPROFILE` branch left from the
dropped Windows support, never fires on Linux or macOS) and `default_vault` (honors `LUNA_VAULT_PATH` first — the path
`adopt.sh` persists and `himmel-doctor` probes — else `<home>/Documents/luna`
via the resolver above; an explicit `--vault` always overrides at the caller).
Extracted **verbatim** from `scripts/luna/pipeline-cadence.sh` (Stage 1 PR-A, spec A16), which now sources it instead of carrying its own
copy. Stage 1 converted **only** `pipeline-cadence.sh`; the remaining
byte-identical copies scattered across other cadence scripts (e.g.
`cadence-format.sh`'s `cadence_user_home()`) are tracked as a known follow-up,
which also found 3 call sites resolving `$HOME` **before** `USERPROFILE` —
the inverse, and wrong, order — so that follow-up is an audit-then-convert
pass, never a blind find-and-replace.

---

## claude-statusline (vendored)

**Vendored in himmel:** `scripts/statusline/` (`scripts/statusline/bin/statusline.sh`, `test/`, `LICENSE`, `README.md`, provenance in `VENDORED.md`).
**Config:** `~/.claude/settings.json` → `statusLine.command` now points at the hud node renderer (`node "<himmel-path>/marketplace/plugins/claude-hud/dist/index.js"`, wired by `scripts/lib/wire-statusline.sh`; env gate `CLAUDE_HUD_ALLOW_EXTRA_CMD=1`; hud config dropped at `~/.claude/plugins/claude-hud/config.json`). `marketplace/plugins/claude-hud/config/himmel-config.json` sets `display.showPromptCache: true` and `display.promptCacheTtlSeconds: 3600` so the hud shows a `Cache ⏱ <until HH:MM>` wall-clock expiry line (a transcript-detected tier still wins over the configured fallback). The bash wrapper `<himmel-path>/scripts/where-are-we/statusline.sh` is retained as the **opt-in rollback fallback** — repoint to it with `bash scripts/lib/unwire-statusline.sh <settings-json-path> <himmel-path>`, restore the hud with `bash scripts/lib/wire-statusline.sh <settings-json-path> <himmel-path>` — no manifest item installs it (finding: no generic per-item install switch exists in the manifest, would need per-feature hand-wiring like the graphify one; a follow-up is planned); it composes this vendored `scripts/statusline/bin/statusline.sh` + a where-are-we line — active handover + epic progression; the segment is default-ON — opt out with an explicit falsy `HIMMEL_WHERE_ARE_WE` (`0|false|off|no`); no external clone.
**What:** Bash script receiving Claude Code session JSON via stdin, outputs formatted status bar.

Displays: model, context %, git branch, rate-limit bars (current/weekly/extra), cache TTL countdown, per-session and all-sessions cache read/write/hit/savings. The hud renderer above only has the cache-expiry line so far — the read/write/hit-rate/net/cost lines stay bash-bar-only (opt-in/rollback) until a planned follow-up ports them.

**Source fork:** `yotamleo/claude-statusline` — **ARCHIVED**; superseded as the renderer by the vendored claude-hud fork (see the claude-hud entry). The bar (`scripts/statusline/bin/statusline.sh`) is retained in-tree as the rollback fallback but is no longer wired or re-vendored, so the fork-sync path is closed.
**Patch applied:** cache-metrics patch (record kept in the state repo `specs/decisions/`)
**Upstream:** `nilbuild/claude-statusline` (fork now archived; no PR path)

---

## /no-comments + comment-sicko (vendored)

`.claude/skills/no-comments/` (`SKILL.md`, `LICENSE`) and `.claude/agents/comment-sicko.md`: the comment-prune tool. `/no-comments [scope]` spawns the `comment-sicko` reviewer, which deletes comments outside a short keep list (license headers, external-forced behaviour, public API docs, constraint links) and flags our-code surprises as `MUST KILL`. Vendored from `cursor/plugins` pstack at `1e5c90a4b6f249917bd21fe361b3a2a7deb741b8` (MIT, Lauren Tan); deviations are listed in each file's header. `disable-model-invocation`, so it runs only when typed.

---

<a id="claude-glm"></a>
<a id="claude-glm-scriptsclaude-glm"></a>

## Opt-in role kits (from the research)

Kits are plugin profiles that stack on base and compose per task with
`--profile a,b`, e.g. `--profile worker-impl,code`. No other
profile enables a kit member. Keyed items are tracked separately. This is the
code kit; the content/research and ops kits follow separately.

<!-- BEGIN GENERATED kit-profiles -->
_Generated from `scripts/lanes/plugin-profiles.json` by `scripts/docs/gen-tooling-catalog.sh`. Edit those files, not this table._

| Profile | Members | Notes (the registry's own comment) |
|---------|---------|------------------------------------|
| `code` | `typescript-lsp@claude-plugins-official`, `pyright-lsp@claude-plugins-official`, `code-simplifier@claude-plugins-official` | opt-in code kit (resource-map): language servers (typescript-lsp, pyright-lsp: the server binary must exist on the machine) plus code-simplifier, ~0.2k listing in all. Stacks on base only. Compose per task with `--profile worker-impl,code`. The CLIs of this kit (ast-grep, shfmt, bats) are not plugins: scripts/machine-setup/install-code-kit-clis.sh. No other profile enables these. |
| `code-ui` | `playwright@claude-plugins-official` | opt-in code kit, UI add-on: the playwright MCP (est 3-5k of tool schemas, unmeasured) is the one meaningful delta of the kit, so it is its own profile rather than part of `code`. Compose with `--profile lane-impl,code-ui` for browser-driven e2e. |
<!-- END GENERATED kit-profiles -->

CLI tools of the code kit (0 listing tokens, not plugins), installed by
`scripts/machine-setup/install-code-kit-clis.sh` (`--dry-run` to preview):

| Tool | Install | Drift row (`scripts/upstreams.json`) |
|------|---------|--------------------------------------|
| `ast-grep` 0.50.0 (structural search/rewrite, MIT) | npm `@ast-grep/cli`, pinned | `ast-grep`, `tag_release` base, auto-bumpable via `version_pin` |
| `shfmt` (shell formatter) | system package manager | `shfmt`, probe, report-only |
| `bats` (bash test runner) | system package manager | `bats`, probe, report-only |

The plugin members are already tracked: `claude-plugins-official` is a
dynamically discovered marketplace in the drift report, so they need no
`upstreams.json` row of their own.

---

<a id="lane-plugin-profiles"></a>

## Lane plugin profiles (`scripts/lanes/plugin-profiles.{json,mjs}`)

**What:** Named plugin profiles injected per-dispatch so a lane worker runs a
**lean** plugin set while the operator's own `~/.claude` stays full. A lane worker
resolves its plugin surface from the operator's config — the claudex lane runs
against a seeded `$HOME/.claude-codex` **mirror** of `~/.claude`
([claude-codex](#claude-codex) below) — so it would otherwise
inherit the operator's entire (full) plugin catalog: duplicated plugin context +
duplicate MCP invocations on every worker, without live-mutating the
operator's primary config. The fix is **lever-b**: resolve a profile to an
`enabledPlugins` map and inject it as `claude --settings '{"enabledPlugins":{…}}'`
(highest non-managed precedence, overrides the inherited/mirrored profile without
changing which config dir loads, so hooks are unaffected).

**Registry (`plugin-profiles.json`):**
- `floor` — the inviolable operational set present in every INJECTED profile:
  `handover@himmel`, `himmel-ops@himmel`, `qmd@himmel`
  (a lane that can't dispatch/search/handover is broken). `operator` is the
  exception — it's a `null` sentinel that injects nothing at all, so the floor
  doesn't apply to it. `codex@openai-codex` is deliberately NOT in the floor
  — it stays catalogued and enabled for the `user` profile, but
  every `lane-*` worker disables it: lane workers reach codex through provider
  env overrides, so the plugin only added a redundant, unreaped app-server
  process stack.
- `catalog` — the known plugin universe; the resolver sets `false` for anything a
  profile doesn't enable, so the injected map is **complete** (correct whether
  Claude Code merges or replaces `enabledPlugins`). Beyond the catalog the
  resolver also sets `false` for every id in `opts.installed` — the caller's LIVE
  plugin universe — so a newly-installed plugin absent from `catalog` is still
  disabled on a lane whose caller passes that set (the spawn scripts do, via
  `readEnabledPluginIds`). Two exceptions:
  - **The claudex lane does not fully close this** (KNOWN GAP):
    `readEnabledPluginIds` reads the dispatcher's ambient config dir, but a
    claudex worker's effective user scope is `~/.claude-codex` (the launcher owns
    and seeds it AFTER the resolve). A plugin enabled only there, and absent from
    `catalog`, is missing from `opts.installed` and can stay enabled in an
    unattended worker.
  - A CATALOG-ONLY caller (one passing no `opts.installed`) retains the gap:
    there, an id absent from `catalog` goes unmentioned and inherits its enabled
    state until added (the same staleness class).
- `profiles` — `operator` (`null` sentinel: full `~/.claude`, never injected),
  `user` (adopter set), `lane-impl` (impl workers: floor +
  `lean-skills`), `lane-review` (automated review-only, same lean set),
  `lane-content` (impl + `obsidian-triage`), `telegram`
  (the Telegram bridge's lean set + `mcpServers: ["qmd"]`
  allowlist — see [lane-calibration.md](internals/lane-calibration.md#plugin-profiles-lane-impl-is-not-the-chief-profile)),
  plus the worker, chief, judge and kit profiles (`worker-*`, `chief`,
  `chief-relay`, `console-judge`, `release-manager`, `readiness`, `bare`,
  `code`, `code-ui`, `design*`); `--list` prints them all.

**Resolver (`plugin-profiles.mjs`):** `resolveProfile(registry, name, {addPlugins,
installed})` → `null` for `operator`, else `{enabledPlugins:{…}}`; the floor is
forced `true` last (nothing can drop it); unknown name / malformed overlay id /
overlay id absent from the catalog / `operator`+overlay all throw.
`resolveProfileByName(name, opts)` is the file-reading convenience the spawn
scripts + CLI use — it loads the registry, **validates it and fails closed**, then
delegates. `opts.installed` widens the deny-by-default baseline beyond the static
catalog with the caller's LIVE plugin universe (`readEnabledPluginIds(home, cwd,
configDir)` — the child's effective config dir plus every ancestor
`.claude/settings{,.local}.json` from `cwd` to the filesystem root; absent layer =
no opinion, unparseable layer = fail closed). CLI:
`node scripts/lanes/plugin-profiles.mjs <profile> [--add-plugins a@m,b@m]` prints
the `--settings` JSON; `--validate` checks the floor/catalog invariants;
`--list` lists profiles.

**Dispatch flags (`spawn-claudex`):** it injects the resolved
profile by default (`lane-impl`); override with `--profile <name>` and layer a
per-dispatch overlay with `--add-plugins a@m,b@m` (repeatable; e.g. an obsidian
task on the impl lane adds `claude-obsidian@himmel` for that one dispatch). An
unknown profile / bad overlay id is a clean usage refusal (exit 2) before any
worktree side-effect. spawn-claudex dispatches through `claude-codex`, which
already screens + forwards `--settings`.

**Measured delta (`claude plugin details`, 2026-07-16 operator machine):**
`lane-impl` drops **~5,058 always-on tok/session** vs the operator's full
profile — dominated by `obsidian-triage` (~3,671), `superpowers` (~715),
`hookify` (~292), `coderabbit` (~205), `claude-md-management` (~175) — paid per
worker, per session, so it multiplies across a fan-out.

**Acceptance:** `node --test scripts/lanes/tests/plugin-profiles.test.mjs`
(resolver invariants: floor always on, complete map, overlay, operator→null,
registry validation) + the `--settings` cases in the spawn/launcher suites.

---

<a id="claude-codex"></a>

## claude-codex (`scripts/claude-codex`)

**What:** Thin launcher that runs Claude Code as the harness over the codex
subscription through a self-hosted CLIProxyAPI Anthropic-compatible proxy: the
claudex pattern from the theo/t3.gg recipe. It keeps himmel's full Claude Code
harness (skills, hooks, guardrails, worktrees) while spending the codex weekly
subscription usage budget, and opens mixed subagent lanes that the plain codex CLI harness does not.

**Env table:**

| Var | Value |
|---|---|
| `CODEX_PROXY_BASE_URL` | `http://127.0.0.1:8317` by default |
| `CODEX_MODEL` | `gpt-6.2-sol` by default |
| `CODEX_HAIKU` | `$CODEX_MODEL` by default |
| `CODEX_SUBAGENT_MODEL` | `$CODEX_MODEL` by default |
| `CODEX_CONTEXT_WINDOW` | `272000` by default → `CLAUDE_CODE_AUTO_COMPACT_WINDOW`. This sets the compaction window explicitly for Codex models outside Claude Code’s catalog. For larger windows, verify the model and proxy limits before overriding it. |
| `CLIPROXY_API_KEY` | Must match an `api-keys` entry in `~/.cli-proxy-api/config.yaml` |
| `CLAUDE_CONFIG_DIR` | `$HOME/.claude-codex` |

**Sonnet classifier (default).** The auto-mode
classifier's Sonnet alias (`ANTHROPIC_DEFAULT_SONNET_MODEL`) now defaults to
`claude-sonnet-5` when the proxy serves it (cli-proxy-api's claude provider, OAuth
login `-claude-login`; never OpenRouter). When the default is not served the
launcher prints one `WARNING` line naming the fallback and continues on the
gateway classifier (`$CODEX_MODEL`); it never runs with no classifier
(`CLAUDE_CODE_AUTO_MODE_SERVER=0` stays). `CLAUDEX_CLASSIFIER_MODEL=gateway` (or
`--classifier-model gateway`) opts out
explicitly and silently. `--classifier-model <alias>` /
`CLAUDEX_CLASSIFIER_MODEL=<alias>` pick another alias the proxy serves
(`claude-sonnet-5-5` is refused: the client logs that it cannot serve as the
classifier and substitutes `claude-sonnet-5`). The main, Haiku, Opus and subagent
models and the seeded claudex `permissions.deny` rules are unchanged. An
explicit alias refuses to start (exit 2) when it is not in the proxy's
`/v1/models`. Side effect: `/model sonnet` and a subagent asking for "sonnet"
also hit the Claude alias. VM sweep (cli-proxy-api 7.3.15, claude 2.1.263): the
classifier really evaluates (`classifier_request_started … stage=xml_s1/xml_s2`,
no fail-closed "could not evaluate"); 4 of 4 classifier-judged destructive
commands denied; 18 of 20 benign allowed (about 10% over-block on script
execution, flaky); deny latency 3-9 s for s1, up to 28 s for s2; about USD 0.086
per classifier call when billed by API.

The deny rules, not the classifier, are what stop destructive git: in the probe the classifier alone allowed a force push to main, and the seeded rules are injected only when the user settings file exists.

**Guard files:** the lane uses `~/.config/claude-codex/phi-roots` and
`~/.config/claude-codex/egress-denylist`, plus the launch-cwd `.salus` marker.
A PHI-marked workspace is refused with no override; denylisted workspaces require
`--force` and warn that content will be sent to OpenAI via the local
proxy.

**Seeding:** an isolated
`$HOME/.claude-codex` config dir is seeded from `~/.claude`, sanitized to strip
model and `env.ANTHROPIC_*`, refreshed by the shared `CLAUDE_LANE_*` reseed and
lock knobs, and never copies credentials or history.

**Prerequisite:** the CLIProxyAPI binary is **not on PATH** — it's installed to
`~/.cli-proxy-api/cli-proxy-api`
and driven through the per-host bring-up script, never invoked bare.
`bash scripts/setup/cli-proxy-lane.sh --install` (downloads the pinned release,
writes `~/.cli-proxy-api/config.yaml` with `host: "127.0.0.1"` — the default
empty host binds ALL interfaces, which would LAN-expose the OAuth-wrapped
endpoint — and `port: 8317`), then `--login` (device-code OAuth, no local browser
needed) and `--register` (a `systemctl --user` unit, starts it now).
An `api-keys` entry in `config.yaml` must match `CLIPROXY_API_KEY`.
Full per-host checksheet + re-login recovery (device-flow re-auth when the
codex token invalidates): [`docs/setup/cli-proxy-lane.md`](setup/cli-proxy-lane.md).
This is subscription OAuth re-exposure; the ToS-risk posture is
operator-accepted.

**Coexistence:** plain `claude` (Anthropic subscription, `~/.claude`, native
OAuth) and `claude-codex` run side by side, even concurrently, because the lane's
env applies only to its own invocation and its config dir (`~/.claude-codex`),
guard dir, and seed lock are fully per-lane. Nothing in the codex lane touches
the stock Claude Code install.

**Effort mapping (verified 2026-07-14).** The launcher pins
`CLAUDE_CODE_ALWAYS_ENABLE_EFFORT=1`; Claude Code emits the effort as top-level
`output_config.effort` in the `/v1/messages` body, and CLIProxyAPI forwards it
**verbatim** as the codex thinking level — no clamping, no proxy-side default
override, so a per-dispatch effort **downgrade does reach `gpt-6.1-sol`** (proxy
`apply.go` debug lines: `original config from request` == `processed config to
apply`, `mode=level level=<X>`).

| `CLAUDE_CODE_EFFORT_LEVEL` | Level sent to `gpt-6.2-sol` |
|---|---|
| _(unset — the lane default)_ | **`xhigh`** (the launcher pins `CLAUDE_CODE_EFFORT_LEVEL=xhigh` when unset; a truly bare invocation that bypasses the launcher lands on Claude Code's own implicit `xhigh` too) |
| `low` / `medium` / `high` / `xhigh` | `low` / `medium` / `high` / `xhigh` |
| `max` | `max` (accepted upstream — see caveat) |
| `ultra`, or any unrecognized value | **`xhigh`** — silently falls back to Claude Code's own implicit default |

- **`ultra` is unreachable from the Claude Code side.** The effort enum tops out
  at `max`; the literal `ultra` is never forwarded — Claude Code ignores any
  unrecognized value and falls back to its own implicit default (`xhigh`), not
  the launcher's `xhigh` pin (which only fires when the var is fully unset). No
  `CLAUDE_CODE_EFFORT_LEVEL` value produces `level=ultra` to codex, so **no
  launcher guard against `ultra` is needed** (Claude Code itself refuses it).
- **`max` is the real ultra-risk vector.** It IS reachable and forwarded
  verbatim; codex returns `200`, but what juice codex resolves `max` to is *not*
  observable in the proxy log (which shows only what is sent, not codex's
  internal resolution). Because OpenAI's documented `reasoning_effort` ceiling is
  `xhigh` and theo's post-mortem warns the top juice ("ultra") is buggy, treat
  `max` as unverified/avoid — the operating ladder caps explicit
  effort at `xhigh`.
- **The implicit default is `xhigh`** (theo's "rare" tier) — higher than his
  recommended medium/high default; himmel keeps `xhigh` as the claudex
  default for `gpt-6.2-sol` and the launcher pins it explicitly.

_Method: one bounded `claude -p` turn per tier through the live proxy with
`debug: true` + `logging-to-file: true` added to `~/.cli-proxy-api/config.yaml`
(hot-reloaded via the proxy's config watcher, reverted immediately after);
levels read from the proxy `main.log` `apply.go` lines. Feeds the
per-lane effort/tier calibration._

**Operating rules (from theo's codex token-burn post-mortem).** The lane
spends the codex weekly subscription usage budget, so those token-burn mechanics apply. These are
encoded where the lane runs (the launcher default + `lanes.json`), not just as
vault prose; the full mechanics live in luna
`30-Resources/Tech/CLIProxyAPI.md`.

- **Effort ladder — default `xhigh`, `low` first for mechanical
  chunks, never `ultra`/`max`.** The launcher pins `CLAUDE_CODE_EFFORT_LEVEL=xhigh`
  when unset (it was `medium` while implementation was offloaded to the codex lanes
  to spare the Claude weekly bank, until claudex became a live lane, `high` before
  that, and before the operating rules an implicit `xhigh`); override per
  dispatch for a cheaper task (calibration: `docs/internals/lane-calibration.md`,
  "Effort calibration"). `ultra` is unreachable (see Effort mapping above); `max` is
  reachable but its codex juice is undocumented — avoid it.
- **Lane's declared window raised to 900k (2026-08-17) — the launcher's
  own `CODEX_CONTEXT_WINDOW` default stays 272000, unchanged.** The lane
  declares 900k (matching
  hermes-oneshot's fresh measurement, see below), accepting that it doubles
  billing past the old ~272k cliff on any dispatch that opts up to it via
  `CODEX_CONTEXT_WINDOW=900000` — but the launcher's own code still WARNS past
  its ~372k backend-window ceiling for THIS path (CLIProxyAPI), so the
  272000 default was left as-is rather than moved to a figure the launcher's
  own evidence says this backend may reject (Codex briefly exposed 372k →
  silent 2× before reverting).
- **Subagent fan-out multiplies codex spend — linearly, not by parent-context
  copy.** Claude Code gives each subagent a FRESH context (see the codex-CLI
  contrast below), so the claudex lane avoids theo's worst multiplier (the v2
  full-history copy); still, every subagent turn is a separate `gpt-6.1-sol`
  consumer on the codex subscription usage budget, so fan out deliberately and chunk big plans.

Two of theo's rules are **codex-CLI-specific, not claudex levers** — they belong
to the raw `codex-exec` / hermes gpt lanes (item 3, deferred), not
this Claude Code harness: the **v2 subagent layer that copies the entire parent
history** (a Codex-harness mechanism; the claudex lane uses Claude Code's own
subagent context management) and **fast mode** (~2.5× per message; a Codex CLI
toggle with no Claude Code equivalent).

### claudex declared at 900k — CLIProxyAPI path itself unmeasured

The 272k `CODEX_CONTEXT_WINDOW` default was a deliberate 2× billing-cliff
choice, not a hard ceiling — the real backend window for gpt-5.6-sol was
~350-372k, corroborated from TWO independent sources: this doc's own citation
([openai/codex#32486](https://github.com/openai/codex/issues/32486), ~372k,
~353k effective) and hermes' independently live-verified 350000 (hermes-agent
commit 522997543, 2026-08-16 — ~371k input completes OK, ~382k+ rejected with
`context_length_exceeded`). Two unrelated sources landing on the same number
is why 272000 was trusted rather than folklore.

The operator has since upgraded hermes and measured ~900K as what was
actually attainable there (hermes v0.20.2, 2026.8.16, upstream commit
`bab7be3c`, 2026-08-17 — see `lanes.json`'s `$context-note`). Shown that
raising claudex to match doubles billing past the old 272k cliff, the
LANE's declared window was raised anyway (2026-08-17): `lanes.json`'s `context.windowTokens` for `claudex` now reads
900000. This is a choice, not a fresh measurement — the 900K figure is
hermes' own, measured inside hermes itself; the CLIProxyAPI path this lane
actually dispatches through remains UNMEASURED at 900K, an open, named gap.
The launcher's own `CODEX_CONTEXT_WINDOW` default is deliberately left at
272000 rather than moved to match — its own code already WARNS above the
~372k backend-window ceiling it has evidence for on this path, so 900000
would trigger that warning on every default invocation, not confirm the
lane is safe there. `CODEX_CONTEXT_WINDOW` stays a genuine
per-invocation-overridable lever (see the env table above) for a caller who
wants to opt UP toward the declared 900k figure and accept the risk, or stay at
the evidence-backed 272000/353000 range.

Two OTHER levers existed for verifying the CLIProxyAPI path on its own
evidence (as distinct from the declared-window override above) — one is now
APPLIED, one remains UNTESTED, not refuted:

<!-- mem:d6fed4174c67 -->
1. **`CLAUDE_CODE_MAX_CONTEXT_TOKENS`** — an official, documented,
   name-independent Claude Code env var for declaring an unrecognized model's
   context window. Distinct from `CLAUDE_CODE_AUTO_COMPACT_WINDOW` (which only
   sets the compaction *threshold*, not the declared window). **APPLIED:** the launcher now exports it, tied to
   `CODEX_CONTEXT_WINDOW`. Evidence: Claude Code resolves the effective
   compact window as `min(modelWindow, configured)`, and for a model absent
   from its catalog (such as `gpt-6.2-sol`) the modelWindow falls back to a hardcoded
   `200000` — so `CODEX_CONTEXT_WINDOW` was inert, silently clamped to 200k,
   until this export declared the window. Both env vars get the SAME value so
   the clamp is structurally unreachable; guarded by
   `scripts/parity/test-launcher-context-env-parity.sh`.
2. **The `[1m]` model-name suffix** — the convention the removed GLM lane
   used for its 1M window. Status: **untested through the real
   path, not refuted.** A direct probe of CLIProxyAPI with the suffix already
   attached returned `HTTP 400 unknown provider for model gpt-5.6-sol[1m]`
   (2026-08-17) — but Claude Code's own documented behavior is to STRIP the
   `[1m]` suffix before the provider ever sees it, so that probe tested a
   request shape Claude Code never actually sends and settles nothing about
   the real path. Recorded here specifically so nobody re-probes the wrong
   layer and mistakes a proxy-level rejection for an answer about Claude
   Code's actual behavior.

### spawn-claudex dispatch path (`scripts/telegram/spawn-claudex.ts`)

**What:** lets a parent Claude session hand a scoped implementation chunk to an inline
codex-lane worker (`gpt-6.2-sol` by default) running the FULL himmel harness (skills/hooks/guardrails/
worktree) on the **codex weekly subscription usage budget**; the parent owns
review and merge. `spawn-claudex.ts` dispatches THROUGH `claude-codex` itself
(`bash <primary-repo>/scripts/claude-codex --permission-mode <mode>
<pointer-prompt>`, cwd = the minted worker worktree) rather than
re-implementing any of its trust-boundary guarding — it sets NO `ANTHROPIC_*`
var and builds no env block of its own; the launcher owns the entire PHI/
egress/env-sweep/proxy chain (the invocation is by the PRIMARY checkout's
absolute path, since a worktree lacks the gitignored `.env` the launcher
resolves its key from). Own-branch mode mints `claudex/<slug>`
(`.claude/worktrees/claudex+<slug>`); `--branch <existing>` selects
shared-branch mode (reuses `scripts/lib/shared-branch-lock.sh` under the
`"codex"` lane name, serializing writers onto an existing PR branch for
iterative review-fix rounds). Sessions live
under `~/.himmel/bridge/claudex-sessions/` (mode 0700, outside any `.claude`
directory because Claude Code denies a worker's Write there), or under
`<BRIDGE_ROOT>/claudex-sessions/` when `BRIDGE_ROOT` is set; readers resolve it
through `scripts/lanes/claudex-session-root.mjs` and still look in the old
`~/.claude/handover/bridge/claudex-sessions/` for one release.
`meta.json` records `lane: "codex"`.

```
bun scripts/telegram/spawn-claudex.ts "<prompt>" [--cwd <dir>] [--name <slug>] [--branch <existing>] [--timeout-mins <n>] [--permission-mode <mode>] [--effort low|medium|high|xhigh] [--model <id>] [--force]
```

**Codex weekly subscription usage budget preflight:** reads the LAST
`"secondary":{"used_percent":<N>` occurrence from a bounded tail read of
`~/.codex/logs_2.sqlite` (the rollout log; `secondary` = weekly, `primary` =
5h) — fail-**OPEN** on any read error (a cold/absent log never bricks a
dispatch). WARNs to stderr at `CLAUDEX_USAGE_WARN_PCT` (default `80`);
**REFUSES (exit 2) BEFORE any worktree side-effect** at `CLAUDEX_USAGE_REFUSE_PCT`
(default `90`; the same shared threshold `usage-status` uses via `LANE_FUNDED_MAX_PCT`, which takes precedence) unless overridden (`CLAUDEX_USAGE_OK=1` or `--force`) — a
capped worker dies mid-run, so the tree survives but the work is lost.

**Effort:** `--effort` is optional; unset lets the launcher's
own `${CLAUDE_CODE_EFFORT_LEVEL:-xhigh}` default apply. `spawn-claudex.ts`
REFUSES `--effort max` (undocumented codex juice) and `--effort ultra`
(unreachable — Claude Code silently falls back to `xhigh`) at parse time,
pointing back at this section.

**Model selection.** Pass `--model` to set `CODEX_MODEL` for one dispatch.
Without it, the launcher uses its normal `${CODEX_MODEL:-gpt-6.2-sol}`
resolution. The selector accepts these IDs, subject to proxy availability.

`gpt-6.2-sol`, `gpt-6.2-astra`, `gpt-6.1-sol`, `gpt-6.1-terra`,
`gpt-6-sol`, `gpt-6-astra`, `gpt-6-luna`, `gpt-5.6-sol`, `gpt-5.6-terra`,
and `gpt-5.6-luna`. An unlisted ID exits with status 2.

The allowlist is deliberately scoped to **this flag**, not to the launcher.
`scripts/claude-codex`'s own `CODEX_MODEL` knob stays unvalidated because its
documented contract is "all overridable per task" against whatever the local
CLIProxyAPI `/v1/models` serves, which includes models beyond the three
tiers above. Hardcoding the triple at the launcher would break every
one of those direct `CODEX_MODEL=… cc-codex` uses; a NEW interface can be
strict without breaking an existing contract. Launcher-side validation against
the proxy's *live* model list stays open as a follow-up.

Verifying a tier actually took effect: the worker transcript's `model` field is
**not** sufficient — `claude-codex` exports `ANTHROPIC_MODEL="$CODEX_MODEL"`
and Claude Code records the model it *sent*, so that field only proves the env
var propagated. Corroborate against CLIProxyAPI's own request log, or probe with
`CODEX_MODEL=<tier> scripts/claude-codex --preflight-only`, which issues a real
`/v1/messages` call carrying the model. (A `/v1/models` listing proves even
less — the registry GET stays 200 during an OAuth refresh gap.)

Dispatch this lane through `scripts/telegram/dispatch-lane.sh`, invoked with
the Bash tool's `run_in_background: true`. The registry maps the generic brief,
cwd, name, branch and model options onto `spawn-claudex.ts`; it maps no log or
timeout flag for this lane — the dispatcher enforces the timeout around the
worker process itself, independently of the lane command.
The dispatcher waits once and returns final `meta.json` status, worker branch,
diffstat, outbox tail, and failure log; the parent owns review + merge. Claudex
is the one live dispatch lane: the readiness gate accepts it once the
flow-runs ledger holds 5 consecutive verified passes on `claudex/` branches
(`readiness.passesRequired`). `CLAUDEX_LANE_OK=1` is not a dispatch opt-in
([lane-calibration](internals/lane-calibration.md#claudex-worker--implementor-default-operating-model)).

**v1 scope — deferred to a follow-up:** cap-guard /
arm-on-cap resume scheduling (cap-window classification +
`arm-resume.sh` scheduling — a generic sentinel only marks a capped run
`capped` in `meta.json`; no resume is armed), a quota-gauge ledger row for
this lane, and an `await-claudex-worker.sh` waiter (until then, poll `meta.json` directly — see the agent
def).

**Acceptance:** `scripts/telegram/spawn-claudex.test.ts` (plan-function
refusal branches for both modes, usage-preflight parsing incl. warn/refuse/
override/fail-open, `--effort` refusal branches, dispatch-command
construction against `claude-codex` with no `ANTHROPIC_*` var, shared-branch
lock lifecycle against a real temp repo + the real lock script).

**Bash convenience shims:** `scripts/shell/himmel-offload-shims.sh` installs an idempotent `cc-codex` function into `~/.bashrc`.

---

## claude-deepseek (`scripts/claude-deepseek`)

**What:** launcher that runs Claude Code against DeepSeek's
Anthropic-compatible endpoint. Needs `DEEPSEEK_API_KEY` and the station opt-in
`HIMMEL_DEEPSEEK_INFERENCE_OK=1` in the process environment; checks the egress
matrix (exit 3 on refusal) and refuses below `DEEPSEEK_MIN_BALANCE_USD`
(exit 5). Available, not health-checked. Flags, exit codes and the other
launchers: [launchers.md](launchers.md).

---

## session-analyzer (`scripts/insights/session-analyzer.sh`)

**What:** local, read-only report over your Claude session transcripts
(non-subagent only): tool and hook friction ranked as raw mentions and as
genuine blocks. No network calls.
`bash scripts/insights/session-analyzer.sh [--projects-dir <dir>] [--out <path>] [--since <YYYY-MM-DD>]`;
default projects root `~/.claude/projects`.

---

## himmel-bus (`marketplace/plugins/himmel-bus/`)

**What:** private chained local message store for session-to-session messages
(CLI verbs, `send`/`read` MCP tools, `worker-bus` plugin profile). Early status;
not a `himmelctl` install item. Operator view: [himmel-bus.md](himmel-bus.md).

---

<a id="spawn-glm"></a>
<a id="spawn-glm-scriptstelegramspawn-glmts"></a>

## Registry-driven implementation dispatch (`scripts/telegram/dispatch-lane.sh`)

**What:** One Bash dispatcher for every available `class: "impl"` registry lane.
The parent invokes it directly with the Bash tool's `run_in_background: true`;
no Claude wrapper agent supervises or polls the worker. Session-shaped lanes
retain their sanctioned script's isolated worktree/session behavior. One-shot lanes get
a dispatcher-owned worktree, session directory, metadata, and process-tree
deadline. Every outcome returns a compact status, diffstat, outbox, and failure
log report; the parent still owns review + merge.

```bash
Bash(run_in_background=true) -> bash scripts/telegram/dispatch-lane.sh --brief-file <path> --name <slug> [--lane <id>] [--timeout <seconds>]
```

Lane selection is registry-driven: `--lane` > `HIMMEL_IMPL_LANE` > the
`lanes.local.json` `defaultImplLane` overlay > the tracked registry default.
The tracked registry declares no `defaultImplLane` (impl routes to native
Claude subagents only): an
unqualified dispatch refuses and names the Agent-tool path instead of
silently spending a GPT-backed subscription usage budget. Unavailable choices fail with exit 2 and
list available impl lanes; they never silently spend a different subscription usage budget.
`--context blank` is the default, while
`--context fork --context-file <path>` prepends explicitly delimited inherited
background. Test: `bash scripts/telegram/test-dispatch-lane.sh`.

---

## Other delegation-lane dispatch chokepoints (`scripts/lanes/lanes.json` registry)

The lanes below are registered in `scripts/lanes/lanes.json` (the `/lanes`
source of truth) but don't otherwise get a full write-up in this file — their
`bestFor` field in the registry IS the authoritative description (effort,
traps, roster caveats); restating that prose here would just create a second
copy that drifts (a known drift class; see also
[`lane-calibration.md`](internals/lane-calibration.md#non-claude-lane-calibration)).
What's pinned here is the **exact dispatch shape** — several of these lanes
enforce a wrapper sanctioned script, and calling the underlying binary bare is either
wrong (not on PATH) or bypasses the wrapper's guards (hook-blocked).

| Lane (`lanes.json` id) | Dispatch — never call the bare binary/underlying CLI directly where a sanctioned script is named |
|---|---|
| GitHub Copilot CLI (`copilot-cli`) | `bash scripts/copilot/dispatch-copilot.sh --worktree <wt> <args>` — enforces allow-list passthrough, worktree containment, granular grants |
| hermes one-shot (`hermes-oneshot`) | `bash scripts/hermes/dispatch-trusted.sh <args>` (trusted-engine writes) or `scripts/hermes/invoke.sh` (untrusted default `todo` toolset) — the `/pr-check`-internal `hermes-critics`/`codex(paid)` critic lanes route through this same sanctioned script; see the CR Scripts section below |
| codex CLI sandbox (`codex-exec`) | `bash scripts/codex/dispatch-codex-exec.sh --worktree <wt> [--stdin-brief] <args>` — ACL preflight fail-closed, model from the codex critic in `scripts/cr/critics.json` (explicit override wins), bounded one-byte stdout presence tracking; stdin defaults to `/dev/null`, only explicit `--stdin-brief` passes a caller-supplied brief through (after optional `--shared-branch <branch>`, before codex args) |
| Antigravity T3 thread (`antigravity-t3`) | T3 Code thread with the Antigravity provider; guarded `.agents/hooks.json` surface; select model and `thought_level` explicitly; no headless dispatch block |
| Codex T3 thread (`codex-t3`) | T3 Code thread with the Codex provider and GPT-6.2 Sol or Astra; GPT-6.1 and GPT-6 models remain selectable; guarded `.codex/hooks.json` surface; no headless dispatch block |
| ollama, local (`ollama-local`) | `ollama run <model>` — bare model name only; zero-egress guarantee is structural (cloud requires the explicit `-cloud` suffix) |
| Ollama Cloud (`ollama-cloud`) | `ollama run <model>-cloud` — same CLI, opt-in cloud suffix; content egresses to ollama.com |
| OpenRouter free models (`openrouter-free`) | `OPENROUTER_API_KEY`-gated API calls, not a CLI dispatch; `scripts/openrouter/free-watch.sh` (below) watches catalog churn, it does not dispatch work |

---

## lean-skills (plugin: `lean-skills@himmel`)

**Tier:** ALWAYS — installed + enabled on every himmel machine; it replaced
`superpowers@claude-plugins-official`.
**What:** Workflow orchestration skills. Invoked via `/skill` tool.

Key skills used:

| Skill | When to use |
|-------|-------------|
| `lean-skills:writing-plans` | Before implementation — creates step-by-step plan with full code |
| `lean-skills:subagent-driven-development` | Executes a plan via fresh subagent per task + 2-stage review |
| `lean-skills:using-git-worktrees` | Ensures all feature work is in a worktree, never on main |
| `lean-skills:executing-plans` | Inline plan execution (alternative to subagent-driven) |
| `lean-skills:finishing-a-development-branch` | Wraps up a feature branch after all tasks complete |

Plans and specs go to the state repo bucket `specs/<type>/`, never himmel
`docs/` (the vendored skill text still names the upstream `docs/superpowers/`
path).

---

## RTK (Rust Token Killer)

**What:** Token-efficient CLI proxy. Intercepts common commands and strips irrelevant output before it enters Claude's context.
**Usage:** `rtk git status`, `rtk git add`, etc.
**Savings:** 60–90% token reduction on dev operations.
**Auto-rewriting:** himmel's full machine-setup scripts run `rtk init -g` once (then reconcile the entry into the `rtk-hook-guard.sh` wrapper — see [`docs/setup/new-machine.md`](setup/new-machine.md#3a-expected-post-setup-state-no-hook-installed-banner) §3a). **Do NOT run `rtk init -g` manually outside setup** — it appends a duplicate bare hook entry; use `bash scripts/lib/reconcile-rtk-hook.sh ~/.claude/settings.json <himmel-path>` to collapse duplicates instead (see "Reconcile" below). Without any hook installed, prefix commands manually with `rtk`.
**Verify:** `rtk gain` — shows token savings analytics.
**Note:** Name collision risk — `reachingforthejack/rtk` (Rust Type Kit) is a different tool. If `rtk gain` fails, check which binary is installed.
**Reconcile after a standalone `rtk init -g`:** `rtk init -g` appends a bare `rtk hook claude` entry without checking for an existing one, so running it outside full machine-setup can stack duplicates. himmel swaps that bare entry for the `rtk-hook-guard.sh` wrapper. The full machine-setup scripts run `rtk init -g` once and reconcile inline; for an on-demand reconcile run `bash scripts/lib/reconcile-rtk-hook.sh ~/.claude/settings.json <himmel-path>` — idempotent + duplicate-safe (collapses to exactly one guard entry). Reconcile **user scope only** (`~/.claude/settings.json`): `rtk init -g` is global and the guard is an absolute path, so a project-scope copy would just double-fire the hook.
**Expected banner noise:** after the guard swap, `rtk init --show` reports `Hook: not found` and every rewritten command prints `[rtk] /!\ No hook installed — run rtk init -g` to stderr. This is benign: rtk detects its hook by its own `rtk hook claude` signature, which the guard wrapper replaces by design. The guard IS installed and rewriting works; rtk exposes no flag/config to quiet the banner (an upstream limitation). Not a real missing-hook signal — do not "fix" it by re-running `rtk init -g` (that just re-adds the bare entry).

---

## context7 (plugin: `context7@claude-plugins-official`)

**Tier:** ON-DEMAND — installed, disabled by default; `plugin-profile.sh enable context7`, needed by `/find-docs` and the context7-mcp skill.
**What:** MCP server that fetches current, accurate documentation for libraries and frameworks on demand. Avoids stale training data for fast-moving APIs.
**MCP tools:** `resolve-library-id`, `query-docs`
**When Claude uses it:** Any question about a library, framework, SDK, CLI tool, or cloud service — even well-known ones.

---

## Playwright (plugin: `playwright@claude-plugins-official`)

**Tier:** ON-DEMAND — installed, disabled by default; `plugin-profile.sh enable playwright`, needed by browser-driven e2e work and the `/run` skill's fallback.
**What:** MCP server for browser automation. Lets Claude navigate, click, fill forms, take screenshots, execute JS in a real browser.
**MCP tools:** `browser_navigate`, `browser_click`, `browser_fill_form`, `browser_snapshot`, `browser_take_screenshot`, etc.

---

## tokensave (dropped)

tokensave was evaluated on 2026-09-06 and dropped — it lost to plain Grep+Read on all three measured symbol-level ops. The audit reports live in the state repo. Its installer provisioning was removed (`scripts/install/manifest.json`) — a fresh install never registers it.

---

## MCP fleet — tiered lean profiles (`scripts/mcp/build-mcp-profiles.mjs`)

**What:** Every session spawns the full MCP fleet at startup (per-session, not
shared) — ~6 node procs/session that multiply across concurrent sessions. Lazy
per-server spawn is unsupported upstream. The verified lever: `claude
--strict-mcp-config --mcp-config <file>` loads **only** the servers named in
`<file>`, ignoring `~/.claude.json` and enabled plugins.

**Generator:** `node scripts/mcp/build-mcp-profiles.mjs` reads the machine's live
`~/.claude.json` and emits `.claude/mcp-profiles/local.<name>.json` (gitignored —
they carry absolute paths + secrets). Committed = the generator, the
`profiles.json` manifest, and `.claude/mcp-profiles/README.md`. `--list` prints the
profile→server map.

**Fleet-map / tier admission** — every MCP admission names its tier:

| Tier | Meaning | Members |
|---|---|---|
| T1 shared HTTP | remote/daemon singleton, 0–1 local procs total | context7 (remote), atlassian, huggingface, vercel |
| T2 profile-scoped | in a `--mcp-config` profile, launched per lane | playwright, chrome-devtools, obsidian-vault, graphify, onepassword |
| T3 env-gated | default-OFF `mcp-gate.sh`, activated by launch env var | telegram-himmel, luna-correlate |
| TX CLI-first | no server; a CLI + skill (enforced by `block-backend-tier`) | jira (over atlassian), gh (over github), firecrawl |

Launch recipes, lane→profile mapping, and the operator-review-gated default-fleet
trim: `.claude/mcp-profiles/README.md`.

---

## jq

**What:** JSON processor. Used in `statusline.sh` for parsing session JSON and transcript JSONL files.

---

## gh (GitHub CLI)

**What:** GitHub operations from terminal.
**Used for:** Forking repos, creating/merging PRs, branch verification, repo inspection.

---

## Pre-commit Hook Scripts (`scripts/hooks/`)

Shell scripts that run as pre-commit / pre-push gates (wired in `.pre-commit-config.yaml`). Full detail and rc contracts in `docs/internals/enforcement.md`.

- `scripts/hooks/check-doc-guard.sh` — **doc-guard gate** (himmel-dev only). Blocks committing a new command or skill file (`.claude/commands/**`, `marketplace/plugins/*/{commands,skills}/**`) without also touching `docs/commands-catalog.md`. Added-files-only (`--diff-filter=A`); modifications don't trigger it. Gated behind `.himmel-dev` marker at repo root — absent → exit 0 (adopters unaffected). rc: 0 pass | 1 violation | 2 fail-closed. Bypass: `DOC_GUARD_OK=1`. Smoke test: `scripts/hooks/test-doc-guard.sh`.

---

## Install manifest lint + secrets manifest (`scripts/install/manifest-lint.mjs`, `scripts/himmelctl/lib/secrets-manifest.json`)

`scripts/install/manifest-lint.mjs` (zero-dep ESM) validates
`scripts/install/manifest.json` against the closed schema `himmelctl`'s
install engine consumes: exactly the required item keys plus the optional
schema-v2 `install`/`unwire`/`removable`/`offboard` quartet; `kind` and
`probe.type` drawn from fixed vocabularies (`kind: hardening` is explicitly
refused); unique ids; `deps[]` resolving to real ids and forming a DAG (DFS
cycle detector); a closed per-probe-type descriptor shape (an unknown or
extra field is a lint error, same as a missing one — one shape per
`probe.type`, including the externalization-era `cmd:telegram_getme`,
`cmd:whisper_ready`, `cmd:python_interpreter`, `distinct-tokens` and
`luna-sources` types PR-B added); an install/unwire `wire` pair must target
the SAME thing; and a `config`-type install descriptor's `key`/`keys` must
cover exactly what its own probe checks. Run by hand after editing the
manifest: `node scripts/install/manifest-lint.mjs` — prints `OK (<n>
items)` (60 at this writing), not wired into CI or a pre-commit hook.

`scripts/himmelctl/lib/secrets-manifest.json` (design
A14/A15) is the single source for both `himmelctl install`'s secrets walk and
`.env.example`'s generated secrets block (13 entries in its `secrets` list) —
descriptive metadata only, per A8.2 — never a value, never a real credential.
Per entry: `name`/`storage`/`obtain`/`probe`/`required`/`feature`, plus two
optional fields so a verdict lands on the right credential —
`sources` (the `fetch-health` source ids this credential feeds, so a
*configured* source is genuinely probed rather than assumed) and `pairedWith`
(so a half-configured pair reports `unconfigured` naming its sibling instead
of blaming the wrong one). 3 of the 13 entries carry `sources`, 3 carry
`pairedWith`. `feature` is a closed enum —
`core|vault|cadence|bridge|whisper|lane:codex|lane:hermes`
(`scripts/himmelctl/lib/adopter-profile.js`'s `FEATURE_IDS`, mirrored in
`scripts/lib/gen-secrets-doc.mjs`) — naming which recorded wizard selection
the secret belongs to: 7 entries are `vault`, the four Jira entries are
`core`, `TELEGRAM_BOT_TOKEN` is `bridge`, `WHISPER_MODEL` is `whisper`. The wizard's secrets walk scopes
itself to the recorded profile's active features (an unselected feature's
secrets are skipped, with one honest line naming how many and why); the
TRACKED `.env.example` block stays the full union for every adopter, only
reorganized into labeled per-feature sections. `scripts/lib/gen-secrets-doc.mjs write` re-renders the block
between its BEGIN/END markers from the manifest; `check` / `check --staged`
diff the rendered block against what's committed and exit 1 on drift. The
pre-commit hook `secrets-doc-drift` (`.pre-commit-config.yaml`) runs `check
--staged` on any commit touching `secrets-manifest.json` or `.env.example`,
so the wizard's secrets walk and the example file can never drift apart once
committed.

---

## Release Scripts (`scripts/`)

- `scripts/gen-changelog.sh` — **CHANGELOG generator** (version-tag grouping + `--check` + morning-report wiring). Writes `CHANGELOG.md` from conventional-commit history: `feat` → Added, `fix` → Fixed, `chore|refactor|docs|test` → Changed, everything else → Other. Groups commits by version tag (`v[0-9]*`, newest-first): each tag gets its own `## [<tag>] - <date>` section, with `## [Unreleased]` covering everything after the newest tag; a tagless repo gets a single `## [Unreleased]` over all history. It is not the per-commit record (`git log` is): ticket keys in any case and a trailing `(#n)` are stripped from every subject, and a tag whose `docs/release/<tag>-notes.md` passes `scripts/release/gen-release-notes.sh --check` renders that file's five sections (from the tag's own copy, so a later edit cannot move it) instead of commit subjects. While `VERSION` names no tag yet, its notes file in the working tree is read the same way, and a notes file that fails the check, or passes with no `**Release date:**` line, stops generation with exit 1. `--check` writes nothing and exits 1 with an entry count when `CHANGELOG.md` is stale — the primitive the daily `scripts/afk/morning-report.sh` "Changelog freshness" section reads, since the file is regenerate-on-demand (never per-commit/per-worktree, which would guarantee merge conflicts) so staleness needs a visible surface. Idempotent on immediate re-run; do not hand-edit the generated file.

---

## Luna Scripts (`scripts/luna/`)

Scripts for luna vault maintenance and session import. Operator-invoked
on demand; nothing here runs automatically.

- `scripts/luna/backfill-sessions.sh` — Render historical Claude and Codex session
  transcripts (`--source claude|codex|antigravity|all`; Antigravity step logs fail closed until folder lookup is wired) into the luna vault as structured session notes (same schema as
  the live `end-session-wiki` hook, with `source: <harness>-backfill`). CREATE-only
  (never overwrites); idempotent via ledger at `~/.claude/luna-backfill-state.json`.
  Scope flags: default = current project, `--all` = every project, `--project
  <path>` (repeatable) = specific repo(s). `--dry-run` prints counts without
  writing. Two recovery modes overwrite existing notes in place via the
  crystallizer: `--reheal` (husk-only — notes that look contentless) and
  `--recrystallize` (any `crystallized: false` note with a content-bearing
  transcript, the common backfilled-prose case; LLM-only; `--limit N` chunks the
  token cost, `--dry-run` reports the full count first). Both emit stderr
  progress on long runs. Primary surface: `/luna-backfill`. Full
  flag reference in `.claude/commands/luna-backfill.md`.
- `scripts/luna/crystallize-note.sh` — Best-effort background LLM "crystallizer":
  upgrades a just-written mechanical session note into a real
  synthesis via a bounded interactive `claude` run (Max-billed, no API key,
  billing-rule safe), flipping the note to `crystallized: true`. Spawned detached
  by the `end-session-wiki` hook on every success-write, and reused by
  `backfill-sessions.sh --reheal`/`--recrystallize`. Fail-open (no `claude` / over the concurrency
  cap → leaves the mechanical note untouched). Detail:
  `docs/luna/end-session-wiki.md` → Crystallization.
- `scripts/luna/fold-chat-history.py` — Fold an exported provider chat history (ChatGPT now; Gemini is a planned follow-up) into the luna vault as `chats/gpt/` notes (provider id maps to a vault subdir, e.g. `chatgpt` → `gpt`) + gitignored assets; create-only idempotent, `--dry-run` first.
- `scripts/luna/enrich-chat-notes.py` — **Chat-note enrichment pass** (provider-pluggable).
  `--provider deepseek|codex|claude` (default `claude`) summary + vocab-constrained tags + locally-computed Related Notes for
  `enriched: false` chat-import notes under `<vault>/chats/`; flips each note to
  `enriched: true` (incremental, interruptible; rewrites existing notes in
  place — sibling of the create-only `fold-chat-history.py`). Each provider is egress-matrix-gated under purpose `enrichment`
  (permitted: `claude` only, via the `anthropic → allow` rule — `deepseek` is de-listed and `codex` stays default-deny until an adopter ratifies a cell; both entries remain so the gate refuses them legibly), ledgered per run
  (`GRAPHIFY_LEDGER`); `deepseek`/`codex` use OpenAI chat/completions, `claude` uses the Anthropic Messages API. DeepSeek off-peak advisory. `--dry-run` first.
- `scripts/luna/fetch-health.py` — Daily no-LLM health probes for luna
  clip-source fetch integrations. The registry (`build_probe_registry`) carries
  **eleven** source ids, several per platform, none cookie-backed: `reddit`
  (plain `.json` GET), `x-fxtwitter`, `x-scrapling`, `instagram-embed`,
  `instagram-scrapling` (the Scrapling path, run with the scrapling venv),
  `youtube-scrapling` (metadata via Scrapling and the transcript via yt-dlp
  subtitles),
  `github`, `bitbucket`, `firecrawl` (probes the free
  `/v2/team/credit-usage`, spends no credit, and ledgers credits 0 to
  `firecrawl-ledger.jsonl`), `jina-reader` (keyless), and
  `harvest-article-fetch` (not a route: it reads the vault and fails when a thin
  article clip has sat `partial` and untried for over two days, i.e. the routes
  are healthy but the harvest is not calling them; an `_evidence/` partial the
  retry cannot reach, such as a private host, is named in the `ok` line instead). The full run (armed by `pipeline-cadence.sh`'s
  fetch-health job) probes every source, writes `~/.himmel/fetch-health.json`
  (`last_success_timestamp` preserved per source across runs), and exits 0 iff
  every source is `ok`. `--probe <source>` (Task 2) runs exactly
  one probe through the SAME shared registry the full run uses — no separate
  code path to drift — prints `{"status", "reason"}` JSON, and exits 0 iff
  that probe's own status is `ok`; it deliberately never writes the state
  file, so a manual or wizard-driven single-source check can't perturb the
  scheduled run's bookkeeping. An unrecognized `--probe` source is an argparse
  usage error (nonzero exit, message on stderr), not a JSON payload. This is
  the seam `himmelctl install`'s secrets walk and the `luna-sources` manifest
  probe (above) call to verify one configured source without waiting for the
  next scheduled run. Note the two source sets are **not** identical: the
  manifest's `luna-sources` list carries five of this registry's eleven ids
  (`reddit`, `x-fxtwitter`, `instagram-embed`, `firecrawl`, `bitbucket`), so
  `himmelctl status` never probes the other six even though `--probe <id>`
  works for each.

---

## Graphify map cadence (`scripts/graphify/`)

Keeps the graphify knowledge-graph maps fresh and publishes a compact, tracked
view into the vault — the bridge between the derived graph and the KB.

- `scripts/graphify/publish-graph-map.mjs` — curator. Parses a
  `graphify-out/GRAPH_REPORT.md` and emits a small `type: moc` note (Summary,
  God Nodes, Surprising Connections, top-N largest communities + provenance
  frontmatter). The raw report is 3k+ lines / 150KB+ (one heading per community,
  1500+ of them) — too big to track; this extracts just the navigational value
  (~100 lines / ~10KB) so the MOC is git-diffable and qmd-useful. Pure core
  (`parseReport`/`renderMoc`) unit-tested by `test-publish-graph-map.mjs`.
- `scripts/graphify/refresh-graph-map.sh` — schedulable orchestrator. Per corpus:
  copies the vault's markdown to a scratchpad carrying a `.graphify-corpus`
  marker (fence-safe — extraction NEVER touches a live vault), runs
  `graphify --update` (incremental — only changed files re-extract) + `cluster-only`,
  promotes the refreshed `graph.json` + `GRAPH_REPORT.md` into the corpus's
  repo-local `graphify-out/` (the "latest in repo" substrate), then publishes the
  curated MOC to the vault's `60-Maps/`. `--no-update` republishes from an
  existing report without re-extracting. DeepSeek peak-window advisory (never
  hard-refuses). Hermetic test: `test-refresh-graph-map.sh` (stubs graphify).
- **Cost + cadence:** a full ecosystem sync is ~$2 (measured 2026-07-09);
  `--update` is a fraction of that, so a **daily** off-peak run is affordable.
  Schedule per corpus (example, via cron):
  `bash scripts/graphify/refresh-graph-map.sh --name luna --corpus-root <vault> --backend claude-cli --maps-dir <vault>/60-Maps --title "Graphify Luna Vault Map" --slug graphify-luna-map --corpus-tag luna`
  (`--backend claude-cli` is the default/sanctioned luna extraction provider —
  the operating-substrate `anthropic` cell, plain `allow` on luna-personal;
  authenticates via the operator's own Claude Code subscription, no API key.
  `--backend kimi` (moonshot) is retired — there is no kimi backend — so it fails closed on luna corpora as an unclassified provider).
  **Throttle knob (`GRAPHIFY_MAX_CONCURRENCY`, default 6):** concurrency 6
  overshoots a rate-limited backend's request limit — it 429s (`rate_limit_error`
  1302) on most chunks and the regen fails. `GRAPHIFY_MAX_CONCURRENCY=1`
  serializes the extraction + cluster-only LLM calls, which eases request
  pressure but is NOT true rate-limiting (no pacing/backoff) and cannot beat a
  hard per-key quota — an exhausted quota 429s even serialized (observed
  2026-07-21: chunk 1 failed at concurrency 1). Band-aid for the full-extraction
  cost; the durable fix (seed graphify's semantic cache so a regen is a small
  incremental, not a 255-chunk full run) is a planned follow-up.
  Model: the derived graph.json + full report stay repo-local (gitignored,
  regenerable); only the curated MOC is committed to the vault, so each refresh
  shows the map's drift as a small git diff.
- `scripts/luna/graphmap-cadence.sh` — the scheduler that arms this refresh
  (follow-up to the refresh script; cadence inverted since).
  A SEPARATE OS-scheduler sibling of `pipeline-cadence.sh` (deliberately not a
  pipeline-cadence job — that runner's invariant is "every task = a claude
  session", and a graph refresh is a deterministic script, no claude).
  `arm`/`status`/`disarm` manage up to **six** tasks, the Luna ones opt-in
  (`arm --luna-only`; `HIMMEL-GraphSemantic-Luna` only with
  `--with-luna-semantic`). `HIMMEL-GraphPublish-Himmel` refreshes, publishes
  and auto-merges himmel's OWN graphify graph every 6h; see
  [`docs/internals/graph-cadence.md`](internals/graph-cadence.md) for that
  job's own arm/inspect/remove, ledger shape, and failure-surfacing detail,
  and for `HIMMEL-GraphSemantic-Luna`. The semantic pair
  (`HIMMEL-GraphMap-Luna` weekly, default Sunday 13:00 local; `-Himmel`
  daily, default 13:20 local): the himmel row runs on the **`claude-api`** backend with
  the API lane env (`HIMMEL_API_LANE=on`, the auto account walk) baked in, only on a station that opted in
  (`graphify.semantic_api_ok`; otherwise it logs a skip line); the opt-in Luna map row
  (`arm --luna-only`) stays on **`claude-cli`**, drawing the
  subscription usage budget, gated by `usage-preflight.sh` inside
  `refresh-graph-map.sh` (SKIPPED-BANK stops the run) — each firing
  `refresh-graph-map.sh` for its corpus. A runner armed before the claude-api default keeps its
  baked backend until `arm --rewrite-armed` (`status` flags it). The
  structural/AST pair (`HIMMEL-GraphMapAst-Luna` / `-Himmel`) is **asymmetric**
  since a later change: **himmel hourly** (:15 past), **luna daily** (00:05). Both
  jobs are free; the asymmetry is about the artifact, not cost — luna is a live
  vault with an auto-committer, so an hourly in-place update meant ~24 commits a
  day of graph churn, while himmel has no auto-committer (`/graph-publish` owns
  shipping its graph). The same decision gitignores luna's **top-level**
  `graphify-out/`, so that vault's graph is now a per-machine artifact: a fresh
  clone elsewhere has none until it refreshes there. Each job fires
  `scripts/graphify/ast-update.sh <abs-path>` — a thin
  wrapper that takes the semantic job's per-out-dir promote lock (skip-not-wait)
  before running `graphify update <abs-path> --force` itself, so the free
  structural AST re-parse can never race the weekly semantic refresh's write to
  the same `graphify-out` (both sides resolve `GRAPHIFY_OUT` identically —
  `refresh-graph-map.sh` honours the relative form and refuses an
  absolute one, which its scratch-then-promote model cannot express): no LLM,
  no subscription usage budget, no `usage-preflight`, never shells
  `claude` — and is **free**. crontab (POSIX); dedup-guarded; hermetic test `test-graphmap-cadence.sh`. Arming is
  an operator flip (the himmel semantic row spends the station's API key on the lane, the Luna row
  draws the subscription usage budget — the AST pair costs nothing), not auto-armed. `arm
  --luna-only` also FAILS FAST when `claude` is not resolvable on PATH at arm time — the
  scheduler's minimal PATH carries neither `graphify` nor `claude` by default, and graphify's
  claude-cli backend shells the local `claude` CLI internally at fire time; a himmel-only arm needs no
  `claude` binary. claude-cli itself needs no
  credential (it authenticates via the operator's own Claude Code
  subscription) — the original credential gate (kimi ->
  `MOONSHOT_API_KEY`) no longer applies now that kimi is retired, though the
  gate's machinery (`.env`-only, no bare shell-export) still covers any
  API-key backend an operator might hand-edit `BACKEND` to. Without the
  PATH check an arm could report ARMED while every weekly run failed
  unattended:
  `bash scripts/luna/graphmap-cadence.sh arm` (`--luna-time` / `--himmel-time` /
  `--vault` / `--force` / `--dry-run` / `--ast-only`). A bare arm registers the
  HIMMEL rows only; the Luna graph tasks are off by default, until graphify shows value over qmd on the vault for its cost, and come only from `arm --luna-only`.
  `--ast-only` arms/dedup-checks ONLY the free structural (AST) task of the
  scope being armed (himmel's on a bare arm, Luna's with `--luna-only`),
  skipping that scope's semantic task (and its backend credential
  requirement) entirely — a pre-existing semantic task, if any, is left
  untouched. Lets the free jobs re-arm independently of the choice of
  semantic backend/egress. To ADD a missing semantic task later,
  re-arm WITHOUT `--ast-only` and WITH `--force` — a plain re-arm (no
  `--force`) dedup-blocks on the already-armed AST task instead of adding
  the missing semantic task.
  `status` also prints a per-log **run summary**: the
  `tokens:` totals when the run finished, otherwise `NO tokens summary`, plus
  the last chunk reached and the count of hollow responses (each of which graphify bisects), with
  a `HOLLOW-BISECT STORM` marker past one chunk's worth (>15). graphify holds
  its token counters in memory and prints them only on the normal write path,
  so a run killed by the run deadline — or by a reboot, as on 2026-08-17 —
  leaves no totals to emit; the summary is reconstructed from the log after the
  fact so it survives any termination mode. The run itself is bounded by
  `GRAPHIFY_RUN_DEADLINE_SECONDS` (default 7200) in `refresh-graph-map.sh`.

---

## qmd reindex cadence (`scripts/luna/qmd-*.sh`)

Keeps the qmd search index from going silently stale. The index once sat 5 days
stale (luna `lastUpdated` 2026-06-22 with `needsEmbedding: 0`) while notes
written that week were simply not searchable — every qmd-backed workflow
(compounding, ingest, synthesis, recall) answered off a stale index and nothing
signalled it. Same runner/scheduler split as the graphify pair above.

- `scripts/luna/qmd-reindex.sh` — the RUNNER. `qmd update` (re-index changed
  files) then `qmd embed` (generate missing vectors), then a COMPLETENESS ASSERT:
  a second `qmd embed` that must report "All content hashes already have
  embeddings". That assert is the point — `qmd embed` has a session cap
  (`--timeout`, default 30 min), and a run that hits it exits 0 having embedded
  only PART of the pending set, leaving vectors lagging lex: the same silently-
  wrong state with a fresher timestamp. Distinct exit codes (3 update failed,
  4 embed failed, 5 embed incomplete) so a scheduler log says which half broke.
  Scope is ALL configured collections — `qmd update`/`qmd embed` default to
  everything and take `-c` only to NARROW, so nothing is hardcoded and a
  collection added later needs no edit. `--qmd-bin` pins the executable (the
  scheduler fires with a minimal PATH that lacks bun's bin dir); `--dry-run`
  previews. Does NOT fence the qmd MCP daemon. What was actually observed
  (2026-07-25): with the daemon running, a full `qmd update` + `qmd embed`
  completed without error and the daemon was still serving on the same PID
  afterwards. That is a process-survival + no-error observation, NOT a
  concurrency proof — nothing exercised reads racing the writes. It is the
  basis for not fencing today; if a fence is ever needed it belongs in the
  runner, not the scheduler. Hermetic test `test-qmd-reindex.sh` (stubs qmd).
- `scripts/luna/qmd-cadence.sh` — the scheduler that arms it. Deterministic-script
  shape (the graphmap sibling, NOT a pipeline-cadence job): no claude session, no
  NUL stdin, no `--settings` fragment, so the Claude invocation billing rule does not apply at all.
  `arm`/`status`/`disarm` register ONE daily task, `HIMMEL-Qmd-Reindex`
  (default 05:00 local — AFTER the pipeline jobs that WRITE to the vault
  (Harvest 02:00, Synthesize 03:00, Health 04:00) so the reindex picks up what
  they wrote instead of racing them, and clear of the graphmap slots 13:00/13:20).
  A full local refresh measured 16s + 24s, so daily is cheap. crontab (POSIX);
  dedup-guarded; hermetic
  test `test-qmd-cadence.sh`. Arming is an operator flip, never auto-armed:
  `bash scripts/luna/qmd-cadence.sh arm` (`--time` / `--force` / `--dry-run`).
  **Migration for already-armed receivers:** an already-armed receiver cadence keeps its
  persisted runner; a plain `arm` refuses the existing task rather than replacing
  it. After upgrading, the operator must run
  `bash scripts/luna/qmd-cadence.sh disarm`, then
  `bash scripts/luna/qmd-cadence.sh arm` (or replace it directly with
  `bash scripts/luna/qmd-cadence.sh arm --force`). Supply the previous `--time`,
  `--hourly`, and `--qmd-bin` settings if needed; do not pass the retired
  `--ship-to` option. This replaces the old ship runner with local reindexing;
  upgrading the checkout alone does not migrate scheduled tasks.
- `scripts/luna/luna-index-hygiene.sh` — keeps graphify's own output out of the luna
  index. Adds `graphify-out/**`, `60-Maps/graph/**` and the verdict scratch trees to the
  collection's `ignore:` list in the qmd config, adds the graph export and `graphify-out/`
  to the vault's `.graphifyignore` (read by the hourly AST run), and with `--offload-root`
  MOVES the stale in-vault `graphify-out/` to `<root>/graphify-snapshots/` (never rm;
  refused while a promote lock is held or a file changed in the last 24 h). Dry-run unless
  `--apply`; idempotent. Operator-run:
  `bash scripts/luna/luna-index-hygiene.sh --vault <vault> --qmd-config <index.yml> --apply`
  (`--collection` defaults to `luna`), then `qmd update`. The `60-Maps/graph/` export itself
  is never touched. Hermetic test `test-luna-index-hygiene.sh` (real qmd on a scratch index).
  It also ignores the librarian's cold trees (`handovers/**/archive/**`, `sessions/_archive/**`)
  in `luna` and adds the `luna-archive` qmd collection over them, so `qmd -c luna-archive`
  still finds an archived doc.
- `scripts/handover/librarian.sh` — keeps the bucket top level short. A group of top-level
  files (a chief doc with its manifest, sidecars and lock files; a worker doc with its
  `-RESUME*`, `-HANDOFF*`, `-judge-*`, `<stem>.*` siblings and label-joined launcher; or
  one file) moves into `<bucket>/archive/YYYY-MM/` with one `_index.md` line each when no
  member is pinned (K1 to K12: a held queue lock, a pending arm, a live process, a live
  chief's manifest, an open T3 binding, a 30 minute grace, a fixed-path reader in himmel,
  a ledger in use, a held flock, a doc a live session names, a recent cloud route). The
  dry run prints `KEEP <pins> <file>` or `MOVE <file> -> <dir>/` per file and the
  `top-level: now= projected=` counts. Relative links are rewritten in a moved doc, never
  in one that stays. The `specs/` tree and other folders are never read. Sessions older than 30 days go to
  `sessions/_archive/YYYY-MM/`, auto-arm notes older than 7 days to
  `<root>/archive/auto-arm-status/YYYY-MM/`. Moves only, never a delete or an overwrite; an
  untracked bucket file moves by rename; a clash takes a `.dup-<n>` name. Dry run unless
  `--apply`: `bash scripts/handover/librarian.sh` prints the move list. The first live
  `--apply` needs the luna auto-committer and Obsidian sync paused. Test `test-librarian.sh`.
- `scripts/handover/librarian-cadence.sh arm|status|disarm` — the cron schedule around the
  librarian (every 15 minutes; `--every-days N` for daily 04:23 every N days), with a flow-run row per fire and a
  cadence alert on failure. The runner is a dry run unless armed with `--apply`. Arming is an
  operator act. Test `test-librarian-cadence.sh`.
- `scripts/handover/librarian.sh --require-cited DIR` — the opt-in compounding gate (off by
  default): a bucket doc moves only when its ticket key appears as a whole token in some
  `*.md` under DIR (the weekly notes and themes `compound-distill.sh` writes); otherwise it
  stays with a `SKIP uncited` line and the summary gains `uncited=N`.
- `scripts/handover/compound-extract.sh` — the deterministic extract step of the weekly
  compounding pass. Read-only, no LLM: one JSON line per ticket key for the finished
  bucket-root docs modified within `--since-days` (7), holding only the FINDING, BLOCKED,
  HALTED, WRAPPED, RESOLVED and READY bullets (capped), the newest PR number and sha, and the
  last two mirror comments. Never a doc body. Test `test-compound-extract.sh`.
- `scripts/handover/compound-distill.sh` — the distill step: ONE `claude -p` sonnet run
  (`--output-format json`, `--permission-mode plan`, no tools) over the extract plus the
  existing theme notes, validated against `compound-schema.json`. A billed run, so it needs
  `--billed` or `HIMMEL_BILLED_OK=1`; the input is estimated and refused above `--max-tokens`
  (250000), and a non-`PROCEED` usage-preflight is a quiet skip. The default dry run writes the
  weekly note, up to 10 theme notes and a `proposals-<week>.md` under `--review-dir`; `--apply`
  writes them under `--out-dir`. Never writes CLAUDE.md, MEMORY.md or `specs/lessons/`. Test
  `test-compound-distill.sh` (stub claude, no paid run).
- `scripts/eval/qmd-quality/qmd-quality-cadence.sh run|arm|status|disarm`
  — the weekly retrieval-quality drift check. `run` scores the
  golden set with `qmd-quality.sh --scope golden` (read-only snapshot of
  the index, deleted after the run; the repo-safe set is
  `scripts/eval/qmd-quality/golden/himmel.jsonl`, 192 queries over the himmel
  docs, and `qmd-quality.sh` refuses a set under `QMD_QUALITY_MIN_QUERIES`,
  default 150), appends each mode's hit@1 / hit@5 / MRR to
  `~/.himmel/state/qmd-quality/metrics.tsv`, and alerts through
  `scripts/luna/cadence-alert.sh` when a mode's MRR drops by more than
  `QMD_QUALITY_DRIFT_MRR` (0.05) from the previous run, or the eval fails. Off
  until an operator arms it: `bash scripts/eval/qmd-quality/qmd-quality-cadence.sh
  arm --golden <golden.jsonl>` (default Sunday 06:00, after the 05:00 reindex;
  `--day` / `--time` / `--index` / `--force` / `--dry-run`). Cron only; not in
  the wizard registry. Test: `test-qmd-quality-cadence.sh`.
- `scripts/eval/qmd-quality/qmd-burst-proof.sh` — an on-demand proof, not a
  cadence: fires 10 parallel `vec` queries at the qmd daemon MCP endpoint and
  prints a table plus `BURST-PASS` (every call a result within
  `QMD_BURST_LIMIT` seconds or a `Busy` reply within `QMD_BURST_BUSY_MAX`) or
  `BURST-FAIL`. Exit 2 for no daemon or an unreadable reply. Run it once after a
  daemon or pin change. Test: `test-qmd-burst-proof.sh`.

---

## Upstream drift-fix cadence (`scripts/upstreams/`)

The REPAIR half of the nightly `fork-drift` drift-detection Action
(`check-plugin-drift.sh`), which only detects and files a tracking issue. The
repair runs locally, not in CI.

- `scripts/upstreams/apply-drift-bump.sh <name> <new-version> [--dry-run]` —
  deterministic pin bumper for one `tag_release`/`mode: base` entry in
  `scripts/upstreams.json`. Moves the in-repo pin literal (the entry's new
  optional `version_pin: {file, template}` field) and `synced_base` together,
  then re-parses and verifies; restores both files byte-identical on any
  failure. No network — the caller passes the target version in. Exit codes:
  `0` bumped, `1` already current, `2` usage/registry error (including a
  refused downgrade), `3` SKIP — no `version_pin` declared, not auto-bumpable
  (qmd is the standing case: its pin is a fork SHA, not a version), `4` bump
  failed (both files restored). Hermetic test: `test-apply-drift-bump.sh`.
- `scripts/upstreams/apply-tool-upgrade.sh <name> [target-version] [--dry-run] [--unattended]` —
  the `mode: probe` counterpart: upgrades an INSTALLED vendor CLI (rtk)
  whose version lives on the machine, not in the repo, so there is
  no pin to move and no PR to open. Runs the entry's `upgrade.command` (an argv
  ARRAY, executed as argv — never through a shell), then RE-PROBES and requires
  the version to have strictly advanced: a command that exits 0 without moving
  the version is rc `4`, not success. Pass `target-version` (from the drift
  guard's BEHIND line) whenever you have it — the cadence always does. Without
  it, "already the newest release" and "the upgrade silently did nothing" are
  indistinguishable from inside the script, so an unchanged version reports rc
  `1` with the claim marked unverified instead of guessing; with it, not
  reaching the target is a hard rc `4`. `--unattended` — which the cadence always
  passes — refuses any entry not marked `upgrade.unattended: true`. That is the
  structural gate for the per-entry policy; read the registry for who is gated
  rather than trusting this line. As of 2026-07-28 rtk is
  `unattended: true`: the operator approved it
  that day, overriding its Tier B default (the entry's note records the
  reservation and the revert path). Exit codes: `0` upgraded,
  `1` already current, `2` usage/registry/**tool not installed** (it upgrades,
  it never bootstraps), `3` SKIP (no `upgrade` block, or operator-triggered
  only), `4` ran but the version did not advance. Hermetic test:
  `test-apply-tool-upgrade.sh`.
- `scripts/upstreams/resync-fork.sh <name> [--target <ref>] [--dry-run] [--push]`
  — the FORK counterpart, and the only honest repair for that class. When
  upstream tags past a fork's `synced_base`, bumping `synced_base` would claim a
  base the fork never rebased onto, so instead this rebases the fork's own delta
  onto the new upstream base **in a scratch clone**, audits that the delta is
  still strictly additive, and reports the resulting SHA. It never edits the pin
  and never writes to a remote without `--push` (which itself refuses a
  conflicted or non-additive rebase). Driven by a `fork` block on the registry
  entry (`fork_repo`, `upstream_repo`, `pin_file`, `pin_template`, `work_dir`).
  Exit codes: `0` clean + additive, `1` already on target, `2`
  usage/registry/tooling, `3` SKIP (no `fork` block), `4` CONFLICTED,
  non-additive, or a pin-literal failure (`PIN_FILE_MISSING`/`PIN_NOT_FOUND`/
  `PIN_AMBIGUOUS`, a stale registry pin — not a rebase judgment call) — a human
  decides. Hermetic test: `test-resync-fork.sh`.
- `scripts/upstreams/update-marketplaces.sh [--check]` — re-syncs
  the installed Claude Code marketplaces that nothing else refreshes: the
  `mkt-manual` rows in `~/.claude/plugins/known_marketplaces.json` (`autoUpdate`
  off), which `check-plugin-drift.sh` reports BEHIND as `mkt:<name>` and which
  `/drift-fix` used to ignore because a marketplace re-sync is not a version bump
  and carries no repo diff. `autoUpdate:true` rows are skipped (Claude Code
  refreshes them at session start) and `himmel` is skipped twice over — it is
  chain item 2 of `himmel-update.sh`, where a failure must ABORT the update
  rather than be isolated. **Failure-isolated by design:** every row is attempted
  regardless of what the previous row did, and failures are reported together at
  the end. Exit codes: `0` all selected rows updated or none selected, `1` at
  least one row failed (the rest were still attempted), `2` cannot run (no
  `claude`, no `python3`, unreadable/malformed registry) — distinct from `1`
  because "could not look" is not "looked and found something broken". Both front
  doors call this one implementation: `himmel-update.sh`'s advisory block and
  `/drift-fix` step 2B. Test seams `DRIFT_KNOWN_MARKETPLACES` /
  `HIMMEL_UPDATE_CLAUDE_BIN`; hermetic test: `test-update-marketplaces.sh`.
- `scripts/upstreams/drift-fix-cadence.sh arm|status|disarm` — arms TWO daily
  local scheduled tasks (crontab on Linux/macOS; sibling of
  `pipeline-cadence.sh`), each firing an INTERACTIVE
  `claude --model <M>` session (never `-p`/`--print`):
  `HIMMEL-DriftFix` at 05:00 on the `/drift-fix` runbook, and
  `HIMMEL-ForkResync` at 05:30 on `/fork-resync`. Two jobs rather than one
  because a fork re-sync can legitimately end "conflicted, a human must decide",
  and a stuck re-sync must not block routine pin bumps; ONE script rather than
  two because the arm/status/disarm machinery (dedup, fail-closed crontab
  reads and runner restoration) is the
  part that is hard to get right and must not be copy-pasted. Flags (arm only):
  `--time HH:MM` (drift job, default 05:00), `--resync-time HH:MM` (default
  05:30), `--model` (default sonnet), `--force`, `--dry-run`. Dedup-guarded;
  hermetic test `test-drift-fix-cadence.sh`. Arming is operator-invoked:
  `bash scripts/upstreams/drift-fix-cadence.sh arm`.

## Upstream-watch cadence (`scripts/upstreams/`)

Replaces the resident interactive-claude poller that used to check himmel's
open upstream PRs/issues every 20 minutes: it checks them once a day, with
no resident poller and no tokens. Pure bash + `gh` +
`jq`, delta-gated, zero tokens on a no-delta day — it never invokes `claude`.

- `scripts/upstreams/upstream-watch.sh` (no args) — inventories open
  PRs/issues authored by the operator (paginated `GET search/issues`, main first;
  public-only pool fallback on refusal), excluding the operator's own repos. Per item:
  comment count + most recent non-self comment, review count, CI conclusion
  read at the item's CURRENT head SHA (never a possibly-stale rollup field,
  the same method the earlier upstream-sweep report used),
  mergeable/mergeStateStatus, and closed/merged disposition once an item
  vanishes from the open search. Diffs against
  `~/.himmel/upstream-watch/last_seen.json` and — only on an actual delta —
  writes a dated report under `handover_root` (`specs/reports/upstream-watch-
  <date>.md`) and sends one Telegram line via the existing sanctioned relay
  (no new poller). Positive control: 0 items now against a nonzero last-seen
  count is treated as an instrument failure, never as "everything closed" —
  refuses before any per-item enrichment call and leaves the state file
  untouched. Exit codes: `0` no delta, `10` delta found (report + Telegram
  sent, best-effort), `2` instrument failure (gh auth/rate-limit/parse, the
  positive-control refusal, or a broken `handover_root`/report write on a run
  that DID find a delta — state is left UNTOUCHED in that last case too, so
  the same delta is retried next run instead of being permanently marked
  "seen" with no report ever written for it).
  Test seams `UPSTREAM_WATCH_GH` / `UPSTREAM_WATCH_ME` /
  `UPSTREAM_WATCH_STATE_DIR` / `UPSTREAM_WATCH_HIMMEL_ROOT`; hermetic test
  (7 cases): `test-upstream-watch.sh`.
- `scripts/upstreams/upstream-watch-cadence.sh arm|status|disarm` — arms ONE
  daily local scheduled task (crontab on Linux/macOS;
  structural sibling of `drift-fix-cadence.sh`, one job instead of two because
  `upstream-watch.sh` has no "conflicted, a human must decide" branch to
  isolate) that runs `bash scripts/upstreams/upstream-watch.sh` directly —
  never `claude`, no `--model` flag, so the Claude invocation billing rule does not apply even
  indirectly. Default fire time 06:00 local, after drift-fix's 05:00/05:30.
  Self-registers with the observability registry
  (`scripts/lib/observability-registry.sh`) on arm/disarm so `himmel-doctor`'s
  C24 check reports the cadence (unlike `drift-fix-cadence.sh`, which
  registers nowhere). **Test/smoke-test trap (caught live):** the
  observability-registry path is NOT scoped by any `UPSTREAMWATCH_*` seam —
  only by the registry's own `HIMMEL_OBSERVABILITY_CONFIG`. A hand smoke-test
  of `arm` that omits it registers a REAL expected task in
  `~/.himmel/observability.json`; an unmatched `disarm` (or none at all)
  leaves it there and pages on the resulting scheduled-task-missing alert.
  Every test/smoke invocation must set `HIMMEL_OBSERVABILITY_CONFIG` to a
  scratch path. `disarm` unregisters unconditionally, including its "nothing
  armed" no-op path, so a stale registry entry with no matching live task
  (e.g. the task was deleted outside this script) still gets cleaned up.
  Flags: `--time HH:MM` (06:00 default), `--force`, `--dry-run`. Dedup-guarded;
  hermetic test: `test-upstream-watch-cadence.sh`.
  `--arm-on-delta` (an
  interactive claude worker launched from the delta report) was deliberately
  **not** implemented — deferred to a follow-up ticket rather than shipped as
  a dormant flag, since the launch surface (mission-doc generation, model pin,
  workspace pre-trust) is real scope for an already-sized worker. Arming is
  operator-invoked: `bash scripts/upstreams/upstream-watch-cadence.sh arm`.
- `scripts/doctor-cadence.sh run|arm|status|disarm` — the daily
  `himmel-doctor` run, so a standing FAIL is seen in a day, not nine.
  `run` executes the doctor from the **primary** checkout
  (resolved through git-common-dir; a worktree run gives false C16 reds) and
  keeps `last.tsv` / `alerted.tsv` / `counts` under
  `~/.himmel/state/doctor-cadence/` (`himmel-doctor.sh` itself
  judges the primary checkout from any cwd and a full run there writes
  `last.tsv` + `counts` together; `--root <path>` judges another checkout and
  writes nothing). A FAIL, or a WARN id absent from `alerted.tsv` (the set this
  script last alerted on; an ad-hoc doctor run never moves it), goes to Telegram through `scripts/luna/cadence-alert.sh`; the
  first-ever run is a baseline (FAILs only); a doctor that prints no Summary
  line alerts too. `hud-custom-lines.sh` shows `himmel-doctor  N FAIL  M WARN` from
  `counts` (read-only, silent when absent or clean). Registered in
  `cadence-registry.json` as `doctor`; cron only.
  Report-only: repair is `himmel-update`'s drift pass. Arming is
  operator-invoked: `bash scripts/doctor-cadence.sh arm`. Test:
  `scripts/test-doctor-cadence.sh`.
- `scripts/luna/vault-sweep-cadence.sh arm [--vault <p>] [--force] [--dry-run]|run|status|disarm`
  — the vault's committer. Cron fires a generated runner every 10 min; it takes
  `<git-dir>/vault-writer.lock` (`flock -n`), exports `LUNA_VAULT_AUTOSYNC=1`
  and runs the template's `vault-autosync.sh` from the vault, so the vault
  commits (through its pre-commit hooks, never `--no-verify`) and pushes with
  Obsidian closed. `arm` refuses while `github-sync` is enabled in the vault
  (one writer). A refused commit older than `LUNA_VAULT_STALL_THRESHOLD_MIN`
  (default 45) goes through `scripts/luna/vault-stall-chief.sh` as one line
  naming hook, file and reason: the live chief's inbox first, Telegram only when
  no chief is live. A push that fails on two runs in a row goes through the same
  sink once per episode, saying to pull the remote branch and then push; while
  that episode is open, a run with nothing new to commit still retries the push.
  Test: `scripts/luna/test-vault-sweep-cadence.sh`.
- `scripts/luna/vault-stall-cadence.sh run [--vault <p>] [--dry-run]|arm|status|disarm`
  — every 15 min, catches a vault auto-commit stall (staged paths
  plus a last commit older than `VAULT_STALL_MIN`, default 25 min) and
  reproduces the refusal with `git hook run pre-commit` (the content fixers
  are SKIP-ed, so nothing is rewritten). It remediates only two classes, and
  only under `handovers/`. A shellcheck or check-json finding gets the
  canonical `^handovers/` exclude. A gitleaks finding whose secret fully
  matches one entry of a CLOSED shape list (lock token, 40-hex sha, revision
  token, the template's own regexes) gets that regex in `.gitleaks.toml`.
  Remediation is all-or-nothing: the edits are applied, the hook re-run, and
  `git commit --only` takes just the config files; the staged backlog is left
  to the next sync. Anything else alerts through
  `scripts/luna/cadence-alert.sh` with rule, file and line only, never the
  secret, and commits nothing. A completed repair is reported in one line
  (hook, files, what changed) to the live chief's inbox, Telegram only when no
  chief is live (`scripts/luna/vault-stall-chief.sh`, kind
  `cadence:vault-stall-repair`). The cadence skips as `busy` while
  `.git/index.lock` exists, the vault sweeper holds `<git-dir>/vault-writer.lock`
  or another run holds its flock. Each class is
  remediated at most once per 24 h: a repeat stall alerts instead
  (`~/.himmel/state/vault-stall/`). Never `--no-verify`, never
  `pre-commit install`. Registered in `cadence-registry.json` as `vault-stall`
  and in the observability registry, so doctor C24 reports it when it is armed
  but absent from cron. Arming is operator-invoked:
  `bash scripts/luna/vault-stall-cadence.sh arm`. Test:
  `scripts/luna/test-vault-stall-cadence.sh`.

---

## Multi-vault upgrade engine (`scripts/luna-upgrade-all.sh`)

Multi-vault luna template upgrade sweep. The MULTI-vault layer
above the proven single-vault engine (`templates/luna-second-brain/scripts/upgrade.sh`).
Operator-invoked on demand via `/luna-upgrade-all` or directly.

- `scripts/luna-upgrade-all.sh` — Discover candidate luna-second-brain vaults
  from the registry (`~/.claude/luna-vaults.json`) and a depth-1 scan of
  `--roots` (default `~/Documents`); classify each as `luna-family` / `unstamped`
  / `not-a-vault` (classification: what the vault IS); dry-run sweep per
  luna-family vault using himmel's `upgrade.sh`; and emit a per-vault table
  (sweep state: `already-current` / `clean-upgrade` / `conflict` / `error`,
  from→to versions, dirty flag). Note: classification (`luna-family`/`unstamped`)
  describes vault identity; sweep state describes the upgrade outcome for
  `luna-family` vaults only. `unstamped` appears as a porcelain row with empty
  from/to/dirty columns (no sweep performed for unstamped vaults).
  Apply is always per-vault and operator-confirmed. Creates a timestamped backup
  under `~/.claude/luna-upgrade-backups/<vault-slug>/<UTC-ts>/` before any write.
  Subcommands: `sweep [--roots] [--registry] [--template-dir] [--porcelain]`,
  `apply --vault <path> [--template-dir] [--force-unstamped]`,
  `restore --vault <path> [--from <ts>] [--list]`.
  Output signals: `BACKUP\t<dest>`, `OK\t<vault>`, `SKIPPED-DIRTY\t<vault>`,
  `PARTIAL\t<vault>`, `CONFLICT\t<vault>\t<sidecar>`, `RESTORED\t<vault>\t<ts>`.
  Primary surface: `/luna-upgrade-all` (skill: `obsidian-triage:luna-upgrade-all`
  — runbook at `marketplace/plugins/obsidian-triage/skills/luna-upgrade-all/SKILL.md`).
  Bash 3.2-safe; cross-platform (macOS + Linux).

---

## CI Workflow + Runner (`scripts/ci/`)

GitHub Actions workflow (`.github/workflows/ci.yml`) and the
helper scripts it calls. It runs on pull requests, on manual dispatch and on
scheduled sweeps.

- `scripts/ci/check-no-secrets.sh` — asserts no `${{ secrets.* }}` interpolation in `.github/workflows/`. Enforces the secret-free rail: all CI jobs run with zero credentials.
- `scripts/ci/codeowner-review-gate.mjs` + `.github/workflows/codeowner-review-gate.yml` — the `codeowner-review-gate` status check: code-owner review is mandatory for OUTSIDE PRs only. PASS when the author has write/maintain/admin permission (bots never count), else every code owner `.github/CODEOWNERS` assigns to the changed paths must have a latest review that is APPROVED on the current head. The workflow (`pull_request` + `pull_request_review`, read-only token, no checkout, no third-party action) fetches the script and CODEOWNERS from the BASE commit, so a PR cannot rewrite its own gate or owners; a missing script fails closed on every base (no bootstrap exemption). Every unverifiable input FAILS (exit 1 policy, 2 error). Suite: `scripts/ci/test-codeowner-review-gate.sh` (offline fixtures, stub-`gh` live mode, static workflow assertions with negative controls).
- `scripts/ci/run-shell-tests.sh` — discovers and runs all hermetic `test-*.sh` suites under a scan-root. Maintains a `SKIP_LIST` ledger of suites that need a live VM, hermes runtime, or network — none of which exist on a bare runner. Flags: `--list` (plan without running), `--skip-extra <relpath>` (ad-hoc skip). Exit 1 on any failure, **exit 2 = refused** (see the lock below), **exit 6 = refused scan-root mismatch** (the caller sits in a different git work tree than the script's, or the scan root lies inside one; own code so it is not mistaken for a held lock). Harness guards added later:
  - **Machine-wide lock.** Concurrent runs test the same tree and starve each other, so the second one refuses with exit 2 and names the holder (or, with `SUITE_LOCK_WAIT` set, queues for it visibly — see below). Re-entrant for nested invocations, and **keyed by scan root** — a scoped subtree run does not queue behind a full-tree one. The key is the scan root *as given*, not its absolute path, so runs launched from different worktrees still serialise against each other. Abandoned locks are reclaimed under an exclusive `.claim`; a lock path that is a symlink, or a directory holding anything but the lock's own `owner` file, is refused rather than touched.
  - **Per-suite cap** (`SUITE_TIMEOUT`, default 600s, with a per-suite table for measured slow suites) — escalates TERM → grace → KILL across the suite's whole process group via `scripts/lib/proc-tree.sh`, so descendants die with it rather than being orphaned.
  - **Whole-run budget** (`SUITE_RUN_BUDGET`, default 7200s) — stops between suites and names what did not run; a truncated run exits non-zero rather than reporting green. It was described here as a runaway backstop, but measurement showed otherwise: 397 suites are discovered, 381 run, and the 2026-08-29 reference run spent its whole 7200s on real work while reaching 174 of them, so on this hardware the budget bounds an *ordinary* run.
  - **Resume rotation** (`SUITE_ROTATE`, default 1) — discovery is sorted, so a truncated run used to drop the *same* 207-suite tail forever (all of `scripts/lib`, `scripts/luna`, `scripts/machine-setup`, `scripts/parity`, `scripts/statusline`, `scripts/upstreams`). A truncated run now records the first suite it did not reach; the next run over the same scan root starts there and wraps to the top, covering the whole ring across ~3 budget windows. It **reorders, never filters** — a single run's suite set is unchanged — and truncation still exits 1, so the blind spot becomes temporary without a partial run reading as a pass. Inert with no cursor on disk (so a fresh CI container is byte-identical to before); `SUITE_ROTATE=0` disables it, `SUITE_ROTATE_STATE` overrides the cursor path (default `$HOME/.himmel/himmel-shell-suite-<scan-slug>.cursor`, deliberately not `TMPDIR`, which `tmp-sweep.sh` clears).
  - **Stdin isolation** — suites run with stdin on `/dev/null` and the runner reads its list on fd 3, so no suite can block an unattended run on a prompt or consume the remaining suite list.
  - **Visible wait** (`SUITE_LOCK_WAIT`, default `0`). The runner never used to wait at all: a held lock refused on sight, so workers hand-rolled their own retry loops and a *queued* worker became indistinguishable from a *parked* one (opposite remedies — patience vs a nudge — and getting it backwards is how a coordinator creates a second-writer race). Set it to a number of seconds and the run queues instead, printing a repeating `WAITING:` line every `SUITE_LOCK_WAIT_INTERVAL` seconds (default 60) that names the **current** holder's pid/host/elapsed hold plus how long this run has waited; `ACQUIRED:` on success, and the full `REFUSED` verdict plus exit 2 when the budget runs out. Every attempt is the unmodified acquire, so staleness/CAS/takeover behaviour is unchanged — this adds a cadence and a heartbeat, not a second way to get the lock. Default `0` keeps the historical refuse-on-sight *behaviour* — same decision, same exit 2, no waiting. The refusal TEXT is not byte-identical: it gains three lines naming `SUITE_LOCK_WAIT` as the way to queue instead, so anything asserting on the exact refusal output sees them.
  - Other env: `SUITE_LOCK=0` (opt out of the lock), `SUITE_LOCK_DIR` (override the lock path), `SUITE_LOCK_TTL` (default 4h). Those durations must be positive integers; `0` is rejected, since for each of them it would disable the guard it configures. `SUITE_LOCK_WAIT` is the deliberate exception — a budget rather than a guard, where `0` legitimately means "do not queue" (a malformed value falls back to `0`, never to an unbounded wait).
  - **Per-suite temp root** — each suite runs with `TMPDIR`/`TMP`/`TEMP` pointed at its own `himmel-suite.XXXXXX` dir, which the runner deletes after the suite (or after the watchdog kills it). A terminated suite never runs its own cleanup traps, so without this it left every `mktemp` behind: /tmp on the dev box reached ~149,600 entries that way.
- `scripts/ci/tmp-sweep.sh` — lean-invoke sweep of himmel's own leftover fixture trees out of `$TMPDIR`. **Dry-run by default**; `--apply` deletes, `--older-than <hours>` (default 6) is the age floor, `--root <dir>` overrides the temp root, `--bytes` adds a (slow) reclaimable-size figure, `--include-bare-mktemp` opts into `tmp.XXXXXX` (coreutils mktemp's default template — not exclusively ours, so it is off by default). Matches only top-level entries whose name starts with one of a derived allow-list of our own `mktemp`/`mkdtempSync` prefixes; never follows or removes symlinks; resolves the root with `pwd -P` and refuses anything that is not at or under `$TMPDIR`/`$TEMP`/`$TMP`/`/tmp`/`/var/tmp`. Every allow-list entry is a complete `mktemp`/`mkdtempSync` template prefix, or the shared fixed part of a family of them (`bench-run-batch-`, `lane-bank-`) — never a bare family stem. Exit 2 on usage error or a refused root; exit 3 when `--apply` left matched entries behind (the survivor count is on stderr — dry-run never returns it). Suite: `scripts/ci/test-tmp-sweep.sh`.
- `scripts/ci/orphan-census.sh` — **read-only** census of orphaned himmel suite/probe processes (dead parent + a command line naming a script inside *this* checkout + older than `--min-age`, default 10 min). The checkout anchor is the primary root, derived from the script's own location with any `.claude/worktrees/<name>` suffix stripped, so it covers the primary and every worktree. The script must be root-prefixed, or named relative to a `cd` into the root on the same line (`cd <root> && bash scripts/…`, the live shape), and in both cases actually run by an interpreter — an editor or scanner holding a suite file open is not a suite process; a same-layout foreign repo, a foreign absolute script that merely shares the line, and a bare relative invocation with the root nowhere on the line are all left unclassified. It reads processes via `ps`; `check-ci` / `merge-on-green` watchers are listed as `WATCHER` and never reaped. `--reap` exists but is **operator-run** — the destructive-command hook denies process termination from a Claude session. `--reap` re-reads each PID's creation time immediately before signalling and skips with a WARN if it changed, which narrows the PID-reuse window from minutes to the microseconds between that read and the signal — it does not close it (bash signals by PID, not by handle). `ORPHAN_CENSUS_INPUT=<file>` feeds the classifier a canned `pid|ppid|age|start|cmdline` table (test seam; refuses to combine with `--reap`). Suite: `scripts/ci/test-orphan-census.sh`.
- `scripts/lib/proc-tree.sh` — terminates a background job **and its descendants** on POSIX: process-group TERM → grace → KILL, then verifies the group is actually empty. Callers must spawn under `set -m` so the job owns a process group. Used by the suite runner's per-suite cap; covered by `scripts/ci/test-suite-concurrency.sh`.

**Jobs** include `secret-scan` (check-no-secrets), `lint` (shellcheck --severity=warning over `scripts/**/*.sh`), `node-suites` (npm matrix: jira/bitbucket/himmel-run), `bun-suites` (luna-vitals bun test) and `shell-unit` (run-shell-tests.sh); `.github/workflows/ci.yml` is the full job inventory.

Full reference: [`scripts/ci/README.md`](../scripts/ci/README.md).

---

## CR Scripts (`scripts/cr/`)

Shell scripts that implement `/pr-check` sub-steps. Called by the `/pr-check` command; not invoked standalone in normal workflows.

- `scripts/cr/file-deferred-issues.sh` — reads `/pr-review-toolkit:review-pr` output, dedupes low-severity findings by content hash, and files them on the repo's tracker, tagged `cr-deferred`: one Jira ticket per run when Jira is configured, forge issues otherwise, nothing remote with no tracker (prints `tracker=jira|forge|none`). Called by `/pr-check` step 7. Idempotent; `--dry-run` mode for inspection.
- `scripts/cr/critic-first-pass.sh` — generic model-parametrized automated reviewer (supersedes retired `gemini-first-pass.sh`): diff on stdin → findings with stable `[<slug>-N]` IDs; routes through `scripts/hermes/invoke.sh`; `--model`/`--slug` flags select the model. **Senior-reviewer routing:** the gpt/codex-family critic runs under the `himmel_agent` hermes profile (main-tier SOUL) instead of the user-default junior SOUL — the junior framing produced shallow/discarded codex output. Only the gpt family by default because `himmel_agent` is Codex-provider-bound (a non-OpenAI model like the free qwen3coder anchor 400s under it); open/claude critics stay on the hermes default profile and take their senior framing from the role-prompt. Override with `CR_CRITIC_PROFILE` (applies to every family when set; `none`/empty → hermes default). `invoke.sh --profile` is fail-open (missing profile warns + falls back). Tests: `scripts/cr/test-critic-first-pass.sh` (deterministic, PATH-stubbed fake hermes).
- `scripts/cr/critic-panel.sh` + `scripts/cr/critics.json` — NIM critic panel (roster defined in `critics.json`). **`critics.json`'s `panel` holds two rows — `codex`/`gpt-6.2-sol` (tier `paid`, mode `hard`, required) and `coderabbit` (the GitHub app, `best-effort`, never dispatched by the panel) — and NO free critics; a separate `claude_floor` entry (`claude`/`claude-opus-5-5`, effort `medium`) runs only when codex is exhausted.** The free lane was **removed deliberately** — it made more trouble than it was worth: gptoss + kimi dropped 2026-07-03 (their 12%/13% ledger agreed-rate was noise), and the surviving qwen3coder anchor kept erroring rc=1. Paid-by-default is the intended posture, not drift. So `/pr-check` **auto-runs the PAID codex anchor by default** (~2min, bounded by the 240 s per-member timeout): an unset `CR_PROFILE` **AND** unset `CRITIC_PANEL_TIERS` resolve to tier filter `free` (`CRITIC_PANEL_TIERS` is the low-level override, honored ONLY when `CR_PROFILE` is unset), which matches zero rows, so the panel falls back to the paid anchor — **spending the OpenAI subscription usage budget on any default run that actually runs the panel** — skipped, and therefore free, on an empty diff or `CR_PROFILE=none` (an accepted cost). Note this fallback also bypasses the triviality gate, which only fires when `paid` is already IN the tier filter. `CR_PROFILE=none` = instant claude-only (skip panel). `CR_PROFILE=thorough` = adds the `thorough` tier (currently EMPTY — kept for future heavier critics). `CR_PROFILE=paid` / `free,paid` = the paid codex critic. Any other value is the tier filter verbatim. **`CR_PROFILE` is authoritative:** `/pr-check` loads it from `.env` and the panel derives its tiers from it directly — it wins over the low-level `CRITIC_PANEL_TIERS` override (honored only when `CR_PROFILE` is unset). This closed a drift where a run hand-scoped the panel to free-only and silently dropped the paid critic. Retired the gemini-only CR lane. Per-member hang protection via `CRITIC_TIMEOUT_SECS` — default **240 s**, which is ALSO the fallback when the supplied value is non-numeric or ≤0 (the panel warns and uses 240 rather than failing). It was raised from 150 s after codex + qwen3coder were seen clipping at 150 s. It needs the `timeout` binary, but does not *require* it: when `timeout` is absent the panel prints "per-member hang protection disabled" and runs each member **unbounded**.
- `scripts/cr/ledger-append.sh` — appends `finding` / `avail` / `usage` records to the CR ledger (`cr-critic-scores.jsonl`); called by `/pr-check` adjudication step. The `usage` kind records a chars/4 **estimated** token count for a critic (hermes does not expose real usage through the one-shot sanctioned script); written best-effort by `critic-first-pass.sh` when `CR_USAGE_LOG=1`. The `score` kind is one row per COMPLETED critic run (rc 0 or the all-dropped rc 4; a failed run writes none): `critical`/`important`/`suggestions` counts (+ `dropped`), `model`, `head`, and `raw_path` — so a clean 0/0/0 verdict is distinguishable from a non-run. `critic-first-pass.sh` writes it, and keeps the raw critic response at `raw_path` under `cr-panel-raw/` beside the ledger (`<head12>.<slug>.<diff|artifact>.<UTC ts>.<pid>.raw`, mode 0600); files older than `CR_RAW_RETAIN_DAYS` (default 30) are pruned on each write — no separate sweeper process. Fail-open: a raw/ledger write failure warns and never changes the critic's stdout or exit code. Every ledger reader filters on `kind`, so a `score` row changes no gate verdict.
- `scripts/cr/cr-scores.sh` — generates a per-critic correctness scorecard from the ledger; surfaced via `/cr-scores`. Adds an estimated-token Usage section (per-model + cumulative) when the ledger holds `usage` records.
- `scripts/cr/export-cr-training-data.py` + `scripts/cr/prefilter-rerank.py` — offline CR dataset exporter and post-critic shadow-mode confidence annotator (`Alibaba-NLP/gte-reranker-modernbert-base` INT8 ONNX under `~/.himmel/models/cr-prefilter/`; `crit`, `imp`, and escape-class findings are structurally protected, and missing weights degrade to a clean no-op). Tests: `scripts/cr/test-export-cr-training-data.py`, `scripts/cr/test-prefilter-rerank.sh`. Reference: [internals/colab-gpu-lane.md](internals/colab-gpu-lane.md).

## OpenRouter free-tier watcher (`scripts/openrouter/free-watch.sh`)

Lean-invoke (no hook/daemon) watcher for free-model CHURN on OpenRouter —
the risk under the free-only policy (the $20 top-up is NEVER spent; it only
unlocks the 1000 free-req/day tier; panels pin `:free` ids exclusively).
Fetches the public catalog (no auth), keeps the `:free` subset, snapshots to
`~/.himmel/openrouter-free-catalog.json`, diffs vs the last run
(new/delisted free models), checks every OpenRouter model pinned in the CR
registry (overlay `critics.local.json` > shipped `critics.json`) for
delisting / deranked endpoints (any `status < 0`; all-deranked and
partial-derank are distinct flags) / uptime drops
(`uptime_last_30m < OPENROUTER_UPTIME_MIN`, default 90, validated numeric
at startup), and prints
`SUGGEST` lines for better code-capable `:free` candidates (bigger context
than the pinned max). Suggestions only — never edits any registry file.
Flags for hermetic testing: `--catalog-file`, `--endpoints-dir`,
`--state-dir`, `--registry`, `--no-probe`. Test:
`scripts/openrouter/test-free-watch.sh`. Pattern-parity with
`alibaba-probe-once`; relates to the critic rotation.

## Alibaba quota-gauge monitoring key (`scripts/alibaba/create-monitoring-key.ts`)

One-shot bootstrap that derives a SCOPED, read-only monitoring key
(`CloudMonitorReadOnlyAccess`) from the operator's master Alibaba AK/SK, so
`quota-gauge-alibaba.ts` / `alibaba-probe-once.ts` never hold account-level
credentials. Idempotent; run with `bun scripts/alibaba/create-monitoring-key.ts`.
Rerun it on monitoring-key rotation — never reuse the master pair for polling.

## Colab MCP stdio bridge (`scripts/colab/colab-mcp-stdio.py`)

Stdlib Python Streamable HTTP + SSE MCP bridge for `https://colaboratory.googleapis.com/mcp` with in-memory ADC access-token refresh, OAuth/proxy token redaction, orphan-runtime journal reconciliation (`~/.himmel/state/colab-active-runtimes.json`), HTTP 502/503/504 + `DEADLINE_EXCEEDED` kernel reattach, and, for work wrapped in `ColabRuntimeSession` (the plain `--stdio` loop only forwards requests), guaranteed `delete_runtime` teardown of the lane's own runtime (any other active runtime fails the teardown by id and is never deleted). Test: `scripts/colab/test-colab-mcp-stdio.py`. Reference: [internals/colab-gpu-lane.md](internals/colab-gpu-lane.md).

---

## Emergency brake (`scripts/mission-control/emergency-brake.py`, `scripts/lib/brake-gate.sh`)

`scripts/mission-control/emergency-brake.py` is the one writer of the brake files under `$HOME/.himmel/state/cp/`: soft halt and lift, a freeze-only hard kill (build F: it records the census and writes the freeze, and never signals a process), resume, clear, designation, chief binding and the Telegram transaction log. `scripts/lib/brake-gate.sh` is the fail-closed reader for merge and launch chokepoints: `brake_gate_check merge|launch` returns 97 on any doubt. In build F no merge or launch path calls it, so live admission is unchanged until Slice B wires it in. Tests: `scripts/mission-control/test-emergency-brake.sh`, `scripts/lib/test-brake-gate.sh`. Verbs, states and the resume entry table: `scripts/mission-control/README.md`.

---

## Script headers

The first sentence of each script's own header comment, so the page cannot say something the script does not. The per-script sections above carry the rationale; the script is the source of truth for its flags.

<!-- BEGIN GENERATED script-headers -->
_Generated from the header comment of each script named in the table by `scripts/docs/gen-tooling-catalog.sh`. Edit those scripts, not this table; run a script with `--help` for its flags._

| Script | What it does (first sentence of its header) |
|--------|---------------------------------------------|
| `scripts/check-plugin-drift.sh` | Proactive upstream-drift report for every externally-sourced plugin himmel ships. |
| `scripts/gen-changelog.sh` | Generate CHANGELOG.md in plain English from the commit history, newest release first. |
| `scripts/himmel-doctor.sh` | Diagnose common himmel-harness health problems, print a severity-grouped report with remediation, and (on request) file ONE consolidated GitHub issue. |
| `scripts/insights/session-analyzer.sh` | Full-corpus Claude session analyzer for himmel. |
| `scripts/luna-upgrade-all.sh` | Multi-vault luna template upgrade sweep. |
| `scripts/luna/qmd-reindex.sh` | Deterministic qmd index refresh: `qmd update` then `qmd embed`, then a completeness assert. |
| `scripts/telegram/dispatch-lane.sh` | Registry-driven implementation-lane dispatcher. |
| `scripts/upstreams/apply-drift-bump.sh` | Mechanically apply ONE upstream pin bump. |
| `scripts/ci/run-shell-tests.sh` | Discover + run himmel's hermetic shell suites. |
| `scripts/ci/tmp-sweep.sh` | Sweep himmel's own leftover fixture trees out of %TEMP%. |
| `scripts/ci/orphan-census.sh` | READ-ONLY census of orphaned himmel suite/probe processes. |
| `scripts/claude-codex` | Claude Code on the codex-subscription lane via a local CLIProxyAPI proxy (bash 3.2-safe). |
| `scripts/codex/dispatch-codex-exec.sh` | The codex-exec lane's dispatch chokepoint. |
| `scripts/handover/librarian-cadence.sh` | The cron schedule around scripts/handover/librarian.sh. |
| `scripts/handover/librarian.sh` | Keep the handover bucket's top level short. |
| `scripts/luna/luna-index-hygiene.sh` | Keep generated graph output out of the luna qmd collection and out of the graphify AST corpus. |
| `scripts/machine-setup/install-code-kit-clis.sh` | Install the CLIs of the opt-in `code` kit (ast-grep, shfmt, bats). |
| `scripts/memory/audit-memory-capture.sh` | Decoupled audit of the auto-memory capture discipline. |
| `scripts/memory/memory-snapshot.sh` | Conflict-aware snapshot and rollback of the auto-memory store. |
| `scripts/upstreams/apply-tool-upgrade.sh` | Upgrade ONE installed vendor CLI that himmel tracks by probe. |
| `scripts/upstreams/resync-fork.sh` | Mechanically audit (and, on request, push) a rebase of a TRUE FORK's delta onto a newer upstream base. |
<!-- END GENERATED script-headers -->
