# GCP proofing worker VM

A persistent GCP VM that runs Himmel proofing next to the station, so the 30-day
GCP credits buy extra parallel build and proofing capacity. It is not a CI
runner (those are `scripts/ci/gcp-runners.sh`): it keeps running until its
idle or maximum-lifetime guard stops it, and an interactive SSH disconnect or
Ctrl-C never touches it.

The VM holds one secret: the OpenRouter key. It never holds an Anthropic,
OpenAI, GitHub or Jira credential, and no key sits in a flag, an environment
variable, the VM metadata or on disk.

## How the key stays off the VM

| Layer | What it does |
|---|---|
| `gcp-worker.sh` | Refuses, with exit 2, any argument or `GCP_WORKER_*` value that looks like a key, any flag named like a key, token, password or secret value, any `--metadata` flag, and any of `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `OPENROUTER_API_KEY`, `GITHUB_TOKEN`, `GH_TOKEN`, `JIRA_API_TOKEN`, `TS_AUTHKEY` set in its environment (run with `env -u NAME`). It also refuses to print or send any rendered text that looks like a key. |
| IAM | A dedicated per-worker service account `hw-<name>` (for the default name, `hw-himmel-proofing-worker`) gets `roles/secretmanager.secretAccessor` on the one named secret. There is no project-level binding. |
| VM metadata | Only `enable-oslogin=TRUE` and the startup script. The script holds the secret's name, never a value. |
| Runtime | `himmel-proofing-worker.service` fetches the key from the Secret Manager API with the VM service account's token into `/run/himmel-worker/openrouter-key` (a 0700 `RuntimeDirectory` on tmpfs, file 0600) and refreshes it every 30 minutes. |
| Use | `himmel-proof CMD...` exports `OPENROUTER_API_KEY` from that file into the environment of that one command, so the command's own process holds the key. |

## One-time setup

Replace `PROJECT` with the GCP project id. Run these on the station, logged in
to gcloud as a project owner.

```bash
gcloud services enable compute.googleapis.com secretmanager.googleapis.com iam.googleapis.com --project=PROJECT
gcloud secrets create himmel-openrouter-key --project=PROJECT --replication-policy=automatic
gcloud secrets versions add himmel-openrouter-key --project=PROJECT --data-file=-
```

The last command reads the key from standard input: paste it, then press Ctrl-D.
It never appears in a command line or the shell history.

## Lifecycle

```bash
export GCP_WORKER_PROJECT=PROJECT
bash scripts/station-ops/gcp-worker.sh --dry-run up      # renders every gcloud call, the unit and the bootstrap; calls nothing
bash scripts/station-ops/gcp-worker.sh up                # service account, secret-scoped binding, VM
bash scripts/station-ops/gcp-worker.sh status
bash scripts/station-ops/gcp-worker.sh stop               # keeps the disk, stops compute billing
bash scripts/station-ops/gcp-worker.sh up                 # starts a stopped worker again
bash scripts/station-ops/gcp-worker.sh down               # deletes the VM, the binding and the service account; never the secret
```

`up` is safe to repeat: it checks the secret, creates the service account if
missing, re-applies the (idempotent) secret binding, refreshes the startup
script on an existing VM (so a changed `--secret`, `--idle-minutes` or
`--max-ttl-hours` applies at its next boot) and starts, resumes, leaves or
creates the VM by its state. A lookup that fails for any reason other than
"not found" aborts instead of being read as absence. Each worker name gets its
own service account, so two workers with different secrets never share access.
`down` and an existing-VM `up` refuse (exit 1) a VM that lacks the
`himmel-worker=proofing` label, and `down` leaves the binding and service account
in place if the VM cannot be deleted. `--dry-run up` renders the create path; on
an existing VM the live `up` updates its startup script instead.

`--nested` (with an N2 or N4D `--machine`) creates a VM that can run KVM guests,
which Google deletes after 12 hours of running. Repeating `up --nested` starts
that VM again; it refuses (exit 2) an existing VM created without nested
virtualization, and any existing VM when `--run-token` asks for a fresh one.

A worker name is unique within a project (the service account is named from it,
whatever the zone). To move a worker to another secret, run `down` with the old
`--secret`, then `up` with the new one; `up` alone grants the new secret without
revoking the old. `down` deletes the VM and its boot disk, so copy any work off the
VM first.

Knobs, as a flag or a `GCP_WORKER_*` variable: `--zone`, `--name` (3 to 24 characters), `--secret`,
`--machine` (default `e2-standard-4`; the trial caps regional vCPUs at 8 and the
CI runner pool uses up to 4), `--idle-minutes` (default 30), `--max-ttl-hours`
(default 12), `--repo-url`, `--repo-ref`.

## What the bootstrap installs

A fresh VM can run the VM and end-to-end proofs without further setup:

- Node, at the version and sha256 pinned in `scripts/machine-setup/installer-pins.sh`
  (the `.nvmrc` major, not Ubuntu's), in `/usr/local`.
- The `claude` CLI, pinned in the same file. It is not logged in.
- `gh` from Ubuntu's archive. It has no credential.
- `bubblewrap`, with an AppArmor profile that lets `/usr/bin/bwrap` alone create
  user namespaces. Ubuntu 24.04 refuses them to unprivileged programs, and the
  system-wide restriction stays on.
- `bun`, `rsync`, `socat`, `tmux`, `shellcheck` and a C toolchain.

The startup script runs at every boot, so a VM made before a pin changed picks up
the new version after `up`, or `stop` then `up` when it is running.

## Tailscale

The bootstrap installs Tailscale. Enrolment is by login URL, so no auth key is
created or stored:

```bash
bash scripts/station-ops/gcp-worker.sh --print-tailscale-cmd
```

It prints the `gcloud compute ssh` line, the install command and
`sudo tailscale up --ssh --hostname=himmel-proofing-worker`. Run the last one on
the VM, open the URL it prints, and approve the machine in the tailnet.

## Getting Himmel onto the VM and proofing

The VM has no GitHub credential, so it cannot clone a private repository. Either
pass a public `--repo-url` to `up`, or push the tracked files over the tailnet
once it is enrolled:

```bash
git ls-files -z | rsync -a --from0 --files-from=- ./ himmel@himmel-proofing-worker:himmel/
```

Then work as the `himmel` user. Long runs go in tmux and take the key through
the wrapper:

```bash
ssh himmel@himmel-proofing-worker
cd himmel
tmux new -s proof
himmel-proof bash scripts/evidence/prove.sh ...
```

Detach with Ctrl-B d. The worker service and the tmux session survive the
disconnect.

## Spend guardrail

`himmel-worker-guard.timer` runs every minute and powers the VM off when it has
been idle for `--idle-minutes`, or up for `--max-ttl-hours` however busy. The VM
counts as busy while someone is logged in, a tmux server runs, a `himmel-proof`
command is alive, or the one-minute load is 0.30 or more. A stopped VM bills no
compute; `up` starts it again and the lifetime clock restarts.

## What the suite does not show

`scripts/station-ops/test-gcp-worker.sh` runs against stub `gcloud` and `curl`.
No live project, VM boot, Tailscale enrolment or Secret Manager call has been run
by it; the first `up` in the real project is the live proof.
