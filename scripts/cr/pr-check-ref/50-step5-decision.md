# /pr-check reference: steps 5 / 6 / 6.5: gate decision, marker clear, footer

5. If step 4.9 did not already clear the marker, and `N == 0` AND step 4.8 reported `threads_rc = 0` AND step 3.6 reported `impacted_rc = 0` (every suite that references a changed file has a verdict), clear the marker via
   the chokepoint — **never a bare `rm -f <marker>`**. Substitute
   step 0's printed `branch=` literal, SINGLE-quoted (this is a
   pasted, shell-parsed operand, and a git ref may legitimately contain `;`,
   `$` or a backtick):
   ```bash
   bash "<himmel_dir>/scripts/cr/clear-review-marker.sh" '<branch>'
   ```
   To see whether the marker is still there, never `ls` or `cat` it (absent means
   cleared, and the miss reads as a failed call); substitute the same branch literal:
   ```bash
   d=$(git rev-parse --git-common-dir) && { test -e "$d/cr-pending/"'<branch>' && echo PENDING || echo CLEARED; }
   ```
   A raw `rm` of `cr-pending/<branch>` is byte-identical to the
   self-declare-clean pattern the auto-mode classifier flags as **[CI Bypass]**,
   so it is reliably DENIED — the classifier cannot see that `/pr-check` really
   ran. That denial is structural: EVERY clean run hit it, leaving a stale
   marker that later blocks `gh pr create` on a branch whose CR was actually
   clean. The script does not take this session's word for the verdict: it
   re-derives it from what the step-4.5 ledger recorded at this exact SHA
   (a critic actually responded + zero blocking findings), plus check-ci when a
   PR already exists — so it is strictly STRONGER than the `rm` it replaces.
   - Exit 0 → report its `CR clean — marker cleared …` line VERBATIM. Under `CR_REQUIRE_CROSS_MODEL` that line states the clearing basis: a plain one means a non-Claude lane reviewed the SHA; one reading `… ON THE SAME-MODEL FLOOR …` means the context-free Claude floor cleared it and the PR has no cross-model coverage — never shorten it to "CR clean".
   - Any non-zero → the marker STAYS and the gate is NOT clear; treat it as
     step 6. Notably `14` = no critic responded at this SHA (a MISSING review
     signal, e.g. a rate-limited or timed-out critic — never a clean one) and `13` =
     a commit landed after the review, so re-run `/pr-check` on the new HEAD.
     Do NOT fall back to `rm`.

   **Promote agreed findings to fixed.** Once the marker cleared
   above, terminalize every finding still `agreed` on this branch:
   ```bash
   bash "<himmel_dir>/scripts/cr/review-round.sh" promote --branch '<branch>' --head <head>
   ```
   Paste its summary line. Exit 0 = done. Exit 3 = it printed each
   `still-open <id>@<sha>` finding it left `agreed` — a genuine re-raise, a
   same-head or non-ancestor commit, or a finding it could not safely check —
   name those in the report and never hand-amend one of them to `fixed`.
   Exit 4 = promote refused because the round at this head is not clean (it names no critic row or the open blockers) and wrote nothing: treat it as step 6. Any
   other non-zero (a malformed ledger row, an unresolvable `--head`, or a
   ledger write failure) is an infrastructure failure, not a
   per-finding one: STOP, report the exact stderr line, repair the cause, and
   re-run `promote` — never hand-amend anything as a workaround.
   A `still-open <id>@<sha> (unadjudicated)` line means a
   finding row with no effective verdict after applying amendments — nobody
   dispositioned it at all. A
   finding fixed within THIS round must be amended `fixed` at step 4.5,
   naming the fixing sha, never left with no verdict for `promote` to find
   later. The summary line is not evidence the ledger is clean until every
   row prints as `promoted` or `skip-terminal`.

   **The PR body has three format rules.** Each `## Ticket coverage` line reads `- <ask>: done` or `- <ask>: deferred -> <KEY>`.
   `Remaining:` is a line of its own, never a list line, and names plain work that is left on this ticket, without `owed ->`.
   A code change shows its proof under `## Proof`: before and after, or one sentence that names the check that fits. The pre-publish check and, on update, `worker-pr-open.sh`
   refuse a body that breaks one; after a plain `gh pr edit`, run `ready-check.sh --only 7 <pr>`.

