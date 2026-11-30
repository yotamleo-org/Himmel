# HIMMEL-9597 plan: ceilings ledger replaces in-code ponytail markers

**Spec:** `specs/designs/HIMMEL-9597-ponytail-to-ledger.md` (r4, after critic r3 and the round-4 fix; every plan finding P3-1 to P3-9 and P4-1 to P4-9 has a disposition under "Critic round 3" and "Critic round 4" at the end). **Base:** main `657c054e6` (7c48e007e at r4: 1167 tokens in 546 files; recomputed at dispatch). **Estimate:** `specs/designs/HIMMEL-9597-ponytail-to-ledger.estimate.json` (XL to XL, sigma 0.85; 2 PRs, 3 if a file is held). **Decision 826:** the number of files or markers per PR is not a constraint.

## Global Constraints

- Order: PR A (readers) merges first. PR B (gate, rule line, producers retired, every unheld marker removed) is dispatched after A merges and A's DoD 5 line is in A's Results (the only check of the ancestry gate against real `comm` values; CI uses stubs), and runs in two phases (Task 2). PR C exists only if B leaves a `scripts/ledger/held-paths.txt`, and it is dispatched once every holder it lists has merged or closed, or on the dated deadline beside its entry.
- The work splits only on these constraints (spec "The PRs and what splits them"):
  - (a) Single writer. A file in the held set `scripts/handover/chief-kit/next-dispatchable.sh` collision-checks against (live workers' Writes, its `--held` list, open PR diffs; a dispatched-but-unopened brief's Writes go on `--held`, today HIMMEL-9567 PR1, spec Migration step 1) is out of B. A holder that merges while B is open is merged forward and its files join B. What is still held when B is ready goes to C. Never deferred to C: `scripts/lint/ticket-refs.awk`, `scripts/lint/check-history-comments.sh`, `scripts/lint/ticket-ref-allow.tsv`, `CLAUDE.md`, `AGENTS.md`; B waits for them. The script never prints the held set, so the chief reads the three sources by hand (live workers' `Writes:` lines, `gh api --paginate` over each open PR's files, the `--held` file).
  - (b) Hook integrity. A, B, and C when it holds a pinned file, are dispatched with `hook: true` in the chief's workers file, so `scripts/handover/chief-kit/gen-briefs.py:1235` writes `export HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1`. PIN_DIRS: `scripts/hooks`, `scripts/guardrails`, `scripts/lib`, `scripts/handover`, `marketplace/plugins/himmel-ops/hooks`, `marketplace/plugins/himmel-bus/lib`.
  - (c) Trust path. A, B, and C when it holds a trust file, run under core bypass O-v1.1.3-0335 with an adversarial trust judge and a trust-reviewed GO.
- Commits carry `[HIMMEL-9597]`; first-commit trailers `Platforms tested: linux` and `Security reviewed: manual — <what>`. Only the last PR, B or C, is marked completes-ticket: yes; A is no, and B is no when it leaves `held-paths.txt`.
- No line B adds carries the token with its colon: rule, policy, alias and refusal text say "a ponytail marker", and every new or edited file (suites, `scripts/one-shot/harvest-ceilings.py`, `scripts/ledger/test-no-markers.sh`, the `prune-history.sh` edit) builds it at runtime (`p=pony; "${p}tail:"`), because pre-commit runs the working-tree classifier.
- Every suite that runs the ledger scripts, directly or through `write-verdict.sh`, `judge-call.sh` or `panel-first-pass.sh`, sets `HIMMEL_CEILINGS_LEDGER` inside its own work dir (a fixture, or a missing path) and asserts it, so a station run never reads the real ledger.
- Ledger row text never goes into a prompt for a non-Claude model, a GitHub reply, a VERDICT reason, a PR body or `file-deferred-issues.sh` input; cite row ids.
- New suites need no row in `scripts/ci/suite-tiers.tsv` or `suite-durations.tsv`.

## Review Focus

