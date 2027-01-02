# Stuck playbook: when a guardrail stops you

For people and agents who work on himmel itself: a command, an edit, a commit, a
push or a merge was refused, and you need the next step. Find the heading that
matches what you see. If you only use himmel in your own project, read
[Something is wrong](../troubleshooting.md) instead.

**Never reshape a command to dodge a guardrail.** Do what the refusal names. If the
same thing is refused a second time, stop and say so: an agent sends `BLOCKED` with
the exact text of the refusal to the chief that gave it the work, or tells the
operator when there is no chief. Nobody runs the refused command on its behalf. If a
shape that should be fine keeps being refused, the fix is a change to the hook or the
command-line tool, not a cleverer command.

One exception to who decides: a review-thread resolve or reply that is refused goes to
the chief as `BLOCKED resolve <pr> <thread ids>`. The chief checks each thread against
the head of the pull request and resolves it, and never hands it to the operator.

---

## Symptom: a Bash command is stopped by a permission prompt

Claude Code asks before any command with a variable (`$t`), a command substitution
(`$(…)`), backticks or several commands in one line, whatever the allow rules say. In a
session with nobody at the screen the question becomes a silent refusal: the exit code
is 0 and nothing was done. Check the result itself, never only the exit code.

The hook `scripts/hooks/auto-approve-safe-bash.sh` already lets reading commands and the
Jira tool through, also with variables and pipes.

**What to do:** send one plain command with the values typed out. If a command that
writes still asks, the question is right: leave the answer to the operator.

---

## Symptom: a command that has an allow rule is denied

Each of these has an allow rule in `.claude/settings.json`, and the rule compares text:

- `bash scripts/handover/queue-lock.sh …`, also right after a merge
- `bash scripts/handover/chief-kit/inbox-send.sh …`
- `bash scripts/handover/chief-kit/vm-runner.sh on|off|status`, and `on --vms 1` or `on --vms 2`
- `bash scripts/lanes/worker-pr-open.sh …` and `bash scripts/lanes/worker-burn.sh …`
- `bash scripts/git/restore-to-head.sh …`
- `bash scripts/quiet-run.sh suite -- bash <folder>/test-<name>.sh`, for the folders listed there

Quotes around the path, a variable in front, `cd … &&`, a pipe, or an absolute path
where the rule has a relative one: each makes it another text, and the rule no longer
matches.

**What to do:** go to the top folder of the checkout and type the command once exactly as
the rule spells it. Put input into a file first. Still denied: stop and report it. Do not
call the programs behind it directly, and do not edit a lock file by hand. To see whether
a lock is free, ask `bash scripts/handover/queue-lock.sh status <doc>`; `release` prints
nothing when it worked.

---

## Symptom: a Jira write fell through to the classifier and was DENIED

The hook lets the Jira tool through, reading and writing, when every part of the command
is one it knows. A loop, a `$(…)` or an unknown program in the line sends the whole
command to Claude Code's own classifier, which refuses writes to other systems.

**What to do:** one plain command per write, `node <main checkout>/scripts/jira/dist/index.js …`,
with long text in a file (`--comment-file <path>`, `--desc-file <path>`). Try that once. If
it is still denied, the operator decides; a review-thread write goes to the chief instead.
More in [`afk-mode.md`](../handover/afk-mode.md), section "Auto-mode classifier".

---

## Symptom: a command that only quotes a dangerous one is refused

`scripts/hooks/block-destructive-commands.sh` reads the whole command line, also text in
quotes. A message or a note that quotes a forced push or a recursive delete is refused as
if it ran. A very long text inside a command can be refused too, because the check runs
out of time. In both cases nothing ran.

**What to do:** write the text to a file with the Write tool and pass the path:
`inbox-send.sh <session> --file <path>`, `gh pr create --body-file <path>`,
`python3 -I <file>`. Use absolute paths; a relative path after `cd … &&` may be read from
the wrong checkout.

---

## Symptom: a tracked file must go back to HEAD and `git checkout -- <path>` is denied

