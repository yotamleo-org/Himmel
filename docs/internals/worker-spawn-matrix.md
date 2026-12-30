# Worker-spawn matrix: external lane workers

> Draft status: evidence-based snapshot from the repository. Treat any `UNVERIFIED` cell as a follow-up seed, not
> as a negative proof.

> **Status (2026-08-19):** the Codex worker spawn
> path below is impl-dormant by operator ruling — native
> Claude subagents are the ruled default, and an unqualified impl dispatch
> refuses toward that path rather than picking this lane. Its
> opt-in env and readiness gate are recorded in
> `scripts/lanes/lanes.json` (`codex-exec`); `/lanes` and [`lane-calibration.md`](lane-calibration.md) are
> the live source of truth. The contract detail in the matrix below (worktree
> isolation, guard coverage, artifact contracts) still applies to each lane
> when it is used.

## Evidence read

Repository files read for this draft:

- `scripts/telegram/run.ts`
- `scripts/telegram/phi-egress-guard.ts` (renamed from `glm-guard.ts`)
- `scripts/telegram/run-prompt.md`
- `scripts/codex/README.md`
- `scripts/codex/startup-health.sh`
- `scripts/codex/companion-liveness.sh`
- `scripts/codex/reap-mcp-fleet.sh`
- `docs/internals/harness-compat.md`
- `docs/internals/lane-parity.md`

Reading constraints for this draft:

- I did not read credential files, `.env`, OAuth stores, or API-key material.
- I did not execute any external lane worker; this is a document/source audit.
- I cite only paths actually read in this session.
- `GAP` means the repo evidence says a proof/control is missing or currently
  tracked as missing.
- `UNVERIFIED` means the inspected sources did not prove the cell either way.
- `Yes` / `No` / `Limited` cells name the source mechanism observed in the
  inspected files rather than assuming parity from another lane.

## Definition

An **external lane worker** is a separate harness process spawned through a repo
launcher: Claude Code or Codex/companion.
It has OS/process-level isolation, its own logs/transcripts/outbox, and often a
dedicated git worktree/branch. The parent/operator inspects artifacts and merges
or pushes later. Guard coverage is lane-specific: Claude hooks for Claude Code,
`scripts/lib/claude-lane.sh` (`claude_lane_egress`) checks `.salus`, `phi-roots` and `egress-denylist` before an openrouter-lane run,
and Codex hook adapters / health probes for Codex.

## Matrix

| Spawn path | Worktree isolation | Guard / hook coverage | Per-dispatch model selection | Session artifacts | Push / PR authority | Permission-prompt handling | Supervision / liveness signal |
|---|---|---|---|---|---|---|---|
| **External Claude Code worker (Telegram bounded run via `scripts/telegram/run.ts`)** | Runs in the provided `cwd` / `sessionCwd`; it does not itself create a worktree. Ticket/vault callers choose cwd. | Native Claude Code hooks for the spawned cwd. `run.ts` strips `TELEGRAM_OWN_POLLER`; vault sessions load vault-local hooks. | **Yes.** `run.ts` builds `claude --model <model>`; the default is the answer of `route.mjs` for kind `telegram-run`, override via `TELEGRAM_CLAUDE_MODEL`. | Bus files: inbox/outbox/context paths are embedded in the prompt. The prompt contract appends replies to outbox JSONL and progress to `context.md`. Claude transcripts are under `~/.claude/projects/<escaped-cwd>` by Claude Code convention, but this row's launcher does not print that path. | Prompt permits audited Jira ops but not self-polling. Push/PR authority depends on the brief; no generic push tripwire in `run.ts`. | Bounded run closes stdin, so it cannot answer permission prompts. `run.ts` documents that unapproved tools fall through to prompts and are denied/hang; vault sessions may pass `--permission-mode bypassPermissions` only because the vault hooks still enforce containment. See the permission-window parity GAP below. | `runSession` returns code, pid, capped/blocked/timedOut, and tail; kills process tree on timeout; detects usage caps and content-filter blocks. |
| **Codex worker / Codex lane surfaces** | Codex itself uses the caller workspace. Branch provenance convention is `codex/<slug>` per `docs/internals/harness-compat.md`; dedicated worktree creation is outside the codex supervision scripts read here. | Codex direct guard path is `.codex/hooks.json` -> `.codex/run-hook.sh` -> adapter -> native guard scripts per `harness-compat.md` / `lane-parity.md`. `scripts/codex/*` adds observability/supervision, not the primary guard fence. | **Yes** for `scripts/codex/dispatch-codex-exec.sh`: a caller-named `--model`/`-m` passes the lane allow-list (`codex-arg-filter.sh`); unnamed, the dispatch pins the model of the `codex` row in `scripts/cr/critics.json`. | Codex session rollouts live under `$CODEX_HOME/sessions/rollout-*.jsonl`; startup warnings in `$CODEX_HOME/logs_2.sqlite`. Codex companion job state lives under `$CLAUDE_PLUGIN_DATA/state/<slug>-<hash>/state.json` or fallbacks documented in `companion-liveness.sh`. | `lane-parity.md` records the `codex-direct` terminal write/push/network fence as tested, e2e-proved through the adapter (`scripts/hooks/test-block-terminal-write-fence.sh`, `scripts/hooks/test-codex-adapter-e2e.sh`). | `harness-compat.md` says Codex hooks block by stdout JSON `permissionDecision:"deny"`, not Claude exit 2; the adapter translates. `codex-arg-filter.sh` refuses the approval- and sandbox-bypass flags (`--dangerously-bypass-approvals-and-sandbox`, `--yolo`, `--sandbox danger-full-access`), so a dispatched codex run stays sandboxed. | `startup-health.sh` reports degraded startup signals: ignored hooks, skill/plugin prompt truncation, oversized `_where-are-we`. `companion-liveness.sh` flags queued/running jobs with no live runner. `reap-mcp-fleet.sh` reports or reaps stale Codex process descendants. |

