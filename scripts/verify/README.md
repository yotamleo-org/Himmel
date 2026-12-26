# scripts/verify

`t1.sh` is the T1 proof harness: it runs one real check inside an unprivileged `bwrap` sandbox
against `HEAD` (twice) and against the merge-base with `--base`, and writes the artifact a
verification gate reads.

```bash
bash scripts/verify/t1.sh --ticket HIMMEL-N --base origin/main [--class fix|feature|refactor|perf] \
    [--share-net] [--allow-stderr] [--with-cred NAME]... [--entrypoint <path>] \
    (--check-file <tracked-path> | -- <real entrypoint cmd...>)
```

## What the sandbox is

- `--die-with-parent --unshare-user --unshare-pid --unshare-ipc`, plus `--unshare-net` unless
  `--share-net`. Under `--unshare-net` every run has a private loopback, so two runs can bind the same port.
- `--ro-bind / /`, with `/run` and `/run/user/<uid>` replaced by empty tmpfs: the host session bus,
  the keyring and every other user socket are unreachable. `--dev /dev`, `--proc /proc`, an empty system tmp.
- A throwaway `$HOME` and `$TMPDIR` under `${TMPDIR:-$HOME/himmel_tmp}/verify-t1-*`, removed on exit.
  `~/.bun`, `~/.local/bin`, `~/.local/share/claude` and `~/.t3/bin` are bound read-only so the real
  `bun`, `t3` and `claude` binaries still run.
- The environment is cleared. Only `PATH`, `HOME`, `TMPDIR`, `USER`, `LANG`, `TERM`, `HIMMEL_VERIFY_T1=1` and
  `HIMMEL_SECRETS_KEYRING=off` cross. A credential crosses only through `--with-cred NAME`, which is recorded
  by name in `creds[]` (never the value).
- The worktree under test is bound writable. Untracked `.env*` files at any depth and unix sockets in it and in
  the toolchain directories are masked with an empty file. When the worktree is a linked worktree of a primary
  checkout, the primary checkout's path inside the sandbox shows the tree under test (without `.git` and
  `.env*`), so scripts that resolve their anchor to the primary checkout run the code under test, not `main`.
- The base leg runs in a detached `git worktree` of the merge-base, removed on exit. A command argument that names
  a path inside the worktree is rewritten to the same path in the tree of that leg.
- A leg whose sandbox does not start is a harness error (exit 2), never a failing observation.
- The value of a `--with-cred` variable is replaced by `<CRED:NAME>` in every observable. A check can still
  print an encoded or partial form of it, so pass a credential only to a check you have read. The recorded
  `cmd` is not redacted: never put a credential value in the command line.

`t1.sh` fails closed: no Linux, no `bwrap` or no unprivileged user namespaces (Ubuntu 24.04 restricts them with
AppArmor) is exit 2 with a diagnostic, never an unsandboxed run. macOS has no `bwrap`; a macOS proof is a T3
clean-room run, not a T1 run.

## Exit status

Exit 0 only when all of these hold:

- `HEAD` exits 0 and, unless `--allow-stderr`, writes nothing to stderr;
- two runs of `HEAD` observe the same exit code, stdout and stderr (`deterministic`);
- no observable embeds the head, base or merge-base commit SHA;
- the class holds: `fix` needs the base to fail (`rc_base != 0`); `feature` needs the base and head observables to
  differ; `refactor` and `perf` need them identical.

`--check-file` runs a committed, unmodified check (for example `scripts/proof/checks/<project>/<n>.sh`) against both
trees, using the same bytes for each; the artifact records its path and git blob.

## Artifact

`${HIMMEL_VERIFY_DIR:-~/.himmel/verify}/<head-sha>/t1.json`, schema 1:
`schema, tier, class, check_path, check_blob, harness_blob, head, base, merge_base, rc_base, rc_head,
observable_base, observable_head, deterministic, creds, net (none|host), started, ended, cost_usd (0)`, plus
`ticket, cmd, entrypoint, head_dirty, allow_stderr, wall_ms_head, wall_ms_base`. The artifact is evidence, not a signature: a gate
re-runs the check from its own anchor copy.

A check that needs a third-party service should replay a captured real response, not call the live API.

## Tests

`bash scripts/quiet-run.sh suite -- bash scripts/verify/test-t1.sh` runs real `bwrap`, `git` and scripts, with no stubs.

## T2: many worktrees on one warm VM

```bash
bash scripts/verify/t2.sh --ticket HIMMEL-N [--vm NAME] [--repo DIR] [--base REF] [--system] -- <cmd>
```

- Jobs share one booted `himmel-ar-1`/`himmel-ar-3`. Each gets its own guest user `v-<ticket>` and a `bwrap`
  sandbox with a private network, `/tmp` and `/home`. Only the diff against the merge base is copied per job,
  plus a generated canary `.env`. The user is removed afterwards.
- The first job boots a powered-off VM from its warm snapshot and the last one out powers it off. A VM that was
  already running and unleased is left running; one leased by another session is refused.
- `--system` runs the command as root without the sandbox, alone on the VM, and restores the snapshot after.
- Writes `~/.himmel/verify/<head>/t2.json`. Exit: 0 passed, 1 failed, 2 usage, 3 no free VM, 4 setup failed.

## Live target: which machine a change needs

```bash
node scripts/verify/live-target.mjs route --key <KEY> [--key <KEY>]... [--changed-file <path>]... [--recorded <target>] [--pick] [--json]
```

`--key` and `--changed-file` repeat; with no `--changed-file` nothing is required. A path must be plain and
repo-relative: a leading `/`, `./`, a `..` or an empty segment exits 2.

- `live-targets.json` holds one row for each target (`container`, `full_vm`, `tart`, `microvm`, `boat`), with its
  backend, machine capability, worker profile, `gate`, `loop` and `billed`, and the path floor. Every `gate` is
  `observe`. A target whose `loop` is `false` can never be `enforce`.
- `kept` is what `scripts/evidence/required.sh runtime` keeps, plus the floor rows marked `always`. With no kept
  path nothing is required, whatever the ticket's record says. Otherwise each floor target is required, and the
  ticket's recorded target (`himmel-state.mjs proof list <KEY>`) is added only when it ranks above them all.
  `--recorded` replaces the read. With several keys the highest record counts.
- `--pick` hands each capability to `scripts/lanes/balance-machines.mjs pick`. With no registry file only `vbox-vm`
  resolves, to `local`. It reads no occupancy and says so with an empty `--occupancy-json`: the answer is a capable,
  enabled machine, not a free one.
- Exit: 0 routed (the set may be empty), 2 usage, 3 no capable machine, 4 an input other than the table cannot be
  read (no state database, output that is not JSON, an unknown target, `required.sh` or `paths.tsv`), 5 the table
  cannot be read. Neither 4 nor 5 prints a set.
- No caller exists yet. `bash scripts/quiet-run.sh suite -- bash scripts/verify/test-live-target.sh` runs it from a
  scratch copy with a fake state command; four rows run the real one against a scratch database.
