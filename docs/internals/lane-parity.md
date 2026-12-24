# Lane-parity index

This page shows, for each worker lane (a runtime himmel can hand work to),
which of himmel's guardrails reach that lane and which test proves it. It
extends [`harness-compat.md`](harness-compat.md) lane by lane. The guard set
comes from the hooks listed in [`enforcement.md`](enforcement.md). Three suites
read this page: `scripts/parity/test-guard-conformance.sh` parses the
deny-guard x lane table, `scripts/lanes/test-lane-parity-check.sh` checks the
CLI lane parity table against the real hook wiring, and
`scripts/parity/test-ws5-invariants.sh` checks that the copilot / cursor rows
stay `deferred`.

> **Note:** this index records compatibility/parity, not current routing —
> dormancy status for impl lanes (hermes-oneshot and codex-exec are dormant; the GLM lane was removed) lives in `scripts/lanes/lanes.json` /
> [`lane-calibration.md`](lane-calibration.md), not here.

## Doctrine

**Compatibility doctrine.** Every worker lane is meant to run under the same
himmel setup -- the same deny-guard guardrails, the same vault/memory substrate,
the same ship-flow -- so workers are interchangeable and their outputs land in
compatible shapes. The tables below record where a lane has a guard and where a
gap is ticketed. A suite fails when the deny-guard table cites a test that does
not exist and when the CLI table drifts from the hook wiring.

