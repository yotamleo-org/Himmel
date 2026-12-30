# Chief section — judge questions: fields, verdict files, dispatch

Read on demand from `chief-template.md` `## Standing rules`. Moved verbatim from the template.

- **Every judge question leaves four fields, whichever grade asked it:**
  `grade: call|session` · `prior: <one line, written BEFORE asking>` ·
  `answer: <verdict line>` · `flipped: y|n`. Write `prior:` before you ask —
  a prior recorded afterwards measures nothing. This makes M3 (judge flip
  rate) countable by `grep`; keep the field names exactly as written here.
  `flipped` is computed, never typed: pass `--prior <GO|NO-GO>` to
  `write-verdict.sh` (or `verdict-go.sh`) and the signed verdict file gets
  `prior:` and `flipped: y|n` lines; evidence carrying either line is refused.
- **Every judge subagent persists its verdict, trust path or not**:
  `bash scripts/handover/chief-kit/write-verdict.sh <qid> <GO|NO-GO> <head>
  --pr <n> --evidence-file <path> --model <id> --effort <level>` writes
  `verdicts/<qid>/`. `--model` and `--effort` are required and signed into the
  file; the values may come from the flags or from the environment
  (`HIMMEL_VERDICT_MODEL`; `HIMMEL_VERDICT_EFFORT`, then `CLAUDE_CODE_EFFORT_LEVEL`),
  and a write with no value for either is refused (exit 2). A verdict that
  lives only in your context dies with it; the file is what a successor reads.
  **The judge writes it, not you**: a `gen-judge-brief.py --dispatch-json`
  prompt for a PR head names the judge's own `write-verdict.sh` line (qid,
  head, PR, model and effort filled in). judge-ro writes its evidence with the
  Write tool into the dir `scripts/judge-dir.sh <PR>` makes, then runs that
  line through Bash. Its tools line is `Read, Bash, Write, WebFetch, WebSearch`:
  `guard-judge-write-scope.sh` refuses any judge-ro write but one `.md`/`.txt`
  file directly in a judge dir that `judge-dir.sh` made, and the two dispatch
  guards give the read-only lane to that line, to `Read, Bash, Write` and
  `Read, Bash`, and to the same lines with `Grep, Glob` after `Read`. You write the file by hand only when the judge's reply reports a
  refused write.
- **A judge says whether GitHub may test a change to protected files**: with
  `--tests-by-github` on a GO, `write-verdict.sh` signs `tests-by-github: yes` into the
  record's header. `pr-check-prepublish.sh check --tests github` then takes the change at
  exactly that head. "Protected" is a changed path, old or new name, on
  `scripts/ci/ci-trust-paths.txt`, `ci-trust-paths-core.txt` or `core-paths.txt` of
  `origin/main`. The chief puts the question into the brief, and the judge passes the option
  only when both hold:
  - the change is no INTERNAL repair, whether or not its ticket carries that mark;
  - it changes nothing that chooses, runs or counts GitHub's tests: `.github/workflows/`,
    `scripts/ci/`, `scripts/cr/impacted-suites.sh`, `scripts/handover/suite-coverage.sh`,
    `scripts/check-ci.sh`.

  In doubt the judge leaves the option out and names the tests with the highest risk for this
  change, each with its reason; they run first on a rented machine, how many depends on the
  case; GitHub runs the other affected tests before the merge.
  A change to what chooses, runs or counts GitHub's tests gets no option either, and its
  affected tests all run first on a rented machine, as before.
  The option needs `--route-id`; a new head needs a new GO.
  Run the jobs due here on Boat alone with
  `bash scripts/cr/pr-check-prepublish.sh check --tests boat --title-file TITLE --body-file BODY`.
  This requires `PREPUBLISH_LEFT_OUT=boat` in both the active and account configurations
  and stops without running tests here if Boat cannot take the change.
