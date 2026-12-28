# Getting Started

Audience: newcomer. This page is the first task: protect one spare project
with himmel, see a guardrail refuse a risky edit, make one change in a
worktree, then undo it all. If you want to run or develop himmel itself
instead, that contributor path is in
[setup/new-machine.md](setup/new-machine.md#4-himmel-repo).

The ten steps below are the same sequence as the
[adoption trail's practice climb](adoption-trail-levels.html#trial), and that
sequence is the canonical one. On 2026-10-23 it was run end to end on a clean
Linux virtual machine with a sandboxed home folder: install, commit, worktree
and undo. The editor refusal in step 7 was checked by calling the edit hook
directly, not in a live Claude Code session. The steps work on a Mac with Apple Silicon too;
Intel Macs are not supported. Each step says which folder to run it from and what you should see, and
step 10 undoes the install. A different result means stop and read
[setup/install.md](setup/install.md). The
[daily-loop walkthrough](daily-loop.md), which narrates every hook, is
*optional depth*; the steps below stand on their own.

> **What is himmel?** The control plane for AI workflows: it governs and
> watches the coding agents you already run (Claude Code, and Codex for the
> guardrails), and
> each part turns on or off on its own. It is not itself a harness, the program
> that runs the agent. Each change is built
> in its own worktree, passes git gates and tests, is reviewed (by a second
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
checks for them and stops with install hints if one is missing.

```bash
# Debian or Ubuntu (needs sudo); Ubuntu's nodejs package ships without npm
sudo apt-get update
sudo apt-get install -y nodejs npm git jq python3 curl
curl -fsSL https://claude.ai/install.sh | bash

# macOS with Homebrew; the bash and python3 macOS ships are too old for some scripts
brew install node git jq python bash uv
curl -fsSL https://claude.ai/install.sh | bash
uv tool install pre-commit
# claude and pre-commit land in ~/.local/bin. Put that folder on your PATH.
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

On a Mac that has never run git, set your name and email first. You do this once per user account.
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
git clone https://github.com/yotamleo-org/Himmel ~/himmel   # once; the installer lives here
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
still clean. Without `bun` installed, the second also prints
`WARN: 'bun' not found — qmd search will be skipped`. That is fine for this trial. No Node on the
machine? Run
`bash ~/himmel/scripts/himmelctl/bootstrap.sh` first.

### 6. Install

Run from `~/try-himmel`:

```bash
node ~/himmel/scripts/himmelctl/bin.js install --scope project
git status --short
```

These steps were run with project scope only. A `--scope user` install wires
himmel for every project on the machine instead (see
[setup/install.md](setup/install.md)); steps 8 to 10 are not written for it.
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

Run from `~/try-himmel`. On a machine without the `pre-commit` tool the
installer places plain git hooks, and the commit hook then refuses a commit
made directly on `main`. (With `pre-commit` present the hooks run whatever
your `.pre-commit-config.yaml` lists, and a starter install writes none, so
nothing refuses.) Commit on a branch and
fast-forward either way:

```bash
git switch -c chore/install-himmel
git add -A
git commit -m "chore: install himmel #1"
git switch main
git merge --ff-only chore/install-himmel
```

Where the plain git hooks run, the commit-msg gate wants a ticket reference in
every message (`COMMIT REJECTED: no ticket reference matched`). With no
`JIRA_PROJECT_KEY` set, `#<number>` satisfies it (as above); for a repo with
no ticket convention, `TICKET_ID_REQUIRED=0 git commit …` switches the
requirement off. On a repo whose `main` is branch-protected, push the branch and
merge it through a PR instead; if your default branch has another name, use it
in place of `main`. If the repo has an `origin`, push `chore/install-himmel`
and merge it through a PR before step 9, because the worktree is cut from
`origin/main`. (The trail's version of this step lets the installer make the
one commit on `main` itself, with `adopt.sh --commit-install`; either way the
install is in `main`'s history before step 9.)

You should see: `git log --oneline -1` on `main` shows
`chore: install himmel #1`, and `git status` is clean.

`.claude/settings.json` carries the path of your himmel download (the status
line and `HIMMEL_REPO` point at `~/himmel`), so the commit above bakes this
machine's path into the project. That is fine for a throwaway; in a repo you
share, a teammate whose download sits elsewhere needs those two values changed
to their own path.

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
node ~/himmel/scripts/himmelctl/bin.js uninstall --dry-run   # lists what stays and what goes
node ~/himmel/scripts/himmelctl/bin.js uninstall --yes       # --yes is required without a terminal
```

You should see: it removes the files the install recorded (git shows them
as deleted), keeps your own files and any copy it does not recognize, and
prints `verified: no himmel wiring left in …`. Your Telegram pairing and
bridge state stay unless you add `--purge-state`. The worktree from step 9 keeps its
own copy of the install. To remove it, run `git worktree remove --force
.claude/worktrees/feat+try-himmel`. `--force` also drops any uncommitted work in it.

On a Mac, the undo also prints `himmelctl: WARN: 1 himmel-owned item(s) still present after
uninstall: wiring-pretooluse (present, user)`. If your `~/.claude/settings.json` holds no himmel
hook, ignore it. The project files are removed all the same.

That is the whole install for the common case. **The full guide is
[setup/install.md](setup/install.md)**: prerequisites, what each scope and
install profile lands, the Windows caveat, and the adaptation checklist for a
repo that is not himmel. Already have himmel wired some older way? See
[setup/migrating.md](setup/migrating.md).

> **Developing himmel itself** (running the repo standalone, hacking on its
> code) is a different path: see
> [setup/new-machine.md](setup/new-machine.md#4-himmel-repo).

## Minimal config

**`USER_SLUG`** is your kebab-case handle (e.g. `jane-doe`). Skip it and himmel
derives one from your forge login (GitHub or Bitbucket), or else your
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

```bash
bash scripts/worktree.sh feat/my-thing
                             # isolated branch + worktree. Branch must be type/slug —
                             #   type in feat|fix|chore|docs|refactor|test. Never edit main.
                             #   Then cd into the printed path and relaunch `claude` there.
                             #   (A full himmel checkout also has the `/worktree` slash
                             #   command; a starter install copies only `scripts/worktree.sh`.)
#   … make a small change with Claude …
git add -A && git commit -m "feat: my change #2" && git push -u origin feat/my-thing
                             # conventional-commit gate fires at commit (the #2 is the ticket
                             #   reference it wants, see step 8); the pre-push
                             #   gates run and record that a review is owed
/himmel-ops:pr-check         # multi-agent review of the branch against origin/<base>
#   gh pr create / gh pr merge --squash
bash scripts/clean.sh        # prune merged-PR worktrees
                             #   (`/pr-check` and `/clean` are the himmel-checkout spellings)
/handover                    # on an item you already track, shown running in a himmel checkout:
                             #   save notes on what you did + where you left off, so the next
                             #   session (or a teammate) resumes with full context; see below
```

> **Handover in your own project.** The install copies the resume and
> storage-setup scripts, so `/handover-setup` and `/handover-resume` run here.
> `/handover-setup` asks where notes live: a folder in your vault or a separate
> git repo (either through `HANDOVER_DIR`), or an inline `handovers/` folder in
> the repo. `/handover` has no default: it writes into an existing tracked item,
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
> directive also can't relax any safety rail. Every gate in
> [configuration.md](configuration.md) still applies: the review-owed marker
> still gates `gh pr create`, the attestation commit-lines
> (`Platforms tested:` / `Security reviewed:`) are still required, and
> reactive history rewrites / settings self-edits stay vetoed.

**Enable it in the launching shell** (it's read at session start):

```bash
HIMMEL_INITIATIVE=all claude        # the four interactive steps
HIMMEL_INITIATIVE=prcheck,pr claude # just CR + open the PR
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

himmel makes the workflow *structurally* safe, but nothing is hidden, and every
guard is yours to lift:

- **Everything is plain files.** Rules live in [`CLAUDE.md`](../CLAUDE.md), hooks
  and permissions in `.claude/settings.json`, gates in `.pre-commit-config.yaml`.
  Read them; change them.
- **What himmel adds to your repo:** PreToolUse hooks (block edits on `main`,
  block secret reads, gate PR creation on a passing review) and
  pre-commit/pre-push gates. (The auto-mode classifier you may hit in
  unattended sessions is Claude Code's own, not himmel's; himmel routes
  sanctioned commands around it.) The full inventory and what each one does:
  [`docs/internals/enforcement.md`](internals/enforcement.md).
- **Nearly every guard has an off switch.** Each session hook is bypassed by an
  env var set in the launching shell, e.g. `EDIT_ON_MAIN_OK=1 claude` to edit
  `main`, or `READ_SECRETS_OK=1 claude` if the (deliberately strict)
  secret-read guard blocks a file you need to inspect. A small set of gates is
  deliberately hard (secret-leak scans, the human-only public merge). The
  per-gate map, including that list, is in
  [configuration.md](configuration.md); the
  [`stuck-playbook`](internals/stuck-playbook.md) has the recovery flow for
  each guard.
- **No surprise network or spend, with four named exceptions.** Optional
  integrations are opt-in. Himmel gates headless Claude calls, and the local
  Jira CLI talks only to your own Atlassian site. Each exception has an
  [off switch](configuration.md).
  - At session start, the update check periodically fetches from your clone's
    remote. Installs without Git ask GitHub for the latest release.
    Set `UPDATE_CHECK_DISABLE=1` in the launching shell to turn this off.
  - If Codex is installed, session start also checks its hook approvals.
    A signed-in Codex contacts chatgpt.com when the check starts it. Himmel
    saves the answer for up to 24 hours per checkout and Codex home.
    If the check fails, each session repeats “not checked” and the reason
    until the next check.
    Changes to hook files, plugin settings, approvals or project trust prompt
    a new check. The same `UPDATE_CHECK_DISABLE=1` turns this off.
  - The usage-cap watchdog schedules a local relaunch when a cap approaches.
    Set `AUTO_ARM_DISABLE=1` to turn it off.
  - `/pr-check` runs external reviewers only where you configured their lane.
    Set `CR_PROFILE=none` for a Claude-only review with no external spend.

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
