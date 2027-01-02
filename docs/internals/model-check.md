# Model-check evidence for a judge

A chief commissions an isolated model-check worker/subagent to produce a
bounded TLC report and a Mermaid statechart for a PR that changes `scripts/handover/queue-lock.sh` or
`scripts/handover/chief-kit/succession-tracker.sh`, or any source of a model in
`scripts/qa/model-registry.json`. This is optional evidence,
not a new merge gate. A clean report never replaces the judge: the with-skill
arm of the trial missed the bug where an old token could delete a fresh queue lock, which the no-skill arm found.

## Optional prerequisites

Java is optional. Without it the step prints installation instructions, exits
3, and does not run a report or install anything. Install OpenJDK 21 if wanted,
as the JDK, because `config-fuzz.test.ts` starts a `.java` source file:
Ubuntu `sudo apt install openjdk-21-jdk-headless`, or Arch
`sudo pacman -S jdk21-openjdk`. `bash scripts/machine-setup/setup-statechart.sh --install`
fetches and verifies the pinned TLC jar once, and `--check` reports the paths.
Once the runtime revision is validated, routine trusted checks run locally. A VM
with the same prerequisites also works; isolation is for an unvalidated or
changed runtime, untrusted executable views, and destructive real-code replay.

The chief supplies these paths in the launching shell:

- `JAVA`: Java executable (defaults to `java` on PATH).
- `TLA2TOOLS`: absolute path to `tla2tools.jar` **outside the repository**.
  Use v1.7.4 from
  <https://github.com/tlaplus/tlaplus/releases/download/v1.7.4/tla2tools.jar>.
  The script copies it into private temporary storage and checks sha256
  `936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88`
  before executing any Java. A mismatch exits 2. No automatic download or mise
  install is allowed by this entry point.
- `STATECHART`: the single executable path to the reviewed `/statechart`
  compiler: an external copy of `cursor/plugins` at
  `bf0c7cd80abdbf7fe47b634978a7d1b4071f71a7`, path
  `pstack/skills/statechart/scripts/statechart`, with tree SHA-256
  `bdaaae64c31c8a71f50d76f2168379d728ea6744007b70453e6f8865791b13d6`.
  For a path ending in `marketplace/plugins/pstack/skills/statechart/scripts/statechart`,
  the vendored tree as landed on main (squash `7844b4172`, PR 4327; reviewed
  at `ff8f35c3bb172d03dec3fdf93eaa539a5685d3ad`, whose only later change is in
  `test/cli.test.ts`: a TLA2TOOLS sha helper, under which about 40 replay tests
  skip without the pinned jar, and a missing-Java test matched loosely on
  ENOENT), a later change in `test/render.test.ts` (`608952484`,
  the render test uses a temp cache dir and a temp HOME for npm), and the
  re-vendors to `bf0c7cd8` (pstack 0.15.42) and `0b46ec39` (pstack 0.15.46), and a change in
  `worker.ts` (on Node a view that throws prints only the message) and in `run.ts` (the
  two messages about a missing path name the setup command), instead requires
  `eb3e43e2c2f3012aa2637015398cda508a2fe5bc358ea7983c643a1d18f37f83`.
  `test-model-check-report.sh` fails if the vendored tree in the checkout stops
  hashing to this pin.
  That variant changes `run.ts` to forbid automatic installation and includes
  `package-lock.json`. The wrapper snapshots the entire launcher directory
  (including reachable compiler modules), rejects symlinks, checks the
  path-specific fixed tree digest, and executes only that checked private
  snapshot. Any changed tree refuses before execution; the checked digest is
  recorded in complete and incomplete reports.
  The tree digest hashes each sorted relative UTF-8 path, NUL, then its raw
  SHA-256 file digest, including test/config files. A different reviewed vendor
  tree needs an explicit pin update, never a caller-provided expected hash.
  This change does not vendor or install that plugin.
  Its runtime needs Node 22.18–22.x or 23.6+, Bun 1.1.5+,
  or Deno 2; Python 3, GNU timeout, sha256sum, realpath, jq and authenticated gh
  are also required by the wrapper.