6. If either `N > 0`, or step 4.8 reported `threads_rc != 0`, or step 3.6 reported `impacted_rc != 0`:
   - Leave the marker in place.
   - Surface the Critical / Important findings (and any unresolved-thread count, and every impacted suite still missing a verdict) to the user.
   - **Route each finding.** Fix each in-scope Critical or Important finding, and each finding in the version's priority pool, in this PR and run it through a round. Defer a genuinely out-of-scope Critical or Important finding only through step 4.5, with its ticket, `fu_class`, and finding reason. After the round cap, fix Critical and escape-class Important findings; defer classified-hardening Important findings and suggestions/nits only through the cap disposition, with the required ticket and reason. Every suggestion/nit still needs an explicit fixed, deferred, or disproved disposition. A change that does land clears on a signed judge GO at its exact head (`review-round.sh judge-go`, step 3.0), never on a new full round.
   - **A Suggestions-only round closes at round 1.** When step 3.0 printed a round below the cap (a full, increment or free round) and every open finding at this head is a Suggestion or nit (no Critical or Important left open; an Important tagged `[pre-existing]` by `critic-pre-existing-tag.py` and given its own fu_class counts as closeable, `defer` deferring it by an amend row, see step 4.5), leave those Suggestion/nit rows unamended in step 4.5 and run step 4.9's `review-round.sh defer` instead of another round. Run defer at the reviewed tip to close eligible polish Suggestions and nits from earlier ancestor rounds too, including when the tip has no findings. Each earlier row is recorded at its own head without a follow-up ticket. The default for a Suggestion is defer: fix one in this PR only inside a commit the round already needs for a Critical or Important. `defer` files no ticket for a polish Suggestion (decisions 746 and 762): it amends the row `deferred` with no ticket, so the marker clears. The ledger row is the whole record: no comment and no PR-body list. A finding that blocks the acceptance criteria or Definition of Done is never a Suggestion (step 3, Decision 2099). An explicit `--defer-to <ticket>` attaches pending findings at the requested head to that existing ticket and files nothing. Only a hardening row (with `--fu-override`) is filed, as ONE batch follow-up ticket per branch (`Review follow-ups for <branch>`, parented to the PR title's key, else the first `[KEY-n]` in the branch's commit subjects), remembers its key in `<git-common-dir>/cr-review-rounds/<branch>.deferred-to` for every later early close on the branch (a round-1 `start` removes it, `cr-reset.sh` moves it aside; a later close adds its findings to that ticket as a comment, and a failed comment exits 6 with the marker kept, so rerun the same `defer` to retry it), defers each ticketed finding to it and clears the marker. It does this only when the change touches no pattern in the default branch's `scripts/ci/ci-trust-paths.txt` (the `trust_path_check` merge-on-green runs): the branch's one open PR, headed at this head, or, when gh finds no PR or several, or fails, the branch's `<default>...<head>` diff (the local-git mode). On a trust-path change, or on any trust-path refusal it exits 2 and the round-4 cap stays in force: fix the Suggestions in a round as before. An open Critical or Important still exits 4, as at every round.
   - Instruct: address the findings, commit fixes, resolve the addressed PR threads, then re-run `/pr-check`. Fix the whole round in ONE commit and ONE push (never a WIP push), and make any PR title/body/`## Ticket coverage` edit in that same step, not after CI is green: every push re-runs CI and an edit re-queues every check that reads the PR title or body. (A new commit invalidates the SHA in the marker too, but the marker is still present until `/pr-check` clears it.)

6.5. **Critic-score footer (append after the gate decision in steps 5/6).** Emit a per-model verdict tally for this run plus the cumulative agreed% from the ledger:
   ```bash
   bash "<himmel_dir>/scripts/cr/cr-scores.sh"
   ```
   For any critic slug that appeared in the panel registry but whose
   `panel-availability:` line was `unavailable` (or absent entirely), append an
   **"absent this run"** note next to that model's row so the operator can see
   transient drop-outs. If the ledger has no records yet (first run),
   `cr-scores.sh` prints `no critic scores recorded yet` — emit that verbatim
   rather than suppressing it.
