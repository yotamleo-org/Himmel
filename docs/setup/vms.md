# VirtualBox VMs

Local VMs for testing and automation. Credentials stored in `.env`; see `.env.example` for variable names.

Adopters install himmel via the `himmelctl` wizard (`node scripts/himmelctl/bin.js install`); the VM docs below keep referencing the underlying scripts directly, since VM provisioning is a different (test-harness) path.

To provision a fresh Ubuntu VM run: `python scripts/machine-setup/ubuntu-vm-setup.py`

No local VM, or proving on a remote one? Set `vm.mode`: see [vm-mode.md](vm-mode.md).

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

**Dependency-upgrade stage (opt-in).** `HIMMEL_VM_E2E_UPGRADE=1`
makes that validator run `scripts/vm/upgrade-path-e2e.sh` after a green symmetry
pass (also runnable alone). It pins the tree's baseline versions in the guest,
upgrades to the station targets, and asserts: `himmel-doctor` shows no new FAIL
(the two harness-artefact WARNs, C32 and C42, are allowlisted by name), the
`cli-proxy-api` `/v1/models` answers 200, graphify update + query, qmd add +
search, and `lane-canary.sh --dry-run`. The targets are stage inputs, not repo
pins: `UPGRADE_AST_GREP_VERSION`, `UPGRADE_GRAPHIFY_VERSION`,
`UPGRADE_CLIPROXY_VERSION`, `UPGRADE_CLIPROXY_SHA256`. `--expect-red` swaps in a
bad sha and passes only when the stage fails on the checksum. Run it on a
disposable `himmel-ar-N` clone and restore `suite-ready-v4` + power off after.
Not covered: `himmel-update pull` (needs a credentialed clone) and the live lane
canaries, which stay a host step after the station roll.
**Over-install stage (opt-in).** `HIMMEL_VM_E2E_OVERINSTALL=1` makes that validator
run `scripts/vm/over-install-e2e.sh` after a green symmetry pass (also runnable alone).
It installs the previous release tag (`OVERINSTALL_BASE_REF`, default `v1.1.2`) with
its own installer, configures a project, a secret and a commit rule, installs the
candidate (`OVERINSTALL_CAND_REF`, default `HEAD`) over it, and asserts: `himmelctl
status` has no red row, the secret is still set and its file is mode 0600, the commit
rule and project scope are kept, every settings hook appears once, and a second
install changes nothing. `--expect-red` duplicates a hook entry and passes only when
the stage fails on that assertion. Run it on a disposable `himmel-ar-N` clone and
restore `suite-ready-v4` + power off after.
**Graph choices stage (opt-in).** `bash scripts/vm/graph-choices-e2e.sh <vm>` takes the
vm-lock, restores `suite-ready-v4`, stages this tree on the clone and proves the adopter
graph choices from install to uninstall: Enter at the first setup question stores nothing
and starts no job, `himmel-update --only graph` pulls the published bytes, the daily pass
fires once against a loopback stub API (route A then subscription: `no-route`, then
`extracted`, then `key-rejected`, with the C92 doctor WARN), the real `usage-preflight`
verdict is recorded, and a plain `himmelctl uninstall` leaves no cron row, runner or
choices directory; the guest also runs `settings.e2e` and the host saves its light and
dark screenshots to `./graph-choices-e2e-shots`. No real key and no paid call. `--expect-red`
leaves the pass out of the staged tree and passes only when the first assertion fails. The
VM is restored and powered off afterwards.
**Adopted-features stage (opt-in).** `bash scripts/vm/adopted-features-e2e.sh <vm>`
takes the vm-lock, restores `suite-ready-v4`, stages this tree on the clone, adopts
himmel into thirteen scratch git projects and checks one feature per row from the
project (rows 1 to 10 the clone-only features; row 11 handover resume, row 12 the session
end hook writing a note into a project vault, row 13 the first `himmelctl ui` serving the
Fleet page), with the staged tree hidden. Rows 6 (merge-on-green), 9 (the SessionStart
hook), 11, 12 and 13 need the clone and get it back for their row only; row 1
(`/pr-check`) is reported as a FINDING because `adopt.sh` does not ship it. `gh` is a
stub, so a live authenticated verdict is not proven. `--expect-red` deletes the adopted
no-force-push gate and passes only when row 3 alone fails. The VM is restored and powered
off afterwards.
**Adopt-plugins stage (opt-in).** `bash scripts/vm/adopt-plugins-e2e.sh --billed <vm>`
takes the vm-lock, restores `suite-ready-v4`, stages this tree on the clone, adopts a
sandbox repo with `adopt.sh --scope project`, checks the shared, local and user settings
files, and runs the one `claude -p` init-message probe for himmel-ops. The VM is restored
and powered off afterwards.
**Record-once model check (opt-in).** `scripts/vm/replay-poc-check.sh` runs the
trivial headless `claude -p` dispatch through `scripts/vm/lib/model-replay.sh`:
the first run records the model's artifact (one call), later runs with the same
model, prompt and `scripts/lib/claude-headless.sh` replay it with no model call
(`HIMMEL_REPLAY_MODE=auto|record|replay-only`; evidence in
`$HIMMEL_REPLAY_ROOT/evidence/last.json`). Run it from the host or a clone when a
VM e2e needs this check without paying a model call per run. It replays only the
inputs it keys on, so do not widen it to checks whose point is live plumbing.
`scripts/setup/cli-proxy-lane.sh` accepts `CLIPROXY_API_VERSION` +
`CLIPROXY_API_SHA256` (both required together) to install a non-pinned release.

