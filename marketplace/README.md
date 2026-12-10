# himmel marketplace

A Claude Code plugin marketplace. You do **not** need the himmel harness to
use it — most plugins here install and run on their own. Take one item, or
take none and just read the source.

> **New to himmel itself?** The harness (worktrees, guardrails, handover,
> PR-gated loop) is a separate thing — start at
> [`docs/getting-started.md`](../docs/getting-started.md). This page is only
> about the plugins.

## Install just one plugin

`<name>` is the plugin name from the table below (e.g. `obsidian-triage`).
Each plugin is independent — you install only what you name; nothing else
comes along. Pick a **scope** — both use the same marketplace, they just
differ in *where* the choice is recorded:

### User scope — available in every project (the simple default)

Clone the repo once: `git clone https://github.com/yotamleo-org/Himmel`.
Claude Code reads a marketplace from a directory that holds
`.claude-plugin/marketplace.json`, and in this repo that directory is
`marketplace/`, not the repo root. Registering the bare GitHub name
(`/plugin marketplace add yotamleo-org/Himmel`) fails with "Marketplace file
not found". From inside any Claude Code session:

```text
/plugin marketplace add /path/to/Himmel/marketplace   # register this marketplace (once)
/plugin install <name>@himmel                         # grab a single plugin
```

The plugin is enabled for **you**, across all your projects, recorded in
`~/.claude/settings.json`. Best when it's your own setup and you want it
everywhere.

### Project scope — pinned to one repo

Run from the target repo, after registering the marketplace as above:
`claude plugin install <name>@himmel --scope project` (also accepts `--scope
local` for the gitignored `.claude/settings.local.json`). It records the
plugin as an `enabledPlugins` entry in the repo's `.claude/settings.json`:

```jsonc
{
  "enabledPlugins": {
    "obsidian-triage@himmel": true
  }
}
```

The himmel setup scripts expose the same choice:
`scripts/machine-setup/install-plugins.sh --scope project`, and
`himmelctl install` asks for the scope (or takes `--scope`).
`install-plugins.sh` also declares the marketplace in the scope's settings, as a `directory` source
whose `path` is the absolute `marketplace/` path on that machine (with
`--strip-user-enable`, in the gitignored `.claude/settings.local.json`). Do not
commit that entry to a shared repo: each collaborator registers the
marketplace on their own machine.

Best when the plugin is part of *this project's* workflow and you want the
choice recorded with the repo.

### Remove, or move between scopes

- **Remove (user scope):** `/plugin uninstall <name>@himmel`.
- **Remove (project scope):** delete that plugin's `enabledPlugins` line from
  the repo's `.claude/settings.json` (or `.claude/settings.local.json` if you
  used `--scope local`). Drop an `extraKnownMarketplaces.himmel` entry too,
  from whichever of the two files holds it, once no himmel plugin is left.
- **Move user → project:** `/plugin uninstall <name>@himmel`, then add it to
  the repo's `.claude/settings.json` as shown above.
- **Move project → user:** remove its `enabledPlugins` line from the repo
  settings, then `/plugin install <name>@himmel` in a session.

## What's in here

The **Travels** column tells you how portable a plugin is on its own:

- **✅ standalone** — works in any repo/vault, no himmel assumptions.
- **🔶 fork** — a vendored fork of an upstream plugin; portable, but read the
  plugin's README for the fork delta and upstream-watch note.
- **🔗 harness-coupled** — assumes the himmel harness or the operator's personal
  setup. Installable anywhere, but only useful in context.