- I1 → `scripts/lint/test-check-history-comments.sh`: an added token is refused in a code file, a Markdown file, a YAML file, a Python docstring line, a JSDoc ` * ` line and a JSON string value, in lower case and in an upper or mixed case spelling. It is accepted under a K2 fixture path, and a deleted marker line is never refused.
- I2 → `scripts/ledger/test-ceilings-ledger.sh`: each refusal fires (tab in field, missing anchor, missing file, empty trigger on `open`, bad state, closing state without note, `import --pr` missing). 8 concurrent `add` calls yield 8 distinct ids and 8 whole rows. `import` twice with the same draft appends once and reports `skipped`.
- I3 → `scripts/ledger/test-ceilings-ledger.sh`: the file's bytes before a `set` or `import` are a prefix of the bytes after it; the reader shows the newest state.
- I4 → `scripts/cr/test-panel-first-pass.sh`: one `CEILINGS:` header on stderr in the rows, none, withheld and not-read cases, on every exit-0 path (panel success, panel fail-open, `CR_PROFILE=none`, `git diff` failed, empty diff). No header on exits 2, 3, 5 (the authorization refusal and the unreadable delta diff), 8 (the round cap and the FULL-delta takeover), 9 and a pre-round 7. With `HIMMEL_REPO` at a fixture anchor, the anchor's lookup runs, not the reviewed tree's. Stdout is byte-equal to the run without a ledger. The rows case runs under the claude-named stub chain (Task 1 step 1).
- I5 → `scripts/handover/chief-kit/test-write-verdict.sh`:
  - a `--pr` verdict, GO and NO-GO, is written with the writer-computed header and row ids above the evidence (no ceiling text), whatever the evidence says, also under a claudex env (`--ids` is ungated);
  - a typed `CEILINGS:` block whose row count differs from the computed one exits 2 and writes nothing; a typed `withheld` block is not compared;
  - a `--delta-noop` record is written with no lookup;
  - a `--repo` verdict, and a writer copied into a fixture tree with no `scripts/ledger/`, are written with `CEILINGS: not read (…)`.
  - `scripts/api-lane/judge-call.test.mjs` (run with `node --test`, not `bash`): the question sent for a PR touching a ledgered fixture file carries the row id under the claude-named stub chain and `withheld` under a claudex env.
  - `scripts/handover/chief-kit/test-auto-go.sh` and `scripts/api-lane/judge-call.test.mjs` stay green: the `--delta-noop` GO still records; an API-lane verdict is `RECORDED`.
  - `scripts/handover/chief-kit/test-gen-judge-brief.sh`: rows, none and not-read items; no item when the spec has no `pr`.
  - The agent-body step needs no suite of its own: the writer, not the judge, guarantees the record carries the lookup.
- I6 → `scripts/ledger/test-ceilings-ledger.sh` gate rows:
  - native Claude env (`CLAUDECODE=1`, no `ANTHROPIC_BASE_URL`, no `ANTHROPIC_MODEL`) shows rows;
  - `ANTHROPIC_MODEL=claude-opus-5-5` shows rows;
  - claudex env (`ANTHROPIC_BASE_URL=http://127.0.0.1:8317`, `ANTHROPIC_MODEL=gpt-6.1-sol`) is withheld;
  - Codex-CLI env (`CLAUDECODE` unset) is withheld;
  - empty env is withheld;
  - the inherited marker: `CLAUDECODE=1`, no `ANTHROPIC_*`, the reader run under a stub process whose `comm` is `codex` (also `copilot`, `agy`, `hermes`) is withheld; under a stub named `claude` it shows rows; `CLAUDE_PID` set to a pid that is not an ancestor withholds; a chain that matches neither name withholds;
  - `--ids` under a claudex env prints ids, files and anchors and no ceiling, trigger or note text;
  - the bucket key: a fixture handover root holding a ledger for `himmel`, `HIMMEL_CEILINGS_LEDGER` and `HIMMEL_BUCKET_DIR` unset, cwd in an adopter fixture repo: `not read (no ledger for <repo>)`;
  - in `scripts/cr/test-panel-first-pass.sh`, the stub `critic-panel.sh` logs its stdin and argv; neither contains the fixture row's ceiling text.
- Cap rows → `scripts/ledger/test-ceilings-ledger.sh`: a 1200-character `add` is refused; a 1200-character row with a `migration:` note imports, and the reader shows it cut under 400 characters; 25 matching rows print 20 lines and a `+5 more: ceiling-lookup.sh --range <same>` line under a header counting 25.
- I7 → `scripts/ledger/test-ceilings-ledger.sh`: lookup with no ledger, an unreadable ledger, a malformed row and a bad range each exit 0 with `CEILINGS: not read (`.
- I8 → `scripts/ledger/test-no-markers.sh` self-test: the default mode fails while a non-exempt, non-held file holds a token; `--removed` fails when the net removed count differs from the draft's rows and passes when equal. `scripts/one-shot/test-harvest-ceilings.sh`: `verify` fails on a deleted code line, a deleted heredoc data line that a stubbed harvest record lists, and a deleted `# shellcheck disable=` line, and passes on comment-only and trailing-comment cuts (Task 2 step 2).
- D6 → `scripts/lib/test-gap-audit.sh`: a Done-ticket row, a missing file and a stale anchor each print a `ceilings` finding.
- Author checked: the stderr placement leaves stdout parsing unchanged. The skill's call (`.agents/skills/pr-check/SKILL.md:412-427`) parses only stdout line 1 and copies stderr to the transcript.