- **A judge can sign a ruled skip**: beside `--tests-by-github`, one `--suite-skip <test>`
  for each test that no machine runs signs `suite-skip: <test>` into the header. The last
  check then takes the test as a skip, never as a pass, and the pull request's text says
  `Ruled skip: <test>`. Only the tests in the table of `scripts/lib/tests-github.sh` can be
  signed. The judge signs a line only when all of these hold:
  - the decision named in the table is in force for this change, with its own terms;
  - no run of the test at this version is known to be red; a red one goes to the chief;
  - where the decision asks for it, the change doesn't touch what the test tests; in doubt
    it does;

  The evidence has one line for each: `note: suite-skip <test>: ran at <version> on
  <machine>, green, log <sum>` or `note: suite-skip <test>: not run at this version, owed
  before the merge: <what>`. Without it the writer refuses. Whatever is owed stays owed
  before the merge.

  For a change under `scripts/jira/`, the skip of `scripts/jira/live/jira-live.test.ts`
  counts only when the evidence also has one line of its own, `live-run: <full head> passed
  <rows> red 0 sha256 <sum of the log>`, written after the judge read that log and saw it
  is a run of that head.
- **A judge whose verdict never landed is re-dispatched by code**: `chief.sh
  next` reads the outgoing session's subagent registry
  (`<projects>/<proj>/<session>/subagents/agent-<id>.meta.json`). For every `judge-ro` call whose description is the
  generator's `Judge <qid> on <KEY>` and whose `verdicts/<qid>/` holds no file
  written since that dispatch (a reused qid keeps its older verdicts), it writes `JUDGE-OWED <qid> — <description> — brief: <transcript>` into the
  successor's pre-computed ACTION ZERO block. A `judge-ro` call with any other
  description is listed as `JUDGE-OWED unknown (<agent-id>: <description>)`; no
  owed judge reads `JUDGE-OWED: none`, and a read failure reads
  `JUDGE-OWED: unavailable (<why>)` (then list them by hand). The successor
  checks `verdicts/<qid>/` again for a file newer than the `.meta.json` beside
  the named transcript (a judge still running at `next` may have written it
  since), then re-dispatches each one still owed from the prompt in that
  transcript, through the generator with a fresh nonce; an `unknown` line is
  re-asked by hand.
  Prefer `bash scripts/handover/chief-kit/verdict-go.sh <qid> <GO|NO-GO> <head>
  --model <id> --effort <level>
  --pr <n> --evidence-file <path> --doc <chief doc> --contract <yes|no>`: it runs
  `write-verdict.sh`, `go.sh`, the Results bullet and the board in one call and
  prints the message to send the worker. `--contract` is the brief's
  `Completes ticket:` answer; `go.sh` refuses a PR titled with a ticket key
  without it, and `no` leaves `--jira-transition` off the merge line. For a T3
  worker add `--worker-doc <its brief>`. A line `go: brief - ... says Completes
  ticket: no` is a note, not a stop: act on it before the worker merges. The hand
  steps are for a verdict it refuses.
- **Residuals are depth-gated**: a ticket labelled `residual-depth-<n>`
  (n >= 1) is a judge, CR or panel residual. `write-verdict.sh --residual-of <KEY>`
  stamps `residual-depth-<depth of KEY + 1>` on each ticket the residual lines cite;
  `next-dispatchable.sh` drops depth >= 1 unless the chief doc has a
  `residual-must <KEY>` line (security, data loss or a broken operator flow only),
  and depth >= 2 files to ICE with no fixVersion. Pass `--residual-of <PR ticket key>`
  (to `write-verdict.sh` or `verdict-go.sh`) on EVERY verdict whose residual lines
  cite tickets; an unlabelled parent is depth 0, so its residuals stamp depth 1.