The upgrade-path counterpart `scripts/test-luna-upgrade-vm.sh [user@host] [port]
[identity]` stages the real
`templates/luna-second-brain/` to the VM and proves the `/luna-upgrade` ENGINE
(`templates/luna-second-brain/scripts/upgrade.sh`): it runs the shipped hermetic engine suite + a real
scaffold→rollback→upgrade roundtrip (asserts owned files refresh, user content is
preserved byte-identical, the version stamp advances, and a re-run is
idempotent). Deterministic: no claude call. It runs the suite + roundtrip under the Ubuntu guest shell (`… 2222 …`).

The engine's real deps are a **working python + git + sha256sum**, NOT `node`
(it is never invoked; the prior node gate was vestigial). A bootstrap-floor Linux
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

### Security-posture audit

`python scripts/lib/vm_posture.py <vm> [--json]` runs a fixed battery of
**read-only forensic checks** over the `vmsdk.VM` SSH layer and prints a
severity-grouped report (authorized_keys, listening sockets + NIC, auth.log
non-local logins, sudoers NOPASSWD, IP-forwarding). It replaces the throwaway
`$TEMP` paramiko *forensic* sweeps every e2e session used to re-write: it is
reusable, hermetically tested (no VM needed to run `test-vm_posture.py`), and
read-only (re-running changes nothing on the guest; it never powers the VM
on/off). Exit `0` = no FAIL; `1` = a real violation; `3` = VM unreachable (bring
it up first); `4` = non-ubuntu guest (v1 is Ubuntu-only). This audits *security
posture* only. The *functional* smoke ("is claude installed, is the vault
present": the `vm-probe*.py` `$TEMP` scripts) is a separate, still-needed
concern and is NOT replaced by this tool.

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
tool, and arming the qmd and graphmap cadences needs both on `PATH`; without
them the install exits 1 before any crontab line exists. With
the stubs both installs succeed, the harness captures `crontab -l` at
inventory B, and `cadence-crontab-armed-at-B` (direction `precondition`)
requires a `# HIMMEL-Pipeline`, `# HIMMEL-Qmd` and `# HIMMEL-GraphMap` line
there. A missing line fails that check, and the run cannot go green, but the
FAIL is in neither RED direction: it means the harness cannot observe the
cadence removal, not that the uninstall is wrong. A failed install ends the
run (exit `2`) under both profiles.

The stubs are the user's own pre-existing files, not himmel's. They are seeded
into inventory A, so the uninstall must leave them alone:
`user-stub-<tool>-survives` (direction `too-much`, group `stub`) fails if either
is removed, and neither counts as himmel residue.

**Limit:** the stubs prove that a cadence arms and disarms. They do not prove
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

The VM scripts find a guest by its VirtualBox name, looked up in the registry
`scripts/lib/vms.json` (ssh port, guest user, and the `.env` keys for user and
password). The shipped Ubuntu entry is `ubuntu_new`, on host port `2222`, guest
user `himmel`:

- The skill-pass probe drives the VM named `ubuntu_new`, so give your VirtualBox
  VM that name, or add your own registry entry and drive it through `vmsdk.py`.
- The after-report clones (`himmel-ar-N`) are linked clones of the
  `ubuntu_new` VM; set `HIMMEL_VM_AR_SOURCE_VM` to clone a VM with another name.
  The clones still log in with the user and password of the `ubuntu_new`
  registry entry, so that VM's guest account must match them.
- The desktop provisioner takes `--vm-name <name>` (default `ubuntu_new`).
- `vm.mode` in `~/.himmel/config.json` says where the VM proof runs: `local`
  (the default) is `localhost:2222`; `remote` names an ssh target. See
  [vm-mode.md](vm-mode.md).
- `scripts/lib/vbox.py` resolves `VBoxManage` via `PATH`; set
  `VBOXMANAGE_PATH` when it is not on `PATH`. An explicit `VBOXMANAGE_PATH`
  always wins.

Keep NAT port forwards on loopback (`127.0.0.1`), set with `modifyvm` so they
survive a power cycle. Run one VM at a time.

**claudex guest.** `himmel-claudex` (host port `2229`) is a linked clone of
`ubuntu_new` that carries the claudex lane. `scripts/vm/claudex-guest.sh
create|provision|status himmel-claudex` builds and probes it; the operator makes
the Codex login inside the guest; a session then starts with `scripts/vm/launch-guest.sh
--lane claudex --classifier-model <m> --debug-file <guest path> himmel-claudex
<prompt-file>` (auto permission mode, never a skip-permissions flag). The full
order is in [testing.md](../internals/testing.md#claudex-lane-on-a-test-vm).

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
python scripts/machine-setup/ubuntu-vm-setup.py
```

**Prerequisites before running:**
1. Ubuntu VM created in VirtualBox
2. NAT port forwarding configured: host `2222` → guest `22`
3. VM booted and SSH accessible
4. `.env` has `ubuntu_vm_user` and `ubuntu_vm_pass` set

### What the script does

| Step | What | Where |
|------|------|-------|
| 1 | Install Guest Additions (`virtualbox-guest-utils`, `virtualbox-guest-x11`) | guest |
| 2 | Mask sleep/suspend/hibernate targets | guest |
| 3 | Disable Wayland, force X11 session | guest |
| 4 | Enable GDM3 auto-login | guest |
| 5 | Create `/usr/local/bin/vboxclient-all` wrapper | guest |
| 6 | Create `/etc/xdg/autostart/vboxclient.desktop` | guest |
| 7 | Copy SSH public key to `~/.ssh/authorized_keys` | guest |
| 7c | Install scoped NOPASSWD sudoers drop-in (`visudo`-validated, `0440 root`) | guest |
| 8 | Set bidirectional clipboard (requires VM off → on) | host |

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
```

`run` takes the vm-lock, boots the VM from its current state (no restore), runs `apt update` and `apt upgrade`, brings claude and the CLIProxyAPI binary to the pins in `scripts/machine-setup/installer-pins.sh` and `scripts/setup/cli-proxy-lane.sh`, brings codex to npm latest, powers off, snapshots in place as `maint-YYYYMMDD-HHMM`, records it, and deletes `maint-*` snapshots beyond the last 3. A failed step prints `FAILED <step>`, takes no snapshot and leaves the record alone; the VM is powered off either way. Set `HIMMEL_VM_LOCK_WAIT=<seconds>` to wait behind another worker.

`vmsdk` cannot scan a powered-off VM for host `.env` files, so the plain `run` uses the `vmsdk` verb `scan-down-snapshot <name>`: it scans the running guest, powers it off and then snapshots. A secret-bearing file stops the run with `FAILED secret-scan <files>` before power off and before any snapshot. `run <vm> --no-secret-scan` powers off and snapshots with no scan: use it only by hand, after checking the VM holds no host copy (the run itself copies nothing from the host), never as a standing command and never in a schedule.

`probe` reads the login files in the guest, makes no model call, is silent when every login is live, reads the VM's current state only (it does not probe each saved snapshot), and prints the exact login command for each expired one (claude, codex, cli-proxy), paging the operator once per CLI. "Live" means not provably expired; a token revoked on the server side only shows on a real turn.

A snapshot that holds a login is never cloned: maintain and snapshot the VM in place.

#### Scheduled maintenance

`scripts/vm/vm-maintain-cadence.sh` runs the maintenance for every test VM on a schedule. It is pure code: no model turn and no paid call.

```bash
bash scripts/vm/vm-maintain-cadence.sh run [--vms a,b]
bash scripts/vm/vm-maintain-cadence.sh arm [--day 0-6] [--time HH:MM]
bash scripts/vm/vm-maintain-cadence.sh status
bash scripts/vm/vm-maintain-cadence.sh disarm
```

`run` takes the VMs one at a time (default `ubuntu_new`, or the comma list in `VM_MAINTAIN_VMS`). For each it runs `vm-maintain.sh run`, which scans for host secrets before power off and never takes `--no-secret-scan` here, then `vm-maintain.sh probe`, which prints the exact login command of each expired CLI and pages the operator once per CLI. A VM another worker holds past `VMCAD_LOCK_WAIT` seconds (default 1800) is skipped with a line and retried on the next pass. A failed step stops the pass with `CADENCE FAILED vm-maintain <vm> <step>` and one page; the station update does not run. After the VMs it runs `scripts/himmel-update.sh`, whose VM-proof gate still applies, and a package that needs `sudo` prints its command instead of running it. While any worker session is live it does nothing and logs `DEFERRED station-update`; a held chief lock and a provably dead lock do not count, and a failed census counts as live. A failed update is `CADENCE FAILED station-update`.

`arm` installs one crontab entry (default Sunday 03:30) and a runner that carries `PATH` and the handover root; nothing runs until you arm it. `status` shows whether it is armed and when it last ran; `disarm` removes only this entry. The last pass is in `~/.himmel/state/vm-maintain/cadence-last-run.log`.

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

## Quick Reference

| Guest | Port | User | Pass var | Key |
|-------|------|------|----------|-----|
| Ubuntu desktop | 2222 | `ubuntu_vm_user` | `ubuntu_vm_pass` | `~/.ssh/id_ed25519` |
| Ubuntu server (cloud-init) | 2222 | `himmel` (cloud-init, key-only) | — | `~/.ssh/id_ed25519` |