## Task 1 — PR A: writer, reader with the Claude-only gate, /pr-check and judge wiring

**Interfaces**

```text
scripts/ledger/ceiling-add.sh add --file P --anchor A --ceiling T --trigger T [--ticket K] [--pr N] [--note T]  → prints C-nnnn; exit 0|1|2
scripts/ledger/ceiling-add.sh set --id C-nnnn --state open|lifted|obsolete|dropped --note T [--pr N]          → exit 0|1|2
scripts/ledger/ceiling-add.sh import --check DRAFT.tsv | import --pr N DRAFT.tsv                                → "import: n rows (open a, lifted b, dropped c), skipped k already in the ledger"
scripts/ledger/ceiling-lookup.sh --range BASE...HEAD | -- FILE...                                               → "CEILINGS: …" lines (rows | none | withheld | not read); always exit 0
scripts/ledger/ceiling-lookup.sh --ids (--range BASE...HEAD | -- FILE... | --all)                               → header + "<id> <file> [<anchor>] [<ticket>]" lines, no row text, no gate; always exit 0
scripts/ledger/ledger-lib.sh (sourced): ledger path (HIMMEL_CEILINGS_LEDGER, else HIMMEL_BUCKET_DIR, else go_resolve_root + go_verdict_scope of cwd [--repo]); newest row per id
env: HIMMEL_CEILINGS_LEDGER (test override), HIMMEL_BUCKET_DIR (bucket override); gate reads CLAUDECODE + the ppid chain (basename of comm; CLAUDE_PID as cross-check), ANTHROPIC_BASE_URL, ANTHROPIC_MODEL
panel-first-pass.sh: runs "$HIMMEL_REPO/scripts/ledger/ceiling-lookup.sh" (unset → "CEILINGS: not read (HIMMEL_REPO unset)")
judge-call.sh: runs "$REPO/scripts/ledger/ceiling-lookup.sh --range origin/main...$HEAD" before the API call and appends its output to the question
write-verdict.sh: a --pr verdict (GO or NO-GO, not --delta-noop) runs "$ANCHOR/scripts/ledger/ceiling-lookup.sh --ids --range origin/main...<head>" and signs the header and ids into the record; any lookup failure → "CEILINGS: not read (<reason>)", never a writer failure; a typed ^CEILINGS: block whose count differs from a computed count → exit 2, nothing written; --delta-noop exempt; --repo records "not read (no ledger for <repo>)"
```

Steps:

1. RED: add the PR A rows of the spec's RED table to the new `scripts/ledger/test-ceilings-ledger.sh` and to `scripts/cr/test-panel-first-pass.sh`, `scripts/handover/chief-kit/test-write-verdict.sh`, `scripts/handover/chief-kit/test-gen-judge-brief.sh` and `scripts/api-lane/judge-call.test.mjs`. Run each `.sh` with `bash scripts/quiet-run.sh suite -- bash <suite>` and the `.mjs` with `node --test scripts/api-lane/judge-call.test.mjs`, and paste the failures.
   - The rows cases need a `claude`-named ancestor: `CLAUDECODE=1` alone fails the gate, and under CI the chain is the runner. Each suite that needs it copies a shell to `$work/bin/claude` and runs the script under it (`"$work/bin/claude" -c '…'`), the same stub technique as the I6 rows; under CI and on the station alike, the walk then meets `claude` first.
   - `test-panel-first-pass.sh`'s fixture tree (`:89-98`) and its `HIMMEL_REPO` fixture anchor get `scripts/ledger/ceiling-lookup.sh` and `ledger-lib.sh` copied in.
