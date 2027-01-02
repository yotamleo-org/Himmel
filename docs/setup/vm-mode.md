# vm.mode — how "VM proof first" is satisfied

Some steps (a pinned upstream held with `"release": "vm-proof"` in
`scripts/upstreams/pin-holds.json`, the host-driven VM e2e suites) want proof
on a VM before they reach your machine. Whether you have such a VM is your
setting, read by `scripts/lib/vm-mode.sh` from `~/.himmel/config.json`:

```json
{ "vm": { "mode": "remote",
          "remote": { "ssh": "ops@vm.example", "port": 22,
                      "identity": "~/.ssh/id_ed25519" } } }
```

| `vm.mode` | Meaning | A `vm-proof` hold resolves to |
|---|---|---|
| `local` (default: unset, or no config file) | the local test VM, `ssh -p 2222 localhost` ([vms.md](vms.md)) | `local-vm localhost:2222` |
| `remote` | the VM named by `vm.remote.ssh` (`port` defaults to 22, `identity` to `~/.ssh/id_ed25519`) | `remote-vm <host>:<port>` |
| `none` | no VM proof is possible | operator ack plus a rollback point — never auto-released |

**On a Mac, `local` does not find a Tart VM.** The default `local` route still reads
`local-vm localhost:2222`, the VirtualBox port forward, and `vm-mode.sh` knows nothing of
[Tart](vms.md#mac-vms-tart). On a Mac with no VirtualBox guest, nothing answers on that port.
Driving a Tart guest through `vmsdk.py` does not change `vm.mode`. Set the proof route yourself:
`remote` with `vm.remote.ssh` naming a VM you can reach, or `none`.

Under `none` a VM-proof hold stays HELD until you ack it, after taking a
rollback point (a filesystem snapshot, or a backup of the paths the step
touches, with the restore command written down). The VM e2e suites
(`scripts/test-*-vm.sh`, `scripts/test-luna-upgrade-skill-vm.py`) SKIP with a
`vm.mode=none` reason and exit 3.

`himmel-update` holds the codex and claude CLI upgrades and the node/npm/bun
toolchain behind this gate. Under `local` or `remote` it prints the route and
rolls. Under `none` it is HELD and never auto-rolls, in the full update or under
`--only`. To roll one, take the rollback point, then run that one step with the
ack:

```bash
HIMMEL_UPDATE_VM_ACK=<rollback point path> bash scripts/himmel-update.sh --only toolchain
```

The path must exist. The full update ignores the ack: it is an operator action,
never an unattended one.

`vm.pool` and `vm.registry` in the same file set the after-report clone pool and extra
VMs; see [vms.md](vms.md). A malformed value is a config error (exit 2), never a silent default.

The install wizard (`himmelctl`) asks `vm.mode` (and, for `remote`, the ssh
target, port and identity, checked with the resolver's own rules) right before
the cadences question, whenever a cadence that wants VM proof (`vm_proof` in
`scripts/himmelctl/lib/cadence-registry.json`) is offered. It writes `vm` to `~/.himmel/config.json` only when the answer
changes what the resolver reads. Such a cadence is pre-selected only under
`local` or `remote`. Under `none` it is scheduled only when you select it yourself
(that selection is the ack), and under a config error it cannot be scheduled at
all. `--from-profile` never schedules it under `none` or an error.

The config UI (`himmelctl ui`, Config page, "VM mode") edits the same `vm` section, validated by the same rules before anything is written.

**Fail closed, and an error is not a `none`.** A config that cannot be read or
parsed, an unknown mode (including a wrong case such as `"Local"`), `remote`
without `vm.remote.ssh`, or an invalid port, ssh target or identity is a
**config error**; the full rule list is the header of `scripts/lib/vm-mode.sh`.
Every VM-proof hold stays HELD, like `none`, but an error never offers the
operator-ack route: its only route is "fix the config".

| | configured `none` | config error |
|---|---|---|
| a `vm-proof` pin hold | HELD, operator ack + rollback point | HELD, fix the config |
| `himmel-update` CLI and toolchain roll | HELD (exit 0); rolls only with `--only` + the ack | HELD, exit 1; the ack is ignored |
| VM e2e suites | SKIP, exit 3 | CONFIG ERROR, exit 2 (never a SKIP) |

Nothing ever releases a hold on a guess.

Check what is in force:

```bash
bash scripts/lib/vm-mode.sh mode     # local | remote | none (exit 2 on a config error)
bash scripts/lib/vm-mode.sh route    # the route a vm-proof hold takes (exit 1 none, 2 error)
bash scripts/himmel-doctor.sh        # C53-vm-mode: the mode, and whether the VM's ssh port answers
```

The doctor probe only opens a TCP connection to the configured port. It never
starts, stops or provisions a VM. `scripts/test-luna-upgrade-skill-vm.py` drives
a local VirtualBox VM, so it stays local-only: it SKIPs under `remote`, naming
that gap, until it gains a remote route.

## Test places

`vm.places` says where your tests may run, in the order to try; today the Boat test pool, its proof recording and `scripts/vm/install-update-e2e.sh` read it. Without the key every
program does what its own setting says. With `[]` the test pool rents nothing and sends nothing. Only you
change it: `himmelctl config set vm.places '<json>' --json`, at your own prompt.

```json
[{ "kind": "local-vm" },
 { "kind": "ssh", "ssh": "user@host", "port": 22 },
 { "kind": "boat", "never": ["unpublished"] }]
```

| Field | Kinds | Meaning |
| --- | --- | --- |
| `kind` | all, required | `local-vm`, `ssh`, `google`, `boat` or `instabox`; each at most once |
| `atOnce`, `startsPerDay` | all; required for `instabox` | your own limits, positive integers; for `boat` counted for each pool name. The last check has no day number of its own: with no `boat` `startsPerDay` the Boat account's limits are the only ones, and it asks for no start Boat lists as paid; InstaBox keeps its own money rules |
| `maxCredit` | `instabox` | the most credit, in dollars, the test pool may ever see used; without it the pool uses only the plan's allowance |
| `never` | `boat`, `instabox` | work that may not go there: `unpublished` (a commit the public `origin` does not have), `internal` (`INTERNAL` in a branch name or commit message) |
| `ssh`, `port`, `identity`, `t3EnvironmentId` | `ssh` | the target; the T3 environment id only checks its identity |
| `org`, `repository`, `policyDir` | `instabox`, required | workspace, public repository URL, folder of your send rules |
| `macSnapshot`, `macMinutesPerDay` | `instabox` | your own Mac image, and the most Mac minutes the test pool may rent in 24 hours; without both it rents no Mac (see [a Mac when your own is busy](vms.md#a-mac-when-your-own-is-busy)) |
| `snapshot` | `boat`, `instabox` | your own test-machine image, in place of the repository's (see [test machines](vms.md)) |

A program takes only the kinds it can drive. `scripts/lib/vm-places.sh list` prints the
list. A list that does not read is refused as a whole, and so is a list in a settings
file that is a link or that others can write.
