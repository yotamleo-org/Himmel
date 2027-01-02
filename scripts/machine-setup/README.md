# Machine Setup Scripts

Automate a bare OS → full dev environment. `ubuntu.sh` resolves its pins (`installer-pins.sh`, `.nvmrc`, `.bun-version`) relative to itself, so run it from a himmel checkout; it then clones or updates `~/github/himmel`.

---

## Ubuntu

**Requirements:** Standard user with sudo, internet access, an x86_64 machine (the pinned artifacts are linux-x64; other architectures exit with an error).

```bash
# 1. Get a checkout (the script needs installer-pins.sh, .nvmrc and .bun-version beside it)
sudo apt update && sudo apt install -y git   # the script installs git too, but the clone below needs it first
git clone https://github.com/yotamleo-org/Himmel.git ~/github/himmel

# 2. Run
bash ~/github/himmel/scripts/machine-setup/ubuntu.sh
```

`--luna-remote` is not supported: the script exits 1 and tells you to clone the vault yourself first, then re-run without the flag. A single downloaded copy run outside a checkout fails at the `installer-pins.sh` source line.

**What it installs (11 steps):** apt update + upgrade, apt packages (git, python3, python3-pip, jq, curl, xz-utils, shellcheck, gitleaks), nvm + the Node version in `.nvmrc` (pinned nvm commit, not NodeSource), uv+uvx, bun, the Claude Code CLI (native installer), RTK (.deb), the himmel repo at `~/github/himmel`, RTK's hook wiring in `~/.claude/settings.json`, a report of the Codex sandbox floor (it only warns), then a hand-off to `himmelctl bootstrap --default-scope user`. Six downloads go through `pin_fetch`, which checks each against a pinned SHA-256 and refuses a mismatch: the nvm installer script, the Node tarball, uv, bun, the Claude CLI and the RTK `.deb`. The apt packages and the git clone or fetch of the himmel repo are not SHA-pinned (the nvm checkout is verified against a pinned commit instead).

**After run:** the himmelctl install wizard does the himmel/luna wiring (the script prints a notice that this wiring moved there). Then work through the manual steps below (Jira token, Atlassian MCP token, qmd embed).

---

## macOS (alpha)

> **ALPHA — unvalidated on real macOS.** There is no macOS CI/VM in this project,
> so `macos.sh` is exercised only by mocked unit tests. Please validate that
> auto-arm actually fires and **file an issue** if it does not.

**Requirements (prerequisites — NOT installed by this script):** git, node, the
Claude CLI, and the himmel clone already present (`HIMMEL_PATH` defaults to the
clone the script sits in; set it when you run a copy from elsewhere). This is **not** a full
bootstrap (no node/CLI/vault install — that is a later epic); it wires the
himmel-specific bits the usage-cap auto-arm chain needs, plus the
one thing macOS genuinely had no install path for at all: `uv` and `bun`, both
hard dependencies elsewhere in the harness (pre-commit; the qmd fork
updater/jira CLI fallback). Requires **Homebrew** — installs `uv`/`bun` via it
(never a curl-pipe installer here), and fails loud naming
[brew.sh](https://brew.sh) if it is absent.

```bash
# 1. Download
curl -fsSL "https://raw.githubusercontent.com/yotamleo-org/Himmel/main/scripts/machine-setup/macos.sh" -o /tmp/macos.sh

# 2. Run (honors CLAUDE_DIR / HIMMEL_PATH; the download in /tmp is outside your clone, so name it)
HIMMEL_PATH="$HOME/github/himmel" bash /tmp/macos.sh
```

**What it wires:** `uv`+`uvx` and `bun` via Homebrew, the himmel
statusline (the cap *trigger*), the auto-arm-on-cap PreToolUse hook (the cap
*action*), verifies `crontab` (the macOS scheduler backend — scheduled jobs use
crontab, **not** `at`/atrun, which is off-by-default / SIP-fragile), and hands
off to the himmelctl install wizard (cadences, plugins, hooks — same
delegation ubuntu.sh already ends with). Idempotent. On modern macOS,
cron may need Full Disk Access granted to `/usr/sbin/cron` — the script prints
this caveat.

---

## Error handling

`ubuntu.sh` runs under `set -euo pipefail`: its 11 steps are fatal and any failure aborts immediately, except the Codex floor report, which only warns. `macos.sh` is the other way round: its 11 steps are non-fatal, each failure is logged, setup continues, and the final output lists every failed step.

---

## Re-running

Safe to re-run. `apt install -y` is idempotent. If `~/github/himmel` already exists, `ubuntu.sh` fetches and fast-forwards it, or reuses it with a note when it cannot (diverged, dirty or detached). If the RTK hook wiring fails, `settings.json` is restored to its state before the step and the script exits 1.

---

## End-session-wiki SessionEnd hook

Neither `ubuntu.sh` nor `macos.sh` prompts for or registers `scripts/hooks/end-session-wiki.sh` as a `SessionEnd` hook, and neither backs up `settings.json` for it. The registration prompt and backup this section used to describe no longer live in these scripts; the guide below covers wiring and opt-out.

See [`docs/luna/end-session-wiki.md`](../../docs/luna/end-session-wiki.md) for opt-out + per-repo override.

---

## Retired-plugin removal offer

`remove-retired-plugin.sh` offers to remove the response-compression plugin
himmel no longer ships (`caveman@caveman` + its `caveman` marketplace), and the
two Obsidian plugins that left the himmel marketplace (`claude-obsidian@himmel`
and `obsidian-second-brain@himmel`). New installs never get them; machines
provisioned before the removal still carry them.
It is called from `scripts/himmel-update.sh` (so both `/himmel-ops:himmel-update` and
`himmelctl update` carry it), from `himmelctl update` on a release tarball
install (`--obsidian-only`: all but caveman), and from the `himmelctl install` pluginSet=full path.

The three design guides that left the himmel marketplace (`popular-web-designs@himmel`,
`design-md@himmel` and `hermes-artifact-design@himmel`) are removed without a question
as long as the user settings have them switched off, as himmel installed them; a guide
switched on for one project only goes as well. Whoever switched one on for the user is
asked, and keeps it unless the answer is yes. The plugin's saved data stays.

`himmel-bus@himmel` is removed without a question, with or without a terminal:
the user-scope install and its `enabledPlugins` row in the user's
`settings.json`. A project-scope install and the message log in
`~/.local/state/himmel/bus` stay. `--advisory-only` only names it.

For `caveman@caveman`: silent when the plugin is absent; on a TTY it prompts
`Remove now? [Y/n]` with the default being **remove**; `n` keeps it with a
one-line notice; a non-TTY / `--advisory-only` run prints the advisory and the
two manual commands and removes **nothing**. Never hangs, never removes
silently, safe to run on every update.

For the two Obsidian plugins the default is **keep** (`[y/N]`). A yes removes
the plugin and keeps its data folder. The Obsidian app, the vaults, the himmel
marketplace, plugins of the same name from another marketplace and a copy
installed for one project only are left alone.

---

## Manual steps after script completes

1. Fill `JIRA_API_TOKEN` in `<himmel>/.env`
2. Configure Atlassian MCP token in `~/.claude/settings.json`
3. Run `qmd embed` inside Claude Code (himmel project) to enable semantic search
4. Verify: `rtk --version`, `rtk gain`, `jira list`