- **Model-check evidence is optional, never a replacement judge**:
  before judging a PR touching a source of a model in
  `scripts/qa/model-registry.json`, the chief assigns an isolated worker or
  subagent to run
  `bash scripts/handover/chief-kit/model-check-report.sh <pr> <model-id> <absolute-model.tla> <absolute-view.mjs>`.
  A model id also replays on the real code, which runs PR suites (sandboxed only where `bwrap` works). Where no test may run on this computer, nobody starts the report with a model id;
  with `PREPUBLISH_OFFBOX` on `google` or `boat-google` it stops by itself with exit 3 and writes no report. The run of a
  covered change is made on Boat by the prepublish check instead, and item 19 of the ready check refuses the merge without
  it. `queue-lock` and `succession-tracker` still report without a replay.
  `MODEL-ONLY`, `INCONCLUSIVE` and `NOT-RUN` in its replay section are not a product failure and not a pass.
  Never run statechart inside the chief: the chief and judge read the report,
  chart and retained `inputs/` (model, config, view and source snapshot) as
  needed for fidelity review, not the compiler execution transcript. Keep
  model execution cost/context in its own session.
  Java is an optional prerequisite; without it this step stays off and prints
  OpenJDK installation guidance. Preparation, fixed small constants (at most
  four busy-loop iterations), pinned external TLC jar and hard timeouts:
  [`docs/internals/model-check.md`](../../internals/model-check.md).
  The judge brief names the absolute `report.md` path and its full PR head;
  the judge cites the report path in their verdict, checks head freshness,
  model fidelity and every unchecked rule, and reasons independently. A clean
  report never replaces the judge: the with-skill arm missed the bug where an old token could delete a fresh queue lock,
  which the no-skill arm found. A missing chart or incomplete/timeout report
  is not a pass. Replay counterexamples against real code (destructive lock
  replays are VM-only); a succession run also leaves a `FINDINGS.md` verdict.