`git checkout -- <path>` and `git restore <path>` throw work away without a copy, so both
are refused.

**What to do:** `bash scripts/git/restore-to-head.sh <path> [<path>...]`. It takes tracked
files of this worktree only, no folders and no patterns. Before it restores, it copies what
was there into a new folder `restore-to-head.XXXXXX` in the temp folder, with a list called
`MANIFEST`. To get something back, take the folder and the file's number from that list:

- A regular file: `rm -f <path> && cp -p <RUN_DIR>/<n>.worktree <path>`
- A symlink: `cp -RPp <RUN_DIR>/<n>.worktree <path>`
- What was staged: run this from the top folder of the repository, with the three values
  filled in (the path counts from that folder):

```bash
path='<path>'
run_dir='<RUN_DIR>'
n=<n>
read -r mode sha stage saved_path < "$run_dir/$n.index-mode" &&
{ git cat-file -e "$sha" 2>/dev/null || sha=$(git hash-object -w --no-filters "$run_dir/$n.index"); } &&
case "$mode" in
    100644|100755)
        rm -f -- "$path" && cp -p -- "$run_dir/$n.index" "$path" &&
        chmod -- "${mode#100}" "$path" ;;
    120000) : ;;
esac &&
git update-index --add --cacheinfo "$mode,$sha,$path"
```

A regular file comes back in the folder and in the index. A symlink comes back in the index
only; do not run `git add` on it afterwards, that would undo the recovery.

---

## Symptom: a PR merge was blocked

In himmel GitHub merges. `gh pr merge <pr> --squash --auto` arms the merge, and GitHub does
it once everything it asks for is there. `gh pr checks <pr>` and the page of the pull
request show what is missing:

- **A check is red or still running.** Read a red one and repair its cause; a running one
  needs nothing from you.
- **A review thread is open.** Fix or answer it, then resolve it.
- **A conflict.** Join main into the branch and push.
- **A change from outside or from a robot account.** It waits for the operator's approval.

In your own project the merge gate names what it misses; do that.

Never add `--admin`, and never try another command for the same merge. If a merge through
`scripts/handover/pr-merge.sh` is refused by branch protection, the operator alone can
allow the override, with `GH_ADMIN_MERGE_OK=1` in the shell that starts the session.
Otherwise hand the merge over as one line: "merge PR #N".

---

## Symptom: `merge-on-green.sh` prints `MAIN-RED advisory:`

The newest finished `CI` run on main is red, or its state could not be read. This does not
block your pull request; only its own red checks do (exit 14).

**What to do:** if your change did not cause the red, merge and report
`MAIN-RED <job> <case> caused-by: #<pr>` (or `unknown`) to the chief. One agent repairs main
in a pull request of its own.

If yours is that repair you may say so; it only changes the label in the log. Put
`Fixes-main-red: run=<red run id>` into a commit of the branch, or `suite=<name>` with the
name of a failed job that has no spaces. The chief can write it instead:
`bash scripts/handover/chief-kit/go.sh --fix-main-red <red run id> <pr> <full head>`. How a
red main is read: [ci-merge-flow.md](ci-merge-flow.md).

---

## Symptom: `/worktree` refuses the branch, or a stale worktree lingers

- **"maps to a merged PR"**: the branch name was already used for a merged pull request.
  Take a fresh name, `feat|fix|chore|docs|refactor|test` and a slug. To keep the name on
  purpose, set `REUSE_MERGED_BRANCH_OK=1` in the shell that starts the session.
- **Worktrees of merged pull requests stay**: `/himmel-doctor` lists them (check C7) and
  removes none, because one may hold work that is not committed. Look at each, then run
  `/clean`.

Without these commands, run `bash scripts/worktree.sh <branch>` and `bash scripts/clean.sh`.

---

## Symptom: `git commit` to main is refused even with `--no-verify`

