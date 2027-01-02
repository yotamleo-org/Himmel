# /pr-check reference: step 3.2: adjudicate panel candidates

After persisting adjudication, when a real agreed finding matches an existing
known-findings class and its previous agreed or fixed case, read
`marketplace/plugins/pstack/skills/correct/SKILL.md` in the Himmel checkout.
Apply the correction ladder to that class only. Fix within the ticket's
authorized scope; otherwise nominate it for the existing restructure ticket
or standards cadence. Never route disproved, conflicting or unaddressed
findings to structural correction. A class is retired only in the approved
implementation PR after historical RED and correct-control GREEN proof.

   **Step 3.2 — Adjudicate the panel candidates (decimal substep, runs after the panel).** ONE phase since the CodeRabbit CLI pass was retired. Adjudicate the panel (3.0) candidates NOW and persist the verdicts, so step 4's exclusion rule and `orphan-check.sh` read an adjudicated set rather than raw candidates. There is no CodeRabbit phase here: the local review the runner starts is advice and is not adjudicated. See step 7 for the post-PR contract. (The label **phase A** is kept below and in step 4 for the verdict-persisting write — it is the name those steps already cross-reference. There is no phase B to look for.)

   **Why adjudication happens HERE and not later (a round-3 fix, kept after the CodeRabbit CLI pass was retired).** Rounds 1–2 let the raw *candidate* count drive decisions that were made BEFORE adjudication, so a round whose candidates were all later DISPROVED still behaved as if the diff were dirty. The fix was to adjudicate first and let only candidates that SURVIVE adjudication count. Retiring the CodeRabbit CLI pass removed what was the original consumer of that count, but the ordering stays: step 4's cross-check, `clear-review-marker.sh` gate 4 and `orphan-check.sh` all read the persisted verdicts, and each of them is wrong if it reads candidates nobody adjudicated.

   **Adjudicate the panel candidates.** You — the orchestrating session — are the mandatory adjudicator (the default-path role described in step 3.5, pulled forward to here so the persisted verdicts are adjudicated ones). For EVERY panel `[<slug>-N]` Critical/Important candidate produced in 3.0, apply the verify-before-critical rule (grep the diff / read the file at the cited line; downgrade or drop a Critical whose cited content is not in the diff) and the cross-model adjudication directive in step 3.5 (AGREE with cited evidence, or DISPROVE with evidence — grep/read/test), then emit exactly one verdict line per candidate in the standard format the rest of the runbook parses:

   ```text
   VERDICT [<slug>-N] = agreed|disproved|conflict|unaddressed
   ```

   **A 5th verdict, `deferred`, exists for a candidate that is a REAL finding but genuinely out-of-scope for this branch — never write `agreed` (which leaves a residual the panel re-raises every round, so the gate can never clear) or `disproved` (a lie) for one of these.** It is accepted ONLY with a ticket, in the form `VERDICT [<slug>-N] = deferred -> <TICKET>` (the same ticket shape `ledger-append.sh --deferred-to` requires) — a bare `deferred` with no ticket is rejected by `write-verdicts.sh` like any other malformed line. **`deferred` never blocks**: step 4's exclusion rule treats it exactly like `disproved`, so an all-deferred round still clears. This is independent of, and does not replace, the CR ledger's own `--verdict deferred --deferred-to <TICKET> --fu-class <escape|hardening|polish>` (step 4.5) — record both: this line drives the reconciliation, the ledger record is the tracked, audited disposition.

   **Scope-Creep Refusal Rule.** A candidate that ASKS the author for a new abstraction, configurability, generality, or handling of a contrived edge case outside the PR's stated scope is never implemented on this branch. Without a trigger and a broken behaviour its verdict is `disproved` with reason `scope-creep: no concrete fault`; when it names a real fault outside scope, `deferred -> <TICKET>`. A finding that the PR itself ADDS unneeded generality or dead code is not covered by this rule; adjudicate it on its merits. Implementing a scope-widening request to quiet a critic is the failure this rule stops: one uncapped Codex critic loop grew a ~400-line change to ~5,000 lines in 19 rounds.

   **A polish Suggestion/nit is never filed as a ticket (decisions 746, 762)**: `jira create --residual-of --fu-class polish` is refused, so do not try it and do not retry it. Leave its ledger row unamended: `review-round.sh defer` records it in the ledger and nowhere else: no comment and no PR-body list. `defer` writes the deferred row itself, with NO `deferred_to` and the exact note reason that makes the row count as resolved. Do not hand-write that amend: a row with any other reason does not count as recorded, so in a delta round the Suggestion still blocks (exit 4). Its scratch line may name the PR's own ticket, since the scratch files are never read as a deferral. A hardening finding is filed only with `--fu-override <XX-jNNNN-N|decision-N>` (an unverified audit label).

   **Acceptance-criteria floor (Decision 2099).** A finding that blocks the feature's acceptance criteria or Definition of Done (without the fix the feature does not work as specified) is graded at least Important, never a Suggestion or nit, and is fixed. Raise it with a signed `amend --set severity=imp --reason <why>`.

   These verdict lines are NOT throwaway: they are the SAME verdicts step 4's cross-check reconciles against, so adjudicating here does the step-3.5/4 work once, not twice — carry them into the step-3.5 aggregate verbatim. A candidate you cannot confirm or refute gets `unaddressed`, which counts as a blocker below (fail-closed, matching step 4), forcing a resolution before the gate can clear. On the opt-in `CR_CLAUDE_AGENTS=1` path the dispatched agents re-adjudicate the full diff in 3.5 and may add verdicts; step 4 reconciles any session-vs-agent disagreement as a `conflict` (which blocks) — so an agent disagreeing with your early call can never ship a false-clean.

   **Recorded ceilings (the `CEILINGS:` block on step 3.0's stderr).** `panel-first-pass.sh` prints the open rows of the ceilings ledger for the touched files: an accepted limit of the code at an anchor, each with an id `C-<n>`. A row is context to verify, not a verdict:
   - A candidate that restates an open row's ceiling at that row's anchor is disposed citing the row id only: `VERDICT [<slug>-N] = disproved` with `accepted ceiling C-<n>` as its reason.
   - A ceiling never excuses a defect the diff introduces or widens.
   - A finding that shows a row's ceiling no longer matches the code is a finding against the row: fix it with `scripts/ledger/ceiling-add.sh set --id C-<n> --state lifted|obsolete --note <why>` in the same PR.
   - Cite a row by its id only; never quote its ceiling or trigger. No row text goes into a GitHub reply or review comment, a VERDICT reason, the CR ledger, a PR body or `file-deferred-issues.sh` input.
   - If the header's count exceeds the rows shown (the rtk filter can collapse the block), re-run `rtk proxy bash <himmel_dir>/scripts/ledger/ceiling-lookup.sh --range <captured base sha>...<head>`. A `withheld` header means this session is not Claude: it sees no rows, and that is by design.

   **Persist the verdicts structurally, not in prose.** Write them through `write-verdicts.sh` to the branch-scoped prior-blocking file, `<git-common-dir>/cr-prior-blocking/<branch>`; step 4's cross-check derives the blocking count from them with its exclusion rule, and `scripts/cr/orphan-check.sh` derives the orphan half from the same file. The `<branch>` scope is load-bearing: `<git-common-dir>` is shared by every worktree and concurrent `/pr-check` runs are normal here.

   ```bash
   # --branch takes step 0's printed `branch=` LITERAL, single-quoted. Author one VERDICT line per candidate in a scratch file with the Write tool: zero lines when 3.0 produced no candidates (never skip the call), and never placeholder lines, only the REAL verdicts. Why --from-file and the Write tool: an inline heredoc or `<` is refused, and a refused write leaves no verdicts, which reads as 0 blockers.
   bash "<himmel_dir>/scripts/cr/write-verdicts.sh" prior-blocking --branch '<branch>' --from-file <scratch-path>
   ```

   **One call when this round also owes `SWEEP` lines.** A finding you just agreed owes its class-sweep record (`SWEEP [<id>@<head>] class=<text> :: sites=...`, `clear-review-marker.sh` gate 4d). Do not make a call per sweep: put the verdict lines and every sweep line of the round in one scratch file under section headers, and run `batch` instead of the single call above. The file is the same lines the single calls take, under a `@prior-blocking` header and a `@sweep` header (a header with nothing under it still writes its empty file, so an empty `@prior-blocking` is the "no candidates" state):
   ```text
   @prior-blocking
   VERDICT [codex-1] = agreed
   VERDICT [codex-2] = disproved
   @sweep
   SWEEP [codex-1@<head>] class=<text> :: sites=<site>, <site>
   ```
   ```bash
   bash "<himmel_dir>/scripts/cr/write-verdicts.sh" batch --branch '<branch>' --from-file <scratch-path>
   ```
   Each section is written exactly as its single call writes it, in file order, so the files are byte-identical to the separate calls'. Every section is checked before any is written: one bad line refuses the whole file (rc 2, nothing written) and names the line number in the batch file, never its content. The same `--from-file` rules apply (a plain literal path, no metacharacters).

   **There is no CodeRabbit phase in `/pr-check`.** There are no `[coderabbit-N]` candidates to adjudicate at this step. Operator ruling 2026-12-14 (supersedes the 2026-09-07 CLI retirement): the local adapter `scripts/cr/coderabbit-local.mjs` reviews internal Himmel work; `panel-first-pass.sh` starts it beside the panel. It is advisory: answer each point under `## CodeRabbit (advice)` in your report. It adds no panel or `avail` row, holds no marker, and a `not reviewed` line is never a clean review. The old wrapper (`scripts/cr/coderabbit-review.sh`) and gate (`scripts/cr/coderabbit-gate.sh`) stay DELETED.

   **What this leaves the pre-PR gate.** The cross-model coverage `clear-review-marker.sh` gate 3b requires under `CR_REQUIRE_CROSS_MODEL=1` comes from the panel/codex `avail … ok` rows, exactly as it has since the CLI was last armed — no shape change, one fewer possible source. The prior-blocking verdicts file written above is still read by step 4's exclusion rule and by `orphan-check.sh`; it simply no longer gates a CodeRabbit call.

   **The App's contract, which step 7 enforces after the PR exists — CodeRabbit is best effort.** It is one CI-only reviewer beside the panel: a finding it posts blocks like any other, its absence blocks nothing, and nothing schedules or holds work on it (`scripts/hooks/check-cr-best-effort.sh` gates the tracked text). Three things, none of which this step can do:
   - **One trigger per head.** `scripts/lib/forge-github.sh` posts `@coderabbitai review` when it creates or edits a PR, and `merge-on-green.sh` before a merge, once per new head (a new head DISCARDS the in-flight review), except on internal Himmel PRs, which get none; a manual push of an outside PR still owes that one comment. Whether the App answers is its business.
   - **The THREAD QUERY is the truth — a green check-run is not clean.** On 2026-09-06, PR #2209 carried six unresolved CodeRabbit threads under a `pass` check-run. `check-ci.sh` gates on unresolved review threads (exit 3) precisely because the rollup does not.
   - **Its commit status is a NOTE, never a verdict.** `coderabbit-signal.sh` reads CodeRabbit's **commit status** (it posts no check-run) and `check-ci.sh` prints it as advisory — `absent`, `pending`, `paged`, `skipped`, `rate-limited` (success + "Review rate limited": named by check-ci and ready-check row 15, NO review at that head, never counted as reviewed; re-request once with `@coderabbitai review` when capacity returns, it costs 1 review) and an unreadable status all pass through; only an unresolved thread or an undispositioned outside-diff body finding blocks. Armed per-clone with `git config --local himmel.coderabbit true`, which decides only whether the status is read at all.