## Cross-path notes

- External lane workers carry their own artifact contract. The parent should
  review session artifacts and branch state rather than trusting a final message.
- Codex supervision is mostly observability around an external harness: startup
  health, companion-job liveness, and MCP-fleet reaping.

## Gaps and follow-up proof needed

- `UNVERIFIED` - External Claude Code worker push/PR policy:
  `run.ts` has no push tripwire. Proof wanted: identify every
  caller that passes worktree/branch briefs into bounded Claude runs and whether
  those briefs prohibit push/PR.
- `GAP` - Permission-window parity: bounded Claude runs close
  stdin and cannot answer prompts; vault runs use `bypassPermissions`; Codex
  uses a different approval path. Need one matrix of which prompts
  can appear, which are auto-approved/denied, and which stall.
- `GAP` - Startup context parity: Codex has `startup-health.sh`; no other lane has a comparable
  startup-context degradation detector documented here.
- Codex direct guard proofs: `lane-parity.md` records the codex-direct terminal
  write/push/network fence as tested and e2e-proved through the adapter
  (`scripts/hooks/test-codex-adapter-e2e.sh`); the parity index records its scope.
- `UNVERIFIED` - Codex worktree isolation: the inspected files document branch
  provenance and supervision, not the dispatcher that creates or assigns Codex
  worktrees. Proof wanted from the fleet dispatcher or dynamic lane registry.
- `GAP` - Dynamic lane registry: this matrix is static. A living
  registry should name each lane, dispatcher command, model selector, guard proof,
  artifact root, and liveness probe so orchestrators do not route by stale prose.
- `UNVERIFIED` - `external Claude Code worker` row is represented here by the
  Telegram bounded-run launcher because that is the concrete external Claude
  worker path read for this task. If there is another non-Telegram Claude worker
  dispatcher, add it as a separate row with its own artifact and authority proof.

## Approval-window / permission contract (ratified 2026-07-07)

Operator-ratified decision: **no second auto-classifier.** Only Claude
Code carries a native semantic classifier; the fleet does not re-implement a
weaker copy. The lane contract is deterministic-guard + escalation + post-hoc
validation:

1. **Claude Code workers:** the worker inherits the CLAUDE-side decision stack
   (hooks + settings allow-list + classifier where the lane has one). Bounded
   workers run stdin-closed: an un-allowlisted prompt is a deterministic
   denial, noted in the worker's summary, never a stall.
2. **Post-hoc validation stays load-bearing:** the parent session reviews the
   branch diff + outbox/artifacts before any push/PR (single-writer ship flow).

Evidence note (codex-direct probe, 2026-07-07): the deterministic
hook path denied a patch-tool write on a main checkout, while a terminal-path
write (`pwsh Set-Content`) went through — the fix for such gaps is structural
(extend the hook matcher to the terminal tool), not a classifier copy, which
is exactly the posture this contract locks in.