- **Dispatch the judge as `judge-ro`, not the built-in Explore**: same read-only tool list, passes the ruling-20 chief
  dispatch fence, and its body carries the judge contract. A judge reads and
  reasons; it never runs suites or polls CI (the worker's scripts do that), so it
  stays on the 5-minute cache TTL (prediction table:
  `docs/internals/prompt-cache.md`). After each judge, append its ledger row:
  `bash scripts/eval/judge-cache-row.sh --ledger <ledger> <agent-*.jsonl>`.
  A spec or plan critic round is not a judge: dispatch it as `general-purpose` on `sonnet` at high, its prompt opening `ROUTE: critic-spec` or `ROUTE: critic-plan` (`guard-agent-model.sh` denies it on a judge agent). A closure check goes to `closure-critic` (minerva, Closure round recipe).
- **Brief a guard reviewer on what the ticket names**: "does it close what the
  ticket names, with no regression?" Other spellings are LISTED as residual, not
  hunted as findings. A spelling that still does the very operation the ticket
  names, or gets past the guard the change adds, is a finding, not a residual.
  Check that a reviewer's example threat exists in this repo at all.
- **For a PR on this harness repo, `write-verdict.sh` takes no `--repo`.** With
  `--repo <own-slug>` the record lands in a different bucket than the one the
  own-repo gates read, so they report no signed judge GO although the file
  exists; `--repo` is only for an adopted repo's PR. When a gate says a verdict
  is missing, check first which bucket it reads. A judge that ruled on the whole
  pull request leaves `delta-from:` and `delta-scope:` lines out of hand-written
  verdict evidence: `go.sh --trust-reviewed` refuses a record that has them (exit
  5), so one written so by mistake is rewritten under the same qid. A judge that
  read only a part must write them, and `go.sh` then refuses that record as merge
  trust.
- **A judge reads the PR at its head sha, never FETCH_HEAD**: parallel
  judges share one checkout and each `git fetch` overwrites `FETCH_HEAD`. Tell the
  judge to check `gh pr view <N> --json headRefOid` equals the dispatched head,
  check `git cat-file -t <sha>` prints `commit` (a bare `git fetch origin` if not,
  never a refspec fetch: the primary-checkout guard refuses it), then read with
  `git diff origin/main...<sha>` and `git show <sha>:<path>`; never FETCH_HEAD.
- **Start an ordinary first or trust judge at Opus**: Sonnet is only for the
  re-judge of a later push whose delta classifies `finding` (below). The generator sets the
  effort too, and the dispatch object always carries it: a judge with no PR and no head under review runs at medium, and so does
  an Opus first judge of a PR whose diff from its merge base with origin/main touches
  no path of origin/main's trust list and no file under a hooks/ directory (operator ruling, 2026-11-28).
  A trust-path or hooks judge, a trust delta, a judge whose diff cannot be read, a finding delta and a spec
  carrying `"trust": true` (an optional boolean for a no-PR question you mark trust-grade, such as a hook
  design question) run at high. For a T3 or API judge the approval check accepts medium for the first verdict
  of a change classed non-trust whose diff it can read and that touches no trust-list, core, guardrail or
  hooks file, and for a finding re-judge of such a change; everything else, and a lane verdict that names a
  provider or comes from a T3 thread, needs high. A helper judge's record, and any other lane verdict, count at
  medium when the change can be read and touches none of those files. A high Opus judge opens its prompt with `ROUTE: judge first trust [<head>]`
  or `ROUTE: judge re-judge trust <head>`, which routes row J0; a hand-written `judge` or `judge-ro` call at
  high with no such line is denied by `guard-subagent-model.sh`. Escalate only
  when a judge returns above-my-tier
  (`bash scripts/handover/chief-kit/judge-ladder.sh next-tier <tier>`; Fable's next
  rung is the operator). Spend each convening with `judge-ladder.sh convene <seat>
  opus` first (a Sonnet seat is `convene <seat> sonnet --delta finding`; it refuses
  without that context): a per-seat, per-window budget refuses (rc 3) once spent, because a
  dispute that triggers a convening mints work on the scarcest usage budget. A finding class of
  `guard-no-fire` or `invariant-regression` skips the ladder and the budget:
  `judge-ladder.sh breakglass <class>` routes it to the operator at once.
- **A per-page docs review is a helper, not a judge**: it goes to `sonnet` per the
  helper table in [`running-a-chief.md`](../running-a-chief.md#helper-subagents).
- **A clean merge of main keeps the recording and the lane verdict**: ready-check items 22 and 25 accept one
  made at an earlier head on the first-parent line when `clean-merge-forward` proves the way to this head and
  the merged main commit is in the base GitHub names. A conflict solved by hand, also in a version line or a
  table row, keeps nothing. A judge's yes for GitHub tests still names the exact head.
- **A later push needs a judge, unless it only merges main cleanly**: a GO counts for the exact head the
  judge read. After a judge's GO,
  `bash scripts/handover/chief-kit/delta-class.sh --qid <qid> <judged head> <new head>`,
  run in the checkout holding both commits, prints one word and always exits 0:
  `trust` (a changed file, either name of a rename, matches `scripts/ci/ci-trust-paths.txt`
  on `origin/main`), `finding` (the delta rewrites the lines of a finding the judge named, or of a
  CR-ledger finding at the judged head, or a merge in the delta has a non-empty remerge-diff, a
  resolved conflict, checked after every fail-closed read) or `none`. A trust hit wins over a
  finding hit, and any read error (unknown sha, unreadable trust list, verdict or ledger, bad
  regex) prints `trust`, never `none`. The judge names its findings in the verdict file as `finding: <path>[:<n>[-<m>]]` lines
  (no line numbers means the whole file; the line holds nothing else, and any other line starting
  `finding:` reads `trust`); a NO-GO that names none classifies `finding`.
  All three get a judge. The one exception is a `none` whose new head is a clean merge of main into the
  judged head: `bash scripts/cr/review-round.sh clean-merge-forward <judged head> <new head>` exits 0 and
  prints the merged main commit (git's own merge of the two gives the same tree, byte for byte). A test-only
  or comment-only commit, a version bump and a resolved conflict all need a judge. For the clean merge, first write the
  evidence file with the Write tool under `/tmp/claude-<uid>/` (a heredoc, `printf` or redirect
  is refused): plain lines, for example the `delta-class.sh` output, and none of the lines the
  writer refuses (`model:`, `effort:`, `delta:`, `prior:`, `flipped:` and the rest). Copy `<m>`
  and `<e>` from the `model:` and `effort:` lines of the judged head's verdict record (the flags
  rule above). Then record the no-op with one plain command at the main checkout's root (no `cd`,
  `&&`, `;`, pipe or redirect):
  `bash scripts/handover/chief-kit/write-verdict.sh <qid> GO <new head> --pr <n> --evidence-file <path> --delta-noop <judged head> --model <m> --effort <e>`.
  There the relative path names the main checkout's own copy, which `guard-pr-check-literal.sh`
  requires (the writer itself ignores the cwd), and it matches the project allow rule, which
  resolves before the classifier. The fallback is
  `bash <primary checkout>/scripts/handover/chief-kit/write-verdict.sh` with the same arguments;
  it matches no allow rule, so in auto mode the classifier decides it. If both spellings are
  refused, dispatch an ordinary judge with `"delta_class": "none"` (Opus), never a
  `finding` brief. The writer re-runs the classifier, refuses
  (exit 2) unless it prints `none` and the merge is proved, and signs `delta: no-op`, `delta-judged: <sha>`,
  `delta-class: none` and `delta-main: <main commit>` into `verdicts/<qid>/delta-noop-<head>.md`. The judged head must carry the
  qid's signed GO; a no-op is never itself a judged head, so each later push is classified against
  the last real judge and the delta stays cumulative. `go.sh --trust-reviewed` re-runs the
  classifier and the merge proof whenever a head's only GO is a no-op and refuses (exit 10) unless both
  hold; `merge-on-green.sh` asks again at the merge (exit 17). The merge command also refuses when the merged main commit is not in the base GitHub names for the pull request, or when that base cannot be read or is not held here (`git fetch origin`); `go.sh` and `write-verdict.sh` do not ask. A record with no `delta-main:` line is from
  before this rule and no longer carries. A no-op never stands in for the critics: `review-round.sh judge-go`
  refuses it. "is not a clean merge of main" on a head that is one means `origin/main` here is old: run
  `git fetch origin`. When only conflict-free merges of `origin/main` separate a head from the judged one,
  main changed none of the branch's files and the judged GO is from a strong-class judge,
  `go.sh --trust-reviewed` writes the no-op itself. The judged record's `repeat-ruling:`, pushback and
  deferral lines do not count at that head.
  **A delta judge may run on Sonnet**: the re-judge of a LATER push whose
  `delta-class.sh` prints `finding` opens its prompt, as the first line, with
  `ROUTE: judge re-judge finding <the head sha it judges, 7 to 40 lowercase hex>` (row J2), and
  `guard-agent-model.sh` then allows `model: sonnet` on a `judge` or `judge-ro` dispatch with no
  `REASON:` line (it echoes `agent-model-delta-judge: …` on stderr). The old `DELTA-JUDGE:` and
  `ESCALATION:` lines are retired: neither counts, and a call that carries only one is denied with
  the ROUTE form named. The line rescues Sonnet only: haiku and
  fable stay denied. The first full judge of a PR keeps Opus, and so does a delta that prints
  `trust`: the guard only reads the declaration and cannot check the class, so the chief does.
  **Do not pick the model by hand**: `gen-judge-brief.py` classifies a re-judge itself. For a spec
  with `pr` and `head` it finds the PR's last real judge record on another head in the harness
  bucket (no-op and chief-go records skipped) and runs
  `delta-class.sh --qid <its qid> <that head> <head>` in the current checkout, so run it in the
  checkout that holds both commits. Leave `delta_class` out: `finding` runs on Sonnet with the
  `ROUTE: judge re-judge finding <head>` first line (takes no `tier`, refuses another model), `trust` keeps Opus, and
  `none` is dispatched like a first judge (Opus, medium, the whole change), except a clean merge of main,
  which is refused with the `--delta-noop` line to run instead. A delta after a NO-GO that prints
  `none` counts as `finding`, since a NO-GO head cannot carry a no-op. A declared
  `"delta_class": "finding"` that the classifier prints as `trust` is refused.
  `"delta_class": "none"` is only for the fallback above, when both no-op spellings are refused: it
  dispatches an Opus judge and is refused when the classifier prints `trust` or `finding`. With no
  earlier judged head, or records it cannot read, the spec is used as given (a first judge keeps
  Opus).
  **A re-judge at a later head after a class NO-GO reuses that NO-GO's qid** (write the GO into the
  qid that holds the current NO-GO, as `judge-<head>.md` beside it): the panel route reads the GO's
  `layer-decision:` line only from a qid that holds a current NO-GO, so a GO in a fresh qid is not
  read.
  **A re-judge at the SAME head, meant to supersede a NO-GO there**, goes through `--dispatch-json`
  with the NO-GO's qid in the spec's `supersedes` list and a **fresh qid** of its own (a qid never
  flips its own NO-GO). It works only when that NO-GO was written with `--cause ci`,
  `--cause outside-code`, `--cause authority` or `--cause thin-question` (the judge lacked material to rule); a `defect`
  NO-GO, or one with no cause, stands until a new head, and the
  generator refuses the key. For an `authority` NO-GO (its only blocker was a ruling the operator has since given), the
  spec also carries `ruling`: the decision id, as a whole number, of a row `rulings-in-force.jsonl` holds; the generator
  renders it as `--ruling <id>` and the GO's evidence says why that ruling settles the blocker. A `ruling` with no
  authority NO-GO, or an authority NO-GO with no `ruling`, is refused. The generator pins each named record by its sha256 in the judge's
  `write-verdict.sh` line (`--supersedes <qid>/<name>:<sha256>`); never hash or type that line by
  hand. Rules: `docs/internals/validation-gates.md` ("A judge GO over a NO-GO at the same head").
