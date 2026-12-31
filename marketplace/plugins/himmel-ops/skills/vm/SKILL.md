---
name: vm
description: Start, stop and snapshot test VMs, run the VM e2e, arm claude on one. Use when a check needs a test VM rather than the station.
---

# vm — VM lifecycle + e2e runbook

Lean-invoke skill. Invoke on demand when you need to drive a test VM.
Do not use this as an always-on rule.

## Safety rails — read first

- **Concurrency rail:** the old "only one VM online at a
  time" rule was Windows-era — it existed for shared loopback ports (2222/2223)
  and host RAM, carried no stated rationale, and blocked exactly the parallel
  linked-clone design the e2e runs need on purpose. It is now: **one VM per
  loopback port; clones get distinct loopback ports above the registered
  set — the allocator skips any port a registered VM already claims — and a
  RAM budget (4 GB each, capped via env against free host RAM); the
  wet-suite baseline VM and the audit clone remain exclusive with each
  other.** `ubuntu_new` (the wet-suite baseline) and
  `himmel-parity-audit` (the audit clone) still never run alongside each
  other — that exclusivity is unchanged. The after-report clones
  (`himmel-ar-1`..`himmel-ar-$HIMMEL_VM_AR_MAX`, `scripts/vm/after-report.sh`)
  are the first consumer of the new rule: several can run at once, each on
  its own port, because each is genuinely its own host for the machine-lock
  purposes the linked clones exist to route around.
- **Power the VM off when done** — `python scripts/lib/vmsdk.py <vm> down`
  (after-report.sh does this itself for its own clones, at the end of every
  run).
- Creds and the GitHub PAT (`himmel_github_token_vm`, or `himmel_github_token_vm2`
  when the first is absent; `vmsdk.py` clone takes the first present) live in the **primary
  checkout's `.env`** — the gitignored `.env` is not copied into worktrees.
  The SDK resolves it automatically via `git rev-parse --git-common-dir`, but
  always invoke `vmsdk.py` from the primary checkout root to be safe.
- Ports (loopback only): `ubuntu_new` → **2222**,
  `himmel-parity-audit` → **2224**. After-report clones start at
  **2231** and step upward, skipping any port already claimed by a
  registered VM (`scripts/vm/port-alloc.sh`) — never assume a fixed block is
  free; enumerate via `VBoxManage list vms` + `showvminfo --machinereadable`
  before hardcoding a port. `vmsdk.py himmel-ar-<n>` (n in 1..`HIMMEL_VM_AR_MAX`,
  default 2) reads that port from the clone's NAT rule and takes the user and
  password from the source VM's registry entry (`ubuntu_new` by default); the
  clone itself needs no entry.
- **After-report clones are persistent, never deleted** — `VBoxManage
  unregistervm --delete` is refused by this harness's auto-mode classifier,
  so `scripts/vm/after-report.sh` creates each clone once and restores it to
  a baseline snapshot (**`suite-ready-v4`**, not `suite-ready`,
  `suite-ready-v2` or `suite-ready-v3`) before every run instead. Do not
  "clean up" an idle `himmel-ar-N` by deleting it — restoring is the
  clean-state mechanism here, not deletion.
- **The baseline snapshot is `suite-ready-v4`; the older snapshots are kept,
  deliberately** (linked-clone disk chains run back through them — never
  delete one). `suite-ready-v4` is the credential-free golden base to clone;
  `suite-ready-v4-auth` is personalised and must never be cloned. The golden
  image is snapshotted unpersonalised, and the guest has no GUI. **Read
  [references/snapshots.md](references/snapshots.md) before touching any
  snapshot, cloning `himmel-ar-N`, rebuilding the golden image, or migrating
  v4 → v5** (full rationale, the vacuous-pass trap, the de-personalise steps).
- The guest SSH login for `ubuntu_new`-derived VMs is `vms.json`'s
  `ubuntu_new.user` literal (`himmel`) — it wins over the (possibly stale)
  `user_env`-resolved value. Repoint every consumer at once by
  editing that one JSON field, not by hardcoding a username elsewhere.

## VM registry — `scripts/lib/vms.json` holds each VM's name, OS and SSH port.

## CLI — `vmsdk.py`

```
python scripts/lib/vmsdk.py <vm> <verb>
```

`vmsdk.py` needs `python-dotenv` and `paramiko`. Its PEP 723 script
block pins them (`python-dotenv>=1.0,<2`, `paramiko>=3.4,<6`), so on a clean checkout
run it as `uv run scripts/lib/vmsdk.py <vm> <verb>` (or
`pip install 'python-dotenv>=1.0,<2' 'paramiko>=3.4,<6'`). Without `python-dotenv` it
exits 2 with `missing dependency` and **the verb never ran**; without `paramiko` it
exits 1 with the same message, at the first SSH step (the verb may have partly run).
A background caller must check the exit code. `up`, `down`, `snapshot` and `restore`
read their own result back (`list runningvms`, `CurrentSnapshotName`) and exit 1 when
the readback disagrees or cannot be read, so a restore that did not happen can never
pass as a clean base run.

Full usage line from the script:

```
usage: vmsdk.py <vm> <up|down|snapshot NAME [--no-secret-scan]|restore|revert NAME|audit-base NAME|baseline NAME|clone [REF]|provision|e2e|push FILE [DEST]|trigger HANDOVER [--cwd DIR] [--timeout N]>
```

| Verb | What it does |
|---|---|
| `up` | Power on the VM and wait for SSH |
| `down` | Graceful power-off (pass `graceful=False` in code for hard power-off) |
| `snapshot NAME [--no-secret-scan]` | Take a named VirtualBox snapshot. Refuses if the guest holds a `.env` / `.env.*` (fail-closed: a powered-off or unscannable guest is refused too); `--no-secret-scan` is the explicit, loud override |
| `restore NAME` (alias `revert`) | Restore to a named snapshot (powers off + restores) |
| `audit-base NAME` | Restore snapshot `NAME`, run the snapshot secret scan on it, power off. Exits 1 (REFUSING) if the image holds a `.env`; use it before trusting or sharing an old base. Overwrites the VM's current state. If a matrix base is wanted later, rebuild it by staging the RC with `vm_stage_tree` (excludes the secret set) and snapshotting; `snapshot` runs the same scan. |
| `baseline NAME` | Restore `NAME` if it exists, else provision from scratch and snapshot it — idempotent clean-state shortcut |
| `clone [REF]` | Shallow-clone the private himmel repo onto the guest (`REF` defaults to `main`). A git checkout already at `~/himmel` (the one baked into `suite-ready-v4`) is fetched and detached at `REF` (a branch, tag or SHA) instead; a non-git or locally modified `~/himmel` is refused |
| `provision` | Run the per-OS provisioner (`ubuntu-vm-setup.py` or `windows-vm-setup.py`) |
| `e2e` | Run the install/uninstall symmetry e2e against an Ubuntu VM (delegates to `scripts/test-install-symmetry-vm.sh`) |
| `push FILE [DEST]` | Copy one host file to the guest via SFTP (`DEST` defaults to `~/handover-inbox/<name>`; `.env*`, `*.local.json` and any other secret-set file refused) |
| `trigger HANDOVER [--cwd DIR] [--timeout N]` | Fire a claude session ON the guest from a host handover file: pushes the handover, then drives an immediate bounded session. `--cwd` defaults to the guest's private-checkout path under `~/Documents/github/` (the ubuntu_new layout, verified 2026-07-09). Single-writer: do not trigger a ticket another writer owns |

**Secret boundary.** Every host→guest copy excludes `.env`,
`.env.*` and `*.local.json` (incl. `.claude/settings.local.json`), and the guest
is scanned (home directory plus the two `/tmp` staging dirs the tracked scripts
use; `-xdev`, so nested mounts and an untracked builder's own staging are not
covered) before a snapshot — a snapshot is durable, so a leaked `.env` in one
outlives the VM. The set lives in one tracked place, `scripts/lib/vm-guest-excludes.sh`
(`vmsdk.SECRET_EXCLUDES` mirrors it; a parity test pins them). A base builder that
rsyncs a checkout itself (the ad-hoc `m2457-rebuild.sh` style) must use it too:
`bash scripts/lib/vm-guest-excludes.sh excludes rsync|tar` prints the flags and
`bash scripts/lib/vm-guest-excludes.sh scan <root> [full|env]` exits non-zero on a hit.

The `full` scan has one content exemption: himmelctl's own
`scripts/lanes/lanes.local.json` (written during an install) passes only when it is
a regular file ≤1 KiB whose keys and values match a closed inert shape (lane-profile
keys, the wizard-owned lane ids, probe kinds `always|never`). Any other key or
value, any other path, a symlink or an oversize file is still a hit — so an
install → uninstall round trip on the guest can be closed with the documented
BEFORE/AFTER `full` assert. A hand-authored overlay naming another lane still
refuses; inspect it by hand.

**All invocations must be from the primary checkout** (not a worktree) — the
SDK resolves `.env` via `git rev-parse --git-common-dir`; worktrees lack `.env`.

## Mac station — the tart backend

