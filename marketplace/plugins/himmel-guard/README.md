# himmel-guard

Himmel's safety guards as a standalone plugin: install it with no himmel
checkout. This first slice carries one guard family, the destructive-command
guard (`hooks/block-destructive-commands.sh`), which denies `rm -rf`, force
pushes, hard resets and similar before the Bash call runs.

The plugin runs with no himmel checkout. Registering the marketplace takes
either one clone of the repo (`git clone https://github.com/yotamleo-org/Himmel`)
or the `extraKnownMarketplaces` entry below.
Claude Code reads a marketplace from a directory that holds
`.claude-plugin/marketplace.json`, and in this repo that is `marketplace/`, not
the repo root: the bare GitHub name fails with "Marketplace file not found".

```text
/plugin marketplace add /path/to/Himmel/marketplace
/plugin install himmel-guard@himmel
```

With no clone, declare the marketplace in `extraKnownMarketplaces` with a
`github` source whose `path` is the manifest's path in the repo:
`"himmel": { "source": { "source": "github", "repo": "yotamleo-org/Himmel", "path": "marketplace/.claude-plugin/marketplace.json" } }`
([field shape](https://code.claude.com/docs/en/plugins/marketplace-reference.md#fields-by-type);
himmel has not run this form live).

Needs `bash` and `jq` on the machine. A missing `jq` or a malformed payload
fails closed (the call is denied).

## On by default, and how to opt out

The starter install enables this plugin: `himmel-guard@himmel` is `true` in
the `enabledPlugins` map of `docs/setup/settings-template.json`, so a fresh
install refuses destructive commands with no extra step. To opt out:

```text
/profile disable himmel-guard@himmel
```

(or `claude plugin disable himmel-guard@himmel --scope user`). A later
`/himmel-ops:himmel-update` with `HIMMEL_RECONCILE_PLUGINS=1` rewrites the template map
verbatim and turns it back on, so to keep it off permanently also record
`"himmel-guard@himmel": false` under `enabledPlugins` in
`~/.claude/settings.local.json`. Claude Code does not read that file at
runtime; himmel's reconcile reads it as an override input and copies the
`false` into `settings.json` on its next run. To turn it back on, run
`/profile enable himmel-guard@himmel` and remove that `false` override from
`~/.claude/settings.local.json` too, or the next reconcile disables it again.

## Layout

The hook and its libraries are snapshot copies of files in `scripts/hooks/` and
`scripts/guardrails/` in the harness, placing the guardrails library under hooks/guardrails/ so the
hook resolves it from its own directory. Nothing keeps the copies in step, so they can lag the harness
files. `hooks/translate-tool-call.sh` exists only in this plugin: it runs the guard on a payload in
Claude's shape. Every path in `hooks/hooks.json` is rooted at `${CLAUDE_PLUGIN_ROOT}`; the one read of
`$CLAUDE_PROJECT_DIR` is the check of the project's `.claude/settings.json`, and when that file already wires
`block-destructive-commands.sh` the plugin hook exits 0 without running, so the guard fires once.
The harness keeps its own wiring: this plugin copies the hook, it does not move it.

## Test

`bash marketplace/plugins/himmel-guard/test-himmel-guard.sh` installs only this
plugin into an empty `HOME` and checks the installed hook denies a destructive
payload.
