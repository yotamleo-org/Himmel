# New Machine Setup

Complete checklist for getting a new machine to full working state.

**Adopting himmel on your own repo** (not developing himmel itself)? See [docs/setup/install.md](./install.md) instead; it covers the portable-core flow and tells you which sections here apply to you.


## Support matrix

| Tier | Platforms | What it promises |
|---|---|---|
| **Supported** | Linux | CI-gated on every PR (required check): [green `bun-suites` runs on `main`](https://github.com/yotamleo-org/Himmel/actions/workflows/ci.yml?query=branch%3Amain). Adopter round trip verified. |
| **Beta** | macOS (Apple Silicon) | himmel installs and runs on a Mac with Apple Silicon: see [macOS clean install](#macos-clean-install-end-to-end). Intel Macs are not supported. The test suites run on macOS twice a week, not on every PR: [scheduled macOS runs](https://github.com/yotamleo-org/Himmel/actions/workflows/macos-cadence.yml?query=event%3Aschedule), through the [`macos-cadence`](../../.github/workflows/macos-cadence.yml) workflow. Some suites need Linux-only tools (`flock`, `/proc`, GNU `sed`) and do not pass on macOS. The README support matrix uses the same tiers. |
| **Not supported** | Windows, WSL included | Dropped. |

**Install channels:** release tarball (`himmel-<version>-linux.tar.gz` + `.sha256`, Linux): **supported**, download from the [releases page](https://github.com/yotamleo-org/Himmel/releases), updating in [updating.md](updating.md); `git clone` + `himmelctl install`: supported; plugin marketplace (`marketplace/plugins/*`): supported, through the Claude Code plugin marketplace (`claude plugin install/update/uninstall`), not `himmelctl`; AUR: **landed** (recipe in [`packaging/aur/`](../../packaging/aur/)); brew: not supported, reopens only if a shared macOS/Linux tap becomes worthwhile; nix / deb / rpm: not supported, reopen on user-driven demand.

See [`docs/internals/harness-compat.md`](../internals/harness-compat.md) for the
same tiering applied to hook/skill/agent compatibility.

### Floors, by platform

The tool floors are the table in [§1](#1-required-environment); `scripts/install/deps.json` carries the declared build floors for `himmelctl deps` (not npm 11, node 20.17 to push or the Claude floor). The Claude Code CLI floor is `CLAUDE_MIN_VERSION` in `scripts/lib/claude-version.sh`: armed launches refuse below it and `himmel-doctor` C63 WARNs.

| OS/distro | Shell | node / bun | Install channels | Proof |
|---|---|---|---|---|
| Linux (Ubuntu/Debian/Arch/Fedora) | bash 3.2+ | node 18+ to build, 20.17+ to push · bun 1.0+ | tarball, `git clone` + `himmelctl install`, plugin marketplace, AUR | [green CI on `main`](https://github.com/yotamleo-org/Himmel/actions/workflows/ci.yml?query=branch%3Amain), a per-PR required check |
| macOS | bash 3.2 (4+ via `brew install bash`) | same as Linux | `git clone` + `himmelctl install`, plugin marketplace (no tarball: it is a Linux file) | [scheduled macOS runs](https://github.com/yotamleo-org/Himmel/actions/workflows/macos-cadence.yml?query=event%3Aschedule) |

---

## 1. Required environment

`scripts/setup.sh` checks `bash`, `git`, `node`, `npm`, `bun`, `python3`, `jq`, `gh` and `mktemp` at step 0, tries to install what is missing and stops with hints if one still is. It only notes a missing `claude`, and installs `pre-commit` later. Run `bash scripts/setup.sh` and the script tells you exactly what's missing.

### Foundational (every platform — verified at setup)

| Tool | Min version | Why |
|---|---|---|
| `bash` | 3.2 | macOS ships bash 3.2, and himmel's scripts run on it; the one bash-4 exception is listed [below](#scripts-requiring-bash-4) |
| `git` | 2.31+ | Worktrees and `git rev-parse --path-format=absolute` |
| `node` | 18+ to build · **20.17+ to push** | Jira plugin build + plugin-install workflow. The pre-push signature gate needs npm 11, whose own engine floor is `^20.17.0 \|\| >=22.9.0`, so a node-18 box can build and commit but cannot push. |
| `npm` | 11+ (needs node `^20.17.0 \|\| >=22.9.0`) | Lockfile audit hooks + plugin install. NOT bundled on Debian/Ubuntu, and apt's own `npm` is 9.2 — old enough that its expired registry key fails `npm audit signatures` on every push. See the Linux table. |
| `bun` | 1.0+ | Runs the handover armed-resume resolver, the qmd search index, the Telegram bridge, and the obsidian-triage tools. Install: `curl -fsSL https://bun.sh/install \| bash` |
| `python3` | 3.10+ | `realpath -m` fallback (macOS) + JSON helpers. PEP 668 (Ubuntu 24.04+) blocks system pip — use `uv` or `pipx` for pre-commit. |
| `python3` (scrapling venv) | 3.11.5+ | The optional `~/.himmel/scrapling-venv` (`requirements-scrapling.txt`, the `local-headless` scrape backend) needs a higher floor than the 3.10+ above: its hashed lock does not install on 3.10 (`cssselect` 1.6.0 needs 3.11+, `soupsieve` 4.0 needs 3.11.5). Build that venv with a 3.11.5+ python (e.g. `python3.12 -m venv --clear ~/.himmel/scrapling-venv`; `--clear` matters over an old 3.10 venv, whose `bin/python` would otherwise keep pointing at 3.10); on a 3.10 box the backend falls through to jina. |
| `jq` | 1.6+ | Hook input parsing (all Claude PreToolUse hooks) |
| `gh` | 2.x | Issue + PR + CR workflows |
| `mktemp` | BSD or GNU (both fine) | Safe temp files |
| `pre-commit` | 3.5+ | Pre-commit framework |
| `claude` (CLI) | 2.1.280 (launch floor) | Native installer: `curl -fsSL https://claude.ai/install.sh \| bash` |

### Per-platform additions

**Linux (Ubuntu / Debian / Arch / Fedora):**

| Tool | How |
|---|---|
| `realpath -m` (coreutils) | Default on most distros. |
| `shellcheck`, `gitleaks` | `sudo apt-get install -y shellcheck gitleaks`. Both are real apt packages on Ubuntu — the tarball is only needed on distros that do not package gitleaks. Used by pre-commit. |
| `shfmt` | `sudo apt-get install -y shfmt` (or `brew install shfmt`, `pacman -S shfmt`). `block-git-stash` and `block-graphify-egress` parse a command with `shfmt`; with it missing they deny any command that names a stash, ref-plumbing or graphify verb, with a message naming shfmt. CI pins 3.15.0. |
| `gh` | `sudo apt-get install -y gh` on Ubuntu >= 24.04 / Debian >= 13 — `gh` is a real apt package there. `himmelctl deps ensure` / `setup.sh`'s `[0/9]` preflight asks whichever package manager is present (apt-get/dnf/brew) whether it has a candidate for `gh`, and installs it automatically when the answer is yes — not just on apt. When the selected manager has no candidate, the manual routes are the fallback: GitHub's official apt repo (https://cli.github.com/packages) or the release tarball (https://github.com/cli/cli/releases). |
| `uv` (or `pipx` for pre-commit only) | `curl -LsSf https://astral.sh/uv/install.sh \| sh` (recommended). PEP 668 blocks system pip. `pipx` can install pre-commit, but **graphify is uv-managed** — without `uv`, `himmel-update` skips graphify (status row `graphify skipped uv missing`) and it never installs. |
| `npm` | **Not bundled.** Debian/Ubuntu's `nodejs` package ships without npm, so a box with a working `node` can still fail the install preflight (`ERROR: missing required tools: npm`). `sudo apt-get install -y npm`, or install Node + npm together from [NodeSource](https://github.com/nodesource/distributions). **And apt's npm is too old to push with** — 9.2.0's bundled registry key expired 2025-01-29, so the pre-push `npm audit signatures` gate refuses every push with `EEXPIREDSIGNATUREKEY`. Follow up with `sudo npm install -g npm@11` (npm 12 requires node ^22.22.2; apt ships 22.22.1). |
| `sudo` | The toolchain steps that use `apt-get` need root. `himmelctl deps ensure` does **not** elevate — run the apt lines yourself (see the clean-install walkthrough below). |
| `snyk` CLI (optional) | Install from the [Snyk CLI docs](https://docs.snyk.io/developer-tools/snyk-cli/install-or-update-the-snyk-cli), then `snyk auth` once by hand; the token stays in snyk's own config and himmel never reads it. `bash scripts/security/snyk-scan.sh --check` prints `OK` or a `WARN` and always exits 0. Used by the weekly `scripts/security/snyk-scan-cadence.sh` (see [cadences](../cadences.md)); without it the scan reports `WARN snyk` and the rest of himmel is unaffected. Snyk Code additionally needs enabling in the Snyk org settings. |


**macOS:**

| Tool | How |
|---|---|
| `bash` | Optional. The bash that ships with macOS runs himmel's scripts. For a newer one, run `brew install bash`. Homebrew puts it in `/opt/homebrew/bin`, so that folder must be on your `PATH`. |
| Tools from Homebrew | Run `brew install node git gh jq python bash uv coreutils shfmt shellcheck gitleaks bun`. Homebrew's installer also installs the Xcode command line tools. |
| `claude` | Install it with `curl -fsSL https://claude.ai/install.sh \| bash`. It lands in `~/.local/bin`. See [Put `~/.local/bin` on your `PATH`](#put-localbin-on-your-path-macos). |
| git identity | A new Mac has none. See [Set a git identity](#set-a-git-identity-macos). |
| `at` daemon | Not used. himmel schedules runs with `crontab`, which ships with macOS. There is nothing to enable. See [the scheduler section](#4c-scheduler-backend). |
| `realpath -m` (optional) | Macos has no `realpath -m`; the scripts that use it (`auto-commit.sh`, `block-edit-on-main.sh`, `check-hookspath.sh`) already include a `python3 -c "from pathlib import Path; print(Path(p).resolve(strict=False))"` fallback. Pure-GNU operators: `brew install coreutils && export PATH="$(brew --prefix coreutils)/libexec/gnubin:$PATH"` exposes `grealpath` as plain `realpath`. |
| `uv` (or `pipx` for pre-commit only) | `brew install uv`. `pipx` can install pre-commit, but **graphify is uv-managed** — without `uv`, `himmel-update` skips graphify. |
| `coreutils` (for `gtimeout`) | `brew install coreutils` — macOS has no GNU `timeout`. Without `gtimeout`, `scripts/graphify/refresh-graph-map.sh` runs graph extraction with its run deadline DISABLED (unbounded) and skips the bounded pre-pull auto-commit/fetch. Homebrew installs it as `gtimeout`; no PATH change is needed. |
| `bun` | Run `brew install bun`. The install needs it for qmd search (`--with-qmd`); without bun that search is skipped and the install says so. |
| PyYAML | `brief-lint` refuses every brief with `bypass=no-pyyaml` when the first `python3` on `PATH` cannot `import yaml`; macOS's own python and Homebrew's ship without it, and Homebrew's refuses a plain `pip install` (externally managed). Run `python3 -m pip install --user --break-system-packages pyyaml`, or install it into a venv whose `bin` leads your `PATH`. |
| Stale claude marker guard | Add `[ -f "<himmel>/scripts/lib/clear-stale-claude-marker.sh" ] && . "<himmel>/scripts/lib/clear-stale-claude-marker.sh"` to `~/.zshrc` (and to `~/.bashrc` if you use bash; bash does not read `~/.zshrc`), replacing `<himmel>` with your himmel checkout path (keep the quotes; the path may contain spaces). `open -a` hands the caller's whole environment to an app it starts, so an app first opened from a claude Bash tool (iTerm, Raycast, Obsidian) keeps `CLAUDE_CODE_CHILD_SESSION=1` for life and every claude started from it saves no transcript ("Transcript saving is off — inherited CLAUDE_CODE_CHILD_SESSION marker"). The guard drops the marker when the claude that set it is not an ancestor of the shell. To clean an app that already carries it, quit it and reopen it from the Dock. |

**macOS scheduled claude runs need a token.** Cron cannot read the login Keychain, so a cadence run says "Not logged in". Run `claude setup-token`, then
`mkdir -p ~/.himmel/secrets`, write the token to `~/.himmel/secrets/claude-oauth-token` and `chmod 600` it (himmel's read guard already fences that folder against agent reads). Re-arm each claude cadence
with `arm --force` (`pipeline-cadence.sh`, `graphmap-cadence.sh`, `drift-fix-cadence.sh`) so its runner loads the file.

#### Put `~/.local/bin` on your `PATH` (macOS)

The `claude` installer puts `claude` in `~/.local/bin`. So does `uv tool install pre-commit`. Neither adds that folder to your `PATH`. A new terminal then says `claude: command not found`. Fix it with this line:

```bash
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zprofile
```

Use `~/.zprofile`, not `~/.zshrc`. A zsh login shell reads `~/.zprofile`. That includes `zsh -l -c '...'` over SSH (see "macOS over SSH: Homebrew is not on `PATH`" below). A plain `ssh mac some-command` reads neither file.

#### Set a git identity (macOS)

A new Mac has none. Set one before your first commit:

```bash
git config --global user.name "Your Name"
git config --global user.email "you@example.com"
```

Without it, your first commit either stops with `Author identity unknown` or uses a made-up `user@host.local` address.

**macOS over SSH or cron: `gh` cannot read its login.** `gh` keeps its login in the macOS Keychain. The Keychain is locked outside the desktop session. Over SSH, `gh auth status` says the token is invalid, even though the login is fine. `himmel-doctor` then shows one note, "unverified: Keychain locked in this session", instead of a warning.

- Do your logins (`gh auth login`, `claude`) in the desktop session, not over SSH.
- To run doctor's forge checks, run doctor in the desktop session.
- For unattended runs, keep a token in a file only you can read. Run `gh auth token` in the desktop session and save its output in a new private file. Then move the new file over the old one. If `gh` fails, your old token stays in place:

  ```bash
  new=$(mktemp ~/.gh-token.XXXXXX) && gh auth token > "$new" && mv "$new" ~/.gh-token
  ```

  Then export it as `GH_TOKEN` from the script your cron job runs: `export GH_TOKEN="$(cat ~/.gh-token)"`.

**macOS over SSH: Homebrew is not on `PATH`.** A plain `ssh mac some-command` finds only the system tools. So `brew`, `node` and `gh` are not found. Run remote commands like this:

```bash
ssh mac "zsh -l -c 'brew --version'"
```

The outer quotes keep the whole command together. Without them, your shell removes the inner quotes, SSH joins the pieces, and the Mac runs only `brew`. This needs `eval "$(/opt/homebrew/bin/brew shellenv)"` in `~/.zprofile`. Homebrew's installer prints that line. Add it if it is missing. You can also type the full path, such as `/opt/homebrew/bin/brew`.

Over SSH, `himmel-doctor` also shows a keyring warning. The Keychain is locked, so himmel secrets fall back to `.env`.

**macOS cron cannot read `~/Documents`, `~/Desktop` or `~/Downloads`.** A cron job that reads from one of them fails with `Operation not permitted`. Cron can read other folders, such as `~/github`. Cadences and armed resumes run from cron. So keep your himmel clone and your handover folder outside those three folders. Or give `/usr/sbin/cron` Full Disk Access in System Settings, under Privacy & Security. `scripts/machine-setup/macos.sh` prints the same advice.

#### Fleet CLIs — auxiliary post-install items

Installing the CLI fleet on a new station (`claude`, `codex`, `hermes`,
`copilot`, `grok`) leaves a set of one-time auxiliary steps that the plain
installers do NOT cover:

| Item | Step | Notes |
|---|---|---|
| hermes home | `export HERMES_HOME=$HOME/.hermes` for `scripts/hermes/invoke.sh` calls | Newer hermes installs use `~/.hermes`; the chokepoint's resolver does not probe it yet (a known limitation). |
| hermes profile | `bash scripts/hermes/install-himmel-profile.sh` (with `HERMES_HOME` set), then `hermes profile use himmel_agent` | Installs the senior-reviewer profile + parity_guard hook. |
| hermes hooks | Approve the parity_guard hook once in a live hermes session | Hook approval is interactive; one-shots inherit it afterward. |
| hermes channels | Keep chat channels (telegram etc.) `enabled: false` on stations | ONE poller per bot token, fleet-wide — the host's always-on bridge owns the channel. A station gateway that polls the same token 409-conflicts it. |
| provider auth | Merge/verify the providers your lanes need in `~/.hermes/auth.json` (e.g. the `openai-codex` provider for gpt-6.1-sol one-shots) | A fresh login may create fewer providers than your primary machine has. |
| codex | `codex login` (ChatGPT OAuth), then `codex login status` | |
| copilot | First run is interactive: login + approve the repo as a trusted folder | Config files alone (`config.json`/`settings.json`) are not sufficient. |
| grok | `grok login` (browser OAuth) per machine | A non-authed station hangs at "Waiting for authorization…" on one-shots. |
| pre-commit hooks (non-himmel clones) | `pre-commit install --hook-type pre-commit --hook-type commit-msg --hook-type pre-push` in any OTHER repo clone on the station | A bare `pre-commit install` leaves commit-msg + pre-push gates silently absent. The himmel checkout itself no longer needs this: `himmelctl install`/`scripts/setup.sh` place all three hook types by default. |

### Linux clean install, end to end

These steps set up a machine for working on himmel itself: the clone gets the
contributor checks, and himmel is installed into one project of yours. If you only
want to protect a project, follow [Getting started](../getting-started.md) instead.

You also need [T3 Code](https://t3.codes): a chief and its workers run as T3 Code threads. The
installer does not check for it, and the guards and commit checks work without it.

The Ubuntu path. Steps 1-3 are the standard installs of uv, pre-commit, bun and the claude CLI, listed so the sequence is complete. Where himmel's own tooling cannot do a step, the text says so and gives the workaround.

```bash
# 0. Prerequisites apt owns. node alone is NOT enough: Ubuntu's nodejs
#    package has no npm, and the install preflight hard-fails without it.
sudo apt-get update
sudo apt-get install -y nodejs npm git jq gh shellcheck gitleaks

# 0b. npm 11+. Ubuntu's apt npm is 9.2.0, whose bundled registry key EXPIRED
#     2025-01-29 — the pre-push `npm audit signatures` gate then refuses every
#     push with EEXPIREDSIGNATUREKEY. Pin 11 rather than latest: npm 12 wants
#     node ^22.22.2 and apt ships 22.22.1, one patch short.
sudo npm install -g npm@11

# 1. uv (PEP 668 blocks system pip on 24.04+), then pre-commit through it.
curl -LsSf https://astral.sh/uv/install.sh | sh
uv tool install pre-commit

# 2. bun — the official installer, which writes ~/.bun/bin.
curl -fsSL https://bun.sh/install | bash

# 3. The claude CLI, if you do not already have it.
curl -fsSL https://claude.ai/install.sh | bash

# 4. Clone himmel, add the contributor gates, then install into your own
#    project. `himmelctl` is not on PATH yet: the install writes the launcher
#    to ~/.local/bin, so the first run names the file in the clone.
mkdir -p ~/Documents/github && cd ~/Documents/github
git clone https://github.com/yotamleo-org/Himmel.git himmel
cd himmel
# contributor gates
bash scripts/setup.sh
# your own project: change this path
cd ~/path/to/your-project
# the plan
node ~/Documents/github/himmel/scripts/himmelctl/bin.js install --scope project --dry-run
# the real thing
node ~/Documents/github/himmel/scripts/himmelctl/bin.js install --scope project
```

**The install trusts the workspace it just configured**:
without this, the `permissions.allow`/`permissions.additionalDirectories`
entries it just wired into your project's `.claude/settings.json` are silently
ignored until a human runs `claude` interactively there once. If the trust write
itself fails (an unwritable `~/.claude.json`, say), the install summary's `still
manual` section names it. Run `claude` interactively in the project once and
accept the trust dialog, or set `projects["<abs project path>"].hasTrustDialogAccepted:
true` in `~/.claude.json` yourself; the summary's remedy prints the exact key
to use.

**Two things to know on this path.**

1. **Do not install from inside the himmel clone.** The clone's
   `.claude/settings.json` is the source the installer generates from, so a
   project-scope install there is refused, dry run included:

   ```text
   himmelctl: --scope project is not valid inside the himmel checkout (<path>)
   ```

   The refusal names the command to run in your own project. A computer that
   already has himmel for every project keeps it: there,
   `install --scope user` inside the clone works as before.

2. **A headless / SSH-only box needs `--scope` or `--from-profile`.** With no
   TTY and neither flag, the install refuses (`non-interactive install requires
   --from-profile <path>`). `install --scope project` runs the shipped adopter
   preset without asking anything; `--from-profile <file>` replays a saved
   profile. Either way the install records your answers in
   `~/.claude/himmel/install-profile.json`, so `himmelctl status` and `ensure`
   work afterwards.

**`himmelctl deps ensure` does not finish the job on Linux**. On a stock
Ubuntu box it reports `0 installed, 4 failed`: its `apt-get` calls run
unprivileged, gitleaks has no automated recipe, and bun/qmd are not re-resolved
on PATH within the same pass. Install those four from step 0 and step 2 above
and `himmelctl status` goes green on them.

**Expect reds you did not cause.** A lean adopter's first `himmelctl status`
lists rows for opt-in capabilities that were never selected, such as
`hermes-checkout`. Reds for
`graphify`, `rtk`, and `telegram-bridge` simply mean those
optional pieces are not set up; none of them blocks the core loop. A clean
starter install's optional Jira (`jira-env-keys`) and Bitbucket
(`bitbucket-cli-build`, unless the repo's `origin` is on Bitbucket Cloud or
`FORGE=bitbucket`, where an unbuilt CLI stays red) rows, and a not-yet-created
inline `handovers/` dir
(`handover-wiring`), read `n/a`, not red; the
`himmelctl status` count line says how many `n/a` rows were wanted but not set
up.

**The installer places these hooks by default**; pass
`--skip-hooks` to opt out. What it places depends on whether the target repo
already has a `.pre-commit-config.yaml`:

- **Your own config present:** the installer runs `pre-commit install` and leaves
  your config untouched; the hooks run whatever you configured.
- **No config:** the pre-commit framework's hooks would skip on every commit and
  push ("config file not found"), so the installer writes himmel's native
  `commit-msg`, `pre-push` and `pre-commit` gates directly instead. Those gate
  without any config file.

`himmelctl status` reports `pre-commit-hooks` as red when the installed hooks are
framework stubs with no config to run. Ticket discipline itself is default-on.

Two things to know once they are placed:

- **Ticket discipline is on by default.** The commit-msg gate enforces
  conventional-commit *shape* always, and a ticket reference unless you opt
  out. The pattern comes from `TICKET_ID_PATTERN` if set, else
  `JIRA_PROJECT_KEY` (`PROJECT-123`), else himmel's own `#N` enumeration
  (`#123`). That enumeration *is* the ticket system for a repo without Jira,
  not a relaxed fallback, and `/handover new-epic` / `/handover new-task`
  allocate the next free number for you. That number is free only inside the
  handover root (one count across its epics, tasks and standalones, every
  bucket): it is not checked against your issue tracker, your commit history
  or another repo, so a ticket that already exists elsewhere under the same
  `#N` is not detected. A project install does not copy the scripts that open,
  merge and flush a handover branch's PR, and only a himmel checkout has been
  shown running `new-*`; see
  [Installing himmel on your project](install.md#minimal-config). To turn the ticket half off entirely,
  set `TICKET_ID_REQUIRED=0` in the repo's `.env` or the environment; the
  conventional-shape check stays on either way.
- **The lockfile gate finds `bun` for itself.** It looks in `PATH`, `$BUN_INSTALL/bin` and
  `$HOME/.bun/bin` in turn. When it still finds no bun it refuses only the commits that stage
  something under the bun package; a docs commit is skipped with a line naming everywhere it
  looked. Nothing to do on a normal install.

  The symlink below is still worth making: it fixes the PATH blind spot for
  every *other* non-interactive consumer (cadences, scheduled runs, `himmelctl
  deps ensure`), since `~/.local/bin` is exported by `~/.profile`, which has no
  interactive-only early return, though that only helps a launching chain
  that sources `~/.profile` in the first place (a login shell), not a bare
  `ssh host 'cmd'` or a cron job with neither PATH layer; see
  [the two PATH layers](../internals/environment-gotchas.md#linux-a-stock-ubuntu-user-has-two-path-layers-and-non-interactive-shells-see-only-one):

  ```bash
  ln -sf ~/.bun/bin/bun ~/.local/bin/bun
  ```

**Your first push may take a few rounds, and each refusal is real.** The ones to expect, in order:

1. `npm audit signatures` refused because apt's npm is 9.2 (step 0b above);
   fixed by `sudo npm install -g npm@11`. The gate checks `npm --version` before
   the signature check and says so in as many words; on an npm
   predating that fix you get the raw `EEXPIREDSIGNATUREKEY` per package
   instead, which is the same problem wearing a supply-chain costume.
2. It refused again for `scripts/jira` only: "found no dependencies to audit
   that were installed from a supported registry", because the worktree
   bootstrap had populated `node_modules` without registry provenance. `npm ci`
   in `scripts/jira` fixes it; that is exactly the remediation the gate names.
3. The CR gate refused once to install its own ref-stream hook
   (`pre-push.legacy`) and told you to retry; the retry passes.

Then it goes through. The attestation gates ("Cross-platform attestation",
"Security-review attestation") pass first-try as long as the trailers are in
the FIRST commit. Do not try to add them with `git commit --amend` after a
refusal.

**`worktree.sh new` leaves the new worktree dirty.** It installs the Jira CLI
dependencies, which rewrites `scripts/jira/package-lock.json`. Revert that file
rather than committing it: `git checkout -- scripts/jira/package-lock.json`.

**PATH: `~/.bun/bin` will look missing even when bun works.** See
[the two PATH layers](../internals/environment-gotchas.md#linux-a-stock-ubuntu-user-has-two-path-layers-and-non-interactive-shells-see-only-one).
This is why a probe can report `bun` (or `claude`) missing on a machine where
both are installed and working.

### macOS clean install, end to end

Use a Mac with Apple Silicon on macOS 26, and a terminal in the desktop session. These steps take
you from a bare Mac to a green `himmelctl status`. Intel Macs are not supported.

These steps set up a Mac for working on himmel itself: the clone gets the
contributor checks, and himmel is installed into one project of yours. If you only
want to protect a project, follow [Getting started](../getting-started.md) instead.

You also need [T3 Code](https://t3.codes): a chief and its workers run as T3 Code threads. The
installer does not check for it, and the guards and commit checks work without it.

**Step 1. Install Homebrew.** Its installer also installs the Xcode command line tools.

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
eval "$(/opt/homebrew/bin/brew shellenv)"
echo 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> ~/.zprofile
```

You should see `brew --version` print a version.

**Step 2. Install the tools and the `claude` CLI.**

```bash
brew install node git gh jq python bash uv coreutils shfmt shellcheck gitleaks bun
uv tool install pre-commit
curl -fsSL https://claude.ai/install.sh | bash
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zprofile
```

Open a new terminal. You should see `claude --version`, `pre-commit --version` and `bun --version`
each print a version. Then sign in with `claude` in this terminal, not over SSH.

**Step 3. Set a git identity**, if the Mac has none.

```bash
git config --global user.name "Your Name"
git config --global user.email "you@example.com"
```

**Step 4. Clone himmel and install it into your project.** Keep the clone outside
`~/Documents`, `~/Desktop` and `~/Downloads`, so scheduled runs can read it.

```bash
mkdir -p ~/github && cd ~/github
git clone https://github.com/yotamleo-org/Himmel.git himmel
cd himmel
bash scripts/setup.sh
cd ~/path/to/your-project
node ~/github/himmel/scripts/himmelctl/bin.js install --scope project --dry-run
node ~/github/himmel/scripts/himmelctl/bin.js install --scope project
```

Change `~/path/to/your-project` to your own project. `setup.sh` installs the
contributor checks. The dry run prints the plan. The last command installs.

**Step 5. Check the result.**

```bash
node ~/github/himmel/scripts/himmelctl/bin.js status
bash ~/github/himmel/scripts/himmel-doctor.sh
```

Run both from your project. You should see `himmelctl status` end with `0 red, 0 degraded`, and all other rows green. Rows marked `n/a` are
optional pieces you did not select. You should see `himmel-doctor` end with `0 FAIL`. On a lean
install it also prints a few warnings. A keyring warning is expected, only over SSH: the
Keychain is locked there. `C152-tmp-reap` warns until the hourly temp clean-up is in your
crontab; the warning prints the command that adds it.

**Differences from the Linux steps.**

- Install the tools with Homebrew, not apt. There is no `at` daemon to enable.
- The scheduler is cron. It cannot read `~/Documents`, `~/Desktop` or `~/Downloads`.
- `scripts/setup.sh` ends with a reminder to edit `~/.bashrc`. On a Mac, edit `~/.zprofile`, as in
  step 2.
- `scripts/machine-setup/macos.sh` is an optional helper (alpha). It installs the Homebrew tools
  (`git`, `node`, `jq`, `python`, `bash`, `coreutils`, `shfmt`, `shellcheck`, `gitleaks`, `gh`,
  `uv` and `bun`) and checks cron. On a new Mac it leaves your user settings alone and ends with
  the commands to run in your own project. On a Mac that already has himmel for every project it
  also wires the status line and the auto-arm hook and starts the install wizard, which needs a
  terminal; to run the rest without one, set `MACOS_ASSUME_YES=1`. The steps above do not need it.

### Telegram bridge on a Mac

The bridge lets you talk to himmel from Telegram. On a Mac it runs as a background service. Run
these steps in the desktop session, from inside the himmel clone. For what the bridge can do, see
the [Telegram bridge](../telegram-bridge.md) page.

**Step 1. Put your bot token in a file.** Create the bot with @BotFather and copy its token.

```bash
mkdir -p ~/.claude/channels/telegram
```

Create the file so that only you can read it, then open it in an editor. This keeps a file you
already have:

```bash
(umask 077; touch ~/.claude/channels/telegram/.env) && chmod 600 ~/.claude/channels/telegram/.env
```

Add one line to the file:

```bash
TELEGRAM_BOT_TOKEN=<your bot token>
```

**Step 2. List who may talk to the bot.** Create `~/.claude/channels/telegram/access.json`. Put
your Telegram user id in `allowFrom`. To allow a group, add its chat id under `groups`. The
[configuration page](../configuration.md) lists every key.

```json
{"allowFrom":["<your-telegram-user-id>"]}
```

You should see `himmelctl status` show the `telegram-bridge` row green, with the number of allowed
users and groups.

**Step 3. Turn the bridge on.**

```bash
node scripts/himmelctl/bin.js bridge enable
```

You should see one line of JSON that starts with `{"ok":true`. It installs the background service
`com.himmel.telegram-bridge` and starts it.

**Step 4. Check that it runs.**

```bash
launchctl print gui/$(id -u)/com.himmel.telegram-bridge
node scripts/himmelctl/bin.js status
```

You should see `state = running` in the first output. In the second, the `bridge-persistence` row is
green and says the LaunchAgent is loaded.

**Known issue.** On a Mac, the `bridge-health` row can show red while the bridge is running.
If `launchctl print` says `state = running`, the service is up, but that does not prove the bridge
works. Read the text of the red row first. If it names the token (`getMe`), `access.json` or a
`poller-count` other than 1, fix that cause: a revoked token, a missing file or a second poller
all break the bridge while the service stays up. If it names none of these, send your bot a
message to check that it answers.

**To stop the bridge**, run:

```bash
node scripts/himmelctl/bin.js bridge disable
```

You should see one line of JSON that starts with `{"ok":true`. It stops the service, removes its
file so it does not come back at the next login, and sets `bridge.enabled` to `false` in
`~/.himmel/config.json`. Your token and `access.json` stay where they are.

### Linux station (Arch / CachyOS)

Notes from running himmel as the daily driver on an Arch-family station, not from a fresh install.

**Lean plugin floor + local override.** See [Lean profile](#lean-profile--disabled-by-default-enable-on-need)
above for how `settings.local.json` overrides the floor in both directions.
The lesson on this box: toggling a plugin off with `claude plugin disable`
alone does not survive the next reconcile if its key is still `true` in
`settings.local.json`: flip the override, not just the live toggle.

**`/plugins` → "enabled in project settings but isn't installed."** A
migrated `~/.claude/settings.json` can carry `false` keys for plugins never
installed on *this* machine: `reconcile-enabled-plugins.sh`'s whitelist
logic carries any unknown live key forward as `false` rather than deleting
it, so a dead entry survives every reconcile untouched. That's an
`enabledPlugins` cleanup, not an install problem:
`f=~/.claude/settings.json; t=$(mktemp "$f.XXXXXX") && jq 'del(.enabledPlugins["<name>"])' "$f" > "$t" && mv "$t" "$f"`
(a `mktemp` beside the target, never a predictable cwd-relative name).

**Toggling a community plugin.** `claude plugin enable/disable <name>` is the
sanctioned toggle. `himmelctl config set hooks.plugin.<name>` only knows the
fixed table in `scripts/machine-setup/full-plugin-enable.json` (the
lean-profile re-enable list above); it rejects any other plugin name, so
reach for `claude plugin` directly for anything outside that list. That
toggle alone doesn't survive the next reconcile, though (see
[Lean profile](#lean-profile--disabled-by-default-enable-on-need)
above): `claude plugin enable <name>` also needs `"<name>": true` under
`enabledPlugins` in `~/.claude/settings.local.json`, or the next reconcile
drops it back to the floor; `claude plugin disable <name>` mirrors this with
`false` there, or the next reconcile brings it back.

**Node cron jobs crash under cronie on Arch/CachyOS.** The packaged
`cronie.service` can run with `MemoryDenyWriteExecute=yes`, `PrivateTmp=yes`
and `ProtectProc=invisible`. V8 needs memory that is both writable and
executable, so with the first setting every scheduled job that starts Node dies
with `SIGTRAP` in `v8::Isolate::Initialize`. With the second, cron jobs get
their own `/tmp` and share no file there with your sessions. With the third, a
cron job cannot see other users' processes, so himmel's process-ancestry check
refuses it. Turn all three off in one drop-in, which a package update leaves
alone. Write the whole file, because a file with one line drops the other two:

```bash
sudo mkdir -p /etc/systemd/system/cronie.service.d
sudo tee /etc/systemd/system/cronie.service.d/10-himmel-compat.conf <<'EOF'
[Service]
MemoryDenyWriteExecute=no
PrivateTmp=no
ProtectProc=default
EOF
sudo systemctl daemon-reload
sudo systemctl restart cronie.service
```

This lifts three of the sandbox limits on every cron job on the machine, not only himmel's.
Check the result with `bash scripts/himmel-doctor.sh --only C146`: the
**C146-cronie-compat** check fails on the first setting, warns on the other two
and prints the same fix. It only reads the unit and never runs `sudo`.

**Jira CLI.** No env-assignment prefix on the invocation other than a bare
literal `JIRA_PROJECT_KEY=<KEY>` and the innocuous
`LANG`/`LANGUAGE`/`LC_*`/`TZ` locale prefixes:
`block-jira-compound-write.sh` refuses any other prefix *shape*, not Jira writes
themselves. The sanctioned invocation is the plain `node
<repo-root>/scripts/jira/dist/index.js <op>`, which picks the key up from the
primary checkout's `.env` (see
[Required `.env` values](#required-env-values-per-variable-walkthrough)
above); pass `--project` only for cross-project work.

<!-- mem:de122f6daf8c -->
**Station traps, one line each.** Arch ships `/usr/bin/pre-commit` and
co-locates `node` with coreutils in `/usr/bin`; a hermetic-PATH test fixture
that pins `PATH=/usr/bin:/bin` or scrubs the PATH must **stub** these tools
out, not assume scrubbing `/usr/bin` removes only what the suite intends (it
also silently drops `xargs`). Verify hooks actually fire on a dash-`/bin/sh` box (Debian/Ubuntu; Arch's
`/bin/sh` is bash, so this is silent there). From inside a himmel clone, each of these must
print a version, not nothing:

```bash
dash -c 'command -p sh scripts/lib/run-node.sh -v'
dash scripts/lib/run-node.sh -v
env PATH=/nonexistent /bin/sh -c 'command -p sh scripts/lib/run-node.sh -v'
```

A bash-only expansion anywhere in the chain aborts silently at exit 0 under dash, and a bare
`sh` with no PATH dies rc=127 before any guardrail runs; that is why hooks are wired
`command -p sh`. The reasoning is in [enforcement.md](../internals/enforcement.md).

**Retired CLI proxy.** A machine that once ran the old Codex proxy (`cli-proxy-api`) should stop and disable it once with `systemctl --user disable --now cli-proxy-api.service`. If nothing else uses it, also remove `~/.config/claude-codex/`.

#### Claude's scratch files on the disk

You need this only when `/tmp` is held in memory (`findmnt -T /tmp` says `tmpfs`) and you want
Claude Code's temp folder, `/tmp/claude-<uid>`, to lie on the disk. The path stays the same, so
nothing in himmel changes. `<uid>` is `id -u`, `<user>` your login name.

Write the lines shortly before a restart you make anyway, and do not run `sudo mount -a` in
between: a mount over a folder in use hides the files of running sessions.

1. Keep a copy of the table: `sudo cp /etc/fstab /etc/fstab.before-claude-scratch`
2. Make the two folders. The upper one belongs to root, so there is no second path to the files.

   ```bash
   sudo install -d -m 700 /var/lib/claude-scratch
   sudo install -d -m 700 -o <user> -g <user> /var/lib/claude-scratch/claude-<uid>
   ```

3. Add this line to `/etc/fstab`:

   ```text
   /var/lib/claude-scratch/claude-<uid> /tmp/claude-<uid> none bind,nofail,x-systemd.before=systemd-user-sessions.service 0 0
   ```

4. Write `/etc/tmpfiles.d/claude-scratch.conf`:

   ```text
   d  /var/lib/claude-scratch               0700 root     root     -
   D! /var/lib/claude-scratch/claude-<uid>  0700 <user>   <user>   -
   e  /var/lib/claude-scratch/claude-<uid>/* -   -        -        10d
   d  /tmp/claude-<uid>                     0700 <user>   <user>   10d
   ```

5. `sudo findmnt --verify` must name no error for the new line. Then restart.

After the restart `findmnt -T /tmp/claude-<uid>` shows the disk's file system. The folder is
emptied at every restart, and files older than 10 days are removed, as in `/tmp`. Nothing caps
its size, and the health check's `/tmp` line no longer counts it; `df -h /tmp/claude-<uid>` shows
how full the disk under it is.

`nofail` lets the computer start when the mount fails, and `x-systemd.before` means that no
desktop login, and so no T3 Code, starts before the mount was tried; the user's services that run
without a login do not wait for it. After a failed mount, sessions work in memory as before.
Repair it at a restart, or with no session running: `sudo mount /tmp/claude-<uid>`.

To go back: remove the line from `/etc/fstab` and the file from `/etc/tmpfiles.d`, then restart.

### Scripts requiring bash 4+

One: `packaging/aur/test-pkgbuild.sh` (the AUR package test) uses `mapfile`
and runs on Arch only. Every other tracked script runs on macOS system bash
(3.2).

### Other tools

- **Claude Code CLI:** see foundational table above.

### The .env split: what moves, what stays, and a mismatch

On a new machine, put behaviour and policy settings in `~/.himmel`, not
`.env`. Behaviour keys go in `~/.himmel/himmel.conf` (copy
[`himmel.conf.example`](himmel.conf.example) to start; `--fill-env` writes its answers
for these keys there). Gate policy goes in `~/.himmel/config.json` `.policy`
([template](himmel-config.example.json)). `.env` keeps the secrets and any key not yet
classified as config, until the keyring work is complete. Never empty it.

A machine set up from an older `.env` moves its keys with the update's `.env`
migration. When `.env` and `~/.himmel` hold different values for a key, the migration
names the key and both files, never the values, and asks which to keep
([updating.md](updating.md#the-env-split-what-moves-what-stays-and-a-mismatch)).
The full key list:
[config-layers.md](../internals/config-layers.md#the-env-split-what-moves-what-stays-and-a-mismatch).

### Required `.env` values (per-variable walkthrough)

`scripts/setup.sh` copies `.env.example` → `.env` for you (§4); you
then fill in your own values. Run setup with `--fill-env` to be **prompted** for each one; the prompt prints a short help
blurb (what the value is + where to get it, sourced from the `.env.example`
comments) before each field, so you don't have to read the file first. Press
Enter at a prompt to keep the current value; non-interactive shells skip the
prompt entirely.

Two kinds of variable live in `.env` and they reach code **differently**; this
is the classic "I set it in `.env` but nothing happened" tax. The same split is
documented at the top of [`.env.example`](../../.env.example):

- **TOOL-LOADED:** a himmel CLI reads `.env` itself, so a value sitting in the
  file is enough; no shell export needed.
- **PROCESS-ENV:** hooks, shell scripts, and skill tools read the **live**
  environment, not the file. Export these in the shell that launches `claude`,
  or set them in `~/.claude/settings.json` `"env": {}`. A value sitting only in
  `.env` is not seen, **except** the ones bridged from `.env` by
  `scripts/lib/load-dotenv.sh` (`HANDOVER_DIR`, `USER_SLUG`, `CR_PROFILE`, the
  `HIMMEL_INITIATIVE*` set, `HIMMEL_WHERE_ARE_WE` + `_STALE_HOURS` (but NOT
  the statusline-only `_ROLLUP_TTL` / `_SEG_TIMEOUT` knobs, which are live-env
  only), `HIMMEL_DOC_FRESHNESS` and the nudge flags; the full bridged list
  lives in the `.env.example` header), noted
  below. A third class, **SESSION-ONLY** (guardrail bypasses like
  `EDIT_ON_MAIN_OK`, per-launch opt-ins like `TELEGRAM_OWN_POLLER`), is never
  read from `.env` at all: set in the launching shell; inventoried in
  `.env.example`'s SESSION-ONLY section.

**TOOL-LOADED** (a value in `.env` is enough):

`USER_SLUG`, `JIRA_BASE_URL`, `JIRA_EMAIL`, `JIRA_API_TOKEN`
([create a token](https://id.atlassian.com/manage-profile/security/api-tokens)),
`JIRA_PROJECT_KEY` and `JIRA_CLOUD_ID`. `JIRA_BASE_URL` is where the CLI sends credentials,
so use only a trusted URL; a non-empty shell value wins, then `~/.himmel/himmel.conf`, an
active station profile or `.local`, and `.env` is a fallback for one release. What each key is and
where to get it is its comment in `.env.example`; the `--fill-env` prompt prints
the same blurb.

#### Jira Sector (optional)

A sector is a stable, coarse product area: the "where in the system" axis of a
ticket, next to epics ("what goal") and versions ("when"). Tagging every ticket
with one lets a board or report answer "where is our effort going, and which
area is starved?" without hand-tagging; together with the epic-or-standalone
rule it stops orphan tickets. Sectors are a custom Jira field, so they are off
until you configure them.

1. `node <repo-root>/scripts/jira/dist/index.js sector setup --dry-run` prints
   the explanation, a suggested nine-sector set and the exact Jira calls.
2. `... sector setup` (add `--sectors "A,B,C"` for your own set, `--yes` to skip
   the prompt) creates the single-select field and its options and prints
   a `{"jira": {"sectorField": "customfield_NNNNN"}}` snippet; merge it into
   `~/.himmel/config.json` yourself (the setup command never writes that file;
   the field id is not a secret, so it is not a `.env` key).
3. `... sector setup --opt-out` prints the `"sectorField": "none"` snippet
   instead. With it absent or `none`, `create` neither requires nor sends a Sector; the
   epic-or-standalone rule stays, and `edit --sector` and `edit-batch` refuse.

The valid options are read live from the field, so adding one in Jira needs no
code change.

**PROCESS-ENV** (export, or set in `settings.json` `"env"`; a value only in
`.env` is not read unless it's a bridged exception):

- `HIMMEL_REPO` is set for you by setup/adopt into `settings.json`; set it yourself only for a non-default clone path.
- `HANDOVER_DIR` is bridged from `.env` (run `/handover-setup`; unset means inline `<repo>/handovers/`).
- `LUNA_VAULT_PATH` is **not** bridged: export it. Unset means `~/Documents/luna`.
- `HIMMEL_INITIATIVE` (drive-to-ship auto-ship steps, opt-in, default off) is read from `.env` by the SessionStart hook; its step grammar is documented inline in `.env.example`.
- `CLAUDE_LANE_AUTO_RESEED=0` is an opt-out for the lane launchers' config auto-refresh. By default the openrouter and deepseek launchers re-seed their isolated config dirs when your `~/.claude` settings or plugin registry changed; `0` restores the once-only seed (first launch + explicit `--reseed`). Set it in the launching shell; it matters only if you use the offload lanes.
- `PERPLEXITY_API_KEY` (`/research`, `/research-deep`) and `XAI_API_KEY` (`/x-read`, `/x-pulse`, `/youtube`) are optional and provisional: those commands work only with a paid key, and blank means the feature is off. The capture pipeline handles X and YouTube links without the xAI key.

### OLLAMA_NO_CLOUD (optional — ollama zero-egress defense-in-depth pin)

Not a himmel `.env` variable: the `ollama` binary itself reads it, so it must
be set at OS/user scope (not just exported in the shell that launches
`claude`) to reach a background `ollama` service. The primary zero-egress
guarantee for the `ollama-local` lane (see `/lanes`) is structural and holds
without this: bare model names never reach cloud, cloud is opt-in only via
the `-cloud` suffix. `OLLAMA_NO_CLOUD=1` is an additional belt-and-suspenders
pin, checked (advisory, never a hard fail) by `/himmel-doctor`.

| OS | Set command |
|---|---|
| macOS | `launchctl setenv OLLAMA_NO_CLOUD 1` (current login session) — also add `export OLLAMA_NO_CLOUD=1` to your shell profile so it survives reboots |
| Linux | Add `export OLLAMA_NO_CLOUD=1` to your shell profile, or if `ollama` runs as a systemd user service, a drop-in: `systemctl --user edit ollama.service` → `Environment=OLLAMA_NO_CLOUD=1` |

For the full inventory (optional Bitbucket, Confluence, VM, and hermes keys,
the automated review / `pr-check` critic profile (`CR_PROFILE`), handover/AFK (unattended) mode tuning,
Telegram bridge flags, and the SESSION-ONLY guardrail-bypass list), read the
annotated [`.env.example`](../../.env.example); it is the single source of
truth (the complete operator flag map) and every entry there
carries its own inline guidance.

### CodeRabbit App gates (optional, per clone)

The gates are off by default. If your repository does not use CodeRabbit and
tracks no `.coderabbit.yaml` or `.coderabbit.yml`, do nothing. If it still tracks
one (a fork, or a removed App), opt out with
`git config --local himmel.coderabbit false`, or delete the file. If it uses the
CodeRabbit GitHub App, arm each clone once. This is a repo-local git config key,
not an env var, and a value in `~/.gitconfig` is ignored:

```bash
git config --local himmel.coderabbit true
```

Use a git boolean (`true`, `1`, `yes` or `on`). `cr_app_state` in
`scripts/lib/coderabbit-available.sh` puts the clone in one of four states:

| State | How you get there | Effect |
|---|---|---|
| `armed` | the key is true, or `CR_APP=1` | `scripts/check-ci.sh` reads CodeRabbit's status and findings; a finding it posted and nobody handled blocks |
| `not-configured` | the key is unset | gates off and silent. If `HEAD` tracks `.coderabbit.yaml` or `.coderabbit.yml`, `check-ci.sh` prints `CR-UNARMED` and exits `2` |
| `disabled` | the key is false, `CR_APP=0`, or `CR_PROFILE=none` | gates off and silent |
| `broken` | the key holds a value git cannot read as a boolean | gates off; `check-ci.sh` prints a warning and does not block |

`CR_PROFILE=none` wins over `CR_APP`, and `CR_APP` wins over the key.
`scripts/handover/merge-on-green.sh` records the state as `cr=<state>` in its
audit log.

---

---

## 2. Global Claude Config

`~/.claude/CLAUDE.md` must be copied from this repo on every new machine.

```bash
# Create dir if missing
mkdir -p ~/.claude

# Copy from this repo
cp docs/setup/global-claude-md.md ~/.claude/CLAUDE.md
```

Source of truth: [`docs/setup/global-claude-md.md`](global-claude-md.md).

> `CLAUDE.md` imports `@RTK.md`. `~/.claude/RTK.md` belongs to the upstream
> rtk tool: `rtk init -g` writes it, and himmel's
> `scripts/lib/reconcile-rtk-hook.sh` then routes rtk's hook through the guard
> ([§3](#3-rtk-rust-token-killer)). Never copy or hand-edit it.

### The `model` key carries no `[1m]` suffix

`~/.claude/settings.json`'s `model` key sets the station-wide default **model**.
Write it bare: `"model": "claude-fable-5-2"`, never `"claude-fable-5-2[1m]"`.
Fable 5.2 needs Claude Code v2.1.321 or later. On a Pro, Max or Ultra plan, the
first run of that version moves a saved `"claude-fable-5-1"` to the `fable` alias.
Write it bare as configuration hygiene: a suffix there is a station-wide default nobody
chose per worker, and it does not reliably change the context window. Set the mode where
it is observable, at arming.

Context mode is an **arming-time** choice instead: `--context 1m|standard` on
`headed-arm.sh` (its 7th positional), defaulting
to `standard` for every arm, chief or not; a chief (armed
through `chief.sh`, which has no `--context` flag of its own) can still
opt into `1m` via `CHIEF_CONTEXT=1m` in the launching shell. The measured
behaviour of both levers (which model ids accept the suffix, what a plain launch
actually reports, and why `--autocompact` is the half that does the work) is in
[`docs/internals/lane-calibration.md`](../internals/lane-calibration.md#context-mode--an-arming-time-choice-not-a-station-default).

### Optional personal working principles

Claude, Codex and Gemini user rule files belong to the user. Ordinary adoption
(including user-scope adoption) and updates leave them alone. Himmel’s workflow,
model routing, and integration rules live in the repository.

To use the working-principles block, copy it from the template into your own rule
file. The [shared template](user-scope-claude-md-template.md) covers four general
habits: understand the task, keep changes simple, edit surgically, and verify
the result. On a computer that already has a machine-wide install, an
[opt-in flag](migrating.md#optional-user-working-principles) adds the block for you. Compare the template and merge any updates you want.

The [operator Claude file](global-claude-md.md) and
[Gemini example](global-gemini-md.md) are plain personal configurations.
The Claude file includes the operator's RTK import.

---

## 3. RTK (Rust Token Killer)

RTK is a token-saving CLI proxy that wraps common commands.

```bash
# Install (Linux / macOS)
# or download binary from releases
cargo install rtk

# Verify: must show rtk, NOT reachingforthejack/rtk
rtk --version
rtk gain
```

⚠️ Name collision: if `rtk gain` fails, you may have reachingforthejack/rtk
(Rust Type Kit) installed instead.

### 3a. Expected post-setup state: "No hook installed" banner

After himmel machine-setup, `rtk init --show` reports:

```
[--] Hook: not found
[warn] settings.json: exists but RTK hook not configured
```

And every rewritten command prints `[rtk] /!\ No hook installed` to stderr.

**Both are benign and expected.** himmel replaces rtk's bare `rtk hook claude`
PreToolUse entry with `scripts/hooks/rtk-hook-guard.sh`, which
proxies rtk internally and adds a compound-predicate filter to fix broken
`find` rewrites. rtk's self-check looks for its own `rtk hook claude` signature
(which the guard replaces), so it can't find the hook even though rewriting is
fully operational. `rtk gain` will show real token savings accumulating.

**Do NOT run `rtk init -g` to "fix" it.** That re-adds the bare entry the setup
already replaced. The next run of `reconcile-rtk-hook.sh` collapses it back,
but there's no need to create the problem in the first place.

**If bare entries do accumulate** (e.g. you ran `rtk init -g` outside of
machine-setup), run the idempotent reconciler:

```bash
bash scripts/lib/reconcile-rtk-hook.sh ~/.claude/settings.json <himmel-path>
```

This swaps every bare `rtk hook claude` entry to the guard and collapses the
result to exactly one guard entry. Safe to run multiple times.

---

## 4. himmel Repo

```bash
git clone https://github.com/yotamleo-org/Himmel.git ~/himmel
cd ~/himmel
# contributor gates
bash scripts/setup.sh
# your own project: change this path
cd ~/path/to/your-project
node ~/himmel/scripts/himmelctl/bin.js install
```

**`himmelctl` is the install wizard and the primary install path.**
It runs the preflight + required-tools gate, then walks you through a few
questions and derives + runs the right underlying command. A missing required
tool (git/jq/python3, or a JS package manager) is auto-fetched via the platform
package manager when possible, else the wizard fails loud and points you at
the required-environment table.

With `--ask-all`, or on a computer where the installer has run before, the wizard asks about the profile (`starter`, `luna`, `operator` or `custom`; it only
seeds the default answer at each later question), the scope
(`project` or `user`, asked only on a computer that already has himmel for every project), the vault, the handover mode, lanes, always-on, graph choices,
the test VM (only when a scheduled job needs it), cadences, the PHI declaration, the Telegram bridge, the secrets walk and
the commit rules (tracker and ticket IDs). It does not ask about the plugin set: every
wizard install uses `lean`. Each question prints its own choices and help text, and `--dry-run`
shows the derived plan. On a new computer a plain `install` asks only the profile,
the vault (and its path, when it exists already), the personal or medical vault, the
secrets walk, whether to write the commit rules, and the guard plugin; everything
else, the tracker and ticket ID choices included, takes its default and is listed at
the end, and `install --ask-all` asks it all. The questions and their gating live in `scripts/himmelctl/lib/`
(cadence rows in `cadence-registry.json`, secrets in `secrets-manifest.json`). What an
adopter should know about the answers:

- **Vault.** `default-template` scaffolds a luna vault from the template and refuses a
  destination that already exists unless it carries the luna stamp; `existing` wires a
  stamped luna vault.
- **Lanes.** Codex and hermes are offered only as cross-model automated review lanes for
  `/pr-check`, never as implementation lanes. `ollama-local` and `copilot-cli` are not
  offered; they stay `dormant` rows in `scripts/lanes/lanes.json`, reachable only through
  that registry's `optInEnv`. Selecting neither codex nor hermes means `/pr-check` cannot
  satisfy `CR_REQUIRE_CROSS_MODEL`; the wizard says so at the question. The `--lanes` flag
  accepts only `none`; choose codex or hermes at the prompt or with `--with-codex` /
  `--with-hermes`.
- **Always-on** prints the unattended-run setup note with doc links instead of a one-line
  pointer; himmelctl neither runs nor publishes an OS hardening checklist (below).
- **PHI declaration** (vault is not `none`) records only your yes/no answer at
  `luna.phi.declared`; that answer creates no PHI marker (§4d). If you also name a
  medical vault path, himmelctl adds it to the list of protected folders that §4d
  names and, when you confirm and the folder exists, creates a `.salus` file in it.
- **Telegram bridge** (vault is not `none`, default `off`): see [§8.6](#86-telegram-bridge-onboarding).
  The persistence question is asked only on Linux, where it installs a systemd `--user`
  unit plus linger; elsewhere himmelctl prints a notice to enable persistence by hand.
- **Disarm cadence** is asked only when you declined a cadence; `yes` runs each declined
  unit's own `disarm`, `no` leaves it armed and the summary says so.

Flags: `--dry-run` prints the derived plan without executing; `--from-profile
<path>` replays a saved answer profile non-interactively (the wizard caches your
answers, so the same install replays verbatim); `--scope project` (below; `user`
only on a computer that already has it) runs non-interactively too, from a shipped profile rather than a saved one;
`--contribute` layers the
contributor-dev `setup.sh` primitive on top of the install (never a
question); `--lanes <csv|none>`,
`--with-codex` and `--with-hermes` answer the lane question up front (all three
are refused alongside `--from-profile`; a saved profile already carries its
lane selection and stays the sole authority on a replay). To offboard later:
`node ~/himmel/scripts/himmelctl/bin.js uninstall` (run from your own project), a thin wrapper over
`scripts/uninstall.sh`; the preview, the real run, what is removed and what is
kept, the flags and the exit codes are in [updating.md](updating.md#undo).

**Non-interactive install.** `--default-scope` only presets a
*wizard* answer; the wizard still prompts. To skip the wizard entirely, run
one of the shipped, placeholder-free adopter profiles:

```bash
# your own project: change this path
cd ~/path/to/your-project
node ~/himmel/scripts/himmelctl/bin.js install --scope project
```

This is shorthand for `--from-profile
docs/setup/profiles/adopter-project.install-profile.json`: a plain `starter`,
`pluginSet: lean` install with no lanes, no vault, and no telegram bridge (see
`docs/setup/profiles/README.md`). Point `--from-profile` at your own saved or
hand-authored profile instead for anything more; combining `--from-profile`
with `--scope` overrides just that profile's `scope` field.

**What the adopter profile does NOT do (v1, deliberate).** Two
things it reports rather than performs, because in both cases doing them would
mean the installer asserting something it cannot stand behind:

- **Lanes are probed, never installed or force-activated.** The wizard resolves each
  selected lane through the same evaluator and merged configuration `/lanes` uses
  (`scripts/lanes/probe.mjs` + `resolve.mjs`, base `lanes.json` overlaid with
  `lanes.local.json`), so the two never disagree. A lane already present is reported
  and skipped (a re-run is idempotent); an absent lane is listed under `still manual`
  with its install command, which points at `scripts/codex/install-himmel-codex.sh` or
  the POSIX branch of `docs/hermes-runbook.md`. A lane you turned off locally reports
  `DISABLED` with the `config set` command that re-enables it, and an overlay that
  forces on a lane whose binary is absent reports `MISCONFIGURED`. The probes establish that a
  binary exists, not that a lane is configured: hermes has no richer readiness probe,
  so a present hermes stays under `still manual` as a verify item, and only codex can
  report `ready`. An applied adopter install writes `profileAllowlist` and
  `profileAllowlistScope` to `lanes.local.json`; it does **not** call
  `himmelctl config set lanes.<id> on`, because that would write `probe.kind=always`
  and make an absent lane report as available.
- **No OS hardening checklist is run or published.** `himmelctl` neither executes nor
  publishes OS-level machine-hardening steps. With `alwaysOn=yes` the epilogue prints the
  links to what himmel supports for unattended runs today: the scheduler backend
  ([§4c](#4c-scheduler-backend)), scheduled cadences
  ([`docs/cadences.md`](../cadences.md)), AFK shifts and unattended workflow rules
  ([`docs/handover/afk-mode.md`](../handover/afk-mode.md)), and Linux Telegram bridge
  persistence ([§8.6](#86-telegram-bridge-onboarding)).

Every run ends with an honest summary: what was installed, what was skipped and
why, and what remains manual. Under `--dry-run` the first bucket is labelled
`would install` and the `installed` list is empty; a preview never reports
work it did not do.

On an applied adopter install, the selection narrows the runtime `/lanes`
inventory. Non-selected optional lanes whose real probes succeed remain visible
under `suppressed-by-profile`; they are physically available but not routable.
No `profileAllowlist` means the pre-profile resolver behaviour is unchanged.

**Node-less (clean) machine?** `himmelctl install` itself needs node. Run the
bootstrap shim first. It installs node (+ bun on macOS via brew; apt has no
bun package, so Linux gets node + npm and bun stays an optional post-bootstrap
step) via the platform package manager (brew/apt) then hands off to
`himmelctl install` (himmelctl's own preflight covers every other tool):

```bash
# your own project: change this path
cd ~/path/to/your-project
# Linux/macOS: preview the plan
bash ~/himmel/scripts/himmelctl/bootstrap.sh --dry-run
# then run for real
bash ~/himmel/scripts/himmelctl/bootstrap.sh
```

> **Deprecated setup shim: `scripts/machine-setup/ubuntu.sh`.** It still provisions the
> toolchain (git, python, jq, shellcheck, gitleaks, nvm+node, uv, the Claude CLI, rtk) but no
> longer wires himmel or luna itself: it prints a deprecation notice and delegates the
> wiring to `himmelctl bootstrap` → `himmelctl install`. Prefer `himmelctl install` on a
> machine that already has node, or the bootstrap shim on one that doesn't.

What the wizard runs under the hood no longer depends on a role (that
fork was removed): `scripts/adopt.sh` (the portable-core flow; see
[docs/setup/install.md](./install.md)) always runs.
Passing `--contribute` layers `scripts/setup.sh` on top of it afterward
(pre-commit install, Jira CLI build, `.env` from `.env.example`), never instead
of `adopt.sh`, and never asked as a question. On a computer that already has
himmel for every project it also installs the plugins and wires the statusline,
`env.HIMMEL_REPO` and the **UNIVERSAL hooks** into `~/.claude/settings.json`
(user scope; see §4b); on a new computer it leaves your user settings alone.

> **Build artifacts are gitignored: build them after cloning.**
> `scripts/jira/dist/index.js` and `scripts/bitbucket/dist/index.js` are TypeScript
> build outputs, NOT tracked. A fresh clone has no `dist/`, so a direct
> `node scripts/jira/dist/index.js list` dies with `MODULE_NOT_FOUND`. `bash scripts/setup.sh`
> builds them (step `[3/9]`, Jira + Bitbucket CLIs). If you skip setup, build by hand:
> ```bash
> cd ~/himmel
> # with bun instead of npm: bun install && bun run build
> cd scripts/jira && npm install && npm run build && cd ../..
> # verify
> node scripts/jira/dist/index.js list
> # same shape for the Bitbucket CLI: cd scripts/bitbucket && npm install && npm run build
> ```
> (Needs Node 18+ with npm, OR bun; see [§1](#1-required-environment).)

To **update** an existing checkout later, run `cd ~/himmel && bash scripts/himmel-update.sh` (inside Claude Code, once `himmel-ops` is installed, `/himmel-ops:himmel-update` runs the same engine):
`git pull` is what delivers himmel updates; marketplace `autoUpdate` does not.
See [`updating.md`](updating.md).

### `himmelctl status` — read-only install-state check

```bash
# your own project: change this path
cd ~/path/to/your-project
node ~/himmel/scripts/himmelctl/bin.js status
```

Options: `--items a,b`, `--json`.

Diffs desired state (the manifest at `scripts/install/manifest.json`, crossed
with your recorded install state) against actual state (live probes),
severity-grouped (red/degraded/green/n/a). Read-only: never prompts;
never mutates on repeat runs (the first check for a given target may
persist one derived state entry: the sanctioned derive-write). `--items`
scopes the run to a comma-list of item ids; `--json` emits stable
machine-readable output instead of text.

**Six luna/telegram-bridge items** probe subsystems most
adopters never opt into, so a fresh install must not read as a wall of red
for something never turned on:

| id | what it checks |
|---|---|
| `cadence-armed` | whether the configured cadence schedules are actually registered with the OS scheduler |
| `luna-sources` | each configured fetch-health source, via `fetch-health.py --probe <source>` |
| `phi-coherence` | a `.salus` marker under the vault vs. its listing in `phi-roots` — reports `degraded` on a mismatch, **never red** |
| `engine-allowlist` | armed cadence jobs' required engines against `cadence-approve-engines.sh --print-engine-list` |
| `bridge-health` | `access.json` + a live `getMe` call + exactly one `getUpdates` consumer (it counts `poller.ts` command lines anchored to THIS checkout, so a supervisor plus its poller child is one consumer, not two). Linux/macOS prefer `systemctl --user show telegram-bridge.service` and walk its MainPID's children (`pgrep -f <poller path>` when no unit exists). Any other platform reports `degraded` naming process identity as unverified, never a silent pass |
| `bridge-persistence` | whether bridge persistence will actually survive a restart |

`bridge-persistence` is pass/warn/opt-in; it never reports a hard red once
opted in. A query that FAILS reports `degraded`/unknown, never absent: "not
there" and "could not ask" stay distinct results. On Linux it checks
unit-installed + enabled + linger, each with its own `degraded` reason (a
unit that installs but whose linger step fails is reported as a partial
install with the remediation named, never auto-rolled-back; without
`loginctl enable-linger`, the systemd user unit only runs while that user is
logged in and stops at logout). On a Mac, `himmelctl bridge enable` installs and
starts a background service (the LaunchAgent `com.himmel.telegram-bridge`), and
this row checks it: a missing plist, a plist launchd has not loaded, or a
`launchctl` that cannot answer each report `degraded` with the reason and the
fix (`himmelctl bridge enable`); an installed and loaded agent reports
`present`. An unverified persistence state is never reported as
healthy. When `bridge.enabled` is not `true` in `~/.himmel/config.json`,
`bridge-persistence` and `bridge-health` report a clean absence (`n/a`), not a
failure: opting out is not a fault.

**Three items scoped by your recorded selections, not a config flag.**
`telegram-bridge`, `hermes-lanes` and `codex-cli` carry no `~/.himmel/config.json` flag of
their own, so their only record of whether you opted in is the cached wizard answers in
`install-profile.json` (see below). A missing credential or install for a feature you never
selected reports `n/a`, not red; a selected-but-absent one still reports red. A machine
with no recorded profile keeps the full-nag behavior rather than going quiet.

The scope comes from your last wizard run (the cached
`~/.claude/himmel/install-profile.json`): under **project** scope the target
is keyed by the directory you run it from, so run it from the adopted
project's root; under **user** scope the target is the single `user` entry
regardless of cwd.

### `himmelctl ensure` — converge this target

```bash
# your own project: change this path
cd ~/path/to/your-project
node ~/himmel/scripts/himmelctl/bin.js ensure
```

Options: `--profile core|luna|all`, `--items a,b`, `--prune`, `--yes`, `--dry-run`.

Three steps: a `status`-shaped pre-check read, driving whatever it reports red/degraded
through the existing install primitives (`adopt.sh`/`setup.sh`/the `wire-*.sh` libs/
`install-plugins.sh`/qmd's `qmd_install`, never reimplemented), then a `status`-shaped
post-check. Idempotent: an already-green target is a no-op.

- `--profile` reconciles the target to a different profile first (so `ensure --profile luna`
  on a core-derived target converges the luna-only items too), then converges.
- `--items` scopes the run to a comma-list of item ids; an unknown id exits 2. Unlike
  `status --items`, `ensure --items` also validates the selection's dependency closure in
  both directions before touching anything: a selection that omits a still-desired,
  red/degraded prerequisite of an item being converged, or unwires a prerequisite while a
  still-desired dependent stays, is rejected with exit 2 and zero mutation, naming both ids
  and the remedy. A prerequisite with no automated install path (a hint-only item) can
  never converge, so naming it does not satisfy the check.
- `--dry-run` prints the ordered convergence plan and makes zero mutations.
- **Converging and disabling are separately consented, and disabling is opt-in.** A default
  `ensure` only converges. Removing wiring needs `--prune`, which asks a second,
  independent `Proceed with disabling? [Y/n]` after the converge confirm, printing per-item
  evidence and the exact command for each candidate. Declining the converge confirm aborts
  the run before the prune pass. When the recorded profile looks under-recorded against
  live state, `ensure` refuses to offer mass disables even under `--prune` and points at
  the wizard.
- A non-interactive, non-dry-run run with any work to do and neither `--yes` nor `--dry-run`
  exits **2** (`non-interactive ensure requires --yes`) with zero mutations; automation
  must pass `--yes`. An already-green run needs no consent and exits 0.
- An item with no automated install path (a `config`-type item, or one with no `install`
  descriptor) is reported as a hint and never fail-closes a run that is converging. An
  enabled item you no longer want converges by its `removable` field: `per-item` runs the
  matching `unwire-*.sh`; `full-offboard-only` errors, naming the item and pointing at
  `himmelctl uninstall`.

#### `HIMMELCTL_SUDO_PASSWORD` — optional, for unattended Linux dep installs

`ensure` can converge missing host binaries (`dep`-type manifest items:
`jq`, `git`, `shellcheck`, ...) via the platform package manager. On Linux
that means `apt-get`, which needs `sudo`. `HIMMELCTL_SUDO_PASSWORD` is an
**optional** var: set it to let an unattended `ensure` run authenticate and
install via apt non-interactively; leave it unset and `ensure` falls back to
the non-interactive `sudo -n` form, which never prompts and never hangs:
a dep whose sudo would PROMPT for a password fails FAST rather than blocking
forever waiting for interactive input nobody outside a Claude session is
there to provide. `sudo -n` is **not** an unconditional failure: where sudo
is already cached from a recent authentication, or the account is configured
`NOPASSWD`, it succeeds and the dep installs normally; the var only matters
when authentication would actually prompt. Resolution order mirrors every other himmel
`.env`-backed setting: a live `HIMMELCTL_SUDO_PASSWORD` in the process
environment wins; otherwise it's read from the **primary checkout's**
`.env`. Without it configured, `ensure` prints a one-line advisory (once per
run, never per dep item) pointing here; it never reveals whether the var
was merely absent or present-but-empty, only "not configured".

**Security:** the password is passed to `sudo` on **stdin only** (`sudo -S
-p ''`), never as a command-line argument (`ps`-visible to every user on
the box), never logged, never printed in a `--dry-run` preview or an error
message, and never present in the **child process's environment** either:
`ensure` passes every apt/brew primitive an explicit, scrubbed copy
of its own environment with `HIMMELCTL_SUDO_PASSWORD` deleted. An
inherited env var would otherwise be readable from `/proc/<pid>/environ` by
any other process running as your user for the primitive's whole lifetime,
and would propagate to every grandchild it spawns (apt hooks, postinst
scripts, ...), none of which need it. A timed-out primitive is torn down as a
process group, best-effort: a descendant that deliberately leaves the group (a `setsid`, a
double-fork) survives it.

Because the value lives in a plaintext `.env` file, treat it like any other
secret in that file:
- The primary checkout's `.env` **must stay untracked**; it is already
  listed in himmel's `.gitignore`; never `git add -f` it or copy its
  contents into a tracked file.
- Give it **owner-only permissions** on Linux/macOS: `chmod 600 .env`.
- Where available, prefer a real secret manager (your OS keychain, `pass`,
  a vault/secrets-manager integration, CI secret store, ...) over a
  plaintext `.env` value. Set `HIMMELCTL_SUDO_PASSWORD` in the process
  environment from there instead of writing it to disk at all; recall the
  resolution order above (a live process-env value always wins over the
  `.env` fallback), so this requires no code changes, just not writing the
  file-based fallback.

macOS needs no equivalent for a standard Homebrew install: the default prefix is owned by
the invoking user, so `brew install` never prompts. `HIMMELCTL_SUDO_PASSWORD` has no effect
on brew; a brew failure from a custom prefix or bad permissions needs manual remediation.

The three generic guardrails (`auto-approve-safe-bash`, `block-edit-on-main`,
`block-read-secrets`) can live at the **user** scope (protects every repo you
work in) or the **project** scope only (a new install is project scope). himmel ships them project-level, so if
you also wire them at the user scope they would fire twice inside himmel: a
doubled bash spawn per tool call. `setup-hooks.sh --guardrail-mode` manages the
himmel-owned user-level block so exactly one layer is active. Your user settings
are wired only on a computer that already has himmel for every project; on a new
computer do not run the `global` mode:

```bash
cd ~/himmel
# global, the default: protect all your repos. Inside himmel the user-level copies
# run through guardrail-skip-in-himmel.js, one cheap node spawn, no double bash.
# add --yes to skip the prompt
bash scripts/setup-hooks.sh --guardrail-mode global
# project: drop the user-level block, so himmel only is protected by a single native spawn.
bash scripts/setup-hooks.sh --guardrail-mode project
```

A bare `bash scripts/setup-hooks.sh`, run from `~/himmel`, installs the git hooks and only *prints* the
current mode. `/himmel-ops:himmel-update` reports if a global block's baked node path drifts.

After setup, fill in your `.env` values; see the per-variable walkthrough in
[§1 Required `.env` values](#required-env-values-per-variable-walkthrough), or
re-run setup with `--fill-env` to be prompted with inline help for each field:

```bash
cd ~/himmel
# Fill in Jira token, or run setup with --fill-env for guided prompts
# set JIRA_API_TOKEN=
vi .env

# Verify
node scripts/jira/dist/index.js list
pre-commit run --all-files
```

The Jira line needs Jira set up; skip it otherwise. On a fresh `main`
checkout the worktree-isolation hook always fails;
`SKIP=worktree-isolation pre-commit run --all-files` leaves it out, and what
still fails then is worth reading.

### Adopter config file — `~/.himmel/config.json`

The luna-cadence, PHI-declaration and telegram-bridge wizard answers above are
written to a single shared adopter config document, `~/.himmel/config.json`
(override: `HIMMEL_LUNA_CONFIG_PATH`), the same path on every platform. This
is **not** the wizard's own private answer cache
(`~/.claude/himmel/install-profile.json`, mentioned above); that file
replays your wizard answers on a `--from-profile` run; this one is the
runtime config document the luna/bridge subsystems themselves read. Writes
are atomic (write-to-temp, validate, rename) and keep one timestamped `.bak`.

Schema v1 fields himmelctl manages: `version` (exactly `1`), `luna.vaultPath`,
`luna.cadence.enabled`, `luna.cadence.schedules.*` (a `time`, and an optional `day` for
`health`), `luna.cadence.models.*`, `luna.phi.declared` and `bridge.enabled`. Their types
and defaults are in `scripts/himmelctl/lib/luna-config.js`. A key **not** among them (top
level or nested) is yours: an install keeps it untouched and prints one `WARN` naming it. A
value of the wrong type for a managed field is refused. A file from an older install may
also carry `bridge.envPath` and `bridge.whisper`: they are left as they are, and nothing
reads them.

`luna.phi.declared` records only the adopter's yes/no **answer** to the PHI
question above; himmelctl creates none of the PHI markers themselves; §4d
below stays the authority on those (the `.salus` marker, the `phi-roots`
listing, the egress-denylist entries).

The wizard writes **only the fields the run actually supplied**. An
unsupplied section (a contributor run, or an adopter who answered
`vault=none` and so never saw these questions) is left exactly as loaded on
disk, never coerced to a default; the write is skipped entirely when nothing
changed.

**Older or hand-trimmed files are migrated, not rejected**. If
the file lacks any field in the table, the install fills each missing field
from the default above (or from this run's own wizard answer, where it asked),
after backing the file up byte-exact to `config.json.bak-<timestamp>` and
recording that backup in the install provenance ledger. It prints one
`himmelctl: migrated ~/.himmel/config.json: <field> = <value> (default | wizard answer)`
line per field. A value you set is never dropped or rewritten, known key or
not. A second run finds nothing missing, so it writes nothing and makes no
second backup; `--dry-run` reports the migration and writes nothing. A file
that is not valid JSON is refused and left untouched; the error names the
hand-fix command (`cp <file> <file>.hand-fix.bak && $EDITOR <file>`).

**Where the bridge takes its own settings** (nothing in `config.json` sets these):

- The bridge's `.env` file is `~/.claude/channels/telegram/.env`, or the file
  `TELEGRAM_ENV` names.
- The speech program is `WHISPER_CLI`, or `whisper-cli` on `PATH`, or the one in
  the whisper folder (`~/.himmel/whisper`, or `WHISPER_DIR`).
- The speech model is `WHISPER_MODEL` (a full path), or `ggml-small.bin` in the
  whisper folder.

`WHISPER_CLI`, `WHISPER_MODEL` and `WHISPER_DIR` are read from the environment of
the bridge process. A line in the bridge's `.env` file does not set them.
`himmelctl` checks them from its own environment.

### 4a. Optional — single-writer opt-out

For personal repos that commit straight to main (e.g. `luna`, `salus`, your docs/state repo),
opt them out of the `block-edit-on-main` hook by dropping a local `.single-writer`
marker at each repo's root. The marker is gitignored (via global excludes) so it
never propagates to a clone; a checkout without it stays protected.

```bash
# Single-writer opt-out for block-edit-on-main: ignore the marker
# globally once, then drop one in each single-writer repo: change the paths to yours.
EX="$(git config --global core.excludesfile)"
[ -z "$EX" ] && EX="$HOME/.config/git/ignore" && mkdir -p "$(dirname "$EX")" && git config --global core.excludesfile "$EX"
grep -qxF ".single-writer" "$EX" 2>/dev/null || printf '.single-writer\n' >> "$EX"
touch ~/Documents/luna/.single-writer ~/Documents/salus/.single-writer ~/Documents/github/work-notes/.single-writer
```

This lets those repos opt out of the on-main edit block locally without the marker
ever being committed.

### 4b. Hook scope: user vs project

A new computer is wired per project, and `scripts/setup.sh` leaves your user
settings alone. What follows is for a computer that already has himmel for every
project. There himmel's hooks split into two scopes. `scripts/setup.sh` (and `adopt --scope
user`) wires the **UNIVERSAL** set into your **user-scope** `~/.claude/settings.json`
so they apply to *every* Claude session, in any directory, not just inside the
himmel clone:

- **UNIVERSAL (user scope):** `auto-approve-safe-bash`, `block-edit-on-main`,
  `block-read-secrets` (PreToolUse) + `inject-initiative` (SessionStart). Without
  user-scope wiring, a session launched outside the repo has no auto-approve (so
  the allow-listed Jira CLI gets denied) and no auto-ship-step injector (so `HIMMEL_INITIATIVE`
  never fires).
- **HIMMEL-DEV-ONLY (project scope):** `check-cr-marker-on-pr-create`,
  `block-backend-tier`, `auto-arm-on-cap`, `check-update-available`, …; they only
  make sense while working inside the himmel repo, so they stay in the repo's
  committed `.claude/settings.json` and are **not** user-wired.

The hooks reference **this clone's absolute path** and dedup by hook *basename*, so
re-running setup after moving the clone repairs the wiring instead of double-wiring.
A fresh contributor who clones himmel still gets the safety hooks from the committed
project `.claude/settings.json` even before running setup.

**Duplication is harmless but not free.** Inside the himmel repo the UNIVERSAL
hooks are wired at both scopes and fire twice; the verdict is the same (two
auto-approve passes = the same allow; two block passes = the same block), so
setup stays silent about it in-repo, but each call pays two bash startups and
`himmel-doctor` check C81 WARNs. To keep one layer, follow
[migrating.md → Hook owner](migrating.md#hook-owner). For *another* adopted project that also carries a project-scope copy, setup prints
an advisory that names the duplicate hooks and says to keep the project copy,
which `launch-guard` needs.

`HIMMEL_INITIATIVE` and the AFK (unattended) pair are read from the himmel clone's `.env`
by the SessionStart hook (a value exported in the launching shell or set in
settings.json `env` still wins); they ship **commented** in `.env.example`, so the
opt-in default-OFF is preserved; uncomment one line to enable.

`scripts/uninstall.sh` step `[6/8]` is the symmetric teardown: it removes exactly
what setup/adopt wired (preserving your non-himmel keys); `--skip-settings` keeps it.

### 4c. Scheduler backend

Scheduled cadence jobs (`scripts/luna/pipeline-cadence.sh`) run through the OS
scheduler. The *scheduler backend* must exist or a scheduled job silently never
fires:

- **Linux:** the cadence jobs use your user crontab, so a cron daemon must be
  running. `at` + `atd` is only needed for a one-shot job you schedule yourself,
  such as the command `scripts/handover/schedule-resume.sh` prints
  (`sudo apt install -y at && sudo systemctl enable --now atd`).
  On Arch/CachyOS, `cronie.service` can also stop every Node cron job: the
  **C146-cronie-compat** check finds it, and the fix is under "Node cron jobs
  crash under cronie on Arch/CachyOS" above.
- **macOS:** uses `crontab`, which ships with the system. Scheduled jobs use cron
  there, not `at`. There is nothing to install or enable. Cron cannot read
  `~/Documents`, `~/Desktop` or `~/Downloads`: see the macOS notes under
  [1. Required environment](#per-platform-additions).
  `scripts/machine-setup/macos.sh` (**ALPHA**) is an optional helper; see
  [macOS clean install](#macos-clean-install-end-to-end).

Diagnose any existing install with `/himmel-doctor` (the **C9-scheduler** check
reports OK / WARN + the exact per-OS remediation; it never runs a privileged
command).

### 4d. Optional — PHI vault marker

Drop a `.salus` marker file at the root of every PHI-bearing vault (e.g.
`~/Documents/salus`). The `claude-deepseek` launcher **refuses to start (exit 3,
no override)** when the directory you launch from, or any directory above it,
carries the marker; `claude-openrouter` refuses only when the launch directory
itself carries it. Native Codex and T3 Code launches do not check the marker.
For a hand-rolled PHI vault the marker is
**not placed by any himmel script**; create it by hand (a vault scaffolded
via `setup.sh --medical` gets it automatically):

```bash
touch ~/Documents/salus/.salus
```

A PHI root without a marker can instead be listed, one absolute path per line,
in `~/.config/claude-glm/phi-roots` (the harness-wide PHI config directory; the
name outlived the GLM lane).

### 4e. qmd search bootstrap (optional)

> **Skip** if you don't use qmd semantic search over the himmel docs + luna vault. Optional; the harness runs without it.

qmd is a local markdown search engine (BM25 + vector + rerank). himmel's clone
runs it as a **shared HTTP daemon** (`localhost:8181`) auto-brought-up
by the `qmd` plugin's SessionStart hook, so every session shares one read-only
index. The standalone CLI installs from a **local clone of the carried fork
`yotamleo-org/qmd`** until tobi/qmd#1029 is fixed upstream (the
launcher forwards signals to bun, upstream PR tobi/qmd#1030; a follow-up pins
back to `tobi/qmd`, and re-running the install re-points an existing clone's
origin in place), pinned to an immutable commit SHA
rather than a mutable branch. Never `bun add -g @tobilu/qmd`
directly, which EPERM-wedges on this project's machines (zombie `qmd mcp`
stdio processes hold locks) and bun blocks its postinstall script. `bun` itself is
still required to build the clone (project rule: bun, never npm; see §1
foundational table). The install runs this for you only with `--with-qmd`
(`adopt.sh`'s `wire_qmd_core`: it installs qmd, registers the `himmel`
collection and best-effort runs `qmd pull`). `bash scripts/setup.sh` step
`[4/9]` only registers the collection when qmd is already installed. This
section is the **manual bootstrap** if you skipped that or want the luna vault
indexed too.

```bash
cd ~/himmel
# 1. Install the qmd CLI: clone the fork, build it with bun, then symlink it
#    onto the bun-global @tobilu/qmd path.
#    The script scripts/lib/qmd-bin.sh is the one place for this, also used by adopt.sh
#    and setup.sh. Repo, ref and clone dir are overridable via QMD_FORK_REPO,
#    QMD_FORK_REF and QMD_FORK_DIR. Idempotent, so re-run to update.
bash scripts/lib/qmd-bin.sh install

# 2. Pull the embedding and rerank models. WARNING: about 2.1 GB download. Ctrl-C-safe:
#    a re-run resumes. Run once. Semantic search needs these.
qmd pull

# 3. Register collections. Idempotent, so skip ones you do not have.
qmd collection add ~/himmel                 --name himmel
# your luna vault
qmd collection add ~/Documents/luna         --name luna

# 3b. Optional: choose the embed model BEFORE the first embed. gemma is the
#     default. Qwen3-Embedding-0.6B retrieves better but needs a build-capable
#     GPU host to embed a corpus. See docs/internals/qmd-embed-model.md.
bash scripts/luna/qmd-embed-model.sh capability
# only on a build-capable host
bash scripts/luna/qmd-embed-model.sh set qwen

# 4. Index and embed. qmd update ingests new and changed docs, which is fast. qmd embed
#    builds the vector embeddings, CPU-intensive on a big vault. The luna vault
#    can take tens of minutes on first embed, and later runs are incremental.
qmd update
qmd embed

# Verify
qmd collection list
# lists collections and doc counts, so the index is registered
qmd status
```

Notes:
- The qmd Claude plugin ships a path stub in `~/.claude/plugins/cache/qmd/qmd/<v>/bin/qmd`
  that references an unbuilt `dist/`; `scripts/lib/fix-qmd-stub.sh` (run by setup +
  adopt) rewrites it to locate the bun-global install so plain `qmd` works everywhere.
- Stop the shared daemon: `qmd mcp stop`. The index is sqlite+WAL read per query, so
  docs added by `qmd update` are live immediately; no daemon restart needed.

---

## 5. Luna Vault

> **Skip** if you don't use the Luna vault (the author's personal Obsidian vault). §§5a, 6, 7, 8, 8.6 all depend on it; skip those too.

> Canonical layout (after the layout fix): the vault lives at `~/Documents/luna`, flat, not double-nested. If your machine has `~/Documents/luna/luna` from a pre-fix clone, `scripts/machine-setup/ubuntu.sh` includes a migration step that flattens it.

```bash
# Clone or restore from backup, to a flat path, NOT Documents/luna/luna
git clone <luna-remote> ~/Documents/luna

# Install pre-commit hooks
cd ~/Documents/luna
# or: pipx install pre-commit
uv tool install pre-commit
pre-commit install
pre-commit install --hook-type commit-msg
pre-commit install --hook-type pre-push

# Verify
pre-commit run --all-files
```

Hooks: `gitleaks` (secrets scan) + standard hooks. Luna-specific rules live in `~/Documents/luna/CLAUDE.md` (not linked here; it's in a different repo).

> Vault not at `~/Documents/luna`, or want to route a repo's session notes to a different vault? Point the end-session-wiki capture at it; see [Choosing the target vault](../luna/end-session-wiki.md#choosing-the-target-vault) (and §7 below).

### 5a. Optional — Obsidian Web Clipper templates

If you'll be clipping web pages into Luna (X posts, articles, Reddit threads, newsletters, YouTube videos), install the Obsidian Web Clipper Chrome extension + drop in the 6 pre-built JSON templates that ship with Luna. **Skip if you only want to use Luna for native notes.**

```bash
# Templates ship in the Luna repo:
ls ~/Documents/luna/_Templates/Web-Clipper/import/
# 01-General-Article.json, 02-Research-Article.json, 03-Tweet.json,
# 04-Reddit-Thread.json, 05-Newsletter.json, 06-YouTube-Video.json,
# README.md
```

Install:

1. Install [Obsidian Web Clipper](https://obsidian.md/clipper) from the Chrome Web Store.
2. Extension icon → **Settings** (gear) → scroll to **Templates**.
3. **Drag and drop** all 6 `.json` files from `~/Documents/luna/_Templates/Web-Clipper/import/` onto the Templates list. Six templates appear: names, triggers, properties, body all wired up.
4. Mark **General Article** as Default template (it has no triggers → fires when no other template matches).
5. Confirm `path: "Clippings"` matches Luna's `Clippings/` folder (or change in extension settings).
6. Smoke-test: clip any `x.com/...` URL → confirm Tweet template fires + note lands in `Clippings/`.

The drag-and-drop is the entire install. Trigger tables + post-install tuning live in luna at `_Templates/Web-Clipper/import/README.md`; the *why* behind each section lives in luna at `30-Resources/Tech/Obsidian Web Clipper Templates.md` (both in the luna repo, not linkable from himmel).

Triage of clipped notes (action items / labels / Related Notes hygiene) is implemented as the **`obsidian-triage`** plugin shipped from himmel's marketplace; see §6 below for install. The handover is tracked in the operator's private handover repo.

---

## 6. Claude Code Plugins

> **Skip** if you skipped §5 (Luna vault). The plugins in this section are either luna-dependent or personal-workflow tools; none are required for core himmel operation. Install only what you need.

Plugins live at `~/.claude/plugins/`. Different install methods per plugin: read the **Source** column carefully:

| Plugin | Source | Install method | Why |
|--------|--------|----------------|-----|
| `handover` | himmel marketplace | `/plugin install` after adding himmel marketplace | Handover doc workflows for cross-session continuity |
| `obsidian-triage` | himmel marketplace | `/plugin install` after adding himmel marketplace | Autonomous triage of Web Clipper output: `/triage-clips` + `/synthesize-clips`. Required only if you set up the Web Clipper templates in §5a |

### Two-tier plugin profile: ALWAYS / ON-DEMAND / NOT INSTALLED

`docs/setup/settings-template.json` splits every plugin's install/enable state
into three tiers; its own `_enabledPluginsComment` / `_onDemandPluginsComment` /
`_onDemandConnectorsComment` are the authoritative definitions; summarized here:

- **ALWAYS** (`enabledPlugins` → `true`): installed AND enabled on every himmel
  machine; the `true` entries in the template. `lean-skills` replaces `superpowers` +
  `mattpocock-skills`: it vendors verbatim just the subset himmel actually uses (see
  `marketplace/plugins/lean-skills/README.md`). `plannotator-effective-html` (the
  design/UI kit) is design-profile-gated (the `design` profile in
  `scripts/lanes/plugin-profiles.json`): it opts in per design/UI work.
- **ON-DEMAND** (a key of the top-level `onDemandPlugins` object, also `false`
  in `enabledPlugins`): INSTALLED by `install-plugins.sh` but left
  DISABLED, reachable in one command, costing no session-start context. The
  toggle command is below.
- **NOT INSTALLED** (an `enabledPlugins` `false` entry absent from
  `onDemandPlugins`): the earlier lean floor, unchanged by the
  two-tier profile; the next subsection covers this tier, and re-enabling
  one there still means `claude plugin install`, not just `enable`.

**Design profile: log in to `context7` and `agent-native-dispatch` once per
machine.** Both stay on for design work: `context7` serves current library
docs, and `agent-native-dispatch` is the hosted Builder.io MCP server
(`https://dispatch.agent-native.com/mcp`) that `builder-visual@himmel`
registers when the `design` profile enables it. Until each is authenticated, a
design worker cannot answer the OAuth prompt and looks hung. To log in,
make sure the plugin is enabled, start an interactive `claude` session, run
`/mcp`, pick each server and choose Authenticate. `himmel-doctor` check
`C72-design-mcp-auth` warns when either login is missing (it reads the local
MCP OAuth store, no network call, and stays silent where that store is a
keychain). Never use `agent-native-dispatch` on salus/PHI work.

#### Toggling the on-demand tier — `plugin-profile.sh` / `/profile`

`scripts/machine-setup/plugin-profile.sh` is the **only**
sanctioned writer for an on-demand flip. It writes solely through
`claude plugin enable|disable <spec> --scope user`, never a hand-edited
settings.json (hook-blocked: `block-edit-live-settings`). The `/profile` slash
command wraps it.

```bash
# both tiers + live state + neededBy
bash scripts/machine-setup/plugin-profile.sh list
# disable every on-demand plugin that is currently enabled
bash scripts/machine-setup/plugin-profile.sh lean
# enable installed on-demand plugins at user scope
bash scripts/machine-setup/plugin-profile.sh full
# enable one, user scope
bash scripts/machine-setup/plugin-profile.sh enable  <spec>
# disable one, user scope
bash scripts/machine-setup/plugin-profile.sh disable <spec>
```

`<spec>` takes a bare plugin name (`context7`) when it is unambiguous across
both tiers, or the full `plugin@marketplace` form. `--dry-run` prints the
`claude plugin …` command instead of running it; `--json` (list only) emits
the tier table as JSON; `--template PATH` overrides the template. `disable`
refuses the three harness-operational plugins `handover@himmel`,
`himmel-ops@himmel`, `qmd@himmel`; disabling any of them would break the
session running the command.

Each write is verified: after `claude plugin enable|disable` the script re-reads
`claude plugin list` and confirms the **user-scope** state, so an exit-0 no-op is
reported rather than acknowledged (project/local state is never read as user
state; those settings may still override the effective state). Exit codes: `0`
reached (or already there); `1` a CLI call failed, the state could not be read
or verified, or a bulk `lean`/`full` had any write refused (floor) or failed;
`2` usage error or a single `disable <spec>` refused by the floor.

`plugin-profile.sh list` prints every on-demand plugin with its live state and what needs
it (`neededBy`). Three have a toggle effect worth knowing:

- Disabling `telegram-himmel@himmel` is what disables its `telegram` MCP (behind
  `/telegram-clip` and the Telegram connector parts).
- `codex@openai-codex` must be **installed**, never enabled: the codex worker lanes resolve
  its cached companion by glob.
- `obsidian-triage@himmel` (`/luna-ingest` and the luna clip pipeline) need not be enabled
  here for the pipeline to run; see the cadence exception below.


An on-demand enable is a LIVE toggle only: an opt-in reconcile
(`HIMMEL_RECONCILE_PLUGINS=1`, e.g. via `/himmel-ops:himmel-update`) writes the
template's `enabledPlugins` map verbatim and turns it back off; see the
floor-reapply note below, which now applies to this tier too. To keep one on
permanently on **this** machine, record `"<spec>": true` in
`~/.claude/settings.local.json` as himmel reconciliation input. The next
opt-in reconcile copies that value into `settings.json`; Claude Code does not
read the user sibling as a runtime settings layer.

#### On-demand CONNECTORS — not installed or managed by himmel

The template's `onDemandConnectors` (`claude-in-chrome`, the claude.ai
Gmail/Drive/Calendar connectors as `google-workspace`) is discovery-only:
himmel does not install or configure either. `claude-in-chrome` is a per-site
permission in the Chrome extension; `google-workspace` is a toggle under
claude.ai → Settings → Connectors. They're listed in the template purely so
`plugin-profile.sh list` can name them and the install summary can point at
them.

#### Cadence exception: force-enabling an on-demand plugin per run

`scripts/luna/pipeline-cadence.sh`'s `emit_settings_fragment` force-enables
`obsidian-triage@himmel` via a `--settings` fragment
(`{"enabledPlugins": {"obsidian-triage@himmel": true}}`) on every cadence run:
`--settings` is the highest non-managed precedence layer, so it wins over a
`settings.local.json` disable and keeps the cadence live even while the
machine's own profile leaves `obsidian-triage` on the on-demand tier,
disabled. This is the pattern for any future unattended job that depends on
an on-demand plugin: force-enable it per run via its own settings fragment,
never by flipping the machine's live profile.

### Lean profile — disabled by default, enable on need

This is the **NOT INSTALLED** tier of the two-tier profile above:
none of these plugins are keys of `onDemandPlugins`, so
re-enabling one here is a full `claude plugin install`, not just an
`enable`. `docs/setup/settings-template.json` ships **lean**: the re-enableable
`@claude-plugins-official` plugins are `false` in
`enabledPlugins`, so every adopter and every re-provisioned machine gets the minimal set by
default. (`pr-review-toolkit` is also `false` but not re-enabled here: `/pr-check`
dispatches `pr-review-toolkit:*` agents only when `CR_CLAUDE_AGENTS=1`.)

Turn any of them back on with one command (`--scope user` shown; swap for
`project`/`local` per [Scope](#scope-user-vs-project) above):

```bash
claude plugin install <name>@claude-plugins-official --scope user
```

The names are the `false` entries of `enabledPlugins` in the template that are not keys of
`onDemandPlugins` (minus `pr-review-toolkit`, above). Notes for the ones
that need one:

- `github`: gh CLI is the standing project rule; enable only for a one-off need.
- `code-review`: himmel ships its own `pr-review-toolkit(-himmel)` critics; enable this only
  to also run the upstream flow.
- `pyright-lsp`: operator convention is not to flip it on at user scope; dispatch a
  subagent with the plugin enabled for the one python task instead.
- `atlassian`: not in the template. Jira is CLI-first (`scripts/jira/dist/index.js`); enable
  only when a session needs interactive Confluence/Atlassian skills. The optional atlassian
  **MCP** integration is separate (see [Optional integrations](#optional-integrations)).
- `claude-md-management` powers `/claude-md-audit`, which degrades to a one-line re-enable
  hint while it is off.
- `hookify`: scaffolds hooks from a prompt; dev-authoring only.
- `security-guidance`: redundant with himmel's CR gate; see the note below.

> **Note:** `scripts/machine-setup/install-plugins.sh`
> calls `claude plugin install` for the union of
> `enabledPlugins` entries flagged `true` and `onDemandPlugins` keys (mirrored
> `false` in `enabledPlugins`). A fresh adopt/re-provision therefore installs
> the ALWAYS and ON-DEMAND tiers, not the NOT INSTALLED plugins above or the
> pre-lean default. Use the per-plugin commands above to opt any of
> those NOT INSTALLED plugins back in.

> **Note:** the floor is re-applied on every `/himmel-ops:himmel-update` by
> `scripts/machine-setup/reconcile-enabled-plugins.sh`, a **whitelist**
> reconciler, not the additive-only installer above: anything `true` in your
> live `enabledPlugins` that isn't `true` in the template is forced back to
> `false`, so a manual "turn it back on" toggle does not survive the next
> update. Preview without writing: `bash
> scripts/machine-setup/reconcile-enabled-plugins.sh --dry-run --scope user`;
> an already-converged machine prints `no drift — already at the lean floor.`
> `~/.claude/settings.local.json` is the one file reconcile never rewrites;
> it is read as an override that wins in **both** directions: a `true` there
> keeps a personal plugin (e.g. `codex@openai-codex`) enabled through every
> reconcile, a `false` there drops a floor plugin (e.g. `playwright`) you
> don't want. Toggling a plugin off with `claude plugin disable` while its key
> is still `true` in `settings.local.json` does not stick: the next
> reconcile reads the override, not the live `claude plugin` state, and turns
> it back on. Change the override, not just the live toggle. This is the same
> mechanism the on-demand tier's escape hatch above relies on;
> it is not floor-specific.

#### `security-guidance` — recommended OFF

`security-guidance@claude-plugins-official` runs an **LLM diff review at the end
of every turn**, an **agentic commit review on every `git commit`**, and ~9 hooks
per session (Claude *and* Codex wiring). himmel already gates the same surface,
harder and later: the `/pr-check` cross-model critic panel must be clean before
`gh pr create` (the review-owed marker hook blocks it otherwise), and the CodeRabbit App
review (which can only run once the PR exists) must be clean, with zero
unresolved threads, before merge. Running `security-guidance` too means paying a
model call per turn for a weaker version of a check those gates already block
on, and adding process spawns to the pool that a kernel-handle
leak was traced to.

**Adopter default: OFF.** `docs/setup/settings-template.json` and the `user`
profile in `scripts/lanes/plugin-profiles.json` both ship it `false`; no
adopter or dispatched lane enables it.

**Already on?** The default does not change a user-scope install: a machine
that enabled it earlier (user scope, Claude + Codex) keeps it on until you
disable it:

```bash
claude plugin disable security-guidance@claude-plugins-official
```

Re-enable per-session or per-repo instead if you ever want the per-turn review
back.

### Install sequence

```bash
# himmel marketplace (carries handover + obsidian-triage)
# inside Claude Code:
#   /plugin marketplace add /path/to/Himmel/marketplace
#   /plugin install handover
#
#   # Optional — Web Clipper triage stack (skip if §5a was skipped)
#   /plugin install obsidian-triage
```

After restoring plugins, verify skills load. This obsidian-triage command should
exit 0, with either "no Clippings/" or a preview of each clip:

```
/triage-clips --dry-run
```

### Scope: user vs project

The `/plugin install` flow above records the plugin at **user scope** (`~/.claude/settings.json`), enabled for you across every project. That's the right default for personal-workflow plugins. The alternative is **project scope**: declare the marketplace + plugins in a *repo's* `.claude/settings.json`, so anyone who clones that repo gets them auto-known and enabled (each person is still prompted to trust the marketplace on first use).

The setup scripts let you pick: `scripts/machine-setup/install-plugins.sh` takes `--scope user|project|local` (default `user`).
The top-level setup script prompts you to choose. For project/local the target is the **current directory**, so run from the repo you want the plugins scoped to. The CLI does it directly too: `claude plugin install <name>@himmel --scope project` writes the block below for you. Same keys, different file:

```jsonc
// <repo>/.claude/settings.json
{
  "extraKnownMarketplaces": {
    "himmel": { "source": { "source": "github", "repo": "yotamleo-org/Himmel" } }
  },
  "enabledPlugins": {
    "obsidian-triage@himmel": true
  }
}
```

Pick by intent: *yours, everywhere* → user scope; *part of this project, shared on clone* → project scope. Committing `extraKnownMarketplaces` ships a "trust this third-party registry" into the repo: fine for your own repos, a supply-chain call if it has outside contributors. (The JSON above is the illustrative hand-edit form. himmel's setup scripts instead read [`settings-template.json`](settings-template.json) (which registers the marketplace from a local `directory` source rather than the GitHub repo shown above) and apply the plugin set at whichever `--scope` you pick.)

### Direct install (copy-paste, no setup script)

The [Install sequence](#install-sequence) above runs as part of the machine
setup. To skip setup and just add the marketplace + the plugins you want,
choosing the scope per command, copy-paste instead:

```bash
# Register the marketplace (once; run it against a clone's marketplace/ directory,
# because the bare GitHub name fails with "Marketplace file not found")
claude plugin marketplace add /path/to/Himmel/marketplace

# Install plugins — --scope user (default, every project) or
# --scope project (this repo's .claude/settings.json, shared on clone)
claude plugin install handover@himmel         --scope user
claude plugin install obsidian-triage@himmel  --scope user
claude plugin install himmel-ops@himmel       --scope user
# optional operator-coupled fork: telegram-himmel@himmel
```

To register the marketplace from the GitHub repo instead of a clone, declare it
in `extraKnownMarketplaces` (any settings file) with a `github` source whose
`path` is the manifest's path inside the repo:
`"himmel": { "source": { "source": "github", "repo": "yotamleo-org/Himmel", "path": "marketplace/.claude-plugin/marketplace.json" } }`.
The field shape comes from the
[Claude Code marketplace reference](https://code.claude.com/docs/en/plugins/marketplace-reference.md#fields-by-type);
himmel has not run this form live.

Or install the entire manifest (the himmel plugins plus the official ones it
builds on) in one shot from a clone, at a chosen scope:

```bash
git clone https://github.com/yotamleo-org/Himmel himmel
bash himmel/scripts/machine-setup/install-plugins.sh --scope project
```

The plugins carry their own slash commands + skills; that's all you need to use
them.

### Troubleshooting: `Host key verification failed` on plugin install

Most `@himmel` plugins install from the **local** marketplace clone. The
vendored third-party ones (for example `impeccable` or `plannotator-effective-html`)
are sourced from a separate GitHub repo, so Claude Code must `git clone` them over
the network. himmel's manifest points each at an explicit **HTTPS** url so a fresh
machine clones over HTTPS (no SSH host key needed). If you still hit:

```
Failed to clone repository: ... No ED25519 host key is known for github.com
and you have requested strict checking. Host key verification failed.
```

your git is rewriting HTTPS → SSH (a `url."git@github.com:".insteadOf
"https://github.com/"` in `~/.gitconfig`), so the clone resolves over SSH on a
box with no `github.com` entry in `~/.ssh/known_hosts`. Pre-seed the host key
once, then retry the install:

```bash
ssh-keyscan github.com >> ~/.ssh/known_hosts
claude plugin install impeccable@himmel --scope user
```

### Remove / move between scopes

The steps for each scope are in the marketplace README: [remove, or move between scopes](../../marketplace/README.md#remove-or-move-between-scopes).

---

## 7. End-session wiki hook (auto-capture to Luna vault)

> **Skip** if you don't use the Luna vault; this hook writes session notes there and has no effect without it.

Every Claude Code session is auto-captured to the Luna vault as a structured note under `sessions/YYYY/MM/YYYY-MM-DD-HHMM-<repo>-<branch>.md` via a `SessionEnd` hook. Full schema + opt-out in [`docs/luna/end-session-wiki.md`](../luna/end-session-wiki.md).

A session under 60 s writes no note; the threshold is `min_duration_seconds` (default `60`) in the repo's `.claude/end-session-wiki.json`, which the install does not create, so set it there to change it.

A vault install wires this hook for you: `adopt.sh --profile all` or `luna` (a vault install, not the way to install himmel into one project, which is [`--scope project` with the default `core` profile](install.md)), and the wizard's existing-vault step. The per-repo tiers of `/end-session-wiki-setup` write only `.claude/end-session-wiki.json`, so for those, and for a machine installed before the install wired it, add the block to `~/.claude/settings.json` yourself (back the file up first):

```json
"SessionEnd": [
  {
    "hooks": [
      {
        "type": "command",
        "command": "bash \"<himmel-path>/scripts/hooks/end-session-wiki.sh\"",
        "shell": "bash",
        "timeout": 30
      }
    ]
  }
]
```

If you re-run `adopt.sh` on a machine that uses the opt-ins, pass them again:
`--with-qmd` (qmd search), `--with-jira` (the Jira CLI) and, with
`--scope project` and `--profile core` or `all`, `--with-guard-plugin` (the
`himmel-guard` plugin). A run without them leaves what is installed in place
but does not re-run those steps.

For per-repo opt-out, env-var disable, dry-run mode, and full operational reference, see [`docs/luna/end-session-wiki.md`](../luna/end-session-wiki.md).

---

## 8. MCP Servers

`himmelctl status` now reports the `graphify-mcp` item by checking its
registration in `~/.claude.json` (for a focused check:
`node scripts/himmelctl/bin.js status --items graphify-mcp`).

### tokensave — dropped

Do not install tokensave: it lost to plain Grep+Read, and a fresh install never
registers it. The evaluation is in the
[tooling catalog](../tooling-catalog.md#tokensave-dropped).

### graphify — optional knowledge-graph CLI + MCP server

graphify powers the structure/architecture half of the retrieval routing
(qmd finds content, **graphify explains structure**; see `CLAUDE.md`). Opt-in;
install via setup:

```bash
bash scripts/setup.sh --with-graphify
```

(Installs the himmel fork via `uv tool install` at a pinned commit SHA;
an existing foreign graphify install is adopted as-is, never reinstalled;
see `scripts/lib/graphify-bin.sh`.)

The install exposes two binaries: `graphify` (the CLI) and `graphify-mcp`
(the MCP server). The CLI (`graphify query|explain|path`, `worker-graph.sh`) is the
supported path and what agents use. **The MCP server is on demand, not
default**: `setup.sh --with-graphify` (and `adopt.sh
--with-graphify` at `user`/`local` scope) write the absolute `graphify-mcp` path
into the on-demand registry `~/.config/himmel/mcp-on-demand.json` (override
`HIMMEL_MCP_ONDEMAND_FILE`) and never into `~/.claude.json`, so a normal
session does not load its 10 tool schemas. To use `mcp__graphify__*`, generate
the profile and launch with it (`node scripts/mcp/build-mcp-profiles.mjs`, then
`claude --strict-mcp-config --mcp-config .claude/mcp-profiles/local.graph.json`).
`adopt.sh --scope project` still registers the **bare** name in the committed
`.mcp.json` (a project adopter's explicit choice, portable across machines).

To (re-)register on demand by hand:
`bash scripts/lib/graphify-bin.sh register-mcp-on-demand`. A machine that
registered graphify at user scope before this change keeps loading it by default
until you run `claude mcp remove graphify -s user` and then the command above.

Claude Code is the only agent graphify needs (no codex/other-CLI prerequisite).

**What a graph pass spends on this machine.** The himmel graph comes from us
with each update (`bash scripts/himmel-update.sh`); you do not build it.
Without a graph choice, graphify builds the code structure from a local parse for free, and a semantic pass that runs on a repo other than himmel describes its markdown on this machine's Claude subscription, only after a usage check and never on an API key; choose none to keep the structure only.
With the graph choice none, graphify builds only the code structure from a local parse, with no model calls and no cost.
`node scripts/himmelctl/lib/graph-choices.js check` prints this station's
state; `bash scripts/himmel-doctor.sh --only C88` shows it too.

Graph refresh stays lean-invoke (`graphify <corpus-copy> --update`), never
a hook; extraction backends are governed by the egress matrix; see the
graphify section in `CLAUDE.md`.

### Optional integrations

> **Skip** if you don't use Atlassian (Jira/Confluence).

Configure in Claude Code settings (`~/.claude/settings.json`):

- **atlassian**: Jira/Confluence MCP (requires token)

---

## 8.6. Telegram bridge onboarding

> **Skip** if you don't use the Telegram bridge for sending messages to Claude. This is operator-specific infrastructure; it is not required for any core himmel workflow.

> **Shorter path:** [remote-setup.md](remote-setup.md#part-1) sets up the token, the pairing and the bridge with one helper command and no ids to type. The manual steps below still work.

`scripts/setup.sh` step `[7/9]` runs
`scripts/setup/onboard-telegram.sh`: **scaffold-only**, also safe to
run standalone. It:

- creates `~/.claude/channels/telegram/` + a `TELEGRAM_BOT_TOKEN=` `.env`
  template (never overwrites an existing `.env`);
- reports `access.json` (pairing) status. Setup **never writes
  `access.json`**: the allowlist is a prompt-injection surface and the live
  bridge must be restarted by the operator after edits. Create it yourself:
  `{"allowFrom":["<your-telegram-user-id>"]}`;
- **never starts the bridge** (one `getUpdates` owner per token; a blind
  start could 409-conflict a live poller). Bring-up after token + pairing:
  `bash scripts/telegram/restart-bridge.sh start`. Reboot persistence + full ops:
  [`scripts/telegram/README.md`](../../scripts/telegram/README.md) /
  [`docs/internals/telegram-bridge.md`](../internals/telegram-bridge.md).

To find the ids for `access.json` without guessing, run
`bun scripts/telegram/onboard.ts [--timeout <seconds>]` (default 300s)
**before** bringing the bridge up: it prints a one-time nonce, waits for that
nonce to come back in a Telegram message, then reports the `chat.id` /
`chat.type` / `from.id` it arrived on: the values you hand-copy in. It is a
`getUpdates` consumer itself, so it **refuses to start while a poller is
live** (the same one-owner-per-token rule); stop the bridge first
(`bash scripts/telegram/restart-bridge.sh stop`, or
`bun scripts/telegram/supervisor.ts --kill`) if it is already running. Like
the rest of setup it **never writes `access.json` itself**. Full walkthrough:
[`scripts/telegram/README.md`](../../scripts/telegram/README.md).

---

## 9. Verification Checklist

### CORE — required for any adopter

- [ ] `rtk --version` works
- [ ] `pre-commit run --all-files` passes in himmel
- [ ] Claude Code loads and hooks fire (run any command; check no hook errors appear)
- [ ] Worktree round-trip: `/worktree test/smoke` creates a worktree; `/clean` removes it after merging

### OPTIONAL — per integration

**graphify:**
- [ ] `graphify --version` works; a fresh session does NOT list the `graphify` MCP server (on demand), and `~/.config/himmel/mcp-on-demand.json` holds its entry, which a `graph`-profile session connects

**Jira / HIMMEL project:**
- [ ] `node scripts/jira/dist/index.js list` returns HIMMEL issues

**Luna vault:**
- [ ] `pre-commit run --all-files` passes in Luna vault

**Luna cadence (only if `pipeline` was armed in the wizard's cadences question):**
- [ ] `node scripts/himmelctl/bin.js status --items cadence-armed,engine-allowlist,luna-sources` reports `green`/`n/a`, not `red`

**Telegram bridge:**
- [ ] Bridge responds to a test message sent from Telegram
- [ ] (only if bridge persistence was installed) `node scripts/himmelctl/bin.js status --items bridge-persistence,bridge-health` reports `green`/`n/a`, not `degraded`

---

## `core.hooksPath` gate

The machine-setup script (`ubuntu.sh`) gates the post-clone
flow on `git config --get core.hooksPath` being either unset OR set to
an existing path inside the himmel working tree. If neither holds, setup
aborts before `pre-commit install` runs.

Why: a repo moved or renamed on disk keeps a hard-coded absolute `core.hooksPath` in
`.git/config`, and git then silently skips every pre-commit and pre-push hook. This gate
catches that.

The same script (`scripts/hooks/check-hookspath.sh`) is wired in
three other places:

1. `.pre-commit-config.yaml` pre-commit stage: every commit fails if
   misconfigured.
2. `himmel-doctor` check C65 runs it and reports a misconfigured
   `core.hooksPath`. Nothing wires it as a SessionStart hook: neither the
   shared `docs/setup/settings-template.json` nor the installer adds one, so
   add it by hand (below) if you want a warning at session start.
3. The smoke test at `scripts/hooks/test-check-hookspath.sh` covers the unset, set-inside-repo
   (absolute and relative), set-but-missing, set-outside-repo, bypass-via-env,
   outside-any-git-repo and linked-worktree cases.

### Existing machines (not freshly cloned)

For a one-line warning when a session starts on a misconfigured repo, copy
the following fragment into the `SessionStart[0].hooks` array of
`~/.claude/settings.json` (replacing `<himmel-path>` with the absolute path
to your himmel clone). It is non-blocking:

```json
{
  "type": "command",
  "command": "bash \"<himmel-path>/scripts/hooks/check-hookspath.sh\"",
  "shell": "bash",
  "timeout": 10
}
```

### Intentional bypass

If you have a legitimate reason to point `core.hooksPath` outside the repo
(running a custom hook manager, e.g. lefthook, husky-in-parent-dir), set:

```
HOOKSPATH_OK=1 git commit ...
HOOKSPATH_OK=1 bash scripts/machine-setup/ubuntu.sh ...
```

Session-sticky: the env var must be set in the shell that launches the
operation; it cannot be injected per-call by Claude. To restore the gate,
unset the variable and re-launch.

The SessionStart hook has NO bypass: it is non-blocking; the printed
warning IS the affordance.

### Manual repro (verify the gate works)

```bash
# Inside a himmel clone:
git config core.hooksPath /tmp/nope
git commit --allow-empty -m "should be blocked"
# Expect: exit nonzero, "⛔ check-hookspath: core.hooksPath points
# at a path that does not exist" in stderr, no new commit created.
# (The pre-commit framework invokes the bash script, which uses ⛔.)
git config --unset core.hooksPath
```
