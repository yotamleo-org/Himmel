# Test VMs: VirtualBox and Tart (Mac)

Local VMs for testing and automation. On Linux they are VirtualBox VMs; on an Apple-silicon Mac they are [Tart](#mac-vms-tart) VMs. Credentials for the VirtualBox guests are stored in `.env`; see `.env.example` for variable names.

Adopters install himmel via the `himmelctl` wizard (`node scripts/himmelctl/bin.js install`); the VM docs below keep referencing the underlying scripts directly, since VM provisioning is a different (test-harness) path.

To provision a fresh Ubuntu desktop VM, run `python scripts/machine-setup/ubuntu-vm-setup.py --vm-name my-ubuntu-vm`.

No local VM, or proving on a remote one? Set `vm.mode`: see [vm-mode.md](vm-mode.md). On a Mac, `vm.mode` does not point at a Tart VM; see [Mac VMs](#mac-vms-tart).

Never plan a sign-in on a test machine, of whatever service, and never ask anyone for one. A Claude session there runs on OpenRouter with the test key `OPENROUTER_TEST_API_KEY` of your own computer: `launch-guest.sh` and `trigger` send the key on the input of the session, so the guest stores it in no file. Without the key they stop before they touch the guest, and a Claude login that is stored in the guest stops them too (`claude auth logout` there removes it).

## Stations

A station is a computer you keep set up for regular use. You need only one
[on a supported platform](new-machine.md#support-matrix). The development setup
uses three stations.

| Station | Role |
|---------|------|
| Main Linux station | Daily work and VirtualBox hosting for Linux test VMs. |
| Always-on Linux box | Runs Home Assistant for the smart home. |
| Apple Silicon Mac | Development and macOS checks in [Tart VMs](#mac-vms-tart). |

Use a test VM for install, update and uninstall checks so they leave the station
intact. [The VM registry](#the-vm-registry) describes the VirtualBox guests.

## Dependency split — test-harness vs user-runtime

Two **different** dependency sets; do not conflate them:

| Set | Who needs it | Deps | Installed by |
|-----|--------------|------|--------------|
| **Test harness** | throwaway test VMs + CI runners (to *run* himmel's bash suites) | `bash git jq` | `scripts/machine-setup/test-bootstrap.sh` |
| **User runtime** | himmel adopters (to *use* himmel) | `bash git node npm bun python3 jq gh mktemp` (+ `claude`) | `scripts/setup.sh` `[0/9]` (R6 `ensure-tools` auto-installs git/jq/python3, flags the rest) |

A bare test VM only needs `test-bootstrap.sh` to run the suites; it does **not**
need the full user runtime. `bash scripts/machine-setup/test-bootstrap.sh`
(`--check` to report only, `--no-sudo` if already root).

**Provision test VMs / CI with NOPASSWD sudo** (or run as root) so `test-bootstrap`
and the R6 `ensure-tools` apt path run non-interactively: a password-prompted
`sudo` over a non-TTY ssh fails with `A terminal is required to authenticate`.
On Ubuntu the provisioner (`ubuntu-vm-setup.py`, step 7c) installs this
automatically: a *command-scoped* drop-in `/etc/sudoers.d/90-<user>-nopasswd`
(`apt-get`/`apt`/`dpkg`/`systemctl`/`tee` only, never a blanket `NOPASSWD:ALL`),
`visudo -cf`-validated before install and written `0440 root:root`.
The host-driven validator `scripts/test-install-symmetry-vm.sh [user@host] [port]
[identity]` GAP-skips the git-dependent suites when git is absent rather than
failing, so it stays green on a not-yet-bootstrapped box.

**Opt-in VM e2e stages.** Each one runs on a disposable `himmel-ar-N` clone, never
the golden image. What each asserts, its `--expect-red` control and its exit codes
are in the header comment of its script.

- **Dependency upgrade.** `HIMMEL_VM_E2E_UPGRADE=1` makes the validator run
  `scripts/vm/upgrade-path-e2e.sh` after a green symmetry pass (also runnable
  alone). The upgrade target is a stage input (`UPGRADE_AST_GREP_VERSION`), not a repo pin. Restore `suite-ready-v4` and power
  off after.
- **Over-install.** `HIMMEL_VM_E2E_OVERINSTALL=1` makes the validator run
  `scripts/vm/over-install-e2e.sh` after a green symmetry pass (also runnable
  alone). It installs `OVERINSTALL_BASE_REF`, then `OVERINSTALL_CAND_REF` over it.
  Restore `suite-ready-v4` and power off after.
- **Adopted features.** `bash scripts/vm/adopted-features-e2e.sh <vm>` adopts
  himmel into scratch git projects and checks each adopted feature from the
  project, not from the clone. `gh` is a stub, so a live authenticated verdict is
  not proven.
- **Adopt plugins.** `bash scripts/vm/adopt-plugins-e2e.sh --billed <vm>` adopts a
  sandbox repo with `adopt.sh --scope project` and runs one real `claude -p`
  init-message probe, which is why it needs `--billed`.
- **Update lifecycle.** `bash scripts/vm/lifecycle-update-e2e.sh <ref> [--update-budget <secs>] [--purge-state]`
  installs, runs `himmel-update.sh` twice with six sanity probes in between (the
  second run must be idempotent and finish inside its budget, 180 s by default),
  then uninstalls and checks for residue. A failed verdict is recorded and the run
  keeps going; the `RESULT:` line names every reason. It needs a local VirtualBox
  clone, or `--disposable-machine` (below), and is never run from CI. With
  `--disposable-machine` it uses no VM: it makes the user `himmel-lc`, with
  passwordless sudo, on the machine it runs on and uses that user as the guest.
  Use that flag only on a machine you throw away afterwards. The machine needs
  `node` in `/usr/local/bin` or `/usr/bin`.

The last four take the vm-lock, restore `suite-ready-v4`, and restore and power
the VM off afterwards on every exit path.

**Install and update on your own machine.**
`bash scripts/vm/install-update-e2e.sh [--from <old ref>] [<commit>]` runs a fresh
project-scope install and uninstall, then `git pull` and `himmel update` on an
install of an older release and an uninstall that must leave no Himmel command or
plugin. The install runs in the machine's own home folder, the update in a second
one. The listings of what changed compare file names only, so a change inside a
file that stays does not show. It runs over ssh on the `ssh` entry of
[`vm.places`](vm-mode.md#test-places), a throwaway Linux machine or Mac VM with
git, node, jq, python3 and claude; it refuses a machine that already has Himmel
or Claude settings, and starts nothing when no place is set. It makes no model call.

**Record-once model check (opt-in).** `scripts/vm/replay-poc-check.sh` runs the
trivial headless `claude -p` dispatch through `scripts/vm/lib/model-replay.sh`:
the first run records the model's artifact (one call), later runs with the same
model, prompt and `scripts/lib/claude-headless.sh` replay it with no model call
(`HIMMEL_REPLAY_MODE=auto|record|replay-only`; evidence in
`$HIMMEL_REPLAY_ROOT/evidence/last.json`). It replays only the inputs it keys on,
so do not widen it to checks whose point is live plumbing.

The upgrade-path counterpart `scripts/test-luna-upgrade-vm.sh [user@host] [port]
[identity]` stages the real
`templates/luna-second-brain/` to the VM and proves the `/luna-upgrade` ENGINE
(`templates/luna-second-brain/scripts/upgrade.sh`): it runs the shipped hermetic engine suite + a real
scaffold→rollback→upgrade roundtrip (asserts owned files refresh, user content is
preserved byte-identical, the version stamp advances, and a re-run is
idempotent). Deterministic: no claude call. It runs the suite + roundtrip under the Ubuntu guest shell (`… 2222 …`).

The engine's real deps are a **working python + git + sha256sum**, NOT `node`
(it is never invoked). A bootstrap-floor Linux
VM lacking python3 gets a best-effort `sudo apt-get install python3` (scoped
NOPASSWD).
Both VM e2e scripts exit 3 (not 1) when the VM is unreachable.

### Skill-pass VM e2e

`python scripts/test-luna-upgrade-skill-vm.py` (`--help` for options) is the
**dogfood path**: it drives the `/luna-upgrade` SKILL via an interactive
`claude` session on the test VM (the `ubuntu_new` registry entry; see
"Pointing himmel at your VM" below) against a scaffolded old-version vault
and asserts the upgrade roundtrip on filesystem state. Where `test-luna-upgrade-vm.sh`
invokes `upgrade.sh` directly (deterministic, no claude call), this probe exercises
the full user-facing path: the same `/luna-upgrade` a real adopter hits. It
builds on the central VM control SDK (`scripts/lib/vmsdk.py`: `sync_repo` /
`install_plugin` / `drive_claude`).

Exit codes: `0` pass · `1` assertion failed · `3` environment (VM unreachable,
`claude` not installed / not authenticated, plugin-install env-block); exit 3
is **not a defect**.

**NON-GATING**: a local on-demand probe only. It is NOT wired into pre-push /
pre-commit / PR CI: LLM-in-the-loop, VM-dependent, and billing-consuming means
it must never block a merge. Requires the `ubuntu_new` VM up with an authenticated
`claude`.

### Try an install change for real, while building

Run this in your worktree. Nothing has to be committed or pushed:

```bash
bash scripts/vm/try-install.sh --billed
```

It copies the worktree to a Boat sandbox and installs it there in six cases side
by side: for the whole account and for one project, each with a current Claude
Code, one below the minimum and one that gives no version. Each case installs
twice, the second time with the current version. It is red when a first run that
stops has changed something, when the second run fails or leaves himmel-ops out,
and when it leaves the project uncommitted. Nothing signs in, and nothing is
installed on your computer. The plugin list is shortened, and third-party
marketplaces are not tried.

It needs the same set-up as `scripts/vm/boat/boat-pool.sh`; `--billed` is your
consent to the run. The sandbox stays warm for half an hour, so the next try starts
faster, and is then deleted. Name cases to run only those, for example
`project-old`. A full run is remembered for the install files it saw, and the
check before a PR says whether the head's install files were tried.

### Which service the pool rents

With `vm.places` unset, `boat-pool.sh` uses Boat alone. Once it is set (see
[vm-mode.md](vm-mode.md)), the pool rents only what it lists:

| `boat` and `instabox` in the list | What the pool does |
| --- | --- |
| Neither, or an empty list | Rents nothing |
| `boat` | Boat alone |
| `boat`, then `instabox` | Offers a `run` to InstaBox when the Boat pool is full, a machine, start or hour limit is reached, the next start would cost extra, or the wallet does not cover it |
| `instabox` | InstaBox alone, for `run`; no Boat setup is needed |
| `instabox`, then `boat` | Offers a `run` to InstaBox first; Boat takes it, before a job starts, when InstaBox refuses or is full |

Before anything is sent, gitleaks looks at it, whichever service is used: the
commit, changed and new files, the files of an upload check, files inside a `.tar`
and the words of the command. The rules are those of the default branch as you last
fetched it (InstaBox: as it is on GitHub now), or those of
the Himmel checkout when the folder has no default branch. A finding ends the start with exit
code 125, and so does a scan that cannot run. A commit that was scanned clean is not
scanned again. The scan does not use a `.gitleaksignore`; an inline `gitleaks:allow`
marker still counts. `scan --payload <dir> -- <words>` asks the same question without a
start; exit code 0 means nothing was found.

When the connection to a Boat machine breaks during a run with a time limit over ten minutes
(the default is 30), the pool connects to the same
run again until its time is over, and gives its whole output and its exit code; the command
is never started a second time. A run whose end nobody saw gives exit code 125 or 124, never
0, and its machine is deleted. The output comes when the command has ended. With a limit of ten
minutes or less, Boat keeps only 8 MiB of it; the pool then says that the output is not whole.

`run --worktree` keeps the output of a green run for a week. The same command for the same
files, with nothing uncommitted and the same point where the branch left the default branch,
is answered from it: the pool says when and where that run was green, prints its
standard output again and starts no machine. A red or broken-off run is never kept. `--again` starts a machine anyway,
for example to look for a test that fails by chance. Uploads (`--payload`), which the check
before a PR uses, `--model-key` and `fanout` always run.

`acquire` and `fanout` need Boat. `atOnce` and `startsPerDay` of the Boat entry
only lower the pool's own limits; without them Boat's limits are the only ones. A
`run` or `fanout` that gets no new start takes a warm machine, and waits up to an
hour for a busy one (`--wait-secs` sets another time). The InstaBox entry takes
these fields.

| Field | Value |
| --- | --- |
| `repository` | Public origin as `https://github.com/owner/repo`, without `.git` |
| `org` | Workspace ID from `bash scripts/vm/boat/instabox-money.sh` |
| `snapshot` | Optional; your own image: a clean Linux snapshot with the required tools and no private data |
| `policyDir` | Absolute directory of your suite runner's trusted `boat-fallback.sh` and private `stay-on-boat` ticket list |
| `atOnce` | Your maximum machine count |
| `startsPerDay` | Your maximum daily start count |
| `maxCredit` | The most credit, in dollars, that may ever be used; without it only the plan's allowance is used |
| `never` | Optional; `["unpublished"]` keeps unpublished commits off InstaBox |

The pool names one test-machine image for both services, `TEST_IMAGE` in
`scripts/vm/boat/boat-pool.sh`. `snapshot` on a `boat` or `instabox` entry
replaces it. On Boat, `--from` or `--environment` of a call wins over both; a call
with either never goes to InstaBox. With no
image of that name on your account, Boat starts a plain machine and InstaBox is
refused before a start.

`never` on the Boat entry is obeyed the same way: a run it forbids goes to
InstaBox when that is listed and takes it, and is refused otherwise. With a
`never` there, `acquire` is refused.

A commit counts as published when the `origin` repository on github.com, asked at that moment
without a login, has it; a local note of an earlier fetch does not count. With
`unpublished` forbidden, Boat also refuses a worktree with a file marked
`assume-unchanged` or `skip-worktree`. Internal work is what has `INTERNAL` in a
branch name or commit message.
An `origin` address with a login in it publishes nothing. With `unpublished`
forbidden, Boat is sent the committed files, not the files as they lie in the
worktree. For InstaBox the public repository's main is read at that moment, and
fetched if this clone lacks it: changed files, commit messages and scan rules are
taken against it.

With `maxCredit` set, nothing starts once the credit used comes within the same
reserve of it, so a refill cannot raise what the pool may spend; without it the
pool uses only what the plan includes and stops there. A monthly spend cap at InstaBox
is only the most a month's use may go past the plan; it is no leave to spend bought
credit. A recording (`scripts/evidence/record-on-boat.sh`) follows the same rule and
refuses a start with a price. The upload check
leaves Boat out (`--no-boat`) when Boat's plan has 60 hours or fewer left or they
cannot be read; with InstaBox in the list the run then goes there.

`bash scripts/vm/boat/instabox-money.sh` says in plain words what is left of the
plan and of bought credit, and when the plan renews. Use it in place of InstaBox's raw
usage answer: the field `autoTopUp` there says that top-up is available, not that it is
on. The billing page decides.

Sign in to the InstaBox CLI separately. The pool rents only while the plan's
allowance or, with `maxCredit`, prepaid money is left and the spend cap is not near, with a small reserve kept back; a figure it cannot read refuses. Paid
starts the service has not yet rated count as spent. It asks for no paid start:
whether extra starts are on or off, the next start must be free and each start
window must have an included start left, so the included hour and day numbers
are a limit, and `startsPerDay` can only lower the day. It also wants what is left of the
allowance, and with `maxCredit` the credits too, above the reserve, and no overage; with extra starts on,
and `maxCredit` set, prepaid credit above the reserve is enough by itself. What InstaBox says may still be used before the
spend cap stops machines must be above the reserve too. It counts the whole
workspace. Two computers that start at the same moment can both pass that count,
and with extra starts on the service may then charge for the second start; that
holds for a recording too.
When the included starts of a minute, an hour or a day are used up, the pool says which and when
new ones come, and the run goes on to Boat where that is listed. It does the same when InstaBox itself refuses the start
for its rate limit and its list of machines shows none of that name. If the usage then
shows no full window or cannot be read, the reason and the time come from that refusal.
It never changes these settings. Of each output stream of a run it brings back at
most the last 16 MiB.

The branch or commit must name a ticket. A worktree without a branch name goes by
its commits and by the branches that hold its commit. A worktree whose head moved
while its files were being checked, or that has a file marked `assume-unchanged` or
`skip-worktree`, is refused. When the shared policy refuses, the message ends with
the rule in one word. The pool checks
`~/.himmel/state/never-boat` and runs the same `insta_may` function as
the suite runner. Use only a helper you trust to run locally. It and its
directory and list must be yours, no link and not writable by others.
Without that helper or either list, nothing goes to InstaBox.

An unpublished head can go if the shared policy clears the change. From a
clean worktree only what its committed tree changes on top of the public main is sent,
without the commits and their messages; the machine fetches the rest from GitHub and
checks that it has the same tree. An upload check's pack must also match the head and base. A published worktree head is fetched by the machine
itself. Internal changes (`INTERNAL` in a
branch name or message) and changes
that the runner flags as guard code stay off InstaBox. An unpublished change to
a file of `scripts/ci/ci-trust-paths.txt` on main, or to a hook, gate, fence,
harness setting or scan rule, runs on Boat only. The pool passes the caller's
`GUARD_CHANGE` word to your policy. A `run` with `--boat-only` never goes to
InstaBox; the upload check uses it only for the model replay job. The snapshot must run
Ubuntu 24.04 or 26.04 and meet the upload check's package pins for that
release. A failed transfer, uncertain start or failed
command never switches services.

The machine is deleted after the command and has a server expiry in case
the caller disappears. The upload check still records `place=boat` with
an `instabox-` prefix on the machine. The pool reports the actual provider,
machine, commit and exit code. The upload check still judges its own result.

Each machine a `run` uses leaves one line in `~/.himmel/vm/boat-pool/uses.jsonl`, for
all pools of this computer: service, machine, pool, ticket, branch, commit, begin, end,
minutes and exit code. The minutes at InstaBox last from the start of the machine to its
deletion; at Boat they are the time the run held the machine, without the time it then
stays warm. A run that was killed outright leaves no line. The file stays on this computer.

The sandbox recipe (`scripts/vm/boat/golden-recipe.sh`) installs `nodejs` from NodeSource, which brings npm along.
Ubuntu's own `npm` package conflicts with it, so do not add it to the package list
([NodeSource](https://github.com/nodesource/distributions)).

### A Mac when your own is busy

`boat-pool.sh run --mac` rents a Mac at InstaBox for one run and deletes it afterwards.
The checks of what may leave your computer are the same as for a Linux machine. It needs
InstaBox's Pro plan, InstaBox in `vm.places`, an `instabox` program that knows
`--per-minute`, and a setting of its own; without it no Mac is rented:

```bash
himmelctl config set vm.rentedMac '{"snapshot": "my-mac", "minutesPerDay": 50}' --json
```

| Field | Value |
| --- | --- |
| `snapshot` | Your own Mac image: clean, with the tools your tests need and no private data |
| `minutesPerDay` | The most Mac minutes this computer may rent in 24 hours. A running Mac counts with all the minutes it may take |

InstaBox bills by the second, 0.02 dollars a minute for the small size (looked up on
2 January 2027), so 50 minutes a day are about 1 dollar. A run may take 10 minutes unless
a `--timeout` follows `--mac`; the machine ends by itself at most four minutes later, also when the caller is gone.

Build the image once, with a small Mac, and look at the price first:

```bash
instabox create --name mac-image --template macos --per-minute --vcpus 6 --mem-mib 12288 --delete-after 1h --no-vault --secrets none
instabox exec mac-image --timeout 600 -- brew install bash coreutils flock gawk git gitleaks gnu-sed go jq node oven-sh/bun/bun ripgrep shellcheck shfmt tmux uv
instabox snapshot save mac-image --name my-mac
instabox rm mac-image --yes
```

If you have a Mac of your own whose test runs take turns (`scripts/station-ops/mac-run.py`),
`mac-test.sh` picks the place. When a run has waited there for 15 minutes, the test goes to a
rented Mac; otherwise, or when no Mac can be rented, to yours:

```bash
bash scripts/vm/mac-test.sh <ssh name> <mac-run.py there> '<command on your Mac>' -- <options and command of the run>
```

What follows the first `--` goes to `boat-pool.sh run --mac`, for example
`--billed --worktree <worktree> -- /bin/bash <test>`. The exit code is the test's.
Exit code 125 from the rented side means that it could not run there, and your Mac gets the run.

### Your own limits on Boat

Boat reports your plan's limits. How much of them himmel may use is written in
`~/.himmel/vm/boat-limits.json`, one entry per plan key as Boat names it. The
numbers here are made up:

```json
{"your-plan-key": {"share": 0.6, "day_share": 0.8, "active": 3, "usd_hour": 0.25}}
```

- `share`: the part of each of Boat's start limits (per minute, hour and day) you
  use. Above 0, at most 1.
- `minute_share`, `hour_share`, `day_share`: optional, replace `share` for that
  window.
- `active`: how many sandboxes run at once, a whole number from 1.
- `usd_hour`: dollars per hour of a default-size sandbox (a small one counts
  half). `boat-run.sh` needs it for its dollar budgets and starts nothing without
  it.

A file that exists, and its folder, must be yours, not writable by group or
others, and not a link. Where the file is read, an entry that is unusable starts
nothing and the message names the file. Without an entry, a plan approved by an
`oc6` record gets half of Boat's limits and one sandbox at a time in the warm
pool; a single run of any other plan starts nothing. The warm pool reads the file
for `oc6` plans only.

By default a start is admitted only while Boat's extra starts are on `fail` and
the next start is free. To pay extra starts from a prepaid wallet instead, the
newest `oc1` record says `"extra_starts": "wallet"`, `"auto_topup": "off"` and
`"wallet_dollars"`, your balance at most. A start is then admitted while Boat
reports the mode `wallet`, extra starts on the invoice are off, the balance is not
above the recorded one and the next start's price is not above the balance; a paid
start counts against Boat's limits with wallet.
When the included starts are used up and the balance is too small, the refusal
`starts-used-up` says how many starts that were and when the next one frees.

### Security-posture audit

`python scripts/lib/vm_posture.py <vm> [--json]` runs a fixed battery of
**read-only forensic checks** over the `vmsdk.VM` SSH layer and prints a
severity-grouped report (authorized_keys, listening sockets + NIC, auth.log
non-local logins, sudoers NOPASSWD, IP-forwarding). It is hermetically tested
(no VM needed to run `test-vm_posture.py`) and read-only: re-running changes
nothing on the guest, and it never powers the VM on or off. Exit `0` = no FAIL;
`1` = a real violation; `3` = VM unreachable (bring it up first); `4` =
non-ubuntu guest (Ubuntu only). It audits *security posture* only, not whether
claude is installed or the vault is present.

### Install-provenance round trip

`bash scripts/vm/provenance-roundtrip.sh <ref> [--expect-red] [--purge-state] [--profile core|all]`
checks that an uninstall removes exactly what the install brought. It runs on
a `himmel-ar-N` linked clone of the test VM. It first takes a clone slot and the
`vm-lock.sh` lock, then restores the clone to `suite-ready-v4` and stages the
repo at `<ref>` into the guest. On the guest it then:

1. seeds a HOME with the user's own state (`scripts/vm/lib/seed-provenance.sh`);
2. takes inventory A;
3. installs at project scope, then at user scope;
4. takes inventory B;
5. uninstalls through `himmelctl uninstall --yes`;
6. takes inventory C;
7. runs the semantic checks (`scripts/vm/lib/assert-provenance.sh`).

Each install and the uninstall run under a fixed `env -i`. The harness prints
that environment on its `[env]` line.

On exit it always powers the clone off, restores the snapshot and releases the
lock. That covers success, failure and interrupts.

The uninstall step goes through `himmelctl`, not a bare `scripts/uninstall.sh`,
for two reasons:

- The seeded `~/.claude.json` is the uninstaller's live-operator marker.
- The harness never sets the real-HOME override.

Every CHECK line is tagged with a direction:

- **too-much**: user state the uninstall removed or changed.
- **too-little**: himmel state it left behind.
- **identity** / **ledger**: neutral.
- **precondition**: a harness requirement that must hold for the run to mean
  anything. A FAIL blocks green but is in neither RED count.

Every summary and `RED complete` line names its variant
(`profile=… uninstall=plain|purge-state`), because the two uninstall forms
remove different state. Run both.

A failed uninstall is itself a result, not a harness failure. The harness:

- prints `uninstall-exit rc=<n> halted-at=[N/8]` on its own line;
- still takes inventory C and runs the checks;
- tags each FAIL as `pre-halt` or `post-halt`.

A check is post-halt when the only uninstall step that could remove its item
never ran. Only pre-halt FAILs count toward the two directions.

If the uninstall fails and prints no `Halted at:` line, that stays a harness
failure (exit `2`).

Under `--profile all` the seed step also drops executable stubs at
`~/.local/bin/qmd` and `~/.local/bin/graphify`. `suite-ready-v4` ships neither
tool, and scheduling the qmd cadence needs `qmd` on `PATH`; without
it the install exits 1 before any crontab line exists. With
the stubs both installs succeed, the harness captures `crontab -l` at
inventory B, and `cadence-crontab-armed-at-B` (direction `precondition`)
requires a `# HIMMEL-Pipeline` and a `# HIMMEL-Qmd` line
there. A missing line fails that check, and the run cannot go green, but the
FAIL is in neither RED direction: it means the harness cannot observe the
cadence removal, not that the uninstall is wrong. A failed install ends the
run (exit `2`) under both profiles.

The stubs are the user's own pre-existing files, not himmel's. They are seeded
into inventory A, so the uninstall must leave them alone:
`user-stub-<tool>-survives` (direction `too-much`, group `stub`) fails if either
is removed, and neither counts as himmel residue.

**Limit:** the stubs prove that a cadence is scheduled and removed. They do not prove
that a cadence run works, because the real qmd needs the fork build plus about
2.1GB of models.

The seed step also plants user state for the two `--purge-state` targets:
`~/.claude/channels/telegram/{.env,access.json}` and
`~/.claude/handover/bridge/state.json` (recorded in `state.list`). A plain
uninstall must keep all of it (`state-kept:<path>`, direction `too-much`); with
`--purge-state` it must remove all of it (`state-purged:<path>`, direction
`too-little`). State paths never count as residue in either variant, so the two
variants now differ.

Exit codes:

- Normal mode: `0` means every check passed, `1` means any FAIL.
- `--expect-red`: `0` means both directions failed (`RED complete`), which is
  the pre-fix proof. `1` prints `RED incomplete: <direction> direction missing`.
- `2` in either mode: a usage error, a failed guest step or a failed
  precondition.

`VBOXMANAGE_PATH` (or `HIMMEL_VM_AR_LIVE=1`) must be set explicitly.

**STATION-ONLY**: it needs a real VM, so it never runs in CI. Its hermetic
twin, `scripts/vm/test-provenance-roundtrip-dry.sh`, fakes `VBoxManage`,
python and `ssh`, and does run in CI.

---

## Pointing himmel at your VM

The VM scripts look up each guest by its VirtualBox name in
[the VM registry](#the-vm-registry).
The shipped Ubuntu entry is `ubuntu_new`, on host port `2222`, guest
user `himmel`:

- The skill-pass probe drives the VM named `ubuntu_new`, so give your VirtualBox
  VM that name, or add your own registry entry and drive it through `vmsdk.py`.
- The after-report clones (`himmel-ar-N`) are linked clones of the
  `ubuntu_new` VM. Set `vm.pool` in `~/.himmel/config.json`
  (`source`, `snapshot`, `prefix`, `max`) to change the source VM, baseline
  snapshot, clone name prefix or clone count; `HIMMEL_VM_AR_SOURCE_VM`,
  `HIMMEL_VM_AR_SNAPSHOT` and `HIMMEL_VM_AR_MAX` override it per run. Extra VMs
  go in `vm.registry` (name → object with a non-empty `os` and an integer
  `ssh_port` in 1..65535). A `user`, `user_env` or `pass_env` it leaves out
  comes from the shipped entry of the same name, else from `ubuntu_new`.
  The clones log in with the user and password of the source VM's registry
  entry, so a VM with another name needs its own entry. For another account,
  add that entry with a literal `user` to `scripts/lib/vms.json`: the clone
  scripts read only that file, not `vm.registry`. `vm.pool.source` does not
  reach the `himmel-bvl-N` clones; they follow `HIMMEL_VM_AR_SOURCE_VM`.
- The desktop provisioner requires `--vm-name <name>`. Never point it at
  the headless `ubuntu_new` cloud image.
- `vm.mode` in `~/.himmel/config.json` says where the VM proof runs: `local`
  (the default) is `localhost:2222`; `remote` names an ssh target. See
  [vm-mode.md](vm-mode.md).
- `scripts/lib/vbox.py` resolves `VBoxManage` via `PATH`; set
  `VBOXMANAGE_PATH` when it is not on `PATH`. An explicit `VBOXMANAGE_PATH`
  always wins.

### The VM registry

`scripts/lib/vms.json` is a JSON object keyed by the VM's VirtualBox name.
To register a guest, add an object under its name with the following fields.

| Field | When needed | Meaning |
|-------|-------------|---------|
| `os` | Always | Guest operating system. Use `ubuntu` for the supported VirtualBox guests. |
| `ssh_port` | Always | Host loopback port forwarded to the guest's SSH port. Give each guest its own port number. |
| `user` | Required by `launch-guest.sh` and after-report clones | Guest login name. Takes precedence over `user_env`. |
| `user_env` | When `user` is absent | Name of the environment variable holding the guest login. |
| `pass_env` | Always | Name of the environment variable holding the guest password. Keep the password out of the registry. |

Set the variables in the primary checkout's `.env`. To start the guest and
check its SSH connection, [prepare the Python environment](#vmsdkpy-python-environment)
and run `~/.himmel/vm-venv/bin/python scripts/lib/vmsdk.py <vm> up`.

After-report clones use the source account described above and their own port
forwards. They need no extra rows. [Tart VMs](#mac-vms-tart) use a separate
registry at `~/.himmel/vm/tart.json`.

### Ports and guest types

Keep NAT port forwards on loopback (`127.0.0.1`), set with `modifyvm` so they
survive a power cycle. Run one VM at a time. After-report clones are the exception: each has its
own port, so they can run together.

Two guest types are supported: an Ubuntu **desktop** guest set up by
`ubuntu-vm-setup.py`, and an Ubuntu **server** cloud image provisioned by
cloud-init.

---

## Ubuntu desktop guest

### VirtualBox Configuration

| Setting | Value |
|---------|-------|
| Network | NAT |
| Port forwarding | Host `2222` → Guest `22` |
| Clipboard | Bidirectional (persistent via `modifyvm`) |
| Guest Additions | `virtualbox-guest-utils` + `virtualbox-guest-x11` |
| Display session | X11 (Wayland disabled — required for clipboard + full-screen) |

### Credentials

Read from `.env`:
- `ubuntu_vm_user`: SSH username
- `ubuntu_vm_pass`: SSH password (also used for sudo)

### SSH Key

Generated at `~/.ssh/id_ed25519` (ED25519). Public key copied to VM's `~/.ssh/authorized_keys`.

### Connect

```bash
ssh -p 2222 <ubuntu_vm_user>@127.0.0.1
```

### Start VM

```bash
VBoxManage startvm "<vm>" --type gui        # with a window
VBoxManage startvm "<vm>" --type headless   # no window
```

Full-screen: `Right Ctrl + F`

### Automate via Paramiko

```python
import paramiko, os
from dotenv import load_dotenv

load_dotenv()
client = paramiko.SSHClient()
client.set_missing_host_key_policy(paramiko.AutoAddPolicy())

# Password auth
client.connect("127.0.0.1", port=2222,
               username=os.environ["ubuntu_vm_user"],
               password=os.environ["ubuntu_vm_pass"])

# Key auth (after setup — no password needed)
# client.connect("127.0.0.1", port=2222,
#                username=os.environ["ubuntu_vm_user"],
#                key_filename=os.path.expanduser("~/.ssh/id_ed25519"))
```

> Install: `pip install paramiko python-dotenv` into a venv (see "vmsdk.py
> Python environment" below).

---

## From-Scratch Setup

Run the setup script (handles everything automatically):

```bash
python scripts/machine-setup/ubuntu-vm-setup.py --vm-name my-ubuntu-vm
```

**Prerequisites before running:**
1. Ubuntu VM created in VirtualBox
2. NAT port forwarding configured: host `2222` → guest `22`
3. VM booted and SSH accessible
4. `.env` has `ubuntu_vm_user` and `ubuntu_vm_pass` set

### What the script does

It installs the guest additions, masks sleep, forces an X11 session with GDM3
auto-login, copies your SSH public key, installs the scoped NOPASSWD sudoers
drop-in described above, and sets the bidirectional clipboard from the host (the
VM goes off, then on). The numbered steps are in
`scripts/machine-setup/ubuntu-vm-setup.py`.

---

## Power Management (no sleep)

```bash
sudo systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target
systemctl status sleep.target   # verify: masked
```

---

## Ubuntu server cloud-init guest

A Ubuntu **server** cloud image driven entirely by cloud-init; there is no
desktop session, guest additions, or X11 on it. `<vm>` below is your VirtualBox
VM name (see "Pointing himmel at your VM").

### VirtualBox Configuration

| Setting | Value |
|---------|-------|
| Guest | Ubuntu 24.04 noble server cloud OVA (`noble-server-cloudimg-amd64.ova`) |
| Network | NAT (`--nic1 nat`) |
| Port forwarding | Host `2222` → Guest `22`, added in a **separate** `modifyvm` call (below) |
| Provisioning | cloud-init NoCloud seed ISO, attached at IDE port 1 device 0 |

### Import + NIC

```bash
VBoxManage import noble-server-cloudimg-amd64.ova --vsys 0 --vmname <vm>
VBoxManage modifyvm <vm> --nic1 nat
VBoxManage modifyvm <vm> --natpf1 "ssh,tcp,127.0.0.1,2222,,22"
```

Keep the NIC and the `natpf1` rule in **two separate `modifyvm` calls**: a
combined `--nic1 nat --natpf1 ...` call aborts on a "rule exists" error (e.g. a
re-run) and leaves the NIC on its prior (bridged) setting.

### Cloud-init seed

The NoCloud seed ISO (`cidata.iso`) is built with `pycdlib`, so the host needs
no `genisoimage` / `cloud-localds` (and no sudo to install them), via
`scripts/machine-setup/make-cloudinit-seed.py` (run it from the
`~/.himmel/vm-venv` venv; see "vmsdk.py Python environment" below). The
primary checkout's `.env` already carries `ubuntu_vm_pass`, so this needs no
password flag at all:

```bash
~/.himmel/vm-venv/bin/python scripts/machine-setup/make-cloudinit-seed.py --user himmel
```

`user-data` provisions the `himmel` user with the host's
`~/.ssh/id_ed25519.pub`, NOPASSWD sudo, and packages `git jq curl rsync
openssh-server`, **not** `nodejs`; that's installed afterwards via `apt` (see
"Snapshots" below). There is no `--password` argv flag (a plaintext argument
would leak via shell history and `ps`), so pass `--password-hash` for a
precomputed hash, or `--password-file <path>` for a plaintext file, hashed
in-process and never printed or logged. Do **NOT** pass the plaintext as an
inline env assignment (`ubuntu_vm_pass=... python ...`): that lands it in
shell history and the process environment just the same; rely on the `.env`
fallback (above) instead. That password is for the **VirtualBox VM window
only**: the guest's `ssh_pwauth` stays off (SSH accepts the pubkey alone)
unless you also pass `--allow-password-ssh`. `--dry-run` prints the generated
`user-data` (passwd line redacted) without writing the ISO.

`user-data` also prefers post-quantum hybrid SSH key exchange on the guest.
It installs `/usr/local/sbin/himmel-pq-kex`, which runs once from `runcmd`
and writes `/etc/ssh/sshd_config.d/90-pq-kex.conf` with a `KexAlgorithms`
line:

- The candidates are `mlkem768x25519-sha256`, `sntrup761x25519-sha512` and
  `sntrup761x25519-sha512@openssh.com`, in that order.
- The script keeps only the names the guest's OpenSSH lists in `ssh -Q kex`.
  `sshd` has no `-Q`, but the client and server of one OpenSSH build support
  the same KEX names. An unsupported name would make `sshd` refuse to start.
- `curve25519-sha256,curve25519-sha256@libssh.org` always comes last. It is
  the fallback for `vmsdk.py`: `~/.himmel/vm-venv` runs Paramiko 5.0.0, which
  has no post-quantum KEX.
- The script checks the file with `sshd -t`, then runs
  `systemctl reload-or-restart ssh`. If `sshd -t` rejects the file, the script
  deletes it and does not reload, so the guest keeps OpenSSH's default KEX.

Which hybrid the guest selects depends on its Ubuntu release:

| Guest | OpenSSH | Selected `KexAlgorithms` |
|-------|---------|--------------------------|
| Ubuntu 26.04 LTS `resolute` | 10.2p1 | `mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com,curve25519-sha256,curve25519-sha256@libssh.org` |
| Ubuntu 24.04 `noble` | 9.6p1 | `sntrup761x25519-sha512@openssh.com,curve25519-sha256,curve25519-sha256@libssh.org` |

Paramiko 5.1.0 added `mlkem768x25519-sha256` (`KexMLKEM768X25519`). Once the
guests run Ubuntu 26.04 or later and `vm-venv` runs Paramiko 5.1.0 or later,
the classical curve25519 fallback can be dropped.

Attach the written ISO as a virtual DVD at IDE port 1 device 0:

```bash
VBoxManage storageattach <vm> --storagectl IDE --port 1 --device 0 \
  --type dvddrive --medium /path/to/cidata.iso
```

### Snapshots

- `clean`: post-cloud-init baseline (guest booted, seed packages applied:
  `git jq curl rsync openssh-server`; no `nodejs`).
- `clean-tools`: `clean` + `nodejs` installed afterwards via `apt`.

```bash
VBoxManage snapshot <vm> restore clean
```

#### Newest good snapshot and the maintenance run

Read the newest good snapshot of a VM from one file before you name a snapshot in a brief or restore one:

```bash
cat ~/.himmel/state/vm-maintain/newest-good.tsv
```

One line per VM: `<vm>`, `<snapshot>`, `<utc time>`, tab-separated. The file is written only by `scripts/vm/vm-maintain.sh`.

```bash
bash scripts/vm/vm-maintain.sh run <vm>
bash scripts/vm/vm-maintain.sh probe <vm>
bash scripts/vm/vm-maintain.sh openrouter <vm> [--model ID] [--key-name NAME]
```

`run` takes the vm-lock, boots the VM from its current state (no restore), runs `apt update` and `apt upgrade`, brings claude to the pin in `scripts/machine-setup/installer-pins.sh`, brings codex to npm latest, powers off, snapshots in place as `maint-YYYYMMDD-HHMM`, records it, and deletes `maint-*` snapshots beyond the last 3. A failed step prints `FAILED <step>`, takes no snapshot and leaves the record alone; the VM is powered off either way. Set `HIMMEL_VM_LOCK_WAIT=<seconds>` to wait behind another worker.

`vmsdk` cannot scan a powered-off VM for host `.env` files, so the plain `run` uses the `vmsdk` verb `scan-down-snapshot <name>`: it scans the running guest, powers it off and then snapshots. A secret-bearing file stops the run with `FAILED secret-scan <files>` before power off and before any snapshot. `run <vm> --no-secret-scan` powers off and snapshots with no scan: use it only by hand, after checking the VM holds no host copy (the run itself copies nothing from the host), never as a standing command and never in a schedule.

`probe` reads the login files in the guest, makes no model call, is silent when no Claude login is stored and the codex login is live, reads the VM's current state only (it does not probe each saved snapshot), and otherwise prints the exact command that puts it right (`claude auth logout` for a stored Claude login), paging the operator once per CLI. For codex, "live" means not provably expired; a token revoked on the server side only shows on a real turn.

`openrouter` moves the guest's codex off the ChatGPT device sign-in, which expires, onto an OpenRouter API key, which does not. It takes the vm-lock, boots the VM, writes a marked block into the guest's `~/.codex/config.toml` (`model_provider = "openrouter"`, the model, and a `[model_providers.openrouter]` table with `base_url = "https://openrouter.ai/api/v1"`, `wire_api = "responses"` and `requires_openai_auth = true`), then signs codex in with `codex login --with-api-key`. The key is resolved by name on the station (`OPENROUTER_API_KEY` by default, `--key-name` for another) and reaches the guest only on the ssh stdin, so it is on no command line and in no log. Do not use this command on a test machine: it stores the key in the guest, and the next `run` snapshots it. Your other config lines stay; a top-level `model` or `model_provider` gives way to the block, and a `[model_providers.openrouter]` table of your own stops the run with `FAILED openrouter-config`. The default model is `openai/gpt-6.2-sol`; `--model` picks another OpenRouter id. A re-run leaves the config byte-identical and replaces the stored key. The run ends with the probe and powers the VM off; the next `run` snapshots the result. `requires_openai_auth = true` is what makes codex send the stored key: without it codex sends no `Authorization` header. The probe reads codex as live when it is set to this provider and holds an API key, and an expired codex login names this command as the fix.

A snapshot that holds a login is never cloned: maintain and snapshot the VM in place.

#### Scheduled maintenance

`scripts/vm/vm-maintain-cadence.sh` runs the maintenance for every test VM on a schedule. It is pure code: no model turn and no paid call.

```bash
bash scripts/vm/vm-maintain-cadence.sh run [--vms a,b]
bash scripts/vm/vm-maintain-cadence.sh arm [--day 0-6] [--time HH:MM]
bash scripts/vm/vm-maintain-cadence.sh status
bash scripts/vm/vm-maintain-cadence.sh disarm
```

`run` takes the VMs one at a time (default `ubuntu_new`, or the comma list in `VM_MAINTAIN_VMS`). For each it runs `vm-maintain.sh run`, which scans for host secrets before power off and never takes `--no-secret-scan` here, then `vm-maintain.sh probe`, which prints the exact command for a stored Claude login or an expired codex login and pages the operator once per CLI. A VM another worker holds past `VMCAD_LOCK_WAIT` seconds (default 1800) is skipped with a line and retried on the next pass. A failed step stops the pass with `CADENCE FAILED vm-maintain <vm> <step>` and one page; the station update does not run. After the VMs it runs `scripts/himmel-update.sh`, whose VM-proof gate still applies, and a package that needs `sudo` prints its command instead of running it. While any worker is live it does nothing and logs `DEFERRED station-update`; a held chief lock and a provably dead lock do not count, and a failed census counts as live. A failed update is `CADENCE FAILED station-update`.

`arm` installs one crontab entry (default Sunday 03:30) and a runner that carries `PATH` and the handover root; nothing runs until you schedule it. `status` shows whether it is scheduled and when it last ran; `disarm` removes only this entry. The last pass is in `~/.himmel/state/vm-maintain/cadence-last-run.log`.

### Connect

```bash
ssh -p 2222 -i ~/.ssh/id_ed25519 himmel@127.0.0.1
```

Stage a worktree for testing with **two** rsync calls, since `scripts` and
`docs/setup` need different destination shapes (a single call syncing both
source dirs to `/tmp/<name>/` would land `docs/setup` as `/tmp/<name>/setup`,
not the `/tmp/<name>/docs/setup/` the fixtures expect):

```bash
rsync -az --delete --exclude .git -e "ssh -p 2222 -i ~/.ssh/id_ed25519" \
  <worktree>/scripts himmel@127.0.0.1:/tmp/<name>/
rsync -az --delete --mkpath -e "ssh -p 2222 -i ~/.ssh/id_ed25519" \
  <worktree>/docs/setup himmel@127.0.0.1:/tmp/<name>/docs/
```

`--mkpath` (rsync ≥3.2.3; Ubuntu 24.04 ships 3.2.7) creates the missing
`/tmp/<name>/docs/` destination directory; no separate guest-side `mkdir -p`
needed. The guest needs `node` on `PATH` for the hermetic-PATH fixture, and
this lands `docs/setup/settings-template.json` at
`/tmp/<name>/docs/setup/settings-template.json` for `uninstall-plugins.sh` to
find.

A rebuilt or snapshot-restored guest has a new host key. The VM tooling and the
host-driven VM suites (`test-install-symmetry-vm.sh`, `test-luna-upgrade-vm.sh`,
`test-tarball-install-vm.sh`, `vm/upgrade-path-e2e.sh`, `vm/over-install-e2e.sh`)
keep one known_hosts file per VM at `~/.himmel/vm/known_hosts/<vm name>`
(host-key checking stays on, `accept-new`), and `vmsdk.py restore` deletes that
VM's file after the snapshot readback succeeds, so a restore needs no
`ssh-keygen -R`. A restore done outside vmsdk (raw `VBoxManage snapshot restore`)
leaves the stale file, so the next run fails loud with `host key changed` and
names that one file; delete it. For the local VM (`localhost` or `127.0.0.1` on a
port `scripts/lib/vms.json` assigns) the host's own `~/.ssh/known_hosts` is not
read or written; a remote target, or a run where python3 or `vms.json` cannot be
read, falls back to it with `accept-new`. A suite whose probe cannot connect prints one of three
classes with ssh's own text: `host key changed`, `key refused` (the guest
rejected the key) or `no route or timeout` (the VM is off or the port is wrong).
The vm.mode default target is `himmel@localhost` (the guest user from
`scripts/lib/vms.json`), so a no-argument suite run needs no spelled-out user.
Wrap a scripted run in `trap '<power off>' EXIT` so the guest always powers
off.

### vmsdk.py Python environment

`vmsdk.py` needs `paramiko` + `python-dotenv`. A distro system python is often
externally-managed (PEP 668), so `pip install` against it fails. Use a
dedicated venv instead:

```bash
python3 -m venv ~/.himmel/vm-venv
~/.himmel/vm-venv/bin/pip install paramiko python-dotenv pycdlib
```

Drive the guest with `~/.himmel/vm-venv/bin/python` (any script that imports
`vmsdk`), not the bare system `python3`.

### Operator rule

Destructive suites (`uninstall`, install/uninstall symmetry) run **WET only
inside this guest**: restore the `clean` snapshot first, never on a station.

## Leases and orphaned VMs

A test VM left running after its worker is gone holds gigabytes of station memory
and nothing stops it. Every running test VM is therefore either **owned** or an
**orphan**, and `scripts/vm/vm-lease.sh` tells which.

A running VM is owned when one of these holds it:

- an active CI runner unit (`himmel-ci-<i>`);
- a live `vm-lock.sh` holder;
- a lease: a live, unexpired holder file under `~/.himmel/vm/leases/<vm>/` from the
  VM's current boot. A holder from an earlier boot never counts.

**What takes a lease.** `vmsdk.py` takes one on `up` and on the first SSH
connection to a VM, and `down` drops it. `launch-guest.sh` takes one before it starts the run (a failed take warns and
the launch goes on). The holder is the calling session or process. The lease lasts
240 minutes from its last renewal and dies with its holder. A VM in its first 5 minutes
with no holder reads `booting`, not orphan.

**Holding a VM by hand.** To keep a VM up with no worker on it:

```bash
bash scripts/vm/vm-lease.sh take <vm> --operator --ttl <minutes>   # 1 to 10080
```

The hold ends at its TTL. `drop` removes only the calling session's own holder, never
an operator hold: to end one early, take it again with `--ttl 1`.

**Reading it.** `bash scripts/vm/vm-lease.sh status` prints one line per running VM
and changes nothing:

```text
<vm> owned <ci|vmlock|lease|booting> <who> <age>m
<vm> orphan <nolease|dead|expired|ssh-only> <age>m
<vm> unknown <why>
```

`ssh-only` is an orphan with an open connection on its SSH forward. A VM that could
not be read is `unknown`, never an orphan. It exits 4 when the VMs cannot be read
and 5 on a host with no VirtualBox. Station VMs, peer-job clones and non-`himmel-*`
VMs outside the registry are out of scope.

**The chief tick.** Every 120 seconds (never under `TICK_FAST=1`) the tick starts
`vm-lease.sh tick` detached. That run writes `~/.himmel/vm/leases/.tick.last`, and the
tick reads it into two compact fields:

- `vms=<vm>:<who>:<age>m[,...]` lists the owned VMs.
- `vmorphan=<vm>:<reason>:<age>m|<vm>:unknown[,...]` lists the orphans.

Each field is absent when empty. A cache over 10 minutes old, missing or unreadable
reads `vmorphan=?`. A host with no VirtualBox reads `vmorphan=skip`, which the compact
line drops. `chief-wait.sh` wakes the chief when a VM enters `vmorphan=`. An orphan
growing older does not wake it, and neither does `vms=`.

**The doctor.** `himmel-doctor.sh` check C124 runs `vm-lease.sh status` under a
75-second bound. It WARNs on an orphan or an unknown VM and names the `take
--operator` fix. It WARNs when the VMs cannot be read and reports INFO on a host
with no VirtualBox. It changes no VM.

---

## Mac VMs (tart)

On an Apple-silicon Mac `vmsdk.py` drives [tart](https://tart.run) VMs, not VirtualBox:
`~/.himmel/vm-venv/bin/python scripts/lib/vmsdk.py mac_tahoe <verb>` with `up`, `down`,
`snapshot NAME`, `restore NAME` (alias `revert`), `exec`, and `trigger` (arm claude on the guest).
Build the venv first ([vmsdk.py Python environment](#vmsdkpy-python-environment)); the Python
a Mac ships (3.9) is enough for it. A Mac guest is for Mac-only checks; a Linux guest is
optional. Every guest is capped at 4 vCPU and 8 GB. Intel Macs are not supported.

**How a VM is made.** A guest never runs its golden image. `up` clones the golden (`mac_tahoe`
clones `tahoe-dev-base-v2`) to a working VM named `himmel-<guest>`, caps it, boots it headless and
waits for SSH. The golden stays untouched. `HIMMEL_TART_PREFIX` changes the `himmel-` prefix.

**Snapshot and revert are clones.** tart has no snapshots, so:

- `snapshot NAME` scans the running guest for `.env` files, stops it, clones it to
  `himmel-<guest>--snap-NAME`, and boots it again. A stopped guest is refused (it cannot be
  scanned) unless you pass `--no-secret-scan`. On a Mac guest the scan may print a note that it
  did not follow some links in the system tree; that is normal. A snapshot takes about a minute.
- `revert NAME` stops the working VM, deletes it and clones the snapshot back over it. The guest
  is left stopped; run `up` to boot it. Only the guest's disk state returns: a file made after
  the snapshot is gone after `revert` and `up`.
- Snapshots are whole-disk copies (copy-on-write on APFS, so cheap until the guest diverges).
  `snapshot` refuses a name that already exists; remove the old one with
  `tart delete himmel-<guest>--snap-NAME` first.
- A whole-disk snapshot also keeps any credential stored in the guest (for example under
  `~/.claude`), not only `.env` files. No sign-in is planned on a test machine; if a guest holds a
  sign-in or a token anyway, remove it before you snapshot or share the guest.

**Trigger.** `trigger HANDOVER [--cwd DIR] [--timeout N]` copies a
handover file from your machine to the guest and runs `claude` there at once, with a time
limit. It needs three things:

- The handover file exists on your machine.
- The guest has `claude` on the PATH of a bash login shell (`bash -lc 'command -v claude'` finds
  it). `trigger` starts it on OpenRouter with the test key of your computer; nobody signs in.
  On a Mac guest the `~/.zprofile` PATH line does not reach bash. Add a line such as
  `export PATH="$HOME/.local/bin:/opt/homebrew/bin:$PATH"` to the guest's `~/.bash_profile`.
- The guest has a himmel checkout at `~/Documents/github/himmel`. If yours is somewhere else,
  pass `--cwd DIR`, and quote a `~` path (`--cwd '~/github/himmel'`) so that the guest expands
  it rather than your own shell.

**Limits.** Apple's licence allows two macOS VMs running at once on one Mac. `up` refuses to
start a **macOS guest** once two tart VMs are running. It counts every running tart VM, so a
running Linux guest can block a second macOS guest. `provision` and `e2e` are VirtualBox-only and
exit 4 on a tart guest.

**Running commands in a guest.** `vmsdk.py <guest> exec -- CMD` runs in a plain shell whose
`PATH` is only `/usr/bin:/bin:/usr/sbin:/sbin`, so Homebrew tools are not found: write
`/opt/homebrew/bin/brew`, or run `zsh -l -c '...'` to get the login `PATH`. `tart exec` does not
work on these images (they carry no guest agent); use SSH.

**What a fresh clone has.** A clone of the default golden (`tahoe-dev-base-v2`) comes with
Homebrew, the Xcode command line tools, and `node`, `npm`, `bun`, `uv`, `gh`, `shfmt`,
`shellcheck`, `gitleaks` and brew `bash` 5.3. It also has the system `bash` 3.2, `git`, `jq` and
`python3` 3.9 that macOS ships. Nothing needs installing after `up`. Brew `bash` comes first on
the login `PATH`, so a plain `bash` there is 5.3. Use `/bin/bash` for a bash 3.2 check.

Install the tools after `up` only if your golden is the plain `tahoe-dev-base` (Homebrew only). It
takes about a minute. A vanilla golden has no Homebrew, so build it in step 4 below first. Better,
build `tahoe-dev-base-v2` in step 5 below:

```bash
~/.himmel/vm-venv/bin/python scripts/lib/vmsdk.py mac_tahoe exec --timeout 900 -- \
  "zsh -l -c 'brew install node bash shfmt shellcheck gitleaks gh uv bun'"
```

**One-time setup: the golden image.**

1. Install tart. Tart now lives in the `openai/tools` tap, and its dependency `softnet` must be
   trusted before brew will load it. `brew install cirruslabs/cli/tart` no longer works.
   ```bash
   brew trust --formula openai/tools/softnet
   brew install openai/tools/tart
   ```
2. `tart clone ghcr.io/cirruslabs/macos-tahoe-vanilla:latest tahoe-vanilla` (a first pull is
   tens of GB).
3. Boot it once, `tart run --no-graphics tahoe-vanilla &`, then give it a login key. The image
   ships user `admin` with password `admin` and passwordless `sudo`, and there is no guest
   agent, so use SSH. `ssh-copy-id` asks you to accept the host key and then for the password:
   ```bash
   ssh-keygen -t ed25519 -N '' -f ~/.ssh/tart_vm_ed25519
   ssh-copy-id -i ~/.ssh/tart_vm_ed25519.pub admin@"$(tart ip --wait 120 tahoe-vanilla)"
   ```
   Now turn off SSH password login, so that only your key works. Do this after the key is in
   place:
   ```bash
   ssh -i ~/.ssh/tart_vm_ed25519 admin@"$(tart ip tahoe-vanilla)" \
     "printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\n' | sudo tee /etc/ssh/sshd_config.d/050-key-only.conf"
   ```
   You should see the two lines echoed back. From then on, the SSH server offers only
   `publickey`, and your key still logs in.
   Then shut the guest down from inside it, so the changes reach the disk:
   ```bash
   ssh -i ~/.ssh/tart_vm_ed25519 admin@"$(tart ip tahoe-vanilla)" 'sync; sudo shutdown -h now'
   ```
   Wait until `tart list` shows `tahoe-vanilla` as `stopped`. If it still shows `running` after a
   minute, run `tart stop tahoe-vanilla`.
4. For the Homebrew golden, `tart clone tahoe-vanilla tahoe-dev-base` (it inherits the key), boot it
   with `tart run --no-graphics tahoe-dev-base &`, SSH in as `admin` with that key, and install
   Homebrew non-interactively. The Homebrew installer installs the Xcode command line tools
   itself, so no separate `xcode-select --install` is needed; it takes a couple of minutes.
   From the host:
   ```bash
   ssh -i ~/.ssh/tart_vm_ed25519 admin@"$(tart ip --wait 120 tahoe-dev-base)"
   ```
   Then, inside the guest:
   ```bash
   NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
   echo 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> ~/.zprofile
   ```
   Then shut the guest down from inside it: `sync; sudo shutdown -h now`. Wait until `tart list`
   shows `tahoe-dev-base` as `stopped`. If it still shows `running` after a minute, run
   `tart stop tahoe-dev-base`. Do not use the golden before it has stopped.
5. For the default golden, `tart clone tahoe-dev-base tahoe-dev-base-v2`, boot it with
   `tart run --no-graphics tahoe-dev-base-v2 &`, and install the test tools from the host:
   ```bash
   ssh -i ~/.ssh/tart_vm_ed25519 admin@"$(tart ip --wait 120 tahoe-dev-base-v2)" \
     "zsh -l -c 'brew install node bash shfmt shellcheck gitleaks gh uv bun'" &&
   ssh -i ~/.ssh/tart_vm_ed25519 admin@"$(tart ip tahoe-dev-base-v2)" 'sync; sudo shutdown -h now'
   ```
   The guest shuts down only if every tool installed. If it keeps running, fix the install and run
   the block again. Wait until `tart list` shows `tahoe-dev-base-v2` as `stopped`. If it still shows `running`
   after a minute, run `tart stop tahoe-dev-base-v2`. Do not use the golden before it has stopped.

**Refresh a golden.** On the Mac, one command brings a golden up to date:

```bash
bash scripts/vm/tart-refresh.sh tahoe-dev-base-v2
```

It updates a copy (the newest macOS of the same major version, then Homebrew's packages), boots a
clone of that copy and reads its version. Only when the clone reports the expected version does the
copy take the golden's name, and the old golden is then deleted. Otherwise the golden stays as it
was, and the updated copy stays beside it as `<image>--refresh-new` for you to look at and delete.
The golden must be stopped, and the Mac needs room for the copy.

A guest that already exists keeps its old disk. To make `mac_tahoe` again from the refreshed
golden, delete its working VM (`tart delete himmel-mac_tahoe`, which drops what is in it) and run
`up`.

`vmsdk.py` logs in as `admin` with `~/.ssh/tart_vm_ed25519` (`HIMMEL_TART_KEY` points
elsewhere). Once you have turned off password login, the `admin` password no longer works over
SSH. It still exists, so a login at the VM's own screen still takes it. Keep a golden with the
default password off shared machines, or change that password before you share it.

**A Linux guest.** Pull a Linux image instead and give it the same key:

```bash
tart clone ghcr.io/cirruslabs/ubuntu:latest ubuntu-golden
tart run --no-graphics ubuntu-golden &
ssh-copy-id -i ~/.ssh/tart_vm_ed25519.pub admin@"$(tart ip --wait 120 ubuntu-golden)"
```

The image has the same `admin` / `admin` login and passwordless `sudo`. Turn off SSH password
login here too. On Linux, restart the SSH server for it to take effect:

```bash
ssh -i ~/.ssh/tart_vm_ed25519 admin@"$(tart ip ubuntu-golden)" \
  "printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\n' | sudo tee /etc/ssh/sshd_config.d/050-key-only.conf && sudo systemctl restart ssh"
```

Then shut the guest down from inside it:

```bash
ssh -i ~/.ssh/tart_vm_ed25519 admin@"$(tart ip ubuntu-golden)" 'sync; sudo systemctl poweroff'
```

Wait until `tart list` shows `ubuntu-golden` as `stopped`. If it still shows `running` after a
minute, run `tart stop ubuntu-golden`. Do not use the golden before it has stopped.

Do not run `tart stop` right after the key push. The key can be lost. Then list the golden in
`~/.himmel/vm/tart.json` (`HIMMEL_TART_GUESTS` names another file):

```json
{ "mac_linux": { "os": "ubuntu", "image": "ubuntu-golden" } }
```

`vmsdk.py mac_linux up`, `exec`, `snapshot` and `revert` then work the same way. A name there
that is also a VirtualBox VM name (for example `ubuntu_new`) takes over on a Mac, so the same
command line picks tart on Darwin and VirtualBox elsewhere. The file takes macOS guests too:
`{ "mac_other": { "os": "macos", "image": "<golden>" } }`, where `mac_other` is the guest name
you pass to `vmsdk.py`.

---

## Quick Reference

| Guest | Port | User | Pass var | Key |
|-------|------|------|----------|-----|
| Ubuntu desktop | 2222 | `ubuntu_vm_user` | `ubuntu_vm_pass` | `~/.ssh/id_ed25519` |
| Ubuntu server (cloud-init) | 2222 | `himmel` (cloud-init, key-only) | — | `~/.ssh/id_ed25519` |
| Mac or Linux guest (tart) | 22, at `tart ip <vm>` | `admin` | none: key only, once the golden steps turn off password login | `~/.ssh/tart_vm_ed25519` |
