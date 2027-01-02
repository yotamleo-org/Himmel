// The one list of how a change ships: its steps, what can go wrong, where it can end, and which workflow belongs where.
// Every drawing of the way takes its names, order and ways back from here. tests/status-flow-list.test.ts compares the list with the files it was read from.

/**
 * A step. s: one sentence. go: what must be true to go on. out: when it is done. long: how long it takes, measured on 1 January 2027.
 * ins: the rows inside it, top to bottom; n: [id, name, more] side by side; par: at the same time; lane: one below the other beside them.
 * fix: this step is being repaired; it goes when the repair is on main. read: a file this was read from, and a text that must still stand in it.
 */
export const STEPS = [
  { id: "ready", c: "todo", t: "Ready to start", s: "Nothing blocks the ticket any more. One worker takes it.", go: "one worker takes it",
    who: "The chief", where: "In the ticket list", out: "A worker takes it",
    ins: [{ n: [["backlog", "Backlog", "written down, nobody works on it"]] }, { n: [["free", "Ready", "nothing it waits for is open"]] }],
    read: [["scripts/config-ui/status-model.ts", "todo/ready"]] },
  { id: "build", c: "agent", t: "Build and prove", s: "First a test that fails. Then the change that makes it pass.", go: "the proof is there",
    who: "One worker, until it is on main", where: "Its own copy of the code", out: "The test passes and it was shown to work", long: "Half are uploaded 18 minutes after the first saved version",
    ins: [{ n: [["test", "Write a test that fails", "it shows what is wrong or missing"]] }, { n: [["change", "Change the code until it passes"]] }, { n: [["small", "Lint and secret scan", "on the changed lines"]] }, { n: [["run", "Run the tests of that piece", "once, on a test machine"]] }, { n: [["show", "Show that it works", "a recording from before and after"]] }],
    read: [["AGENTS.md", "Change it together with a test"]] },
  { id: "read", c: "built", t: "Code review and judge", s: "One reviews the diff for bugs. One checks it against the ticket.", go: "both found nothing",
    who: "Two others, never the worker", where: "On the finished version, read only", out: "Each says “none”",
    ins: [{ par: 1, n: [["reader", "Code review", "reviews the diff for bugs"], ["judge", "Judge", "does it do what the ticket asks?"], ["guard", "Security review", "for hooks, guards and merge checks"], ["second", "Second opinion", "when asked, stops nothing"]] }, { n: [["none", "Each says “none”"]] }],
    read: [[".claude/agents/reader.md", "none"], [".claude/agents/judge.md", "none"], ["scripts/ci/ci-trust-paths.txt", "scripts/guardrails/"]] },
  { id: "upload", c: "review", t: "Upload", s: "A last look for secrets and private words. Then it goes to GitHub.", go: "everybody can see it",
    who: "The worker", where: "This computer, then GitHub", out: "The pull request is open", long: "The check takes half a minute",
    ins: [{ n: [["pre", "Check before the upload", "secrets, private words, proof line"]] }, { n: [["push", "Send it to GitHub"]] }, { n: [["open", "Open the pull request"]] }],
    read: [["scripts/cr/pr-check-prepublish.sh", "UPLOAD ALLOWED"]] },
  { id: "checks", c: "checks", t: "Checks", s: "GitHub looks at it from seven sides at once.", go: "all seven are green",
    who: "GitHub", where: "GitHub’s machines", out: "All seven are green", long: "Half are green in 6 minutes, nine of ten in 12",
    ins: [{ par: 1, n: [["secret-scan", "Secret scan"], ["leak-classes", "Leak check"], ["security-scan", "Security scan"], ["lint", "Lint"], ["lockfile-release-age", "Age of packages"], ["codeowner-review-gate", "Your approval", "outside or robot only"]], lane: [["pick", "Pick the tests of this change"], ["part", "Run them in parts"], ["tests", "Every part is green"]] }, { n: [["green", "All seven green", "another check that runs must be green too"]] }],
    read: [[".github/workflows/pr.yml", "name: tests"], [".github/workflows/codeowner-review-gate.yml", "name: codeowner-review-gate"], [".github/workflows/lockfile-release-age.yml", "lockfile-release-age:"]] },
  { id: "merge", c: "go", t: "Merge", s: "A small program puts it on main, once it is reviewed and green.", go: "on main", fix: 1,
    who: "The chief, then the merge service", where: "The chief’s computer", out: "It is on main", long: "Once handed in: half in 4 minutes, nine of ten in 15",
    ins: [{ n: [["wait", "Waits for the chief", "green and reviewed"]] }, { n: [["hand", "Handed in", "looked at every 4 minutes"]] }, { par: 1, n: [["q1", "Reviewed?", "“none” for this version"], ["q2", "Free?", "not on the hold list"], ["q3", "Unchanged?", "no clash with main"], ["q4", "Green?", "nothing red or running"], ["q5", "Security reviewed?", "for protected files"]] }, { n: [["main", "On main", "part of Himmel now"]] }],
    read: [] },
  { id: "full", c: "done", t: "Full test", s: "After each merge, one run at a time, and once a night: every test there is.", go: "every test passed",
    who: "GitHub", where: "GitHub’s machines", out: "Everything passed", long: "16 to 39 minutes",
    ins: [{ par: 1, cap: "two kinds", n: [["tree", "Quick checks", "of everything, after each merge"], ["start", "After each merge", "one full test at a time, and one at night"]] }, { n: [["all", "Every test there is", "a failed part is tried once more"]] }, { n: [["ok", "Main is green"]] }, { n: [["ticket", "The ticket is closed", "once an hour, by itself"]] }],
    read: [[".github/workflows/main-full.yml", 'if [ "$count" -eq 0 ]'], [".github/workflows/main-sweep-red.yml", "rerun-once"], [".github/workflows/main-tree-checks.yml", "run-tree-invariant-suites.sh"]] },
  { id: "release", c: "go", t: "In a release", s: "The next update brings it to everybody.",
    who: "The chief, then GitHub", where: "GitHub", out: "It is in the user’s update",
    ins: [{ n: [["note", "Write the release note", "a change of its own"]] }, { n: [["tag", "Mark the version"]] }, { n: [["pack", "Pack it and publish it", "then load it again and compare"]] }, { n: [["update", "The user’s update takes it"]] }],
    read: [[".github/workflows/release.yml", "tags: ['v*']"], ["scripts/himmel-update.sh", "_channel_follow"]] },
];