Do not install the separate `pele@1.9.0` render path. The docs site already
uses Pele 1.13.0; `chart.mmd` is the portable artifact.

## Prepare and run

The chief assigns this step to its own worker or subagent, never executes
statechart in the chief session. The chief and judge consume the report,
chart and retained `inputs/` as needed to check fidelity; they do not run the
compiler or ingest its execution transcript. The execution worker carries the
runtime cost/context, leaving the chief free to coordinate while TLC runs.

Read the PR's source at its full head SHA. In external scratch, write a
reviewed `Model.tla`, adjacent `Model.cfg`, and `view.mjs`. The view exports
only upstream's `state`, `step`, `group`, `colors`, and `title`; use plain
operator words for states and actions. It is executable, trusted chief-authored
code, not an attachment to run from an untrusted PR.

Use **fixed small constants**: two workers/sessions, two chief identities for
succession, at most four busy-loop iterations, and a finite operation bound.
These are model-review requirements, not something this wrapper can prove
about arbitrary TLA+. Separate every real read from its later write/delete.
Name assumptions, exclusions and source-line mapping in the model. Never turn
an invariant failure into an atomic check-and-act merely to make it green.

With the prerequisite variables set:

```bash
bash scripts/handover/chief-kit/model-check-report.sh 123 queue-lock /absolute/scratch/Model.tla /absolute/scratch/view.mjs
bash scripts/handover/chief-kit/model-check-report.sh 124 succession-tracker /absolute/scratch/Succession.tla /absolute/scratch/view.mjs
```

The second argument is `queue-lock`, `succession-tracker` or a model id from the
registry **at the PR head**, for example `api-credit-ledger`. A model id takes
the source paths of its entry. An unknown id exits 2 and lists the valid ids.
The PR must touch the chosen target, or one source of the chosen model. Its head
object, and for a model id its base commit, must already be locally
available; the chief handles that separately. For a model id, local git decides
which files the PR changes, because GitHub's list stops at 100 files, and the
report says when the PR changes the registry itself. The step never fetches. It reads
the sources with `git show <head>:<path>`, copies them and the three model
inputs, then checks the live PR head again before returning. A changed head
makes the report stale and exits 2.

