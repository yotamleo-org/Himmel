# Installing himmel on your project

Audience: newcomer.

**The task:** protect one git project with himmel, so that a Claude Code
session's edit tools refuse to change files in your project's own checkout, on
any branch, and the work moves to a worktree instead. A shell command that
writes a file is a separate door; [Verify](#verify) says what stays open.
Five steps get you there: preview, install, persist, verify, undo. Read the
choices, the adapting notes and the recovery path once the first install
works.

himmel is a control plane for coding agents, running on
[Claude Code](https://claude.com/claude-code) today: hooks,
git gates and guardrails that enforce a PR-gated workflow at the tool-call layer
instead of asking the model to remember prose, plus handover files that carry
context across sessions.

Developing himmel *itself* is a different path:
[new-machine.md](new-machine.md#4-himmel-repo).

## Paste one prompt

You need [T3 Code](https://t3.codes), [git](https://git-scm.com/downloads) and at least one agent in it: Claude Code, Codex, Gemini or Grok.
Himmel installs none of them. Open a chat with your agent in your home folder, paste
this, and answer its questions. It does the steps of this page for each project you name. To type the commands yourself, start at
[Before you start](#before-you-start).

```text
Install Himmel (https://github.com/yotamleo-org/Himmel) on this computer, in the projects I choose.

Rules for the whole job:
- Ask me one question at a time and wait for my answer.
- Install only for the projects I name, never with --scope user. Do not edit my agent's settings in my home folder yourself.
- The installer also puts a few things in my home folder: its own state and a command in ~/.local/bin, and Bun with the local search only if I ask for the search. With Claude Code there, it adds its plugin to it. It may then also write Claude Code's own setting for session history (180 days) in ~/.claude/settings.json. That is expected: tell me, and do not stop for it.
- Change nothing inside a notes vault yourself: Himmel adds one folder of its own there, and only after I picked that vault. Never print a password, key or token, and never open a .env file.
- When a command needs my password, give me the line to run in my own terminal and wait.
- When a command fails or shows something you did not expect, stop, show me the exact output and wait.
- Himmel needs T3 Code, git and at least one agent on this computer, and installs none of them. You are the agent. On a Mac where `command -v git` says /usr/bin/git, run `xcode-select -p` before the first git command: if it fails, run no git and tell me to run `xcode-select --install` in my own terminal, which installs git and python3. If git cannot be started from the command line, or T3 Code is not there (no ~/.t3 folder, no t3 command and, on a Mac, no T3 Code app in the Applications folder), tell me what to install and where (https://git-scm.com/downloads, https://t3.codes), and stop.

1. Look for an earlier Himmel. Only look: ~/himmel, ~/.himmel, ~/.claude/himmel, and lines that name himmel in ~/.claude/settings.json, ~/.claude/CLAUDE.md and ~/.codex/config.toml.
Found nothing: go on. Found something: show me what, and ask whether to keep it or to take it out. Keep it: stop here and help me with docs/setup/updating.md of that folder instead.
Take it out: an old uninstaller can stop halfway, so rename ~/himmel to ~/himmel-old if that folder is there, do step 4 now, and run the new uninstaller in each project that has Himmel, the preview first:
    node ~/himmel/scripts/himmelctl/bin.js uninstall --dry-run
    node ~/himmel/scripts/himmelctl/bin.js uninstall --yes
Show me what it leaves. Move it to ~/himmel-leftovers only after I agree, and delete nothing yourself.

2. Ask me about my projects. Each is a git repository with at least one commit.
a) Which projects get Himmel?
b) For each one: should a short note of every session of a minute or more, with any agent in T3 Code, go into a notes vault I already have? Show me the vaults Obsidian knows, with name and folder: they stand in ~/Library/Application Support/obsidian/obsidian.json on a Mac and in ~/.config/obsidian/obsidian.json on Linux. I can also name another folder, or none. Two projects can have two vaults. Before I answer, tell me: Himmel adds one folder named Himmel to the vault, the session notes go in there, and my own notes stay as they are. If the vault already has a folder of that name that is mine, ask me for another name. Then ask which folders of the vault my agents may look into; none is fine.
c) Only if I picked a vault in b), once: do I want a local search that can find things in my notes? It downloads about 3 GB and keeps a small server running on this computer. It only reads the folders I picked and the session notes. If I say yes, add --with-search to the install command in step 5, and to the command there that connects the vault. If I pick no vault, leave the search out and tell me that --with-search adds it later.
d) Once, for all projects: do I want the cross-family code review? Tell me this first, in these words: "Before a merge, a model from a different family than the author reviews the diff, for example Codex reviews what Claude wrote. Models of one family tend to miss the same bugs. It runs once per change; after that only the fixes are reviewed again. If you have only one family, or the other one has used up its allowance, a model of the same family reviews instead." If I have no preference, leave it on.
Show me the answers as a table and let me confirm them.

3. Get the tools that are missing: node, jq, python3, gitleaks, shfmt. On a Mac, with Homebrew (if it is missing, show me how to install it from https://brew.sh first):
    brew install node jq python bash uv gitleaks shfmt
On Debian or Ubuntu:
    sudo apt-get update
    sudo apt-get install -y nodejs npm jq python3 curl gitleaks shfmt
If git has no user.name or user.email yet, ask me for both and set them.

4. Download Himmel, once, outside my projects:
    git clone https://github.com/yotamleo-org/Himmel ~/himmel

5. Then one project after the other. It must be on its main branch and have no uncommitted changes; if not, ask me.
    cd <your-project>
Preview, and tell me in two sentences what it will change:
    node ~/himmel/scripts/himmelctl/bin.js install --scope project --dry-run
After my yes, install. It takes about half a minute; --with-search takes much longer: run that in the background.
    node ~/himmel/scripts/himmelctl/bin.js install --scope project
Only if I said no to the code review in d):
    bash ~/himmel/scripts/handover/code-review.sh set review off
Only if this project has a vault:
    node ~/himmel/scripts/himmelctl/bin.js vault connect "<your-vault>"
Add --read "<folder>" to that line for each folder my agents may look into. It also adds a job to my crontab that writes the notes of T3 Code sessions every five minutes, once for all projects. Commit it. Use the real name of the main branch, and look at the file list first: nothing private in it.
    git switch -c chore/install-himmel
    git add -A
    git commit -m "chore: install himmel"
No remote: finish with the next two lines. With a remote: push the branch and open a pull request instead; I merge it myself in the browser.
    git switch main
    git merge --ff-only chore/install-himmel

6. Check each project and show me every line that is red:
    node ~/himmel/scripts/himmelctl/bin.js status
Then tell me how to see it work. With Claude Code: I start it in a project and ask it to change a tracked file with its Edit tool. It must refuse and name a worktree. With Codex: I open it there, type /hooks and approve the checks. With every agent git checks my commits: I ask it to commit something on main or master, and git must refuse. If the project's main branch has another name, tell me that this protection does not cover it. In a project with its own .pre-commit-config.yaml git runs only that list, unless the installer said "falling back to native gates": tell me that, and that this page names the Himmel hooks to add.
End with a short table: project, vault or none, committed or waiting for my merge, anything red.
```

Session notes come from every agent in T3 Code, outside of it from Claude Code only, and a project without a vault writes none. Nothing in the prompt sets a vault for the whole
computer.

## Before you start

You need two folders: the **himmel download**, cloned once outside your project,
and **your project**, a git repository you run every install command from.

```bash
# outside your project, once
git clone https://github.com/yotamleo-org/Himmel ~/himmel
# the install acts on this folder
cd <your-project>
```

**Prerequisites**, checked by the installer, which fails fast with install
hints: `git`, `bash` 3.2+, `node` with `npm`, `jq`, `python3`, `gitleaks` and `shfmt`. A new install first looks for [T3 Code](https://t3.codes), [git](https://git-scm.com/downloads) and at least one agent on
your `PATH`: [Claude Code](https://claude.com/claude-code), [Codex](https://developers.openai.com/codex/cli), [Gemini](https://antigravity.google/product/antigravity-cli) or [Grok](https://docs.x.ai/build/overview).
Himmel installs none of them, and none of the programs. When something is missing, it names it all in one sentence, with the line to install it, and stops before it changes anything.
Claude Code must be version 2.1.295 or newer (an older one stops the install before it writes a file:
`Claude Code <version> is too old for himmel-ops`; update Claude Code and run the same command again). `gh` is optional for the install but used by the PR and
worktree-prune steps; `bun` is needed for the local UI (`himmelctl ui`) and the optional
extras (companion vault tooling, qmd search, the Telegram bridge, scheduled resume). No `node` on the
machine yet? Run the line for your computer below; `bash ~/himmel/scripts/himmelctl/bootstrap.sh` names what is missing and installs nothing.

A chief and its workers run as T3 Code threads; the guards and commit checks work in any terminal too.

**On Debian or Ubuntu** (Ubuntu's nodejs package ships without npm):

```bash
sudo apt-get update
sudo apt-get install -y nodejs npm jq python3 curl gitleaks shfmt
```

**On a Mac**, get the tools from [Homebrew](https://brew.sh); its page has the one command that installs it. Add `gh` and `bun` if you want them:

```bash
brew install node jq python bash uv gitleaks shfmt
```

A new Mac leaves three things for you to do:

- The Claude installer and `uv tool install` put commands in `~/.local/bin`. That folder is not
  on your `PATH`. See [Put `~/.local/bin` on your `PATH`](new-machine.md#put-localbin-on-your-path-macos).
- A new Mac has no git identity. Set `git config --global user.name` and `user.email` before
  your first commit.
- Sign in to `claude` and `gh` in the desktop session, not over SSH. Over SSH the login
  Keychain is locked, and `gh auth status` reports a valid login as invalid.

The full run is in [Getting started](../getting-started.md#1-install-the-tools); the contributor
setup, with the doctor check, is [new-machine.md](new-machine.md#macos-clean-install-end-to-end).

> **Windows is not supported**. himmel runs on Linux and macOS.

## Preview

Run from the root of your project. Both commands write nothing:

```bash
node ~/himmel/scripts/himmelctl/bin.js install --scope project --dry-run
bash ~/himmel/scripts/adopt.sh --profile core --scope project --dry-run
```

The first prints a summary of the install; the second prints one `DRY:` line
for each file and setting it would write. A preview leaves nothing to undo.

## Install

For a project without a `.pre-commit-config.yaml`, install **gitleaks** before
your first commit. The native hooks scan staged changes, check commit messages
and protect branches. Run `bash ~/himmel/scripts/adopt.sh --only-hooks` in the
project to install or refresh those hooks alone. If the project already uses
pre-commit, its configuration stays yours. Add the
[Himmel hooks](../../.pre-commit-hooks.yaml) you want to that configuration.
See the [pack guide](../../scripts/precommit-packs/README.md) for options.

```bash
node ~/himmel/scripts/himmelctl/bin.js install --scope project
```

`--scope` is the non-interactive path: it loads a shipped, runnable preset
([`docs/setup/profiles/adopter-project.install-profile.json`](profiles/adopter-project.install-profile.json))
and asks no setup questions. In a terminal it still asks whether to commit the
install on `main`, and without `bun` or a browser it asks for the secrets there.
Drop the flag
to get the wizard instead; it asks a handful of questions and lets you confirm
each default.

Three words name three different choices, and the installer asks for them
separately: the **preset** is the shipped install-profile file that supplies
answers (`--scope` loads one, `--from-profile <file>` loads another); the
**installation scope** is where the harness is wired (your project); the
**plugin profile** is which marketplace plugins are on (a starter install adds
one, `himmel-ops`; add another with `claude plugin install <name>@<marketplace> --scope project`). Detail
and the exact values are in
[What `profile` means](#what-profile-means-three-unrelated-things).

The install itself always runs in a terminal. When it finishes, on a desktop
with `bun` installed, it starts the local UI in the background and prints a link
to its Setup page (see [ui.md](../ui.md)), where you save secrets and
set the commit rules: `Finish setup in the UI: http://127.0.0.1:<port>/#t=<token>&page=setup`.
Open the printed link as is; the `#t=` part is the token. Run the install again
while that UI is running and it prints the same link. Without `bun`, or on a
machine with no browser (an SSH session, or Linux with no display), it asks for
the secrets in the terminal instead.

## Which agents are checked in your project

The checks look at what an agent is about to do. They refuse a call that reads
a secrets file, edits your project's own checkout, or merges a pull request
with open review comments or red tests. At the end, the installer says what
each agent has in this project:

| Agent | What the install sets up | What you still do |
|---|---|---|
| Claude Code | The checks are on | Nothing |
| Codex | The same checks, when Codex or a `.codex` folder is there and Node.js is installed | Open `codex` in the project once, type `/hooks` and approve them. Until then Codex runs without them |
| Antigravity | The same checks, except the one before a merge | Nothing |
| Grok Build | Nothing of its own. In T3 Code threads with full access it runs the checks of Claude Code: an edit on your main branch is refused, but reading a secrets file and merging are not | Nothing to approve; the git hooks still check your commits |
| Copilot | No Himmel checks | Nothing to approve; the git hooks still check your commits |

One thing is set up for Claude Code only: harmless commands run without a
question to you.

For Codex the installer adds its files to the `.codex` folder of your project
and changes no setting of Codex outside it. What it wrote is noted with the
other records of the install in `~/.himmel`. If you already have a `.codex/hooks.json`, your entries
stay. If that file is not valid JSON, or `.codex` is a link, the installer leaves it alone and tells
you. If you install Codex or Node.js later, run the same install again.

## Persist: commit it before you branch

A project-scope install writes `.claude/`, `scripts/` and, for Codex, `.codex/` into the
working tree and leaves them **untracked**. A worktree is cut from committed
history, so one created before the install is committed has none of those
files: no `.claude/settings.json`, no `scripts/hooks/block-edit-on-main.sh`,
no `scripts/worktree.sh`, and nothing protects an edit there. Commit the
install first. When your project has no `.pre-commit-config.yaml`, the
installer places plain git hooks, whether or not the `pre-commit` tool is
installed, and the commit hook refuses a commit on `main` or `master`. A
project that has its own `.pre-commit-config.yaml` gets the `pre-commit`
framework instead, whose hooks run only what that file lists; the plain hooks
are also the fallback when `pre-commit` cannot be installed. Use a branch and
fast-forward either way:

```bash
git switch -c chore/install-himmel
git add -A
git commit -m "chore: install himmel"
git switch main
git merge --ff-only chore/install-himmel
```

Where those plain hooks run, the commit-msg gate checks the form of the message,
such as `feat: add a page`. It asks for a ticket only after you chose a ticket
system: with a Jira key it wants `<KEY>-<number>`, with the local list
`#<number>` (or `LOCAL-<number>`). On a repository with a branch-protected
default branch, push the branch and merge it through a PR instead of the
fast-forward. If the project has an `origin`, the worktree helper cuts new
worktrees from `origin/main`, so the install commit must reach it first, and
the plain pre-push hook the installer places when your project has no `.pre-commit-config.yaml` refuses a direct push to `main` or `master` (`git push --no-verify` skips it): push
`chore/install-himmel` and merge it through a PR before you create a
worktree. A project with no `origin` branches from the local `main`. The commands say `main`; use your default branch's name if it
differs.

The path of your himmel download (the status line and `HIMMEL_REPO`) is written
to `settings.local.json` in the project's `.claude/` folder, which the install lists in `.git/info/exclude` (it does not edit your `.gitignore`). The
committed `.claude/settings.json` holds no path of this machine, so a teammate
needs no edit: they run the install once in their clone.

A project-scope install also copies and wires the unresolved-review merge gate
and its libraries. The install commit adds `scripts/ci/ci-trust-paths.txt`,
seeded only when absent; your existing trust list is never overwritten. Until
that list is on your default branch, the gate refuses every merge from a
session that loads the new settings, including the adoption PR. You merge
that first adoption PR yourself, outside your agent, in the GitHub web UI
or your own terminal; no agent session merges it.

A **trust path** is a file that decides whether other changes are safe: your
merge gate, your hooks, your CI checks and the list itself. A change to one can
switch a safety check off, so the agent that wrote it may not approve it. The
list lives in `scripts/ci/ci-trust-paths.txt` on your default branch (the copy
on a PR branch is never read); add any file that guards your project, such as
deploy scripts or release config. You may add lines but never remove one that
himmel's core list (`scripts/ci/ci-trust-paths-core.txt` in your himmel download)
holds. A new list is seeded with every core line; an existing list is left as it
is, and a re-install never rewrites it. So check that it holds them, and after a
himmel update compare it with the core file, because a PR touching a core path
your list lacks is refused (`list core-missing <pattern>`); copy the missing line
back from the core file. A list deleted from the default branch refuses every
merge, including the one that brings it back: restore your last full list from
git history, so your own lines come back too, add any core line it lacks, and
land that commit outside Claude, in your Git host's web UI or with a raw `gh pr merge`.

Inside a Claude session, a PR touching a listed path needs a trust-reviewed GO.
Only a himmel chief signs one for your repo, and only once your repo has exactly
one row in `scripts/guardrails/himmel-adopted.json`, that row sets
`"merge_allowed": true` (a row with `false` signs nothing), and an independent
judge has recorded its verdict on that head with
`write-verdict.sh --repo <owner/name>`; the chief then runs
`go.sh --repo <owner/name> --trust-reviewed <judge-qid> <pr> <head>`. The file
ships empty and is read through the GitHub API from the default branch of the
himmel repo that the signing chief's himmel download names as its `origin`
remote (your own download only when you are that chief), so a row counts only
once it is merged there; an edit in a local copy does not count. In solo mode, or
until then, such a PR does not merge from a session: you merge it in your Git
host's web UI or with a raw `gh pr merge`, which bypass `merge-on-green.sh`.

These checks run only inside Claude sessions (the hooks) and in himmel's merge
script (`merge-on-green.sh`) wherever it is run.
A merge made another way, in your Git host's web UI or with a raw
`gh pr merge`, bypasses them and is not checked. To enforce the list on the
Git host too, turn on the optional branch rules (CODEOWNERS and a required review
for the listed paths).

## Code review before a merge

Cross-family code review is on after the install: before an agent merges a change, a model of another
family than the author reviews the diff. To switch it off for this project, run this in its folder:

```bash
bash ~/himmel/scripts/handover/code-review.sh set review off
```

The other choices are in [Lead and worker](../guide/lead-and-worker.md#cross-family-code-review).

## A notes vault for this project (optional)

With a vault, each session in the project leaves a short note in it: in T3 Code with every agent, outside of it
with Claude Code. Use the
Obsidian vault you already have, or leave `<your-vault>` out: then Himmel makes `~/Notes` with folders for your
inbox, projects, areas, resources, archive, journal, maps and templates. Run this from the project. `himmelctl vault list` shows
the vaults on this computer.

```bash
node ~/himmel/scripts/himmelctl/bin.js vault connect "<your-vault>"
```

Himmel adds one folder to the vault, `Himmel`, and the session notes go in there. It moves, renames, changes
and deletes nothing else. If you already have a folder of that name, nothing is written until you choose
another one with `--name <folder>`. Each project has its own folder in there, so one
vault holds several projects; with `--also <project>` the agents of one may read the notes of another.
With `--read <folder>` you name the folders in it that your
agents may look into. With `--with-search`, they search these folders and the session notes by meaning; that
needs the local search from `install --with-search`. With
`--weekly-check`, Himmel writes a report of links that lead nowhere and notes nothing links to, once a week when
a session starts.

It also switches on the job that writes the notes of T3 Code sessions, once for all projects
([more](../luna/end-session-wiki.md#sessions-in-t3-code)). With `--no-sessions`, no notes are written.

To undo it, run `himmelctl vault disconnect` in the project. The vault stays as it is, with the notes
written so far. An uninstall leaves it alone too.

The connection stands in `settings.local.json` in the project's `.claude/` folder, which stays out
of your commits. A worktree made with `scripts/worktree.sh` gets it too. Every project can have a vault
of its own; a project without one writes no notes. The other ways to choose a vault are in
[End-session notes](../luna/end-session-wiki.md#choosing-the-target-vault).

## Verify

Open a Claude Code session at the repo root (`claude`); hooks only fire inside
a session. The install must already be committed on the default branch (see
[Persist](#persist-commit-it-before-you-branch)). Then:

1. Ask Claude to edit a tracked file in your project's own checkout (on any
   branch). `block-edit-on-main` should refuse the edit and point Claude at a
   worktree. That refusal *is* the success signal.
2. Ask Claude to create the worktree (it runs
   `bash scripts/worktree.sh feat/try-himmel`), or run that yourself. It prints
   the worktree path (a `feat+try-himmel` folder under your repo's worktrees
   directory) and does not move a running session; quit and run `claude` again inside that path. Check that
   `.claude/settings.json`, `scripts/hooks/block-edit-on-main.sh` and
   `scripts/worktree.sh` exist there. If they do not, the install was not
   committed first. Edits on the worktree branch then proceed normally.
3. Ask Claude to show your `.env` (if you have one). `block-read-secrets`
   should refuse the read before the file reaches the model.
4. From the project, list what is installed and what is missing, by severity:

```bash
node ~/himmel/scripts/himmelctl/bin.js status
```

**What the starter refuses, and what it does not.** The starter install refuses
Claude's *edit tools* (`Edit`, `Write`, `MultiEdit`, `NotebookEdit`) for a file
in your project's own checkout, on any branch; a linked worktree is free, and so
is an untracked file your `.gitignore` covers (a secret file such as `.env` is
not). It does **not** refuse a shell command that writes a file: no starter hook
stops `echo x > a.txt` on `main`, so it reaches Claude Code's normal permission
flow, and once allowed `a.txt` is written and stays in your working tree until
you move it to a worktree branch. The installed git hooks run on `git commit`
and `git push` only. They refuse a commit on `main` or `master` and a direct
push to either, and a commit whose staged changes hold a secret (they need `gitleaks` for that and
refuse every commit without it). They do not cover a default branch with another name, a
`git merge` into `main` (a fast-forward makes no commit, and the `commit-msg`
hook, which does run, lets a clean merge commit through), or the skip-hooks flag
(`--no-verify`). A project with its own `.pre-commit-config.yaml` gets the
`pre-commit` framework instead, whose hooks run only what that file lists (see
[Persist](#persist-commit-it-before-you-branch)).

Then walk one real loop: [getting-started.md](../getting-started.md#your-first-loop).

## Undo

A preview wrote nothing. An install is undone by the uninstaller, which also
previews first.

### Uninstalling

Run from the project, the preview first:

```bash
node ~/himmel/scripts/himmelctl/bin.js uninstall --dry-run
node ~/himmel/scripts/himmelctl/bin.js uninstall --yes
```

`himmelctl uninstall` is the inverse of install. Without a terminal, pass `uninstall --yes`: a run without it
aborts and removes nothing. Your Telegram pairing and the install record stay
unless you add `--purge-state`, which is refused while the bridge is
still running. The commands, what it removes and what it keeps on purpose:
[Undo the install](updating.md#undo). Every file, hook and setting an install
writes, and what uninstall does with each one:
[What changes on your machine](footprint.md).

## After the first success

Everything below is for when the five steps above have worked once: what the
choices mean, what to configure, and how to fit himmel to a repo with its own
conventions.

### What `profile` means: three unrelated things

This is the single biggest comprehension trap in himmel's surface, so it gets
named once, and every later mention in this guide is qualified.

| Sense | Values | Where it lives | What it decides |
|---|---|---|---|
| **Install profile** | `starter`, `luna`, `operator`, `custom` — resolving to the manifest categories `core`, `luna`, `all` | [`scripts/install/manifest.json`](../../scripts/install/manifest.json) membership | *Which items* the installer wants present |
| **Saved install-profile file** | any `*.install-profile.json` | [`docs/setup/profiles/`](profiles/README.md), or the wizard's own cache | *Your recorded answers* — scope, install profile, plugin set, release channel — replayable with `--from-profile <file>` |
| **Plugin profile** | `lean`, `full` | the always-on and on-demand tiers in [`docs/setup/settings-template.json`](settings-template.json), toggled with `himmelctl profile` | *Which marketplace plugins* are enabled in your Claude Code sessions |

They are independent. A `starter` install profile with the `lean` plugin
profile, recorded in a saved install-profile file, is the ordinary adopter
setup, and is exactly what `--scope project` gives you.

A starter install for one project turns on one plugin, `himmel-ops`. Add another to this project with
`claude plugin install <name>@himmel --scope project`. Run from your project,
`himmelctl profile lean` turns the installed on-demand plugins off there and `profile full` turns
them on; right after this guide none is installed ([more or fewer plugins](profiles/README.md#more-or-fewer-plugins)). Which
plugins are always on and which are on-demand is the `enabledPlugins` block of
[`docs/setup/settings-template.json`](settings-template.json). A separate
file, `scripts/lanes/plugin-profiles.json`, picks the plugins each dispatched
worker or lane session launches with; ignore it for a solo install.

### What you are opting into

Every file, hook and setting these choices write, where each one goes and
what uninstall does with it: [What changes on your machine](footprint.md). If this
computer already has himmel installed for every project, see
[An existing machine-wide install](migrating.md#an-existing-machine-wide-install).

This guide uses project scope; pick one value from each of the other three axes. Nothing here is a package
deal, and most guards have an off switch (see
[configuration.md](../configuration.md) for the full map).

| Axis | Choice | What lands | What it requires | What it costs |
|---|---|---|---|---|
| **Scope** | `project` | The harness is wired in **this repo's** `.claude/settings.json` | Nothing extra | Everyone who clones the repo inherits it — commit the file deliberately |
| **Install profile** | `starter` → `core` | 47 items: hooks, git gates, worktree commands, statusline (claude-hud, cache-expiry line on; legacy bash bar stays opt-in/rollback — [tooling-catalog.md](../tooling-catalog.md#claude-statusline-vendored)), marketplace plugins. Opt-in on top: local search (`--with-search`: qmd with small local models, a download of about 3 GB, the himmel search collection and a qmd server left running on port 8181) and the Jira CLI build (`--with-jira`) | `git`, `bash`, `node`, `jq`, `python3`, and `gitleaks` before the first commit; qmd search needs `bun`, which `--with-search` brings if it is missing | When your project has no `.pre-commit-config.yaml`, the plain git hooks the installer places refuse a commit on `main` or `master` and a commit that holds a secret, so commits move to a branch — that is the point, and it is the thing to try on one repo first |
| | `luna` | `core` plus the second-brain surface: vault scaffold, qmd index, the clip cadences | `bun`, plus disk for the qmd index | A vault you now have to maintain; the cadences run on a schedule |
| | `operator` / `custom` | `all` (58 items) / whatever you answer | Everything above | The maintainer's full machine — not an adopter starting point |
| **Release channel** | unset (no recorded channel) | `git pull --ff-only` on your branch | Nothing | You track the tip, including work in progress — this is the *fallback*, not what a fresh install records |
| | `stable` | The highest `vX.Y.Z` tag | Nothing | You update only when a release is cut |
| | `pre` | The highest tag including `-pre.N` | Nothing | Prereleases, so earlier fixes and earlier breakage |
| **Plugin profile** | `lean` (what the install records) | `himmel-ops` in a starter project | Nothing | Fewer skills loaded, less context spent per session |
| | `full` (`himmelctl profile full`) | Every on-demand plugin that is installed | Such a plugin, installed first | More context per session for surfaces you may never invoke |

Item membership is **data, not prose**. Read
[`scripts/install/manifest.json`](../../scripts/install/manifest.json) rather
than trusting the counts above if they ever disagree. Channels are defined once,
in [updating.md](updating.md#release-channels); this table cites
them rather than restating the resolution rules. Two senses of "default" that
are easy to conflate: the unset row is what the resolver falls back to when
*nothing* is recorded, while `install` on a new machine records `pre`, so a
fresh install tracks releases, and only a machine whose channel was never
written tracks the tip.

### Minimal config

- **`USER_SLUG`:** your kebab-case handle. Skip it and himmel derives one from
  your login at the Git host, else from `git config user.name`. Nothing else is required.
- **Everything else is opt-in.** The companion vault, local search, Telegram and
  Jira are all absent until you configure them; the harness runs fully without any of
  them. A starter install through `himmelctl install` sets up qmd search only
  when you pass `--with-search`; a re-run on an earlier install keeps what that
  install chose, and `--without-search` takes the choice back. A direct `adopt.sh` run sets up neither qmd nor the Jira CLI
  unless asked with `--with-qmd` or `--with-jira`. The wizard also adds
  `--with-qmd` for the `luna` and `operator` presets and `--with-jira` for
  `operator` or a Jira tracker. Add Jira later: put
  `JIRA_BASE_URL`, `JIRA_EMAIL` and `JIRA_PROJECT_KEY` in `~/.himmel/himmel.conf`
  and the token in the keyring (`~/himmel/scripts/lib/himmel-secrets put --stdin JIRA_API_TOKEN`
  reads it from standard input), then run this from your project root:
  `bash ~/himmel/scripts/adopt.sh --profile core --scope project --with-jira`.
- **Handover state:** the install copies the `/handover-resume` command and
  `scripts/handover/set-handover-dir.sh`. Run
  `bash scripts/handover/set-handover-dir.sh <an existing folder>` in your project to choose
  where cross-session notes live: the folder you name, in your vault or a
  separate git repo, is recorded as `HANDOVER_DIR`. (`/handover-setup` needs
  the `handover@himmel` plugin, which a starter install does not enable.) A
  fresh clone has no handover root until you set one. Until then
  `handover_root` fails closed with a diagnostic
  (`scripts/lib/handover-path.sh`), it does not crash, and nothing silently
  writes to the wrong place. `/handover` has no default: it writes into an
  existing tracked item, and a fresh project has none. Only a himmel checkout has
  been shown running the commands that create an item or write a note (`new-*`,
  end-session). With an inline folder the note lands in a `handover/<slug>`
  worktree off `main`; with `HANDOVER_DIR`, under that folder. The scripts that
  open, merge and flush a handover branch's PR (`pr-open.sh`, `pr-merge.sh`,
  `flush.sh`) are not copied. A project installed earlier gets the resume and
  storage-setup scripts by re-running `adopt.sh --scope project --profile core`.
  That replaces any copied script you changed and prints where it kept the backup.
  `himmel-update.sh` copies nothing.

### Adapting himmel to a repo that is not himmel

himmel's gates encode himmel's own conventions. Five of them may not fit your
repo unchanged. Each is *what it assumes → how to change it → how to turn it
off*.

**1. Ticket IDs in commit messages.** Once you chose a ticket system,
`check-commit-msg.sh` requires every commit subject to reference a ticket. With
`JIRA_PROJECT_KEY` set, the pattern is `<KEY>-<number>`; with `TRACKER=local` it
is `#<number>`. With nothing chosen it asks for none. To use your own convention, set `TICKET_ID_PATTERN` to an
extended-regex. To switch it off entirely, set `TICKET_ID_REQUIRED=0`. The
conventional-commit shape is still enforced, only the ticket reference is
dropped.

**2. `.single-writer`: the one you will want on day one.** `block-edit-on-main`
refuses edits in the project's own checkout on any branch (a linked worktree and
an untracked, gitignored file are free), which is correct for a review-gated team repo and wrong for a personal
repo you edit in place. A `.single-writer` file at that repo's root allows edits
there. Git must ignore the file: once it is committed, the guard is off in every
clone. Run this at the repo's root. The first line makes this clone and its linked
worktrees ignore the file if nothing does yet; the second creates it only if Git
really ignores it:

```bash
git check-ignore -q .single-writer || printf '\n.single-writer\n' >> "$(git rev-parse --git-path info/exclude)"
git check-ignore -q .single-writer && touch .single-writer
```

If `git ls-files .single-writer` prints the name, Git already tracks the file: run
`git rm --cached .single-writer` first, and commit the removal if the file was
committed.

This is a per-checkout opt-out, not a repo policy. It lifts the edit-tool hook
only and does not change the git hooks: a commit on `main` or `master` is still refused, so
commit on a branch and fast-forward as in
[Persist](#persist-commit-it-before-you-branch).

**3. The worktree workflow, and where the off switch goes.** `bash scripts/worktree.sh feat/<name>`
creates an isolated branch and worktree; `block-edit-on-main`
keeps edits inside one. For a deliberate one-off, the off switch for that hook is
`EDIT_ON_MAIN_OK=1`, and it must be set in the shell that **launches**
Claude Code (`EDIT_ON_MAIN_OK=1 claude`). A per-call prefix inside a session does
nothing, because the hook runs in a process that never sees it. It does not
reach the commit check: `check-worktree-isolation` does not read it, and a commit
on `main` or `master` is still refused. This is the most
common adopter confusion; it is worth reading twice.

**4. Which guards you may disable, and which you should not.** Most guards have a switch of
their own, listed in [configuration.md](../configuration.md#32-session-gates-claude-code-hooks).
To take out one that the installer wrote, remove its entry from both `settings.json` and
`settings.local.json` in the project's `.claude/`: most guards stand in both. If the project
also has Codex checks, remove it from `.codex/hooks.json` too. The next install puts it back. A guard
that comes with a plugin has no entry there: use its switch if it has one, or turn the plugin off. A git check listed in your own
`.pre-commit-config.yaml` goes when you remove its id there.
- **Reasonable to disable:** the ticket-ID requirement.
- **Keep:** `block-read-secrets.sh` (stops `.env`, `*.pem`, `id_rsa` and
  friends from reaching the model as tool results). To block destructive commands
  too, turn on the `himmel-guard` plugin (next bullet): its
  `block-destructive-commands.sh` is off by default. Both fail *closed* around
  irreversible harm, and they cost nothing when nothing dangerous is happening.
- **The `himmel-guard` plugin is optional.** A starter install leaves it out; it
  carries five safety guards for projects outside himmel. To turn it on for one
  project, answer `yes` to the wizard's `himmel-guard` question (project scope
  only, default `no`) or pass `--with-guard-plugin` to `adopt.sh --scope project`;
  either installs it and switches it on in `settings.local.json` in that project's
  `.claude/`. The
  [plugin README](../../marketplace/plugins/himmel-guard/README.md#optional-how-to-turn-it-on)
  lists the guards and how to keep it on across a reconcile. If you relied on
  `himmel-ops` for the busy-loop or web-token guard outside himmel, enable
  `himmel-guard` to keep it.

**5. Optional subsystems: skip these on a first install.** None of them is part of
the portable core, and skipping them changes nothing about the hooks or the
worktree workflow.

| Subsystem | What it is | Skip signal |
|---|---|---|
| Jira (`scripts/jira/`) | Local Jira CLI | From a git checkout it is built only when you ask for it with `--with-jira`, or choose Jira or `operator` in the wizard. A release download brings it built; without the `JIRA_*` values it cannot reach Jira |
| luna / Obsidian (`scripts/luna/`) | Vault management and the clip pipeline | Not in the `core` install profile at all |
| Telegram (`scripts/telegram/`) | Remote dispatch and chat bridge | Absent without a bot token |
| AFK (unattended) mode (`scripts/afk/`) | Unattended multi-ticket dispatch | Depends on handover plus Jira |

## Hook owner

Only an install for every project on a computer can wire a guard twice. See
[Hook owner](migrating.md#hook-owner).

## Antigravity stays vanilla outside himmel

A fresh install and `himmel-update` do not wire himmel's safety hooks into a bare Antigravity (`~/.gemini/config/hooks.json`
or the bare T3 `antigravity` provider home). Only the homes of himmel's own T3 instances (`antigravity_chief`,
`antigravity_worker` and the others himmel registers) carry the hooks. A luna or medical vault has
no Antigravity hooks unless you ran `--enable-global` or work in one of those himmel instances; a medical vault needs one
of the two before Antigravity opens it. A project into which you installed Himmel carries its own checks in
`.agents/hooks.json`, for that project only. `himmel-update` refreshes a global entry that is already in `~/.gemini` or in a
T3 account folder, until you opt out. To opt in for every Antigravity session on the
machine, run `bash ~/himmel/scripts/antigravity/install-antigravity-backstop.sh --enable-global`; to opt out again, run it with
`--disable-global`, which removes only himmel's entry and leaves your own hooks.

## Lifecycle

| You want to… | Run |
|---|---|
| See what drifted | `node ~/himmel/scripts/himmelctl/bin.js status` |
| Fix what drifted | `node ~/himmel/scripts/himmelctl/bin.js ensure` |
| Update the harness | `bash ~/himmel/scripts/himmel-update.sh` (or `/himmel-ops:himmel-update` once `himmel-ops` is installed), then the install again from your project (Claude Code's own `autoUpdate` does **not** deliver himmel) |
| Diagnose a sick install | `/himmel-ops:himmel-doctor`. It names the fault and the remedy; to repair the hook entries, run the install again from your project |
| Preview an offboard | `node ~/himmel/scripts/himmelctl/bin.js uninstall --dry-run` (or `-n`) |
| Offboard | `node ~/himmel/scripts/himmelctl/bin.js uninstall` (add `--yes` when there is no terminal to confirm) |

Detail for all of these: [updating.md](updating.md). Coming from an older
himmel install rather than a fresh one: [migrating.md](migrating.md).

## Appendix — manual install (recovery only)

**Use `himmelctl install`.** This sequence exists for one situation: the
installer cannot run and you need the portable core anyway. If you end up here,
that is a bug worth reporting, not a supported second path, and
`/himmel-ops:himmel-doctor` is the first thing to try instead.

The portable core needs `bash` 3.2+, `git`, `jq`, `python3`. Copy every file
named in the `PORTABLE_FILES` array of `scripts/adopt.sh` from the himmel clone
into your repo, **keeping the relative paths** (the hooks source their libraries
relative to their own location). That array is the installer's own list, so it
carries every library the three hooks below load.

Make the scripts executable, then wire the three hooks into your repo's
`.claude/settings.json`:

```json
{
  "hooks": {
    "PreToolUse": [
      { "matcher": "Bash",
        "hooks": [{ "type": "command", "command": "bash $CLAUDE_PROJECT_DIR/scripts/hooks/auto-approve-safe-bash.sh" }] },
      { "matcher": "Edit|Write|MultiEdit|NotebookEdit",
        "hooks": [{ "type": "command", "command": "bash $CLAUDE_PROJECT_DIR/scripts/hooks/block-edit-on-main.sh" }] },
      { "matcher": "Bash|Read|Grep",
        "hooks": [{ "type": "command", "command": "bash $CLAUDE_PROJECT_DIR/scripts/hooks/block-read-secrets.sh" }] }
    ]
  }
}
```

`CLAUDE_PROJECT_DIR` is set by Claude Code to the directory holding
`.claude/settings.json`, so that directory must be your repo root. Verify with
the four steps under [Verify](#verify) above, then run
the [install](#install) as soon as the installer works again. It adds what the manual copy missed.

## Where to go next

- [getting-started.md](../getting-started.md) — your first PR-gated loop.
- [daily-loop.md](../daily-loop.md) — one full loop with every gate explained
  where it fires.
- [configuration.md](../configuration.md) — every knob, every gate's
  classification, every off switch.
- [migrating.md](migrating.md) — converging an older himmel install.
- [Credits](../credits.md) — the sources, authors, licences and pins behind the plugins, skills and forks.
