# himmel

> **Guardrails and independent code review for coding agents.**

**Coding agents you do not have to babysit.** Coding agents like
[Claude Code](https://claude.com/claude-code) write code quickly, but rules you
write in a prompt fade out halfway through a long session. **himmel** enforces
those rules in software instead: it blocks dangerous commands and secret leaks
on your machine, keeps every task on its own branch, runs a fresh second-model
review, and stops unfinished pull requests from merging. You can run agents in
parallel or walk away while they work, and step in only when a real decision
needs your call.

himmel is the control plane for your AI workflows, not another harness: it
governs, inventories, controls and observes the agents you already run, for
cost, safety and quality, and every part of it turns on or off on its own.

[Quickstart](#quickstart) ·
[Safety layers](#how-himmel-keeps-code-safe) ·
[How a change ships](#how-a-change-clears-himmel) ·
[Modular tracks](#what-you-get) ·
[Measured results](#measured-not-promised) ·
[Support](#support-matrix) ·
[Adoption trail](https://yotamleo-org.github.io/Himmel/adoption-trail.html)

---

## How himmel keeps code safe

**Trust comes from the environment, not from hoping the agent remembers a prompt.**
Running ten agents without guardrails only multiplies broken PRs and silent
regressions. himmel enforces safety in four layers so the safe path is the
default path:

<p align="center">
  <img src="docs/assets/safety-layers.svg" alt="Four layers of protection in himmel: Layer 1 blocks .env and key reads and direct edits on main before a tool runs, and with the optional himmel-guard plugin destructive commands like rm -rf or git reset --hard; Layer 2 runs local git hooks and gates merges on your existing CI; Layer 3 runs independent GPT or Claude review with ruled findings and chief GO in fleets; Layer 4 reserves specs, product calls, branch conflicts, and releases for humans." width="960">
</p>

<!-- The overview charts are rendered by scripts/docs/render-readme-charts.py: edit the script, not the images. -->

### What this stops that branch protection cannot

GitHub and Bitbucket branch protection only kick in after code leaves your
machine. himmel also protects your local checkout and the merge step itself:

- **Stops risky commands before they run.** Local hooks catch attempts to read
  secrets (`.env`, SSH or API keys), run destructive shell commands (`rm -rf`,
  `git reset --hard`, `git clean -f`; these with the optional `himmel-guard` plugin), or edit `main` directly right at the tool
  call — before credentials enter model context or files are lost.
- **Stops agents from merging broken or unreviewed PRs.** On GitHub (and
  Bitbucket Cloud), himmel refuses a Claude Code merge while your CI is red or
  pending, while any review comment is still unanswered against the code, or
  when the review did not cover the latest commit (in an adopted repo, the
  reviewer merge gate activates after your first recorded review). In
  multi-agent runs, a lead agent (the *chief*) must also sign a `GO` for that
  exact PR and commit.
- **Keeps parallel agents out of each other's way.** Hand a queue of tickets to
  one *chief* session. It dispatches isolated *workers* into separate folders
  (git worktrees) so each worktree keeps one writer at a time, checks test and
  review evidence on every PR, sends guardrail or CI edits to an independent
  judge, and interrupts you only when a human decision is needed. When a later
  PR merges the latest `main` in, its description records which conflicts it
  resolved ([parallel waves](docs/handover/running-a-chief.md#parallel-waves)).

himmel is most useful when you run parallel sessions, leave work running
unattended, or need decisions to carry over between sessions.

---

## How a change clears himmel

Here is the full path a single task takes — from an isolated branch, through
automated checks and an independent review, to a clean merge. Whenever a test
fails or a reviewer flags a blocking issue, the change loops back to the agent
to fix before it can ship:

<p align="center">
  <img src="docs/assets/flows.svg" alt="Animated himmel delivery graph: a chief dispatches a scoped ticket to an isolated worker worktree guarded by runtime hooks; local git gates, your existing GitHub CI, and independent /pr-check review verify the change; blocking findings or red CI loop back to the worktree; on GitHub or Bitbucket the merge gate requires every reported CI check or status to pass (a head with none is allowed), ruled findings, and exact HEAD match, and in fleet runs the chief signs GO before merge and cleanup." width="960">
</p>

<!-- The diagram is rendered by scripts/docs/render-flows.py: edit the script, not the image. -->

### Your daily loop

You work in Claude Code as usual. The agent handles git branches, worktrees, and
PR steps while himmel's checks run automatically along the way:

1. **Give Claude a task or ticket.** Claude works in its own branch and folder (a
   git worktree). If it tries to edit your project's original folder, or the branch `main` in
   any folder, himmel stops it and sends it to its own.
2. **Claude builds, tests, and commits.** Local git hooks automatically verify
   commit format, ticket reference, and branch safety on every commit and push.
3. **Run an independent review pass** inside Claude Code:

   ```text
   /himmel-ops:pr-check    # `/pr-check` inside a himmel checkout
   ```

   Every finding is checked against the real code, and blocking issues go back
   for fixes before merge.
4. **Ship once everything is green.** Claude opens the PR, merges it after your
   CI passes and findings are ruled, and cleans up the temporary folder.

To work through a short list of tickets while you are away, run this in Claude
Code:

```text
/afk-shift --limit 5    # dispatch tickets to parallel workers, each ending in a reviewed PR
/stop                   # halt an unattended shift gracefully
```

Want the full technical trace? [`docs/daily-loop.md`](docs/daily-loop.md) walks
every hook at the moment it fires, and
[`how-a-change-ships.html`](https://yotamleo-org.github.io/Himmel/guide/how-a-change-ships.html)
lets you inspect each check and its source code.

---

<a id="what-you-get"></a>
## Start with Core, add only the tracks you want

You do not need an Obsidian vault, a Telegram bot, or a multi-agent setup to use
himmel. Start with **Guarded Core** in two minutes, then turn on optional tracks
only when they fit your workflow. Every track turns off cleanly:

<p align="center">
  <img src="docs/assets/modular-tracks.svg" alt="Modular adoption tracks in himmel: start with Guarded Core (--scope project) for isolated branches, the secret-file guard, local git checks, local web UI, and clean uninstall; optionally add the destructive-command guard (--with-guard-plugin), Independent Review (--with-codex or Claude alone), Shifts and Spend Guard, Parallel Fleet, or Second Brain and Mobile (luna install profile)." width="960">
</p>

- **Start here — Guarded Core (`--scope project`):** Worktree isolation, the
  secret-file guard, local git commit and push checks, the local UI
  (`himmelctl ui`), and clean, reversible uninstall. Complete on its own. The
  destructive-command guard ships in the `himmel-guard` plugin: recommended but
  off by default; tick it in the installer, or pass `--with-guard-plugin` to
  `scripts/adopt.sh --scope project`.
- **Independent review:** Opt in to OpenAI GPT via Codex (`--with-codex`) for
  cross-model coverage plus a tracked critic scorecard (`/cr-scores`,
  `/cr-tune`). Without Codex, `/himmel-ops:pr-check` reviews with Claude alone,
  and the install writes `scripts/cr/critics.local.json` so the GitHub merge
  gate asks for that Claude review instead of a Codex one; see
  [reviewer modes](docs/configuration.md#reviewer-modes).
- **Autonomous shifts & spend protection (opt-in):** Usage-window preflight
  (`usage-preflight.sh`) before heavy runs, plain-markdown handovers across
  session boundaries, and `/afk-shift` queues that end in one morning report.
- **Parallel fleet (opt-in):** One chief coordinating parallel workers across
  tickets, signed `GO` approvals pinned to the exact reviewed commit, and the
  live AG-UI Fleet view (`himmelctl ui`).
- **Second brain & mobile (optional):** Cross-project Obsidian vault (the
  `luna` [install profile](docs/setup/profiles/README.md)) with end-session
  capture, local `qmd` keyword and vector search, and Telegram alerts.

The interactive
[adoption trail](https://yotamleo-org.github.io/Himmel/adoption-trail.html)
lists what each capability installs, what it costs, and how to turn it off.

---

## Measured, not promised

We measure himmel on the real PRs that build himmel itself, and we publish what
review misses alongside what it catches. Token and byte metrics are reported as
actual counts, never guessed dollar savings:

<p align="center">
  <img src="docs/assets/measured-metrics.svg" alt="Four measured results from himmel: 6,260 PRs reviewed (4,620 surfaced 34,641 findings, 33,513 decided by the author and 1,128 open as of 2026-12-06); 75.2% useful second-model findings on codex:gpt-6.2-sol (4,116 of 5,477 decided findings across 649 PRs, 95% CI 73.0 to 77.3%); 97.6% context served from cache across 166 sessions (0.85B tokens); and 46.8% tricky bugs caught before merge (22 of 47 hard-to-spot bugs matched on an exact-match check, 95% CI 33.3 to 60.8%, as of 2026-11-22)." width="960">
</p>

| What we measured | Result | Plain-English breakdown & sample |
|---|---|---|
| **PRs reviewed** | **6,260** | Tested on the PRs that build himmel itself. 4,620 of those PRs surfaced 34,641 review findings: 33,513 were decided by the author (fixed, deferred, or rejected with code proof) and 1,128 remain open (as of 2026-12-06, [`review-panel.md`](docs/evals/review-panel.md)). |
| **Required reviewer agreement** (useful second-model findings) | **75.2%** | Authors agreed with about 3 out of 4 findings from the required second-model reviewer (`codex:gpt-6.2-sol`): 4,116 of 5,477 decided findings across 649 PRs — real signal, not noise (95% CI 73.0–77.3%, as of 2026-12-06, [`evals`](docs/evals/README.md)). |
| **Context served from cache** | **97.6%** | Across 166 sessions (0.85B tokens), 97.6% of repeated input context came from prompt cache instead of being re-sent uncached, keeping long runs faster and cheaper; `cache-health-cadence.sh` checks hourly for drift ([`evals`](docs/evals/README.md)). |
| **Tricky bugs caught before merge** | **46.8%** | We re-ran `claude` + `codex` on 47 hard-to-spot bugs (past bugs that slipped past normal review plus planted lookalikes) and checked whether review caught them on a strict exact-match test: 22 of 47 (95% CI 33.3–60.8%, as of 2026-11-22; CodeRabbit excluded). Automated review catches real subtle bugs, while tests and human sign-off still matter ([`evals`](docs/evals/README.md)). |

Full methodology and failure taxonomy live in
[`docs/evals/README.md`](docs/evals/README.md) and
[`docs/token-economy.md`](docs/token-economy.md).

---

<a id="quickstart"></a>
## Quickstart (2 minutes, reversible)

Try the guards, branch worktree flow, and local UI in a throwaway folder before
adding himmel to a real repo. Uninstall removes what it installed.

**Requirements:** `node` (with `npm` or `bun`), `git`, `jq`, `python3`, and
signed-in [Claude Code](https://claude.com/claude-code)
(`curl -fsSL https://claude.ai/install.sh | bash`), plus `bun` for the local UI
(the installer stops if `claude` is missing, unless Codex is there, and never checks sign-in). On a Mac,
do [step 1 of Getting started](docs/getting-started.md#1-install-the-tools) first, which adds
Homebrew's tools and puts `claude` on your `PATH`. If you have never used git on this
computer, set your name and email as
[step 3](docs/getting-started.md#3-make-a-spare-project-and-name-the-folder-you-are-in) shows.
gitleaks is needed before your first commit: the commit hook refuses without it.
You also need [T3 Code](https://t3.codes): a chief and its workers run as T3 Code threads. The
installer does not check for it, and the guards and commit checks work without it.

```bash
# 1. Create a fresh folder, clone himmel once, preview and install
mkdir ~/try-himmel && cd ~/try-himmel
git init -b main && git commit --allow-empty -m "chore: initial commit #1"
git clone https://github.com/yotamleo-org/Himmel ~/himmel
node ~/himmel/scripts/himmelctl/bin.js install --scope project --dry-run
node ~/himmel/scripts/himmelctl/bin.js install --scope project

# 2. Commit the wiring on a branch (worktrees cut from committed history)
git switch -c chore/install-himmel && git add -A && git commit -m "chore: install himmel #1"
git switch main && git merge --ff-only chore/install-himmel

# 3. Start a change in its own worktree and run Claude Code there
bash scripts/worktree.sh feat/try-himmel
(cd .claude/worktrees/feat+try-himmel && claude)

# 4. Open the local UI (from a terminal outside Claude Code)
node ~/himmel/scripts/himmelctl/bin.js ui

# 5. Uninstall (the trial worktree stays: git worktree remove --force .claude/worktrees/feat+try-himmel)
node ~/himmel/scripts/himmelctl/bin.js uninstall --dry-run
node ~/himmel/scripts/himmelctl/bin.js uninstall --yes
```

To install one named version, clone it by its tag:
`git clone --branch <tag> https://github.com/yotamleo-org/Himmel ~/himmel`, for example
`--branch v1.1.3-pre.3`. The [releases page](https://github.com/yotamleo-org/Himmel/releases)
lists the tags. The clone stays on that version until you run `himmel update`, which
moves a new install to the newest release, pre-releases included
([release channels](docs/setup/updating.md#release-channels)).

No issue tracker? Set `TICKET_ID_REQUIRED=0` in `~/.himmel/himmel.conf`. A
project install copies the `/handover-resume` command and the script that sets
where cross-session notes live: run
`bash scripts/handover/set-handover-dir.sh <an existing folder>` in your project. Until you
do, there is no handover root. For
real-repo adoption, Linux checksummed release tarballs, `.env`
variables (Jira CLI, `HANDOVER_DIR`, `USER_SLUG`), upgrading, and rollback, see
[`docs/getting-started.md`](docs/getting-started.md),
[`docs/setup/install.md`](docs/setup/install.md), and
[`docs/setup/updating.md`](docs/setup/updating.md).

---

## What runs where

himmel uses a two-part layout (plus an optional vault): your cloned `~/himmel`
folder holds the shared orchestration and tooling on your machine, each
repository you adopt gets local guards and copies of himmel's helper scripts in
its `scripts/` folder, and an optional `luna` vault stores cross-session notes
if you turn it on.

`--scope project` keeps the adopted repository's own settings in that
repository, but not every write: even a project install puts the plugin cache
and marketplace list, the status-line config, a trust entry, the `himmelctl`
launchers, the installer's cache and the install record in your home folder.
[What changes on your machine](docs/setup/footprint.md) lists every path and
what `uninstall` does with it.

<p align="center">
  <img src="docs/assets/what-runs-where.svg" alt="What runs where in himmel: Your Adopted Repo (--scope project) holds lightweight local hooks, isolated worktrees, commit and push checks, and the PR merge gate; the Shared ~/himmel Clone holds the shared engine on your machine including the local web UI, /pr-check review engine, chief and worker fleet, /afk-shift, and install/upgrade/uninstall; the Optional Second Brain (luna install profile) adds an Obsidian vault for cross-session handovers, local qmd search, and Telegram mobile alerts." width="960">
</p>

| Capability | Adopted repo (`--scope project`) | Shared `~/himmel` clone | Optional vault (`luna` install profile) |
|---|---|---|---|
| Worktree & secret-file guards | Yes | Yes (+ attestation & secret gates) | — |
| Destructive-command guard (`himmel-guard` plugin) | Opt-in (`--with-guard-plugin`) | Yes | — |
| Independent `pr-check` & GitHub merge gate* | Yes (reviewer gate activates after 1st recorded review) | Yes (+ review-owed PR-creation gate) | — |
| Chief, worker fleet & `/afk-shift` | Target repo | Orchestrates from here | — |
| Handovers & usage-cap stop | Setup & resume | Full write & ship | Stored & indexed in vault |
| Second brain (`qmd` search, auto-capture) | Optional | Doc search | Cross-project Obsidian vault |

*\*The CI and reviewer merge gate runs on GitHub and on Bitbucket Cloud for merges invoked from Claude Code sessions (on Bitbucket it reads the PR's build statuses, its review threads and the hard reviewer's rows for the head, and blocks when it cannot read them); manual merges via `gh` or a web UI are not intercepted.*

### Support matrix

himmel runs on Linux and macOS. Windows (Git Bash or WSL) is not supported.

| Dimension | Status |
|---|---|
| **Linux** | Supported — required check on every PR ([CI runs on `main`](https://github.com/yotamleo-org/Himmel/actions/workflows/ci.yml?query=branch%3Amain)); release tarball & project install/uninstall tested end to end. |
| **macOS** | **Beta** — himmel installs and runs on Macs with Apple Silicon ([steps](docs/getting-started.md#1-install-the-tools)). Intel Macs are not supported. The scripts run on the bash that ships with macOS. |
| **Coding agents** | Built for Claude Code; inside a himmel checkout the guardrails also run under Codex CLI ([`docs/internals/harness-compat.md`](docs/internals/harness-compat.md)). |
| **Git hosts** | GitHub and Bitbucket Cloud (worktree, PR & merge loop, with the CI and reviewer merge gate; Bitbucket reads the build statuses Pipelines posts, not the runs themselves), detected automatically from `origin`. |
| **Install channels** | `git clone` + `himmelctl install` (Linux/macOS), checksummed Linux [release tarballs](https://github.com/yotamleo-org/Himmel/releases), Claude Code plugin marketplace (`marketplace/plugins/`), and Arch PKGBUILD recipe in [`packaging/aur/`](packaging/aur/) (not yet on AUR). |

---

## Go deeper

- [Getting started](docs/getting-started.md): ten steps on a spare project, from the tools to the uninstall, with what you should see at each step.
- [Why himmel](docs/why-himmel.md): the failure modes himmel guards against, where its protection stops, and what it costs you.
- [Installing on your project](docs/setup/install.md): protect your own repo, and verify that the guards fire.
- [The daily loop](docs/daily-loop.md): one change from task to merge, with every hook and gate at the moment it fires.
- [The local UI](docs/ui.md): what each local surface shows and which one can change your machine.
- [Configuration](docs/configuration.md): every setting and check, where you change it, and how to turn it off.
- [Usage and cost](docs/token-economy.md): how to read your usage gauges and what a run checks before it spends.
- [How well it works](docs/evals/README.md): how many bugs the review catches, how often it is right, and how we measured that.
- [Running a fleet](docs/jarvis-subsystems.md): a chief session that hands tickets to workers, has the results judged, and merges them.
- [Unattended shifts](docs/handover/afk-mode.md): `/afk-shift` works a short ticket list while you are away and leaves one report.
- [The second brain](docs/luna/README.md): a markdown vault Claude writes to and searches, so decisions outlive the session.
- [Control from your phone](docs/telegram-bridge.md): a Telegram bridge that starts a bounded Claude run per message and relays the reply.
- [The design](docs/system-design.md) and [the wiring](docs/architecture.md): how the parts fit, why, and the diagrams behind it.

---

## Contributing

Full workflow in [`docs/contributing.md`](docs/contributing.md); standing agent rules in [`CLAUDE.md`](CLAUDE.md).

1. All work lands through a PR; `main` is protected.
2. One worktree per `<type>/<slug>` branch (`feat`, `fix`, `chore`, `docs`, `refactor`, `test`) created with `scripts/worktree.sh`; never edit on `main`.
3. Conventional Commits with a ticket reference (`type(scope): [PROJ-123] message`); pre-commit and pre-push hooks must pass.
4. New shell scripts stay bash 3.2-safe (for macOS default bash) and ship with a matching smoke test under `scripts/`.

## License

himmel is licensed under the MIT License; see [`LICENSE`](LICENSE).

The vendored fork `marketplace/plugins/telegram-himmel` keeps its upstream
**Apache-2.0** license; see its `LICENSE` file. `scripts/cr/floor-reviewer.md`
is a modified copy of the Apache-2.0 `code-reviewer` agent from
`anthropics/claude-plugins-official` (see [`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md)).