`check-main-ref-transaction: refusing to update refs/heads/main` comes from a git hook that
`--no-verify` does not skip (`scripts/hooks/check-main-ref-transaction.sh`). Main may only move to a commit that is
already on `origin/main`, so `git pull --ff-only` still works.

**What to do:** `bash scripts/worktree.sh fix/<slug>`, commit there and open a pull request.

For a repository that commits to main on purpose, such as a personal vault, the operator
puts an empty file `.single-writer` into its top folder. For one single commit there is
`MAIN_REF_TRANSACTION_OK=1` in front of the command; it is the operator's decision, and
each use is written to `main-ref-overrides.log` in the git folder.

---

## Symptom: every edit in a folder is refused with "cannot determine branch for"

A stray `.git` in a folder above the file, often `/tmp/.git`, makes
`scripts/hooks/block-edit-on-main.sh` take that folder for a repository. `/himmel-doctor`
finds the one in the temp folder (check C36).

**What to do:** look for it from the file upwards:

```bash
d=<folder of the file>; while [ "$d" != / ]; do [ -e "$d/.git" ] && echo "$d/.git"; d=$(dirname "$d"); done
```

An empty `.git` folder: remove it with `rmdir`. One with content: leave it and report it. To
avoid it, run `git init` only on an absolute path you just made.

---

## Symptom: "This session is isolated in the worktree" refuses a command

The session called `EnterWorktree`. Claude Code then screens every command of that session
itself, and refuses what it cannot read: `runs rtk with a git command among its operands`,
`runs bash in a plain command … cannot be shown not to run git`, or a harmless line that
contains the word `enable`. This is not a himmel hook, and it is not steady: the same
command may pass once and be refused later (measured: 112 of 391 git calls that rtk had
rewritten, and none of 8701 in sessions without `EnterWorktree`).

**To avoid it:** work in a worktree by `cd <worktree path>`, never with `EnterWorktree`. In
a worktree under `.claude/worktrees/`, `scripts/hooks/rtk-hook-guard.sh` also keeps rtk away
from git commands.

**If you are in it:** if you typed `rtk git …` yourself, type plain `git`. Otherwise stop at
the first refusal; no other spelling is known to help. Your work exists only in that folder,
so leave it as it is. Send the chief `BLOCKED` with the worktree path, the branch, what you
decided and why, which tests ran with which result, and what is still to do.

**The chief** starts a fresh worker on the same worktree with that message in its brief, and
the new worker runs the tests again. If it is refused with the same text, tell the operator.

---

## Symptom: a fix after `pre-commit run` is checked against the old content

`pre-commit run <hook>` without `--files` or `--all-files` checks what is staged and puts
every other change aside, so it does not see a fix you have not staged.