2. Write `scripts/ledger/ledger-lib.sh` (ledger path through `go_resolve_root` + `go_verdict_scope` of the cwd's checkout or `--repo`, the two overrides, newest row per id) and `scripts/ledger/ceiling-add.sh`:
   - the bucket from `ledger-lib.sh`;
   - the lock: `with_lock` from `scripts/lib/prim.sh` (a `mkdir` lock is refused by `scripts/lint/shell-lint.sh` `[prim-lock]`);
   - the header created on first write;
   - the idempotency key file + anchor + sha256 of ceiling;
   - the `ceiling` caps: 300 characters for `add`, 2000 for a row whose note starts `migration: `; a multi-line block is joined with one space after its comment leaders are stripped.

   Write `scripts/ledger/ceiling-lookup.sh`: the gate first, then the read; a 20-row cap; one line per row, a ceiling cut to keep the line under 400 characters; the ungated `--ids` mode (no row text); `not read (no ledger for <repo>)` when `ledger-lib.sh` finds no file. The gate's check 1 walks the ppid chain (POSIX `ps -o ppid=,comm=`, as `scripts/lib/clear-stale-claude-marker.sh` does) and compares the basename of `comm` (macOS prints a full path): `claude` passes, `codex`, `copilot`, `agy` or `hermes` withholds, a chain that ends with neither withholds, and `CLAUDE_PID`, when set, must be an ancestor. Done-check: `test-ceilings-ledger.sh` green (I2, I3, I6 gate rows including the inherited marker, `--ids` and the bucket key, I7, the cap and 20-row rows). Re-check the process names on the station and in the VM (the spec's assumption).
3. Call the anchor's reader (`"$HIMMEL_REPO/scripts/ledger/ceiling-lookup.sh"`, `not read` when `HIMMEL_REPO` is unset) once from `scripts/cr/panel-first-pass.sh`, stderr only, at two places: inside each of the three skip branches at `:290-297` (`CR_PROFILE=none`, `git diff` failed, empty diff), and once just before `panel_ran=1` (`:464`), after the delta and scope block. Every exit before that point prints nothing: 2, 3, 5 (`:305`, `:338`, the unreadable delta at `:451`), 8 (`:347`, `:351`, the FULL-delta takeover at `:441`), 9 and a pre-round 7 (spec D4). Add the adjudication paragraph to `scripts/cr/pr-check-ref/31-step3-adjudicate.md` and `scripts/cr/pr-check-ref/48-step4.8-threads.md`. It says:
   - cite the row id only;
   - a ceiling never excuses a new defect;
   - a stale row is a finding;
   - no row text goes in any reply, VERDICT reason, PR body or `file-deferred-issues.sh` input;
   - re-run with `rtk proxy` when rows are hidden.

   Done-check: `test-panel-first-pass.sh` green (I4, I6 stub rows).
