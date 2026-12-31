# Chief section — Docker on the station and the VM CI runner

Read on demand from [`../running-a-chief.md`](../running-a-chief.md): read when Docker or the VM CI runner is the question. Moved verbatim from the runbook; links rewritten for this directory.

## Docker on the station

Docker is off on the station by default (the operator keeps it out of the boot).
A chief that needs it for a suite files
`afk-sudo op-request --session <S> --ticket <T> docker action=start`, which the
operator approves with a Telegram code, and stops it again with `action=stop`
when the suite is done. The op only starts and stops it for the current boot and
never changes whether it starts at boot (`docs/internals/afk-sudo.md`, the
`docker` op).

## Controlling the VM CI runner

Two VirtualBox VMs (`himmel-ci-1`, `himmel-ci-2`, cloned from the
`ci-runner-v3` snapshot, 4096 MB and 4 CPU each) can run the 8 ubuntu
shell-unit shards. The chief drives them with one script, each form a bare
relative literal pre-approved in `.claude/settings.json`:

```bash
bash scripts/handover/chief-kit/vm-runner.sh on            # both VMs
bash scripts/handover/chief-kit/vm-runner.sh on --vms 1    # or --vms 2
bash scripts/handover/chief-kit/vm-runner.sh off           # kill switch
bash scripts/handover/chief-kit/vm-runner.sh status
```

- `on` refuses (rc 3) unless the repo's fork-PR approval policy is
  `all_external_contributors`, clones VM 2 when missing, sets the
  `HIMMEL_VM_RUNNER` repo variable to `on`, removes `~/.himmel/ci-runner.stop`
  and starts one `himmel-ci-runner@<n>.service` user unit per VM. A unit that
  will not start switches the runner `off` again.
- `off` sets the variable `off` first (so GitHub stops routing to the VMs),
  writes the stop file and stops the units; a job already running is not
  re-queued but no new runner is minted.
- `status` prints the variable, per-VM up/idle/busy state and the last error.
- `ci-runner.sh` turns off the VirtualBox NAT setting that lets a guest reach the station's loopback through
  the NAT host address, and serves no job while the guest can still reach it.
- `tick.sh` carries `vmrun=<off | ok:<up>/<want>,busy=<n> | DEAD | STUCK | FAILING | DISAGREE:<up>/<want>,online=<n>>`.
  `DEAD` is variable on with no unit up; `STUCK` is a job running past its
  budget plus ten minutes; `FAILING` is a loop whose newest log line is an
  error, or a GitHub runner count that could not be read; `DISAGREE` is more units
  with a registered, unfinished runner than GitHub shows himmel-vm runners
  online (fewer online between jobs is normal and reads `ok`). `chief-wait.sh` wakes only on a move to `DEAD`,
  `STUCK` or `DISAGREE`; answer with `status`, then `off` and a note to the operator.
- With the variable `on`, `ci.yml` runs the `shell-unit-shard` matrix on the VM
  runner for a same-repo `pull_request` whose author and actor are the operator
  accounts. If neither the VM nor the GCP route applies, the shell unit shard
  runs on `ubuntu-24.04`, with the required check names unchanged. `scripts/ci/test-ci-vm-routing.sh` pins that
  expression. The routed shard's apt, sudo and pip steps run on GitHub-hosted
  runners only (`runner.environment == 'github-hosted'`); the guest must carry
  the tools instead (`guest-provision.sh`). **Keep the variable `off`** until the
  guest image has been rebaked with those packages (`ci-runner-v4`) and a
  `vm-runner-probe.yml` dispatch has passed with no operator PR CI running:
  until then every routed shard would fail and fail-fast blocks the PRs.
- A classifier denial of one of these commands means the allow rule is missing
  or mismatched; see the stuck playbook, never reshape the command.
