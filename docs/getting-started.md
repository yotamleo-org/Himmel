# Getting Started

Audience: newcomer. This page is the first task: protect one spare project
with himmel, see a guardrail refuse a risky edit, make one change in a
worktree, then undo it all. If you want to run or develop himmel itself
instead, that contributor path is in
[setup/new-machine.md](setup/new-machine.md#4-himmel-repo).

The ten steps below are the same sequence as the
[adoption trail's practice climb](adoption-trail-levels.html#trial), and that
sequence is the canonical one. The steps work on a Mac with Apple Silicon too;
Intel Macs are not supported. Each step says which folder to run it from and what you should see, and
step 10 undoes the install. A different result means stop and read
[setup/install.md](setup/install.md). The
[daily-loop walkthrough](daily-loop.md) explains every hook. It is optional.

> **What is himmel?** The control plane for AI workflows: it governs and
> watches the coding agents you already run (Claude Code, and Codex for the
> guardrails), and
> each part turns on or off on its own. It is not itself a harness, the program
> that runs the agent. Each change is built
> in its own worktree, passes the checks git runs and your tests, is reviewed (by a second
> model too, once you add one), and merges through one gate. Hooks refuse
> risky actions before they run, so the rules hold even when nobody remembers
> them. In a himmel checkout, handover notes carry the work across sessions; in
> your own project, the install copies their setup and resume scripts, and resume
> has been shown running. See the [README](../README.md) for the full pitch and the
> [advantages](../README.md#what-you-get).

## The first protected project, in ten steps

Do this on a throwaway or a small repo first. The paths below use
`~/try-himmel` for the project and `~/himmel` for the himmel download; they
are two separate folders, and the install writes into the project, not into
the download.

### 1. Install the tools

You need git, node with npm, jq, python3 and Claude Code. The installer
checks for them. It stops with install hints if git, jq or python3 is missing. It also stops,
and installs nothing, if Claude Code is missing and Codex is not there. A `--dry-run` does not make that last check.
You also need gitleaks before your first commit: the commit hook refuses without it.

You also need [T3 Code](https://t3.codes): a chief and its workers run as T3 Code threads. The
installer does not check for it, and the guards and commit checks work without it.

Two more tools are used later, not by the install: [bun](https://bun.sh) runs the local UI
(`himmelctl ui`), and [gh](https://cli.github.com) opens the pull request in "Your first loop"
(run `gh auth login` once, in a terminal on this computer).

On Debian or Ubuntu (needs sudo; Ubuntu's nodejs package ships without npm):

```bash
sudo apt-get update
sudo apt-get install -y nodejs npm git jq python3 curl gitleaks
curl -fsSL https://claude.ai/install.sh | bash
```

On macOS, with [Homebrew](https://brew.sh) installed first. The bash macOS ships works, but its
python3 is too old for some scripts. The last line puts `~/.local/bin`, where `claude` and
`pre-commit` land, on your `PATH`.

```bash
eval "$(/opt/homebrew/bin/brew shellenv)" && echo 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> ~/.zprofile
brew install node git jq python bash uv gitleaks
curl -fsSL https://claude.ai/install.sh | bash
uv tool install pre-commit
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zprofile
```

You should see: `claude` is found in a new terminal. On a Mac, open a new terminal after the
last line. Before it, the terminal says `claude: command not found`. Why `~/.zprofile`:
[Put `~/.local/bin` on your `PATH`](setup/new-machine.md#put-localbin-on-your-path-macos).

### 2. Sign in to Claude Code

Run `claude`, finish the sign-in in the browser it opens, and leave with
`/exit`. An account problem then shows up before himmel is involved.

```bash
claude --version
```

You should see: a version number followed by `(Claude Code)`.

**No browser? Use an API key.** On a machine with no browser, such as one you reach over SSH,
you can run `claude` against OpenRouter with an OpenRouter key. Keep the key in a file that only
you can read. That also keeps it out of your shell history. Create the file, then open it in an
editor and paste the key on one line:

```bash
(umask 077; touch ~/.openrouter-key) && chmod 600 ~/.openrouter-key
```

Then set these variables in the shell that runs `claude`:

```bash
export ANTHROPIC_BASE_URL=https://openrouter.ai/api
export ANTHROPIC_AUTH_TOKEN="$(cat ~/.openrouter-key)"
export ANTHROPIC_API_KEY=
export ANTHROPIC_MODEL=anthropic/claude-haiku-5.5
```

`ANTHROPIC_API_KEY` stays empty on purpose. You should see `claude` start and answer without
opening a browser. For himmel's own OpenRouter launcher, see
[launchers](launchers.md#claude-openrouter).

### 3. Make a spare project and name the folder you are in

If you have never used git on this computer, set your name and email first. You do this once per user account.
Without them, the commit below stops with `Author identity unknown` or uses a made-up
`user@host.local` address.

```bash
git config --global user.name "Your Name"
git config --global user.email "you@example.com"
```

Then the project:

```bash
mkdir ~/try-himmel && cd ~/try-himmel && git init -b main
git commit --allow-empty -m "chore: initial commit #1"
pwd
```

You should see: `pwd` prints the full path of `~/try-himmel`, the project
you are about to protect. The installer acts on the folder you run it from,
so a wrong folder here is a wrong install. The commit is made before any himmel hook
exists; it still carries a ticket reference (`#1`), as every later commit
must. Use your own repository instead if you prefer, but it needs at least one
commit and a clean `git status`. No remote is needed.

### 4. Download himmel next to your projects

```bash
# the installer lives here, clone it once
git clone https://github.com/yotamleo-org/Himmel ~/himmel
```

You should see: git ends without an error. This folder is the download; you
never work inside it.

### 5. Preview the footprint

Run from `~/try-himmel`:

```bash
node ~/himmel/scripts/himmelctl/bin.js install --scope project --dry-run
bash ~/himmel/scripts/adopt.sh --profile core --scope project --dry-run
```

You should see: both change nothing. The first prints a summary of what the
install would run, its list headed
`would install (--dry-run — NOTHING below was executed):`; the second prints
one `DRY:` line for each file and setting it would write. `git status` is
still clean. No Node on the
machine? Install it with the commands in step 1.

### 6. Install

Run from `~/try-himmel`:

```bash
node ~/himmel/scripts/himmelctl/bin.js install --scope project
git status --short
```

In a terminal the installer may ask `Commit the install on main now (the one allowed commit
there)? [y/N]`: press Enter for no, because step 8 commits it. It may also offer to take
secrets in the terminal; this trial needs none, so skip them.

This install uses the starter answers; the other answers, and how to move
between them later, are on [Install profiles](setup/profiles/README.md).

Project scope keeps this project's own settings in this project, but it does
not keep every write there. Even this install writes to your home folder: the
plugin cache and the marketplace list under `~/.claude/plugins/`, the
status-line config `~/.claude/claude-hud.json`, a trust entry for the project
in `~/.claude.json`, the `himmelctl` and `himmel` launchers in `~/.local/bin`,
the installer's cache in `~/.claude/himmel/`, and the install record and a copy
of the uninstaller in `~/.himmel/`.
[What changes on your machine](setup/footprint.md) lists every path and what
uninstall does with it.

The starter install also sets up qmd, the local search tool, with small
models that run on your machine. It asks nothing; add `--without-search` to
the install command (or set `"qmd": false` in an answers file) to leave it
out. It is
the longest part of this step and downloads about 3 GB: a ~1 GB clone of the
qmd source in `~/.himmel/qmd-fork` and about 2.1 GB of search models in
`~/.cache/qmd`. If you do not have `bun`, the install first puts the pinned
release in `~/.bun` (no sudo) and links it as `~/.local/bin/bun`. The search is
not limited to this project: the download and a `himmel` search collection in
`~/.config/qmd` live in your home folder, and the qmd search server on port
8181 serves every project on the machine. The server keeps running after the
install finishes.
[What changes on your machine](setup/footprint.md#local-search-and-bun)
lists each path and how to remove it. To change the search models, run
`bash <himmel>/scripts/luna/qmd-embed-model.sh set gemma|qwen|remote`; `remote`
sends your notes and searches off the machine. `himmelctl status` shows `qmd-binary`,
`qmd-himmel-collection` and `qmd-daemon` for this project.

You should see: in `~/try-himmel`, `git status` lists `.claude/`, `scripts/`,
`.gitignore` and `.worktreeinclude` as **untracked**. The install is on disk but not yet in your
project's history. That matters in step 9. In your own repository, a path it
already tracks shows as modified instead, or not at all.

### 7. See the harmless refusal

Start `claude` in `~/try-himmel` and ask it to create `hello.txt`.

You should see: on `main` the edit is refused with
`block-edit-on-main: refusing to edit …`, and `hello.txt` does not exist. That
refusal is the guardrail working, not an error. Leave Claude with `/exit`.

### 8. Commit and merge the install

Run from `~/try-himmel`. The installer placed plain git hooks, because this
project has no `.pre-commit-config.yaml`. The commit hook refuses a commit made
directly on `main`. Commit on a branch and
fast-forward. The commit hook also needs gitleaks (step 1):

```bash
git switch -c chore/install-himmel
git add -A
git commit -m "chore: install himmel #1"
git switch main
git merge --ff-only chore/install-himmel
```

Where the plain git hooks run, the commit-msg gate wants a ticket reference in
every message (`COMMIT REJECTED: no ticket reference matched`). With no
`JIRA_PROJECT_KEY` set, `#<number>` satisfies it (as above). On a repo whose `main` is branch-protected, push the branch and
merge it through a PR instead; if your default branch has another name, use it
in place of `main`. If the repo has an `origin`, push `chore/install-himmel`
and merge it through a PR before step 9, because the worktree is cut from
`origin/main`. (The trail's version of this step lets the installer make the
one commit on `main` itself, with `adopt.sh --commit-install`; either way the
install is in `main`'s history before step 9.)

You should see: `git log --oneline -1` on `main` shows
`chore: install himmel #1`, and `git status` is clean.

The path of your himmel download (the status line and `HIMMEL_REPO`) is written
to `.claude/settings.local.json`, which the install adds to `.gitignore`. The
committed `.claude/settings.json` holds no path of this machine, so a teammate
needs no edit: they run the install once in their clone.

### 9. Create the worktree, then relaunch inside it

Run from `~/try-himmel`:

```bash
bash scripts/worktree.sh feat/try-himmel
```

You should see: it prints the path,
`.claude/worktrees/feat+try-himmel`. With no remote it also warns that it is
branching from local `main`; that is normal. It does not move a running Claude
Code session: quit, then run `claude` from inside that path. A worktree is cut
from committed history, so cutting it before step 8 gives you a folder
**without** the hooks or the edit guard.

### 10. Verify, preview the undo, then undo

Verify from inside the worktree
(`~/try-himmel/.claude/worktrees/feat+try-himmel`): `.claude/settings.json`,
`scripts/hooks/block-edit-on-main.sh` and `scripts/worktree.sh` all exist,
`claude` can create `hello.txt` there, and
`node ~/himmel/scripts/himmelctl/bin.js status` shows no drift. Then run the
loop below once before you undo, or go straight to the undo.

Undo from the project folder you installed into (`~/try-himmel`), not from
the worktree: the uninstaller acts on the folder you run it from.

```bash
cd ~/try-himmel
# lists what stays and what goes
node ~/himmel/scripts/himmelctl/bin.js uninstall --dry-run
# --yes is required without a terminal
node ~/himmel/scripts/himmelctl/bin.js uninstall --yes
```

You should see: it removes the files the install recorded (git shows them
as deleted), keeps your own files and any copy it does not recognize, and
prints `verified: no himmel wiring left in …`. Your Telegram pairing and
bridge state stay unless you add `--purge-state`. If you committed the install, commit the
removal too, on a branch as in step 8. To keep the committed himmel files instead, run
`git status` first, then `git restore <file> …` naming only the himmel files it lists; anything you
name loses its uncommitted edits. The worktree from step 9 keeps its
own copy of the install. To remove it, run `git worktree remove --force
.claude/worktrees/feat+try-himmel`. `--force` also drops any uncommitted work in it.

That is the whole install for the common case. **The full guide is
[setup/install.md](setup/install.md)**: prerequisites, what each
install profile lands, and the adaptation checklist for a
repo that is not himmel. Already have himmel wired some older way? See
[setup/migrating.md](setup/migrating.md).

> **Developing himmel itself** (running the repo standalone, hacking on its
> code) is a different path: see
> [setup/new-machine.md](setup/new-machine.md#4-himmel-repo).

## Minimal config

**`USER_SLUG`** is your kebab-case handle (e.g. `jane-doe`). Skip it and himmel
derives one from your Git host login (GitHub or Bitbucket), or else your
`git config user.name`. That is the whole required
configuration; luna, Telegram, [hermes](hermes-runbook.md) and Jira are all
opt-in. The details, including the companion vault, are in
[setup/install.md](setup/install.md#minimal-config).

**For your first loop you need none of this**, because the installer already
did the work. Skip straight to the loop.

## Your first loop

The first time, skip the first line below: you are already in the worktree you
opened in step 9, on `feat/try-himmel` with `claude` running inside it, so make
your change there and use that branch name in the push line. For every later
change, make a new worktree, `cd` into the path it prints and relaunch `claude`
there before you edit. The hooks below only fire inside an active session. The
throwaway project from step 3 has no remote, so the push and PR lines need a
GitHub remote first (`git remote add origin <url>`); without one, stop after
the commit. The throwaway's first worktree was cut from local `main` and
already has the install commit. Once `origin` exists, every new worktree is cut from
`origin/main`, which lacks the install commit until you push
`chore/install-himmel` and merge it there through a PR. The day-to-day loop is:

Cut the worktree:

```bash
bash scripts/worktree.sh feat/my-thing
```

The branch must be `type/slug`, with type one of `feat`, `fix`, `chore`, `docs`, `refactor` or
`test`. Never edit `main`. `cd` into the printed path and relaunch `claude` there, then make a
small change with it. A full himmel checkout also has the `/worktree` slash command; a starter
install copies only `scripts/worktree.sh`.

Commit and push:

```bash
git add -A && git commit -m "feat: my change #2" && git push -u origin feat/my-thing
```

The conventional-commit gate fires at commit (the `#2` is the ticket reference it wants, see
step 8). The pre-push hook lets this branch push through; it refuses a default-branch push.

In Claude Code, review the branch against `origin/<base>`:

```
/himmel-ops:pr-check
```

Open and merge the pull request (`gh pr create`, then `gh pr merge --squash`), then prune
merged worktrees:

```bash
bash scripts/clean.sh
```

In a himmel checkout, `/himmel-ops:pr-check` is also spelled `/pr-check`, and
`scripts/clean.sh` is also `/clean`. On an item you
already track, `/handover` saves notes on what you did and where you left off, so the next
session (or a teammate) resumes with full context; see below.

> **Handover in your own project.** The install copies `/handover-resume` and
> `scripts/handover/set-handover-dir.sh`. `/handover` and `/handover-setup` come with the
> `handover` plugin, which a starter project does not enable; add it from the project's root
> with `claude plugin install handover@himmel --scope project`, commit the changed settings
> and restart Claude Code. Run
> `bash scripts/handover/set-handover-dir.sh <folder>`, with an existing folder,
> to choose where notes live: the folder you name, in your vault or a separate
> git repo, is recorded as `HANDOVER_DIR`. `/handover` has no default: it writes into an existing tracked item,
> and a fresh project has none. Only a himmel checkout has been shown running the
> commands that create an item or write a note (`new-*`, end-session). The scripts
> that open, merge and flush a handover branch's PR (`pr-open.sh`, `pr-merge.sh`,
> `flush.sh`) are not copied. `/handover-resume` here picks up an item already in
> this repo's bucket of the store you chose. Where a note lands and how
> `/handover-resume` reads it are in
> [the daily-loop handover step](daily-loop.md#10-handover).

**How to tell it's working:** if you try to edit a file on `main` you'll get a
`block-edit-on-main` message pointing you back into a worktree
(`bash scripts/worktree.sh feat/<scope>`). That message means the guardrail works; it is not an error.
(If you also installed the optional pre-commit gates,
`pre-commit run --all-files` should pass too.)

**You're done when:** `/himmel-ops:pr-check` reports clean, the PR merges, and
`bash scripts/clean.sh` removes the worktree. To verify, run
`cd ~/try-himmel && git checkout main && git pull && git log --oneline -3` and
look for your change on `main`. (Run it from the project folder: `main` is
checked out there, so `git checkout main` fails inside a linked worktree.)

Want every hook and gate explained at the moment it fires, on a real toy
change? The optional **[daily-loop walkthrough](daily-loop.md)** runs the real
workflow on a real branch. It is the best way to see what each guard
does before you rely on it.

Going unattended later: `/afk-shift --limit 5` dispatches scoped tickets as
parallel agents that open PRs while you sleep ([AFK (unattended) mode](handover/afk-mode.md)).

## Initiative mode + planning pipelines

Two optional accelerators sit on top of the loop. Both are opt-in.

### `HIMMEL_INITIATIVE` — drive-to-ship

When set, each session drives finished work toward shipping at *natural
completion points* (a logical chunk is done **and** verified), instead of
waiting for you to say "ship it" each time. In the default (interactive)
profile, the `all` master switch runs four auto-ship steps, in order:

1. `prcheck`: run `/pr-check` and loop until the review is clean.
2. `pr`: open or refresh the PR.
3. `ticket`: transition the Jira ticket.
4. `handover`: write the handover.

> **Merging is opt-in.** None of the four interactive auto-ship steps
> merges. The full grammar does include `merge` and `public` auto-ship steps,
> used by the AFK profile or an explicit subset. Know what `merge`
> means before enabling it: **the auto-ship step itself authorizes an autonomous private
> merge**. `ARMAUTOMERGE` only selects *which* merge path it takes; it is not
> an extra on/off gate. To turn merging off, do not enable the step. The merge
> paths and the retired `public` step are in
> [configuration.md](configuration.md#41-env--the-file-based-config). The
> directive also can't relax any safety rail. The guards your install has still
> apply. In a himmel checkout, a review must also pass before a PR is opened,
> the branch's commits must carry the `Platforms tested:` line (for script
> changes) and the `Security reviewed:` line (for anything but docs), and history
> rewrites and edits to your own settings stay refused.

**Enable it in the launching shell** (it's read at session start):

```bash
# the four interactive steps
HIMMEL_INITIATIVE=all claude
# just CR + open the PR
HIMMEL_INITIATIVE=prcheck,pr claude
```

An unset, falsy or typo value is **OFF** (the default). The full grammar (a
comma-subset of eight steps), the per-step semantics and the unattended profile
are in [configuration.md](configuration.md#41-env--the-file-based-config).

**Most people should leave the aggressive auto-ship steps OFF.** It is the
default because auto-opening PRs and transitioning tickets is a lot of
initiative. If you want some of it, start conservative (`prcheck`, or
`prcheck,handover`) and reserve `all` (or the AFK profile) for
trusted/AFK contexts.

**Per-project override (user default + per-repo tightening).** Beyond the
launching-shell variable, you can set it via the `env` block in
`settings.json`, which Claude Code makes visible to the session's hooks. Per
Claude Code's settings precedence, a **project** `.claude/settings.json`
deep-merges over your **user** `~/.claude/settings.json`, so you can set a
machine-wide default and override it per repo:

```jsonc
// ~/.claude/settings.json — your default for every repo
{ "env": { "HIMMEL_INITIATIVE": "prcheck,handover" } }

// <repo>/.claude/settings.json — make THIS repo stricter (off) or freer (all)
{ "env": { "HIMMEL_INITIATIVE": "0", "HIMMEL_INITIATIVE_AFK": "0" } }
```

A value exported in the launching shell takes precedence over `settings.json`
(per Claude Code's docs), and any change needs a **session restart** to take
effect.

### `/himmel-ops:minerva` — idea → critic-hardened plan

Runs brainstorm → spec → plan as one pipeline with an adversarial critic between
each stage, so every artifact is red-teamed before it advances. Use it for any
feature/design work before writing code. It stops at the plan (it doesn't
implement) and hands off.

## You're in control

himmel makes the workflow *structurally* safe, but nothing is hidden, and the
rules are yours to read and change:

- **Everything is plain files.** Rules live in [`CLAUDE.md`](../CLAUDE.md), hooks
  and permissions in `.claude/settings.json`, gates in `.pre-commit-config.yaml`.
  Read them; change them.
- **What himmel adds to your repo:** Claude Code hooks (they block edits on
  `main`, block secret reads and refuse a merge while CI is red or a review
  finding is open) and git hooks for commit and push. A himmel checkout also
  requires a passing review before it opens a PR. Claude Code's own auto mode
  may refuse a command in an unattended session; that check is not himmel's.
  The full inventory:
  [`docs/internals/enforcement.md`](internals/enforcement.md).
- **A refusal tells you what to do.** Each guard names the reason and the way on.
  [configuration.md](configuration.md) lists every guard, and the
  [`stuck-playbook`](internals/stuck-playbook.md) has the recovery steps.
- **No surprise network or spend.** Optional integrations are opt-in, headless
  Claude calls are gated, and the local Jira CLI talks only to your own Atlassian
  site. In your project one exception remains: `/pr-check` runs an external
  reviewer where its command line or key is set up, and with `CR_PROFILE` unset
  that can spend paid Codex usage (`CR_PROFILE=none` means Claude only). A
  himmel checkout adds two at session start: an update check that fetches from
  your clone's remote and, if Codex is installed, a check of its hook approvals,
  for which a signed-in Codex contacts chatgpt.com. `UPDATE_CHECK_DISABLE=1`
  turns both off. The settings are in [configuration.md](configuration.md).

## Where to go next

| You want to… | Read |
|---|---|
| See one full loop explained | [daily-loop.md](daily-loop.md) |
| See every knob, gate, and off switch in one place | [configuration.md](configuration.md) |
| Understand every hook + gate | [internals/enforcement.md](internals/enforcement.md) |
| Browse the slash commands | [commands-catalog.md](commands-catalog.md) |
| Browse every tool/script | [tooling-catalog.md](tooling-catalog.md) |
| Run unattended overnight | [handover/afk-mode.md](handover/afk-mode.md) |
| Adopt the core in another repo | [setup/install.md](setup/install.md) |
| Full machine setup + gotchas | [setup/new-machine.md](setup/new-machine.md) |
| Update the harness + upgrade the vault | [setup/updating.md](setup/updating.md) |
| Uninstall / offboard himmel | `node ~/himmel/scripts/himmelctl/bin.js uninstall` (execs [`scripts/uninstall.sh`](../scripts/uninstall.sh); see [updating.md](setup/updating.md#uninstalling--offboarding)) |

Working as an LLM in this repo? Start from [`llms.txt`](../llms.txt) — the
machine-readable map.