On a Mac, `vmsdk.py mac_tahoe <verb>` drives a [tart](https://tart.run) VM instead of VirtualBox
(`mac_tahoe` is a clone of the local golden `tahoe-dev-base-v2`; a Linux guest is added in
`~/.himmel/vm/tart.json`, see [docs/setup/vms.md](../../../../../docs/setup/vms.md#mac-vms-tart)).
Same verbs: `up`, `down`, `snapshot NAME`, `restore NAME` / `revert NAME`, `exec`, `trigger`
(arm). Differences to know before you run it:

- **Snapshot is a clone.** tart has no snapshots: `snapshot` scans, stops the guest, clones it
  to `<vm>--snap-NAME` and starts it again; `revert` deletes the working VM, clones the snapshot
  back and leaves it stopped (`up` to boot it). Guest state, not host state, is what returns.
- **Capped at 4 vCPU / 8 GB**, set when the working VM is first cloned from the golden.
- **At most 2 macOS VMs run at once** (Apple licence); `up` refuses a third.
- `provision` and `e2e` are VirtualBox-only (exit 4); no vm-lease for tart VMs.
- Never run, change or delete a golden; only `up` clones it.

**Updating a golden** is one command, run on the Mac. It never boots the golden: it updates a copy
(same macOS major, Homebrew tools) and puts the copy in its place only when a booted clone of it
reports the expected version. See [Mac VMs](../../../../../docs/setup/vms.md#mac-vms-tart).

```bash
bash scripts/vm/tart-refresh.sh tahoe-dev-base-v2
```

## After-report runner — `scripts/vm/after-report.sh`

```bash
bash scripts/vm/after-report.sh <branch> <pr>
```

Runs the shell-unit after-report (`scripts/ci/run-shell-tests.sh
--changed-since origin/main --pr <N>`, the local twin of the public
shell-unit CI job) inside one of the `himmel-ar-1`..`himmel-ar-$HIMMEL_VM_AR_MAX`
linked clones instead of on this host, so it stops contending for the host's
machine-wide suite lock. **Deliberately not a `vmsdk.py` verb** — this is a
CI/after-report workflow that happens to use a VM, not a VM-lifecycle
operation, and it calls `scripts/lib/vbox.py`'s primitives rather than
living inside them. Key knobs: `HIMMEL_VM_AR_MAX` (default 2); `VBOXMANAGE_PATH`
+ `HIMMEL_VM_AR_LIVE` as a pair — an unset `VBOXMANAGE_PATH` refuses outright
unless `HIMMEL_VM_AR_LIVE=1` is also set for that invocation, and only then
does it fall through to the real default (`/usr/bin/VBoxManage` on this
station); `HIMMEL_VM_PYTHON` (default `~/.himmel/vm-venv/bin/python`). Falls
back loudly — never a silent green — to naming the host invocation when the
VM runner is unavailable. Full env list + design rationale is in the
script's own header comment.

## e2e probes

Two probes exist. Run them **after** the VM is up and provisioned.

### Engine pass (deterministic, no LLM — GATING)

```
bash scripts/test-luna-upgrade-vm.sh [user@host] [port] [identity]
```

Defaults: `user@localhost 2222 $HOME/.ssh/id_ed25519`.
Windows VM example:

```
bash scripts/test-luna-upgrade-vm.sh <winuser>@localhost 2223 ~/.ssh/id_ed25519
```

Exit codes: `0` = all assertions passed; `1` = an assertion failed;
`3` = VM unreachable (key auth) — not a code defect, re-run when the VM is up.

This is the deterministic engine test (no claude invocation, no billing).
It proves `upgrade.sh` + the template work correctly on the real VM OS.

### Skill pass (LLM-in-the-loop — NON-GATING)

```
python scripts/test-luna-upgrade-skill-vm.py
```

Requirements: `ubuntu_new` VM up on `127.0.0.1:2222`; `claude` authenticated
on the guest; SSH key at `~/.ssh/id_ed25519`; primary `.env` with VM
credentials.

Exit codes: `0` = all assertions passed; `1` = an assertion failed;
`3` = environment blocker (VM unreachable, claude absent, plugin-install
failure) — not a code defect, re-run when fixed.

**NON-GATING** — this probe is not wired into pre-push / pre-commit / PR CI.
An LLM-in-the-loop, VM-dependent, billing-consuming test must never block a
merge. Run manually on demand to dogfood the `/luna-upgrade` skill end-to-end.
The `drive_claude` primitive keeps the invocation non-headless and billing-safe
(root `CLAUDE.md`, Claude invocation billing).

## Central SDK primitives — `sync_repo`, `install_plugin` and `drive_claude` on the `VM` class in `scripts/lib/vmsdk.py`, which the e2e harness uses; their docstrings state each step. `drive_claude` runs a positional-prompt (non-headless, billing-safe) session, never `-p`/`--print`.
  **Permissions policy:** the drive runs with
  `--dangerously-skip-permissions` *on purpose* — a VM is throwaway, isolated,
  and holds no operator data, and the non-interactive drive (`< /dev/null`) has
  no human to answer a tool-use prompt, so the guest is allowed to "run wild";
  the blast radius is the disposable VM. This is intentionally the opposite of
  the user-facing unattended path (the pipeline-cadence runner on the operator's
  real machine), which never skips permissions and instead injects a curated
  allowlist+guardrail via `claude --settings <fragment>` (the grant-only
  auto-approve-safe-bash hook). **Skip permissions only on the disposable guest;
  a real machine always gets the allowlist.**

## Typical session

```bash
# 1. Bring the VM up
python scripts/lib/vmsdk.py ubuntu_new up

# 2. Ensure a clean baseline (provision once, snapshot, restore on next run)
python scripts/lib/vmsdk.py ubuntu_new baseline clean

# 3. Sync the current worktree onto the guest
#    (done by the e2e scripts; or call vm.sync_repo() directly in Python)

# 4. Run the deterministic engine pass
bash scripts/test-luna-upgrade-vm.sh

# 5. Optionally run the skill pass dogfood probe
python scripts/test-luna-upgrade-skill-vm.py

# 6. Power the VM OFF when done
python scripts/lib/vmsdk.py ubuntu_new down
```
