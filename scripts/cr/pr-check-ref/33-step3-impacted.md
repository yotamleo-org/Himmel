# /pr-check reference: step 3.6: impacted suites

   **Step 3.6 — Impacted suites: one verdict per suite (runs in BOTH lanes — the docs-audit lane of step 2.5 skips step 3 but not this).** PR #2261 changed `scripts/machine-setup/uninstall-plugins.sh` and merged with `scripts/test-uninstall.sh` — the suite one directory up that drives it end to end — never run: the implementor swept the owning directory, this command certified, and nothing computed *which suites reference what the PR changed*. This step is that computation. It is a gate, not advice: a missing verdict makes the row NOT clean.

   `<base>` is step 3.0's `<db_sha>` (carried forward like `<head>`; the script takes the merge-base itself). In the docs-audit lane there is no step 3.0, so the docs-audit base is the PR's base branch as `origin/<base-branch>`, where `<base-branch>` is step 0's `base=` value (never step 0's `branch=`, the head branch: `origin/<head branch>..<head>` is empty once the branch is pushed and the step would pass vacuously) — `origin/main` for himmel. Both halves are 40-hex / a fixed literal, so the range `<base>..<head>` stays unquoted (see the quoting rules above).

   In every command of this step that runs `impacted-suites.sh`, `<himmel_dir>` is the `HIMMEL_REPO` path, not step 0's value. Two exceptions, where it is step 0's value: the PR changes `scripts/cr/impacted-suites.sh` or `scripts/lib/review-default-base.sh`, or those two files in the `HIMMEL_REPO` checkout differ from the ones at `origin/<base>` as last fetched (updating the checkout saves a second run). `pr-check-collect.sh` and `pr-check-finish.sh` choose by the same rule (`scripts/cr/suite-list-dir.sh`), so when neither exception applies, one fast-local run counts for them and for `pr-check-prepublish.sh check`.

   ```bash
   bash "<himmel_dir>/scripts/cr/impacted-suites.sh" <base>..<head>
   ```

   It prints every test suite (`**/test-*.sh`, `*.test.mjs`, `*.test.js`, `*.test.ts`) whose text references the basename of a file this PR changed — or, for a slash command or skill, `/<name>` — plus every suite the PR itself changed, one repo-relative path per line. **Print that list in your report row as `impacted suites (N): <paths>`.** An unresolvable range exits 2: treat that as BLOCKED for the whole step, never as an empty list. Then give EACH listed suite one verdict. Print the split first, it is computed, not judged: `bash "<himmel_dir>/scripts/cr/impacted-suites.sh" --plan <base>..<head>`. Each line is `LOCAL <path> (<reason>)`, `LOCAL-FAST <path> (<reason>)`, or `CI <path>`.

   **Run the fast-local class first**, on a clean worktree at the named head. These are unchanged, CI-selected hermetic shell suites measured at 15 seconds or less at the merge-base. The runner continues after a red and records outcomes for that head and tree. CI still runs its required suites. The plan's `to CI` count includes ordinary impacted suites routed `LOCAL-FAST`; its separate `fast-local` count can be larger when CI selects the full corpus.

   ```bash
   bash "<himmel_dir>/scripts/cr/impacted-suites.sh" --fast-local <base>..<head>
   ```

   Use its summary for verdicts: a recorded `pass` accepts `= PASS`; `timeout`, `flaky`, `skip`, `pre-existing-base-fail` and budget/lock/deadline `unrun` rows defer to `= CI`. Fix a confirmed red and rerun. An invalid or stale record cannot support a PASS. Fast-local records are discovery-grade, not CI proof. In the shadow phase a missing or red record warns on `= CI`; in enforce it refuses. Only a chief-ruled SKIP is accepted for a fast-local suite.

   A `LOCAL` line is one of: a suite the PR changed (`changed: failing-first proof required`: run it red before the change and green after, and show both; the plan only prints this instruction, no gate checks it); a suite CI does not run (the reason is `suite-coverage.sh`'s own words, e.g. `not run in CI (SKIP_LIST)`); a JS/TS suite (`*.test.mjs` / `.js` / `.ts`) CI does not run: `CI has no runner for it` (the local-only table below names its command), `CI skips it (<why>)`, or `the node_suites gate is off for this diff` (a vitest suite whose node-suites job the diff's `scripts/ci/pr-plan.sh` skips). **Run locally**, FOREGROUND and scoped: the `LOCAL` lines of the plan; the RED rows of the item built; every suite the PR itself adds or changes; every non-fast suite `--check` refuses `= CI` for; and every suite on the brief's `Local suites:` line (the worker copies each into the PR body as `Local suites: <path>`, one path per line). Shell suites run as `bash scripts/quiet-run.sh <label> -- bash <suite>`; `*.test.mjs` / `.js` / `.ts` suites run through the command `impacted-suites.sh --runner <path>` prints (never guess `bun test` — a node:test suite can pass under `node --test` and fail under `bun test` on an unrelated bun quirk). **Hand on to CI** the remaining `CI` lines: write `SUITE <path> = CI`. With `HIMMEL_SUITES_LOCAL=1` in the session's environment `--check` refuses every `= CI`, so every impacted suite runs locally (all of them in one go with `scripts/ci/run-shell-tests.sh --impacted <base>..<head>`, wrapped the same way; it only reaches suites under its scan root and names the rest).

   **Local-only suites.** A JS/TS suite `--runner` does not map runs in no CI job, so it is always a `LOCAL` line. Run it with this table's command; `<install>` is the frozen install `impacted-suites.sh` uses for the package (`npm ci --no-audit --no-fund --ignore-scripts` with a `package-lock.json`, `bun install --frozen-lockfile --ignore-scripts` with a `bun.lock`). A suite that cannot pass on the station is `SUITE <p> = BLOCKED <denial>`, then the chief's ruled SKIP.

   | Suites | Local command |
   |---|---|
   | `marketplace/plugins/claude-hud/tests/` | in `marketplace/plugins/claude-hud`: `<install>`, `npm run build`, then `node --test tests/<file>` |
   | `marketplace/plugins/pstack/skills/statechart/scripts/test/` | in `marketplace/plugins/pstack/skills/statechart/scripts`: `<install>`, then `node --disable-warning=ExperimentalWarning --test test/<file>` |
   | `scripts/api-lane/*.test.mjs`, `scripts/graphify/semantic-batch.test.mjs` | `node --test <path>` |
   | `scripts/alibaba/create-monitoring-key.test.ts`, `scripts/handover/chief-kit/critic-policy.test.ts` | `bun test <path>` |

   Record exactly one verdict line each:

   - `SUITE <path> = PASS` — it ran and passed; for `LOCAL-FAST`, the standing record must say `pass`. A suite that FAILED is a finding, not a verdict: fix it (or the code) and re-run; do not record it as anything else.
   - `SUITE <path> = CI` — CI runs it; a fast-local deferral also uses this verdict. `--check` accepts it for a suite the PR did not change or add, never under `HIMMEL_SUITES_LOCAL=1`: a `test-*.sh` that `scripts/handover/suite-coverage.sh` says runs in PR CI, or a JS/TS suite `--runner` maps that is not on the CI-skips list and, for a vitest suite, whose `node_suites` gate the diff's `pr-plan.sh` turns on; a refused one prints `CI NOT ACCEPTED <path> (<reason>)`, counts as no verdict, and must run locally. ready-check item 19 ("suite evidence") then needs that suite's exact `ran 0 <path>` line in a manifest of the CI run at the head: a shard manifest for a `test-*.sh`, a `js-suite-manifest-*` artifact for a JS/TS suite.
   - `SUITE <path> = SKIP <reason>` — it was not run, and the reason names WHY it does not apply to this diff (a host that lacks the tool, a suite that cannot exercise the changed lines). For `LOCAL-FAST` only the ruled form below is accepted. A bare `SKIP` is not a verdict, and a SKIP is no suite evidence at ready-check item 19 unless the chief ruled it (below).
   - `SUITE <path> = BLOCKED <denial>` — it could not be run, and the denial quotes the refusal (a hook/permission text, a lock wait that expired). Route the BLOCKED to your chief/operator; it is not clean either, only *accounted for*: `--check` exits 3 on it, so the row stays open until the chief/operator rules: re-run the suite, or, for a suite nobody can run (a tool missing on both the CI runner and the station, a `quarantine` suite, no VM route), re-record it in exactly this shape:

     ```text
     SUITE <path> = SKIP ruled <chief-session> <reason>
     ```

     `<chief-session>` is the ruling chief's session name; it must contain `chief` and only `[A-Za-z0-9._-]` (the checker records anything else as a bare SKIP, which is no evidence). ready-check item 19 accepts a ruled SKIP and names each one in its PASS line, so the chief sees it again at GO (a hand GO only: `auto-go.sh` does not stop on a ruled SKIP); it never counts as CI or local evidence. Any other SKIP is still no evidence.

   Then submit them. Write `<path>` and the reason as printed, one line per suite, to a scratch file via the Write tool. **Keep the `<himmel_dir>` anchor spelling exactly as shown below, never a bare relative `bash scripts/cr/impacted-suites.sh`.** The sanctioned shape is `--from-file <path>`: a single literal token naming a scratch file, with no shell metacharacters, quotes, glob or whitespace, and `--check` is required alongside it (why no heredoc or `<` redirect: `scripts/cr/write-verdicts.sh:27-34`; `impacted-suites.sh` refuses `--from-file` without `--check`):

   ```bash
   bash "<himmel_dir>/scripts/cr/impacted-suites.sh" --check <base>..<head> --from-file <scratch-path>
   ```
   with `<scratch-path>` containing lines of the form:
   ```text
   SUITE <path> = PASS
   SUITE <path> = CI
   SUITE <path> = SKIP <reason>
   ```

   **Record the verdicts on every PR** (spec 2.2; `outside-pr: yes` or not) with `--record`, naming the PR's head branch (`headRefName`) and head. This is the DEFAULT shape of the fence; the bare fence above only previews. Ready-check item 19 reads this row as the local proof, so a PR without it has none:
   ```bash
   bash "<himmel_dir>/scripts/cr/impacted-suites.sh" --check <base>..<head> --from-file <scratch-path> --record --branch '<headRefName>' --head <head>
   ```
   `--record` appends one `impacted` row (its exit code and its SKIP count) to the CR ledger and keeps `--check`'s exit code. A failed append exits 4. Ready-check item 16f passes an outside PR only when the newest such row at its head reads exit 0 with no SKIP. When the diff touches the blast scope (`scripts/cr/blast-scope.cjs`), item 16g also needs a `blast` row at that head. Record it with the same branch, run from wherever you review it, the primary checkout included:
   ```bash
   bash "<himmel_dir>/scripts/cr/ledger-append.sh" blast --branch '<headRefName>' --head <head> --duration-secs <s>
   ```

   Carry forward `impacted_rc` (the fence's exit code) and its `impacted-suites: N impacted, M without a verdict` line. `impacted_rc = 0` means every impacted suite has a verdict (or none is impacted); `impacted_rc = 1` names each unverdicted suite on stderr and the row is NOT clean; `impacted_rc = 2` is an unresolvable range or a failed search — fix it, do not proceed as if the list were empty; `impacted_rc = 3` means every suite has a verdict but at least one is BLOCKED (accounted for, NOT clean). Steps 4.9, 5 and 6 read `impacted_rc`.