- **No judge without a real use**: `gen-judge-brief.py` refuses a head whose packet (`review-packet.md` in the root
  of the branch's worktree, or the file the spec's `packet` key names) names no real use at that head, or no run line
  for a changed test. Rules: `scripts/cr/real-use.py`. A run that shows only test suites is not a real use. A branch
  cut before the rule reached main is not held to it.
- **A worker's `JUDGE-REQUEST <pr> <head>` is prepared in ONE call**:
  `bash scripts/handover/chief-kit/judge-request-prep.sh <pr> [<head>] --chief <your session>`
  (`<head>` may be a short sha of 7 to 39 hex characters, which must be a prefix of the PR's live
  head, or left out to judge the live head; `--letter <L>` prefixes the qid; a re-judge takes
  `--supersedes <qid>` (repeatable), `--ruling <id>`, `--delta-class <class>` and
  `--rejudge-reason <text>`, which the generator judges)
  first runs `ready-check.sh --observe` on a pushed head and refuses while anything needing no
  judgment is open (checks red, cancelled or missing, paperwork), naming every gap at once; a
  check that still runs or has not registered is printed as open and does not stop it; then it
  reads the worker's request bullet from the worker documents your fleet manifests name (with no
  bullet, a T3 worker or a PR outside the manifests, it judges the live head and says so on
  stderr), checks the PR is still at `<head>`, writes the spec (first free qid `[<L>]j<pr><letter>`,
  ticket from the PR title), runs `gen-judge-brief.py --dispatch-json` (which classifies the delta) and prints one
  block: `class:` (`first`, `trust` or `finding`), `brief:` (the judge's prompt as a file) and
  `agent-input:` (the Agent object). Pass the `agent-input` object unchanged as the Agent call;
  do not run `delta-class.sh` or the generator first. A moved head or a short head that does not match it, a title
  with no ticket key, a same-head NO-GO with no re-judge flag or a clean merge of main exits non-zero with ONE reason line (for
  the merge the generator's line names the `--delta-noop` write to run); fix that, never hand-build
  the spec around it. It reads no judge-desk file and writes none, so the desk's shadow record is
  not touched. The generator paragraph below is what it runs.
- **Dispatch an in-process judge from the generator's object, never by hand**:
  `python3 scripts/handover/chief-kit/gen-judge-brief.py <spec.json> --chief <you> --dispatch-json`
  prints ONE Agent input object (`description`, `subagent_type: "judge-ro"`, `model`, `prompt`,
  `run_in_background: false`; diagnostics on stderr). A branch with no PR yet (past the review-round cap) takes
  `branch` + `head` in the spec instead of `pr`: the judge's write line is a branch GO (`--branch`, no `--pr`).
  Once the PR is open from that branch at that head, `write-verdict.sh <qid> GO <head> --bind --pr <n>` ties that
  GO to it, for an API judge and for a T3 judge; a launch without `pr=` counts only there. It needs exactly one
  judge under the route number. A second judge asked for in the same way at the same head gets the same number, and
  then neither GO counts, so `launch-record.sh` refuses the second T3 record. When a second one is needed, ask the router with `--phase re-judge`: that gives another number;
  launch it with `--pr` once the PR is open. A T3 judge launched without `pr=` counts only when it was asked with
  `--phase first` and `--delta-class trust` or `non-trust`, both written out: a judge that reads the whole branch at a
  new head is a first ask. The chief who launches a T3 judge asks the router by hand, so that chief writes both:
  `node scripts/lanes/route.mjs ask --kind judge --phase first --delta-class trust --head <sha> --record` (`non-trust`
  when the diff touches no trust path and no hook). When a word was missing, ask again with both words and every other
  option of the first ask, such as `--exclude-family`, and write the launch of the same judge thread under the new
  route number; if that judge has read the whole branch, it signs again under a new qid, and `--bind` names that qid.
  The writer refuses the old qid, because its GO holds the old route number. A T3 judge always signs with
  `--thread-id`, `--provider` and `--route-id`.
  A judge that read only a part says so on a line of its evidence that starts with `delta-scope:`,
  `delta-from:`, `delta-judged:`, `bound-from:` or `reviewed-head:`. Capitals, spaces or tabs around the name and
  carriage returns change nothing, and no GO with such a line binds. A T3 branch GO signs the repository it is
  for as `origin:`. One without that line, signed before the line existed, does not bind for a judge instance of the
  routing table: the same judge signs it again.
  Pass that object unchanged as the Agent
  call: do not rebuild the model or copy marker lines yourself. Its `model` is the alias
  `opus`, `sonnet` (finding delta) or `fable`; Fable needs an `escalation_reason` in the spec
  that passes `scripts/guardrails/agent-model-policy.json` and is rendered as the
  `REASON:` line, Haiku is refused, and any other id is refused rather than guessed.
  Dispatch mode writes no bucket document, queue lock or RESUME file, so a rerun for the same
  qid is safe; for a spec with `pr` and `head` (and without `--no-persist`) it writes one file,
  the judge's pending marker `judge-pending/<pr>.<head>.<qid>` in the GO scope dir, before it
  prints the object, and a rerun re-marks the head, which holds it until the rerun's own
  verdict. When the marker cannot be written it prints nothing and exits 1. A pending judge
  holds the automatic GO at its head and at every other head of the PR (`ESCALATE auto-go 5
  judge-pending`). At its own head only its verdict there clears it; at another head, a real judge
  GO at the current head, or between the two, clears it too. One still open at 60 min is
  `DUTY judge-stale`. The prompt carries a fresh RETASK nonce with the direct-parent rule and
  a distinct `JUDGE-BRIEF: <nonce>` line: declared generator provenance, not proof the generator
  ran. `guard-agent-model.sh` only warns (additionalContext) on a judge call without it, and the
  digest counts marked and unmarked judge calls. Without `--dispatch-json` the generator writes
  the headed-session RESUME brief as before (its last stdout field is `model=<id>`).
- **A judge with no verdict also stops a GO by hand** (`go.sh` exit 13). For a dead judge, send the
  same spec out again with the command `go.sh` prints: a new qid leaves the old marker open. A broken or
  misnamed marker is the chief's to remove, after reading it, by the full path the refusal prints.
- **Never leave the model out of a judge call**: after an `agent-model-deny`, re-dispatch with
  the explicit model the deny names (`opus` for a judge, `sonnet` only with a
  `ROUTE: judge re-judge finding <head>` first line). `guard-subagent-model.sh` denies a dispatch with no model, so omitting it is not a
  remedy.
- **A deferred Critical or Important finding needs a disposition before GO**:
  past the round cap such a finding is never dropped. `go.sh` runs
  `cr-disposition.sh check <pr> <head>` and refuses (exit 9) while any
  Critical/Important on the PR's branch is deferred with no valid disposition at that head.
  Each one is (a) **fix-here**: fixed in this PR, so the finding's own ledger verdict must
  read fixed or disproved; or (b) **follow-up:<KEY>**: merge now with the follow-up
  ticket already filed, and only if the merge cannot break main (CI green at the
  head, no data loss, no weakened guard). **Who decides:** a Critical always needs a
  judge; an Important on a trust-path PR needs one too; any other Important may take
  the chief.
  - **A judge rules a follow-up in its own verdict.** Its signed GO at the head carries,
    inside `## Verdict` (above the first `## ` heading of its evidence), one line per
    deferral it rules: `<fid>@<fhead> follow-up:<KEY> attest:ci-green,no-data-loss,no-weakened-guard`.
    `cr-disposition.sh check` finds that line itself in the GO of any qid that rules GO
    at the head, unless a judge holds a NO-GO for the PR at or after it. The chief writes
    no row for a judge's ruling and never a row in a judge's name.
  - **Brief the judge with the deferral:** copy `<fid>@<fhead>` from the check's `[OPEN]`
    line and the finding's deferred key into the judge's question in that line's form.
  - **When you persist a judge's record by hand** (its write was refused, above), the
    evidence file is the judge's evidence verbatim, without its verdict line, with its
    ruling lines kept above the first `## ` heading; add no ruling line the judge did not
    write. If the classifier refuses that write, re-dispatch the judge to persist its own
    record.
  - **The chief still records** `fix-here`, and a follow-up for an Important off a trust
    path, with `bash scripts/handover/chief-kit/cr-disposition.sh record <pr> <head> <fid>@<finding head> fix-here|follow-up:<KEY> --source chief [--attest ci-green --attest no-data-loss --attest no-weakened-guard]`
    (a follow-up needs all three attests or it is refused).
  - **Coverage only:** when `ready-check.sh` item 7 refuses a deferral's key because its
    carry rule does not reach it (an earlier-head finding with a finding row at a later
    head), record a `--source chief` follow-up row with the three attests. Item 7 reads it
    for the key. It is coverage, not the disposition: it never clears a Critical or a
    trust-path Important by itself, and it does not block a judge's ruling.
  A `WAKE ready … disposition=open:<n>` already ran that same check at the
  READY head (`ok` = it passes): open findings need their disposition before GO.