/**
 * The gates between the code and main, in the order a change meets them. rows: where each stands in the steps above. state: the box of the chart it opens.
 * waits: [the box whose number waits here, what that number counts]; a text alone when another gate counts it.
 */
export const GATES = [
  { id: "small", rows: ["build.small", "upload.pre"], state: "build", t: "Lint and secret scan", d: "Linters, secret scan and private words on the changed lines.", who: "A script on the author’s machine, and again on GitHub", waits: "counted with the proof" },
  { id: "proof", rows: ["build.run", "build.show"], state: "build", t: "Proof", d: "The test fails before the change and passes after it. A recording shows it end to end.", who: "The author, on a test machine", waits: ["build", "in progress or being proven"] },
  { id: "review", rows: ["read.reader"], state: "review", t: "Code review", d: "Reviews the diff for bugs. Cross-family: a different model family than the author.", who: "A reviewer agent, read-only", waits: ["review", "being reviewed"] },
  { id: "judge", rows: ["read.judge"], state: "review", t: "Judge", d: "Does the diff do what the ticket asks, and does the proof show it?", who: "A second agent, read-only", waits: "counted with the code review" },
  { id: "security", rows: ["read.guard"], state: "review", t: "Security review", d: "Only for hooks, guards and merge checks: is the protection still as strong as before?", who: "A third agent, read-only", waits: "counted with the code review" },
  { id: "checks", rows: ["checks.green"], state: "checks", t: "GitHub checks", d: "Affected tests, lint, secret and security scan, age of dependencies.", who: "GitHub Actions, seven required checks in parallel", waits: ["checks", "running"] },
  { id: "merge", rows: ["merge.q1", "merge.q2", "merge.q3", "merge.q4", "merge.q5"], state: "queue", t: "Merge", d: "Is this exact head reviewed and green, not on hold, and free of conflicts?", who: "The merge service", waits: ["queue", "handed in"] },
];

