# Worker preface section — shell shapes, denials, sandbox, suites

Read on demand: `worker-preface.md` names this file when a command is refused or before running tests. Moved verbatim from the preface.

## Shell shapes and denials

- **Ship steps are typed exactly as their allow rule is written — no quotes,
  no `VAR=` prefix, no `cd … &&`, no compound operators, no `$(…)`.** A
  relative gate script is `bash scripts/cr/X.sh <args>`, never
  `bash "scripts/cr/X.sh"` and never `bash "$HIMMEL_REPO/..."` — the quote or
  the `$VAR` alone sends an otherwise-correct call to the classifier. The few scripts anchored to the primary checkout's absolute
  path instead (the merge, the CR-marker clear, below) are named as
  exceptions where they appear; everything else stays relative and unquoted.
  The matcher bails on all these shapes and a refused compound runs
  **nothing**.
- **A shape denial → rewrite as one literal command per write** (absolute
  binary, no vars, no loops, body via file) **and retry once; a classifier
  denial on a loop shape is a shape denial**. N writes = N
  separate Bash calls. A recipe that drops a meaning-bearing prefix (a
  `JIRA_BASE_URL=` / `JIRA_BOARD_ID=` target) is not a retry — ask the chief.
- **Resolving a review thread** (fixed, deferred or rejected) goes through the
  one sanctioned path, one literal call per thread, never a loop:
  `node <primary>/plugins/himmel-gh/lib/thread-resolve-action-cli.mjs --owner <o> --repo <r> --number <pr> --thread-id <PRRT_…> --reason "fixed <sha>"`
  (or `--reason "followup HIMMEL-<n>"` / `--reason "rejected <why>"`).
  `<primary>` is the primary checkout, the value of `$HIMMEL_REPO`, typed
  out as an absolute path: never a relative path, your worktree's path,
  `$CLAUDE_PROJECT_DIR` or the variable itself. That spelling, with the
  reason in double or single quotes, is auto-allowed for `yotamleo-org/Himmel`.
  A relative or worktree spelling, or a reason outside the three forms (a
  disproved finding is `rejected <why>`), is denied with the corrected
  command: retry that once. The CLI refuses without a valid reason, posts
  the reason as a thread reply, and resolves only after the reply lands. If
  the corrected call is denied too, send the chief
  `BLOCKED resolve <pr> <thread ids>` and do not retry: the chief
  verifies each thread against the head and resolves it itself.
- **A PR comment you write yourself** (`gh pr comment --body-file`, or a
  thread reply through `/gh-pr-reply`) opens with an attribution callout, with
  the reply below it and outside the note. The comment posts under the
  operator's account, so the callout is the only sign an agent wrote it:
  `> [!NOTE]` then `> 🤖 **<model> responding on behalf of <gh login>**`.
  `<model>` is the `model=` id of your LIVE bullet; never guess it. Write the
  final body to a file and check it with
  `bash scripts/handover/chief-kit/bucket-gitleaks.sh <file>` before posting:
  pass that file to `--body-file`, or its exact text as `/gh-pr-reply`'s body.
  Lead with the conclusion, cite the file:line, check or output, and keep
  verified fact apart from judgement. Two kinds of comment carry no callout: a
  marker comment whose first line a script parses (`CLOUD-DONE`,
  `CLOUD-BLOCKED`), and the thread-resolve reply above, whose body the CLI
  builds from the reason and posts before it resolves the thread (tstack
  leaving-pr-comments @ 7de017b3 :8-24, :35-44).
- **Never pipe into a gate script.** Write the input to a file with `Write`,
  then pass it as an argument if the script takes one; otherwise pipe into
  the bare unquoted literal only — never `printf ... | bash "..."`.
- **Editing or searching a file that merely names a seam variable** (an
  `unset` or `-u` beside a `scripts/` path in the command text) is refused by
  `block-chokepoint-env-prefix` as if it were an env prefix. Use the Edit
  tool, or `Write` the script to your scratchpad and run it as
  `python3 -I <file>`; do not reshape the refused command.
- Where the `/pr-check` skill itself prints a command to run, its spelling
  wins over this section — it is kept in sync with its own allow rules.
- **Two refusals of one command → `himmel-ops:stuck-playbook`, then `BLOCKED`
  to the chief.** Never reshape a command to dodge a guardrail, and never try
  a third spelling.
- A classifier denial on a publish step (`gh pr create`, `gh pr comment`,
  `git push`) is never retried verbatim. `Stage 2 classifier error` gets **at
  most ONE** delayed retry (`--body-file` for `gh`; `git push` has no body
  flag — the delay itself is what makes the retry non-identical, so retry the
  exact same command once); any denial after that one retry → route to the
  chief, no further attempt. `[Out-of-Place Publication]` gets **no retry at
  all**, first time seen or not — route to the chief immediately. The one exception is a denied `scripts/cr/` call spelled
  with an absolute `<himmel_dir>` path (the `/pr-check` marker panel): retry it
  ONCE as the relative literal `bash scripts/cr/<script>.sh <args>` from the
  worktree root before it goes to the chief — only in a himmel
  worktree root whose `scripts/cr/` matches the `HIMMEL_REPO` anchor's (the
  condition `guard-pr-check-literal.sh` enforces); in an adopter or drifted
  checkout keep the absolute spelling.