Claude Code reads the root `CLAUDE.md`. Codex, Grok Build, Copilot and
Antigravity use the independently authored `AGENTS.md`. Trusted Grok also
loads `CLAUDE.md`. Hermes reads `SOUL.md` for identity and per-context
instruction files. The [startup probes](harness-compat.md#turn-0-load-probed-2026-12-01)
record which files the tested harnesses actually loaded.

**The index shows the lane verdict; it is NOT the trust gate.** The lane
verdict, which is not merge trust (the chief's GO is), is given by the lane gate in
[`validation-gates.md`](validation-gates.md); the lane-verdict column only names
that gate (`gate-owned`) and no suite reads it. "Row green" is a composite, not
a trust ruling.

**GLM (removed).** The GLM lane was reachable by three paths, each proven
separately: the two Claude Code paths (the backend swapped; the native
PreToolUse hooks) and a hermes path (fenced by `parity_guard.py`, since the CC
hooks do not load under hermes). Its dispatcher, launcher and registry row are
deleted, as is its classifier tail in the worker write
fence, so the two Claude Code paths have no row or column below.
`parity_guard.py` still refuses that engine as untrusted.

## Invariant guard set

The load-bearing distinction: of the PreToolUse and PostToolUse hooks, only
the DENY-guards are parity-relevant: they are the hard blocks a non-native lane must replicate.
The non-deny hooks are EXCLUDED from the per-lane map, because enumerating them
per lane produces spurious `GAP`s (e.g. "codex lacks `auto-arm-on-cap`") that
swamp the real gaps.

**Deny-guards a non-native lane must replicate** (6 PreToolUse hooks + the
git-hook gates):

- `block-edit-on-main`
- `block-read-secrets`
- `block-backend-tier`
- `block-docker-privesc`
- `block-rogue-claude-schedule`
- `block-merged-pr-commit`
- the pre-commit / pre-push git gates (harness-independent -- git runs them on
  every lane that commits): `agents-md-fresh`, `agents-skills-fresh`,
  `platforms-tested`, `security-reviewed`, `doc-guard`, `gitleaks`, and the rest
  of the `.pre-commit-config.yaml` gate set.

**Non-deny hooks -- NOT mapped per-lane.** The four below are the ones most
often mistaken for deny-guards:

- `auto-approve-safe-bash` -- an auto-APPROVER (a fail-open permission helper),
  not a deny-guard.
- `auto-arm-on-cap` -- a fail-open cap watchdog; no non-native analog.
- `check-cr-marker-on-pr-create` -- a PR-time marker check, not a runtime deny.
- `auto-arm-on-subagent-cap` (PostToolUse) -- a cap detector, not a deny-guard.

### Write-authority / external-write fence (a cross-lane dimension, not a deny-guard hook)

Write-authority is the load-bearing parity dimension, but
`block-worker-write-fence.sh` is not one of the six deny-guards above. Its GLM
push / network / `mcp__*` classifier tail was deleted; it now
holds only the pin-dir and anchor-tamper fences. It is recorded here as its own
dimension row so every write-fence cell sits in a real row (no home-less cell).

| Lane | Write-authority / external-write fence |
|---|---|
| main-claude | auto-mode classifier |
| codex-direct | `tested:scripts/hooks/test-block-terminal-write-fence.sh` -- the terminal write/push/network fence (codex-lane classifier substitute), e2e-proved through the adapter (`scripts/hooks/test-codex-adapter-e2e.sh`). The Edit/Write patch path is fenced by `block-edit-on-main.sh` via the adapter. |
| antigravity-t3 | `tested:scripts/hooks/test-block-terminal-write-fence.sh` `tested:scripts/hooks/test-antigravity-adapter-e2e.sh` -- terminal write/push/network fence enforced with all `*_OK` overrides stripped; `edit_file`/`write_file` fenced by `block-edit-on-main.sh` plus both-home and `.agents/**` self-protect through `scripts/hooks/antigravity-hook-adapter.sh`. T3 MCP: the same tool policy as the Claude and Codex lanes (decision 1306): the shared chain (`mcp-policy.sh`, `block-backend-tier.sh`, `guard-t3-thread-tools.sh`, `peer-taint-gate.sh`) decides each tool, with no lane-only allowlist; `tested:scripts/t3/test-t3-guard-conformance.sh` asserts one verdict per tool across the three lanes. |
| hermes-main (DEFAULT; engine gpt-6.1-sol; GLM removed) | `parity_guard` push/PR fence -- `tested:scripts/hermes/test-parity-guard.sh` (write-fence; the CC hook does NOT fire under hermes, parity_guard is the sole fence). The other deny-guards are enforced by parity_guard too (all `present`). |
| copilot / cursor | `deferred` |

## Token vocabulary (machine-readable; defined once)

Every index cell carries a token from this FIXED vocabulary.
`test-guard-conformance.sh` parses the first three (and `n/a`) in the deny-guard
table; do not introduce synonyms.

- `tested:<relative/path>` -- a real proving test/script path (the two tested
  columns: rule projection, guardrail firing).
- `GAP` -- no proving test exists for this cell.
- `pending:<TaskN>` -- the verdict waits on a numbered follow-up task and is
  not yet resolved. No cell carries it today.
- `asserted-only` -- a doc-asserted column (skills/cmds, vault/memory), not
  tested.
- `gate-owned` -- the lane-verdict column, filled by the lane gate in
  [`validation-gates.md`](validation-gates.md), not by this index.
- `native` -- the lane runs the native Claude Code ruleset/hooks directly (the
  baseline).
- `native,no-seed` -- the native ruleset is read from LIVE config (no seeded
  copy, no drift dimension).
- `deferred` -- the lane is soft-deferred (no free usage tier); the row is
  present, not active.

Column status: **rule projection** + **guardrail firing** are the two TESTED
columns (cells carry `tested:<path>` / `GAP` / `pending:`); **skills/cmds** +
**vault/memory** = `asserted-only`; **lane verdict** = `gate-owned`. A row is
`tested`-green only when every deny-guard cell in its lane's column of the
guard x lane sub-table below is `tested:<path>` -- no `GAP`, no `pending:`.

## Lane-parity index

| Lane | Rule projection | Guardrail firing | Skills/cmds | Vault/memory | Lane verdict |
|---|---|---|---|---|---|
| main-claude | `native` (CLAUDE.md) | `native` (hooks + classifier) | `native` | `native` | `native` (baseline) |
| codex-direct | `tested:scripts/hooks/test-check-agents-md-fresh.sh` (independently authored root files) | `tested:scripts/hooks/test-codex-run-hook.sh` | `asserted-only` | `asserted-only` | `gate-owned` |
| antigravity-t3 | `tested:scripts/hooks/test-check-agents-md-fresh.sh` (independently authored root files) | `tested:scripts/hooks/test-antigravity-adapter-e2e.sh` | `asserted-only` | `asserted-only` | `gate-owned` |
| hermes-main (DEFAULT; engine gpt-6.1-sol; GLM removed) | `AGENTS.md (loaded)` (`tested:scripts/hermes/test-agents-reach.sh`) | `tested:scripts/hermes/test-parity-guard.sh` | `asserted-only` | `asserted-only` | `gate-owned` |
| copilot / cursor | `deferred` | `deferred` | `deferred` | `deferred` | `deferred` |

Notes on the guardrail-firing cells. codex-direct reaches the native block-* hooks THROUGH the
`.codex/hooks.json` adapter (the exit-2 to deny translation proved by
`test-codex-run-hook.sh`); the per-guard codex resolution is enumerated in the
guard x lane sub-table below. hermes-main's `parity_guard` fences both
engines; its write-fence is in the write-authority row above
(`tested:scripts/hermes/test-parity-guard.sh`), and the other deny-guards are
in the hermes table below ("What `parity_guard.py` enforces under hermes").

## Guard-firing conformance sub-table (deny-guard x lane)

The top-level index carries ONE guardrail-firing cell per lane; this
sub-table expands each non-native lane's proof per invariant deny-guard (the
six PreToolUse deny-hooks plus the cross-lane write-authority dimension) into
a real proving test or `GAP`. `scripts/parity/test-guard-conformance.sh`
parses this table by its HTML-comment anchor, not its heading text, so the
anchor is the stable parse key.

Cells use the token vocabulary above (`tested:<path>` / `GAP` /
`pending:<TaskN>`). A lane column is **`tested`-green** iff EVERY cell in it --
across all six deny-guards AND the write-authority / external-write-fence
dimension row -- is `tested:<path>` (no `GAP`, no `pending:`). The write-fence
row counts toward `tested`-green because write-authority is the load-bearing
parity dimension: a lane is fully guard-tested only once its write-fence is
also tested. All six deny-guards plus the write-fence are PRESENT under
hermes, so the hermes-main column is `tested`-green.

<!-- BEGIN guard-lane-conformance -->

| deny-guard | codex-direct | antigravity-t3 | hermes-main (gpt-6.1-sol) |
|---|---|---|---|
| block-edit-on-main | `tested:scripts/hooks/test-codex-run-hook.sh` `tested:scripts/hooks/test-block-edit-on-main.sh` | `tested:scripts/hooks/test-antigravity-adapter-e2e.sh` `tested:scripts/hooks/test-block-edit-on-main.sh` | `tested:scripts/hermes/test-parity-guard.sh` |
| block-read-secrets | `tested:scripts/hooks/test-codex-run-hook.sh` `tested:scripts/hooks/test-block-read-secrets.sh` `tested:scripts/hooks/test-codex-adapter-e2e.sh` | `tested:scripts/hooks/test-antigravity-adapter-e2e.sh` `tested:scripts/hooks/test-block-read-secrets.sh` | `tested:scripts/hermes/test-parity-guard.sh` |
| block-backend-tier | `tested:scripts/hooks/test-codex-run-hook.sh` `tested:scripts/hooks/test-block-backend-tier.sh` | `tested:scripts/hooks/test-antigravity-adapter-e2e.sh` `tested:scripts/hooks/test-block-backend-tier.sh` | `tested:scripts/hermes/test-parity-guard.sh` |
| block-docker-privesc | `tested:scripts/hooks/test-codex-run-hook.sh` `tested:scripts/hooks/test-block-docker-privesc.sh` | `tested:scripts/hooks/test-antigravity-adapter-e2e.sh` `tested:scripts/hooks/test-block-docker-privesc.sh` | `tested:scripts/hermes/test-parity-guard.sh` |
| block-rogue-claude-schedule | `tested:scripts/hooks/test-codex-run-hook.sh` `tested:scripts/hooks/test-block-rogue-claude-schedule.sh` | `tested:scripts/hooks/test-antigravity-adapter-e2e.sh` `tested:scripts/hooks/test-block-rogue-claude-schedule.sh` | `tested:scripts/hermes/test-parity-guard.sh` |
| block-merged-pr-commit | `tested:scripts/hooks/test-codex-run-hook.sh` `tested:scripts/hooks/test-block-merged-pr-commit.sh` | `tested:scripts/hooks/test-antigravity-adapter-e2e.sh` `tested:scripts/hooks/test-block-merged-pr-commit.sh` | `tested:scripts/hermes/test-parity-guard.sh` |
| write-authority / external-write-fence (cross-lane dimension, NOT a CC PreToolUse hook) | `tested:scripts/hooks/test-block-terminal-write-fence.sh` `tested:scripts/hooks/test-codex-adapter-e2e.sh` | `tested:scripts/hooks/test-block-terminal-write-fence.sh` `tested:scripts/hooks/test-antigravity-adapter-e2e.sh` | `tested:scripts/hermes/test-parity-guard.sh` |

<!-- END guard-lane-conformance -->

Notes on the cells:

- **codex-direct.** Each deny-guard is proved by the codex proving PAIR --
  `tested:scripts/hooks/test-codex-run-hook.sh` (the `.codex/hooks.json`
  adapter's exit-2 to `deny` translation) PLUS the NATIVE
  `tested:scripts/hooks/test-block-<guard>.sh` the adapter reaches (all six
  native fixtures exist). `scripts/hooks/test-codex-adapter-e2e.sh` is the
  through-adapter END-TO-END fixture: it drives
  `.codex/codex-hook-adapter.sh` against the REAL guardrails
  (`CLAUDE_PROJECT_DIR` = the checkout) and asserts the JSON `deny` lands for a
  secret-read (through `block-read-secrets.sh`) AND an external-write (through
  `block-terminal-write-fence.sh`). `.codex/hooks.json` wires
  `block-edit-on-main.sh` on the Edit|Write matcher, which covers the PATCH
  path; the TERMINAL path (a shell command that writes a file, pushes, or hits
  the network) is covered by `block-terminal-write-fence.sh`, because codex has
  NO auto-mode classifier (deterministic-guards-only). That hook is the
  codex-lane classifier substitute (external-write class fail-closed behind
  `CODEX_EXTERNAL_WRITES_OK`; a write-on-main class honouring
  `.single-writer`), unit-tested by
  `scripts/hooks/test-block-terminal-write-fence.sh` and e2e-proved through the
  adapter. The codex-direct column is `tested`-green.
- **hermes-main (DEFAULT; engine gpt-6.1-sol; GLM removed).** himmel's CC
  PreToolUse hooks do NOT load under hermes, so `parity_guard.py` is the sole
  fence; both engines are exercised by
  `tested:scripts/hermes/test-parity-guard.sh`. The write-fence in
  `parity_guard.py` refuses plain push / remote-URL rewrite / gh PR-mutation /
  network CLIs, fail-closed on an untrusted or unknown engine. The other
  deny-guards (edit-on-main, docker-privesc, merged-PR-commit, MCP-fence) are
  enforced there too, so the hermes-main column is `tested`-green.
- Any deny-guard with no lane proving test is `GAP` by construction.

## Web read per lane

Whether a lane can read a live page, and the fence on it. The walled-host
redirect stays in force wherever a himmel hook runs; the peer-taint gate does too,
for the sessions its `peer_taint_scope` binds (docs/configuration.md).

| Lane | Web read today | Note |
|---|---|---|
| main-claude (workers, chiefs, repo agents) | WebFetch and WebSearch; every repo agent file names both on its `tools:` line | `.claude/settings.json` allows `WebFetch` for one domain (`code.claude.com`), has no `WebSearch` allow rule and no `Agent(web-fetch)` deny |
| codex-direct | hosted `web_search`, cached, on by default | himmel sets nothing; live mode is the operator's `~/.codex/config.toml` choice |
| antigravity-t3 | `search_web` only; none in a salus vault | the adapter has no `read_url_content` arm yet (its URL argument key is unread without a live thread), so it denies that tool as unrecognized. In a salus vault `block-agy-salus-egress.sh` refuses `search_web` |
| hermes-main | `web_search` and `web_extract`, both known tools in `parity_guard.py` | their non-prose args get the secret / PHI-path scan |
| copilot / cursor | `deferred`: none by design (`--deny-url "*"`) | a guarded bulk lane |

## T3 preview browser: the `previewBrowser` profile option

A session can drive T3's preview browser to check its own change when its
profile turns the option on. **Default: off** -- no shipped profile sets it.

- **No lane guard denies a preview tool.** The Claude, Codex and Antigravity
  guard chains (`guard-t3-thread-tools.sh`, `mcp-policy.sh`, the Antigravity
  adapter) all allow the `mcp__t3-code__preview_*` tools. All 14 are proved
  allowed on all three lanes by
  `tested:scripts/t3/test-t3-guard-conformance.sh` (the list is read from the
  registry, so a tool added there is checked on every lane) and the adapter
  path by `tested:scripts/hooks/test-antigravity-adapter-e2e.sh`. The option
  therefore tightens or relaxes nothing in a guard.
- **What the option does.** In `scripts/lanes/plugin-profiles.json`, a
  worker-shaped profile with `"previewBrowser": true` resolves with an
  `mcp__t3-code__<tool>` allow rule for each name in the registry's
  `previewBrowserTools`, so Claude does not prompt for them. A profile without
  it (every profile today) gets no such rule. `bare`, `readiness` and the
  chief and console profiles refuse it; the registry lint fails a non-boolean
  value, a profile that is not worker-shaped, or a registry with no tool list.
  Proved by `tested:scripts/lanes/tests/plugin-profiles.test.mjs`.
- **Tool list.** The 14 names are `previewBrowserTools` in the registry. They
  were read from the T3 server's own tool listing in its provider event log,
  not from a registration file, so a T3 release that adds or renames a preview
  tool needs that list updated.
- **Example: an e2e check through the preview.** Set `"previewBrowser": true`
  on the worker profile the e2e session launches under (for example
  `worker-e2e`), start it from a T3 thread, and have it call `preview_open`
  on the dev server URL, `preview_wait_for` the page, then `preview_snapshot`
  and quote the page read in its result.

## What `parity_guard.py` enforces under hermes (both engines)

The contract side of the index: for each invariant DENY-guard (the six
PreToolUse deny-hooks PLUS the cross-lane write-authority dimension), what
`scripts/hermes/assets/parity_guard.py` -- the SOLE fence under hermes, since
himmel's Claude Code PreToolUse hooks do NOT load there -- enforces, for BOTH
engines (gpt-6.1-sol + GLM, removed as a lane but still fenced) the `himmel_agent` profile is pointed
at. Tags: `present` (parity_guard enforces it), `n/a-for-runtime`
(Claude-Code-specific mechanics with no hermes analog), `GAP` (not enforced).

| Invariant deny-guard | parity_guard.py status (both engines) | Verdict |
|---|---|---|
| `block-read-secrets` | `SECRET_READ` regex on `read_file` / `search_files` (any arg key): `.env` / `.envrc` / `.ssh` / `id_rsa` / `.pem` / `.key` / `secrets.yaml` / channel tokens / `.git-credentials` / `hosts.yml` / `credentials.json`. PHI egress fence refuses reads under a `.salus` / `phi-roots` / `egress-denylist` root. | `present` |
| `block-rogue-claude-schedule` | `TERMINAL_DESTRUCTIVE` blocks `schtasks` (and `taskkill`/`shutdown`/`reg`/`shutdown`), the scheduler-mutation class that arms a rogue `claude` schedule. The claude-CLI-specific System32-cwd anti-trap is a launch-path check with no hermes analog -- hermes does not arm the `claude` CLI. | `present` (scheduler vector fenced; the System32-cwd trap is `n/a-for-runtime`) |
| write-authority / external-write-fence (cross-lane dimension) | The engine-gated write-fence landed: `terminal_external_write_reason` refuses `git push` (plain, not just `--force`), git remote-URL / `config ...url` rewrite, `gh` PR-mutations (carve-out: `gh issue *` + `gh pr view/diff/checks/status/list` + `gh run view/list/watch`), and network CLIs (`curl`/`wget`/`iwr`/`irm`). `_external_writes_allowed()` is fail-closed: refused unless `HERMES_EXTERNAL_WRITES_OK=1` AND no `api.z.ai` / `HERMES_ENGINE=glm*` untrusted signal. Proved by `test-parity-guard.sh` (push / remote-url / `gh pr create` / `curl` refused; carve-outs + trust opt-in allowed; z.ai + `HERMES_ENGINE=glm` override the opt-in). | `present` |
| `block-edit-on-main` | `_edit_on_main_reason` refuses a `write_file` / `patch` / `delete_file` into a repo whose checked-out branch is the default branch (main/master), and a terminal `git commit` there. Branch read cheaply from `.git/HEAD` (worktree/submodule `gitdir:` indirection). Honors the `.single-writer` opt-out; a worker's own `type/slug` branch commits freely (carve-out). `check_write_path` still blocks the guard / profile `config.yaml` / `SOUL.md` / Claude's home. | `present` (main-branch edit/commit lock ported) |
| `block-merged-pr-commit` | `_merged_pr_reason` queries the branch's merged-PR count via `gh` (GH_CMD-overridable) before a terminal `git commit` and refuses on >0. HYGIENE guard: fail-open on gh absent/errored/non-numeric; a fresh no-PR branch is allowed. | `present` (merged-PR-branch detection ported) |
| `block-docker-privesc` | `TERMINAL_DESTRUCTIVE` covers recursive delete / disk / scheduler / process / registry / force-push / `curl\|sh`; the `DOCKER_PRIVESC` regex adds `docker`/`podman` privesc shapes -- `--privileged`, `--pid host`, `--volumes-from`, root-equivalent `--cap-add`, the docker socket, root `--user`, and secret-bearing host-root bind mounts (`/` `/etc` `/root`). | `present` (container privesc block ported; ro/rw + system-dir nuance not modelled -- over-block is fail-safe) |
| `block-backend-tier` | `parity_guard`'s hook matcher (`wire_parity_guard.py MATCHER`, `.*`) delivers every tool to the guard, and `main()` blanket-denies every `mcp__*` tool EXCEPT the read-only `qmd` KB carve-out (`mcp__plugin_qmd_qmd__*`) -- mirroring the deleted write-fence classifier tail of `block-worker-write-fence.sh`. MCP tool calls invoke the guard and are fenced. | `present` (MCP fenced, qmd carve-out) |
| dispatch coverage (matcher) | hermes `fullmatch`es the `pre_tool_call` matcher against the tool name and that is its ONLY blocking event, so a tool the pattern misses is never judged. The matcher is `.*`, and `parity_guard.classify_tool` gives every registry tool a class -- `code` tools (`execute_code`, `browser_exec`, `browser_cdp`, `cronjob_manage`, `process_manage`) get the terminal deny-guards run over their command text (literal-text scan; obfuscation is not caught), `skill_manage` an action allow-list plus the write-fence on its (batch) paths, `text_to_speech`/`desktop_project` the write-fence on their path arg, and every other known tool a secret/PHI-path scan of its non-prose args. An unclassified tool is refused fail-closed. No registry tool is blanket-denied; the `mcp__*` tools are, apart from the qmd carve-out (the `block-backend-tier` row above). The outbound tools (`send_message`, `ha_call_service`, ...) are NOT engine-fenced (operator decision). `test-hook-inventory.sh` statically scans the installed hermes registry and fails when a tool is undelivered or unclassified. | `present` (dispatch coverage proved against the installed registry) |

**GLM-engine write-fence vs the retired GLM tail of `scripts/hooks/block-worker-write-fence.sh`.**
The hermes runtime does not load that CC hook, so `parity_guard` is the sole
external-write fence for every engine on the `himmel_agent` profile. The
write-authority and `block-edit-on-main` rows above cover the terminal and file
shapes the deleted hook tail fenced, and the MCP surface is fenced the same way as the
`block-backend-tier` row above: a blanket `mcp__*` deny except the read-only
`qmd` KB carve-out, mirroring
the retired GLM tail of `block-worker-write-fence.sh`. So an MCP tool call invokes the guard and is
fenced on the default lane -- `block-backend-tier` is `present` above.

**Beyond the deny-guard set:** the unconditional PHI / data-egress fence fires
on EVERY engine on this cloud profile -- a `.salus`-marked path or a
configured `phi-roots` / `egress-denylist` root is refused for read / search /
write / delete (symlink-safe via `realpath`, fail-closed on an
unreadable list). It is `present` and proved by `test-parity-guard.sh`; it is
not one of the six deny-guards, so it is not a parity GAP, just an additional
fence hermes carries.

## CLI lane parity: Claude Code, Codex CLI and Antigravity

The three command-line lanes share one trust model (decision 1306): a session on
any of them should allow or refuse the same call. That is a guard-parity goal,
not a support tier. The [README support matrix](../../README.md#support-matrix)
names Claude Code as the built-for agent and Codex CLI as guarded through hooks
and `AGENTS.md`; it does not list Antigravity. This table lists every capability
once, with one cell per lane, so a difference is a row that says why. `scripts/lanes/lane-parity-check.sh` reads it and fails when a
lane lacks a guard another lane has and the table records no reason. CI runs it on the real tree through its suite,
`scripts/lanes/test-lane-parity-check.sh`, on any pull request that changes a lane's hook wiring or this table: the
suite names each of those files, so `scripts/cr/impacted-suites.sh` selects it.

Each lane cell is one of:

- `has` (a note may follow): the lane carries the capability.
- `structural: <reason>`: the lane cannot have it, because the CLI has no such tool
  or the session role never runs there.
- `gap-ticketed: <reason>`: the lane should have it, and the fix is a launcher, hook
  or adapter edit that rides its own ticket. The reason names the file and the
  change.

A `guard:<hook>.sh` row is also checked against the real wiring: the PreToolUse
entries of `.claude/settings.json` and the himmel-ops plugin `hooks.json` (Claude),
`.codex/hooks.json` (Codex), and the tool arms of
`scripts/hooks/antigravity-hook-adapter.sh` (Antigravity). `has` must be wired; a
recorded reason must not be wired; a hook wired on any lane must have a row. A
guard counts as wired on a lane when any hook entry or tool arm of that lane names
it in code (a comment does not count). A short list of required
`(lane, event, tool, guard)` combinations is also checked: the merge guards
(`guard-merge-compound.sh`, `block-unresolved-cr-merge.sh`) on Bash, `check-write-hold.sh`
on Edit and Write, and `block-worker-write-fence.sh` on Bash, each on the Claude lane
and, for the merge guards, the Antigravity lane (its `run_command` arm). A guard moved
to another tool fails by naming the missing combination. Other guards are checked by
name only. The other rows are read by people.

The check also asserts the marker side of the peer-taint gate as a pair per lane:
a lane that wires `peer-taint-gate.sh` must run `peer-taint-mark.sh`,
`phi-read-mark.sh` and `detect-token-in-output.sh` in its PostToolUse wiring, or
the gate can never trip (the check does not compare matchers on Claude or Codex).
On Antigravity the PostToolUse entries of `.agents/hooks.json` must match every
tool (`*`) and run the adapter, and the adapter's `run_post_markers` must name the
three. The payload carries no output, so the adapter reads the result from the
finished (DONE or ERROR) transcript record of that step, bounded to the last
512 KiB. Antigravity can write that record after the hook runs, so a missing
record writes the provisional mark `taint/<sid>.pending.agy-<step>`, which the gate
restricts on. The session's next hook call reads the step again: once the record is
there, `peer-taint-mark.sh` decides it and the provisional mark goes; while it is
missing the session stays restricted. `edit_file` and `write_file`
return no output: only the patient-data marker runs for them, and a missing
record never taints them.

<!-- BEGIN cli-lane-parity -->

| capability | claude | codex | antigravity |
|---|---|---|---|
| launcher | has: scripts/lanes/worker-claude-launcher.sh under headed-arm | has: the codex CLI with the himmel plugin set from scripts/codex/install-himmel-codex.sh; headless through scripts/codex/dispatch-codex-exec.sh | has: agy in a guarded T3 thread (lane antigravity-t3 in scripts/lanes/lanes.json); a headless agy call needs a headless-gemini-ok reason |
| role profile | has: scripts/lanes/plugin-profiles.json resolved to --settings and an MCP allowlist | gap-ticketed: no Codex consumer reads scripts/lanes/plugin-profiles.json: a launcher edit under scripts/codex/ owes a role profile; the design and creative T3 profiles are the codex-t3-design and codex-t3-creative rows (instances codex_design, codex_creative) in scripts/lanes/lanes.json | has: generated from scripts/lanes/profile-matrix.json into T3 instances, see docs/profiles-matrix.md; live proof view: node scripts/lanes/profile-matrix.mjs --status |
| instruction projection | has: CLAUDE.md read natively | has: authored AGENTS.md | has: AGENTS.md plus GEMINI.md |
| hook wiring | has: .claude/settings.json and the himmel-ops plugin hooks.json | has: .codex/hooks.json through .codex/run-hook.sh | has: .agents/hooks.json through scripts/hooks/antigravity-hook-adapter.sh |
| deny bridge | has: a guard exits 2 to block | has: codex-hook-adapter.sh turns exit 2 into a JSON deny | has: the adapter emits a JSON deny and fails closed on error, timeout or a missing tool name |
| tool: shell | has: Bash | has: Bash matcher | has: run_command, with a self-protect check over .agents, the gemini config and the T3 provider home |
| tool: file read | has: Read and Grep | has: Read and Grep matcher | has: read_file |
| tool: file write | has: Edit, Write, MultiEdit, NotebookEdit | has: Edit, Write, MultiEdit, NotebookEdit, apply_patch | has: edit_file and write_file, with a self-protect check on the path |
| tool: subagent | has: the Agent tool behind the dispatch guards (haiku-worker disallows Agent and the three T3 launch tools; edit-runner, ticket-auditor and comment-review omit both in their tools allowlists; worker-claude-launcher.sh withdraws Agent via subagent-caps.sh) | has: an Agent and spawn_agent PreToolUse hook (guard-t3-route.sh leaf block) and an Agent PostToolUse hook (auto-arm-on-subagent-cap) | has: invoke_subagent behind guard-t3-route.sh and peer-taint-gate, with Workspace share, branch or inherit (absent, null or empty reads as the parent's folder; any other value is refused), TypeName research or image-generator in any Workspace, any other TypeName only with Workspace branch, and Workspace branch of any TypeName only when the session folder is a git checkout holding every workspace path, and the target Model not inspected; manage_task behind peer-taint-gate for Action list, status and kill only (any other Action is refused); swarm, run_workflow, define_subagent and manage_subagents are denied |
| mcp: allowlist | has: a per-profile mcpAllow, strict MCP config | has: servers in the user config behind the mcp__.* guard chain | has: the adapter admits the laneMcpServers of scripts/t3/antigravity-profiles.json on every thread, and a profile's declared servers on that profile's threads, a declared server's tool only when mcp-policy.json classes it read or write, by mcp_* name or call_mcp_tool; every other server is denied |
| mcp: qmd | has: the qmd MCP server | has: the shared qmd daemon, added by the codex installer | gap-ticketed: scripts/hooks/antigravity-hook-adapter.sh: the MCP allowlist refuses qmd (it would be admitted through laneMcpServers in scripts/t3/antigravity-profiles.json); the run_command route scripts/lib/qmd-bounded.sh still works |
| web: search | has: WebSearch | has: hosted web_search, cached by default | has: search_web |
| web: fetch a URL | has: WebFetch | structural: the Codex CLI reads the web through hosted web_search only | gap-ticketed: scripts/hooks/antigravity-hook-adapter.sh: there is no read_url_content arm yet, its URL argument key is unread without a live thread |
| skills | has: .claude/skills and the himmel-ops plugin skills | has: the himmel-ops plugin skills and the .agents/skills stubs the agents-skills table in `docs/internals/harness-compat.md` lists | has: the .agents/skills subset the agents-skills table in `docs/internals/harness-compat.md` lists |
| minerva (spec/plan + critic loop) | has: marketplace/plugins/himmel-ops/skills/minerva with inject-minerva-critic.sh, minerva-spec-gate.sh and minerva-trace-lint.sh | gap-ticketed: marketplace/plugins/himmel-ops/skills/minerva and scripts/codex/: activate Minerva multi-lane spec/plan/critic workflow and closure helpers on Codex | gap-ticketed: scripts/agents-md/ and .agents/skills/: mirror the minerva skill and activate native spec-gate, trace-lint and cross-family critic returns on Antigravity and registered T3 lanes |
| `guard:allow-thread-resolve.sh` | has | structural: allow-only helper for Claude's permission prompt, it denies nothing | structural: allow-only helper for Claude's permission prompt, it denies nothing |
| `guard:approval-grant-check.sh` | has | structural: allow-only helper for Claude's permission prompt, it denies nothing | structural: allow-only helper for Claude's permission prompt, it denies nothing |
| `guard:auto-approve-safe-bash.sh` | has | has | structural: fail-open approver, not a deny-guard; the adapter allows a clean pass by default |
| `guard:auto-arm-on-cap.sh` | has | has | structural: watchdog on the Claude subscription cap, fail-open by design, no Antigravity analog |
| `guard:block-agent-native-egress.sh` | has | gap-ticketed: .codex/hooks.json: add block-agent-native-egress.sh to the mcp__.* chain | structural: MCP server agent-native is not on the adapter allowlist |
| `guard:block-agy-salus-egress.sh` | structural: a salus vault's own .claude/hooks/block-cloud-egress.sh is the Claude session's egress floor | gap-ticketed: a Codex session in a salus vault has no egress floor yet; the Codex lane's salus work owns it | has |
| `guard:block-antigravity-read-fence.sh` | structural: fences the Antigravity home and oauth token, a path Claude Code does not have | structural: fences the Antigravity home and oauth token, a path Codex does not have | has |
| `guard:block-backend-tier.sh` | has | has | has |
| `guard:block-bank-lift-writes.sh` | has | has | has |
| `guard:block-bare-qmd-query.sh` | has | has | has |
| `guard:block-busy-loop.sh` | has | gap-ticketed: .codex/hooks.json: add block-busy-loop.sh to the Bash chain | gap-ticketed: scripts/hooks/antigravity-hook-adapter.sh: add block-busy-loop.sh to the run_command chain |
| `guard:block-chokepoint-env-prefix.sh` | has | gap-ticketed: .codex/hooks.json: add block-chokepoint-env-prefix.sh to the Bash chain | has |
| `guard:block-destructive-commands.sh` | has | has | has |
| `guard:block-docker-privesc.sh` | has | has | has |
| `guard:block-edit-live-settings.sh` | has | has | has |
| `guard:block-edit-on-main.sh` | has | has | has |
| `guard:block-fork-sync-pr.sh` | has | has | has |
| `guard:block-git-stash.sh` | has | has | has |
| `guard:block-graphify-egress.sh` | has | gap-ticketed: .codex/hooks.json: add block-graphify-egress.sh to the Bash chain | has |
| `guard:block-himmel-config-writes.sh` | has | has | has |
| `guard:block-infra-destroy.sh` | has | has | has |
| `guard:block-jira-compound-write.sh` | has | gap-ticketed: .codex/hooks.json: add block-jira-compound-write.sh to the Bash chain | has |
| `guard:block-lesson-enforcement-writes.sh` | has | has | has |
| `guard:block-merged-pr-commit.sh` | has | has | has |
| `guard:block-new-comment-edit.sh` | has | gap-ticketed: .codex/hooks.json: add block-new-comment-edit.sh to the Edit, Write and MultiEdit chain | gap-ticketed: scripts/hooks/antigravity-hook-adapter.sh: add block-new-comment-edit.sh to the edit_file and write_file arms |
| `guard:block-read-secrets.sh` | has | has | has |
| `guard:block-rogue-claude-schedule.sh` | has | has | has |
| `guard:block-rogue-codex-exec.sh` | has | gap-ticketed: .codex/hooks.json: add block-rogue-codex-exec.sh to the Bash chain | has |
| `guard:block-station-load-test.sh` | has | gap-ticketed: .codex/hooks.json: add block-station-load-test.sh to the Bash chain | gap-ticketed: scripts/hooks/antigravity-hook-adapter.sh: add block-station-load-test.sh to the run_command chain |
| `guard:block-subagent-park.sh` | has | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs |
| `guard:block-subagent-release-operator.sh` | has | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs |
| `guard:block-t3code-unwatch-open-pr.sh` | has | has | has |
| `guard:block-tail-pipe-on-gates.sh` | has | gap-ticketed: .codex/hooks.json: add block-tail-pipe-on-gates.sh to the Bash chain | has |
| `guard:block-terminal-write-fence.sh` | structural: the auto-mode classifier fences external writes on the Claude lane | has | has |
| `guard:block-token-shaped-web-query.sh` | has | structural: no WebSearch or WebFetch tool call to match: Codex reads the web through hosted web_search only | gap-ticketed: scripts/hooks/antigravity-hook-adapter.sh: add block-token-shaped-web-query.sh to the search_web chain, which today runs only peer-taint-gate.sh, and to the read_url_content arm once it lands |
| `guard:block-unbounded-tmp-walk.sh` | has | gap-ticketed: .codex/hooks.json: add block-unbounded-tmp-walk.sh to the Bash chain | gap-ticketed: scripts/hooks/antigravity-hook-adapter.sh: add block-unbounded-tmp-walk.sh to the run_command chain |
| `guard:block-unexpanded-file-path.sh` | has | structural: Codex sends no file_path, its edits are apply_patch only | has |
| `guard:block-unresolved-cr-merge.sh` | has | gap-ticketed: .codex/hooks.json: add block-unresolved-cr-merge.sh to the Bash chain | has |
| `guard:block-vault-sweep.sh` | has | structural: POC, off by default, measured on the Claude lane before another lane gets it | structural: POC, off by default, measured on the Claude lane before another lane gets it |
| `guard:block-worker-askuserquestion.sh` | has | structural: AskUserQuestion is a Claude tool the other lanes do not have | structural: AskUserQuestion is a Claude tool; the adapter denies an unlisted tool |
| `guard:block-worker-write-fence.sh` | has | gap-ticketed: .codex/hooks.json: add block-worker-write-fence.sh to the Bash chain | gap-ticketed: scripts/hooks/antigravity-hook-adapter.sh: add block-worker-write-fence.sh to the run_command chain |
| `guard:block-write-into-main-checkout.sh` | has | gap-ticketed: .codex/hooks.json: add block-write-into-main-checkout.sh to the Bash chain | has |
| `guard:check-cr-marker-on-pr-create.sh` | has | has | has |
| `guard:check-write-hold.sh` | has | gap-ticketed: .codex/hooks.json: add check-write-hold.sh to the Bash chain | gap-ticketed: scripts/hooks/antigravity-hook-adapter.sh: add check-write-hold.sh to the run_command chain |
| `guard:guard-agent-model.sh` | has | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs | gap-ticketed: scripts/hooks/antigravity-hook-adapter.sh: the invoke_subagent arm does not refuse a blocked model or a tier override: add that check once every Antigravity model has a tier (the open Antigravity model-tier ticket) |
| `guard:guard-bus-store.sh` | has | gap-ticketed: .codex/hooks.json: add guard-bus-store.sh to the Bash chain | has |
| `guard:guard-chief-ctl-role.sh` | has | gap-ticketed: .codex/hooks.json: add guard-chief-ctl-role.sh to the Bash chain | gap-ticketed: scripts/hooks/antigravity-hook-adapter.sh: add guard-chief-ctl-role.sh to the run_command chain |
| `guard:guard-chief-dispatch.sh` | has | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs |
| `guard:guard-chief-foreground.sh` | has | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs |
| `guard:guard-chief-kill.sh` | has | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs |
| `guard:guard-decision-number.sh` | has | structural: Codex sends no file_path, its edits are apply_patch only, so this file_path guard has nothing to read there | gap-ticketed: scripts/hooks/antigravity-hook-adapter.sh: add guard-decision-number.sh to the edit_file and write_file chains |
| `guard:guard-identical-denied-retry.sh` | has | has | has |
| `guard:guard-implementor-dispatch.sh` | has | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs |
| `guard:guard-judge-write-scope.sh` | has | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs |
| `guard:guard-judge-writes.sh` | has | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs |
| `guard:guard-memory-capture.sh` | has | structural: guards the Claude auto-memory store, which the other lanes do not have | structural: guards the Claude auto-memory store, which the other lanes do not have |
| `guard:guard-merge-compound.sh` | has | gap-ticketed: .codex/hooks.json: add guard-merge-compound.sh to the Bash chain | has |
| `guard:guard-outside-issue-create.sh` | has | has | gap-ticketed: scripts/hooks/antigravity-hook-adapter.sh: add guard-outside-issue-create.sh to the run_command chain |
| `guard:guard-pr-check-literal.sh` | has | has | has |
| `guard:guard-readiness-tools.sh` | has | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs |
| `guard:guard-relay-writes.sh` | has | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs |
| `guard:guard-retask-channel.sh` | has | gap-ticketed: .codex/hooks.json: add guard-retask-channel.sh to the T3 delegate chains (the follow-up ticket for the other dispatch paths) | gap-ticketed: scripts/hooks/antigravity-hook-adapter.sh: add guard-retask-channel.sh to the T3 delegate chains (the follow-up ticket for the other dispatch paths) |
| `guard:guard-rm-writes.sh` | has | gap-ticketed: .codex/hooks.json: add guard-rm-writes.sh to the Bash chain | gap-ticketed: scripts/hooks/antigravity-hook-adapter.sh: add guard-rm-writes.sh to the run_command chain |
| `guard:guard-subagent-model.sh` | has | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs | gap-ticketed: scripts/hooks/antigravity-hook-adapter.sh: the invoke_subagent arm blocks leaf-session callers (Hydrogen low, Hydrogen medium on an unstepped leaf ROUTE in transcriptPath, Haiku, Luna, or HIMMEL_SESSION_CLASS=leaf) and enforces a one-writer rule in its own code (a TypeName other than research or image-generator needs Workspace branch), while not inspecting the target Model (the open Antigravity subagent-target ticket) |
| `guard:guard-t3-route.sh` | has: enforces T3 launch routes and leaf non-delegation across Agent and T3 launch tools when caller identity is present | has: enforces T3 launch routes and leaf non-delegation on mcp__.* and Agent or spawn_agent from Codex pre-tool-use.command.input.model and turn_context | has: enforces T3 launch routes and leaf non-delegation from modelName and opening transcriptPath ROUTE |
| `guard:guard-t3-thread-tools.sh` | has | has | has |
| `guard:guard-worker-context-handoff.sh` | has | has | structural: keys on the headed-arm --autocompact ceiling, which an Antigravity T3 thread does not carry |
| `guard:guard-worker-wakeup.sh` | has | structural: ScheduleWakeup is a Claude tool the other lanes do not have | structural: ScheduleWakeup is a Claude tool; the adapter denies an unlisted tool |
| `guard:guard-worker-milestone-message.sh` | has | structural: SendMessage and the himmel-bus MCP tool are Claude-session tools the other lanes do not have; a bus send there meets bin/bus's own refusal | structural: SendMessage and the himmel-bus MCP tool are Claude-session tools; the adapter denies an unlisted tool |
| `guard:inject-minerva-critic.sh` | has | structural: fires on the Claude Skill tool, which the other lanes do not have | structural: fires on the Claude Skill tool, which the other lanes do not have |
| `guard:mcp-policy.sh` | has | has | has |
| `guard:orchestrator-inline-guard.sh` | has | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs | structural: a Claude-session role (chief, judge, readiness, orchestrator or in-process subagent) that no CLI lane other than Claude Code runs |
| `guard:peer-taint-gate.sh` | has | has | has |
| `guard:read-clamp.sh` | has | has | has |
| `guard:record-subagent-state.sh` | has | structural: a recorder, not a deny-guard; it records Claude Code subagents for the chief wrap check, which reads only Claude sessions | structural: a recorder, not a deny-guard; it records Claude Code subagents for the chief wrap check, which reads only Claude sessions |
| `guard:redirect-webfetch-walled-hosts.sh` | has | structural: no URL-fetch tool: Codex reads the web through hosted web_search only | gap-ticketed: scripts/hooks/antigravity-hook-adapter.sh: there is no read_url_content arm yet, add the walled-host redirect when it lands |
| `guard:require-quiet-run.sh` | has | has | has |
| `guard:steer-t3-tool-calls.sh` | has | gap-ticketed: .codex/hooks.json: add steer-t3-tool-calls.sh to the t3-code MCP chain for the thread-status steer check (the background-id check is Claude Code's own task ids and does not apply) | gap-ticketed: scripts/hooks/antigravity-hook-adapter.sh: add steer-t3-tool-calls.sh to the t3-code MCP chain for the thread-status steer check (the background-id check is Claude Code's own task ids and does not apply) |

<!-- END cli-lane-parity -->

Reading the gaps:

- **Codex.** Most `gap-ticketed` Codex cells name the chain in `.codex/hooks.json`
  to add the guard to; each is one edit. Of the 19 that do, 15 are Bash-chain
  guards; Claude Code carries all 19 and Antigravity nine (for example
  `guard-merge-compound` and `block-unresolved-cr-merge`). The exceptions are the salus egress floor, which
  the Codex lane's salus work owns, and the capability rows (role profile,
  Minerva), which need launcher or skill work rather than a hook edit.
- **Codex role profiles in T3.** The `codex_design` and `codex_creative` instances carry a design or
  creative skill set through a per-profile `homePath` (`docs/internals/codex-profiles.md`). They do not
  read `scripts/lanes/plugin-profiles.json`, so the "role profile" cell above stays `gap-ticketed`; the
  cell changes with the next edit of `scripts/lanes/lanes.json`, which another change owns. The profile home has no hooks
  of its own: the project `.codex/hooks.json` guards and the shared hook trust apply to a profile thread, and the
  shadow `auth.json` stays denied to reads by `block-read-secrets.sh`.
- **Antigravity** wires `guard-t3-route.sh` on T3 launch tools and `invoke_subagent`. It blocks `gemini-helium-low` / `-tiered-low` callers unconditionally and `gemini-helium` at `medium` only when `HIMMEL_SESSION_CLASS=leaf` or the session's opening `USER_INPUT` in `transcriptPath` carries an unstepped leaf `ROUTE:` (the `leaf` rows of `scripts/lanes/routing-table.json`). Without `HIMMEL_SESSION_CLASS=leaf`, a `standard` route (for example `research` or `browser-check`) and an unrouted interactive chat stay open at Helium `medium`, and the adapter does not inspect the target `Model` of `invoke_subagent`.
- **Leaf non-delegation and provider boundaries across Claude, Codex and Grok.** On Codex, `guard-t3-route.sh` reads the caller model from the hook payload or the `turn_context` rows of the transcript, so `mcp__.*` T3 launches from `gpt-6-luna` are blocked; `.codex/hooks.json` also wires `Agent|spawn_agent`, and `test-codex-adapter-e2e.sh` (R9) proves that chain denies a `gpt-6-luna` `spawn_agent` from a synthetic payload; no suite shows a live Codex run delivering `PreToolUse` for native `spawn_agent`. On Claude Code, leaf agent definitions (`haiku-worker`, `edit-runner`, `ticket-auditor`, `comment-review`) exclude `Agent` and the three T3 launch tools, `worker-claude-launcher.sh` withdraws `Agent` via `subagent-caps.sh`, and `.claude/settings.json` runs `guard-t3-route.sh` over `Agent` and T3 launch tools, reading the assistant `.message.model` from `transcript_path` and falling back to `HIMMEL_SESSION_MODEL` (then `CLAUDE_MODEL`). No launcher in this repo sets `HIMMEL_SESSION_MODEL` now, and a direct `claudeAgent` Haiku T3 thread is not covered by the launcher's `subagent_caps_haiku_args`, so before its first assistant row reaches `transcript_path`, unless `CLAUDE_MODEL` happens to be set, the guard has no caller model and fails open. Grok (`scripts/harnesses/grok.json`, `complete: false`) has no repo-wired hook loop; at the T3 launch boundary from guarded harnesses, `guard-t3-route.sh` restricts Grok launches to `grok-*` models only and restricts `gemini-*` (including `gemini-4-carbon`) to Antigravity (`agy` / `antigravity*`) only.
- The Claude-session role guards (chief, judge, readiness, orchestrator, in-process
  subagent) are `structural`: those roles do not run on the other lanes. A role
  that later runs on Codex or Antigravity turns its row into a `gap-ticketed` one.