/** What can go wrong. at and row: where it happens. to and toRow: where it comes back in. lab: on the line out. ret: on the way back. foot: the short form. more: only where everything is shown. */
export const WRONG = [
  { id: "hold", at: "ready", row: 1, to: "ready", lab: "blocked", t: "On hold", d: "Waits for another ticket, a file or a decision.", ret: "when it is free again", foot: "waits until it is free" },
  { id: "still", at: "build", row: 3, to: "build", toRow: 1, lab: "still red", t: "Not there yet", d: "The worker changes the code again.", ret: "back to the change", foot: "the worker tries again" },
  { id: "refused", at: "upload", row: 0, to: "upload", lab: "refused", t: "Upload refused", d: "Nothing has left the computer. The worker repairs it.", ret: "checked again", foot: "nothing leaves the computer, the worker repairs it" },
  { id: "draft", at: "upload", row: 2, to: "upload", lab: "not ready", t: "Draft", d: "Others can see it, but it is not meant for main yet.", ret: "when the worker says it is ready", fix: 1, more: 1 },
  { id: "new-version", at: "checks", row: 0, to: "checks", lab: "newer one", t: "New version", d: "The worker sends a better version. The old run stops. It happens most often.", ret: "the checks start again" },
  { id: "red", at: "checks", row: 0, to: "build", lab: "red", bad: 1, t: "A check is red", d: "The worker repairs only that, half within 6 minutes. The reviewer looks only at the repair.", ret: "back to the worker, short re-check", foot: "the worker repairs it, then a short re-check" },
  { id: "approval", at: "checks", row: 0, to: "checks", lab: "needs you", t: "Waits for you", d: "Only a change from outside or from a robot.", ret: "approved, the check runs again", more: 1 },
  { id: "clash", at: "checks", row: 1, to: "build", lab: "same lines", bad: 1, t: "Clash with main", d: "Main changed the same lines. The worker joins both. A plain join needs no new look.", ret: "back to the worker", fix: 1, foot: "the worker joins both" },
  { id: "finding", at: "read", row: 0, to: "build", lab: "found something", t: "Finding", d: "The worker repairs it. The checks run again, then only the one who found it looks again.", ret: "back to the worker, short re-check", foot: "the worker repairs it, the finder looks again" },
  { id: "after", at: "merge", row: 0, to: "merge", lab: "not yet", t: "Waits for another change", d: "It builds on one that is not on main yet.", ret: "when that one is on main", fix: 1, more: 1 },
  { id: "back", at: "merge", row: 2, to: "merge", toRow: 1, lab: "one no", t: "Handed back", d: "The chief gets the reason in one line.", ret: "handed in again", foot: "back to the chief, with the reason" },
  { id: "redmain", at: "full", row: 1, to: "full", toRow: 0, lab: "red", bad: 1, t: "Main is red", d: "One worker repairs it. Other changes keep going in.", ret: "the repair starts it at once", foot: "one worker repairs it at once" },
  { id: "takeback", at: "full", row: 1, to: "build", lab: "or undo it", bad: 1, t: "Taken back", d: "The chief takes the change off main, when that is safer than a repair.", ret: "comes again as a new change", fix: 1, more: 1 },
  { id: "ticket-open", at: "full", row: 3, to: "ready", lab: "not all", t: "Work left on the ticket", d: "The change was one part of it.", ret: "the ticket is free for the next part", more: 1 },
  { id: "release-red", at: "release", row: 2, to: "release", toRow: 1, lab: "failed", bad: 1, t: "Publishing failed", d: "GitHub raises an alarm.", ret: "the chief runs it again", foot: "the chief runs it again" },
];

/** Where a change or a ticket can stop for good. */
export const ENDS = [
  { id: "letgo", from: ["build", "checks", "merge"], t: "Let go", d: "From Build, Checks or Merge. Closed without a merge, with the reason in one line." },
  { id: "nochange", from: ["ready"], t: "Closed without a change", d: "From Ready to start. The ticket was wrong, double or already done." },
];

