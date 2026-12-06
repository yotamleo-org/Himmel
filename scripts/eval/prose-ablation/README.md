# prose-ablation

Tools for cutting prose that only restates code: a lister, an applier, four gates and the
measurement harness that tested the idea. Every command is `python3 -I <script>`.

A passage is a run of whole lines. Marks, lane lists and the cuts file name it by a quote of its
first and last line, never by a stored line number, so another PR editing the file does not stale
them. Line numbers appear only in the lister's output and the cuts file, both made against the
checkout in hand.

## Layout

| Path | What it holds |
|---|---|
| `lanes/<lane>.txt` | the files a lane owns (path, marked bytes, rule rows); no file is in two lanes |
| `marks/<lane>.tsv` | the lane's marked passages: file, first, last, lines, bytes, text hash, code hint |
| `build_marks.py` | writes `marks/` from the classifier's claim rows and a revision of the tree it read |
| `lister.py` | the passages a worker may judge, found again in the files as they are now |
| `apply_cuts.py` | checks a cuts file and applies it |
| `lane_guard.py` | gate: a change outside the lane's file list |
| `cut_bounds.py` | gate: a removed line outside a marked passage |
| `evidence_gate.py` | gate: a cut whose cited code or quoted text is not in the checkout |
| `second_read.py` | the second-read record format and the check the chief runs before a go |
| `pa_lib.py`, `pa_pins.py` | shared helpers; the test-pin finder |
| `measure/` | the measurement harness: phase 1 (hooks off: `build.py`, `run_*.sh`, `grade.py`, `judge.py`, `scorecard.py`) and the hooks-on harness below |
| `test-prose-ablation.sh` | the suite: each gate refuses a planted violation and passes a clean case |
| `test-measure.sh` | the suite of the hooks-on harness |

## One cut lane

1. List: `lister.py --repo . --marks marks/<lane>.tsv --format ranges`. A passage is found by its
   quotes, so a file that changed since the marks were made keeps every passage whose text is
   unchanged; a passage edited since is dropped (reported on stderr) and stays unmarked until a
   helper marks it afresh. A passage a test pins is left out: an `ALLOW` row of
   `scripts/docs/test-docs-dropped-terms.sh`, or a literal on an assertion line of a suite that
   names the file. `--pinned` prints them with the pinning test, the list the pinned-passage lane
   takes over. A suite that builds the path from variables, or asserts with a regular expression, is
   not seen: a suite that goes red still drops the cut.
2. Judge each passage against the code (the verifier brief's standard), then write the cuts file:
   `file, start, end, CUT|POINTER, first, last, evidence, replacement` (tab-separated; first and last
   are the first 40 characters of both end lines; evidence cites the code path with `:line`).
3. Apply: `apply_cuts.py . cuts.tsv` checks, `--apply` writes. Nothing is written unless every row
   checks out. A pair of blank lines is joined to one only where a cut leaves them side by side.
4. Gates before ready:
   `lane_guard.py --lane <lane> --base origin/main` (add `--allow` for the PR's own record),
   `cut_bounds.py --repo . --base origin/main --marks marks/<lane>.tsv`,
   `evidence_gate.py --repo . --cuts cuts.tsv`.
5. The second read answers one question per cut (was anything lost that no code states?) in
   `second_read.py`'s record format. The chief reads `second_read.py --record R --cuts cuts.tsv
   --marks marks/<lane>.tsv`: exit 1 for a missing or lost cut, 3 when stop rule 1 or 2 fired.

## Regenerate the marks

`build_marks.py --claims claims.tsv --repo . --lanes lanes --out marks --rev <revision the
classifier read>`. A passage is a run of lines classed R and covered by no J or E row.

## Hooks-on measurement

The design is `final-plan.html` section 4 of the prose-to-checks plan; this is its code. Every
command is `python3 -I measure/<script>`. Arms: A everything on main; R main with the minimal root
file; B minimal root plus the lane files of the one task's text set and only its plugin; C minimal
root and no lane file, no plugin. Which file is in which arm is `final/arm-paths.tsv` (plan folder).

| Script | Does |
|---|---|
| `select_tasks.py pick` | the filter: newest merged PR of 60 days that adds a guard hook with its suite (`hooks`), newest that changes code and tests with an internals page naming a changed script (`internals`), each 50 to 400 changed lines outside tests and markdown; `--skip` takes the next newest when a pilot fails a task |
| `select_tasks.py scope` | writes `final/prune-scope.tsv` from the picked specs, before the pilot |
| `select_tasks.py prepare` | the base tree, the hidden tests and the prompt of one task |
| `grade_pr.py expect` / `grade` | probe score (16): 14 for the share of the real PR's test labels the run passes, 2 for lints; the blind judge (`judge.py`) adds 4 |
| `arms.py` | removes an arm's lane files and swaps the root file; the manifest it returns is what the leak audit reads |
| `isolation.py` | the `claude -p` launch as data, hooks ON, scratch HOME and config dir (only the credentials file is linked), `HIMMEL_REPO` set to the run's own tree, the arm's plugins only; `violations()` refuses a plan that lets outside text in |
| `leak_audit.py` | per run: a removed file opened, an instruction file or path from outside the run, a plugin or skill the arm does not carry; also pages opened, skills invoked, hook refusals, first-turn tokens, cost |
| `scoring.py` | the keep rule, close-call top-up, pilot rule and root check, as constants (`RULE`) and a scorecard with one verdict per task |
| `prereg.py freeze` / `check` | hashes the rule and the files that decide a verdict (arm paths, domain map, prune scope, exempt list, task specs); `scoring.py` and every arm A, B or R run refuse after drift |
| `run_one.py` | one run: bank preflight, registration, arm tree, isolation checks, launch, leak audit. `--dry-run` builds and checks everything without a billed call |

Order: `pick`, `scope`, `prepare`, `grade_pr.py expect`, two arm C runs per task (the pilot;
`scoring.py pilot <score> <score>` decides), replace a failed task with `pick --skip`, then
`prereg.py freeze`, then the arm runs. The pr-check, chief and clip-triage tasks are built by
hand; their graders and `prune-scope.tsv` rows are not here yet.