**What to do:** `git add` the fixed files, look at `git status --short`, run it again. More in
[environment-gotchas.md](environment-gotchas.md#pre-commit-run-stashes-all-unstaged-files-repo-wide-not-just-the-linted-ones).

---

## Symptom: a commit failed and files I never touched came back changed

The stock `pre-commit` hook puts unstaged changes into a patch under `~/.cache/pre-commit/`
and applies it again afterwards. If a program such as Obsidian writes one of those files in
between, the patch no longer fits, and your other unstaged changes are gone from the folder.
The same commit fails the same way again, so do not repeat it.

**What to do:**

1. Get the changes back from the newest patch, without the files Obsidian writes itself:

   ```bash
   git -c core.autocrlf=false apply --whitespace=nowarn \
     --exclude='.obsidian/plugins/*/data.json' \
     ~/.cache/pre-commit/patch<N>-<pid>
   ```

2. Check it: the same command with `--check --reverse` added must end without a message.
3. In a vault, install the hooks that never put changes aside:
   `bash scripts/hooks/install-nostash-hooks.sh` (from `templates/luna-second-brain/`; newer
   vaults have them). With them a commit can still fail with "files were modified by this
   hook", but nothing is lost: stage and commit again.

Do not use `git stash` for this; all worktrees share one stash.

---

## Symptom: an outward-facing command is denied with `Stage 2 classifier error`

This comes from Claude Code's classifier on `gh pr create`, `gh pr comment` or `git push`.
The text says that a retry often works, but the same command sent again at once can turn it
into the harder refusal below.

**What to do:** do something else first, one unrelated read is enough, then try **once**
more. For a pull request use `bash scripts/lanes/worker-pr-open.sh <title-file> <body-file>`,
or `--body-file`, so that the text is not part of the command. `git push` stays as it was. A
second refusal of any wording: stop and send `BLOCKED`.

---

## Symptom: `[Out-of-Place Publication]` denial on a publish step

The harder form of the refusal above. It gets no retry at all, also when it is the first one
you see. Stop and send `BLOCKED`; the operator can run the command in a shell of their own.

---

## Symptom: a Bash command is refused with `failed; blocking because onFailure is "block"` or `PreToolUse hook failed. This hook is configured to block continuation on failure.`

The guard chain before the command ended without a verdict: its shell was killed, crashed
or ran out of time. The command did not run, and no guard refused it.

**What to do:** send the same command once more, then tell the chief. In Codex, refused again means that the updated plugin waits for approval: a
person opens `/hooks` and approves. The thread then goes on; restart it only if it is still refused.
In Claude Code, start a new session.

A refusal that begins with `himmel:` comes from the launcher, not from a guard. `Node was not
found`: wait a minute if Node is being updated; else a person installs or repairs Node in a
terminal. `A file of himmel is missing or can't be read`: a person restores the file it names.
`The checks ended without an answer`: try once more, then tell the chief; a person runs
`node --version` in a terminal.

---

## Symptom: a hook you changed is refused in your own session

`run-hook-with-bash: DENY <hook> — on-disk content no longer matches the git-committed version pinned at
session start`. Either your branch changed a hook or a file it loads, or the worktree moved to an older commit
while the session ran.

Stop. If the refusal offers an in-session repair, run exactly one of its commands
on its own. Otherwise preserve your changes and tell the chief which files changed.
If every call is refused, a message too, end your turn with the line the refusal gives
(`BLOCKED hook-integrity: ...`): T3 Code hands a worker's last text to whoever started it.
For signed work the registered chief can start a separate hook-editing thread or
request the operator's approval by phone. See "Maintainer threads" in
[enforcement](enforcement.md#guard-t3-thread-toolssh--t3-instances-and-chief-titles-stay-operator-choices).

---

## Symptom: a test you started hangs, and ending it is refused

Ending processes by name or number is refused, because they may belong to somebody else.

**What to do:** start a test that may hang in a box of its own, and end it by the number it
prints. Only the session that started it can do that:

```bash
bash scripts/lib/own-test-run.sh start <script>
bash scripts/lib/own-test-run.sh end <number>
```

A run started without it is the chief's to end.

---

## Symptom: `check-ci.sh --pr N` prints usage and stops

The number stands alone: `bash scripts/check-ci.sh <pr>`. An unknown option such as `--pr` or
`--watch` ends with exit 64, and nothing was checked. Read the line `verdict exit=`, not only
the exit code; the option for waiting is `--max-wait`.

---

## Symptom: `wrap-subtree-check.sh` prints `WITHHELD:` although every task is stopped

It lists processes that still run below the session. If only the harness's own MCP servers
(qmd, browser bridges) are left, they are not yours to stop and do not hold the wrap-up. Run
it again and paste the `CLOSABLE:` line once nothing of yours is left.

---

## Symptom: a background task "stopped because the system is running low on memory"

Seen in workers while the computer had memory to spare; the cause is not known. Do not start
it in the background again. Run it in the foreground. If that fails too, send `BLOCKED` with
the content of `/proc/pressure/memory`, and name no cause you have not checked.

---

## Why this is a playbook, not a `CLAUDE.md` rule

`AGENTS.md` and `CLAUDE.md` are read in every session, so they hold only what every session
needs. These answers matter at the moment of a refusal; the `himmel-ops:stuck-playbook` skill
brings them up then.
