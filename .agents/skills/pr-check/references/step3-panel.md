# pr-check reference: steps 3 and 3.5

Part of `../SKILL.md`, moved here word for word. "Above", "below" and a step
number refer to places in `SKILL.md` and its reference files.

## What the panel driver does, and `CR_PROFILE`

**`scripts/cr/panel-first-pass.sh` now does what this step used to
do inline** — resolve the default branch, capture the base SHA once (every consumer of this range must review the same range, so the base
is pinned to a SHA captured here rather than re-resolved live at each call site),
load and export `CR_PROFILE` from the primary checkout's `.env` WITHOUT
hand-computing a tier filter (`critic-panel.sh` resolves its own
tiers from `CR_PROFILE` and treats it authoritative — hand-scoping the tier is
what drifted a run to free-only and silently dropped the paid codex critic),
diff the captured base SHA against the head step 0 saved for this branch (never
live HEAD — step 4 stamps every ledger row with the captured `$head`, so a
checkout that moved since step 0, including a same-SHA branch switch, must be a
REFUSAL rather than a silent live review; a typed `--head` is accepted only when
it resolves to that same commit), and run the panel over it — retrying once through `rtk proxy git diff`
when the plain diff comes back as a stat summary instead of a unified diff (an
rtk-proxied environment's `git diff`, which `critic-panel.sh` otherwise rejects
as "no valid diff"). `CR_PROFILE` is authoritative — the panel derives its tiers
from it; **unset ⇒ the PAID codex anchor, not a free panel (operator
decision: accept paid-by-default).** The free lane was removed
deliberately, and `critics.json` today holds exactly one
row — `codex` / `gpt-6.2-sol`, tier `paid` — so an unset `CR_PROFILE` resolves to
zero free rows and falls back to it: a default `/pr-check` that actually runs the
panel consumes the operator's OpenAI usage budget. `CR_PROFILE=none` is the instant
escape when spend is unwanted — but it skips the panel, and this subset has no
Claude backstop, so it leaves zero
responders: the marker is RETAINED per the review floor above and `SKIP_CR=1` is
the bypass.

## Panel exit 7

**Panel exit 7 = input-pin mismatch. STOP HERE — do not
continue.** The checkout is no longer at the SHA step 0 captured, or the
diff base this step captured is not on the base branch's history (a base that
only advanced is not a mismatch), so the diff, the review, and the ledger stamp
would describe different things. Nothing was reviewed and nothing was recorded:
the driver's stderr says whether the round was given back. **Retain** the marker,
report it, and stop —
step 0 re-captures branch + HEAD on the next run. It is not a critic drop-out and
never records an availability row. Stopping HERE rather than at step 5 is the
point: every later step would otherwise record a review of inputs already known
to be stale.

## Where the exit-7 check lives

**The check itself now lives in the step-3 block above** — it has
to, because blocks are separate processes and `$panel_rc` does not survive one.
As a fence of its own it read an unset variable, so `[ "$panel_rc" -eq 7 ]`
raised "integer expression expected" and the STOP never fired. `panel_rc=` is
also echoed to the transcript there, so this stop is auditable after the fact.

## Step 3.5: CodeRabbit

**The panel runner also starts the local CodeRabbit review**
(`scripts/cr/coderabbit-local.mjs`) and prints one `coderabbit-local:` line
after the panel report. It is advice: answer each point listed under
`## CodeRabbit (advice)` in your report. It adds no ledger row, holds no marker
and is never retried; `not reviewed` is not a clean review. The GitHub App still
reviews the PR once it exists. The CLI
wrapper (`scripts/cr/coderabbit-review.sh`) and the conserve-or-run gate
(`scripts/cr/coderabbit-gate.sh`) that used to run in this slot are DELETED,
along with `CODERABBIT_BIN`, `CODERABBIT_WSL`, `CODERABBIT_TIMEOUT_SECS` and
`CODERABBIT_CLI_DISABLE` (operator ruling 2026-09-07: the App is the gate,
and every finding is commented on and tracked on the PR in GitHub).

That leaves this lane with ONE finding source — the panel in step 3 — which
is why the review floor above is `"a panel critic responded"` and why step 5
retains the marker whenever the panel returns zero responders. The App's
post-PR contract is enforced by `scripts/check-ci.sh`, not here, and
CodeRabbit is best effort: zero unresolved review THREADS (a
green check-run is not clean — PR #2209 carried six unresolved threads under
a `pass` rollup on 2026-09-06) and zero undispositioned outside-diff body
findings are the gate; CodeRabbit's commit status (`scripts/lib/coderabbit-signal.sh`;
`absent` / `pending` / `paged` / `skipped` / rate-limited / unreadable) is
printed as a NOTE and never blocks. `scripts/lib/forge-github.sh` and `merge-on-green.sh`
post one `@coderabbitai review` trigger per new head (a head move discards the in-flight review);
nothing schedules or holds work on the App, and
`scripts/hooks/check-cr-best-effort.sh` gates the tracked text for that.