- First choice for opening or updating a PR is
  `bash scripts/lanes/worker-pr-open.sh <title-file> <body-file>`:
  title and body are files, so the Bash command a worker types is always the
  same short fixed literal no matter what the PR says — the body never enters
  the command the classifier reads.
- **Ship scratch never lands in the worktree root.** PR title and
  body files, commit-message temp files, logs and verdict lists go in your
  session scratchpad, or under `.himmel-scratch/` if you have no
  scratchpad. A stray at the root pins the worktree as "possible forgotten
  work" and the merged worktree is never pruned.
- **The cwd persists between Bash calls, so a `cd` into the primary checkout
  poisons every later relative write.** Scratch work uses absolute paths or the
  Write tool, never `cd <dir> &&` before a loop, `$(…)`, `<(…)` or another `cd`.
  Never `cd` into the primary checkout: reach it by absolute path
  (`node <primary>/scripts/jira/dist/index.js <op>`,
  `uv run <primary>/scripts/lib/vmsdk.py …`, `git -C <primary> pull --ff-only`),
  or `block-write-into-main-checkout` refuses every relative write after it.
  Work that needs a clone or checkout of its own goes under
  `~/.himmel/scratch/<name>`, never beside or inside the primary.
- Never use bare `git stash` / `git stash pop`: the stash stack is shared with
  every other worktree and another session may pop yours.
<!-- mem:8051051e1d11 -->
<!-- mem:8ade46407d9b -->
<!-- mem:e4f5bf722bd8 -->
- A background task "stopped because the system is running low on memory" is
  not proof of memory pressure. Before believing it, read
  `/proc/pressure/memory` and the `memory.events` under `/sys/fs/cgroup` for
  the cgroup in `/proc/self/cgroup`: all-zero pressure (`total=` included) and
  `oom_kill 0` = no evidence of contention, so the kill is unexplained — these
  readings show no sign of memory pressure, and they do not prove a false
  positive either (a userspace monitor can act without a kernel OOM, and the
  task may sit in another cgroup). Then stop retrying, run the suite in the foreground, and report
  `BLOCKED` with those numbers — never name a cause you have not controlled for.

## Results bullets

A non-marker Results bullet (one that does not start with a marker) still goes
through the Write tool if its text contains a literal `%`, never a bare `printf`.
Never write a token-shaped literal with trailing punctuation, and always wrap
tokens in backticks — bare token text stalls the vault's own scanners.

## Tests

**One promise, one layer.** Before a test, write one sentence: what would break
for the operator or the fleet. No sentence, no test. The promise has one home:
a command allowed, denied or redacted → a guard-table row (deny row plus its
allow twin); a rule over the whole tree → a static scan with one planted break; a
decision or a parse → a table test on the function; two or more scripts or a real
tool → a flow test; install, update, migration, root, cron → a test-machine stage;
what a model does after a skill → an eval, which never gates a PR. The unit-suite
layers are the four kept kinds: a regression for a bug fix that failed before it, a guard
or security table row, a static or registry scan, and a table test on a pure
decision or parse function. A single-script
suite with stand-ins around the script proves the stand-in: it is not a layer. A
new script needs no paired suite; a wired hook keeps its paired suite (checked,
unchanged).

**The proof is the last step of building**, before the reader and the judge. Without it the change goes
nowhere: nobody reads it, judges it or uploads it. Show the real thing working, from end to end, and write
what you ran and what it showed under `## Proof` in the pull request text. That is the one place; nothing
asks for it again.

| Kind of change | The proof |
|---|---|
| A screen or flow a user sees | the journey through the real page, with a picture before and after |
| A command or program | the real command on a scratch install, its output before and after |
| A repair | the fault shown happening, then the same run passing. A test that failed before stays as its regression test |
| A removal | the flow that used the removed thing, working without it. Never a lasting test that it is gone |
| A refactoring | the end-to-end runs of the touched piece, the same output before and after |
| A new guard row or a scan | the harmful case refused and its harmless twin let through; a planted break turns the scan red |
| Docs a person reads | none. A text a program or an agent reads (a rule, a skill) is not docs |

Where before and after make no sense, one sentence names the other check and says why it fits. There are no
classes to pick. A stand-in only where the real thing cannot be reached, and the text names it. A proof that
cannot fail is no proof: the judge answers NO-GO, although no program refuses it.

**Run each suite once per head.** Run it again only after a change to a file it
references, or when the last run stopped before it gave a result (a missing tool,
a busy slot, a timeout). Do not benchmark, or compare old against new beyond the
proof, unless your brief asks. A bug that is hard to reproduce
or a migration gets as many checks as it needs.

