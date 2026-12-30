# Blackbox checks: a second oracle that runs things

Tests and reviews read the change. A blackbox check runs it: the page on station-sized data, the script under a stopped schedule, the model against the real code. It reports a bug only when a command shows it. The tools are in `scripts/qa/`.

## What is live and what is on trial

| Part | Level | State | What it can do to a pull request |
|---|---|---|---|
| TLA+ registry and real-code replay | Q2 | **Live.** The prepublish check runs it on every change to a registered source, and `model-check-report.sh` for a registered model id, unless the tests go elsewhere ([below](#in-the-prepublish-check)) | `CONFIRMED` fails the prepublish check. A covered change without a run that counts is not merged |
| Live-page check on a sandbox station | Q1 | **Shadow trial**: 10 hours, the first 2 or 3 eligible pull requests, every finding ruled by the chief | Nothing. It blocks no merge |
| Proof check before the go | Q3 | **Shadow trial**, same window | Nothing. It blocks no merge |

Only the replay can fail a check. The trial measures how many real bugs the Q1 and Q3 checks find and what each one costs. Two or three pull requests cannot show that a check is worth keeping, so the scorecard answers `INSUFFICIENT` until it has 20 pull requests and 3 confirmed root causes. The operator decides what happens after the trial.

## Which check a change needs

```bash
node scripts/qa/qa-select.mjs --base <rev> --head <rev> [--json]
node scripts/qa/qa-select.mjs --files <path>...
```

No model is called. The same paths always give the same answer, with the rule, the matched paths and the reason.

| Level | Meaning | Chosen by |
|---|---|---|
| Q0 | No check | Nothing below matches |
| Q1 | Open the page or report on a sandbox station and compare it with the truth file | `qa-triggers.json` |
| Q2 | Rerun the model and replay it on real code | A source path in `model-registry.json` |
| Q3 | Run the proof in a real session, daemon or VM before the go | `qa-triggers.json` and `scripts/verify/live-targets.json` |

A change can need several levels. `level` is the highest and `levels` lists them all. The selector misses some bugs: on the frozen benchmark it reaches 17 of 21, and the manifest marks the four it misses.

## The verdict contract

```bash
node scripts/qa/qa-verdict.mjs <bundle.json> [--json]    # 0 valid, 1 refused, 2 unreadable
```

| Verdict | Needs | Product credit |
|---|---|---|
| `CONFIRMED` | A command or schedule, the breach twice from a clean state, expected and actual, the oracle, a passing control, hashed artifacts, and a base that passes or a new contract | 1 |
| `PREEXISTING` | The same, with the breach on the base too | 0 |
| `CLEAR-BOUNDED` | The command that ran, a passing control, the bounds and hashed artifacts | 0 |
| `MODEL-ONLY` | A model witness that real code does not show, or that was not replayed | 0 |
| `INCONCLUSIVE` | A reason | 0 |
| `OUT` | Nothing in the change is covered | 0 |
| `NOT-REPRODUCED` | The command, the expected behaviour and the symptom, two finished runs from a clean checkout without the symptom, the full commit and a hashed log for each run. It names no root cause | 0 |

A verdict made of prose is refused. A missing or wrong Java, jar or model, a timeout, a crash or a full suite queue is an infrastructure fault. It gives `INCONCLUSIVE`, or `MODEL-ONLY` with `not-replayed` when the model already had a witness. It is never a product failure. The suites of a model that cannot run are still replayed, and a break that only the head shows is `CONFIRMED` on that evidence alone.

A run that writes more than 16 MiB of log is stopped with its process group. It is an infrastructure fault, never a product failure, even when the captured part holds failure lines or a model witness.

## Reproduce first

Before a fix starts, run the reported failure on unpatched code.

```bash
node scripts/qa/qa-reproduce.mjs --ticket <KEY> --rev <rev> --expected <text> --symptom <regex> --class <class> --out <new dir> [--cwd <dir>] [--timeout <s>] [--json] -- <command...>
```

The command runs twice, each time in its own clean checkout of the commit with its own home and scratch, and uncommitted edits never reach it. `--class` is the caller's reading of the kind of bug. `--symptom` is matched against the whole output, so it may span lines, and `^` and `$` match at each line. Windows line ends are read as plain ones, so a symptom cannot match their carriage return, and an empty match at the very end of the output does not count. For a pattern made of a bare newline, the line the verdict quotes is the next one. Without `bwrap` the command runs with the caller's own access.

| Exit | Verdict | What the worker does |
|---|---|---|
| 0 | `PREEXISTING`, with `base` and `head` both that commit | The bug is real there and a fix may start. The root cause is not diagnosed |
| 1 | `NOT-REPRODUCED` | Stop and write no fix |
| 2 | `INCONCLUSIVE`, or an error | Flaky, cannot start, killed, out of time or no suite slot. Never read it as not reproduced |

A command that fails for a reason other than the symptom, such as a wrong path given to it, still counts as finished and ends as `NOT-REPRODUCED`. The verdict then says so, and its logs must be read before it is accepted. Exit 126 or 127, or a kill, is `INCONCLUSIVE`.

## Model replay

```bash
node scripts/qa/qa-model-replay.mjs --base <rev> --head <rev> [--pr <n>] [--json]
node scripts/qa/qa-model-replay.mjs --files <path>...          # the committed HEAD against its merge base with main
node scripts/qa/qa-model-replay.mjs audit                      # unregistered model files, and models whose code moved; doctor C153 warns on the first, names the count of the second as INFO
node scripts/qa/qa-model-replay.mjs sync --model <id> --note <what was re-read>
```

| Exit | Meaning |
|---|---|
| 0 | `CLEAR-BOUNDED`, or `OUT` because no registered source changed |
| 1 | `CONFIRMED`: real code fails twice on the head and passes on the base |
| 2 | `MODEL-ONLY`, `INCONCLUSIVE`, `PREEXISTING` or an error |

For each model whose sources changed, the runner:

1. checks the model files against their registered hashes;
2. runs TLC, when Java, the jar and the registered model files are there, on the head's copy of any model kept in this repository, with the bounds of `model-check-report.sh` (60 s for each JVM, 300 s in all, 512 MB, 2 processors), then runs the planted controls, which must break. When the pull request number is given, the queue-lock and succession models also go through that report script, and the two answers must agree;
3. runs the registered suites on a private checkout of the head. A failure is run again, and the same assertion must break. Then it runs on the base with the head's tests, helpers and fixtures. The runner knows those by name (`test`, `testlib`, `fixture`, `testdata`, `mock`, `stub`, `assert`), so a changed helper with another name stays old on the base. Each run gets its own checkout, dependencies, home and scratch directory.

The suites are code from the pull request. Where `bwrap` works, they run without network and see only the system directories, the tools on `PATH` and the repository's git objects, all read-only, plus their own run directory. Where it does not (macOS, or a machine that forbids user namespaces), they run with the caller's own access, as any suite run does, and `bounds` in the bundle says `NOT sandboxed`. Do not replay a change you do not trust there.

`npm ci` runs in a sandbox of the same kind, before the suite, with no network of its own. Its one way out is a proxy outside the sandbox that tunnels only to `registry.npmjs.org` on port 443 and refuses a name that resolves to a private or loopback address. Only its own run directory is writable, with an empty npm cache in it. Install scripts and git dependencies are off, the checkout's own `.npmrc` is removed first, and no user or global npm configuration is read. A package that needs a git dependency, another host or a private registry cannot be replayed and gives `INCONCLUSIVE`, and so does an install that leaves `node_modules` as anything but a plain directory. Without `bwrap` the npm settings still apply, but nothing contains the install.

The result covers the model's bounds and the suites that ran, and nothing beyond them. Each model writes a bundle that passes the verdict contract.

### In the prepublish check

A model covers a change when a changed path, old or new name, is a source it is matched to (`synced.blobs`) or one of its own files under `scripts/`, in main's registry.

With `check --tests github`, and with `PREPUBLISH_OFFBOX` on `google` or `boat-google`, no replay is started on your computer. The run of a covered change goes to Boat, when `PREPUBLISH_LEFT_OUT` is on `boat`: in the start that carries the suites GitHub leaves out, else in a start of its own. The model files of the covering models that are kept in the state repo are sent there after a secret scan and deleted from the machine afterwards. The files kept in this repository are taken from main's commit, so a change cannot alter the model that judges it; the result names every such file that the change alters or deletes. The machine runs the replay only when it can box it off from the network.

A kept result that counts is used again and starts nothing. A `v 3` certificate for a covered change has one line:

| Line | Meaning |
|---|---|
| `ran boat model-replay <models>` | a result that counts is kept, from a run on Boat |
| `ran here model-replay <models>` | a result that counts is kept, from a run on this computer |
| `ran owed model-replay <models>: the merge waits for the run on Boat` | none is kept; the check printed `SKIP model-replay owed: <models>: <reason>` |

Point 19 of the ready check refuses the merge of a covered change without a result for this head, merge base and main's registry in which TLC ran every covering model, and it refuses a `CONFIRMED` one. A missing or wrong Java, jar or model, a TLC error, lack of memory, an incomplete run, a time limit reached before TLC started, or an answer without a known verdict means that the model did not run. A ruled skip of a suite does not stand in for it, and only the operator can make an exception. For a changed source, point 19 also wants a green result or a ruled skip of every suite the covering models replay. The judge brief names each model with its answer, or says that the run is owed.

Otherwise the check runs the replay on your computer after the suites pass, with the registry of the primary checkout, the model files of this repository from main's commit, and 900 seconds for all models together (`--budget-s`). Its kept result counts at point 19 like one from Boat.

| Result | Printed | Blocks |
|---|---|---|
| `CONFIRMED` | `FAIL model-replay` with the evidence path | yes |
| every model `CLEAR-BOUNDED` | `PASS model-replay` | no |
| anything else, a timeout or a crash | `NOTE model-replay: not a pass` with the reason | no |
| no registered source touched | `SKIP model-replay no-registered-model` | no |

The result stays in the repository's common git folder as `qa-replay/<head>.json`, with its evidence beside it, for 30 days. A second check of the same head, merge base and registry uses it again, unless it was `CONFIRMED` or a run hit an infrastructure fault. The judge brief names each model and its verdict from that file.

### The registry

Every replayed suite of a model has a row for each of the model's sources in `scripts/ci/tree-invariant-suites.txt`, and stands on `TREE_SUITE_SKIP` in `.github/workflows/main-tree-checks.yml`. `scripts/lib/model-suites.test.mjs` is red while the registry and the two lists disagree.

`scripts/qa/model-registry.json` holds the checks. Each names the model and config, their hashes, the source paths it describes, the replay commands, the expected result, the planted controls and the source blobs it was last matched to. The older models stay in the state repo. Models written in this repository live in `scripts/qa/models/`. Model files that are drafts, copies or charts are listed under `not_registered` with a reason, and `audit` fails on any file in neither list.

What to expect today:

- **Many models are behind the code.** Such a model, even one that holds, gives `INCONCLUSIVE` until someone re-reads the code against it and runs `sync`. `sync` reruns the model, its controls and the suites, and writes the new blobs only when all of them pass.
- **Some checks have a known witness** (`expect: witness` in the registry). They were kept because they found a bug or describe an open risk. They give `MODEL-ONLY` when the suites pass, and the reason says `known` or `NEW`.
- **Three have no planted control** (`fleet-fill`, `workflow-guards`, `launch-attempt`) and `given-scopes` has no replay suite. They cannot give `CLEAR-BOUNDED` until those exist.

### Registering a model

Do this in the pull request that adds or changes the model. The gate reads the registry of the primary checkout, so a new entry guards the pull requests after it. Run it on your own change by hand with `--registry scripts/qa/model-registry.json`.

1. Put a new `.tla` and its `.cfg` files in `scripts/qa/models/`. Models already in the state repo stay there.
2. Add the entry:

| Field | What to write |
|---|---|
| `id` | A short name, lower case with hyphens |
| `spec`, `config` | The model and the config that states the rule |
| `sha256` | A list of `{"path", "sha256"}`, one for every model and config file the entry names |
| `expect` | `holds`, or `witness` when the model shows a known open fault |
| `violates` | The rule names a `witness` breaks, else `[]` |
| `controls` | At least one `{"spec", "config"}` with a planted fault that must break. Without one the model cannot pass |
| `replay` | At least one `{"cmd": [...]}` that drives the real code through the modelled steps and prints a failed assertion when the rule breaks |
| `synced` | `{"commit", "blobs", "note"}`. `blobs` is a list of `{"path", "blob"}`: name each source file the model describes, no more, because every change to one of them runs the model. For a new entry write `git rev-parse HEAD:<path>` as the blob (commit a new source file first); `sync` replaces it |

3. Commit, then run `sync --model <id> --note <what was re-read>`. It runs the model, the controls and the suites, and records the source versions only when all pass. Commit the registry it rewrote. A `witness` model cannot pass `sync`: write its `synced` values by hand and say so in `note`.

`audit` looks for unregistered models in the state repo only, not in `scripts/qa/models/`. A draft, copy or chart there goes under `not_registered` with a reason.

When you change a file a model describes, read the model against the new code, change it if the steps differ, then run `sync`. Until the entry is on main, the gate reports a changed model file as `model-mismatch`, and still runs the suites.

## The sandbox station

```bash
node scripts/qa/build-sanitized-snapshot.mjs --out <new dir>                         # synthetic, 1,200 issues
node scripts/qa/build-sanitized-snapshot.mjs --out <new dir> --from <home> --owed <owed.jsonl>
```

The directory holds a state database, an issue mirror, worker records, an owed ledger, a pull request list and a thread list. The command prints the environment that points a server at it. `truth.json` holds the counts a page must show. They come from the generated data, never from page code.

- **Synthetic** carries the states that fooled the Status page: failing and conflicting pull requests, pull requests with no ticket, stale worker records, active threads, and an owed ledger with closed rows, repeated closes and repeated adds.
- **From a real station** copies structure only. Keys, pull request numbers and document names are renumbered, states come from fixed lists, and every free text is dropped. Threads and pull request CI are not in the station's files, so `omitted` names them.

The leak scan reads every file, file name and database cell for home paths, emails, tokens, this machine's user, host and git names, and any names given with `--identity <file>`. Shared names such as `home`, `root`, `runner` and `agent` name no person, so the scan skips them unless the `--identity` file lists them. One finding refuses the snapshot and deletes it. The message names the class and the place, never the text.

## Running the shadow trial

1. Run the selector on the pull request. For Q1 or Q3, brief a checker that did not write the change. Give it the ticket's promise and the running surface, not the diff's own explanation. For Q1, build a sandbox station as above, start the surface with the environment the command prints, and read the expected counts from `truth.json`.
2. The checker writes a bundle for each finding, or one `CLEAR-BOUNDED` bundle, then checks it with `node scripts/qa/qa-verdict.mjs <bundle.json>`.
3. Record it, then rule it, from a shell **without** the snapshot's environment: that environment moves the home folder, and the ledger with it. Rerun the command before a `confirmed` ruling. A checker cannot rule on its own finding.

A `CLEAR-BOUNDED` bundle is one JSON file. The files it names sit beside it:

```json
{
  "v": 1, "kind": "qa-verdict", "run_id": "shadow-7-clear", "ts": "2026-12-23T10:05:00Z", "phase": "shadow",
  "pr": 7, "base": null, "head": "<40-hex head>", "level": "Q1", "verdict": "CLEAR-BOUNDED",
  "reason": "the page counts equal the truth file", "bounds": "the status counts on one synthetic snapshot",
  "repro": { "cmd": "<what was run>" },
  "control": { "cmd": "<a check that must pass>", "observed": "<what it showed>", "passed": true },
  "artifacts": [{ "path": "seen.txt", "sha256": "<sha256 of seen.txt>" }],
  "timing": { "started": "2026-12-23T10:00:00Z", "ended": "2026-12-23T10:05:00Z", "wall_s": 300 },
  "cost": { "usd": null, "tokens": null, "vm_hours": null }
}
```

A `CONFIRMED` bundle drops `bounds` and adds `root`, `oracle`, `class` (`live-truth`, `no-caller`, `seam`, `environment` or `ordering`), `base_run` (`pass` needs a full `base` commit), `repro.expected`, `repro.actual` and two `repro.runs` of `{"outcome": "breach"}`.

```bash
node scripts/qa/qa-ledger.mjs run --bundle <bundle.json> --by <checker>
node scripts/qa/qa-ledger.mjs ruling --root <id> --disposition confirmed --caught-by none --by <chief> --note <why>
node scripts/qa/qa-ledger.mjs cost --label <wave or audit> --tokens <n> --vm-hours <n> [--root <id>] --source <where the numbers come from>
node scripts/qa/qa-scorecard.mjs [--since <utc time>] [--json]    # 1 when the breaker trips
```

`--caught-by` names the gate that found the same bug: `none`, `tests`, `review`, `judge` or `unknown`. Only `none` counts as a bug nothing else found. The ledger is `~/.himmel/qa-ledger.jsonl`, mode 0600. `HIMMEL_QA_LEDGER` names another file, and `--ledger <file>` wins over both. Keep it outside the repository. Each row names the machine that wrote it, like the other station ledgers, so do not publish the file.

### How the score is kept honest

- A root cause counts once, however many runs or pull requests show it. A `duplicate` ruling folds one into another.
- An alert nobody ruled counts against precision.
- `MODEL-ONLY` and `INCONCLUSIVE` earn nothing, even when a ruling says otherwise.
- A clean case that gave no answer is left out of the false-alarm rate and counted beside it.
- A benchmark case that was not run is a miss. A run on the wrong commit or with another root cause earns nothing.
- Bugs this method had already found are scored apart from the rest (`in_sample`).
- A bug whose earlier gates are unknown never counts as added recall.
- Costs that nobody recorded show as `at least`, never as zero.

**The breaker** trips on two false root causes inside 20 pull requests, or on one leak or isolation breach. The scorecard then exits 1. Stop the trial and tell the operator.

### The benchmark

`scripts/qa/benchmark-manifest.json` freezes 22 escaped bugs and 8 clean cases with their commits. One bug is quarantined because its origin is unknown. All are `recorded`, taken from earlier audits. None becomes `verified` until its red and fixed sides have been replayed. The manifest also lists the two proof-drain waves and the Status page audit, with the VM hours that were written down. Their token counts were not. Log them with `qa-ledger.mjs cost` under the same label to fill the gap. The hours already written down stay.

## The quality tables

Every test file and proof script has a feature on record. `scripts/qa/qa-test-record.mjs` builds the record from the tree. No copy of it is committed.

```bash
node scripts/qa/qa-test-record.mjs build                    # path, kind, feature, tier, seconds
node scripts/qa/qa-test-record.mjs report                   # files per feature and kind, helpers, stale rows
node scripts/qa/qa-test-record.mjs lint                     # the three feature files and the helper list
node scripts/qa/qa-test-record.mjs check --branch           # what the pre-push entry runs
node scripts/qa/qa-test-record.mjs check --diff A..B        # what CI runs on a pull request
```

### Giving a test a feature

The slugs are in `scripts/qa/features.txt`. The first of these that applies wins:

1. A line of its own among the first 30, holding a comment leader (`#`, `//`, `*` or `--`) and `feature: <slug>`.
2. The row `folder/<TAB>slug` of the longest folder in `scripts/qa/feature-map.tsv`. A proof script uses the folder of the file it breaks (`# mutate:`).
3. A row in `scripts/qa/feature-legacy.tsv`. That file holds old files only and takes no new row.

A file with a test's name that is a helper gets a row `path<TAB>reason` in `scripts/ci/non-test-files.txt`.

### What a refusal means

`check` refuses only what the change added. A breach that the base already holds is not charged to it. A clone with no `origin/main`, or a branch that shares no commit with it, has no base to compare with, so `check --branch` judges every file of the pushed commit there.

| Line | Remedy |
|---|---|
| `no feature: add the line ...` | do what the line says: the header line, or the folder row when the whole folder is one feature |
| `unknown-slug` | use a slug of `features.txt` |
| `catch-all` | a row for `scripts/` or the root is not allowed; name a deeper folder |
| `not-a-folder` | end the folder row with `/` |
| `malformed` | give the row its two columns, separated by one tab |
| `duplicate` | keep one row per key |
| `order` | keep the rows sorted |
| `no-reason` | give the helper row its reason |
| `row-added` | do not add to `feature-legacy.tsv`; use a header line or a folder row |
| `missing` | restore the removed file |

A `STALE` line from `lint` names a row that matches no tracked file. It refuses nothing.

### The other tables

| Question | Command |
|---|---|
| causes of a NO-GO | `scripts/ci/ship-loop-measure.py`, from the cause line `scripts/handover/chief-kit/write-verdict.sh` signs |
| critics' scores | `scripts/cr/cr-scores.sh` |
| refusals per guard | `scripts/eval/guard-fp-eval.mjs --dry-run` (without that flag it files tickets) |
| red at night in a suite a pull request skipped | `scripts/ci/nightly-catch.sh` |
| the test estate and its features | `scripts/qa/qa-test-record.mjs report` |

## Left for Slice 2

- Re-read and `sync` the models that are behind the code.