/** Every workflow file: the step it belongs to with what starts it and its jobs ("job<the jobs it waits for"; none named: every test there is), or why it stands beside the way. */
export const WORKFLOWS = {
  "pr.yml": { at: "checks", starts: "pull_request workflow_dispatch", jobs: "secret-scan leak-classes security-scan lint pick go<pick part<pick whole-lint<pick arch-package<pick program<pick model-run<pick models<model-run tests<pick,part,go,whole-lint,arch-package,program started-results<secret-scan,leak-classes,security-scan,lint,tests" },
  "codeowner-review-gate.yml": { at: "checks", starts: "pull_request pull_request_review merge_group", jobs: "gate" },
  "lockfile-release-age.yml": { at: "checks", starts: "pull_request merge_group workflow_dispatch", jobs: "lockfile-release-age started-results<lockfile-release-age" },
  "config-ui-e2e.yml": { at: "checks", starts: "pull_request workflow_call workflow_dispatch schedule", jobs: "part e2e<part" },
  "socket-scan.yml": { at: "checks", starts: "pull_request workflow_dispatch", jobs: "scan" },
  "core.yml": { at: "checks", starts: "pull_request workflow_call workflow_dispatch schedule", jobs: "plan race<plan test<plan packages<plan,race build" },
  "controlplane.yml": { at: "checks", starts: "pull_request workflow_call workflow_dispatch schedule", jobs: "controlplane-test" },
  "main-full.yml": { at: "full", starts: "push:main schedule", jobs: "count" },
  "ci.yml": { at: "full", starts: "workflow_dispatch merge_group" },
  "main-tree-checks.yml": { at: "full", starts: "push:main workflow_dispatch", jobs: "tree-checks" },
  "main-sweep-red.yml": { at: "full", starts: "workflow_run:CI workflow_dispatch", jobs: "main-sweep-red rerun-once<main-sweep-red" },
  "release.yml": { at: "release", starts: "push:v*", jobs: "tarball" },
  "before-after.yml": { beside: "says on each pull request whether a before and after is attached, and stops nothing" },
  "core-release.yml": { beside: "publishes the program himmel on its own tag" },
  "lint-results.yml": { beside: "keeps the lint results of main for the next full run, and reads every file when a change raises a lint program" },
  "queue-touched.yml": { beside: "only for a merge queue, and none is switched on" },
  "workflow-red.yml": { beside: "opens the alarm when a run beside the way is red" },
  "os-verify.yml": { beside: "by hand, a test on a Mac of GitHub" },
  "proofs-nightly.yml": { beside: "nightly" },
  "install-daily.yml": { beside: "nightly" },
  "knockout-gate.yml": { beside: "nightly" },
  "docs-check.yml": { beside: "nightly" },
  "pages.yml": { beside: "publishes the website" },
  "ci-image.yml": { beside: "builds the test machine" },
  "fork-drift.yml": { beside: "nightly" },
  "jira-live.yml": { beside: "by hand or nightly" },
  "model-nightly.yml": { beside: "nightly" },
  "phase-program.yml": { beside: "nightly, proposes the built program of the safety checks" },
  "snyk-weekly.yml": { beside: "weekly" },
  "test-record.yml": { beside: "nightly" },
  "timing-daily.yml": { beside: "nightly" },
  "update-proposals.yml": { beside: "nightly, opens one pull request per outdated skill" },
  "vm-runner-probe.yml": { beside: "by hand" },
};

/** The seven checks without which nothing reaches main, each with the workflow that gives it. The rule itself stands in GitHub's settings. */
export const REQUIRED = {
  "secret-scan": "pr.yml", "leak-classes": "pr.yml", "security-scan": "pr.yml", lint: "pr.yml", tests: "pr.yml",
  "codeowner-review-gate": "codeowner-review-gate.yml", "lockfile-release-age": "lockfile-release-age.yml",
};

/** One entry by its name: a step ("read"), a row inside a step ("merge.hand") or something that can go wrong ("clash"). */
export function entry(name) {
  const [id, row] = name.split("."), step = STEPS.find((s) => s.id === id);
  if (!row) return step ? { step: id, t: step.t, d: step.s, fix: step.fix } : ((w) => w && { step: w.at, t: w.t, d: w.d, fix: w.fix, to: w.to, ret: w.ret })(WRONG.find((w) => w.id === id));
  const hit = step?.ins.flatMap((r) => [...r.n, ...(r.lane ?? [])]).find((n) => n[0] === row);
  return hit && { step: id, t: hit[1], d: hit[2] ? `${hit[2][0].toUpperCase()}${hit[2].slice(1)}.` : step.s };
}
