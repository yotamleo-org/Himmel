# himmel-guard

Himmel's universal safety guards as a standalone plugin: an optional global
layer for projects that have no himmel checkout. Each guard refuses the tool call
before it runs.

| Guard | Refuses |
|---|---|
| `block-destructive-commands` | `rm -rf`, force pushes, hard resets and similar. Build and cache folders of a git project may go, see below |
| `block-docker-privesc` | containers that give root-equivalent access to the host |
| `block-infra-destroy` | infrastructure teardown such as `terraform destroy` |
| `block-busy-loop` | sleepless busy loops and CPU load tools (`stress`, `taskset`, `numactl`) |
| `block-token-shaped-web-query` | a web search or fetch that holds an access token |

`block-destructive-commands` lets a plain `rm -rf` through for a short list of
folders inside the git project you work in, when git tracks nothing in them:

- caches such as `node_modules`, `.next`, `.cache`, `__pycache__` and `.pytest_cache`
- `dist`, `build`, `target`, `coverage` and `htmlcov`, when they also hold no file
  that git neither tracks nor ignores
- `venv` and `.venv`, when they hold a `pyvenv.cfg`

A lock file such as `package-lock.json` passes too, alone or beside such a
folder, tracked or not: `rm -f` may remove it anyway, and the next install writes it again.

Two `find` lines pass too, from the folder you are in:
`find . -name __pycache__ -type d -exec rm -rf {} +` and
`find . -name '*.pyc' -delete`. The two conditions of the first may be
swapped; it may also say `-prune` after them and end in `\;`. The second may also
say `-type f`, before or after the name, and `*.pyo`. They pass only when git
tracks none of these files, no other repository lies below, and Python can make every file again.

The path must be written out. A link, a repository or worktree inside the folder,
a variable, `..` or a wider glob is refused as before.

Inside a himmel checkout or an adopted repo with `himmel-ops@himmel` installed
and enabled, a guard stays quiet where himmel already runs it: the docker and
infrastructure guards only where the repo has its own `scripts/hooks/` copy.
Without `himmel-ops` the guards keep running. A repo whose own
`.claude/settings.json` wires a guard as a hook for that tool also keeps it quiet,
and so does a himmel install that wired it in `.claude/settings.local.json` or for the whole
user, so it fires once.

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

Needs `bash`, `grep` and `jq` on the machine. The command guard refuses a call
if a required search fails. A missing `jq` or a malformed payload
fails closed (the call is denied). The docker guard also needs `shfmt`; without
it, a command that names docker or podman is refused. The infrastructure guard
needs `shfmt` to read a `$(...)` or backtick in a heredoc command; without it,
such a command is refused.

From version 0.1.28, the plugin refuses the call when a check can't answer. For this, use Claude Code 2.1.295 or later. To
turn the plugin off, type `/plugin disable himmel-guard@himmel` in Claude Code
and then `/reload-plugins`, or run `claude plugin disable himmel-guard@himmel`
in a terminal in the project's folder and start Claude Code again.

## Optional: how to turn it on

The himmel install puts this plugin on disk and leaves it disabled. To turn it
on:

```text
/profile enable himmel-guard@himmel
```

A later `/himmel-ops:himmel-update` with `HIMMEL_RECONCILE_PLUGINS=1` turns it
off again if it still counts as himmel's, so to keep it on also record
`"himmel-guard@himmel": true` under `enabledPlugins` in
`~/.claude/settings.local.json`. Claude Code does not read that file at
runtime; himmel's reconcile reads it as an override input, and applies it when
the install record can be used.

## Optional deny rules

The guards above do not replace Claude Code's own permission rules. To refuse
these commands outright in every project, add them to `permissions.deny` in
`~/.claude/settings.json`:

```json
"permissions": {
  "deny": [
    "Bash(git checkout -- *)",
    "Bash(git clean -f*)",
    "Bash(git clean -d*)",
    "Bash(git reset --hard*)",
    "Bash(git rebase -i*)",
    "Bash(git push --force-with-lease*)",
    "Bash(git push --delete*)",
    "Bash(rm -r*)"
  ]
}
```

## Layout

`hooks/block-destructive-commands.sh` and its libraries are snapshot copies of
files in the harness's `scripts/hooks/` and `scripts/guardrails/`; they can lag
those files. `hooks/fences/` holds the other four guards and their libraries:
their code matches the sources line for line, without the comments (the docker
guard alone runs without `set -e`), and the test below fails when one drifts.
`hooks/translate-tool-call.sh` exists only in this plugin: it runs a guard on a
payload in Claude's shape, and with `--himmel-skip` stays quiet where himmel
already runs that guard. Every path in `hooks/hooks.json` is rooted at
`${CLAUDE_PLUGIN_ROOT}`. The harness keeps its own wiring: this plugin copies the
guards, it does not move them.

## Test

`bash marketplace/plugins/himmel-guard/test-himmel-guard.sh` checks that each
guard fires once in a himmel-like repo and outside it, then installs only this
plugin into an empty `HOME` and checks the installed copy.
