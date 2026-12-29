# Configuration & workflow chains

Audience: contributor, and an adopter who has finished getting started.

The canonical map of **what himmel does, in what order, and what you can
control**. Every claim here is traceable to code or config in this repo — the
file that enforces or reads each knob is named inline. Per-subsystem depth
lives in the [deep-dive docs](#6-deep-dive-index); this doc is the one place
that shows the whole control surface at once.

Start from [getting-started.md](getting-started.md); [README.md](../README.md)
has the pitch, this doc has the controls. To change one thing, go straight to
[Change one setting](#change-one-setting).

**Contents**

- [Change one setting](#change-one-setting) — the setting groups: plugins, review, auto-ship, scheduled jobs, commit rules, session switches, install answers

1. [What himmel is](#1-what-himmel-is)
2. [The chains](#2-the-chains) — delivery, gate decision, Telegram, lanes
3. [The gates](#3-the-gates) — every veto, classified HARD / auth-gated / warn-only
4. [The control surface](#4-the-control-surface) — every knob, by surface
5. [Off-switches](#5-off-switches) — how to disable each layer
6. [Deep-dive index](#6-deep-dive-index)

---

## Change one setting

Find the group for what you want to change, then the row. Each row says where
the setting lives (its scope and the file or command that stores it), when it
takes effect, how to confirm it did, how to undo it, and which file in this
repo reads it. Paths are relative to the himmel checkout. A `himmel.conf` row
means `~/.himmel/himmel.conf`, the home of behaviour settings (template:
[`himmel.conf.example`](setup/himmel.conf.example)); a value exported in the
launching shell still wins. A `config.json` row means the `"policy"` section of
`~/.himmel/config.json`, the home of gate policy, which ignores the shell. A
`.env` row means the `.env` at the root of the repo's primary checkout (copy
[`.env.example`](../.env.example)), which holds secrets; "bridged" means the
reader loads that key from `.env` itself, while a value exported in the
launching shell still wins. Older installs keep behaviour and policy keys in
`.env`; they still work there, with a `DEPRECATED` notice.
Which loader reads which `.env` keys is in
[`.env` consumer boundaries](#env-consumer-boundaries); the numbered sections
after this one are the full map.

### Plugins

| Setting | Scope · store | Takes effect | Verify | Reverse | Read by |
|---|---|---|---|---|---|
| Plugin profile, `lean` or `full` | user · `enabledPlugins` in `~/.claude/settings.json`, set with `/profile lean` or `/profile full` | next Claude session | `/profile list` | `/profile lean` | `scripts/machine-setup/plugin-profile.sh` |
| One on-demand plugin | user · `~/.claude/settings.json`, set with `/profile enable <spec>` | next Claude session | `/profile list` shows it enabled | `/profile disable <spec>` | `scripts/machine-setup/plugin-profile.sh` |
| Keep or drop one plugin across every reconcile | user · `enabledPlugins` in `~/.claude/settings.local.json` | next reconcile, then the next session | `bash scripts/machine-setup/reconcile-enabled-plugins.sh --dry-run` disables nothing you listed `true`; the entry is applied only when the install record can be used | delete the entry | `scripts/machine-setup/reconcile-enabled-plugins.sh` |
| Enforce the lean floor on every update | machine · `export HIMMEL_RECONCILE_PLUGINS=1` in your shell startup file (`~/.bashrc` or `~/.zshrc`) | next `/himmel-ops:himmel-update` | the update's plugin-set reconcile step switches the plugins himmel installed back to the floor instead of previewing; plugins you installed are left alone unless `settings.local.json` lists them | remove the export | `scripts/himmel-update.sh` |

### Review by a second model

| Setting | Scope · store | Takes effect | Verify | Reverse | Read by |
|---|---|---|---|---|---|
| Critic tier: `none` (Claude only, no external spend), `free` or `paid` | machine · `CR_PROFILE=<tier>` in `~/.himmel/himmel.conf` | next `/pr-check` | `bash scripts/cr/critic-panel.sh --check` probes the critics of the selected tier | remove the line (tier `free`) | `scripts/cr/critic-panel.sh` |
| Require at least one non-Claude critic | machine · `"CR_REQUIRE_CROSS_MODEL": "1"` under `"policy"` in `~/.himmel/config.json` (the shell cannot set it) | next clear of the review-owed marker | a Claude-only review no longer clears the marker | remove the key | `scripts/cr/clear-review-marker.sh` |
| Your own forks that a session may merge into with `gh pr merge`. The default is none: a merge into any other repository is refused | machine · `"HIMMEL_MERGE_OWN_FORKS": "<owner>/<name>"` under `"policy"` in `~/.himmel/config.json`, several separated by commas (the shell cannot set it) | next `gh pr merge` | a merge into a fork you did not list stops with `not the project repo`; a listed one goes on to [the merge checks that apply to a fork](internals/enforcement.md#block-unresolved-cr-mergesh--coderabbit-merge-remark-gate) | remove the key | `scripts/hooks/block-unresolved-cr-merge.sh` |
| Local ShellCheck scope before publish: `closure` (the default; the changed shell files and every file that sources them) or `touched` (only the changed shell files, fast). CI always runs the closure, so `touched` loses no merge coverage | machine · `"PREPUBLISH_SHELLCHECK_SCOPE": "touched"` under `"policy"` in `~/.himmel/config.json`, or `PREPUBLISH_SHELLCHECK_SCOPE` in the shell (the shell wins); any other value, or a symlinked config file, means `closure` | next `bash scripts/cr/pr-check-prepublish.sh` | `bash scripts/ci/shellcheck-pr-range.sh --touched --dry-run <base-sha>` lists only the changed files; until the merge base's range script has `--touched`, the closure runs | remove the key | `scripts/cr/pr-check-prepublish.sh`, `scripts/ci/shellcheck-pr-range.sh --touched` |
| Start no test of the last check on this computer (default: they may start). With `off`, `check` without `--tests github` or `--tests boat` stops at once with exit code 2, before it fetches or runs anything, and writes no certificate; `PREPUBLISH_OFFBOX` then has no effect on it. `check --tests github`, `check --tests boat` and `check --trial` go on, and start no test here. The setting covers the tests, the evidence script, the documented commands and the model replay of the last check. It does not cover ShellCheck, the text checks and the scans, a test that someone starts by hand, or another program, except that `model-check-report.sh` with a model id stops too | machine · `"PREPUBLISH_TESTS_HERE": "off"` under `"policy"` in `~/.himmel/config.json` (the shell cannot set it). One of the two files is enough: the one in the current home or the one in the account's own home. A linked file counts. A file that cannot be read, or a value other than `on` and `off`, stops the check too | next `bash scripts/cr/pr-check-prepublish.sh`, after `himmelctl config set policy.PREPUBLISH_TESTS_HERE off` | `bash scripts/cr/pr-check-offbox.sh tests-here` prints `off`; `check` says `no test may start on this computer` | `himmelctl config set policy.PREPUBLISH_TESTS_HERE on` | `scripts/cr/pr-check-prepublish.sh`, `scripts/cr/pr-check-offbox.sh` |
| Run reviewed shell suites on a Boat sandbox before publish, so they take no suite slot here (default off). Only suites with an `offbox` row in `scripts/ci/suite-reasons.tsv` go, and only when the commit changes none of the files in that row. A suite without a clean sandbox verdict runs here as before. A sandbox failure fails the check before any suite of that batch runs here; the next check at the same commit runs the failed suite here and treats the rest as new. The key is also the billing consent the sandbox pool asks for (`--billed`); its dated operator records are still needed. The changed files leave the station before they reach GitHub. This setting chooses where tests go, but does not keep them off this computer: the other suites, and those Boat gives no answer for, run here | machine · `"PREPUBLISH_OFFBOX": "boat"` under `"policy"` in `~/.himmel/config.json` (the shell cannot set it); any other value, or a symlinked config file, means off, except the two values of the next row | next `bash scripts/cr/pr-check-prepublish.sh` | `check` prints `[OFFBOX] <suite>` for each sandbox pass, or `OFFBOX none: <reason>`; each attempt adds a line to `offbox-runs.jsonl` in the git common folder | remove the key | `scripts/cr/pr-check-prepublish.sh`, `scripts/cr/pr-check-offbox.sh` |
| Run all tests of the last check on test machines: `google` asks Google first, then Boat; `boat-google` asks Boat first, then Google. The two values are for Himmel's own repository. Shell suites, JavaScript and TypeScript tests, the fast suites and the documented commands go; ShellCheck stays. A suite with a `station` row in `scripts/ci/suite-reasons.tsv` is not started here either: it is left to GitHub when GitHub runs it on a pull request, and goes to the test machine when not. The last check no longer runs the evidence script on your computer: the certificate says `owed`, and the published recording is still required before a merge. No model replay is started here either: the run of a change that a registered model covers goes to Boat when `PREPUBLISH_LEFT_OUT` is on `boat` (next row), else the certificate says that it is owed and the merge check refuses the merge until the run has a result. The whole check of a change with a fenced path runs here, without the evidence script and the model replay. The logs come back and are judged here. No result from either place is red (exit code 1), and nothing runs here instead. When the machines are only busy, the check waits up to 20 minutes at the first place and 40 in all, then ends with `no free machine` and exit code 75, which is not a pass. `boat-google` is refused until `BOAT_RUN_SECS` in `scripts/cr/pr-check-offbox.sh` has a value. A change whose ticket is on the never-to-Boat list goes only to Google; so does one that names no ticket, and every change while the list is missing or damaged. The changed files leave the station before they reach GitHub. These values do not keep every test off this computer either: a change with a fenced path still runs here | machine · the same key; the value counts only when the config file in the account's own home says the same. The Google machines stand in `~/.himmel/state/google-pool.json`, the never-to-Boat list in `~/.himmel/state/never-boat` (ticket numbers, nothing else) | next `bash scripts/cr/pr-check-prepublish.sh`, after `himmelctl config set policy.PREPUBLISH_OFFBOX google` or `himmelctl config set policy.PREPUBLISH_OFFBOX boat-google` | the certificate begins with `v 3` and has one line `ran <place> <suite>` for each suite; the logs lie in `cr-prepublish-logs/<head>/` in the git common folder. `check --trial <google\|boat-google>` runs the same without the setting and never counts | `himmelctl config set policy.PREPUBLISH_OFFBOX boat` | `scripts/cr/pr-check-prepublish.sh`, `scripts/cr/pr-check-offbox.sh`, `scripts/vm/google/google-pool.sh` |
| Send the tests that GitHub leaves out, and the listed short scans, to Boat in `check --tests github` (default off). For Himmel's own repository. The scans are the `run` rows of the branch's `scripts/ci/final-check-scans.txt`; they go at every such check, so a start is made also when GitHub leaves no test out, and a red scan or one without a pass stops the check. Nothing else moves: the other tests that GitHub runs stay with GitHub, and every other check runs as before. A test on main's skip list is not sent, because no machine runs it, unless it is skipped off Linux only. The key is asked first there; without it `PREPUBLISH_OFFBOX` decides, as in the rows above. A test counts only with a green answer from the machine at this version, and not after a failure on this computer at the same version; a new version starts afresh. Without that the check is red and starts nothing here instead; when Boat is only busy it waits up to 40 minutes, then ends with `no free machine` and exit code 75, which is not a pass, or with 1 when another open test could not be sent. A run may take 4200 seconds (`BOAT_LEFT_OUT_SECS` in `scripts/cr/pr-check-offbox.sh`). The same switch sends the model run of a change that a registered model covers, also with `PREPUBLISH_OFFBOX` on `google` or `boat-google`, and with it the model files of the covering models that are kept in the state repo. While it is off, no covered change can be merged unless a run made without it is kept. A change on the never-to-Boat list or with a fenced path is not sent. The key is also the billing consent the sandbox pool asks for (`--billed`); a start that would cost money is refused. The changed files leave the station before they reach GitHub. `--tests boat` and `--trial boat` need the key too, and a plain check with `PREPUBLISH_OFFBOX` on `google` or `boat-google` sends the model run by it. Apart from that it does not touch a check without `--tests github` | machine · `"PREPUBLISH_LEFT_OUT": "boat"` under `"policy"` in `~/.himmel/config.json` (the shell cannot set it); it counts only when the config file in the account's own home says the same, and a symlinked file means off | next `bash scripts/cr/pr-check-prepublish.sh check --tests github`, after `himmelctl config set policy.PREPUBLISH_LEFT_OUT boat` | the certificate says `ran boat <suite>` for each suite that was sent | remove the key | `scripts/cr/pr-check-prepublish.sh`, `scripts/cr/pr-check-offbox.sh` |
| The one host key that all Google machines of the last check carry. Without it, or in another form, Google is closed for the check; a machine that shows another key gives no result | machine · `"PREPUBLISH_GOOGLE_HOSTKEY": "ssh-ed25519 <public host key>"` under `"policy"` in `~/.himmel/config.json` of the account's own home: type and key in one line, only `ssh-ed25519`, nothing after the key | next `bash scripts/cr/pr-check-prepublish.sh`, after `himmelctl config set policy.PREPUBLISH_GOOGLE_HOSTKEY "ssh-ed25519 <public host key>"` | `check` names the reason when Google is closed; `check --trial google --google-hostkey "<type> <key>"` tries a key without the setting | remove the key | `scripts/vm/google/google-pool.sh` |
| Send one whole prepublish check to Boat (default off). The limit to tests GitHub leaves out applies only to `check --tests github`. For one call, `check --tests boat` sends the changed tree to Boat alone for the shell, JavaScript, TypeScript and fast tests due here, plus documented commands. GitHub keeps its assigned jobs. `check --trial boat` sends the same jobs without certifying the change. A missing setting, a barred ticket or a fenced path stops the request. If Boat is busy the check defers with exit 75. Neither option falls back to local tests. A plain check keeps its usual route. | machine · both options require `PREPUBLISH_LEFT_OUT=boat` in the active and account configurations described above | next `bash scripts/cr/pr-check-prepublish.sh check --tests boat` or `check --trial boat` with the title and body files | the certificate records where each suite ran. A successful trial exits 9 without a certificate | omit the option on the next call | `scripts/cr/pr-check-prepublish.sh`, `scripts/cr/pr-check-offbox.sh` |
| How many non-shell suites run at once before publish (default `4` with 8 or more CPUs, else `1`); a package's build or dependency install is never run twice at once | shell · `PREPUBLISH_NONSHELL_JOBS=<n>`; a non-positive or non-numeric value means the default | next `bash scripts/cr/pr-check-prepublish.sh` | `bash scripts/cr/test-pr-check-prepublish.sh` | unset the variable | `scripts/cr/pr-check-prepublish.sh` |
| How long the shell suite batch queues for a busy suite slot before publish (default `600` seconds; the runner on its own defaults to `0`, refuse at once). The value is a nominal budget for each of two waits in turn, the machine lock and then the station semaphore, so a busy station can queue about twice as long; a spent wait on either defers. In the station semaphore wait a batch with a budget stands in the ranked slot queue at rank 5, or at rank 4 when `SUITE_FINAL_CHECK=1` marks it as the final check (any other value counts as unset, no suite inherits it, and `pr-check-prepublish.sh` always sets it). The host suite lock wait (`SUITE_HOST_LOCK` row) is separate: `SUITE_LOCK_WAIT` does not limit it, it has no deadline of its own and it never defers. A busy fast-local phase fails the check instead of deferring | shell · `SUITE_LOCK_WAIT=<seconds>` | next `bash scripts/cr/pr-check-prepublish.sh` | `bash scripts/cr/test-pr-check-prepublish.sh`; a spent budget prints `DEFER suites` and exits 75 | unset the variable | `scripts/cr/pr-check-prepublish.sh`, `scripts/ci/run-shell-tests.sh`, `scripts/lib/suite-semaphore.sh` |
| How many sandboxed shell-suite runs hold a slot at once (default `4` with 20 or more CPUs and 24 GiB or more RAM available, else `3` with 20 or more CPUs and 16 GiB, else `2` with 12 or more CPUs and 12 GiB, else `1`; one run still runs at most 4 suites at once unless `SUITE_JOBS` says otherwise). With a pool above 1 a run of 5 suites or fewer takes one separate fast-lane slot; at 1 there is no fast lane. A pool above 1 needs a usable host suite lock: with no system `flock` (`/usr/bin/flock` or `/bin/flock`) `SUITE_SLOTS` is clamped to 1 with a warning, and with one that cannot be probed or no lock path the runner refuses | shell · `SUITE_SLOTS=<n>` | next `bash scripts/ci/run-shell-tests.sh` | `bash scripts/ci/test-run-shell-tests.sh` | unset the variable | `scripts/ci/run-shell-tests.sh` |
| Which lock file keeps a run-alone suite (`scripts/ci/parallel-deny.txt`) from overlapping any other suite on the host. Order: `SUITE_HOST_LOCK`, else the parent runner's path, else under a test fixture `$TMPDIR/himmel-shell-suite-host`, else `<account home>/himmel_tmp/locks/himmel-shell-suite-host` (from the account database, never `HOME`). The wait for this lock has no deadline: a run prints `WAITING: host suite lock` and waits until the holders release it. A nested runner that drops `HIMMEL_SUITE_HOST_LOCK_HELD` can wait on its own parent until the parent's suite timeout ends it, so give such a fixture its own `SUITE_HOST_LOCK`. `SUITE_LOCK=0` is the only opt-out (no machine lock, no host lock) and is unsafe for concurrent local runs. fast-local does not recheck a failing suite on a merge base whose runner predates this lock protocol (`base-runner-legacy`): merge main first | shell · `SUITE_HOST_LOCK=<path>` | next `bash scripts/ci/run-shell-tests.sh` | `bash scripts/ci/test-run-shell-tests.sh` | unset the variable | `scripts/ci/run-shell-tests.sh`, `scripts/lib/himmel-tmp.sh`, `scripts/cr/impacted-suites.sh` |
| Per-machine reviewer overlay (add, change or drop a reviewer row) | machine · `critics.local.json` in `${HIMMELCTL_CACHE_DIR:-~/.claude/himmel}/`, else the primary checkout's `scripts/cr/` (gitignored) | next `/pr-check` and next merge-gate check | `bash scripts/cr/critic-panel.sh --check`; field rules in [Reviewer modes](#reviewer-modes) | delete the file | `scripts/lib/review-merge-gate.sh` |

### Auto-ship steps

| Setting | Scope · store | Takes effect | Verify | Reverse | Read by |
|---|---|---|---|---|---|
| Steps a session runs unasked at a completion point (for example `execute,prcheck,pr`) | machine · `HIMMEL_INITIATIVE=<steps>` in `~/.himmel/himmel.conf` | next session start | the session opens with `HIMMEL_INITIATIVE is active. Active steps: …` | remove the line; for one repo only, `"env": { "HIMMEL_INITIATIVE": "0", "HIMMEL_INITIATIVE_AFK": "0" }` in its `.claude/settings.json` | `scripts/hooks/inject-initiative.sh` |
| The unattended (AFK) step set | machine · `HIMMEL_AFK=1` plus `HIMMEL_INITIATIVE_AFK=<steps>` in `~/.himmel/himmel.conf` | next session start | the session opens with `HIMMEL_INITIATIVE_AFK is active. Active steps: …` | set `HIMMEL_AFK=0` or remove both lines | `scripts/hooks/inject-initiative.sh` |

The step vocabulary and the AFK step set: **Initiative & autonomy** in
[§4.1](#41-env--the-file-based-config); what can act without you:
[§4.3](#43-autonomy--what-can-act-without-you).

### Scheduled jobs

| Setting | Scope · store | Takes effect | Verify | Reverse | Read by |
|---|---|---|---|---|---|
| Recurring vault cadence (daily harvest and synthesize, weekly health), armed with `bash scripts/luna/pipeline-cadence.sh arm` | machine · the OS scheduler (crontab) | the next scheduled slot | `bash scripts/luna/pipeline-cadence.sh status` | `bash scripts/luna/pipeline-cadence.sh disarm` | `scripts/luna/pipeline-cadence.sh` |
| Cap watchdog that arms a resume before the usage cap (on by default) | session · `AUTO_ARM_DISABLE=1` in the shell that launches `claude` | sessions launched from that shell | `env` in that shell shows `AUTO_ARM_DISABLE=1` | launch `claude` without it | `scripts/hooks/auto-arm-on-cap.sh` |

### Commit rules

| Setting | Scope · store | Takes effect | Verify | Reverse | Read by |
|---|---|---|---|---|---|
| Require a ticket ID in every commit subject (on by default) | machine · `TICKET_ID_REQUIRED=0` in `~/.himmel/himmel.conf` (older installs: the repo's `.env`), or a `TICKET_ID_REQUIRED=0 git commit …` prefix | next commit | a commit with no ticket reference is accepted | remove the line | `scripts/hooks/check-commit-msg.sh` |
| Your own ticket ID shape | machine · `TICKET_ID_PATTERN=<extended regex>` in `~/.himmel/himmel.conf` (older installs: the repo's `.env`) | next commit | a subject without a match is refused, one with a match passes | remove the line (back to `<KEY>-<number>`, or `#<number>` with no `JIRA_PROJECT_KEY`) | `scripts/hooks/check-commit-msg.sh` |
| Ticket tracker: `jira`, `local` or `none` | repo · `git config himmel.tracker <tracker>` | next command that asks the resolver | the `/himmel-doctor` project-mode row | `git config --unset himmel.tracker` (back to detection) | `scripts/lib/project-mode.sh` |
| Allow edits on the default branch in a single-writer repo | checkout · a `.single-writer` file at the repo root (gitignored) | next edit | an edit on `main` proceeds | delete the file | `scripts/hooks/block-edit-on-main.sh` |

More tracker and forge keys: [Tracker and forge](#tracker-and-forge).

### Peer-taint gate scope

| Setting | Scope · store | Takes effect | Verify | Reverse | Read by |
|---|---|---|---|---|---|
| Which sessions the peer-taint gate binds | machine · `"peer_taint_scope"` under `"policy"` in `~/.himmel/config.json`: `"off"`, `"all"`, or a list of projects, each the absolute path of a primary checkout or `"himmel"` (the `himmelRoot` in `peers.json`); absent means `["himmel"]`. A session's project is the primary checkout of `CLAUDE_PROJECT_DIR` where the harness sets it (Claude, Codex project hooks), else of the hook payload's `cwd` (Codex plugin hooks), and of the workspace `cwd` on Antigravity, so a `cd` does not move it. Two dirs are one project when they share a git common dir, so every worktree counts as its repository. Under a list (`[]` lists none) or `"all"`, a project dir inside a peer-bridge dir, a session with no project dir and a checkout git cannot read bind; an unreadable or empty config file, a malformed value (`null`, or a list entry that is neither absolute nor `"himmel"`), and a list entry that resolves to no dir (a missing path, or a `himmelRoot` that no longer exists) bind every session. `"off"` binds no session but a peer desk: a peer desk (`PEER_DESK`) is restricted under every value. Outside the scope the gate does nothing, the path floor on the bridge dirs included | the next tool call | a tainted session in an unlisted project runs `git status` | remove the key | `scripts/hooks/peer-taint-gate.sh` (and its plugin copy) |

### Spec signer policy

| Setting | Scope · store | Takes effect | Verify | Reverse | Read by |
|---|---|---|---|---|---|
| Who signs routine specs. Under `chief-default` (the default, also when `policy` is absent or `null`) and `explicit-only`, the operator signs only what a sealed mark or station record gives him. Under `always-operator`, every new signature is his | machine · `"specSignerPolicy"` under `"policy"` in `~/.himmel/config.json`: `"chief-default"`, `"explicit-only"` or `"always-operator"` | the next signature | `himmelctl config get policy.specSignerPolicy`, and `jira release signer-check <KEY>` (stderr names the policy) | remove the key | `scripts/lib/policy.mjs`, through `jira release operator spec` and `jira release signer-check` |

Any other value of the key, `null` included, fails closed: the chief cannot sign, and the operator still can. The setting never lifts a sealed mark or station record, and it does not void signatures already made.

### Session switches

These are read by a hook, so they must be set in the shell that **launches**
`claude`; a prefix on a command inside the session never reaches the hook.

| Setting | Scope · store | Takes effect | Verify | Reverse | Read by |
|---|---|---|---|---|---|
| A deliberate one-off edit on the default branch | session · `EDIT_ON_MAIN_OK=1 claude` | that session | an edit on `main` proceeds | quit and relaunch without it | `scripts/hooks/block-edit-on-main.sh` |
| The update-available nudge and the Codex hook approval check at session start | session · `UPDATE_CHECK_DISABLE=1 claude` | that session | no update line and no Codex approval line at session start | launch without it | `scripts/hooks/check-update-available.sh` |
| Skip writing the review-owed marker for one push | one push · `SKIP_CR=1 git push` (a git gate, so a per-command prefix works) | that push | no review-owed marker is written | push without it | `scripts/hooks/check-cr-before-push.sh` |

Every off switch, by layer: [§5](#5-off-switches).

### Preferred GPT model

Himmel uses `gpt-6.3-astra` as its GPT model unless you pick another.

| Setting | Scope · store | Takes effect | Verify | Reverse | Read by |
|---|---|---|---|---|---|
| Your preferred GPT model, for example `gpt-6.2-sol` | user · `{"models": {"gpt": "gpt-6.2-sol"}}` in `~/.himmel/config.json` (`HIMMEL_CONFIG_DIR`), written only by you | the next launch or routing call, with no release | `node scripts/lanes/route.mjs ask --kind implement --lane codex-t3 --no-lanes` names your model | delete the `models.gpt` key | `scripts/lib/supported-models.cjs`, `scripts/lanes/route.mjs` |

An id that is not a current GPT model falls back to `gpt-6.3-astra` in the model list and in lane routing, and the model list prints a warning naming `models.gpt`.

### Codex spent limit

The route guard and the lane status call the Codex weekly budget spent when the used percent reaches the limit, so `100` lets you use all of it. The first source that holds a number in its range wins: `LANE_FUNDED_MAX_PCT`, then its older alias `CLAUDEX_USAGE_REFUSE_PCT` (both from the process environment, 0 to 100, where `0` keeps Codex spent), then the station setting (1 to 100), then `100`. Set the station setting from your own terminal with `himmelctl config set policy.FUNDED_MAX_PCT_CODEX 100`, and remove it with `himmelctl config reset policy.FUNDED_MAX_PCT_CODEX`. Claude does not read it: its limit is `LANE_FUNDED_MAX_PCT`, else `100`.

### Install answers

The installer records your answers in
`${HIMMELCTL_CACHE_DIR:-~/.claude/himmel}/install-profile.json`, and the
updater reads them back. Where every other answer lives, and how to change
install profile or scope: [Install profiles](setup/profiles/README.md).

| Setting | Scope · store | Takes effect | Verify | Reverse | Read by |
|---|---|---|---|---|---|
| Release channel: `stable` or `pre` | machine · `channel` in `install-profile.json` (a new install records `stable`) | next update | `bash scripts/himmel-update.sh --check` reports the channel's newest tag | delete the `channel` key (plain `git pull --ff-only`) | `scripts/himmel-update.sh` |
| Release channel for one run | session · `HIMMEL_UPDATE_CHANNEL=stable` or `=pre` before the command | that run | `--check` reports the channel's newest tag | omit it | `scripts/himmel-update.sh` |
| Installation scope: `project` or `user` | machine · `node scripts/himmelctl/bin.js scope set <project\|user>` (`--dry-run` previews) | when the command finishes | `node scripts/himmelctl/bin.js scope get` | `scope set` to the other value | `scripts/himmelctl/bin.js` |
| Your handle | machine · `USER_SLUG=<kebab-case>` in `~/.himmel/himmel.conf` | next handover or worktree command | new handover files land under your handle | remove the line (back to a slug of `git config user.name`) | `scripts/lib/user-slug.sh` |
| Jira accounts that count as the fleet's own, besides the account the Jira token belongs to (a ticket assigned to any other account is held by another contributor and is neither handed out nor resumed) | machine · `FLEET_ASSIGNEES=<accountId>,<accountId>` in `~/.himmel/himmel.conf` | next `jira mirror --full` (an incremental run rewrites only the tickets that changed since the last run) | `jira mirror --full`, then a ticket assigned to a listed account reads `holder: "fleet"` in its mirror file and `bash scripts/handover/chief-kit/next-dispatchable.sh --why-ticket <KEY>` prints no `GATE <KEY> held-by-person:` line | remove the line (only the token account counts) | `scripts/jira/src/client.ts`, `scripts/jira/src/commands/mirror.ts` |

Release channel detail: [updating.md](setup/updating.md#release-channels).

---

## 1. What himmel is

himmel runs Claude Code as a **managed, PR-gated agent**. Instead of trusting
the model to remember rules, it enforces the workflow *structurally*, at three
layers:

- **git hooks** (`.pre-commit-config.yaml` — pre-commit, commit-msg, pre-push)
  gate what can be committed and pushed: secrets scanning, conventional
  commits, worktree isolation, attestation trailers (commit-message lines —
  `Platforms tested:` / `Security reviewed:` — asserting you actually tested
  and reviewed; [§3.1](#31-git-gates-pre-commit--commit-msg--pre-push)), and
  a mandatory automated review before a PR.
- **Claude Code hooks** (`.claude/settings.json` → `scripts/hooks/`) gate what
  a live session can do at the tool-call layer: no edits on `main`, no secret
  reads, no PR creation while a review is owed, no merging over unresolved
  review threads.
- **Sanctioned scripts** own the dangerous transitions: auto-merge
  (`scripts/handover/merge-on-green.sh`), human-authorized merge
  (`scripts/merge-public-on-green.sh` — human-authorized only, via Telegram).

Everything above the guardrails is **opt-in autonomy**: initiative mode
(`HIMMEL_INITIATIVE`) makes a session drive finished work toward shipping;
arming (`scripts/handover/arm-resume.sh`) schedules a session to relaunch;
AFK (unattended) mode dispatches whole tickets; the Telegram bridge lets
you drive all of it from your phone. Each of those layers is OFF until you
turn it on — with one exception: the usage-cap watchdog ships enabled with
the hooks (kill switch `AUTO_ARM_DISABLE=1`) — and every layer has an off
switch ([§5](#5-off-switches)).

## 2. The chains

### 2.1 The delivery chain, end to end

One piece of work travels: ticket → worktree → build → review loop → PR →
merge → handover. himmel is a single repo (`origin`, public since the
cutover) — there is no propagation tail.

```mermaid
flowchart TD
    T["Jira ticket<br/>(scripts/jira CLI)"] --> W["/worktree type/slug<br/>isolated branch + worktree"]
    W --> B["build with Claude<br/>(optionally delegated to lanes)"]
    B --> C["git commit<br/>gate: commit-msg format"]
    C --> P["git push<br/>gates: attestation trailers, npm audit,<br/>no-push-to-main — writes the CR marker"]
    P --> R["/pr-check<br/>multi-agent review loop"]
    R -->|findings| B
    R -->|clean| CM["CR marker cleared"]
    CM --> PR["gh pr create<br/>gate: blocked while marker exists"]
    PR --> M{"merge gate<br/>block-unresolved-cr-merge:<br/>CI green + threads resolved<br/>(session-level; branch protection also applies, see §3.3)"}
    M -->|"operator: gh pr merge"| MAIN["main<br/>(origin — the public repo)"]
    M -->|"operator: /mergepub pr sha12 via Telegram<br/>(never agent-run — merge-public-on-green.sh refuses inside a session)"| MAIN
    MAIN --> H["/handover<br/>state survives to the next session"]
```

Step-by-step, with the enforcing file:

| Step | Command / trigger | What gates it |
|---|---|---|
| Branch | `/worktree <type>/<slug>` | branch must be `type/slug`; refuses branches with a merged PR (`scripts/_new-worktree.sh`) |
| Edit | any Edit/Write | `scripts/hooks/block-edit-on-main.sh` — must be in a worktree, never `main` |
| Commit | `git commit` | conventional-commit format (`scripts/hooks/check-commit-msg.sh`); pre-commit stage: gitleaks, shellcheck, lockfile/artifact checks (`.pre-commit-config.yaml`) |
| Push | `git push` | pre-push stage: attestation trailers, npm audit, no-push-to-main, and `scripts/hooks/check-cr-before-push.sh` writes a **review-owed marker** recording that a review is owed |
| Review | `/pr-check` | multi-agent panel (`.claude/commands/pr-check.md`); a clean result clears the marker |
| Open PR | `gh pr create` | `scripts/hooks/check-cr-marker-on-pr-create.sh` blocks while the marker exists |
| Merge | `gh pr merge`, or Telegram `/mergepub <pr> <sha12>` (`merge-public-on-green.sh`); armed auto-merge (`merge-on-green.sh`, `ARMAUTOMERGE=1`) admits a confirmed-private repo, or the ONE configured public origin under live-verified branch protection — `enforce_admins` enabled and required status checks present | `scripts/hooks/block-unresolved-cr-merge.sh` — CI green + zero unresolved review threads. Branch protection is also active on `main` (required status checks, `enforce_admins`, and the `protect-main` ruleset: squash-only, review threads resolved, no force-push, no deletion; it requires no approving review, and code-owner review of outside PRs comes from the required `codeowner-review-gate` check); this hook is one gate among several, not the whole gate |
| Handover | `/handover` | state written to your handover store (`docs/internals/handover-system.md`) |

### 2.2 What happens on every tool call

Every tool call a session makes passes through the same decision funnel.
Bypass env vars for these **Claude Code hooks** are session-level: set in the
shell that *launches* `claude` (e.g. `EDIT_ON_MAIN_OK=1 claude`) — a per-call
`VAR=1 cmd` prefix does not reach the hooks. (The **git-hook** bypasses in
[§3.1](#31-git-gates-pre-commit--commit-msg--pre-push) are different: git
hooks run in your own shell, so there a per-command prefix like
`SKIP_CR=1 git push` works — and is preferable, since it scopes the bypass to
one push instead of a whole session.)

```mermaid
flowchart TD
    TC["tool call (Bash, Edit, Read, Agent, MCP, …)"] --> H{"PreToolUse hooks<br/>(scripts/hooks/*)"}
    H -->|no verdict| D{"settings deny list"}
    H -->|"any hook exits 2"| BLOCK["BLOCKED — reason on stderr;<br/>bypass only via its env var<br/>in the launching shell"]
    H -->|"auto-approve-safe-bash<br/>emits allow (safe read-only shapes)"| RUN["runs"]
    D -->|match| DENY["DENIED (force-push, rm -rf,<br/>.env edits, …)"]
    D -->|no match| A{"settings allow list<br/>(literal commands only)"}
    A -->|match| RUN
    A -->|no match| MODE{"session mode"}
    MODE -->|interactive| ASK["permission prompt — you decide"]
    MODE -->|auto / headless| CLS["auto-mode classifier (Claude Code core)<br/>judges the call cold — allow or hard deny"]
    ASK --> RUN
    CLS -->|allow| RUN
    CLS -->|deny| CLSD["DENIED — no session bypass;<br/>reshape the command or run it interactively"]
```

Two structural notes, both from code:

- Claude Code's native allow-list matcher refuses to match any Bash command
  containing `$var`, `$(…)`, backticks, or compound operators — such commands
  fall through to the prompt/classifier even when allow-listed.
  `scripts/hooks/auto-approve-safe-bash.sh` exists to close that gap for
  provably safe read-only shapes; it only ever emits *allow*, never blocks.
- A deny rule or an exit-2 hook always wins over a hook's allow (per Claude
  Code's precedence rules, restated in
  `scripts/hooks/auto-approve-safe-bash.sh`'s own header). The
  auto-mode classifier is effectively a HARD gate in headless/auto sessions
  (there is no bypass; himmel's mitigation is routing sanctioned commands
  around it, e.g. `scripts/hooks/block-jira-compound-write.sh` bouncing a
  compound Jira write into the one literal shape the gateway can approve).

### 2.3 Remote control — the Telegram bridge

Optional; nothing starts it automatically. One bot token, one poller
(`scripts/telegram/`), an allowlist that **fails closed**, and privileged
commands that are default-OFF. Detail: [telegram-bridge.md](telegram-bridge.md).

```mermaid
flowchart TD
    MSG["incoming Telegram message"] --> GATE{{"allowlist gate<br/>(~/.claude/channels/telegram/access.json)<br/>fails CLOSED"}}
    GATE -->|not allowlisted| DROP["silently dropped"]
    GATE -->|allowed| ROUTE{"router"}
    ROUTE -->|"work on TICKET / TICKET: text"| SESS["per-ticket bridge session —<br/>bounded, cold claude run<br/>(pinned model, never interactive)"]
    ROUTE -->|"plain text / voice / photo"| CHAT["chat session (voice → local whisper.cpp;<br/>files → attachments, ~20MB cap)"]
    ROUTE -->|"/arm · /mergepub · /restart<br/>and the other typed auto ops"| PRIV{{"privileged path:<br/>TELEGRAM_AUTO_ACTIONS enables the op<br/>+ sender is the global operator<br/>+ message not forwarded, not a caption"}}
    PRIV -->|refused| AUDIT["refused + audited"]
    PRIV -->|"/arm ticket"| ARM["auto-action.sh → t3-send.sh<br/>(sends the handover to the chief thread)"]
    PRIV -->|"/mergepub pr sha12"| MPUB["merge-public-on-green.sh —<br/>SHA prefix-match, CI green, fresh re-verify,<br/>refuses if CLAUDECODE is set"]
    AUDIT ~~~ ARM
    SESS ~~~ CHAT
    SESS --> OUT["replies via outbox"]
    CHAT --> OUT
```

Security properties (all in `scripts/telegram/poller.ts` / `gate.ts` /
`auto-action.ts`):

- A non-allowlisted sender is dropped at ingest; allowlisting a **group**
  trusts every member of that group for ordinary chat/dispatch — but every
  typed auto op (`/arm`, `/mergepub`, `/restart` and the rest of the
  `auto-action.ts` op table) additionally requires the sender to be the
  globally allowlisted operator.
- A forwarded auto op is refused (injection kill-switch); text arriving via
  media captions or voice transcripts is never auto-executed.
- `TELEGRAM_AUTO_ACTIONS` is default-OFF; `=1`/`all`/`on`/`yes`/`true` enables only
  `arm-resume` and `restart`. Every other op, `merge-public` included, is
  *explicit-only*: you must name it.
- `/mergepub` is the only *himmel-side* path to a public merge (the operator
  can always use the GitHub UI directly), and the script refuses to run if it
  detects it is inside a Claude session (`CLAUDECODE` env check).

### 2.4 Lane routing & delegation

Implementation work is delegated down the Claude tiers (native subagents).
Codex runs through the Codex CLI or T3 Code threads (the `codex-t3` lane);
codex-exec is dormant and runs only when opted in. Inside `/pr-check` the codex critic row runs
through `scripts/codex/dispatch-codex-exec.sh` review mode, confined to a read-only sandbox profile,
and needs no hermes; only critic rows on other providers use hermes. The
lane *inventory* is data, not prose: `scripts/lanes/lanes.json` resolved
against machine state by `/lanes` (`scripts/lanes/resolve.mjs`). A "subscription usage budget"
below is a usage-quota window — the rolling 5-hour Claude window, or the
Codex weekly allowance.

```mermaid
flowchart TD
    WORK["work item in the parent session"] --> ROUTE{"route the dispatch"}
    ROUTE --> GUARD{{"guard-implementor-dispatch.sh<br/>cost guard on native Agent dispatches only<br/>(blocks when the 5h Claude bank is ≥80% used<br/>or the weekly bank is full;<br/>external-lane dispatch types are never deny-eligible)"}}
    GUARD --> TIER["Claude tiers — native subagents<br/>(haiku / sonnet / opus / fable,<br/>always available)"]
    ROUTE --> EXT{{"external lanes — available only if<br/>their probe passes (lanes.json)"}}
    EXT -->|"codex on PATH"| CDX["codex-exec<br/>(scripts/codex/dispatch-codex-exec.sh)<br/>dormant, CODEX_EXEC_LANE_OK"]
    EXT -->|"hermes installed"| HRM["hermes critics — non-codex CR panel rows<br/>inside /pr-check (CR_PROFILE)"]
    CDX ~~~ HRM
    GUARD ~~~ EXT
    CDX --> CDXBACK["codex-exec result stays in<br/>the caller's worktree"]
    CDXBACK --> BACK
```

**Dormancy.** The diagram shows what
each sanctioned script *does*, not what is currently routed to it. `lanes.json`
deliberately carries no `defaultImplLane`, so an unqualified impl dispatch
refuses toward the native Claude-subagent path rather than silently picking a
lane. The external impl lanes, codex-exec, hermes-oneshot and openrouter-claude, are marked `dormant`;
opting one in is per-dispatch and per-lane (`CODEX_EXEC_LANE_OK`,
`HERMES_ONESHOT_LANE_OK`, `OPENROUTER_CLAUDE_LANE_OK`; `/lanes` prints each
dormant lane's opt-in). The GLM lane was removed, registry row included
with it. Hermes critic rows inside `/pr-check` are unaffected.
`/lanes` is the live inventory; `internals/lane-calibration.md` is the status
of record.

Key invariants (enforced or structural, not just prose): codex-exec runs in the
worktree the caller names under `.claude/worktrees/`, on that worktree's own
throwaway branch; `--shared-branch <existing>` instead verifies the
checked-out branch (never `main`/`master`, no uncommitted changes) and takes
the single-writer lock (`scripts/lib/shared-branch-lock.sh`). The parent session
owns review and merge.

## 3. The gates

Classification used throughout (derived from what each script's code does,
not how docs describe it):

- **HARD** — structurally blocks; no in-session bypass (only destructive
  measures like `--no-verify` or deleting the hook).
- **auth-gated** — blocks until explicit authorization satisfies it: an env
  var set in the launching shell, a marker file, a clean `/pr-check`, or an
  operator action from an out-of-band channel.
- **warn-only** — warns, nudges, or injects context; the action proceeds.

### 3.1 git gates (pre-commit · commit-msg · pre-push)

Source of truth: `.pre-commit-config.yaml`. `git push --no-verify` skips the
whole pre-push stage — that is deliberate and visible, not a loophole himmel
tries to close.

| Gate | Stage | Class | Satisfied / bypassed by |
|---|---|---|---|
| `gitleaks` secret scan | pre-commit | HARD | remove/rotate the secret; inline `gitleaks:allow` on the same line |
| `leak-classes` gate (home-path, mac, private-lan-ip, hostname, telegram token — `scripts/guardrails/leak-classes.sh`) | pre-commit (also runs in CI) | HARD | fix the finding; inline `# leak-allow: <class> <reason>` on the same line, or a path prefix in `.leak-classes-ignore` |
| `git-env-scrub` gate — trust-path (`scripts/handover`, `scripts/lanes`, `scripts/hooks`, `scripts/cr`, `scripts/lib/go-gate.sh`) git calls must scrub `GIT_DIR`/`GIT_WORK_TREE`/`GIT_COMMON_DIR`/`GIT_INDEX_FILE` (`scripts/guardrails/check-git-env-scrub.sh`; the helpers scrub git's full `git rev-parse --local-env-vars` list, and the full scan fails on a stale baseline entry) | pre-commit (also runs in CI) | HARD, ratcheted (`scripts/guardrails/git-env-baseline.txt` grandfathers pre-existing hits) | scrub via `scripts/lib/git-clean.sh` / `scripts/lanes/git-clean.mjs`; exempt with a standalone own-line `# git-env-ok: <reason>` comment (shell, file-level) or an inline `// git-env-ok: <reason>` (JS, per-call) |
| `shellcheck` | pre-commit | HARD | fix the script |
| `worktree-isolation`, `merged-branch-check`, `lockfile-integrity`, `artifact-leakage`, `uv-lock-integrity`, `pip-hashes`, `mcp-plugin-refs` | pre-commit | HARD | fix the finding (`--no-verify` only) |
| `hookspath-misconfig` — a `core.hooksPath` that would silently skip the hooks | pre-commit | HARD | fix the setting; `HOOKSPATH_OK=1` (`scripts/hooks/check-hookspath.sh`) |
| drift guards (`doc-guard`, `agents-md-fresh`, `lanes-inventory-guard`, `hud-drift`, `telegram-fork-drift`, `template-himmel-plugins`) | pre-commit (all but `hud-drift` carry no `stages:` pin, so they fire at every installed stage; `doc-guard-push` runs `doc-guard` at pre-push) | HARD | fix the finding, or for that command `DOC_GUARD_OK=1` / `AGENTS_MD_OK=1` / `LANES_GUARD_OK=1` / `HUD_DRIFT_OK=1` |
| `template-version` / `template-version-push` — a change to a template-owned file under `templates/luna-second-brain/` must bump the template's `metadata.version` | pre-commit / pre-push | HARD | bump the version; `TEMPLATE_VERSION_OK=1` |
| `write-hold-commit` / `write-hold-push` — the single-writer barrier: a staged or branch-added file another live worker or open PR holds in the same working tree | pre-commit / pre-push | HARD | wait for the holder's release; `WRITE_HOLD_OK=1`, or the file `~/.himmel/state/holds/OFF` |
| `no-new-hardcoded-env-values-staged` / `no-new-hardcoded-env-values` | pre-commit / pre-push | HARD | read the value from config (`scripts/lib/env-value.sh`); a same-line `env-literal-ok: <reason>` marker |
| `graph-artifact-branch` — a change to the tracked graph outside a `chore/graph-publish-*` branch | pre-commit | HARD | ship it through `/graph-publish`; `GRAPH_COMMIT_OK=1` |
| `doctor-check-ids` (a colliding `himmel-doctor` check id), `unchecked-mktemp` (an added `mktemp` capture with no guard) | pre-commit | HARD | fix the finding; `DOCTOR_CHECK_IDS_OK=1` / `UNCHECKED_MKTEMP_OK=1` (`unchecked-mktemp` also takes a `mktemp-unchecked-ok:` marker) |
| `no-new-swallowed-errors`, `vacuous-path-assert`, `cr-best-effort` | every installed stage (no `stages:` pin) | HARD | fix the finding, or the same-line marker `# swallow-ok: <reason>` (or on the comment line above) / `# vacuous-path-ok: <reason>` / `cr-best-effort-ok: <why>` |
| lint and drift checks with no bypass: the standard `trailing-whitespace`, `end-of-file-fixer`, `check-yaml`, `check-json`, `check-shebang-scripts-are-executable`; `flag-registry-lint`, `bundle-registry-lint`, `marketplace-source-hermetic`, `plugin-manifest-version`, `plugin-version-bump-required`, `docs-decision-records`, `claude-md-budget`, `no-mcp-sdk-v1`, `no-history-comments`, `no-new-ticket-ids`, `no-removal-ratchet-in-ci` (no `stages:` pin); `guardrail-matrices`, `fail-open-lint`, `hook-lib-node-suites`, `profile-manifest-diff`, `trust-node-suites`, `settings-portability`, `gh-json-fields`, `required-check-no-cancel`, `skill-description-cap`, `skill-lint`, `shell-lint`, `flag-parity`, `command-positional-args`, `oxlint-complexity-ratchet`, `oxlint-hardening-zero-violations`, `commands-catalog-drift`, `secrets-doc-drift` (pre-commit) | as listed | HARD | fix the finding (`--no-verify` only); `no-history-comments` reads its allow rows from `scripts/lint/ticket-ref-allow.tsv`, `shell-lint` and `flag-parity` grandfather their baseline files |
| `budgets` — a commit that touches an over-budget row's files, loosens a row of `limits/soft.tsv` without a new reason, or deletes a row | pre-commit | HARD | raise the row's limit and write a new reason in the same commit; to drop a row, keep it and set its limit to `-` with a reason; `SKIP=budgets` or `--no-verify` skips it |
| `test-honesty-ratchet` — a new fixed sleep, raised test timeout or unsignaled poll in a JS/TS test file (`scripts/lint/check-test-honesty.sh`) | pre-commit (also runs in CI) | HARD; passes without linting when `node` is missing, or `bun` is missing and an install is needed (CI sets `OXLINT_FAIL_CLOSED=1`, which makes both fail) | fix the finding (`--no-verify` only) |
| `added-unwired-check` — a file the branch adds (hook, script, skill or suite) that nothing reaches | pre-push | HARD | wire it, or list a hook on `scripts/testing/unwired-hooks-allowlist.txt` |
| `no-headless-gemini` (billing rule) | pre-commit | HARD | `# headless-gemini-ok: <reason>` marker on/above the line; docs paths exempt (`scripts/hooks/check-no-headless-gemini.sh`) |
| `conventional-commit-msg` — conventional shape + ticket traceability (ON by default; pattern = `TICKET_ID_PATTERN`, else `JIRA_PROJECT_KEY-N`, else `#N`) | commit-msg | HARD | fix the message; `TICKET_ID_REQUIRED=0` opts out of the ticket half; merge/revert and `TICKET_ID_EXEMPT_AUTHORS` exempt (fixup/squash skip shape only) |
| `no-push-to-main` | pre-push | HARD | none — work through a PR |
| `npm-audit` / `npm-licenses` / `npm-audit-signatures` | pre-push | HARD | fix the dependency |
| `no-force-push` | pre-push | HARD for `main`; warn-only elsewhere | `SKIP_FORCE_PUSH_GATE=1` silences the non-main warning only |
| `code-review-before-push` — writes the review-owed marker | pre-push | auth-gated | run `/pr-check` to clean (clears it); `SKIP_CR=1 git push` (per-command) skips writing |
| `platforms-tested` attestation (`Platforms tested: <os>` on shell/script diffs) | pre-push | auth-gated | the trailer in any non-merge commit of the branch (a PR-body line counts at no gate); `[skip platforms-check]` or `PLATFORMS_TESTED_OK=1` clear the push only (`scripts/hooks/check-platforms-tested.sh`) |
| `security-reviewed` attestation (`Security reviewed: <token>` on non-docs diffs) | pre-push | auth-gated | same shapes: trailer / `[skip security-review]` / `SKIP_SECURITY_REVIEW=1`; docs-only diffs exempt |
| `pr-mergeable-gate` | pre-push | HARD for a locally-proven merge conflict; warn-only otherwise | refuses only a locally-proven merge conflict; `SKIP_PR_MERGEABLE=1` |

> Note on "best the first": CLAUDE.md puts attestation trailers in a commit of
> the branch, best the first, after genuinely testing/reviewing. The gates
> (`scripts/lib/attest-trailers.sh`) accept the trailer in **any non-merge
> commit of the branch**; a merge-commit or PR-body trailer counts nowhere.
> "Best the first" is discipline (attest when you actually did the work),
> not positional enforcement.

### 3.2 Session gates (Claude Code hooks)

Wired in four places: the repo's `.claude/settings.json` (project scope),
`~/.claude/settings.json` (user scope — see
[§4.2](#42-claude-code-settings--hooks)), the himmel-ops plugin's
`marketplace/plugins/himmel-ops/hooks/hooks.json`, and `.codex/hooks.json` for
the codex lane. The rows marked *(plugin)* below exist only where the himmel-ops
plugin is installed. Scripts live under `scripts/hooks/`, or under
`marketplace/plugins/himmel-ops/hooks/` for the plugin's own copies
(`block-busy-loop`, `block-vault-sweep`, `peer-taint-gate`,
`redirect-webfetch-walled-hosts`, `inject-minerva-critic`, `guard-judge-writes`,
`guard-rm-writes`, `block-agent-native-egress`). Full per-hook behavior:
[internals/enforcement.md](internals/enforcement.md).

| Hook | Fires on | Class | Bypass (launching shell) |
|---|---|---|---|
| `block-edit-on-main` | Edit/Write on a repo that is on `main`, or in the primary checkout | auth-gated | `EDIT_ON_MAIN_OK=1`; per-repo: a gitignored `.single-writer` file at the repo root |
| `block-read-secrets` | Read/Grep/Bash touching `.env`, keys, credentials | auth-gated | `READ_SECRETS_OK=1` |
| `block-unexpanded-file-path` | a file-tool path the tools would change (over 4096 bytes, or not in form) | auth-gated (fail-closed) | `UNEXPANDED_FILE_PATH_OK=1` (floor, operator only) |
| `block-destructive-commands` | recursive `rm`, `kill -9`, forced git rewrites, `curl\|sh`, … | auth-gated | `DESTRUCTIVE_OK=1` |
| `block-rogue-claude-schedule` | one command that both registers a scheduler job and launches `claude` | workflow fence (default OFF via `.policy.workflowGuards.rogue_claude_schedule`) | `ROGUE_SCHEDULE_OK=1`; or use the sanctioned `arm-resume.sh` / `pipeline-cadence.sh` |
| `block-rogue-codex-exec` *(plugin)* | raw native `codex exec` outside the sanctioned dispatch script (no preflight, no pins, no registry, no watchdog) | chokepoint refusal: default OFF via `.policy.workflowGuards.rogue_codex_exec`; sandbox/trust-widening flags: always refused | `CODEX_EXEC_RAW_OK=1` (chokepoint refusal only, never the flags) |
| `block-backend-tier` | an MCP (Model Context Protocol plugin-server) call for a service whose CLI ranks higher and has the verb (registry `scripts/backends.json`); every Jira MCP call, since Jira is CLI-only | auth-gated | `MCP_ALL_OK=1` or `MCP_<SERVICE>_OK=1` |
| `block-jira-compound-write` | a Jira CLI write wrapped in `$(…)`/heredoc/chain | auth-gated (blocks the compound shape, prescribes the one literal retry) | `JIRA_COMPOUND_WRITE_OK=1` |
| `block-tail-pipe-on-gates` | a pipeline in which any stage before the last invokes an exit-code-critical gate (`check-ci.sh`, `clear-review-marker.sh`, `run-shell-tests.sh`, `merge-on-green.sh`, `pr-merge.sh`, `scripts/*/test-*.sh`) and whose LAST stage is `tail`/`head` — `$?` would be tail's, not the gate's; also a gate followed by a later segment that does not surface its status | auth-gated (denies, exit 2) | a same-line `# tail-pipe-ok: <reason>` marker — deliberately NOT an env var, since a per-call prefix never reaches a hook |
| `guard-memory-capture` | writes to the auto-memory store breaking its form rules | auth-gated | `MEMORY_CAPTURE_OK=1`; `MEMORY_TOPIC_MODE` (default `deny`) picks the topic-cap outcome, `warn` = an advisory instead of the deny |
| `block-docker-privesc` *(plugin)* | privileged/secret-mounting docker runs | auth-gated | `DOCKER_PRIVESC_OK=1` |
| `block-merged-pr-commit` *(plugin)* | `git commit` onto a branch whose PR already merged | auth-gated (hygiene) | `MERGED_PR_COMMIT_OK=1` |
| `check-cr-marker-on-pr-create` | `gh pr create` while a review-owed marker exists | auth-gated | clean `/pr-check` (clears the marker) |
| `guard-outside-issue-create` | an outside `gh issue create` or `gh api … /issues` POST with no fresh matching search | auth-gated | `OUTSIDE_ISSUE_SEARCH_OK=1` |
| `block-unresolved-cr-merge` *(plugin)* | `gh pr merge` — two sub-gates: the reviewer set (each `critics.json` row by its mode, see [Reviewer modes](#reviewer-modes)), and CI not green | auth-gated | `CR_MERGE_GATE_OK=1` / `CI_MERGE_GATE_OK=1` (independent); `"review": "no_code_review"` (or `CR_PROFILE=none`) skips the reviewer sub-gate with a NOTE |
| `guard-implementor-dispatch` *(plugin)* | expensive implementor-shaped `Agent` dispatches while the Claude subscription usage budget is hot (lane-steering off by default via `.policy.workflowGuards.implementor_lane_steering`) | auth-gated cost guard (fail-open; quota cap always on at ≥80% of the 5-hour window or ≥85% of the weekly window, warns at ≥65% / ≥70%) | `IMPL_GUARD_DISABLE=1` / `IMPL_GUARD_OK=1`; `.policy.workflowGuards.implementor_lane_steering` |
| `guard-chief-dispatch` *(plugin)* | a chief dispatching ship-flow-shaped `Agent` work (≥2 of worktree/pr-open/cr-gate marker families) as an in-process subagent | workflow fence (default OFF via `.policy.workflowGuards.chief_dispatch`) | `.policy.workflowGuards.chief_dispatch: true` to enable; `CHIEF_DISPATCH_DISABLE=1` / `CHIEF_DISPATCH_OK=1` |
| `block-graphify-egress` *(plugin)* + `scripts/guardrails/graphify-fence.sh` | any `graphify` run — corpus × provider egress policy | HARD (fail-closed EXIT trap) | none for hard-deny cells; narrow per-cell opt-ins only (`GRAPHIFY_SALUS_LOCAL_OK`) |
| `block-agent-native-egress` *(plugin)* | an `mcp__*agent-native*` call (hosted Builder.io MCP) from a salus session, or with a payload naming salus or a PHI root | HARD (fail-closed) | none (salus × builder-io is a hard matrix cell) |
| `auto-arm-on-cap` / `auto-arm-on-subagent-cap` | usage cap approaching / subagent hit a cap | watchdog (fail-open; blocks once to force a handover, after arming a resume; in a T3 Code thread it schedules nothing and says so once) | `AUTO_ARM_DISABLE=1` (+ `AUTO_ARM_SUBAGENT_DISABLE=1`) |
| `auto-approve-safe-bash` | safe read-only Bash shapes | not a veto — only ever emits *allow* | comment out its stanza to disable |
| `check-update-available` | SessionStart checks for updates and Codex hook approvals. The background update check fetches from your clone's remote, including release tags on a release channel. Package installs without Git ask GitHub for the latest release. With `codex` installed, a foreground check asks Codex which himmel hooks it runs. A signed-in Codex contacts chatgpt.com. The lock wait and check share about five seconds. Each checkout and Codex home reuses the result for 24 hours unless the hook files, plugin settings, approvals or project trust change. If the check fails, each session repeats “not checked” and the reason until the next check. | warn-only | `UPDATE_CHECK_DISABLE=1` turns off both checks |
| `inject-initiative` | SessionStart | warn-only (opt-in; injects the drive-to-ship directive) | unset `HIMMEL_INITIATIVE` (default OFF) |
| `block-git-stash` | `git stash` and its mutating verbs (`push`, `save`, `pop`, `drop`, `clear`, `branch`, `store`); every worktree shares one `refs/stash` | auth-gated | `GIT_STASH_OK=1` |
| `block-bare-qmd-query` | a bare `qmd query`/`search`/`vsearch`, not run through `scripts/lib/qmd-bounded.sh` | auth-gated | `QMD_UNBOUNDED_OK=1` |
| `block-chokepoint-env-prefix` | an env-prefixed call that sets a registered chokepoint's seam variable (`scripts/chokepoints.json`) | auth-gated | `ENV_PREFIX_GUARD_OK=1` |
| `require-quiet-run` | a bare run of `scripts/**/test-*.sh` or `scripts/ci/run-shell-tests.sh`; the deny prints the `scripts/quiet-run.sh` form | auth-gated (fail-open on its own errors) | `QUIET_RUN_BYPASS=1` |
| `block-edit-live-settings` | a write to a live `settings.json` / `settings.local.json` (user scope, or the primary checkout's `.claude/`); the same edit in a linked worktree passes | auth-gated | `EDIT_LIVE_SETTINGS_OK=1` |
| `block-write-into-main-checkout` | a Bash-mediated write (redirect, `tee`, `sed -i`, `cp`/`mv`/`rm`/`touch`, `git commit`, …) whose target lands in a repo on `main` or in the primary checkout | auth-gated | `EDIT_ON_MAIN_OK=1`; per-repo: a gitignored `.single-writer` file at the repo root |
| `block-fork-sync-pr` | a `gh pr create` that syncs a registered fork with its upstream | auth-gated (fail-open on its own errors) | `FORK_SYNC_PR_OK=1` |
| `read-clamp` | in a chief-spawned worker (`HIMMEL_CONSOLE_LEG=1`): a whole-file read over `HIMMEL_READ_CLAMP_LINES` lines, or a repeat of an identical Read of an unchanged file | auth-gated (fail-open) | `HIMMEL_READ_CLAMP_OK=1` |
| `guard-bus-store` | a Bash or file write into the himmel-bus store | auth-gated | `BUS_STORE_GUARD_OK=1` |
| `block-subagent-release-operator` | a subagent Bash command that carries both `--decision` and `--words`, or that names both `release` and `operator` and is neither a plain read nor a quoted-heredoc write | auth-gated (fail-closed) | `SUBAGENT_RELEASE_OPERATOR_GUARD_DISABLE=1` |
| `guard-judge-write-scope` | a `judge-ro` subagent call other than one Write of its evidence file | auth-gated (fail-closed) | `JUDGE_WRITE_SCOPE_OK=1` |
| `check-write-hold` | an Edit/Write onto a file another live worker holds in the same working tree (the single-writer barrier; separate worktrees may overlap, except on a claim row that names no tree) | auth-gated (fail-open on its own errors) | `WRITE_HOLD_OK=1` |
| `orchestrator-inline-guard` | a chief session (`HIMMEL_CONSOLE=1` or `HIMMEL_ORCHESTRATOR_GUARD=1`, any model tier; a standalone Opus session is not gated) editing an implementation file directly past the per-PR budget, and any chief fork editing one | auth-gated | `INLINE_IMPL_OK=1` (audited override) / `ORCH_GUARD_DISABLE=1` (kill switch) |
| `guard-worker-context-handoff`, the restore gate | a worker launched with `HIMMEL_WORKER_RESTORE_GATE=1`, after a compaction: every call but the hand-off calls and a Read of its two restore files, until it has read both whole | auth-gated (set by the launcher) | `WORKER_RESTORE_GATE_OK=1` |
| `block-subagent-park` | a subagent backgrounding a Bash call or calling Monitor | workflow fence (default OFF via `.policy.workflowGuards.subagent_park`) | `SUBAGENT_PARK_GUARD_DISABLE=1` |
| `block-t3code-unwatch-open-pr` | `mcp__t3-code__unwatch_pull_request` while the PR is open | auth-gated (fail-open) | `T3CODE_UNWATCH_OK=1` |
| `redirect-webfetch-walled-hosts` (project and *(plugin)*) | a WebFetch of a login-walled host (`x.com`, `instagram.com`, …); the deny names the fetch route | auth-gated | `HIMMEL_WEBFETCH_WALLED_OK=1` |
| `block-worker-askuserquestion` / `guard-worker-wakeup` | AskUserQuestion / ScheduleWakeup in a chief-spawned worker (`HIMMEL_CONSOLE_LEG=1`) | auth-gated (the wakeup half is default OFF via `.policy.workflowGuards.worker_wakeup`) | unset `HIMMEL_CONSOLE_LEG` in the launching shell |
| `guard-agent-model` | an `Agent` dispatch with a blocked model (Fable), a judge dispatch that overrides its frontmatter model, or a spec or plan critic or closure check sent as a judge on any model | auth-gated | an `ESCALATION: <reason>` line in the dispatch prompt |
| `guard-identical-denied-retry` | a third byte-identical Bash command after two refusals of it in the same folder in the session | workflow guard (fail-open) | none: change the command (`himmel-ops:stuck-playbook`) |
| `guard-merge-compound` | `merge-on-green.sh` run in any shape but one bare command | workflow guard (fail-open) | none: run the bare line it prints |
| `guard-pr-check-literal` | a command that names a gate-allowed `scripts/cr` or `scripts/handover` writer and could change what it runs (a write redirect, here-string, `tee`, a shadowed reader) | HARD | none: run the script as its own literal command |
| `block-bank-lift-writes` | an agent write to `~/.himmel/state/usage-lift.json` | HARD | none: the operator's own command |
| `block-himmel-config-writes` | an agent write to `~/.himmel/config.json` (it holds the graphify salus egress opt-in) | HARD (a soft block, not a fence) | none |
| `guard-relay-writes` | a relay worker (`HIMMEL_CONSOLE_RELAY=1`) writing chief state | HARD (fail-closed) | none |
| `mcp-policy` | every `mcp__*` call, classified against `scripts/guardrails/mcp-policy.json` and audited | denies a `destructive` call on a registered server unless `allow_destructive` names it; otherwise warn-only (`observe` mode), and a server set to `enforce` denies | the registry's `mode` and `enforce_classes` |
| `allow-thread-resolve`, `approval-grant-check` | the audited review-thread resolve call; a call the operator granted over Telegram | not a veto — only ever emits *allow* | — |
| `stop-chief-idle-guard` | Stop: a chief session ending its turn while it still holds its queue lock (once per turn) | workflow guard (fail-open) | release the lock (wrap) or `/chief next` |
| `stop-chief-ask-mirror` | Stop: a finished reply holding `Needs you:`, handed to `ask-mirror.sh` through the stop queue so the ask reaches Telegram | workflow nudge (fail-open) | — |
| `stop-chief-telegram-reply` | Stop: a chief turn that took an operator line, in a `WAKE telegram` block or as a T3 delivery, and got no success line from `chief-route.ts reply`, `ack` or `send-file` after it (once per turn) | workflow nudge (fail-open) | answer through `chief-route.ts reply`, `chief-route.ts ack` (T3) or stop again |
| `block-infra-destroy` *(plugin)* | one-step data destruction: `terraform`/`tofu`/`pulumi destroy`, `kubectl delete`, `helm uninstall`, cloud delete/terminate, SQL `DROP`/`TRUNCATE`/`DELETE FROM`, docker prune, … | auth-gated (fail-closed) | `INFRADESTROYOK=1` |
| `block-worker-write-fence` *(plugin)* | a dispatched worker (`HIMMEL_WORKER=1`) naming the hook-integrity pin directory, or repointing `origin/<default branch>` | auth-gated | `HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1` |
| `block-lesson-enforcement-writes` *(plugin)* | in a lesson-loop worker (`HIMMEL_LESSON_LOOP=1`), a write to an enforcement path | HARD | none |
| `guard-subagent-model` *(plugin)* | an `Agent` dispatch with no `model`, or a Haiku `model` on a type that keeps the Agent tool (general-purpose, claude, untyped, or an agent definition that leaves Agent available) | auth-gated | `SUBAGENT_MODEL_OK=1` |
| `guard-retask-channel` *(plugin)* | an `Agent` or T3 `delegate_task` call whose brief has no RETASK block with a valid token, or carries a nonce this session already used | auth-gated | `RETASK_GUARD_OK=1` |
| `guard-chief-foreground` *(plugin)* | a chief running a long chief-kit script in the foreground, or detached (`&`, `coproc`, `nohup`, `setsid`, `systemd-run`) even in the background | auth-gated | `CHIEF_FG_OK=1` |
| `guard-chief-kill` *(plugin)* | a chief running a command that can end a live claude session: `kill` of a pid with a live claude under it, a target it cannot read, `pkill`, `killall`, `snice`, `fuser` or a `kill-*`/`terminate-*` verb, or any command that only mentions the word `kill` | auth-gated | `CHIEF_KILL_OK=1` |
| `guard-judge-writes` *(plugin)* | a judge session (`HIMMEL_CONSOLE_JUDGE=1`) making an outward or mutating call | HARD | none: launch without `--judge` |
| `guard-rm-writes` *(plugin)* | a raw write to a release state directory's authority files or to `~/.config/himmel/release/` | HARD | none: the Jira CLI's `release` op is the writer |
| `block-busy-loop` *(plugin)* | a sleepless `while`/`until … do :; done` loop, a python or node spin loop, `taskset`/`numactl`/`stress`/`stress-ng`, `yes` or `dd` into `/dev/null`, or an untracked script file the command runs that holds one of them | auth-gated | `BUSY_LOOP_BYPASS=1` |
| `block-vault-sweep` *(plugin)* | opt-in (`HIMMEL_VAULT_SWEEP_DENY=1`): the first hand sweep of the notes in a session | auth-gated | `HIMMEL_VAULT_SWEEP_BYPASS=1` |
| `peer-taint-gate` *(plugin)* | a session in its scope (`peer_taint_scope`, default himmel only; a peer desk always) that read peer text or runs as a peer desk: every call but the two peer-bridge shapes; any session in its scope: a call naming the bridge state or key dir | HARD | none |
| `inject-minerva-critic` *(plugin)* | a brainstorming, writing-plans or grilling Skill call made without `/minerva` | warn-only (injects context) | `MINERVA_HOOK_DISABLE=1` |

### Workflow-guard switches

`.policy.workflowGuards` in `~/.himmel/config.json` (`$HIMMEL_CONFIG_DIR/config.json` when set) turns optional workflow guards on or off. Values are JSON booleans only; a string such as `"true"` is ignored.

```json
{"policy": {"workflowGuards": {"worktree_ceiling": true}}}
```

| Key | What `true` enforces |
|---|---|
| `antigravity_orchestration` | the Antigravity adapter's denials of `schedule`, `swarm`, `run_workflow`, `define_subagent`, `manage_subagents`, `manage_task` `send_input` and write-capable `invoke_subagent`, in Himmel workspaces only (`Workspace: branch` checkout containment stays active in Himmel even when `false`) |
| `chief_dispatch` | `guard-chief-dispatch` |
| `implementor_lane_steering` | the lane-steering part of `guard-implementor-dispatch` |
| `subagent_park` | `block-subagent-park` |
| `worker_wakeup` | `guard-worker-wakeup` |
| `rogue_claude_schedule` | `block-rogue-claude-schedule` |
| `rogue_codex_exec` | the raw `codex exec` chokepoint refusal |
| `worktree_ceiling` | the worktree ceiling |

All eight default to OFF. An unlisted key is ON. A guard that cannot load `scripts/lib/workflow-guards.sh` enforces. A config file that cannot be parsed leaves every key at its default. `bash scripts/lib/workflow-guards.sh status` prints the effective state.

The switches never touch the security fences: patient-data egress, the peer-taint gate, secret reads, the usage-quota cap, merge approval, and the refusal of Codex flags that widen the sandbox, config, profile, hooks or workspace. That last one reads shell text in sessions without the Codex shim, so a flag built at run time gets past it.

### 3.3 Merge & publish gates

| Gate | Class | How it is satisfied |
|---|---|---|
| Session merge gate (`block-unresolved-cr-merge`) | auth-gated | CI green + zero unresolved review threads on the head SHA (`scripts/hooks/block-unresolved-cr-merge.sh`). Branch protection is also active on `main`: required status checks (not strict), `enforce_admins`, and — via the separate `protect-main` ruleset rather than classic branch protection — squash-only merges, resolved review threads, no force-push and no deletion. Neither requires an approving review; code-owner review of outside PRs is enforced by the required `codeowner-review-gate` check. So this hook is one gate among several, not the whole gate. As a session hook it gates merges issued *inside a Claude session*; an operator merging from a bare terminal or the GitHub UI is outside its reach — by design, since the operator is the authority it protects. It also fails **open** on degraded evaluation (missing `jq`, unparseable hook input) — a guardrail layered on top of forge-side branch protection, not a replacement for it |
| Armed auto-merge (`scripts/handover/merge-on-green.sh`) | auth-gated, opt-in | `ARMAUTOMERGE` truthy **and** all of: same repo, PR base == default branch, `check-ci.sh` exit 0, audit log writable, merge pinned to the certified head SHA (`--match-head-commit`), MERGED state confirmed by polling — **and** a repo test satisfied either way: the repo is verified PRIVATE, **or** it is the ONE configured public origin (`HIMMEL_PUBLIC_ORIGIN_NWO`, a fixed literal in the script) and a live read shows branch protection on the base branch with BOTH `enforce_admins` enabled and a non-empty required-status-checks list — or, per `HIMMEL_PROTECTION_SOURCE` (also a fixed literal in the script: `classic`, `ruleset`, `either` default, `both`), an active ruleset with required checks and NO bypass actor. Any other public repo, and a protection read that is missing, empty or unreadable, refuse (exit 12). Base, privacy **and** protection are each re-verified fresh immediately pre-merge, never reused from the first pass. `merge-on-green.sh` exits 18 (GitHub-blocked) on a fresh pre-merge `BLOCKED` + `REVIEW_REQUIRED` policy read after green checks, an explicit GitHub base-branch policy / required-check / ruleset rejection at merge time, or `check-ci.sh` exit 5 (a required check never reported, or the required set is unreadable) — once, with one operator DM per (repo, PR, head) and no poll or retry, except one wait and one retry at the same head when a required check restarted at the merge call (exit 17 is the policy refusal: the chief-GO gate, which asks every caller for a GO file on a himmel change, a GO whose carry record does not hold, or a solo-mode refusal when `himmel.mergeMode` is set); if a repo's rules require a review no automation identity can supply, the merge is a human admin action; `protect-main` on this repo requires no approving review |
| Public merge (`scripts/merge-public-on-green.sh`, via Telegram `/mergepub`) | HARD human-authorization | operator-typed, non-forwarded `/mergepub <pr> <sha12>`; SHA must prefix-match the live head at read *and* fresh pre-merge re-verify; `check-ci.sh` exit 0 is the only pass; the script refuses outright if `CLAUDECODE` is set (i.e. if any agent tries to run it) |
| `check-ci.sh` (the watcher those gates call) | mechanism, not a veto | exit 0 = green + threads resolved + no changes-requested; 1 = red; 2 = cannot evaluate; 64 = usage error, no gate ran; 3 = unresolved threads / changes requested, or an outside-diff CodeRabbit body finding with no disposition at the head; 5 = a required check (rulesets ∪ classic protection) never reported within `--grace`, or the required set is unreadable — fail-fast with one operator DM, never waited on; 6 = every gate above passed but GitHub's own `mergeStateStatus` refuses the merge (`BLOCKED`, `BEHIND`, `DIRTY` or `DRAFT`); 7 = only under `CHECK_CI_DISTINCT_DEADLINE=1`, checks still pending at the `--max-wait` deadline (otherwise exit 2); 4 = not emitted (CodeRabbit is best effort and its absence prints a NOTE, never a failure) |

**`check-ci.sh` API cost.** Many workers waiting on CI drain one shared
GitHub quota (5,000/h REST core, 5,000/h GraphQL — `gh pr checks` is GraphQL), so
the wait is cheap by construction: the first caller in a TTL window fetches a PR's
checks and every other caller reads that snapshot from a shared cache (a `cancel`
bucket is neither red nor pending, as in gh; an unknown bucket is pending); the poll
interval backs off while the rollup is unchanged. **PR polling is REST-first:** latest check runs and combined commit statuses are read by head
SHA with `If-None-Match`; ETags and validated payloads live beside the cached
rows. Unchanged responses return `304` without spending primary rate quota.
GraphQL supplies review/head/base metadata and the required-check producer gate,
and is the fallback when REST cannot answer (including sets over 100 rows).
A low core budget switches the rollup to GraphQL, and a low GraphQL budget keeps
it on REST; a snapshot rotates at most once. Before using GraphQL, the existing
zero-point header probe verifies its true remaining budget (`rate_limit` can
misreport it); successful REST polling needs no GraphQL probe. Unreadable responses from both APIs
fail closed (exit `2`). When both budgets are low, the existing bounded reset wait
applies. Startup head/base/review/URL fields share one query; post-watch review
and head verification stay fresh. All knobs are environment variables (set them
in `.env` or the launching shell):

| Knob | Default | Meaning |
|---|---|---|
| `CHECK_CI_CACHE` | `1` | `0` = no cache: gh's own `--watch` and two gh calls per probe (one finds non-gating rows) |
| `CHECK_CI_CACHE_DIR` | `$HOME/.himmel/state/ci-cache` | shared cache dir; point every caller at one dir (per user) |
| `CHECK_CI_CACHE_TTL` | `120` | seconds a snapshot serves poll-grade reads |
| `CHECK_CI_DECIDE_TTL` | `5` | max age of the snapshot a terminal verdict (green/red confirm, required-check gate) may rest on |
| `CHECK_CI_WATCH_INTERVAL` / `CHECK_CI_WATCH_INTERVAL_MAX` | `30` / `120` | poll-interval floor / ceiling; doubles while the rollup is unchanged, resets on a change |
| `CHECK_CI_LOW_CORE_FACTOR` | `6` | check-ci multiplies its poll sleeps and `CR_FIRST_EVERY` by this while every live REST `core` row in quota.tsv is under `GHQ_SCAN_FLOOR`. At the start check-ci also waits for the REST core reset when every token (`read`, `read2`, `main`) is under `GHQ_SCAN_FLOOR`, as it already does for GraphQL, and after a refusal or a `QUOTA-PAUSE` it waits on main alone (a read that ends on main, such as the classic protection endpoint, needs it); a reset beyond `--max-wait` is exit 2 |
| `CHECK_CI_API_FLOOR` | `300` | rotate PR rollup reads to the other API when the preferred bucket has fewer calls remaining; wait only when both are low. Run mode still waits on core. `0` disables preemptive budget reads. Waits are bounded by `--max-wait` |
| `CHECK_CI_LOCK_WAIT` | `30` | seconds a caller waits for the fetching peer before fetching itself |
| `GH_PR_SNAPSHOT_LOCK_WAIT` | `30` | seconds the PR snapshot waits for a held repository lock before failing closed (never fetches without the lock, never steals it); `0` tries once; a non-integer or 4+ digits reads as `30` |
| `GH_BUDGET_JITTER_MAX` | (existing) | random seconds added to a budget wait so callers do not wake in lock-step |
| `GH_READ_TIMEOUT` | `120` | seconds one read through `scripts/lib/gh-read.sh` may take before it exits 124; `0` = no bound. A timed-out read is not retried on the main token |
| `GH_READ_REFUSED_FILE` | (unset) | a read that finally fails on a rate limit or a timeout appends `<main\|read> <graphql\|core> rate-limit\|stall` here, so a caller can tell a refusal from a real answer |
| `GH_READ_NO_MAIN_FALLBACK` | (unset) | `1` = a rate-limited read is not retried on the main token or on a read token of its account (scans); a bad, missing or 404 read token still falls back |
| `GH_READ_OFF` | (unset) | `1` = every read fails at once with exit 124 and a stall row; writes are untouched |
| `HIMMEL_QUOTA_DIR` | `$HOME/.himmel/state/quota` | where `scripts/lib/gh-quota.sh` keeps `quota.tsv` (one row per token and bucket), `accounts.tsv` (whose account a token is) and `blocked/` markers. `quiet-run.sh suite` points it at a scratch dir unless you set it |
| `GHQ_SCAN_FLOOR` | `500` | a scan pauses when the bucket it would spend has fewer points left, and prints one `QUOTA-PAUSE` line. The bucket is the read token's when the scan's reads ride it (`ghq_routes`, below) and a read token is configured, else main's. It is also the floor the GraphQL budget wait of a gate (check-ci, clear-review-marker) and chief-wait's quota-back test use |
| `GH_BUDGET_FLOOR` | unset | overrides `GHQ_SCAN_FLOOR` for the GraphQL bucket only, for scans, gate waits and chief-wait's quota-back test. Unset, the GraphQL floor is `GHQ_SCAN_FLOOR` (500; gate waits used 200 before) |
| `GHQ_PROBE_TIMEOUT` | `10` | seconds one quota probe may take; a timed-out probe pauses scans with a `GH-STALL` line |
| `GHQ_GH_CMD` | `gh` | the gh the quota probes run (a test seam) |
| `GHQ_REPO` | (the `origin` remote) | the `owner/name` a `blocked/` marker records |
| `READY_CHECK_DEADLINE` | `450` | seconds `scripts/handover/chief-kit/ready-check.sh` may run in all before it is cut (exit 2, nothing judged); `0` = no bound. A GitHub read that reaches `GH_READ_TIMEOUT` ends the run at once with a `GH-STALL` line. The chief waiter gives its own read-only run `150`. `0` turns off the limit, not the stop at a timed-out read. In a run that the chief waiter relays, the time left in the relay is the limit when it is shorter |
| `GO_DEADLINE` | `570` | seconds `scripts/handover/chief-kit/go.sh` may run in all before it is cut; `0` = no bound. A cut before the GO file is written exits 11 (no GO); a cut after it exits 0 and the GO stands. Only a refused or timed-out read leaves a quota marker, not the cut. In a run that the chief waiter relays, the time left in the relay is the limit when it is shorter |
| `CR_DISPOSITION_GH_TIMEOUT` | `60` | seconds `cr-disposition.sh` waits for its head-branch read; a timeout exits 2 with a `GH-STALL` line and (on `check`) a quota marker; `0` = no bound |
| `CHIEF_WAIT_READY_CI_TIMEOUT` | `30` | seconds the chief waiter's one CI read for a READY may take (`gh pr checks` on the read token through `gh-read.sh`); a timeout reads `ci=PENDING` |
| `CHIEF_WAIT_PAUSED_REPROBE_SEC` | `300` | seconds the chief waiter waits before it probes a paused pool again (one the dispatcher answered with `# quota-pause` / `# gh-stall`, or one its outer timeout killed), so a stalled dispatcher cannot block every sample; it also bounds the age of the kept stale rows (`<inbox>.wait.ghpausedrows`) that may still wake |
| `CHIEF_WAIT_DISPOSITION_TIMEOUT` | `90` | seconds the chief waiter's `cr-disposition.sh check` for a READY may take; a cut is a stall, and the second stalled sample wakes `disposition=STALLED` |
| `NEXT_DISPATCH_DEADLINE` | `400` | seconds `scripts/handover/chief-kit/next-dispatchable.sh` may run in all; a cut prints the `# gh-stall` line, then the `stale-gh` rows when the stale pass runs; `0` = no bound; the chief waiter passes each pool probe a value below its probe bound, capped by a smaller non-zero value in its environment; under `--why-ticket` a cut prints `UNKNOWN <KEY>: timed out after <n>s` and exits 3 |
| `NEXT_DISPATCH_STALE_BUDGET` | `40` | seconds of the deadline kept for the stale pass, the mirror-only run after a GitHub pause; the budget used is `min(value, max(1, deadline / 2))`, the GitHub pass is cut at the deadline minus it, and the pass is skipped with less than `min(5, budget)` seconds left; `0` = no stale pass (the one pause line, as before); at a deadline of 11 s or less the stale pass runs only when the GitHub pass ends with no overshoot, which covers a waiter probe bound of 8 s (deadline 4) |
| `NEXT_DISPATCH_PR_SNAPSHOT` | `~/.himmel/state/next-dispatchable/open-prs.json` | the open-PR list a listing run writes and only the stale pass reads, for ownership and file overlap; `off` disables it; off too when `NEXT_DISPATCH_GH_CMD` is set and this is not |
| `NEXT_DISPATCH_PR_SNAPSHOT_MAX_AGE` | `1800` | seconds the open-PR snapshot stays usable by the stale pass; older, future-dated or unreadable reads as none (`prs=none`) |
| `NEXT_DISPATCH_GH_TIMEOUT` | (unset) | seconds that replace every gh read bound in the dispatcher (60 or 120) and its classifier's 300 (a test seam) |

The cache is a head-bound file per PR: a snapshot is used only for the head SHA
the run bound at start, so a push never reads a stale-head green. `scripts/ci/api-budget.sh`
prints the live budget as one read-only line (`gh-api: remaining=R/5000 reset=HH:MMZ graphql=G/5000`).
`ghq_routes` in `scripts/lib/gh-quota.sh` is the one table of the callers whose reads ride the read token
(`read,main`): `ready-check`, `check-ci`, `go`, `tick`, `ready-go`, `shepherd`, `cr-disposition`,
`next-dispatchable` and `ticket-status`; every other caller is `main`. A scan gates on the token its
reads ride (`ghq_scan_token`), and a `blocked/` marker records the caller's routes.
`scripts/measurements/gh-graphql-callers.sh` is a read-only measurement that prints an estimate of GraphQL points per hour by calling script (1 point per call), with `watch` (samples the live fleet, changes nothing), `run` (one command under a counting shim) and `report` modes.
`scripts/measurements/gh-core-per-token.sh` is the free per-token counterpart: `sample` and `loop` write `rate_limit` for the main and the read token to a log (every 5 minutes by default), and `report` prints core calls an hour per token for any window (`--from`, `--to`), leaving out an interval that crosses a reset.
Never run your own `gh pr checks` poll loop — that is the spend this replaces;
call `scripts/check-ci.sh` once, bounded by `--max-wait`. Run a long wait with
`run_in_background`: its completion notification carries the exit code.

**Workflow/job wait.** Run the same entrypoint:

```bash
bash scripts/check-ci.sh --run 123456 --max-wait 900
bash scripts/check-ci.sh --run 123456 --job 'shell-unit (1)' --max-wait 900
```

`--job` matches an exact job name (including a matrix suffix). Without it,
success requires the workflow and its jobs to finish; with it, only matching
jobs must finish. A failure exits immediately, even while other jobs run.
This mode is **not a PR merge certification**: no review-thread or merge gates,
no `--settle`. Exit `0` means success (whole-run mode also accepts neutral/skipped),
`1` means failed/cancelled (the job and `gh run view <id> --log-failed` command
are printed), and `2` means an unreadable/unknown response, a missing job in a
completed run, a skipped/neutral selected job, or a deadline. A skipped selected
job is not evidence of success: it may have been skipped because a dependency failed.
A pending deadline prints `DEADLINE-PENDING`; `CHECK_CI_DISTINCT_DEADLINE=1`
changes only that verdict to `7`. `--max-wait` defaults to `900`; `0` is unbounded.
Bounded reads require GNU `timeout`/`gtimeout` (macOS: `brew install coreutils`).

Run mode always uses the shared cache, keyed by repository/host/run id, so a
whole-run caller and a job caller share one fetch per TTL. The same adaptive
backoff and terminal TTL apply. `gh run view` reads REST/core, so the budget
preflight uses **core**, not GraphQL. Bounded reads use a hard kill at the deadline,
without a two-second termination grace.
The heartbeat defaults to a per-process `run-*.rows.<pid>.wait` file under
`CHECK_CI_CACHE_DIR`; override it with `CHECK_CI_RUN_HEARTBEAT=<path>` (parent
must exist). It uses chief-wait's `hb=<epoch> pid=<pid> key=<run> tick=<ok|fail|->
state=<sampling|waiting|exited> [exit=<code>]` shape. A dead process leaving a
waiting/sampling heartbeat is not success. Do not wrap this command in a poll
loop; run a long wait with `run_in_background`.

## 4. The control surface

### config.json sections

`himmelctl config list` shows every setting with its value and where the value
comes from; `config get`, `config set` and `config reset` work on one path. A
path marked protected is changed only from your own terminal: a command run by
an agent session is refused, and so is one typed behind a `!` prefix. Anything
not under an unprotected path below is protected.

| Path | Protected | Owner | What it holds |
|---|---|---|---|
| `version` | yes | `scripts/himmelctl/lib/luna-config.js` | Schema version of config.json. |
| `luna` | no | `scripts/himmelctl/lib/luna-config.js` | Luna vault path, cadence schedule and PHI declaration. |
| `bridge.enabled` | no | `scripts/himmelctl/bin.js` | Whether the Telegram bridge is enabled. |
| `bridge.envPath` | yes | `scripts/himmelctl/lib/luna-config.js` | Left over from an older install. Nothing reads it. |
| `bridge.whisper` | yes | `scripts/himmelctl/lib/luna-config.js` | Left over from an older install. Nothing reads it. |
| `vm.mode` | no | `scripts/config-ui/vm-config.ts` | Where test VMs run: local, remote or none. |
| `vm.places` | yes | `scripts/lib/vm-places.sh` | Where tests may run, in order; see [test places](setup/vm-mode.md#test-places). |
| `vm.remote` | yes | `scripts/config-ui/vm-config.ts` | SSH target, port and key of the remote VM host. |
| `station.heal` | no | `scripts/observability/station-state-pulse.sh` | Whether the station pulse may heal a station that is behind: `on` (default) or `off`. |
| `jira.sectorField` | no | `scripts/jira/src/commands/sector.ts` | Jira custom field that holds the sector. |
| `jira.sectorAreas` | yes | `scripts/jira/src/commands/sector-areas.ts` | Your own list of areas, once you change the recommended ones. |
| `reports` | no | `scripts/config-ui/report-settings.ts` | Report day zone and shift cut rule. |
| `overlays.lanes` | no | `scripts/lanes/resolve.mjs` | Account-level lane overrides. |
| `overlays.critics` | yes | `scripts/cr/critics-config.sh` | Account-level review critic overrides. |
| `policy` | yes | `scripts/lib/load-dotenv.sh` | Gate policy scalars. |
| `policy.FUNDED_MAX_PCT_CODEX` | yes | `scripts/lanes/funded-max-pct.mjs` | Used percent at which the Codex bank counts as spent, 1 to 100. |
| `policy.guards` | yes | `scripts/lib/policy.mjs` | Mode of each registered guard. |
| `policy.limits` | yes | `scripts/lib/policy.mjs` | Numeric policy limits. |
| `policy.workflowGuards` | yes | `scripts/lib/policy.mjs` | Optional workflow guards, on or off. |
| `policy.peer_taint_scope` | yes | `scripts/hooks/peer-taint-gate.sh` | Which sessions the peer-taint gate binds. |
| `policy.specSignerPolicy` | yes | `scripts/lib/policy.mjs` | Who signs routine specs. |
| `features` | yes | `scripts/lib/policy.mjs` | Operator feature switches. |
| `t3` | yes | `scripts/hooks/guard-t3-thread-tools.sh` | T3 Code instance settings. |
| `egress` | yes | `scripts/guardrails/egress-matrix-eval.mjs` | Egress consents and endpoints. |
| `egress.openrouter_salus_blocked` | yes | `scripts/lib/salus-model-blocklist.mjs` | Model vendors or models that never see salus content through OpenRouter. |
| `graphify` | yes | `scripts/himmelctl/lib/graph-choices.js` | Graph consents and the station's graph choice. |
| `telegram` | yes | `scripts/telegram/routes.ts` | Telegram chats and routing. |
| `api_lane` | yes | `scripts/api-lane/station-fallback.mjs` | Station owner's API spend grants. |
| `models` | yes | `scripts/lib/supported-models.cjs` | Preferred model per family. |
| `lane_grants` | yes | `scripts/lib/lane-grants.sh` | Capabilities granted to each lane. |
| `lane_grants_origin` | yes | `scripts/lib/lane-grants.sh` | Repository the lane grants are pinned to. |
| `lane_grants_hosts` | yes | `scripts/lib/lane-grants.sh` | Network host lists per lane. |
| `initiative` | no | `scripts/himmelctl/bin.js` | Workflow steps performed proactively. |
| `lanes` | no | `scripts/himmelctl/bin.js` | Lane switches. |
| `commit` | no | `scripts/himmelctl/bin.js` | Commit message rules. |
| `hooks.plugin` | no | `scripts/himmelctl/bin.js` | Plugin hook switches. |
| `handover.root` | no | `scripts/himmelctl/bin.js` | Directory holding handover state. |
| `luna.vaultPath` | no | `scripts/himmelctl/bin.js` | Absolute path of the luna vault. |
| `himmel.repo` | no | `scripts/himmelctl/bin.js` | Absolute path of the himmel checkout. |
| `tracker.teamMode` | no | `scripts/himmelctl/bin.js` | Team mode for the tracker board. |
| `status.operatorView` | no | `scripts/himmelctl/bin.js` | Operator view of the Status page. |
| `jira.testProject` | no | `scripts/himmelctl/bin.js` | Jira project the live tests may write to. |

### 4.1 `.env` — the file-based config

**Which file holds a key.** `.env` is for secrets. Behaviour settings
(`HANDOVER_DIR`, `USER_SLUG`, `CR_PROFILE`, the `HIMMEL_INITIATIVE` family and
the other non-secret keys the tables below mark `himmel.conf`) belong in
`~/.himmel/himmel.conf`; a `himmel.conf.local` beside it overrides them for one
machine. Gate policy (`CR_REQUIRE_CROSS_MODEL`, `CR_FLOOR_FALLBACK`,
`ARMAUTOMERGE`) belongs in `~/.himmel/config.json` under `"policy"`. A
behaviour or policy key still set in `.env` keeps working, with a `DEPRECATED`
notice; `bash scripts/setup/migrate-env.sh --dry-run` previews the move
([what moves, what stays](#the-env-split-what-moves-what-stays-and-a-mismatch)).
Templates: [`himmel.conf.example`](setup/himmel.conf.example) and
[`himmel-config.example.json`](setup/himmel-config.example.json); the full
layer table and who wins:
[config-layers.md](internals/config-layers.md).

[`.env.example`](../.env.example) is the complete, commented per-key map —
copy it to `.env` (gitignored) and fill what you use. Its four
groups describe **how each key reaches code**, which is the #1 trap:

| Group | How it reaches code | Examples |
|---|---|---|
| TOOL-LOADED | a himmel CLI reads `.env` directly (via `scripts/lib/load-dotenv.sh`) — no export needed | `JIRA_*`, `BITBUCKET_*` |
| PROCESS-ENV | scripts read the **live environment**; a value only in `.env` is invisible unless the key is one of the explicitly bridged exceptions listed in the file's header. The bridged behaviour keys (e.g. `HANDOVER_DIR`, `USER_SLUG`, `CR_PROFILE`, the `HIMMEL_INITIATIVE` family) now belong in `himmel.conf`, which the same loader reads before `.env` | `LUNA_VAULT_PATH`, `AFK_*` |
| SESSION-ONLY | per-launch bypasses/opt-ins, inventoried in the file. For **Claude Code hook** bypasses, set in the shell that **launches** `claude` — a per-call prefix never reaches those hooks. The **git-gate** skips listed in the same section (`SKIP_CR`, `PLATFORMS_TESTED_OK`, …) run in your own shell, so a per-command prefix (`SKIP_CR=1 git push`) works and is the preferred, one-push scope | `EDIT_ON_MAIN_OK`, `READ_SECRETS_OK` |
| EXTERNAL-TOOLS | the key lives in the tool's *own* `.env` (hermes: `~/.hermes/.env`, or `$HERMES_HOME/.env`; Telegram bridge: `~/.claude/channels/telegram/.env`) — setting it in the repo `.env` does nothing | `TELEGRAM_BOT_TOKEN` (bridge copy), hermes provider keys |

The loader (`scripts/lib/load-dotenv.sh`) resolves the **primary checkout's**
`.env` even from a worktree, never `source`s the file, and never overrides a
non-empty value already exported in the live environment — so a bridged `.env` value
sits at the *bottom* of the precedence chain: launching shell > project
`settings.json` `env` > user `settings.json` `env` > `himmel.conf.local` >
`himmel.conf` > the `.env` line. `load_policy` skips the live environment for
gate-policy keys: `config.json` `"policy"` > the `.env` line > unset
(`merge-on-green.sh` is the one exception: a set live `ARMAUTOMERGE` wins,
including `0`, `false` or an empty value; only when it is unset does it fall
back to `load_policy`: the `"policy"` value, else the legacy `.env` line. Only
`1`, `true`, `on` or `yes` (any case, surrounding spaces ignored) enables; any
other value refuses).

Minimum config: nothing is strictly required — `USER_SLUG` is recommended
(falls back to slugified `git config user.name`), and the four `JIRA_*` keys
only if you use Jira. Everything else in this section is opt-in.

The tables below organize every operator-meaningful knob by what it controls.
"Set in" uses: `himmel.conf` (`~/.himmel/himmel.conf`; a live-env value
wins), `config.json` `.policy` (`~/.himmel/config.json` under `"policy"`; the
live environment is ignored), `.env` (tool-loaded), `.env` (bridged), `env`
(live environment: export, or `settings.json` `"env"` block), `shell`
(launching shell only), `own .env` (the external tool's file).

`.env` (bridged) marks the exceptions to the PROCESS-ENV trap: the reader is
a script that consumes the **live environment**, but it explicitly bridges
that key from the primary checkout's `.env` via `scripts/lib/load-dotenv.sh`
before reading — so a value sitting only in `.env` IS picked up, while a
live-env value (shell export or `settings.json` `"env"`) still wins. The
bridged set is inventoried in [`.env.example`](../.env.example)'s header, and
each bridged var's own comment there names its bridging reader.

#### The .env split: what moves, what stays, and a mismatch

- **Moves to `~/.himmel/himmel.conf`:** every key the tables below mark
  `himmel.conf`, the Jira site URL `JIRA_BASE_URL` and non-secret identifiers
  (`JIRA_EMAIL`, `JIRA_PROJECT_KEY`, `JIRA_PROJECTS`, `JIRA_CLOUD_ID`) included.
  The URL can also be set in an active station profile; `.local` and non-empty
  process values take precedence. Its legacy `.env` fallback lasts one release.
- **Moves to `~/.himmel/config.json` `.policy`:** `CR_REQUIRE_CROSS_MODEL`,
  `CR_FLOOR_FALLBACK`, `ARMAUTOMERGE`.
- **Stays in `.env`:** the secrets, until the keyring work
  is complete: API tokens, the Telegram keys and
  every key not yet classified as config, plus other tools' keys. Only a
  himmel secret that nothing in the checkout reads moves, to
  `~/.config/secrets/himmel.env`. Never empty `.env`: Jira, Telegram and the
  lanes still read it.
- **On a mismatch:** when `.env` and `~/.himmel` hold different values for a
  key, `scripts/setup/migrate-env.sh` names the key and both files (never the
  values) and asks which to keep, `e` (`.env`) or `h` (`~/.himmel`), then
  checks again. No answer removes nothing from `.env`.

The full key list is in
[config-layers.md](internals/config-layers.md#the-env-split-what-moves-what-stays-and-a-mismatch),
and the migration's steps and prompts are in
[updating.md](setup/updating.md#the-env-split-what-moves-what-stays-and-a-mismatch).

#### `.env` consumer boundaries

Each loader names its keys explicitly. The shared shell
`load_dotenv [--root DIR] KEY...` exports **nothing without a key list**;
existing non-empty shell values still win. For a behaviour key it reads
`himmel.conf.local` and `himmel.conf` before `.env`; gate-policy keys come
through `load_policy`, from `config.json` `"policy"` first. Jira takes the
first non-empty value (an exported empty string does not win); Bitbucket keeps
nullish precedence (an exported empty string wins). Python credential readers
keep live values and disable dotenv interpolation. These boundaries govern
what a file adds, not credentials the launching shell already exported.

**Bun limitation:** Bun can auto-load the working directory's `.env` before
any explicit reader runs. These consumer allowlists cannot prevent that
runtime-level import. Auditing Bun launch sites and passing `--no-env-file`
is tracked separately as a planned follow-up, outside this change. No Bun launch
sites are changed here.

| Consumer | Keys loaded from its file |
|---|---|
| Jira / Confluence (`scripts/jira/src/client.ts`) | `JIRA_BASE_URL`, `JIRA_EMAIL`, `JIRA_API_TOKEN`, `JIRA_PROJECT_KEY`, `JIRA_SEVERITY_FIELD`, `JIRA_BOARD_ID`, `CONFLUENCE_EMAIL`, `CONFLUENCE_API_TOKEN` |
| Bitbucket (`scripts/bitbucket/src/env.ts`) | `BITBUCKET_EMAIL`, `BITBUCKET_API_TOKEN`, `BITBUCKET_WORKSPACE`, `BITBUCKET_REPO_SLUG` |
| DeepSeek launcher | `DEEPSEEK_API_KEY` |
| OpenRouter launcher, `lanes/openrouter-cost.sh` | `OPENROUTER_API_KEY` |
| CR policy readers | `CR_PROFILE`, `CR_REQUIRE_CROSS_MODEL`, `CR_FLOOR_FALLBACK`, `HIMMEL_DOC_FRESHNESS` as required by each reader; `pr-check-env.sh` permits only those plus `CR_CLAUDE_AGENTS` |
| Handover tools, graph cadence, graphify fence, Hermes egress, overnight report, config-ui fleet/workers, statusline, lane-cost rows | `HANDOVER_DIR`; hop, worker-timeline and worker-relaunch additionally `USER_SLUG`; chief additionally `JIRA_PROJECT_KEY` |
| GO gate, user-slug setup probe | `USER_SLUG` (GO gate separately reads `HANDOVER_DIR`) |
| Chief ready-check | `TICKET_ID_PATTERN`, `JIRA_PROJECT_KEY` |
| Commit-message hook | `TICKET_ID_REQUIRED`, `TICKET_ID_PATTERN`, `TICKET_ID_EXEMPT_AUTHORS`, `JIRA_PROJECT_KEY`, `TRACKER` |
| Session injection hooks | Initiative: `HIMMEL_INITIATIVE`, `HIMMEL_AFK`, `HIMMEL_INITIATIVE_AFK`; freshness: `HIMMEL_DOC_FRESHNESS`; position: `HIMMEL_WHERE_ARE_WE`, `HIMMEL_WHERE_ARE_WE_STALE_HOURS`; worktree nudge: `HIMMEL_WORKTREE_NUDGE` |
| Bank preflight | `HIMMEL_FLEET_CAP` (default 4): gate policy, set by hand in `~/.himmel/config.json` `.policy.HIMMEL_FLEET_CAP`. An exported or launcher-line value is ignored; a legacy `.env` line still applies, with a `DEPRECATED` notice. The config UI shows it read-only |
| Worktree creators, T3 and Agent worktree launches, worktree sweep | `HIMMEL_WORKTREE_CEILING` (default 100) and `HIMMEL_WORKTREE_ALARM` (default 70). Himmel reads the `.policy` section of `~/.himmel/config.json` first, then the environment variable, then the default. With `.policy.workflowGuards.worktree_ceiling: true` (default OFF), Himmel refuses to create a worktree once the live worktrees under `.claude/worktrees` and `~/.t3/worktrees` reach the ceiling. This holds for a Claude worker, a T3 launch, and a `delegate_task` or `Agent` call with worktree isolation. The config UI shows both limits and the live count, read-only. `himmel-doctor` reports them too |
| Daily doctor and hourly state chores (worktree clean-up) | `DOCTORCAD_WORKTREE_PRUNE` (default on). To stop both jobs from removing worktrees on one computer, set `"DOCTORCAD_WORKTREE_PRUNE": "off"` by hand in the `.policy` section of `~/.himmel/config.json`; arming a job again does not change it. `off` in the environment stops one run. The environment cannot turn the clean-up back on against the file, and a file that cannot be read stops the clean-up |
| Updater | `HIMMEL_UPDATE_AUTOSTASH`, `LUNA_VAULT_PATH` |
| Telegram bridge (`poller.ts`, dedicated bridge file) | `TELEGRAM_BOT_TOKEN`, `TELEGRAM_AUTO_ACTIONS`, `TELEGRAM_MONITOR_BOT_TOKEN`, `TELEGRAM_MONITOR_CHAT_ID` (only actions allow a process-env override) |
| Telegram session-status / luna-sync-alert (dedicated bridge file) | `TELEGRAM_BOT_TOKEN`; the session hooks name no chat, the router picks it. They send only while the monitoring chat is configured (`TELEGRAM_MONITOR_CHAT_ID`); `HIMMEL_SESSION_STATUS=0`, or a `TELEGRAM_GROUP_CHAT_ID` set empty, turns them off |
| Jira-nudge hook | `HIMMEL_JIRA_NUDGE`, `HIMMEL_INITIATIVE`, `HIMMEL_INITIATIVE_AFK`, `HIMMEL_AFK`, `JIRA_PROJECT_KEY` |
| Upstream watcher | none: it sends through the bridge router |
| Alibaba quota probe | `ALIBABA_QUOTA_AK`, `ALIBABA_QUOTA_SK`, `ALIBABA_QUOTA_PROM_URL`, `ALIBABA_QUOTA_GRANTS` |
| Alibaba monitoring-key setup | `ALIBABA_QUOTA_AK`, `ALIBABA_QUOTA_SK` (in-process lookup, not blanket export) |
| VM SDK | The selected VM's registry `pass_env`, and `user_env` only without a literal user; station entries load none |
| Cloud-init / Ubuntu provisioner | `ubuntu_vm_user`, `ubuntu_vm_pass` |
| VM after-report | `himmel_github_token_vm` |
| VM SDK clone (`vmsdk.py <vm> clone`) | `himmel_github_token_vm`, else `himmel_github_token_vm2` (first present wins) |
| Read-only `gh` calls (every read under `scripts/handover/` whose answer does not depend on the caller, as F0 in `test-gh-read.sh` fences it, plus check-ci and the review rounds; the dispatcher, ticket-status, `merge-rows-effective.py` and the chief waiter's CI and PR watch reads are among them) | `himmel_github_token_vm2` then `himmel_github_token_vm` (read-only tokens, loaded per call by `scripts/lib/gh-read.sh`; quota.tsv names them `read` and `read2`). GitHub counts per account: a token of another account than the main token's goes first, the one with more left in the read's bucket before the other; a token on the main token's account, or of an unknown account, comes after them. While the main token's own account is unknown, the read tokens are asked in turn, also by a scan. The account of each token is asked once and kept in `accounts.tsv` beside quota.tsv, under a fingerprint of the token. A REST-core read skips a token whose `core` row is under `GHQ_SCAN_FLOOR` with its reset still ahead, a GraphQL read one whose `graphql` row is at 0, and a refused read passes to the next token. Main is the last resort, and neither main nor a read token of its account is asked while main's own `core` row is under the floor: the read exits 75 with a `QUOTA-PAUSE github core token=main` line and calls nothing. With no read token configured a read still goes to main. Scans (the dispatcher, the tick scans, the chief waiter's PR watch) do not fall back to main on a rate-limited read token: they set `GH_READ_NO_MAIN_FALLBACK=1` per call (decision 783 Q4). Such a scan exits 75 with a `QUOTA-PAUSE` line and calls nothing when every token it may use is set aside, for GraphQL as for REST. A read marked `gh-main-ok:` (its answer depends on the caller's permissions) stays on the main token |
| Google Health pull cadence | `GOOGLE_HEALTH_REFRESH_TOKEN` |
| Chat-note enrichment / graphmap provider selection | Only the selected provider's named key (`DEEPSEEK_API_KEY`, `OPENAI_API_KEY`, `ZAI_API_KEY`, or `ANTHROPIC_API_KEY` for chat-note enrichment) |
| Fetch-health probe lookup | `BITBUCKET_EMAIL`, `BITBUCKET_API_TOKEN`, `FIRECRAWL_API_KEY`, `FIRECRAWL_BASE_URL`, `HIMMEL_FETCH_HEALTH_STATE`, `HIMMEL_FIRECRAWL_LEDGER`, `HIMMEL_IG_PROBE_CACHE`, `HIMMEL_IG_PROBE_TTL_S`, `IG_SCRAPLING_PYTHON`, `X_SCRAPLING_PYTHON`, `YT_SCRAPLING_PYTHON`, and the explicit `FETCH_HEALTH_REDDIT_URL`, `FETCH_HEALTH_FXTWITTER_URL`, `FETCH_HEALTH_INSTAGRAM_EMBED_URL`, `FETCH_HEALTH_INSTAGRAM_MEDIA_URL`, `FETCH_HEALTH_X_MEDIA_URL`, `FETCH_HEALTH_YOUTUBE_URL`, `FETCH_HEALTH_JINA_URL` overrides; file-derived config is not passed wholesale to children |
| himmelctl privileged installer | `HIMMELCTL_SUDO_PASSWORD` (stdin only, never exported) |

Config-ui and himmelctl configuration/redaction readers intentionally inspect
all entries **without exporting them**: filtering the redactor would expose
otherwise unknown secret values in child output. The doctor's dotenv-allowlist check
warns on recognized blanket loaders or empty shell allowlists and lists unused
key **names** at INFO severity, never values. Its source-pattern inventory is
an advisory, not an interpreter: a new loader syntax needs a matching audit
rule. An unused name can be intentional; `TEST_ANTHROPIC_API_KEY` is reserved
for the future API lane and is not exported by these loaders.

**Identity, handover, Jira & forge**

| Knob | Default | Set in | Read by |
|---|---|---|---|
| `USER_SLUG` | slugified `git user.name` | `himmel.conf` | handover bucket + worktree naming (`scripts/lib/user-slug.sh`) |
| `HANDOVER_DIR` | inline `<repo>/handovers/` | `himmel.conf` | `scripts/lib/handover-path.sh` — external handover state repo (Mode B) |
| `HANDOVER_DIRECT_MAIN` / `HANDOVER_PR_AUTO` / `HANDOVER_PR_BASE` | branched-PR flow ON | env | handover PR flow (`.claude/commands/handover-pr-open.md`) |
| `JIRA_BASE_URL` | — | `himmel.conf` (or active station profile / `.local`; `.env` fallback for one release) | the Jira / Confluence CLI's destination; only set operator-trusted URLs, since requests send credentials there |
| `JIRA_API_TOKEN` | — | OS keyring or legacy `.env` | the Jira CLI (`scripts/jira/`); with the URL and two identifiers below, these four are all it needs — no cloud ID |
| `JIRA_EMAIL` / `JIRA_PROJECT_KEY` | — | `himmel.conf` | the Jira CLI's non-secret identifiers |
| `JIRA_PROJECTS`, `JIRA_CLOUD_ID` | optional | `himmel.conf` | Jira CLI extras; `JIRA_CLOUD_ID` only for the optional Atlassian MCP |
| `JIRA_BOARD_ID`, `JIRA_SEVERITY_FIELD` | optional | `.env` | Jira CLI extras |
| `BITBUCKET_EMAIL` / `BITBUCKET_API_TOKEN` | optional | `.env` | Bitbucket forge CLI (`scripts/bitbucket/`) |
| `CONFLUENCE_EMAIL` / `CONFLUENCE_API_TOKEN` | falls back to `JIRA_*` | `.env` | Confluence ops in the Jira CLI |
| `ORGANIZATION_ID` | legacy — **no active reader** (self-flagged in the file) | `.env` | nothing in-repo |

#### Tracker and forge

Which ticket tracker and which code forge a repo uses. One resolver owns the
answer, `scripts/lib/project-mode.sh` (JS twin `project-mode.mjs`); every
reader asks it rather than testing `JIRA_PROJECT_KEY` or the origin host
itself. Precedence per key: the env var, then the repo's git config, then
detection. `bash scripts/setup.sh` asks for both and writes the git config (an
existing value is the default; Enter keeps it). `himmel-doctor`'s project-mode row
and the config UI's Health page show the resolved pair.

| Knob | Default | Set in | Effect |
|---|---|---|---|
| `TRACKER=jira\|local\|none` | detected: `jira` when `JIRA_PROJECT_KEY` is set, else `local` | env | the tracker for this run; beats `himmel.tracker`. `jira` without `JIRA_PROJECT_KEY` is refused |
| `FORGE=github\|bitbucket\|local-git\|none` | detected from the origin host: `github.com` → `github`, `bitbucket.org` → `bitbucket`, any other origin (or none) inside a work tree → `local-git`, outside one → `none` | env | the forge for this run; beats `himmel.forge`. `local-git` on a github.com / bitbucket.org origin is refused |
| `himmel.tracker` | unset (detected) | `git config` (per repo) | the persistent `TRACKER` choice: `jira`, `local` or `none` |
| `himmel.forge` | unset (detected) | `git config` (per repo) | the persistent `FORGE` choice: `github`, `bitbucket` or `local-git` (`none` is env-only) |
| `himmel.trackerPrefix` | `LOCAL` | `git config` (per repo) | the ID prefix for `tracker=local` (`LOCAL-12`); an uppercase letter, then `A-Z`/`0-9`. `#N` is always accepted too |
| `himmel.localCheck` | unset — **no default** | `git config` (per repo) | planned for WP5a (no reader ships yet): the test command run at a head for `forge=local-git`. Unset, the local check refuses and READY is impossible |

To clear a choice back to detection: `git config --unset himmel.tracker` (or
`himmel.forge`).

**`tracker=none` and CI.** With no tracker the resolver prints
`TICKET_ID_REQUIRED=0`, so commits need no ticket ID. Forcing it back on
(`TICKET_ID_REQUIRED=1` with `tracker=none` and no `TICKET_ID_PATTERN`) is a
contradiction: there is no pattern to require, so the commit-message gate
refuses it with rc 2 and names both settings. himmel's own workflows pin it:
`.github/workflows/ci.yml` and `.github/workflows/pr-title-lint.yml` each set
`TICKET_ID_REQUIRED: '1'`. An adopter on `tracker=none` edits those two lines
to `'0'`, or the CI range gate and the PR-title lint refuse every commit and
title.

**Review & merge (the automated review loop)**

| Knob | Default | Set in | Effect |
|---|---|---|---|
| `CR_PROFILE` | unset (see Effect) | `himmel.conf` | which critic tier `/pr-check` runs. `none` = claude-only, panel skipped — the guaranteed no-external-spend setting. Unset → tier `free`, which (with no free critic row in `scripts/cr/critics.json` today) falls back to the paid codex anchor *where that lane is configured*. A lane without its key/CLI can't run and fails open — open onto the **mandatory claude-only floor**, never onto "no review": when every cross-model critic is absent or produced nothing, `/pr-check` performs the full diff review itself and the gate still requires that recorded review to clear (`scripts/cr/critic-panel.sh` exit contract — all critics failed → caller falls back claude-only; the backstop + hatch invariants live in `.claude/commands/pr-check.md` step 3.5). So "no codex" = a Claude self-review, not zero CR. The fail-open is for **absent** lanes only — a lane that *ran* and errored records `unavailable`, and if that failed attempt is the sole evidence at the HEAD the gate stays closed (`scripts/cr/clear-review-marker.sh` exit 14). To make the Claude-alone floor *insufficient*, set `CR_REQUIRE_CROSS_MODEL` (two rows down). |
| `CR_CLAUDE_AGENTS` | OFF | `himmel.conf` | Claude reviewers inside `/pr-check`: `1` = the opt-in Claude-agent fan-out; `blast-radius` = the blast-radius pass on any diff; `blast-radius-off` = skip the pass on guard/gate diffs. A guard/gate diff gets the pass by default, and the review marker does not clear until a `ledger-append.sh blast` row records it, or an `--status off --reason` row records why it was skipped (`scripts/cr/clear-review-marker.sh` gate 4f) |
| `CR_REQUIRE_CROSS_MODEL` | OFF | `config.json` `.policy` | opt-in cross-model floor: require ≥1 non-Claude critic `avail … ok` at the SHA before the review-owed marker clears — makes the claude-only floor above insufficient. Read with `load_policy` by `scripts/cr/clear-review-marker.sh` (gate 3b); a live-env value is ignored |
| `CRITIC_TIMEOUT_SECS` / `CRITIC_PARALLEL` / `CRITIC_PANEL_TIERS` / `CR_TRIVIALITY_OVERRIDE` / `CR_USAGE_LOG` | 240s / sequential / `free` / heuristic / off | env | panel cost/scope tuning (`scripts/cr/critic-panel.sh`, `.claude/commands/pr-check.md`) |
| `scripts/cr/critics.local.json` | — | file (gitignored) | per-machine critic overlay, merged field-wise per slug over `critics.json` (as committed on `main`); `"drop": true` removes a base row that is not `required`. Found in `${HIMMELCTL_CACHE_DIR:-~/.claude/himmel}/` first, then the primary checkout's `scripts/cr/` (a linked worktree reads the primary's). See [Reviewer modes](#reviewer-modes) |
| `ARMAUTOMERGE` | OFF | `config.json` `.policy` (the default `arm-resume.sh` arms with); env for one `merge-on-green.sh` run | arms `merge-on-green.sh` (full condition list in [§3.3](#33-merge--publish-gates)); admits a confirmed-private repo, or the configured public origin under live-verified branch protection — `enforce_admins` enabled and required status checks present. `merge-on-green.sh` exits 18 (GitHub-blocked) on a fresh pre-merge `BLOCKED` + `REVIEW_REQUIRED` policy read after green checks, an explicit GitHub base-branch policy / required-check / ruleset rejection at merge time, or `check-ci.sh` exit 5 (a required check never reported, or the required set is unreadable) — once, with one operator DM per (repo, PR, head) and no poll or retry, except one wait and one retry at the same head when a required check restarted at the merge call (exit 17 is the policy refusal: the chief-GO gate, which asks every caller for a GO file on a himmel change, a GO whose carry record does not hold, or a solo-mode refusal when `himmel.mergeMode` is set); if a repo's rules require a review no automation identity can supply, the merge is a human admin action; the `protect-main` ruleset on this repo requires no approving review and its required checks are not strict, and code-owner review of outside PRs comes from the required `codeowner-review-gate` check |
| `MERGE_ON_GREEN_LOG` | `<gitdir>/merge-on-green.log` | env | auto-merge audit log path |

<a id="reviewer-modes"></a>
**Reviewer modes — who must pass before a merge.** Every row of
`scripts/cr/critics.json` is a reviewer with a `mode`, and the merge gate
(`cr_reviewer_gate` in `scripts/lib/review-merge-gate.sh`, shared with the release
check) holds each one to it at the PR's head:

| Field | Values | Default | Effect |
|---|---|---|---|
| `mode` | `hard` | every row except a `github-app` one | must **pass** at the head: anything else (in progress, not yet run, rate limited, unavailable, an open finding) holds the merge, and an unavailable hard reviewer raises one `ALERT` per head |
| `mode` | `best-effort` | a `provider: "github-app"` row (CodeRabbit) | holds only on a posted, open finding (an unresolved review thread, an undisposed outside-diff body finding, a critic's open crit/imp finding); any other state prints a NOTE and is `relaxed` |
| `mode` | `advisory` | — | a critic row's open findings print a NOTE (kept in the CR ledger) and any other non-pass state is `relaxed`, until the row's `precision` reaches the top-level `advisory_precision_floor` (shipped `0.60`); from then on the resolver treats the row as `hard` |
| `precision` | a number | unset | an advisory row's measured precision, compared with `advisory_precision_floor` |
| `required` | `true` / `false` | `false` | `true` keeps the row in the set even when it is **absent** on this machine (it is then `unavailable`, which holds a hard row) |
| `review` (top level) | `"no_code_review"` | unset | no reviewer gates this repo: the gate prints a NOTE and CI alone decides. `CR_PROFILE=none` means the same |

A reviewer's state at the head is one of `pass`, `findings-open`,
`in-progress`, `not-yet-run`, `unavailable(<why>)` (rate limited, out of credit,
a failed run), `absent(<why>)` (cannot run on this machine: no key or CLI, the
CodeRabbit app is not armed) and `not-selected` (tier-
excluded for this PR). Absent and not-selected rows leave the effective set.
A set with **no hard reviewer left is a config error**, unless the config says
`"review": "no_code_review"`: the gate refuses with
`cr-reviewer-gate: config error: <file>: <why>`, as it does for a critics file
that does not parse or a `mode` other than the three above. A config error always
blocks; a failed read (the critic ledger, a GitHub query) is *degraded*: the
merge gate fails open on it with a note, the release check never does. The one
exception is a clone armed for CodeRabbit: there an unreadable critic ledger
(a torn line, a missing file) holds every hard or required critic, and a
failed CodeRabbit read holds a hard CodeRabbit row, as `unreadable(<why>)`.

The base is `scripts/cr/critics.json` as committed on `main` in the primary
checkout, so a branch's own edit to it never decides its own gate (it governs
once merged). An overlay cannot `"drop": true` a `"required": true` row: that
is a config error.
`scripts/cr/critic-panel.sh --check` prints every row with its mode, required
flag and state, and the effective set.

As shipped: codex `hard`, `required: true`; CodeRabbit `best-effort`. There is
no standing claude row. The top-level `claude_floor` field is not a panel row:
`critic-panel.sh` runs one Claude critic on your subscription only when codex ran
out (quota), or when no non-Claude critic answered for a lasting reason, and it
sends a loud alert to Telegram and the chief every time. The Claude API lane is
used only in the eval. The overlay changes the panel rows per machine, field by
field. A `claude_floor` in the overlay replaces the whole floor object, so it must
carry its full configuration. This `critics.local.json` makes CodeRabbit a hard reviewer:

```json
{ "panel": [
  { "slug": "coderabbit", "mode": "hard" }
] }
```

Re-adding a `claude` row is the adopter's own choice. It runs as a panel member as
configured, with no per-run alert, and the floor stays off:

```json
{ "panel": [
  { "slug": "claude", "model": "claude-opus-5-6", "provider": "claude-subscription", "effort": "medium", "mode": "best-effort" }
] }
```

The himmel config UI (Settings, "Review gate") edits the same overlay: each reviewer's
mode, required flag and on/off, validated by the resolver before anything is written.
It also sets each dispatched reviewer's `model` and, for a Claude row you added, its `effort`
(`low`, `medium`, `high`, `xhigh` or `max`; blank keeps the shared value). Only a Claude
row reads an effort; the GPT/Codex reviewer has no effort setting yet, so the UI does not
offer one. It never writes `scripts/cr/critics.json`. See [ui.md](ui.md).

A Codex-only gate drops the other one:

```json
{ "panel": [ { "slug": "coderabbit", "drop": true } ] }
```

A project without Codex needs no hand edit. When `adopt.sh` installs into a project
(`--scope project`) and finds no `codex` CLI on `PATH`, it writes this Claude-only
overlay, which adds the `claude` row for that project, to `scripts/cr/critics.local.json`, only if the file is absent: codex stays
listed as `best-effort` and not required, and a Claude row is the one `hard` reviewer, so
the merge gate asks for the Claude review `/pr-check` records instead of a Codex one.

```json
{ "panel": [
  { "slug": "codex", "mode": "best-effort", "required": false },
  { "slug": "claude", "model": "claude-opus-5-6", "provider": "claude-subscription", "effort": "medium", "mode": "hard" }
] }
```

The generated file carries a `_generated` note and an install with
`--commit-install` commits it, so worktrees carry it too. An overlay you wrote yourself
is never replaced or committed by the installer. A project that has `codex` on `PATH`
at install time gets no overlay and keeps codex `hard` and `required: true`. To make
codex a hard reviewer again after you install it, delete `scripts/cr/critics.local.json`.

A repo with no code review at all says so explicitly:

```json
{ "review": "no_code_review" }
```

**himmel's own review posture.**
The knobs above are general; this is the setting this repo actually runs.
**The codex critic panel is the steady-state pre-PR reviewer, every review round, and
CodeRabbit is the GitHub App ONLY** — there is no local CodeRabbit pass to
configure. The App reviews the PR after `gh pr create` and after each push, and
`scripts/check-ci.sh` reads its verdict: a CONCLUDED commit status at the head
plus zero unresolved review threads. In `~/.himmel/himmel.conf`:

```sh
CR_PROFILE=paid            # select the paid panel (codex)
```

Why the CLI went: it was a second charge against the SAME rate-limited
CodeRabbit account for a signal the App already posts on the PR — and every
CodeRabbit-driven fix round it forced cost an extra paid codex panel row too,
because the cross-model marker needs a row at the NEW head. One PR (#523) ran
twelve rounds spending a CodeRabbit call on nearly every one. Measure a
branch's panel cost with `scripts/cr/cr-scores.sh --by-branch <branch>`. That
paragraph IS the rationale and stays here, in the public doc; the longer-form
argument behind it, and the budget/termination parts deliberately NOT
implemented yet, are in the review-posture design note in the state repo.

**Initiative & autonomy** — grammar first, since
[getting-started.md](getting-started.md) intentionally covers only the
default subset:

- Full auto-ship step vocabulary (`scripts/lib/initiative-workers.sh`):
  `plan,execute,prcheck,pr,ticket,merge,public,handover` — 8 tokens, `plan`
  reserved/inert, 7 renderable.
- Two profiles: **interactive** (default; var `HIMMEL_INITIATIVE`) where the
  master switch `1/true/on/yes/all` = `prcheck,pr,ticket,handover`; and
  **afk** (`HIMMEL_AFK` truthy; var `HIMMEL_INITIATIVE_AFK`)
  where `all` = `execute,prcheck,pr,ticket,merge,handover`.
- Either var also accepts a comma-subset of the **full** vocabulary — so
  `HIMMEL_INITIATIVE=merge` or `=public` is legal and reaches auto-ship steps outside
  the interactive default. Unset/falsy/unrecognized = OFF, byte-identical to
  no directive.
- The directive is **warn-only**: it drives behavior at natural completion
  points but cannot widen what any hook allows
  (`scripts/hooks/inject-initiative.sh`). The `merge` auto-ship step, when active,
  self-merges the PR once CR-clean via the plain
  `scripts/handover/pr-merge.sh` squash-merge. `ARMAUTOMERGE=1` instead routes
  it through the CI-certified `merge-on-green.sh` sanctioned script, which admits a
  repo confirmed PRIVATE, or the ONE configured public origin when a live read
  shows branch protection on the base branch with BOTH `enforce_admins` enabled
  and a non-empty required-status-checks list. `origin` has been
  that configured origin since the
  cutover, so the `1` branch merges here. Any other public repo, and a
  protection read that is missing, empty or unreadable, still refuse (exit 12).
  The `public` auto-ship step is retired
  (cutover) — `origin` IS the public repo, so the `merge` auto-ship step above
  already lands the public change; `public` is a documented no-op kept only so
  the token still resolves.

| Knob | Default | Set in | Effect |
|---|---|---|---|
| `HIMMEL_INITIATIVE` | OFF | `himmel.conf` | interactive-profile auto-ship step set (above) |
| `HIMMEL_AFK` + `HIMMEL_INITIATIVE_AFK` | OFF | `himmel.conf` | switches to the afk profile + its auto-ship step set; a set falsy `HIMMEL_AFK` keeps the interactive profile |
| `AFK_PROJECT` / `AFK_STATUS` / `AFK_LIMIT` / `AFK_PRIORITY` | `HIMMEL` / `To Do,In Progress` / 5 / `key-desc` | env | `/afk-shift` ticket-plan defaults (`scripts/afk/build-plan.sh`) |
| `AFK_STOP_DIR` | `~/.claude` | env | where the `/stop` halt marker lives (`scripts/afk/stop-marker.sh`) |

**Arming & scheduling** (`scripts/handover/arm-resume.sh` — schedules a
`claude` relaunch via `at`/`crontab`):

| Knob | Default | Set in | Effect |
|---|---|---|---|
| `ARM_MAX_SLOTS` | 4 (`0` disables the cap) | env | soft cap on concurrent resume slots — WARNs, never blocks |
| `COLLISION_WINDOW_MINUTES` (test seam: `ARM_COLLISION_WINDOW`) | 5 | env | WARN window around other scheduled fire times; an exact-minute match refuses unless `--force` or `--dedup-any` |
| `ARM_NAME_TEMPLATE` | ticket-first composition | env | session/task naming — placeholders `{ticket}{slug}{session}` |
| `ARM_CHANNELS_OK` | unset | shell | allow `--channels` while the Telegram bridge is live (normally refused — 409 risk) |
| `ARM_DUP_OK` / `QUEUE_LOCK_TAKEOVER` | unset | shell | override cross-machine duplicate-arm / fresh-queue-lock refusals |
| `HIMMEL_HEADROOM_PROXY` | OFF | env | route the armed relaunch through a local headroom API proxy |
| `AUTO_ARM_DISABLE` / `AUTO_ARM_SUBAGENT_DISABLE` | OFF (watchdogs armed) | shell | kill switches for the cap watchdogs (`scripts/hooks/auto-arm-on-cap.sh`, `auto-arm-on-subagent-cap.sh`) |
| `AUTO_ARM_THRESHOLD` (+ `AUTO_ARM_CHECK_INTERVAL`, `AUTO_ARM_CACHE`, `AUTO_ARM_STATE_DIR`, `AUTO_ARM_MAX_ARM_FAILURES`, `AUTO_ARM_STALE_*`, `AUTO_ARM_BIN`) | 90% five-hour, 100% week (60s, …) | env | watchdog tuning — **usage budget wall 1**, see below |
| `RESUME_SLOT_THRESHOLD` | 90% five-hour, 100% week | env | **usage budget wall 2**: utilization at/above which `--time smart` treats a window as exhausted (`scripts/handover/resume-slot.sh`) — an explicit `--threshold` still wins; must be 0-100, and a non-numeric or out-of-range value falls back to those defaults silently (a `970` typo would otherwise read every window as headroom) |
| `CADENCE_USAGE_BURST_CAP` | 3 percentage points | launching shell | When the five-hour reading is unavailable, bank preflight refuses a weekly usage rise above this cap within the last hour. Set `CADENCE_USAGE_BURST_CAP=off` to skip this hourly check. `0` refuses any rise. An invalid value emits a warning and uses the default. |
| Recurring vault cadence | — | `scripts/luna/pipeline-cadence.sh arm` | daily harvest/synthesize + weekly health runs, per-job cheap model pins, `HIMMEL-Pipeline-*` dedup |

**The two usage budget walls are INDEPENDENT**. Each defaults to 90% for the
five-hour window and 100% for the week; a set value applies to both windows of
its own wall only:

- `AUTO_ARM_THRESHOLD` decides **when the watchdog trips** — the utilization at
  which `auto-arm-on-cap.sh` writes a snapshot and arms a resume. Must be
  0-100; a non-numeric or out-of-range value falls back to the defaults silently (a `970`
  typo would otherwise never be crossed and the watchdog would never trip).
- `RESUME_SLOT_THRESHOLD` decides **where that resume is parked** —
  `resume-slot.sh` (the `--time smart` resolver, used by the armed watchdog,
  the Telegram bridge, and every manual `arm-resume.sh --time smart`) counts a
  window at/above it as exhausted and waits for its reset instead of relaunching
  ASAP.

Raising only the first still parks the resume at the window reset; raising only
the second still trips the watchdog at its own defaults. Both are **process env** — a value
written only into `.env` is not read (`load-dotenv.sh` bridges neither).

**Lanes & delegation**

| Knob | Default | Set in | Effect |
|---|---|---|---|
| `OPENROUTER_API_KEY` | unset (lane absent) | `.env` | enables the openrouter-free lane |
| `scripts/lanes/lanes.local.json` | absent | `node scripts/lanes/set-lane-override.mjs <lane> <always\|never>` | per-machine forced lane override — the sanctioned way to turn a lane off (`never`) without touching the shared registry |
| `LANES_REGISTRY` | unset | env | full registry-path override (test/CI; skips the local overlay) |
| `HIMMEL_IMPL_LANE` | registry/overlay `defaultImplLane` | env | preferred implementation lane for `scripts/telegram/dispatch-lane.sh`; an explicit `--lane` still wins, and an unavailable selection is refused rather than substituted |
| `CLAUDE_LANE_AUTO_RESEED` | ON | shell | `0` stops the lane config dirs (`~/.claude-openrouter`, `~/.claude-deepseek`) auto-reseeding from `~/.claude` |
| `IMPL_GUARD_HARD` / `IMPL_GUARD_WARN` / `IMPL_GUARD_WEEKLY_HARD` / `IMPL_GUARD_WEEKLY_WARN` / `IMPL_GUARD_CACHE_*` | 80 / 65 / 100 / 100 / … | env | implementor-dispatch cost-guard thresholds (5-hour and weekly windows) |
| `HIMMEL_QUOTA_GAUGE_LEDGER` | `~/.himmel/quota-gauge.jsonl` | env | cross-lane quota observation ledger path |
| `CODEX_EXTERNAL_WRITES_OK` | unset | shell | bypass the codex-lane external-write fence (`scripts/hooks/block-terminal-write-fence.sh`) |

Implementation chunks run as native subagents (the Agent tool, with a named
model tier). The registry declares no default implementation lane, so
`scripts/telegram/dispatch-lane.sh` without `--lane` or `HIMMEL_IMPL_LANE`
refuses. To send a chunk to an external lane you have enabled, background
`bash scripts/telegram/dispatch-lane.sh --lane <enabled-lane-id> --brief-file <path> --name <slug>`
with the Bash tool's `run_in_background: true`. The script enforces the lane
timeout and prints one final status/diff/outbox report; no wrapper subagent or
polling loop is needed.

**Telegram bridge** (all read at poller start — restart the bridge after any
change; token and access config live *outside* the repo):

| Knob | Default | Set in | Effect |
|---|---|---|---|
| `TELEGRAM_BOT_TOKEN` | — | `~/.claude/channels/telegram/.env` (path override `TELEGRAM_ENV`) | bot auth. A *separate* copy in the repo `.env` feeds only the opt-in jira-nudge / session-status relays |
| `access.json` (`TELEGRAM_ACCESS_PATH`) | — | `~/.claude/channels/telegram/access.json` | the allowlist: `allowFrom` (DM senders), `groups` (chat-id keys), per-group `allowFrom`/`vault`, `defaultVault`. Fails closed |
| `TELEGRAM_MONITOR_BOT_TOKEN` | unset | bridge .env only | token of a second bot that posts monitor-class lines to the monitoring group. It must differ from `TELEGRAM_BOT_TOKEN` (the same token is refused). Unset or refused: monitor lines stay on the station in `<bridge root>/monitor/outbox.jsonl`, and escalations still reach the operator. The poller logs `monitoring: ok`, `unset` or `refused <reason>` at start. Set it and the chat id together with `bash scripts/remote-setup/remote-setup.sh monitor`, never by hand: it asks for both without showing them, checks that the bot works and can read the group, writes neither unless both pass, and ends with `monitoring: ok <group>` or the reason. Restart the bridge after it. See [message classes](internals/telegram-bridge.md#message-classes) |
| `TELEGRAM_MONITOR_CHAT_ID` | unset | bridge .env only | the monitoring group's chat id (a group or supergroup, negative; a channel or private chat is refused). Needs `TELEGRAM_MONITOR_BOT_TOKEN` too, and is set with it by `remote-setup.sh monitor` |
| `TELEGRAM_AUTO_ACTIONS` | OFF | bridge .env *or* process env (process wins) | enables privileged bridge ops one by one, e.g. `/arm` (`arm-resume`), `/restart` (`restart`), `/mergepub` (`merge-public`) and the break-glass ops; the full op list is in the [bridge guide](telegram-bridge.md#slash-chief-requests-and-emergency-lockdown) and [`scripts/telegram/README.md`](../scripts/telegram/README.md#break-glass-ops). The whole-value aliases `1`/`all`/`on`/`yes`/`true` enable only `arm-resume` + `restart`; every other op, `merge-public` included, must be named explicitly. An unrecognized token parses to nothing (the poller warns at startup, naming the dropped tokens) |
| `TELEGRAM_CLAUDE_MODEL` | `claude-opus-5-6` | own .env | model pin for bounded bridge runs (never inherits your default) |
| `TELEGRAM_MAX_CONCURRENT_RUNS` / `TELEGRAM_RETRY_MS` / `TELEGRAM_MAX_RETRIES` / `RUN_TIMEOUT_MS` | 2 / 15min / 3 / 30min | own .env | run concurrency/retry/deadline |
| `TELEGRAM_TRIAGE` (+ `_MODEL`, `_PROVIDER`, `_TIMEOUT_MS`) | on (`deepseek-v4-flash`) | own .env | cheap group-message triage classifier; `TELEGRAM_TRIAGE=off` disables |
| `WHISPER_MODEL` (+ `WHISPER_DIR`, `WHISPER_CLI`, `FFMPEG_BIN`, `TRANSCRIBE_TIMEOUT_MS`) | `ggml-small.bin` inside `WHISPER_DIR` (default `~/.himmel/whisper`) | environment of the bridge process (its `.env` file does not set it) | local voice transcription (whisper.cpp — audio never leaves the machine) |
| `TELEGRAM_ATTACHMENT_RETENTION_MS` | 7 days | own .env | attachment GC age |
| `BRIDGE_ROOT` | `~/.claude/handover/bridge` | env | bridge session-state root |
| `CR_PUBLIC_REPO` | `yotamleo-org/Himmel` | env | the pinned public repo `/mergepub` may merge into |
| `TELEGRAM_OWN_POLLER` / `HIMMEL_MCP_TELEGRAM` | OFF | shell | opt a Claude session into the vendored telegram plugin (poll-owner / send-only). Never run both the plugin poller and the bun bridge — one `getUpdates` consumer per token |
| `TELEGRAM_CHAT_ID` / `TELEGRAM_GROUP_CHAT_ID` | unset | `.env` (bridged) | retired as send targets: no sender sends to `TELEGRAM_GROUP_CHAT_ID`, and the session hooks read it only as an off switch (set empty, they send nothing). Every line goes through `chief-route.ts reply --kind`, which picks the chat ([chats by group](internals/telegram-bridge.md#chats-by-group)) |
| `telegram` section | unset (every escalation goes to the DM; monitor lines still go to the monitoring chat, and the old keys below can still route `errors` and `needs-you` lines) | `~/.himmel/config.json` (`HIMMEL_CONFIG_DIR`), written only by you | `default_chief` and `chats.<key>` with `id`, `state` (`reply` / `out`) or `profile` (`general`, `front-desk`, `chief-inbox`, `clip`). A reply or two-way chat also needs its access.json `groups` line (`"mode": "reply"` for a reply chat). Every key: [`docs/setup/telegram.example.json`](setup/telegram.example.json); behaviour: [chats by group](internals/telegram-bridge.md#chats-by-group), [reply chats](internals/telegram-bridge.md#reply-chats), [profiles](internals/telegram-bridge.md#profiles). `bun scripts/telegram/routes.ts discover` prints the lines to paste |
| `notice_chat_id` | `0` (the facts card goes to `operator_id`) | `/etc/himmel/afk-sudo.json`, root only (`sudoedit`) | the sudo asks group: root's notice bot sends the afk-sudo facts card there, and the broker takes an approval from it with the operator as sender. Keep only you, the sudo bot and this station's bridge bot in it (the doctor has a sudo-chat check for it; `bridge_bot_id` below lets the bridge bot through). The installer adds the key; re-install afk-sudo as root after an update |
| `bridge_bot_id` | unset (the sudo-chat check FAILs on any third member) | `/etc/himmel/afk-sudo.json`, root only (`sudoedit`) | the bridge bot's numeric id, as a bare number (the digits before the `:` in its token). With it and a chat of three members or fewer, `afk-sudo notice-chat-members` asks Telegram (`getChatMember`) whether you, the sudo bot and that bot are each in the sudo chat, and the doctor accepts three members only when all three are and the count can be read again afterwards. Telegram guarantees that answer for other members only when the asking bot is an administrator. The installer does not add the key; add it by hand and re-install afk-sudo as root |
| `TELEGRAM_ALERTS_CHAT_ID` / `TELEGRAM_STATUS_CHAT_ID` | unset (the operator's DM) | `himmel.conf.local`, then `himmel.conf` | old keys: they fill the `errors` and `needs-you` groups when the `telegram` section of `~/.himmel/config.json` leaves those unset ([chats by group](internals/telegram-bridge.md#chats-by-group)). A valid value is a negative group id that is not in access.json `groups`; anything else goes to the DM. Routing never reads them from the process environment or `.env` |

**Session nudges & ambient context** (all warn-only, all default-OFF except
the statusline segment):

| Knob | Default | Set in | Effect |
|---|---|---|---|
| `HIMMEL_WHERE_ARE_WE` | ON for the statusline segment, OFF for the SessionStart inject (split polarity — noted in `.env.example`) | `himmel.conf` | repo-state digest surfacing |
| `HIMMEL_WHERE_ARE_WE_STALE_HOURS` / `_ROLLUP_TTL` / `_SEG_TIMEOUT` | 6h / 900s / 5s | `himmel.conf` / env / env | staleness + refresh tuning |
| `HIMMEL_DOC_FRESHNESS` | OFF | `himmel.conf` | doc-freshness advisories (`advise,session,morning` subset) |
| `HIMMEL_WORKTREE_NUDGE` / `HIMMEL_JIRA_NUDGE` | OFF | `himmel.conf` / `.env` (bridged) | worktree-before-edit nudge / "you never touched Jira" SessionEnd relay |
| `UPDATE_CHECK_INTERVAL` | 4h | env | SessionStart update-check throttle |

**Vault & misc**

| Knob | Default | Set in | Effect |
|---|---|---|---|
| `LUNA_VAULT_PATH` | `~/Documents/luna` | env (`~/.claude/settings.json` `env` block, or your shell profile) | which vault the luna tooling targets. `/end-session-wiki-setup` and `scripts/adopt.sh` persist it via `scripts/lib/wire-luna-vault.sh`. Exception: `/himmel-ops:himmel-update`'s luna-template step (`scripts/himmel-update.sh`) also reads it from `himmel.conf` (legacy: `.env`) — every other reader needs a live-env value |
| `CLAUDE_END_SESSION_WIKI` | unset | `himmel.conf` / `.env` (bridged) | `0` disables the SessionEnd vault capture hook; `opt-in` captures listed projects only; an unknown value captures nothing |
| `PERPLEXITY_API_KEY` | blank = feature off | `.env` | backs `/research`, `/research-deep` — **not adopted** (2026-07-29, no active subscription; see `docs/tooling-catalog.md`) |
| `XAI_API_KEY` | blank = feature off | `.env` | backs `/x-read`, `/x-pulse`, `/youtube` — **not adopted** (2026-07-29, no active subscription; see `docs/tooling-catalog.md`) |
| `DASHSCOPE_API_KEY` | blank = feature off | `.env` | the Alibaba Model Studio key; the hermes `alibaba-coding-plan` provider reads it after `ALIBABA_CODING_PLAN_API_KEY` ([hermes-runbook.md](hermes-runbook.md#provider-hermes-built-in)) |
| `ALIBABA_OPENAI_BASE_URL` / `ALIBABA_ANTHROPIC_BASE_URL` / `ALIBABA_DASHSCOPE_BASE_URL` | blank | live env (export or `settings.json` `env`) | the three Alibaba Model Studio endpoint flavors (OpenAI-compatible, Anthropic-compatible, DashScope-native) used with `DASHSCOPE_API_KEY`; set the one your consumer needs |
| `GRAFANA_TELEGRAM_BOT_TOKEN` / `GRAFANA_TELEGRAM_CHAT_ID` | unset | repo-root `.env` | the dedicated send-only alert bot and destination chat for the optional Grafana alerting stack. Separate from the Telegram bridge's token; a group chat id is negative |
| `SKILL_INDEX_DIR`, `SKILL_TELEMETRY_DISABLE`/`_DIR` | `~/.claude/skill-index` / on | env / shell | skill index + telemetry |
| `ubuntu_vm_user`/`ubuntu_vm_pass` | — | `.env` | test-VM credentials (deliberately lower-case names) |
| `HIMMEL_REPO` | auto-resolved | env | pin the himmel checkout used by `/himmel-ops:himmel-update` and the hooks' `.env` bridge |
| `HIMMEL_UPDATE_AUTOSTASH` | OFF | `himmel.conf` | let `/himmel-ops:himmel-update` stash a dirty checkout |
| `LUNA_VAULT_AUTOCOMMIT` | OFF | `himmel.conf` | with `1`, the armed vault-stall cadence (`bash scripts/luna/vault-stall-cadence.sh arm`) commits a vault with no git remote and no sync plugin; quiet notes only, hooks run, never pushed |

### 4.2 Claude Code settings & hooks

Two scopes, deliberately split (`docs/setup/new-machine.md`):

- **User scope** (`~/.claude/settings.json`): the UNIVERSAL hook set that
  must follow you outside the repo — `auto-approve-safe-bash`,
  `block-edit-on-main`, `block-read-secrets` (PreToolUse) +
  `inject-initiative` (SessionStart) — wired directly by
  `scripts/setup.sh` / `adopt --scope user`. Separately,
  [`docs/setup/settings-template.json`](setup/settings-template.json) seeds
  the non-hook user config: statusline, `env` block, `enabledPlugins`, and
  marketplaces.
- **Project scope** (the repo's `.claude/settings.json`, checked in): the
  himmel-dev guardrail stack — `PreToolUse`, `PostToolUse`,
  `PostToolUseFailure`, `PreCompact`, `SessionStart`, `Stop` and `SessionEnd`
  hooks plus the permission/notification taps — and the permission allow/deny
  lists. Most groups run a single
  *chained* dispatch that executes several scripts in order, so the group
  count is well below the guardrail count; the file is the inventory. `inject-initiative` is intentionally wired at **both**
  scopes; a session-id dedup absorbs the double fire.

The permission model in the project file: a literal-command **allow** list
(git/gh/rtk/npm/node, the POSIX toolchain, literal per-script
`bash scripts/<name>.sh` rules, the Jira CLI,
`Edit(.claude/worktrees/**)`), and a **deny** backstop
(force-push variants, `git reset --hard`, recursive deletes, Edit on
`.env*`/`.git/**` even inside worktrees). Denies always win.

Setting `HIMMEL_INITIATIVE` (and similar PROCESS-ENV flags) via the `env`
block works and layers per Claude Code precedence: launching shell >
project `settings.json` > user `settings.json`. Any change needs a session
restart.

### 4.3 Autonomy — what can act without you

Ordered from least to most autonomous. Every rung has an off switch; all are
opt-in except the cap watchdogs (rung 2), which ship enabled with the hooks:

1. **Initiative directive** (`HIMMEL_INITIATIVE`) — the session drives
   *finished* work through review/PR/ticket/handover on its own. Warn-only;
   gates still apply. ([§4.1 grammar](#41-env--the-file-based-config))
2. **Cap watchdogs** (`auto-arm-on-cap`) — on approaching a usage cap, arm a
   scheduled relaunch and force a handover. The one default-on rung (it ships
   with the hooks); kill with `AUTO_ARM_DISABLE=1`. In a T3 Code thread it
   schedules nothing. T3 Code resumes the thread only if you turn on
   **Resume after usage limits**, which is off by default; while it is off,
   nothing resumes this thread
   ([account switch](handover/chief-sections/account-switch.md)).
3. **Arming** (`arm-resume.sh`, `/handover-arm-resume`) — a
   scheduled task relaunches `claude` with a handover at a chosen time. Telegram `/arm` schedules nothing: it sends the
   handover to the registered T3 chief thread at once.
4. **Armed auto-merge** (`ARMAUTOMERGE=1` + `merge-on-green.sh`) — merges a
   green, thread-resolved PR without a human click, on a private repo or on
   the one configured public origin under live-verified branch protection
   (full condition list in [§3.3](#33-merge--publish-gates)).
   Its refusal and exit codes (17, 18) are listed in that §3.3 row.
5. **AFK (unattended) mode** (`/afk-shift --limit N`) — dispatches scoped
   tickets as parallel agents that branch, build, self-review, and open PRs.
   Halt with `/stop` (marker file polled between dispatches).

### 4.4 Lanes & delegation

The registry (`scripts/lanes/lanes.json`) declares each lane's `probe`
(availability condition) and quota (subscription usage budget); `/lanes` prints what is actually
available on this machine (`scripts/lanes/resolve.mjs` — merges the repo
`.env`, your `lanes.local.json` overlay, and PATH/install checks). An adopter
install may add a top-level `profileAllowlist` to that overlay: it only narrows
optional lanes after their real probes run, and `/lanes` reports detected but
declined lanes as `suppressed-by-profile`. With no allowlist, behaviour is
unchanged. Probe kinds: `always` (Claude tiers), `env:<KEY>`, `path:<cli>`,
`installed:hermes`, `crprofile:<token>`, `never` (forced off).

Claude tiers (haiku/sonnet/opus/fable) are always available as native
subagents. External lanes appear only when configured — see the
[lanes table in §4.1](#41-env--the-file-based-config) for the enabling keys,
[hermes-runbook.md](hermes-runbook.md) for the hermes CR-critic and main tiers.
The delegation *policy* (which tier gets what work) is prose in
[CLAUDE.md](../CLAUDE.md); a pre-commit guard (`scripts/lanes/check.mjs`)
keeps the volatile lane inventory out of that file.

### 4.5 Telegram bridge

What it is, how to start/stop it, and its full env surface: [§2.3](#23-remote-control--the-telegram-bridge)
+ the [bridge knob table in §4.1](#41-env--the-file-based-config). Deep dives:
[telegram-bridge.md](telegram-bridge.md) (operator guide),
[internals/telegram-bridge.md](internals/telegram-bridge.md) (design),
`scripts/telegram/README.md` (ops: start/stop/logon-task/single-poller rule).

### 4.6 Companion substrate (optional)

The luna vault, qmd search index, graphify knowledge graph, and session
capture are all optional — the core loop runs without any of them. Their
knobs are in the [vault table of §4.1](#41-env--the-file-based-config);
guides live under [luna/](luna/README.md), the egress rules in
[internals/egress-matrix.md](internals/egress-matrix.md).

### 4.7 Plugin profile — two tiers, one toggle

`enabledPlugins` in [`settings-template.json`](setup/settings-template.json)
carries two live tiers plus one unchanged one: **ALWAYS** (`true` — installed
and enabled on every machine), **ON-DEMAND** (a key of the template's
`onDemandPlugins` object, `false` in `enabledPlugins` — installed but
disabled, so it costs no session-start context until you ask for it), and
**NOT INSTALLED** (a plain `false` entry, the pre-existing lean
floor). `scripts/machine-setup/plugin-profile.sh` (`/profile`
wraps it) is the sole writer for an on-demand flip — `list` prints both
tiers' live state, while `lean`/`full` bulk-disable/enable only installed
on-demand plugins at user scope (project/local-only or absent entries are
reported and skipped). `enable
<spec>` / `disable <spec>` flip one plugin via
`claude plugin enable|disable <spec> --scope user`; it never hand-edits a
settings.json. Full tier tables, the `neededBy` rationale per plugin, and the
on-demand connectors (`claude-in-chrome`, `google-workspace` — Chrome-extension
and claude.ai toggles himmel does not install or manage) are in
[setup/new-machine.md §6](setup/new-machine.md#6-claude-code-plugins).

For the plugin-provided MCP servers — `telegram` (from `telegram-himmel@himmel`)
and `qmd` (from `qmd@himmel`) — the plugin tier IS the MCP tier: disabling the plugin
is what disables its MCP server, so none of these need a separate profile
representation.

An on-demand plugin that still counts as himmel's and that you enable is reset to disabled by
the next opt-in reconcile (`HIMMEL_RECONCILE_PLUGINS=1`, e.g. via
`/himmel-ops:himmel-update`); a plugin you installed yourself is left alone unless `settings.local.json`
lists it. The escape hatch for "on permanently, on this machine" is a
`true` entry in `~/.claude/settings.local.json` as himmel reconciliation input.
The next opt-in reconcile copies that value into `settings.json` when the
install record can be used; Claude Code
does not read the user sibling as a runtime settings layer. The one exception is
`scripts/luna/pipeline-cadence.sh`, which force-enables `obsidian-triage@himmel`
per run via its own `--settings` fragment rather than touching
the machine's live profile.

## 5. Off-switches

How to turn each layer off entirely. (Per-gate bypasses are in the §3
tables; this is the layer level.)

| Layer | Off switch | Scope |
|---|---|---|
| Initiative mode | leave/unset `HIMMEL_INITIATIVE` (default OFF); per-repo override: `"env": { "HIMMEL_INITIATIVE": "0", "HIMMEL_INITIATIVE_AFK": "0" }` in that repo's `.claude/settings.json` | session start |
| Armed auto-merge | remove `"ARMAUTOMERGE"` from `"policy"` in `~/.himmel/config.json`, and any legacy `ARMAUTOMERGE=` line from `.env` (default OFF), so `arm-resume.sh` stops arming with it; `--no-automerge` declines it for one arm; unset the shell `ARMAUTOMERGE` to drop a one-run grant | policy: every `arm-resume.sh` arm; flag: that arm; shell: that run |
| Cap watchdogs (auto-arm) | `AUTO_ARM_DISABLE=1` (+ `AUTO_ARM_SUBAGENT_DISABLE=1`) | launching shell |
| A scheduled resume | find the job with `atq` then `at -c <job-id>` (look for `HIMMEL-Resume-`), or `crontab -l`; remove that one job with `atrm <job-id>`, or delete that one line with `crontab -e` | OS scheduler |
| Recurring vault cadence | `scripts/luna/pipeline-cadence.sh disarm` | OS scheduler |
| An overnight run in flight | `/stop` (graceful, marker-based; `--hard` also stops subagents) | marker file |
| Telegram bridge | never started unless you start it; stop: `bun --cwd scripts/telegram supervisor.ts --kill` | process / scheduler |
| Telegram privileged ops | default OFF — but there are now TWO sources, so "unset it" is not enough: clear/empty `TELEGRAM_AUTO_ACTIONS` in the bridge `.env` **and** unset any process override. For one run without editing the file, launch the bridge with `TELEGRAM_AUTO_ACTIONS=` (defined-but-empty beats the file). (`merge-public` needs explicit naming even when enabled) | bridge .env *or* process env (process wins) |
| An on-demand plugin you enabled | `bash scripts/machine-setup/plugin-profile.sh lean` (all) or `disable <spec>` (one) — see [§4.7](#47-plugin-profile--two-tiers-one-toggle) | user scope |
| An external lane | `node scripts/lanes/set-lane-override.mjs <lane> never`, or unset its API key / remove its CLI from PATH | machine |
| Lane config auto-reseed | `CLAUDE_LANE_AUTO_RESEED=0` | launching shell |
| External CR critics | `CR_PROFILE=none` (claude-only review, no external spend) | `himmel.conf` / shell |
| A single session gate | its env bypass from the [§3.2 table](#32-session-gates-claude-code-hooks), set in the launching shell | one session |
| Guardrails on a single-writer repo | a gitignored `.single-writer` file at that repo's root (edits on main allowed there only) | per repo |
| All himmel hooks in a repo | remove the hook stanzas from `.claude/settings.json` / de-adopt with `node scripts/himmelctl/bin.js uninstall` | permanent |
| Update-available nudge and Codex hook approval check | `UPDATE_CHECK_DISABLE=1` | launching shell |
| Session vault capture | `CLAUDE_END_SESSION_WIKI=0` | `himmel.conf` / env |

`headed-arm.sh` and `graph-cadence.sh` pass `ARMAUTOMERGE=1` on their own launch or merge command lines, so neither the policy entry nor the shell variable stops those grants.

What is **not** switchable from inside a session, by design: the
`leak-classes.sh` leak-class gate, the graphify egress hard-deny cells, and
the human-only public merge — those fail closed with no env override.

## 6. Deep-dive index

| Topic | Doc |
|---|---|
| Every hook & gate, per-script detail | [internals/enforcement.md](internals/enforcement.md) |
| The narrated daily loop | [daily-loop.md](daily-loop.md) |
| AFK pipeline (11 phases) | [handover/afk-mode.md](handover/afk-mode.md) |
| Handover system | [internals/handover-system.md](internals/handover-system.md) |
| Telegram bridge | [telegram-bridge.md](telegram-bridge.md) · [internals/telegram-bridge.md](internals/telegram-bridge.md) |
| hermes lanes | [hermes-runbook.md](hermes-runbook.md) |
| graphify + egress fence | [internals/egress-matrix.md](internals/egress-matrix.md) |
| Machine setup (incl. hook scopes §4b, scheduler backends §4c) | [setup/new-machine.md](setup/new-machine.md) |
| Adopting himmel in your repo | [setup/install.md](setup/install.md) |
| When a guardrail blocks you | [internals/stuck-playbook.md](internals/stuck-playbook.md) |
| Full per-key `.env` reference | [.env.example](../.env.example) |
| Every tool/script/plugin | [tooling-catalog.md](tooling-catalog.md) · [commands-catalog.md](commands-catalog.md) |
