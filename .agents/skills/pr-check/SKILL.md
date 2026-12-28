---
name: pr-check
description: Panel-only CR gate for Codex — run the critic panel, clear the review marker when clean. /pr-check.
---

# pr-check (Codex panel-only subset)

This is the Codex subset of himmel's `/pr-check`: the cross-model **shell critic
panel** plus CR-marker handling. It does not dispatch the Claude
`pr-review-toolkit` reviewer agents, and there is no separate adjudication
pass: step 4 records a verdict for every finding. (Codex native `/review`
integration is a follow-up.)

Use `references/` beside this SKILL.md, never the reviewed repo’s. Read each binding file before its step.

## Review floor

Stated once, per path, so the floor is explicit rather than implied by which gate
happens to fail-close:
- the interactive `/pr-check` path: read `references/floor-and-invocation.md`.
- **this Codex subset** → **"a panel critic responded"**. Step 5 clears only when
  the panel returned ≥1 responder and `clear-review-marker.sh` sees `avail … ok` at
  the reviewed SHA. There is **no Claude self-review backstop here** (the codex
  harness has no adjudication step), so a fully-unavailable panel (`0/N`) RETAINS
  the marker and points the operator at `SKIP_CR=1` — this path fails CLOSED
  rather than degrading to a lone free critic.

## 0. Resolve the repo under review