**A change to a modelled source is replayed before you freeze.** When
`scripts/qa/qa-select.mjs` answers Q2 for your change, run
`scripts/qa/qa-model-replay.mjs` with the same `--base` and `--head`. Exit 1 is a
confirmed defect; exit 2 is not a pass. Not where no test may run on your computer:
run it on a rented machine there.

**A test written only to steer the work** (a scaffold) is deleted before
merge, unless it already is a row of a layer above. The PR keeps the failing
output; the tree does not keep the scaffold.

**Every new test opens with a five-line header**, as comments: `Promise:` (one
line), `Layer:`, `Nearest test:` (the closest existing one, and why it does not
hold the promise), `Seen failing:` (how), `Deterministic:` (no fixed wait, an
injected clock, a scratch home folder, no network, the same result from the main
checkout and a worktree, a skip reported as a skip). Review refuses a test with
one missing.

**The ratchet** (`scripts/ci/check-test-ratchet.sh`): a PR that adds a test file
needs a `Promise:` line of at least three words in the new file's header or in
a commit message; a PR that raises the seconds in `scripts/ci/suite-durations.tsv`
needs it in a commit message. The check reads the table and never edits it; a
move or a delete never trips it.

**A test that may hang starts through `bash scripts/lib/own-test-run.sh start
<script> [args...]`**, where you are allowed to run it at all: the script gives
nobody permission to run a test on a computer. It prints the run's number;
`end <number>` ends that run with everything it left behind, `list` shows your
session's runs that still have processes. It ends only a run your own session
started this way, and leaves a T3, Claude or Codex process in it alone. Where no
systemd scope is available (macOS), a helper that detached itself is left, and
once the first process has ended the rest is only listed. A run started without
it stays the chief's to end.

To restore a tracked file to HEAD use `bash scripts/git/restore-to-head.sh
<path>` — `git checkout -- <path>` is a settings deny and `git restore`
prompts; the script saves the outgoing content first (a plain copy).

**Your tab runs in a memory-capped systemd scope** (`HIMMEL_WORKER_SESSION_MEMORY_MAX`,
default 12G, swap capped the same). A model-loading or burst run stays under
it: a run that exceeds the cap is OOM-killed alone, not the station.

**Never load the station to recreate CI.** A failure that only shows on a slow
or busy host is reproduced by a deadline or timing seam in the test (inject the
clock or the budget), by a CI run, or on a test VM. Busy loops in any language,
`taskset`/`numactl` pinning, stress tools and memory hogs are not a repro on
the station: they stall every session on it (operator decision, 2026-11-23).
`block-busy-loop.sh` refuses the common shapes; the rule covers the rest.

An observation meant to be "clean" runs through `scripts/lib/clean-sandbox.sh
[--keep VAR]... -- <cmd>` (`env -i`, prints the env it passed), never a
hand-rolled `HOME=… cmd`, which keeps every other operator variable.

**Corpus/replay tests run through the sandbox runner; execution of destructive
commands is VM-only.** Use `bash scripts/lib/sandbox-run.sh --
<command> [args...]` for corpus/replay classification. A missing
bubblewrap or unavailable namespace on Linux, or missing/unusable sandbox-exec
profile on Darwin, is a refusal, never permission to run unsandboxed. Darwin
confines writes to private scratch and denies network; it does not claim Linux
namespace/resource isolation. The only executing station canary is a harmless touch inside a
throwaway tmp directory.

**Impacted suites = every suite that references a file you touched**
(`git grep -l` from the worktree), not the suites in the directory you edited.
`bash scripts/cr/impacted-suites.sh` lists them; with no argument it uses
`$(git merge-base origin/main HEAD)..HEAD` (`origin/HEAD`'s target in place
of `origin/main` when set) and prints that range to stderr, and an explicit `<base sha>..HEAD` works the same. Run the ones
`scripts/cr/pr-check-ref/33-step3-impacted.md` keeps local (the one statement of
the rule; every other one goes to CI as `SUITE <p> = CI`) and name them with their counts, each as one literal
`bash scripts/quiet-run.sh suite -- bash <tracked test-*.sh>` — nothing
appended: no `>`, no `2>&1`, no `; echo`, no `sleep N;` prefix, no `| tail`.
`quiet-run` already captures the output; to see the failing assertion (a
RED-first run included) Read the log path it prints. The label is always the literal
`suite`, the only one the allow list pre-approves; any other
label, or a suite outside the enumerated directories, goes to the classifier
by design. A third-party tool (`uv run … pyright`, `npx`, a checkout under
`/tmp`) runs directly, never under quiet-run: the wrapper gets it no allow rule.
`suite` refuses a directory option aimed outside the worktree
(`--directory /tmp/x`, `--cwd=/x`, `-C /x`) and prints the direct form; redirect a noisy direct run to a scratch file.

On Linux your `claude` process runs in `himmel.slice/himmel-fleet.slice` (CPU weight 30), so the desktop wins the CPU under load. A suite that builds a launch from the real launchers exports `HEADED_ARM_CPUSLICE=off` before its first assertion, so no run here opens a real systemd scope or sets a property.
