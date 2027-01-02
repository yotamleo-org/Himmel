---
name: stuck-playbook
description: Use when a himmel guardrail blocks you.
---

# stuck-playbook: when a guardrail stops you

Find your symptom in the list below. The full answer stands under the same words in
**`docs/internals/stuck-playbook.md`** of the himmel checkout (in a worktree the path is
the same); read that section before you act. Without a checkout:
<https://yotamleo-org.github.io/Himmel/internals/stuck-playbook/>.

## The one rule that overrides every workaround

**Never reshape a command to dodge a guardrail.** Do what the refusal names. Refused a
second time, stop: send `BLOCKED` with the exact text to the chief, or tell the operator
when there is no chief. A review-thread resolve or reply always goes to the chief. If a
shape that should be fine keeps being refused, the fix is a change to the hook or the
command-line tool, not a cleverer command.

## Symptoms

- **a Bash command is stopped by a permission prompt** → one plain command with the values typed out. Without a person at the screen the question is a silent refusal at exit 0, so check the result itself.
- **a command that has an allow rule is denied** → type it once exactly as the rule spells it, from the top folder; no quotes, variable, `cd … &&` or pipe.
- **a Jira write fell through to the classifier and was DENIED** → one plain `node …/jira …` per write, long text via `--comment-file` / `--desc-file`, one try.
- **a command that only quotes a dangerous one is refused** → write the text to a file with the Write tool and pass the path.
- **a tracked file must go back to HEAD and `git checkout -- <path>` is denied** → `bash scripts/git/restore-to-head.sh <path>`; it keeps a copy.
- **a PR merge was blocked** → see what GitHub still waits for (red check, open thread, conflict, approval of an outside change). Never `--admin`, never another command for the same merge.
- **`merge-on-green.sh` prints `MAIN-RED advisory:`** → it does not block your pull request; report the cause to the chief.
- **`/worktree` refuses the branch, or a stale worktree lingers** → take a fresh `type/slug` name; for worktrees that stay, look at each, then `/clean`.
- **`git commit` to main is refused even with `--no-verify`** → commit on a branch of your own and open a pull request.
- **every edit in a folder is refused with "cannot determine branch for"** → a stray `.git` in a folder above; `rmdir` it if it is empty, else report it.
- **"This session is isolated in the worktree" refuses a command** → the session called `EnterWorktree`; stop at the first refusal and send `BLOCKED`. Work by `cd` instead.
- **a fix after `pre-commit run` is checked against the old content** → `git add` the fix, then run it again.
- **a commit failed and files I never touched came back changed** → do not repeat it; get the changes back from the patch under `~/.cache/pre-commit/`.
- **an outward-facing command is denied with `Stage 2 classifier error`** → do something else first, then one more try with the text in a file; after that `BLOCKED`.
- **`[Out-of-Place Publication]` denial on a publish step** → no retry at all; `BLOCKED` with the exact text.
- **a Bash command is refused with `failed; blocking because onFailure is "block"` or `PreToolUse hook failed. This hook is configured to block continuation on failure.`** → nothing ran and no guard refused it; try once more, then tell the chief.
- **a hook you changed is refused in your own session** → stop, keep your changes, tell the chief which files changed.
- **a test you started hangs, and ending it is refused** → start it with `bash scripts/lib/own-test-run.sh start <script>` and end it with `bash scripts/lib/own-test-run.sh end <number>`; a run started without it is the chief's to end.
- **`check-ci.sh --pr N` prints usage and stops** → nothing was checked; `bash scripts/check-ci.sh <pr>`.
- **`wrap-subtree-check.sh` prints `WITHHELD:` although every task is stopped** → the harness's own MCP servers do not hold the wrap-up; run it again.
- **a background task "stopped because the system is running low on memory"** → run it in the foreground; if that fails too, `BLOCKED` with the numbers.

Why this is not in `CLAUDE.md`: `docs/internals/stuck-playbook.md` § Why this is a playbook.
