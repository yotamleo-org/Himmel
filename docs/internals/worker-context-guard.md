# Worker context guard

`scripts/hooks/guard-worker-context-handoff.sh` is the
one reference for what the worker context guard does, when it runs, and how a worker
gets past it. The hook header carries the same facts for whoever edits the code.
Hook wiring and the enforcement matrix are in
[`enforcement.md`](enforcement.md#guard-worker-context-handoffsh--chief-spawned-worker-context-hand-off).

## Purpose

A chief-spawned worker auto-compacts at its `--autocompact` ceiling. Compaction
is a backstop and not data loss: 309 of 349 compacted workers still reached
`WRAPPED`. The guard is there for one job. When a launch wants
uncommitted work pushed **before** that lossy summary, the guard makes the worker
checkpoint, or hand off to a successor, first.

## Off by default

The operator ruled on 2026-10-07 that the guard is
**off by default**. A worker launched without a mode never sees it: the hook exits 0 with no
output for every PreToolUse call and every PreCompact, at any fill. Workers
auto-compact anyway, and an always-on guard stopped every opus worker at 13 % fill.
The one exception is a native-lane Sonnet 5.5 launch on a profile that sets
`sonnetContextGuard`: `worker-impl` and `worker-eval` run the guard in compaction mode
at the 400000 ceiling (see Turning it on). A native-lane Opus 5.5 launch on a profile that
sets `opusContextGuard` is the second: every `worker-*` profile compacts, at the 400000
ceiling (operator decisions 843 and 844). Hand-off mode is opt-in, by
`--context-guard handoff`. Fable, other lanes and a Sonnet `worker-docs` launch stay off.

The restore gate is separate from the mode and is not off by default: every
worker the launcher gives `HIMMEL_WORKER_RESTORE_GATE=1` is gated after each
compaction, whatever its mode (see [The restore after a compaction](#the-restore-after-a-compaction)).

## Turning it on

Pass the mode at launch:

```bash
bash scripts/handover/chief-kit/headed-arm-worker.sh --context-guard compact …
bash scripts/handover/chief-kit/headed-arm-worker.sh --context-guard handoff …
```

- `--context-guard none` turns the guard off. It is the default except for the Sonnet
  profile launches in the next bullet.
- A Sonnet launch on a profile that sets `sonnetContextGuard` turns the guard on without a
  flag: `worker-impl` and `worker-eval` both compact. It applies only to the native lane
  on a Sonnet 5.5 model, together with that profile's 400000 ceiling (see
  `docs/internals/lane-calibration.md`, Per-profile ceilings). `WORKER_SESSION_CONTEXT=1m`
  drops it with the ceiling; an explicit `--context-guard` (including `none`) wins.
- An Opus launch on a profile that sets `opusContextGuard` works the same way on the native
  lane on an Opus 5.5 model, together with that profile's 400000 ceiling; every `worker-*`
  profile compacts. `WORKER_SESSION_CONTEXT=1m`
  drops both, so launch Opus workers without it. A requested A/B arm skips them too.
- If no flag is given, a `HIMMEL_WORKER_SESSION_CONTEXT_MODE` in the launching shell
  is used. When both are present, the flag wins.
- A launch from inside a worker (`HIMMEL_CONSOLE_LEG` set in the launching shell) ignores
  that inherited `HIMMEL_WORKER_SESSION_CONTEXT_MODE`, as it does `WRITE_HOLD_OK`: a worker's
  headed child never inherits its parent's guard mode. The child's guard comes from an
  explicit `--context-guard` or its own profile; with neither, it is off. A chief's launch
  (no `HIMMEL_CONSOLE_LEG`) still passes its chosen mode through.
- The launcher refuses any other value with exit 2.
- The launcher exports `HIMMEL_WORKER_SESSION_CONTEXT_MODE` only when a mode is set. The
  `--dry-run` report prints `HIMMEL_WORKER_SESSION_CONTEXT_MODE=<unset>` when the guard is off.

The hook reads the mode only from its own process env, which is fixed at launch.
A worker cannot turn the guard on, off or across modes mid-session: an `export` or
a per-call prefix never reaches a hook process. At the hook, an unset, empty or
`none` mode means off. Any other unknown value is treated as `compact` and
prints one stderr line, because someone asked for the guard.

## The threshold

The threshold is **75 % of the worker's autocompact ceiling**, not 75 % of the
model window.

- **Ceiling.** The ceiling is resolved in this order:
  1. `CLAUDE_CODE_AUTO_COMPACT_WINDOW`, when it is numeric (it outranks the
     flag).
  2. `HIMMEL_WORKER_SESSION_AUTOCOMPACT`, which is the launcher's resolved
     `--autocompact`. Unset means the 200000 pin, and `auto` means the window.

  The result is clamped to the window.
- **Threshold % of the window.** It is `ceil(share × ceiling / window)`.
- **Share.** The share is `HIMMEL_WORKER_SESSION_CONTEXT_SHARE`, read from the worker's env.
  Any value other than 1-100 gives 75. A Sonnet launch on a profile that sets
  `sonnetContextShare` (`worker-impl` and `worker-eval`: 70) gets it exported by the
  launcher, under the same native-lane Sonnet 5.5 gate as the 400000 ceiling, and a
  native-lane Opus 5.5 launch on a profile that sets `opusContextShare` (every `worker-*`
  profile: 70) under the gate of its 400000 ceiling, so `WORKER_SESSION_CONTEXT=1m`,
  Fable, other lanes and a Sonnet `worker-docs` launch export none. The
  launcher scrubs the name from the launching shell (it is in the chief-context
  strip list), so the launcher no longer takes a launch-env override of the share;
  the profile is the only source. The `--dry-run` report prints the
  value (`HIMMEL_WORKER_SESSION_CONTEXT_SHARE=<unset>` when none).

A worked example: an opus worker pinned at `--autocompact 200000` reports a
1000000-token window. Its ceiling is 20 % fill, and 75 % of it is **150000
tokens, which is 15 % fill**.

**Why 75 %.** Compactions have been observed firing from **157k** of a 200k
ceiling (157k-176k over 349 compactions). At 75 %, the worker has
7000 tokens (3.5 pp of the ceiling) before the earliest compaction to commit,
push and write the CHECKPOINT bullet.

The deny must land before the earliest compaction. A higher share, such as
85 % (170000), would let a compaction fire first and then be refused blind. The
earlier 65 % (130000) left 27000 tokens of room but stopped every opus worker at
13 % fill. If a worker needs more headroom than 7000 tokens, raise the launcher
ceiling; that is an operator decision.

**Why 70 on a worker profile, Opus and Sonnet.** Signed spec O-v1.1.3-1451 (the context ceiling ticket,
decision 1692) lowers every worker ceiling from 850000 to 400000 and sets share 70, a deny
at `ceil(70 × 400000 / 1000000)` = 28 % of the 1M window, **280000 tokens**: ordinary
work stops until a pushed checkpoint. Claude Code compacts about 32000 tokens below the
setting, near 368000, so a worker has about 88000 tokens between the checkpoint line and
the trim. The share is a starting value; the trial measures the real fire points and
the share-calibration ticket sets it from them. While `<HANDOVER_DIR>/.context-defaults-off` exists, or the
handover root does not resolve, the launcher resolves the earlier values (850000 with
share 87 on Opus, 73 on Sonnet) from the `contextDefaultsOff` block of
`scripts/lanes/plugin-profiles.json`, so the numbers below stay the rollback values.

**Why 73 on a Sonnet profile (before O-v1.1.3-1451).** At the then 850000 ceiling, share 73 puts the deny at
`ceil(73 × 850000 / 1000000)` = `ceil(62.05)` = 63 % of the 1M window, **630000 tokens**.
The share was chosen at the earlier ceiling and has not been re-measured at 850000.
Measured at the earlier 450000 ceiling (2026-11-02): the default share 75 gave
`ceil(75 × 450000 / 1000000)` = `ceil(33.75)` = 34 % of the window, which is 340000
tokens, not the nominal 337500. Four `worker-impl` Sonnet workers (N4523,
N4531, N4520, N4533) were denied there, as designed (last context before the deny 337229,
337180, 346893, 343339; none compacted). The earliest auto compaction seen in a Sonnet 5.5
transcript at that 450000 ceiling was 343158 (then 345258, 345330, 347186 up to about
356k), so the deny left 3158 tokens before it, under the about 7000 a commit, push and
CHECKPOINT need. A higher share could not help: it would put the deny past the earliest
compaction. At that 450000 ceiling share 73 gave `ceil(73 × 450000 / 1000000)` = 33 %,
330000 tokens, and a nominal 13000 tokens of room (the last context before a deny sat up
to 6893 tokens past the threshold, and the overshoot at 73 is unmeasured). Both Sonnet
profiles now run in compact mode: a pushed CHECKPOINT unlocks the deny and the worker
carries on to the ceiling.

**Why 87 on an Opus profile (before O-v1.1.3-1451).** Operator decision 751 (2026-11-07) ruled a checkpoint at
700000 under the then 800000 ceiling. The hook rounds up to a whole percent of the window, so
at that ceiling `ceil(87 × 800000 / 1000000)` = `ceil(69.6)` = 70 %, exactly 700000 tokens;
88, the nearer share on paper (87.5), would have given 71 %, 710000. Operator decisions 843
and 844 (2026-11-08) raised the ceiling to 850000 and set the guard to compact, so share 87
now gives `ceil(87 × 850000 / 1000000)` = `ceil(73.95)` = 74 % of the 1M window, **740000
tokens**. Fill itself reaches the hook as a whole percent, so a deny can land up to about
5000 tokens under the threshold.

Where auto compaction fires on steady growth is unmeasured at 850000. At the earlier 800000
ceiling it was above **744217 tokens by API usage**, and the guard, then at 700000, denied
first in both workers that passed 700000. This was measured on 2026-11-07 with
`scripts/eval/compaction-trigger-report.py` over the transcripts of the 41 native Opus
workers launched at the 800000 ceiling after decision 751:

- Five workers passed 600000 tokens by API usage, and none of them compacted.
- Two of them passed 700000. The guard denied both, with the last call before the deny at
  717344 and 698865. They then ran on to 737159 and 744217 with no compaction.
- The one compaction among the 41 came after 54 minutes idle, at 282690 by the CLI's count.

Two VM runs on a bulk-read fixture at the 800000 ceiling each compacted straight after one
large read batch, at 749689 and 678169 by the CLI's count (about 645000 by API usage in the
second, calculated). The second then grew to 690007 by API usage with no second compaction.
Re-run the script when more Opus workers at 850000 have grown past the 740000 deny.

**What the guard does not cover.** A second compaction trigger fires after about 54 minutes
idle, whatever the ceiling: 10 Opus compactions from 337516 to 555513 tokens over 21 days,
each after 54 to 55 minutes without a call. Below the threshold the guard passes an auto
compaction, so an Opus worker idle that long before 740000 can still compact. The guard also
checks only between calls, so one tool batch that jumps past the threshold reaches a compaction
with no deny, at any share: that is what both real runs above did, and neither saw a deny.

## The autocompact A/B arm

The 200000 ceiling is the default for every worker except a native-lane Sonnet 5.5
launch on a profile with `sonnetAutocompact` (`worker-impl` and `worker-eval` run 400000)
and a native-lane Opus 5.5 launch on a profile with `opusAutocompact` (every `worker-*`
profile runs 400000). A measured A/B against 400000 is opt-in and audited, and needs the
plain 200000 ceiling, so it runs on `worker-docs`, where an Opus launch skips its ceiling:

- **Launch.** `WORKER_SESSION_AUTOCOMPACT_AB=400000` (only `200000` or `400000`; anything
  else refuses) on `headed-arm-worker.sh`, with the brief line
  `> **Context:** ab-400k — operator-ruling: <reason>`. It needs the standard
  context and is refused with `WORKER_SESSION_CONTEXT=1m`. `200000` is the control arm and
  needs no line. `gen-briefs.py` writes both from a per-worker `ab_arm`
  (`200k` | `400k`) key.
- **Threshold.** The launcher exports `HIMMEL_WORKER_SESSION_AUTOCOMPACT=400000`, so the
  guard's 75 % share is 300000 tokens (30 % of a 1000000 window).
- **Record.** The arm goes in the launch log (`ab_arm=`), the arm log line and
  the fleet-manifest entry (`arm`).
- **Report.** `python3 -I scripts/eval/autocompact-ab.py --manifest <fleet.json>`
  prints, per wrapped worker, compactions with the token level at each, handoffs,
  the cache_read / cache_create / uncached split, price-weighted cost,
  wall-clock, PR outcome and mean output tokens per turn, then a per-arm table.
  The arm is the manifest record only (the brief line alone is not evidence);
  one row per `TICKET-N<k>` (`scripts/lib/worker-identity.sh`): a RESUME successor
  folds into its parent's row, the worker is wrapped when the last doc of the
  chain is, and every transcript is counted once. A chain whose listed docs
  carry different manifest arms, or that holds a doc the manifest never listed,
  is `unproven` and left out of the summary; `--all` marks open workers and never
  averages them. A
  worker with no matching transcript is counted as `unmeasured` and left out of
  the arm means.

## Past the threshold

Past the threshold the hook denies every call except the hand-off calls. These
are allowed:

- A Write, Edit or MultiEdit of a `*-RESUME.md`.
- `SendMessage`, `ListAgents`, `ToolSearch` and `TaskStop`.
- The four mail reads: `mcp__himmel-bus__read` (and its plugin-prefixed form),
  `ReadNotifications` and `FetchInboxMessage`.
- A bare `bash …/append-results.sh`, `queue-lock.sh release`,
  `wrap-subtree-check.sh` or `context-fill.sh`.
- A bare `git [-C <dir>] add|commit|push|status|rev-parse`.
- A bare `cd [<dir>]`.

"Bare" means one command: no newline, no unclosed quote, no `$'…'` quote, no
backtick or `$(`
outside single quotes, and no `&`, `|`, `;`, `<`, `>`, `(` or `)` outside any
quotes. Quoted text keeps them inert, so a bullet or commit message may say
`a; b` inside quotes. Put backticks in single quotes: inside double quotes they
run a command and are refused.

The deny names:

- the mode;
- the fill;
- the threshold and its basis;
- the exact unlock steps;
- the one-line commit form;
- the BLOCKED route.

**The one-line commit form.** A newline in a Bash command is denied, so a
multi-line `git commit -m` cannot run. Use `-m` paragraphs and `--trailer`
instead:

```bash
git commit -m "<subject>" -m "<body>" --trailer "Platforms tested: <os>" --trailer "Security reviewed: <token> - <what>"
```

## Every unlock

| Unlock | Mode | What it frees |
|---|---|---|
| `LIVE — CHECKPOINT <full sha of HEAD> pushed` | compact | everything, while that sha is HEAD and HEAD equals its upstream |
| `LIVE — CHECKPOINT <full sha of HEAD> clean` | compact | everything, while that sha is HEAD, `git status --porcelain` is empty, and nothing is unpushed (HEAD equals its upstream, or HEAD is in `origin/main`) |
| a `*-RESUME.md` beside the worker doc that passes `brief-lint.sh` | handoff | everything (the worker then stops) |
| last marker `WRAPPED` | both | everything |
| last marker `BLOCKED` | both | **only the hand-off calls and reads** (Read, Grep, Glob) |

Notes on each unlock:

- **CHECKPOINT bullets.** Write them with `append-results.sh`. Only the newest
  CHECKPOINT bullet counts.
- **The clean form.** It covers a worker with nothing to push: an empty push would
  otherwise leave the pushed form unprovable (N1386).
- **The RESUME doc.** It must carry the worker doc's id (`N1364`, `N1364b` …) with
  any one-letter suffix. It must also have been modified after the session's
  first turn, so an older link of the same chain never counts.
- **The lint.** Every such candidate runs through the primary checkout's
  `scripts/handover/chief-kit/brief-lint.sh` (no flag, the call the launcher makes),
  newest first, inside one budget per hook call: 6 s on a tool call, 3 s on an
  auto-compaction, in a process group that is killed on the deadline. Exit 0 passes;
  exit 1 is fixable (the doc can be edited); anything else is stuck (exit 2 or 3, the
  deadline, a missing linter, or a `HANDOVER_DIR` that is not an absolute directory in
  the hook's env). The handoff unlock holds only when every candidate passes. A
  fixable candidate also denies the worker's `append-results.sh` call (its `BLOCKED`
  bullet) until the doc is fixed; a stuck or unreached one never does, so the worker
  can always report to its chief. The deny quotes lint's reason and names the
  `> **Prior art:**` line to copy from the worker's own doc. One extra call is
  allowed: `bash <the linter> <doc dir>/<name>-RESUME.md`. Compact mode, the
  `WRAPPED` and `BLOCKED` tail rules and the threshold are unchanged.
- **BLOCKED.** A `BLOCKED` is a hand-off to the chief, not an unlock. N1383
  wrote `BLOCKED` and then kept editing. A worker that cannot commit or push
  should `SendMessage` its chief, append a `BLOCKED` bullet and stop.
  While `BLOCKED` is the last marker, an earlier CHECKPOINT or a RESUME doc
  does not reopen ordinary work either. They still let an auto-compaction
  through, because the state is saved.

## The two modes

- **`compact`.** Commit the WIP in the one-line form, `git push`, then append
  `LIVE — CHECKPOINT <full sha of HEAD> pushed` (or `… clean` when there is
  nothing to push). Then carry on. The session compacts at its ceiling. After
  the compaction, re-read the worker system prompt and the handover doc.
- **`handoff`.** Write your successor brief under your own doc's name with your label bumped one letter (`N<k>` becomes `N<k>b`, `N<k>b` becomes `N<k>c`: `<TICKET>-<next label>-<slug>-<date>-RESUME.md`), message the chief, and stop. A
  successor resumes from that doc.

## PreCompact

The hook is also wired as a PreCompact hook:

- A `manual` `/compact` always passes.
- Below the threshold, an `auto` compaction passes.
- Past the threshold, an `auto` compaction is refused (`{"decision":"block"}`,
  exit 2) until one of these holds:
  - a CHECKPOINT unlock;
  - a RESUME unlock;
  - a last marker of `WRAPPED`.

  A last marker of `BLOCKED` is not an unlock by itself. It lets the
  compaction pass only alongside a CHECKPOINT or RESUME unlock.

Claude Code does not document what follows a refused auto-compaction. This is
why the threshold sits below the earliest observed compaction and the refusal
is only the second line of defence. Measuring it on a
VM worker is a planned follow-up.

## Fail-open, scope and bypass

- **Fail-open.** The hook fails open, with one stderr line, on every
  infrastructure gap:
  - fill UNKNOWN or STALE;
  - no transcript;
  - worker doc not found;
  - no `jq`;
  - input that does not parse.

  A false block strands a worker that nobody watches.
- **Scope.** The hook acts only on a chief-spawned worker: `HIMMEL_CONSOLE_LEG=1`
  plus a non-empty `HIMMEL_CONSOLE_NAME`. In-process subagents (a non-empty
  `agent_id`) are exempt.
- **Codex.** Codex wires the hook for PreToolUse only. Codex has no PreCompact
  event, and its transcripts carry no claude-hud snapshot, so the hook fails
  open there.
- **Bypass.** Set `WORKER_SESSION_CONTEXT_HANDOFF_OK=1` in the launching shell. A per-call
  prefix does not reach the hook.

## The restore after a compaction

**The 10 KB cap.** Claude Code cuts the output of a SessionStart hook that is over
10 KB down to a 2 KB preview and a pointer to a saved file. The old read-back
printed the worker's whole contract (`cat <name>.worker-contract.md`), and most
contracts are over 10 KB. So in 293 of 346 read-backs over 14 days to 2026-11-28
the worker got only the first 2 KB of its brief back, and it was always told its
launch chief, even after a succession.

**The restore.** The launcher's SessionStart `compact` hook now runs
`python3 -I scripts/handover/compact-restore.py --doc <worker doc>` (timeout 60
seconds). It prints a header far under the cap (under 2,000 bytes) and writes
two mode-600 files in `HIMMEL_WORKER_RESTORE_DIR`:

- `contract-<n>.md`: the launch contract, copied only when its sha256 equals
  `HIMMEL_WORKER_CONTRACT_SHA256`, under three banner lines naming the current
  chief, token and generation;
- `pack-<n>.md`: every chief and operator message the session received before
  the compaction, whole and with every token scrubbed.

`n` is the first unused ordinal in the directory, so a second compaction gets
fresh names. Line 1 of the header is `HIMMEL-RESTORE v1 n=<n>`, with
` unresolved` when the worker's own record names a chief that the proven
relays never reached, and ` refused=<contract|pack|cap|deadline>` when the
restore could not be built (it then appends one `BLOCKED` bullet). Where the
header's chief and token come from: [`retask-channel.md`](retask-channel.md).

**Who gets it.** The launcher sets the restore directory
(`$XDG_RUNTIME_DIR/himmel-restore/<name>`, else `/tmp/himmel-restore-<uid>/<name>`,
mode 700) and one `Read(//<that dir>/**)` permission rule.

| Launch | Restore hook | Gate flag |
|---|---|---|
| A brief worker in this himmel checkout with a chief name | yes | yes |
| A brief worker on an adopted repository, or with no chief name | yes | no |
| A judge, consult or release-manager launch | yes | no |
| A `--relay` launch | yes | no |
| A readiness launch | no | no |

**The gate.** With `HIMMEL_WORKER_RESTORE_GATE=1`, the guard runs the gate
after its scope check, the subagent exemption and the PreCompact skip, and
before `WORKER_SESSION_CONTEXT_HANDOFF_OK` and the mode check, so it holds with
the mode off. It finds the newest compaction boundary (a main-chain row of
`type` `system` and `subtype` `compact_boundary`) and reads the rows after it.
It opens when they hold:

- the restore's SessionStart row, not refused;
- for each of the two files the header names, Read results with no error that
  together cover every line from 1 to the file's `totalLines`, all reporting the
  same `totalLines`. A read stopped by the token limit (`truncatedByTokenCap`)
  counts only up to its second-to-last line, since its last line may be cut; the
  header tells the worker to read on with `offset` set to the last line number
  it was given.

Until then only the hand-off calls (the same list as past the threshold,
`is_handoff_call`) and a Read of either file pass; a bare `bash <script>`
self-check in handoff mode does not. The deny names the two files. With no
restore row after the boundary (the hook did not run or timed out), it prints
the exact `BLOCKED` command to report it; with a refused row it says the restore
was refused. While the header says ` unresolved`, the gate's texts and the mode's
texts name no chief and point to the header.

**Fail-open.** Only a transcript the gate cannot open, or no `jq`, passes. Each
writes one stderr line and one line in `<HIMMEL_WORKER_RESTORE_DIR>/gate.log`.
The gate reads no context fill.

**Cost.** Each gated call scans the whole transcript once with a fixed-string
`grep` for boundary rows, then parses only the rows after the newest boundary
that name the restore header or a restore file. That took 62 ms on a synthetic
transcript the size of the largest stored worker transcript (59 MB), and 54 to
115 ms on that real transcript, against a budget of 300 ms per call.

**Bypass.** Set `WORKER_RESTORE_GATE_OK=1` in the launching shell. A per-call
prefix does not reach the hook.