The two old target names never check out or execute PR code. A model id does:
the report also runs `qa-model-replay.mjs` for that model, which runs the
registry's suites from the PR head on private checkouts, without network where
`bwrap` works and with the caller's own access where it does not (see
[`blackbox-qa.md`](blackbox-qa.md#model-replay)). Do not run a model id on a
change you do not trust there, or where no test may run. With
`PREPUBLISH_OFFBOX` on `google` or `boat-google` a model id starts nothing: the
script says so, exits 3 and writes no report. The pull request runs
the models it touches by itself (see [`blackbox-qa.md`](blackbox-qa.md#on-a-pull-request)). Java (`JAVA`) and the pinned jar are the same.
The replay takes the registry's own model files from the state bucket, not the
`.tla` argument.

Output is a new, non-overwriting directory under
`<handover_root>/<user_slug>/himmel/model-check/pr-<number>-<full-head>-<target>.*`:

- `report.md`: starts with one sentence naming the broken rule and its shortest
  path, using the state/action words already produced by this run's view. A
  clean or incomplete run instead states explicitly that no path was found or
  that no conclusion is possible. Then come PR/head/target and the upstream
  report, including every unchecked rule.
- `chart.mmd`, when upstream can draw it. Above 500 states, upstream draws only
  counterexample paths; a clean large run may produce **no chart**, reported as
  `chart=none`, not a fabricated diagram.
- `inputs/`: model, config, view and source snapshot (`source.sh`, or
  `sources/` for a model id); `output/`: raw compiler
  artifacts, including TLC traces; `runner.log`: diagnostics even on failure.
- `replay/bundle.json` and `replay.log`, for a model id.

For a model id `report.md` has a **Real-code replay** section: model, verdict,
reason, bundle path and full head. `MODEL-ONLY`, `INCONCLUSIVE` and `NOT-RUN`
(no result at all) are not a product failure and not a pass. `PREEXISTING` is
not a pass either. A report for an old target name only lists the model ids to
use. The report calls the replay without `--pr`, and the replay calls the report
only with an old target name, so the two cannot call each other in a loop.

Every Java process (SANY, TLC reruns and chart drawing) has a **60-second hard
wall-clock limit**, 512 MiB heap and two active processors. The whole compiler
has a 300-second limit. Timeout sends TERM, then KILL after 5 seconds per JVM
or 10 seconds for the whole command. The compiler's 100,000-state rerun cap
is not an exhaustive pass. No automatic retry or widening of constants occurs.

Exit 0 means bounded checks hold, and for a model id that the replay answered
`CLEAR-BOUNDED`; 1 means a counterexample, or a `CONFIRMED` replay; 2 means an
error, stale head or an incomplete check (including unchecked/stopped checks, a
report with no checked-rules section, or a replay that is not a pass); 3 means the
feature stayed off: Java is absent, or a model id was given where the tests of
this computer go to a test machine or `PREPUBLISH_TESTS_HERE` is `off`. When
that setting cannot be read, a model id ends with 2 and starts nothing. An exit 2
can still include a useful bug
trace: do not mistake partial evidence for a clean result.

## Judge hand-off and replay

Name the report's absolute path and full head in the judge brief. The judge
cites that path in their verdict, checks the bounds/exclusions the execution
worker reports, and checks that the current PR head still matches. The chief
and judge may read the report, chart and `inputs/` model/config/view/source
snapshot for fidelity review and replay/audit, not the compiler execution transcript. Missing,
stale, timed-out or unchecked evidence cannot support a safety claim. The
report is not signed merge authorization and does not change GO/trust gates.

Replay each counterexample against the actual script in an isolated fixture;
a destructive real-code replay (such as a live lock) runs in a VM; a non-destructive replay in an isolated fixture may run locally. If replay disagrees, assume the model
is wrong until investigated. A live-code finding goes to the chief, not into
an unrelated fix in the report PR. Put a `FINDINGS.md` alongside the succession
run, stating whether anything real was found, replay evidence, model limits
and the report path. `succession-tracker.sh` reports quote-backs; it does not
itself release the predecessor's lock. Model the relay-before-release rule
from `running-a-chief.md` separately from the tracker tally. Delivery is enough
before release; quote-back is not required before the predecessor exits.

## Ticket ownership model

The rule "a ticket is In Progress only while a live owner holds it" has its own model in the state bucket,
`<bucket>/specs/models/ticket-ownership/`: `TicketOwnership.tla` with a `new.cfg` that holds
(`InProgressImpliesOwner`, `NoStuckUnflagged`, `HeldLeavesInProgress`) and one `red-*.cfg` per rule that sets
`RULE = "old"` (the date-based wait) and must fail that rule. `chart/` holds the one-ticket statechart (`chart.mmd`).
For a PR that touches its sources, `model-check-report.sh <pr> ticket-ownership <absolute-model.tla> <absolute-view.mjs>` takes it as a model id. To check
the model with no PR, run TLC directly with the jar `setup-statechart.sh --check` names
(`java -cp <tla2tools.jar> tlc2.TLC -config new.cfg TicketOwnership.tla`), and draw the chart with the vendored
`statechart` script under the same 60 s / 512 MiB limits. The model's code anchor is `status-drift.sh`: change the
classification there and re-run all four configs.

No third old-style target name is added: a new model goes into
`scripts/qa/model-registry.json` and is reported by its id.