| Plugin | What you get | Travels | License |
|---|---|---|---|
| **obsidian-triage** | Autonomous triage + cross-clip synthesis for Obsidian Web Clipper output. Commands include `/triage-clips`, `/synthesize-clips`, `/harvest-clips`, `/archive-clips`; skills include `telegram-clip`, `roadmap-clips`, `luna-ingest`. | ✅ standalone | — |
| **claude-obsidian** | Claude + Obsidian knowledge companion — wiki query, save, ingest, lint, autoresearch. Companion to obsidian-triage. Installed from upstream [AgriciDaniel/claude-obsidian](https://github.com/AgriciDaniel/claude-obsidian), tag-pinned. | ✅ standalone | MIT |
| **telegram-himmel** | Telegram channel MCP plugin with the `getUpdates` poller gated behind `TELEGRAM_OWN_POLLER=1`, so only the owner session polls the single bot-token slot. Fork of `telegram@claude-plugins-official` v0.0.7. | 🔶 fork | Apache-2.0 |
| **himmel-ops** | Harness-meta operational commands and skills: `stuck-playbook` surfaces guardrail-recovery escape-hatches when an auto-mode write is denied, a Bash command falls through to the classifier, a permission prompt hangs, or a pre-push gate fails; others include health checks and updates (`/himmel-doctor`, `/himmel-update`), chief and fan-out runs, docs and ticket review, release tracking and test VMs. | 🔗 harness-coupled | — |
| **handover** | Session handover tracking — manages epics, tasks, standalones, and session handovers via `~/.claude/handover/registry.json`. Built around the operator's multi-session workflow. | 🔗 harness-coupled | — |
| **himmel-guard** | Standalone safety guards that install with no himmel checkout. One guard so far: the destructive-command guard denies `rm -rf`, force-push, hard reset and the like before the Bash call runs. Needs bash and jq. | ✅ standalone | — |
| **himmel-bus** | Local message bus between himmel sessions (chief, workers, paired judge): send and read tools over a stdio MCP server plus the `bus` CLI. Ships no `.mcp.json`; only plugin profiles that opt in load the server. | 🔗 harness-coupled | — |
| **luna-correlate** | Offline health-factor correlation MCP: ranks candidate signals against the Kp geomagnetic index and location factors (pressure, pollen, air quality). Candidates with caveats, never a diagnosis. | 🔗 harness-coupled | — |
| **qmd** | Local markdown search re-pointed at one shared HTTP MCP server (`http://localhost:8181/mcp`) so every session addresses a single qmd index. Fork of [tobi/qmd](https://github.com/tobi/qmd); skill and tool names unchanged. | 🔶 fork | MIT |
| **graphify** | Knowledge-graph skill (Graphify-Labs/graphify). The skills tree is generated at himmel-update time from the pinned `graphifyy` package, never committed. | 🔗 harness-coupled | Apache-2.0 |
| **lean-skills** | The subset of upstream superpowers and mattpocock skills himmel actually invokes, plus one himmel-authored skill (`context7-mcp`), so a session lists 14 skills instead of 26. The one carried change to upstream text is recorded in `VENDORED.md`. | 🔶 fork | MIT |
| **pstack** | Twelve opt-in skills from cursor/plugins pstack (`/reframe`, `/sharpen`, `/statechart`, and more), pinned per file in `VENDORED.md`. All manual-only. | 🔶 fork | MIT |
| **humanizer**, **i-have-adhd**, **domain-modeling** | One opt-in skill each, vendored from blader/humanizer, ayghri/i-have-adhd and mattpocock/skills. Each plugin's `VENDORED.md` lists what himmel changed: nothing for i-have-adhd, a header and a frontmatter line for humanizer, a retarget to `docs/glossary.md` for domain-modeling. | 🔶 fork | MIT |
| **shadcn-mcp** | shadcn/ui registry MCP server for the design profile; no API key. Himmel-owned wrapper around the upstream `shadcn` CLI. | ✅ standalone | MIT |

`obsidian` (Steph Ango's skills) is not in this marketplace; install it from
its own, `claude plugin marketplace add kepano/obsidian-skills`. The other
entries (the design-kit vendors such as impeccable, emilkowalski-skills and
ui-ux-pro-max, and a few more such as `find-docs`) are not in the table. They
are declared in `marketplace/.claude-plugin/marketplace.json`, each pinned to
a tag or commit of its upstream; that file is the complete set.

Per-plugin detail (and fork rationale / upstream-watch protocol where it
applies) lives in the README of each plugin that ships in this repo, under
[`plugins/<name>/README.md`](plugins/). For where each plugin sits in the
wider toolset, see [`docs/tooling-catalog.md`](../docs/tooling-catalog.md).
