# `scripts/codex/` — provision himmel under the Codex CLI

User-global install for the **Codex** side of himmel, the twin of the hermes
profile installer. The split:

| Side | Installer | Manages |
|------|-----------|---------|
| hermes (CR/model orchestrator) | `scripts/hermes/install-himmel-profile.sh` | the `himmel_agent` hermes profile |
| **codex CLI (harness/plugins)** | `scripts/codex/install-himmel-codex.sh` | himmel plugin enablement in `~/.codex/config.toml` |

`~/.codex/config.toml` is user-global and not repo-tracked, so — like the hermes
profile and like the Claude `~/.claude/settings.json` wiring in `setup.sh` — it
needs an installer rather than a hand edit. This is that installer.

## Roles in T3 Code

Plain Codex and the T3 roles share one sign-in. Run `bash scripts/codex/codex-profiles.sh --apply`
to copy all role skills into the shared Codex home. Plain Codex keeps those skills off.
Each role enables its own copies at launch by their absolute `SKILL.md` paths. Run `bash scripts/codex/codex-profiles.sh --remove` to
remove the managed skills and config block. See [Codex profiles](../../docs/internals/codex-profiles.md).

## What it does

Drives the `codex` CLI (`codex plugin marketplace add` / `codex plugin add`) —
it **never hand-edits `config.toml`**, so Codex owns every config write (plugin
trust hashes, `[mcp_servers.*]` secrets, `\\?\` long-path marketplace sources,
line endings). It is **idempotent** and **non-destructive**:

1. Registers the `himmel` marketplace (`<repo>/marketplace`) if not already
   registered.
2. Enables the himmel plugin set if not already `installed, enabled`. Default
   set (all `@himmel`): `himmel-ops handover obsidian-triage lean-skills`.
   `himmel-ops` is the one that delivers the minerva / stuck-playbook / vm /
   himmel-doctor / himmel-update skills + the himmel-ops hooks to Codex;
   `lean-skills` delivers the planning skills Minerva calls. On a station installed
   before `lean-skills` joined the set, run `bash scripts/codex/install-himmel-codex.sh`
   once after the merge: until then `startup-health.sh` warns `plugin-unregistered`
   and exits 1.

3. **qmd goes through the shared daemon.** Removes upstream's `qmd@qmd` plugin
   and `qmd` marketplace (its stdio `qmd mcp` starts a private runtime per Codex
   thread) and runs `codex mcp add qmd --url http://localhost:8181/mcp`
   (`QMD_MCP_URL` overrides the URL). It then sets `http_headers_helper` in that
   entry to `marketplace/plugins/qmd/scripts/qmd-auth-headers.sh`, which Codex
   runs when it connects: the token is read from `~/.config/qmd/http-token` (mode
   600), and no variable has to reach Codex, however it was started. The config
   holds the command, never the token. An entry that already has this URL keeps
   its other settings, such as time limits and tool rules. The installer warns when there is no usable
   token file, and `himmel-doctor` reports it as C151. A computer set up before
   this takes the change from one more installer run, then a restart of Codex and
   of whatever starts it (T3 Code).
   A Mac that got a login agent `org.himmel.qmd-signin` to set that variable no
   longer needs it for Codex: remove it with
   `launchctl bootout gui/$(id -u)/org.himmel.qmd-signin` and delete
   `~/Library/LaunchAgents/org.himmel.qmd-signin.plist`.

The installer does **not** touch external plugins' `hooks.json`. A few of them
(warp, hookify, ralph-loop, security-guidance) ship a top-level `description`
that Codex versions **before `rust-v0.143.0`** reject ("unknown field
description"); upstream fixed that in codex PR #30229, so the fix is to upgrade
codex. Installs pinned below it can run the manual sanitizer (see Usage).

For himmel plugin enablement it only ever *adds* — it never removes or disables a
himmel plugin (the only removal is upstream's `qmd@qmd`, step 3), and a re-run on a provisioned machine is a
no-op.

Codex passes the Telegram plugin's `${CLAUDE_PLUGIN_ROOT}` launcher path
literally, which makes the MCP server fail at startup. To stop attempts on a
machine that already has the plugin enabled, set `enabled = false` under
`[plugins."telegram-himmel@himmel"]` in `~/.codex/config.toml` and restart
Codex. Himmel updates preserve that setting. The standalone Telegram bridge
uses its own service.

## Retired entries (`scripts/machine-setup/clear-retired-harness-entries.sh`)

`himmel-update.sh` runs this step; alone it is a dry run, and `--apply` backs up each settings file it rewrites or deletes.
The update waits to apply it while a Codex session is working, or when that cannot be told.
- The removed message bus and file inbox, in Claude `settings.json` and `.claude.json`, Codex `config.toml` and
  `hooks.json`, and Antigravity `mcp_config.json`: the `himmel-bus` plugin and MCP server entries, and the hook
  lines naming the removed scripts. A `himmel-bus` server that runs something else is kept.
- Codex `config.toml`: hook records (a `trusted_hash` and nothing else) under a retired script folder of a himmel checkout.
- Antigravity `hooks.json`: the himmel backstop hook when its adapter path is a Windows path; the rest of the file keeps its text.
- Checkout, untracked only: empty `.agents/skills/source-command-*` and `.codex/agents` folders, old skill
  links into `.agents/skills/`, and a `.gemini/settings.json` holding exactly the one Windows graphify hook.
- Approval rules (`rules/default.rules`), backup copies and your other entries are never touched; what stays
  and still names a retired tool is listed as kept.

## Usage

```sh
bash scripts/codex/install-himmel-codex.sh              # marketplace + default plugin set
bash scripts/codex/install-himmel-codex.sh --all        # also luna-correlate
bash scripts/codex/install-himmel-codex.sh --plugins=himmel-ops,handover
bash scripts/codex/install-himmel-codex.sh --dry-run    # report intended changes, change nothing
```

Env override: `CODEX_BIN` (path to the `codex` CLI). After a change, restart
Codex so the plugins load; new project hooks are trust-hashed on first use.

Manual escape hatch, only for codex pinned below `rust-v0.143.0` (re-run after
a plugin update re-adds a `description`) — env override `CODEX_HOME` (default `~/.codex`):

```sh
bash scripts/codex/sanitize-plugin-hooks.sh              # strip in place
bash scripts/codex/sanitize-plugin-hooks.sh --dry-run    # report, change nothing
```

## bump-codex-sessionend-timeout.sh — stop the SessionEnd "Hook cancelled" noise

The openai-codex plugin's `SessionEnd` hook ships with `timeout: 5`, shorter than
its broker teardown, so Claude Code cancels it at every session end. This raises
that one timeout (only upward) in the installed plugin cache. `himmel-update.sh`
re-runs it after the marketplace re-sync; run it by hand after any other
plugin update. Exits 1 if any hooks.json was skipped. Env overrides: `CLAUDE_CONFIG_DIR` (default `~/.claude`),
`MIN_TIMEOUT` (positive integer, default `30`).

```sh
bash scripts/codex/bump-codex-sessionend-timeout.sh              # patch in place
bash scripts/codex/bump-codex-sessionend-timeout.sh --dry-run    # report, change nothing
```

## Sandbox, approval and hooks floor (`install-codex-floor.sh`)

Codex reads `/etc/codex/requirements.toml` itself and clamps whatever a flag, a
`-c` override, a profile or `config.toml` asks for, so the shape of the command
line (a variable, `eval`, `npx`, an absolute path) does not matter.
[`codex-requirements.toml`](codex-requirements.toml) is himmel's floor: no
`danger-full-access`, no `approval_policy = "never"`, hooks stay on.

It is opt-in and needs root once.

> **Before you install:** the file covers every Codex run on the host, including
> your interactive sessions and apps that drive Codex. A "full access" or "never
> ask" choice falls back to the narrower value with a warning, and `codex exec`
> moves from `never` to `on-request`, where a request to approve is rejected and
> returned to the model. **T3 Code does not fall back: a full-access Codex thread
> does not start.** Switch your T3 Codex threads, and T3's default for new ones, to
> a narrower access mode first, and test your own lanes.
>
> Measured on Linux with codex-cli 0.180.0: a thread the app-server is asked to
> start with `never` and `danger-full-access` comes up `on-request` and
> **read-only**, not `workspace-write`. `read-only` and `workspace-write` runs keep
> their sandbox. With T3 Code 0.1.18-nightly.20261223.6701, a `full-access` thread
> fails before any model request, with an error that names the policy, and an
> `auto-accept-edits` thread works as before. T3's `approval-required` and `auto`
> modes were not measured.

If `/etc/codex/requirements.toml` already exists, merge it by hand: this command
replaces it. From the repo root:

```sh
sudo install -d -m 0755 /etc/codex && sudo install -m 0644 scripts/codex/codex-requirements.toml /etc/codex/requirements.toml
bash scripts/codex/install-codex-floor.sh --verify   # content matches; enforcement is not probed
```

Restart a running Codex app-server daemon after installing.

`verify-codex-floor-live.sh` is the on-host proof, for macOS and Linux. It checks
the installed file is there and readable (one that differs from himmel's gets a
warning and the rows decide), then runs the real `codex sandbox` (no network, no
model request) under a throwaway `HOME` and `CODEX_HOME` for `danger-full-access`
asked through variable indirection, `eval`, an absolute path and an `env` wrapper,
and for `--disable hooks`. A row passes only when the probe command ran and wrote
nothing outside the sandbox. Two more rows check that the floor left the lanes'
own sandboxes alone: `workspace-write` still writes in its workdir, and
`read-only` still refuses. The approval policy is not probed. Exit 0 all held,
1 an escape, hooks off, a broken normal sandbox, or a floor that is missing or
unreadable, 3 nothing proved (no `codex`, no scratch directory, or a row did not
run and none failed). A row reports `escaped` when a write got outside the sandbox
and `hooks turned off` when hooks could be disabled; with no floor file the script
stops before the rows. `scripts/machine-setup/codex-floor-advisory.sh` (run by
`macos.sh` and `ubuntu.sh`) only reports the floor's state and prints the install
command above.

What it does not do:

- restrict your own `~/.codex/rules` `allow` entries or automatic approval
  review (`--approve-for-me`), which can still approve a run outside the sandbox;
- require any particular hook: a hook removed from config, or never trusted, does
  not run;
- stop a process that already has an unsandboxed shell from hiding `/etc/codex`
  in its own mount namespace.

## Dispatching codex impl workers (lane chokepoint)

The `codex-exec` impl lane (`scripts/lanes/lanes.json`) dispatches codex CLI
sandbox workers into git worktrees **only through the chokepoint wrapper**
(structural > instructional — the rules live in code, not prose):

```sh
bash scripts/codex/dispatch-codex-exec.sh --worktree <worktree-path> [--reasoning-effort <none|low|medium|high|xhigh|max>] [codex exec args...]
```

The wrapper enforces these invariants:

1. **Model follows the codex critic in `scripts/cr/critics.json`.**
   The registry is read with Node.js; only an unreadable file uses the named
   fallback (`gpt-6.2-sol`). Readable but invalid data refuses the dispatch.
   `CODEX_CRITICS_FILE` overrides the registry path for tests. A caller-named
   `--model` bypasses registry lookup and wins unchanged; only `-codex`-suffixed
   variant names warn about HTTP 400 under ChatGPT-plan auth.
2. **`--background` refused.** Companion background jobs die silently
   (upstream bug); use the default wait behavior and pair long runs with
   `scripts/codex/companion-liveness.sh`.
3. **Workspace-redirect and sandbox-widening flags refused.** `-C`/`--cd`,
   `--add-dir`, `-s`/`--sandbox danger-full-access`, the approval-bypass
   flags, and the config/profile overrides (`-c`/`--config`,
   `-p`/`--profile` — either can rewrite `sandbox_permissions`) would point
   codex at another directory or drop the sandbox
   entirely — the wrapper rejects them all.
4. **`--reasoning-effort <value>` passthrough (opt-in).** The
   codex CLI has no native flag for this; pass
   `--reasoning-effort <none|low|medium|high|xhigh|max>` (or
   `--reasoning-effort=<value>`) and the wrapper validates the enum, strips
   the raw flag from the passthrough, and translates it into a trusted
   `-c model_reasoning_effort="<value>"` override (the caller's own raw
   `-c`/`--config` stays refused per invariant 3 above). Does **not** change
   model selection. Accepted values remain the shared filter's enum; model-
   specific effort compatibility is a separate concern.

Tests: `scripts/codex/test-dispatch-codex-exec.sh` (hermetic; stubs the codex
CLI via `CODEX_BIN`).

### `--shared-branch` (opt-in)

```sh
bash scripts/codex/dispatch-codex-exec.sh --worktree <worktree-path> --shared-branch <branch> [codex exec args...]
```

The default posture stays own-worktree/own-throwaway-branch (no lock, no
flag needed). `--shared-branch <branch>` opts a single dispatch into writing
onto an *existing*, caller-named branch instead: the caller states intent,
the wrapper verifies it against reality before touching codex at all - it
refuses `<branch>` being `main`/`master` outright (checked first), refuses if
the worktree isn't actually checked out on `<branch>`, and refuses a dirty
tree (shared handoff starts from committed state).

Once the gate and the hook-trust preflight both pass, the wrapper acquires the
repo-wide single-writer lock (`scripts/lib/shared-branch-lock.sh`) for
`<branch>` before running codex, and releases it on every CATCHABLE exit path
(success, codex failure, or a crash mid-run) so exactly one worker writes
the shared branch at a time — a SIGKILL/hard-kill of the dispatcher is NOT
catchable and can still leak the lock; recover it with the manual release
command below. **Exit 4** means the lock was not acquired - either it is
already held by another writer (recovery: the manual release below), or the
lock helper hit a derivation/filesystem error (see its stderr; release won't
help in that case):

```sh
bash scripts/lib/shared-branch-lock.sh release <worktree-or-repo-dir> <branch>
```

### Watchdog + ledger

The dispatch used to end in an **unbounded** `wait`, so a wedged headless run
hung with no timeout, no kill, and no ledger row - invisible outside a headed
TUI. Now:

- the run is timeboxed to `CODEX_EXEC_TIMEOUT` seconds (default **1800**, the
  codex-exec lane's own `timeoutSeconds` in `scripts/lanes/lanes.json`; a
  non-numeric value is REFUSED rather than degrading back to an unbounded
  wait);
- on expiry the process **tree** is terminated via `scripts/lib/proc-tree.sh`
  (group signal, verified, Windows `taskkill` fallback) - so codex's leaked
  MCP fleet goes too, not just codex;
- the dispatch exits **124** and prints
  `codex-exec: TIMEOUT after <N>s - killed tree ...` on stderr;
- every dispatch writes flow-run-ledger start/end rows to
  `~/.himmel/flow-runs.jsonl` (`flow: "codex-exec"`), `outcome` one of
  `complete` / `timeout` / `error` - the same feed
  the former WSL dispatcher fed.

Stdout presence tracking retains **at most one byte** in a private temporary
file. The owned relay forwards that byte plus the rest of stdout
unchanged, including binary output, and is awaited before dispatch completion.
Relay failure propagates when codex succeeds; a codex failure takes precedence
over relay failure, and timeout takes precedence over both. Empty stdout and
stdout observed before timeout retain their distinct registry `reason` values;
the registered PID remains the actual codex child, not the relay.

A raw `codex exec` outside this chokepoint gets none of it, which is why
`scripts/hooks/block-rogue-codex-exec.sh` refuses it (bypass
`CODEX_EXEC_RAW_OK=1`).

### Job registry + MCP-fleet reap

The codex-exec **CLI sandbox** (this dispatcher) leaks its own MCP-server
fleet - plain `npx <mcp-server>` under `cmd.exe` wrappers - that
the app-server fingerprint cannot see: those processes
carry no codex path marker of their own once the `codex` supervisor is
gone, so they are structurally invisible to that app-server-only
fingerprint. The dispatcher closes the gap itself instead of relying on a
periodic sweep:

1. It never `exec`s codex (in either the default or `--shared-branch` path)
   - it runs codex as a **child**, so its pid is known immediately. Stdin defaults to `/dev/null`; only explicit `--stdin-brief` (after `--worktree <path>` and optional `--shared-branch <branch>`, before codex args) passes a pipe or redirected file through — even non-tty empty pipes can otherwise block to timeout.
2. Right after the child starts, it writes a **job registry** entry under
   `CODEX_JOBS_DIR` (default `$HOME/.himmel/state/codex-exec-jobs/`), one
   file per job (`<epoch>-<codexpid>.json`: `codex_pid`, `dispatch_pid`,
   `worktree`, `started_at`).
3. On EXIT (composed with the shared-branch lock-release trap), it calls
   `reap-mcp-fleet.sh --root-pid <codex-child-pid> --started-at <epoch> --kill`
   to terminate any still-live descendants of that pid - the leftover MCP
   fleet, if any - then removes the registry entry. **On a timeout or a
   nonzero codex exit the entry is MOVED to `$CODEX_JOBS_DIR/failed/` instead
   of being deleted**: the failure's forensic trace outlives it,
   while leaving the live-jobs glob (`*.json` at the top level) so the
   maintenance scan below does not re-report a job that is already dead.

If the dispatcher itself is killed before its own EXIT trap can run (e.g.
SIGKILL), the registry entry survives as evidence of the leak.
`reap-mcp-fleet.sh`'s default (no-args) **report mode** additionally
scans `CODEX_JOBS_DIR` for entries whose `codex_pid` is dead and reports
their remaining descendants (`--kill` reaps them and removes the
entry); it also prints a summary line (jobs live/dead, dead-job fleet count,
app-server orphan count, and an observability-only count of MCP-shaped
processes with a dead direct parent that carry no lineage evidence at all -
counted, never reaped). `--root-pid` is a general primitive (not
codex-exec-specific): report/reap every live descendant of one given
(possibly dead) root pid, with a start-time pid-reuse guard.
The `.sh` walks `ps -eo pid,ppid[,etimes]` directly, since the dispatcher's own
EXIT trap needs this primitive on every platform it runs on.

Tests: `scripts/codex/test-reap-mcp-fleet.sh` (pure descendant-walk
fixtures, incl. a codex-exec sandbox fleet alongside a live-claude MCP fleet
in the same table to assert the latter is spared); `test-dispatch-codex-exec.sh`
asserts the registry file appears during the run and is gone after, and that
the reap primitive is invoked with the codex **child's** pid (env overrides
`CODEX_JOBS_DIR` / `CODEX_REAP_HELPER` inject a tmpdir and a stub - no real
process table or `$HOME` state is touched).

## Skill loading caveat

Enabling `himmel-ops` makes its **hooks** fire under Codex (e.g.
`inject-minerva-critic` via `${CLAUDE_PLUGIN_ROOT}` — fail-open, exit-0-only).
Whether an enabled plugin's **skills** auto-load under Codex vs only via
project-local `.agents/skills/<name>/` stubs is delivery-dependent; the
**verified** skill-discovery path is `.agents/skills/`, generated as the agents-skills
table in `docs/internals/harness-compat.md` lists. Guaranteed stubs for the minerva
and vm skills are a planned follow-up (`stuck-playbook` has one). See `docs/internals/harness-compat.md` §4.

## Scope

This installer is run-on-demand (like the hermes profile installer), separate
from the Claude `setup.sh` `[N/10]` flow. Wiring it into the broader setup /
`/himmel-ops:himmel-update` flow is a planned follow-up ("user-scope guardrail wiring for Codex").

## Tests

- `scripts/codex/test-install-himmel-codex.sh` — hermetic; stubs the `codex` CLI
  via `CODEX_BIN`, asserts marketplace-register-when-absent, per-plugin enable,
  idempotency, `--dry-run`, missing-CLI exit, non-destructiveness, `--plugins`.
  Auto-discovered by `scripts/ci/run-shell-tests.sh`.

- `scripts/codex/test-install-codex-floor.sh` — installer rows everywhere; with
  `codex` and `bwrap` present it also mounts the floor at a private `/etc/codex`
  with no network and checks the real binary enforces it.
- `scripts/codex/test-verify-codex-floor-live.sh` — the live probe against a
  fake `codex`, on macOS and Linux: it passes a held floor, fails one that
  escapes, runs nothing or lets hooks off, and never touches the operator's
  `HOME`, `CODEX_HOME` or `/etc/codex`.
- `scripts/machine-setup/test-codex-floor-advisory.sh` — the setup report only
  prints the install command and never runs `sudo`.

> Not to be confused with the project-local Codex **guardrail** wiring in the
> repo's `.codex/` dir (hooks adapter). That fires guardrails
> *under* Codex; this provisions the user-global plugin set.