4. Judges:
   - add the first step to `.claude/agents/judge.md` and `.claude/agents/judge-ro.md`, and the same step to `docs/handover/judge-brief-template.md`, naming `<primary checkout>/scripts/ledger/ceiling-lookup.sh` (never a relative path: the judge dir is built from the PR head's `scripts/`);
   - make `scripts/api-lane/judge-call.sh` run `"$REPO/scripts/ledger/ceiling-lookup.sh" --range origin/main...$HEAD` before the API call and append its output to the question (the spec's "Recorded ceilings" wording);
   - make `scripts/handover/chief-kit/write-verdict.sh` run `"$ANCHOR/scripts/ledger/ceiling-lookup.sh" --ids --range origin/main...<head>` (`ANCHOR` at `:410`; the same range as the agent bodies) for every `--pr` verdict, GO and NO-GO, signing the header and `<id> <file> [<anchor>] [<ticket>]` lines into the record above the evidence. A missing or unrunnable lookup, a non-git cwd or an unresolved range records `CEILINGS: not read (<reason>)` and never fails the writer. It refuses (exit 2, nothing written) a typed `CEILINGS:` block whose count differs from a computed count; a header with no count (`withheld`, `not read`) is not compared, and `none` counts as 0. `--delta-noop` is exempt; a `--repo` verdict records `not read (no ledger for <repo>)`. Do this after the evidence file is read and before anything is written;
   - add the evidence item to `scripts/handover/chief-kit/gen-judge-brief.py`.

   Done-check: `test-write-verdict.sh`, `test-gen-judge-brief.sh` and `judge-call.test.mjs` green (I5). `test-auto-go.sh` and `judge-call.test.mjs`'s existing cases, which pass today, stay green (the `--delta-noop` GO records; an API-lane verdict is `RECORDED`).
5. Every suite that runs or copies the writer: enumerate with `git grep -l 'write-verdict.sh' -- '*test-*.sh' '*.test.*'` (22 files at dd618382f, among them `scripts/cr/test-pr-check-rounds.sh`, `test-verdict-go.sh`, `test-cr-disposition.sh`, `test-delta-class.sh`, `test-go.sh`, `test-grant-round.sh`, `test-verdict-retention.sh`, `test-ops-run.sh`, `test-merge-on-green.sh`). In each that calls the writer with `--pr`, export `HIMMEL_CEILINGS_LEDGER` to a missing path in its work dir; a fixture copy list that should exercise the lookup adds `scripts/ledger/`, one that does not records `not read` and must still pass. Run each one A changes, and each that calls the writer with `--pr`, locally (`node --test` for the `.mjs`); the rest are `= CI`. Then the impacted suites: `bash scripts/cr/impacted-suites.sh`, each run as `bash scripts/quiet-run.sh suite -- bash <suite>` or `= CI` per `scripts/cr/pr-check-ref/33-step3-impacted.md`.
6. Ship: /pr-check, the trust judge (`write-verdict.sh` is a trust path; `hook: true` launch), CI green, READY. After the merge, run DoD 5 and record it in the Results bullet. The proof uses a scratch ledger (`HIMMEL_CEILINGS_LEDGER` at a fixture row, after checking `scripts/claude-codex` passes the variable through), never a row in the real append-only ledger (a scratch-file row would stay `open`; if a real-ledger proof is wanted, use a real file and anchor on main and close it with `set --state obsolete` straight after):
   - a native-Claude /pr-check on a scratch branch touching a fixture-ledgered file shows the row;
   - the same run under `scripts/claude-codex` shows `withheld`;
   - the same run in a Codex session started from a Claude Bash tool shows `withheld`;
   - a `judge-call.sh` question for that PR carries the row id;
   - a `write-verdict.sh --pr` record carries the computed header and ids, and `auto-go.sh --delta-noop` and `judge-call.sh` still record.

## Task 2 — PR B: gate, rule line, producers retired, every unheld marker removed

**Interfaces**

```text
ticket-refs.awk judge(): new reason "ponytail marker" — after key_refused, before the tree/is_code/whole_file_row return; guard mode == "diff" && !whole_file_row(p); pattern [Pp][Oo][Nn][Yy][Tt][Aa][Ii][Ll]:
ticket-refs.awk mode == "exempt": paths on stdin → those under a whole-file row (test-no-markers.sh and verify call it)
check-history-comments.sh: refusal text names ceiling-add.sh and docs/internals/code-comments.md
scripts/lib/gap-audit.sh: _ga_check_ceilings replaces _ga_check_ponytail; reads `ceiling-lookup.sh --ids --all`, never the TSV; finding key "ceilings"; flags Done-ticket rows, missing file, stale anchor; prints id, file, anchor only
scripts/cr/residue-scan.sh: waiver list = residue-keep: only
scripts/jira/src/release/engine.ts: DISPOSITION accepts ceiling; ponytail kept as alias (no colon)
scripts/cr/known-findings.sh: class PONYTAIL → DEFERRED
scripts/eval/lane-quality/prune-history.sh: marker exemption kept, token built at runtime
scripts/one-shot/harvest-ceilings.py harvest PATH... [--carry OLD.tsv] → draft TSV (spec D1 columns minus id/date/pr, state open; a code-or-data hit pre-set dropped "not a marker"; --carry keeps state and note of a row matching file + anchor + sha256 of ceiling) + bare-"ponytail" back-reference list + not-a-marker list
scripts/one-shot/harvest-ceilings.py strip PATH...    → deletes harvested #-and-// blocks (a block ends before a directive line; trailing: comment only); refuses a token inside a quoted string or heredoc body and lists it; per-file syntax check incl. python/node heredocs; exit 1 naming any file that no longer parses
scripts/one-shot/harvest-ceilings.py verify BASE      → exit 1 unless, for every changed file outside the named list (D5 gate files, D7 sites, new files, hand-removed forms, any type other than .sh/.bash/.py), shfmt -mn (.sh) or the comment-free token stream (.py) is equal at BASE and HEAD, and no deleted line anywhere is a directive comment; prints the named list and one result line
scripts/ledger/test-no-markers.sh [--removed BASE --draft DRAFT]   → default skips whole-file allow rows and held-paths.txt entries
scripts/ledger/held-paths.txt: one repo-relative path per line with "# PR <n>"; written only when files are still held at READY
```

Steps:

1. Scope and phases (chief). B is one PR in two phases (spec Migration step 1):
   - **Phase 1, a narrow hold.** The brief's `Writes:` line names, as concrete files, everything phase 1 edits: the new files, the D5 gate files, the D6 files and the free D7 sites, so no other worker is dispatched onto them; no strip-set file is on it. The worker builds the harvester, `test-no-markers.sh`, the gate and the D7 sites, and harvests and triages into the draft at a pinned sha.
   - **Phase 2, held, a window of hours (estimate 3 to 6, corrected from the first run).** The chief writes B's concrete file list (`git grep -il` at the tip with the token built at runtime, minus the held set read by hand from the three sources in Global Constraint (a)) to `--held` and as B's `Writes:` line: concrete files, never a directory, which would block the fleet. If the operator rules Q5 yes, the chief pauses merges of PRs touching those files for the window. The worker re-harvests at the tip with `harvest … --carry <phase-1 draft>`: a matching row keeps its triage, and a new or changed block defaults to `open`.
   B's scope is every file carrying the token outside a whole-file allow row and outside the held set; the gate and rule files are never held out (B waits for them).
2. RED: these rows fail on main; paste the failures.
   - the PR B rows of the spec's RED table in `scripts/lint/test-check-history-comments.sh`: code, Markdown, YAML, docstring, JSDoc, JSON string, K2 path and deleted line, with the token built at runtime;
   - `scripts/lib/test-gap-audit.sh`, including the missing-file and stale-anchor rows;
   - `scripts/cr/test-residue-scan.sh`;
   - `scripts/jira/src/release/engine.test.ts`;
   - the new `scripts/ledger/test-no-markers.sh` and its self-test;
   - the new `scripts/one-shot/test-harvest-ceilings.sh`:
     - `verify` fails on a fixture diff that also deleted a code line, on a deleted heredoc data line that a stubbed harvest record lists, and on a deleted `# shellcheck disable=` line; it passes when only comment lines and a trailing-comment cut changed;
     - `strip` leaves a token inside a quoted string or heredoc body and lists it;
     - `harvest` gives one row per form (`#`, `//`, JSDoc, docstring, JSON string, Markdown); stops a block before a directive line (the `scripts/cr/review-round.sh:717-720` shape); gives a file-header block and a Markdown line a non-empty anchor that `import --check` accepts; pre-sets a code-or-data hit to `dropped` ("not a marker"); lists a bare back-reference;
     - `harvest --carry`: a triaged row is kept, a changed block resets to `open`, a new block is added as `open`.
3. Gate and rule:
   - add the reason to `scripts/lint/ticket-refs.awk` at the stated position, and the refusal text to `scripts/lint/check-history-comments.sh`;
   - replace the CLAUDE.md honesty line (spec D7 wording, no colon-form token), regenerate `AGENTS.md`, and update `docs/internals/claude-md-detail.md`;
   - create `docs/internals/code-comments.md` from the "Code comments" section plus a "Ceilings" section, and delete `docs/internals/ponytail-convention.md`;
   - point `check-history-comments.sh:93` at the new doc;
   - re-point `site/astro.config.mjs:190`, `site/allowlist.txt:60`, `scripts/eval/qmd-quality/golden/himmel.jsonl:194` and `scripts/eval/retrieval-eval/questions.jsonl:13`;
   - re-word `.coderabbit.yaml:89` and `:262-266` (spec D7).

   Done-check: `test-check-history-comments.sh` green (I1); `git grep -n ponytail-convention` returns no live pointer.
4. Producers and consumers retired: the five code interfaces above. Update `scripts/cr/test-known-findings.sh:514`, the expected outcome for `scripts/cr/testdata/residue-scan/waived.diff`, the `prune-history.sh` suite, and `scripts/eval/lane-quality/test-lane-quality.sh:684,693` (a `printf` that writes a marker line as data: build the token at runtime). Prose, at every spec D7 site:
   - minerva `SKILL.md:250`, `panel-charter.md:18`, `plan-charter.md:13`;
   - `docs/handover/worker-brief-template.md:135,396`;
   - `.claude/skills/test-audit/SKILL.md:61`, `.claude/agents/comment-sicko.md:33`, `.claude/skills/no-comments/SKILL.md:20`;
   - `docs/glossary.md:399-406`, `docs/evals/review-panel.md:159`;
   - `docs/handover/chief-sections/waiter.md:163`, `telegram-files.md:67`;
   - the himmel-update, himmel-update-all and cr-learnings-refresh commands in `.claude/commands/` and both `marketplace/plugins/himmel-ops/commands/` copies, diffed equal after;
   - `scripts/docs/test-docs-dropped-terms.sh:158`.

   Done-check: the gap-audit, residue-scan, engine, known-findings and prune-history suites are green.
5. Harvest every scoped path into one draft, `<bucket>/specs/ledgers/drafts/HIMMEL-9597-B.tsv`. Triage by exception: rows stay `open`, and change to `lifted` (what fixed it) or `dropped` (pointer-only, duplicate, convention text retired, Q3 docs prose) only when sure; code-or-data hits arrive pre-set to `dropped` ("not a marker"), and the worker rebuilds the token at runtime at each of those sites. Every note starts `migration: `. `ceiling-add.sh import --check <draft>` passes. A migration row's `ceiling` is the block with comment leaders stripped and lines joined by one space, up to 2000 characters (294 of 973 blocks exceed 300; those are not shortened by hand).
6. Remove:
   - run `harvest-ceilings.py strip` on the scoped paths (it leaves tokens in quoted strings and heredoc bodies for hand work);
   - remove the docstring, JSDoc, JSON-string and Markdown forms and the listed data hits by hand;
   - rewrite each listed back-reference to the row's anchor, or delete it;
   - tests that pinned a marker now name the row id.

   Done-check: `strip` exits 0 (every changed file parses, python/node heredocs compile); `test-no-markers.sh` green; `harvest-ceilings.py verify origin/main` exits 0 and prints the named list.
7. Before READY: merge forward from main, take the files of any holder that merged since dispatch (harvest, triage, strip them too), and re-run `test-no-markers.sh --removed origin/main --draft <draft>` and `harvest-ceilings.py verify origin/main` green after the last merge-forward. Write `scripts/ledger/held-paths.txt` only if files are still held, and set completes-ticket accordingly.
8. Impacted suites (`scripts/cr/impacted-suites.sh`) run, or `= CI` per the 33-step3 rule; comment-only removals still run the suites of every changed file.
9. Ship. The PR body carries the token count removed, the `--removed` line, the `verify` result line, the held files left for C (paths only) and the draft's bucket path, with no row text. /pr-check runs (a branch review truncates past 204,800 bytes without aborting, so `verify` and the judge carry the diff, not the critics), then the trust judge, which reads the draft by path, checks every `lifted` and `dropped` row against the code, and reads the named list `verify` printed; `hook: true` launch. Then CI green and READY. After the merge:
   - run `ceiling-add.sh import --pr <n> <draft>` and paste the `import:` line;
   - list the open PRs whose diff adds the token (built at runtime) and ask each to merge forward so its CI re-runs against the new gate;
   - a red `test-no-markers.sh` on main is owned by the chief's next worker: remove the marker and record a row with `ceiling-add.sh add`;
   - if B is the last PR, move `specs/decisions/ponytail-debt.md` to `archive/` in the bucket.

## Task 3 — PR C (only if `held-paths.txt` exists after B)

Dispatched once every holder listed in `held-paths.txt` has merged or been closed, or on the dated deadline beside its entry (`# PR <n>, take by <date>`), after which the chief takes the files. Its scope is exactly those files, plus any D7 site that was held. It uses `hook: true` and the trust judge when a file needs them (Global Constraints (b) and (c)).

**Interfaces:** none new; it uses Task 2's `harvest`, `strip` and `verify`, `test-no-markers.sh --removed` and `held-paths.txt`.

1. RED: on a branch that deletes `held-paths.txt`, `test-no-markers.sh` fails naming the held files.
2. Run Task 2 steps 5 to 8 on those files (harvest into `drafts/HIMMEL-9597-C.tsv`, triage, strip and hand removal, merge forward, impacted suites), and delete `scripts/ledger/held-paths.txt`.
3. Done-check: `test-no-markers.sh` green; `--removed origin/main --draft <C draft>` green; `harvest-ceilings.py verify origin/main` exits 0 after the last merge-forward.
4. Ship as Task 2 step 9, marked completes-ticket: yes. After the merge, import the draft and move `specs/decisions/ponytail-debt.md` to `archive/`.

## Verification at the end

- `git grep -il 'ponytail:'` on main lists only files under a whole-file allow row of `scripts/lint/ticket-ref-allow.tsv` (18 files at 657c054e6), and `test-no-markers.sh` passes with no `held-paths.txt`.
- The B line (and the C line, if C was owed) of `--removed` is in each PR body, and each `import:` line is in the worker's Results. Each `lifted` and `dropped` row has a note.
- DoD 5 (spec): a native-Claude /pr-check shows the row from a scratch ledger; claudex and a Codex session started from Claude show `withheld`; a `write-verdict.sh --pr` record carries the computed header and ids; `auto-go.sh --delta-noop` and `judge-call.sh` still record.

## Critic round 3 (VC-c9597-r3; 9 findings, 5 major; dispositions in r4)

| finding | disposition |
|---|---|
| P3-1 (major) refusal breaks `auto-go.sh`, `judge-call.sh`, `--repo` | fixed: Task 1 step 4 (the writer runs the lookup itself, `--delta-noop` exempt, `--repo` records `not read`, the agent bodies and template name the primary-checkout path), RED rows for `test-auto-go.sh`, the `judge-call.sh` suite and a `--repo` verdict (Review Focus I5) |
| P3-2 (major) I6 rows miss the inherited marker | fixed: Task 1 step 2 (ancestry walk, `CLAUDE_PID` cross-check) and the inherited-marker gate rows in Review Focus I6 |
| P3-3 (major) Task 2 never says what B holds or for how long | fixed: Task 2 step 1 (two phases, concrete `Writes:` at phase 2, a labelled 3 to 6 hour estimate, Q5 in the spec) |
| P3-4 (major) `import --check` fails on about 294 rows | fixed: Task 1 step 2 (cap 300 for `add`, 2000 for a migration row, join rule), cap rows in Review Focus, Task 2 step 5 |
| P3-5 (major) nothing proves only comments went | fixed: `verify` in the Task 2 interfaces, steps 6, 7 and 9, its own RED rows in step 2 |
| P3-6 (minor) markers can land after B's last merge-forward | fixed: Task 2 step 9 (list the open PRs adding the token; owner of a red `test-no-markers.sh` on main) |
| P3-7 (minor) C can stay owed; a held gate file | fixed: Task 3 trigger (merged or closed, dated deadline); Global Constraint (a) names the five files never left to C |
| P3-8 (minor) runtime-token rule too narrow; `strip` treats data as comments | fixed: Global Constraints ("every line B adds"), `strip` refuses quoted-string and heredoc hits, Task 2 step 4 names `test-lane-quality.sh` |
| P3-9 (minor) I4 rows and the DoD 5 proof | fixed: Task 1 step 3 (two print places), Review Focus I4 (every exit-0 run; none on 2, 3, 5, 8, 9 and a pre-round 7), Task 1 step 6 (scratch ledger, or a real row closed `obsolete`) |

The plan critic's "checked and sound" items stand unchanged.

## Critic round 4 (decision 848; first pass 9 findings, 6 major; fixed once, then one last pass)

| finding | disposition |
|---|---|
| P4-1 (major) the header's call site contradicts I4 | fixed: Task 1 step 3 (three skip branches plus once before `panel_ran=1`), Review Focus I4 (exits 5 and 8 after the round start, `git diff` failed) |
| P4-2 (major) the writer's lookup has no base, path or failure mode | fixed: Task 1 Interfaces and step 4 (`$ANCHOR/scripts/ledger/ceiling-lookup.sh --ids --range origin/main...<head>`, `not read` on every failure, GO and NO-GO), Review Focus I5 rows |
| P4-3 (major) about ten more suites run or copy the writer | fixed: Task 1 step 5 (enumerate with `git grep`, the ledger override in each, fixture copy lists, `node --test` for the `.mjs`); Global Constraints widened to suites that reach the scripts indirectly |
| P4-4 (major) the rows cases need a `claude`-named ancestor | fixed: Task 1 step 1 (stub chain), step 2 (basename of `comm`), the panel fixture tree copies the lookup; the writer's `--ids` is ungated, so I5 needs no stub |
| P4-5 (major) `harvest` untested; `verify` shares the extractor | fixed: Task 2 Interfaces (`verify` compares `shfmt -mn` and the Python token stream, refuses deleted directive lines; a block ends before a directive line) and step 2 rows; Review Focus I8 names `test-harvest-ceilings.sh`; the convergence argument is in spec D8 |
| P4-6 (major) no phase-1 to phase-2 carry-over | fixed: `harvest --carry` (Task 2 Interfaces, step 1, step 2 rows) |
| P4-7 (minor) Task 3 has no Interfaces block and a thin done-check | fixed: Interfaces line, Task 2 steps 5 to 8, `verify` in step 3 |
| P4-8 (minor) B should wait for A's DoD 5 | fixed: Global Constraints order |
| P4-9 (minor) Review Focus trace gaps | fixed: the critic-input row moved under I6, the 20-row cap row and the any-case row added, `verify` named under I8 |

The spec critic's round-4 findings that change the plan are folded too: the API judge's question (S4-1, Task 1 step 4), the bucket keyed on the reviewed repo and `ledger-lib.sh` (S4-3, S4-4, step 2), `with_lock` (S4-5), the anchor's lookup in `panel-first-pass.sh` (S4-7), the narrow phase-1 hold (S4-9), the "not a marker" rows (S4-10) and the anchor fallback (S4-11, Task 2 step 2 rows).