**`/pr-check` takes NO argument, ever (operator ruling 2026-08-31).** Design
principle: **cwd selects the repo under review; `$himmel_dir` — resolved once
below — selects the himmel scripts.** No step here or below `cd`s, so that
principle holds unconditionally in every lane. Step 0 is ONE call, through the
`HIMMEL_REPO` trust anchor (never the cwd's own files) — no lane-comparison
branching left in the fence: the lane comparison that used to be
inline now happens entirely INSIDE the script the fence calls (see below).

**Any argument is STILL SILENTLY IGNORED IN THIS LANE.** The
command reads none, so a stale `/pr-check <path>` reviews the CURRENT repo —
and can clear ITS marker — not the path's. The mitigation is unchanged: read
the `repo=`/`branch=` step 0 prints and confirm they are the repo you meant
before trusting the run.

Arming a repo, the old `<repo-path>` lane, the argument guard:
`references/floor-and-invocation.md`.

Read `references/step0.md` before choosing the command for this checkout.

The step 0 fence:

    bash "$HIMMEL_REPO/scripts/cr/pr-check-step0.sh"

Fence refused, `HIMMEL_REPO` empty, or editing the fence: `references/step0.md`.

**Himmel-lane spelling of step 0 — run this INSTEAD of the
fence above, never both, and ONLY in a himmel checkout on a diff that touches
none of the paths `pr-check-context.sh` guards: `scripts/cr/`, `scripts/lib/`,
`scripts/guardrails/lib.sh`, `scripts/check-ci.sh`,
`scripts/handover/resolve-active-item.sh` and the files the critic panel, the
handover bridges and the usage preflight run through a variable — the full
list is `cr_guarded` in `pr-check-context.sh` (what a clean step 0 later runs
from the branch).** First prove the lane — the allow rule is
emitted for every worker profile whatever its cwd, so the relative path is
trusted only once the cwd shares `HIMMEL_REPO`'s git dir AND is the worktree
root (from a subdirectory the relative path would name a local file there,
not himmel's):

    git rev-parse --path-format=absolute --git-common-dir; printenv HIMMEL_REPO; git rev-parse --show-prefix

Go on ONLY if its first line equals its second line followed by `/.git` (a
string compare: a differently spelled path only sends you to the fence, the
safe direction) and its third line is empty (the cwd is the worktree root);
anything else, an empty second line included, means use the canonical fence
above. Then run the same diff `pr-check-context.sh` runs: the
merge-base diff of the branch's COMMITTED history, PLUS its WORKING-TREE and
UNTRACKED changes, all scoped to the guarded paths above. This check's
silence is necessary, not sufficient, for the script's own "no": the script
also compares the guarded bytes against the anchor's and
ignores `__pycache__/`, so the check can only over-report, which sends you to
the fence — the safe direction
(always against origin/main, even on a stacked PR — the branch
runs its parent's bytes too, and a diff against a stacked base would hide
them; the short name, because the write fence of a worker refuses a command that
names the full ref; a local branch or tag named `origin/main` would be read
instead, one more reason why silence alone proves nothing; the working-tree and untracked parts are what make an
UNCOMMITTED `scripts/cr/` edit count too, and a main-side change only
over-reports; the two Telegram config-restore files are the glob
`scripts/telegram/config-re*` because block-himmel-config-writes.sh refuses
their exact names beside the `$mb` expansion, and the glob only over-reports):

    if mb=$(git merge-base HEAD origin/main 2>/dev/null); then
        set -- 'scripts/cr/' 'scripts/lib/' 'scripts/ci/home-canary.sh' 'scripts/ci/run-shell-tests.sh' 'scripts/ci/live-witness.sh' 'scripts/ci/suite-ledger.sh' 'scripts/ci/impacted-selection.sh' 'scripts/handover/fleet-slice-exec.sh' 'scripts/verify/llm-health-budget.mjs' 'scripts/lanes/model-price.mjs' 'scripts/lanes/lib/model-prices.tsv' 'scripts/hooks/lib/hook-jq.sh' 'scripts/hooks/hook-integrity*' 'scripts/hooks/lib/harness-tool-translate.js' 'scripts/hooks/record-hook-integrity.sh' 'scripts/hooks/run-hook-with-bash.js' 'scripts/lanes/cloud-route.mjs' 'scripts/lanes/git-clean.mjs' 'scripts/lanes/route.mjs' 'scripts/models/model-data.mjs' 'scripts/models/supported-models.json' 'scripts/guardrails/lib.sh' 'scripts/check-ci.sh' 'scripts/handover/resolve-active-item.sh' 'scripts/handover/chief-kit/delta-class.sh' 'scripts/handover/chief-kit/cr-disposition.sh' 'scripts/handover/append-cr-findings.sh' 'scripts/handover/append-cr-bugs.sh' 'scripts/handover/bug.sh' 'scripts/hermes/invoke.sh' 'scripts/hermes/egress-gate.sh' 'scripts/codex/dispatch-codex-exec.sh' 'scripts/codex/codex-arg-filter.sh' 'scripts/codex/companion-liveness.sh' 'scripts/codex/reap-mcp-fleet.sh' 'scripts/guardrails/egress-matrix-eval.mjs' 'scripts/guardrails/egress-matrix.json' 'scripts/statusline/usage-cache-producer.sh' 'scripts/lanes/openrouter-cost.sh' 'scripts/lanes/usage-status.ts' 'scripts/lanes/bank-status-core.mjs' 'scripts/lanes/funded-max-pct.mjs' 'scripts/lanes/resolve.mjs' 'scripts/lanes/check.mjs' 'scripts/lanes/probe.mjs' 'scripts/lanes/set-lane-override.mjs' 'scripts/lanes/profile-managed.cjs' 'scripts/himmelctl/lib/config-keys.json' 'scripts/observability/quota-sources.ts' 'scripts/telegram/alibaba-probe-once.ts' 'scripts/telegram/quota-gauge*' 'scripts/telegram/chief-route.ts' 'scripts/telegram/live-chief.ts' 'scripts/telegram/key-brief.ts' 'scripts/telegram/bus.ts' 'scripts/telegram/chief-heartbeat-watch.ts' 'scripts/telegram/poller.ts' 'scripts/telegram/lockdown.ts' 'scripts/telegram/peer-notify-route.ts' 'scripts/telegram/router.ts' 'scripts/telegram/auto-action.ts' 'scripts/telegram/telegram-api.ts' 'scripts/telegram/log-timestamp.ts' 'scripts/telegram/gate.ts' 'scripts/telegram/afk-sudo-route.ts' 'scripts/telegram/run.ts' 'scripts/jira/src/release/pinned.ts' 'scripts/jira/src/release/verbatim.ts' 'scripts/jira/src/release/fence-ancestry.ts' 'scripts/jira/src/env-file.ts' 'scripts/jira/src/handover-root.ts' 'scripts/jira/src/release/paths.ts' 'scripts/jira/src/release/sign-lint.ts' 'scripts/jira/src/release/engine-core.ts' 'scripts/jira/src/release/signer.ts' 'scripts/jira/src/release/spec-sign.ts' 'scripts/telegram/triage.ts' 'scripts/telegram/transcribe.ts' 'scripts/telegram/spawn-glm.ts' 'scripts/telegram/glm-env.ts' 'scripts/telegram/grants.ts' 'scripts/telegram/huge-diff-guard.ts' 'scripts/telegram/lane-args.ts' 'scripts/telegram/phi-egress-guard.ts' 'scripts/telegram/round-guard.ts' 'scripts/telegram/config-re*' 'scripts/lanes/plugin-profiles.*' 'scripts/lanes/balance-machines.mjs' 'scripts/lanes/role-requires.mjs' 'scripts/lanes/skill-cost.mjs' 'scripts/lanes/skill-listing.mjs' 'scripts/t3/thread-list.sh' 'scripts/t3/thread-slots.sh' 'scripts/t3/chief-send.sh' 'scripts/t3/t3-send.sh' 'scripts/hooks/t3-maintainer-lib.sh'
        git diff --name-only "$mb"..HEAD -- "$@" || echo unknown
        git diff --name-only HEAD -- "$@" || echo unknown
        git ls-files --others -- "$@" || echo unknown
    else
        echo unknown
    fi

Use the bare literal below ONLY when that check prints nothing at all — a
failed check (`origin/main` does not resolve, or ANY one of the
three listing calls fails, whose empty stdout would otherwise read as a clean
diff) prints the literal word `unknown`, which is not a path and
can never mean a clean diff; the pathspecs are plain, not `:(top)`, because
the lane check already proved the cwd is the worktree root and an inherited
`GIT_LITERAL_PATHSPECS=1` would take `:(top)scripts/cr/` literally and match
nothing, while a plain pathspec means the same under every pathspec env var; `unknown`
OR any path proves nothing clean and counts as a guarded-path diff. It is the
one shape a worker's allow rule can match:

    bash scripts/cr/pr-check-context.sh

If the check prints any path or `unknown`, use the canonical fence above — and if that
fence is refused, stop and report BLOCKED; never fall back to the bare
literal. On such a diff an allow-listed literal would auto-run the branch's own
bytes, which may have deleted their own hand-off (chief ruling).
The in-script hand-off is defense in depth, not the trust root:
run from a copy that is not the anchor's, `pr-check-context.sh` reads
`HIMMEL_REPO` itself and `exec`s the ANCHOR's copy before deciding anything
or sourcing any branch file, so the lane decision, the delegation and its `delegation` ledger row are still
the anchor's. An anchor with no copy exits 2; an unset or empty `HIMMEL_REPO`
exits 2 (a relative path cannot collapse to `/scripts/...`). Never use it
outside a himmel checkout — in an adopter repo the relative path names the
REVIEWED repo's file.

Lanes, delegation and separate blocks: `references/step0.md`.

**The relative literal for EVERY scripts/cr call.** Run each
`bash "<himmel_dir>/scripts/cr/<script>.sh"` block below as the cwd-relative
`bash scripts/cr/<script>.sh <literal args>` whenever cwd is a himmel worktree
root whose `scripts/cr/` matches the anchor's; keep the absolute spelling only
for the drifted or adopter case.

When step 0's printed `himmel_dir=` equals `repo=` (the himmel lane), and for every other lane's command form, read `references/step0.md`.

Step 0 already ran `pr-check-context.sh`: do not call it again. Read
`references/step0.md` for its output lines before you use them.

## 1. Locate the marker

Step 0 printed `branch=`, `head=` and `marker=`. Carry each as the
substituted literal `<branch>` / `<head>` / `<marker>` — the marker is
`<marker>`, the pending CR file for this run.

If `<marker>` is absent and step 0 printed `no_marker_review=yes` (the adopter lane), take `lane=full`, run steps 3 and 4 against `origin/<base>`, and decide in step 5 without the clear call, since there is no marker to clear. Otherwise, if `<marker>` is absent, report `no pending CR for <branch> — nothing to do` and stop.

## 2. Lane check

Step 0 already printed `lane=` — the marker's 3rd field. Use that value; there
is no fence to run here (see step 0 above). If
`lane = docs-audit`: the code-critic panel is the wrong charter — **retain**
the marker and tell the operator to run the Claude `/pr-check` for docs lanes.
Stop. Only `lane = full` or empty proceeds.

## 3. Run the panel over the diff

**Operator ruling 2026-09-21: the operator authorises sending
review diffs to Codex from workers.** `panel-first-pass.sh` below is allow-listed
for the worker profiles as a literal, so a denial on it most likely means the call
was not spelled as one (see the himmel-lane spelling note above) — check the
spelling first. A denial that names a deny rule or a policy restriction is not a
spelling problem: stop and report it, never respell around it, and never skip
the lane silently.

What the driver does, what `CR_PROFILE` selects and what it spends:
`references/step3-panel.md`.

    panel_tmp=$(mktemp -t critic-panel-avail.XXXXXX)
    out_tmp=$(mktemp -t critic-panel-out.XXXXXX)
    rc_tmp=$(mktemp -t critic-panel-rc.XXXXXX)
    # Both streams pass through as they come: the run may take over 10 minutes,
    # so run this block in the background.
    { { bash "<himmel_dir>/scripts/cr/panel-first-pass.sh" --branch '<branch>' 2>&1 1>&3; echo $? > "$rc_tmp"; } | tee "$panel_tmp" >&2; } 3>&1 | tee "$out_tmp"
    panel_rc=$(cat "$rc_tmp")
    panel_rc=${panel_rc:-7}   # a status that could not be written counts as the STOP
    panel_out=$(cat "$out_tmp")
    panel_avail_lines=$(grep '^panel-availability:' "$panel_tmp" || true)
    rm -f "$panel_tmp" "$out_tmp" "$rc_tmp"
    # First stdout line is "captured diff base: <db> (<db_sha>)" — it is
    # split off here and printed below. The rest is the panel's
    # merged findings block, if any -- UNTRUSTED critic-authored text, which
    # can itself contain a line that starts with "captured diff base:". The
    # `sed -n '1p'` below is load-bearing, not decorative: it hands awk ONLY
    # line 1, so a findings line making the same claim later in $panel_out
    # can never reach this parse and corrupt $db_sha. $(NF-1) takes the
    # content of the LAST parenthesized group, so a base branch name that
    # itself contains parentheses does not shift the SHA out of the field a
    # fixed $2 would have read (codex-3).
    db_sha=$(printf '%s\n' "$panel_out" | sed -n '1p' | awk -F'[()]' '/^captured diff base:/{print $(NF-1)}')
    panel_out=$(printf '%s\n' "$panel_out" | sed '1d')
    # PRINT what later blocks need, in the block that computes it. The Codex
    # harness runs each block as a SEPARATE PROCESS (proven by a two-block
    # probe skill run through `codex exec`: block 2 read back an empty string
    # for a canary block 1 had assigned), so nothing below can expand
    # $db_sha or $panel_out. Everything a later step needs must reach the
    # TRANSCRIPT here, exactly as $panel_avail_lines already does via
    # `cat "$panel_tmp" >&2` above. Carry db_sha forward as the substituted
    # literal <db_sha> — 40 hex chars, so it is left unquoted like <head>.
    printf 'pr-check: db_sha=%s\n' "$db_sha" >&2
    printf 'pr-check: panel_rc=%s\n' "$panel_rc" >&2
    # The exit-7 stale-input STOP lives HERE, in the same block that captured
    # the rc. It used to sit in a later block, where $panel_rc was empty and
    # `[ "$panel_rc" -eq 7 ]` raised "integer expression expected" instead of
    # stopping — so the run continued on inputs already known to be stale.
    if [ "$panel_rc" -eq 7 ]; then
        echo "review inputs stale — the checkout moved since step 0, or the captured diff base is not on the base branch's history; nothing was reviewed, marker retained (the driver's stderr says whether the round was given back) — re-run /pr-check" >&2
        exit 7
    fi

**Panel exit 7 (`panel_rc=7`): stop here.** Read `references/step3-panel.md`.

## 3.5. CodeRabbit — local advice beside the panel, and the GitHub App

Answer every point under `## CodeRabbit (advice)` in your report. Read
`references/step3-panel.md` for local advice and the GitHub App review.

## 4. Record ledger evidence

This step runs after both finding sources and **before** any gate decision. The
marker may be cleared only from evidence persisted by
`scripts/cr/ledger-append.sh`; the in-session summary is not evidence.

**Read all of `references/step4-ledger.md` before you run anything here:** items
1 and 2, verdict-only amends, quoting, severities, `disproved` and `deferred`.

3. Append **all finding rows before availability rows**. This ordering fails
   safer if storage breaks mid-step: a persisted blocker without an availability
   row cannot clear, while the reverse ordering could momentarily look clean.

   Verdict: `agreed` for a Critical or Important candidate (step 2);
   `unaddressed` for a Suggestion you leave as it is.

   For each such finding, run and check. `--reason` is a FIXED LITERAL you
   write yourself, never reviewer text:

       if ! bash "<himmel_dir>/scripts/cr/ledger-append.sh" amend \
           --head <head> --id '<slug>-N' \
           --set verdict=<agreed|disproved|conflict|unaddressed> \
           --reason 'adjudicated by pr-check step 4'; then
           ledger_failed=1
           # Single-quoted whole: the slug is substituted INTO this message
           # too, and a double-quoted echo would still execute a `$(…)` in it.
           echo 'CR ledger amend failed for finding <slug>-N — marker retained' >&2
       fi

   Then, for each parsed panel availability row, run and check:

       if ! bash "<himmel_dir>/scripts/cr/ledger-append.sh" avail \
           --branch '<branch>' --head <head> \
           --model '<slug>' --status <ok|unavailable>; then
           ledger_failed=1
           echo 'CR ledger append failed for availability <slug> — marker retained' >&2
       fi

Check the exit status of **every** append. If any append or parse fails, retain
the marker, report the failure, and stop before invoking
`clear-review-marker.sh`. An unrecorded finding must never read as no finding. The
ledger deduplicates availability on `(head, model)` and findings on
`(head, finding_id)`, so re-running on the same HEAD is safe.

## 5. Gate decision

- `panel_rc = 7` (input-pin mismatch) never reaches this step —
  step 3 stops the run the moment it sees it, so nothing downstream records a
  review of inputs already known to be stale. Restated here only so the
  gate table is complete: marker **retained**, and `SKIP_CR=1` is not the answer
  (the review never ran, so there is no unavailable-critic problem to bypass).
- Else if `panel_rc != 0` (the panel header reports `0/N critics responded` →
  unavailable): **retain** the marker, report `panel unavailable — marker
  retained`, and point the operator at the `SKIP_CR=1` emergency bypass. Stop.
- Else require exactly one panel count line matching each expected format:
  `^## Critical Issues \([0-9]+ found\)$` and
  `^## Important Issues \([0-9]+ found\)$`. Parse `C` and `I` only from
  those lines, then require each count to match the corresponding number of
  normalized panel `crit` / `imp` bullets recorded in step 4. If either line is
  missing, malformed, duplicated, or mismatched, **retain** the marker, report
  the count-parse failure, and stop before invoking `clear-review-marker.sh`.
  - If step 0 printed `no_marker_review=yes` and no marker exists, there is
    no marker to clear: do not invoke `clear-review-marker.sh`. With `C = 0`
    and `I = 0`, report `CR clean — no marker to clear (M/N critics
    responded)`; otherwise report the panel's Critical and Important findings
    verbatim as blockers. Stop.
  - If `C = 0` AND `I = 0`, invoke the sanctioned chokepoint and inspect its
    exit status:

        clear_rc=0
        bash "<himmel_dir>/scripts/cr/clear-review-marker.sh" '<branch>' || clear_rc=$?

    Report the result without deleting the marker directly:
    - `0` → `CR clean — marker cleared (M/N critics responded)` using
      `$panel_coverage`. If the script's own line reads `… ON THE SAME-MODEL
      FLOOR …`, report THAT verbatim instead: the floor cleared it and the SHA
      has no cross-model coverage.
    - `13` → stale SHA / branch changed; marker retained, re-run `/pr-check`.
    - `14` → no responder evidence at this HEAD; marker retained.
    - `15` → blocking ledger finding; marker retained and report it.
    - `16` → PR-head or `check-ci` mismatch; marker retained.
    - Any other non-zero → chokepoint refused; marker retained and surface the
      command output and exit code.
  - Otherwise: **retain** the marker and report the panel's Critical/Important
    findings verbatim for the operator to fix and re-run.
