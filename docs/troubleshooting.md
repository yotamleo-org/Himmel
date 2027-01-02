# Something is wrong

Three steps, in this order:

1. **Search this page** for the message you saw. Each row starts with the message as himmel
   prints it; `<branch>` or `<n>` stands for a value of your own.
2. **Check the install.** In your project, run `himmelctl status`. Each row is `green`,
   `degraded`, `red` or `n/a`. Look at the `red` and `degraded` rows.
3. **Repair.** `himmelctl ensure` repairs what it can and names what you must do by hand.
   Then run `himmelctl status` again.

If `himmelctl` is not on your `PATH`, use `node ~/himmel/scripts/himmelctl/bin.js` instead.

<a id="committing"></a>

## himmel refused something

A refusal means that a guardrail works as intended. Most say in the first lines why, and how to
go on.

| What you see | Why | What to do |
| --- | --- | --- |
| `ERROR: Committing directly on 'main' is not allowed.` | Each change is made on a branch in its own Git worktree. | Run `bash scripts/worktree.sh new feat/my-change` in your project and work in the worktree it prints. |
| `ERROR: Direct push to 'main' is not allowed.` | Changes reach main through a pull request. | Push your branch and open a pull request. |
| `COMMIT REJECTED: no ticket reference matched:` | A ticket system is chosen on this machine or in this project, so every commit message needs a ticket reference. The pattern printed right after the message is the one in force. For the local list it is `#` and a number, such as `#1`; your own pattern, a Jira project key or a tracker prefix changes it. | Add a reference that matches the printed pattern, for example `git commit -m "feat: add hello #1"`. To drop the rule, run `himmelctl config set commit.tracker none` in the folder of the project. |
| `Commit refused: it names no ticket.` | The tickets of this project are its GitHub issues, and the commit names none. | Name one: `git commit -m "fix: the player no longer falls through the floor (#12)"`. No ticket yet? Ask your agent to make one. |
| `COMMIT REJECTED: message does not match conventional commit format.` | Commit messages follow the conventional format `type(scope): message`, with a type such as `feat`, `fix`, `docs` or `chore`. | Reword the message, for example `git commit -m "docs: explain the setup #1"`. The refusal lists every type it accepts. |
| `gitleaks not found on PATH` | Every commit is scanned for secrets with gitleaks, which is not installed. | Install gitleaks; the message says how. Then commit again. |
| `gitleaks found a secret in the staged changes` | The staged changes contain something that looks like a key or a password. | The lines above the message name the file and the line. Remove the secret, stage the file again and commit. |
| `block-edit-on-main: refusing to edit` | The agent tried to edit a file in the primary checkout of your project. Switching the branch there does not help. | Create a worktree, as in the first row, and let the agent work there. |
| `block-read-secrets: refusing` | The agent tried to read a file that may contain credentials, such as `.env`, or the check could not rule that out. | For a file with credentials, nothing: give the agent the non-secret facts it needs. For another command, let the agent follow the message, for example split the command. |
| `himmel: the checks of this project could not run here, so the call was refused.` | Himmel's checks could not start in this project, so its agent runs no command. | Run the himmel install in the project again. With Codex, then open `codex` in the project, type `/hooks` and approve the checks. |
| `block-unresolved-cr-merge: PR #<n> touches CI trust path <file> and needs a trust-reviewed GO:` | The pull request changes one of himmel's own checks in your project or `.claude/settings.json`, which starts them. An agent does not merge that by itself. An update of himmel's copies is such a pull request. | Read the change, and merge it yourself on GitHub. |

The two `block-` checks work with Claude Code, Gemini and Codex. Codex runs them only after you
have opened `codex` in the project, typed `/hooks` and approved them. Grok has only
`block-edit-on-main`, and only in a thread with full access.

A command that deletes or overwrites is under
[When the delete check stops your agent](#when-the-delete-check-stops-your-agent).

## While installing

| What you see | Why | What to do |
| --- | --- | --- |
| `WARN: 'bun' not found — qmd search will be skipped;` | qmd, the local search, runs on bun. `--with-search` sets up both; this line means bun is missing and could not be installed, so the search is left out. | Install bun from <https://bun.sh> and run the install again. If you do not want the search, leave `--with-search` out, or add `--without-search` if an earlier install chose it. |
| `The install is uncommitted on <branch>, which the git gates now refuse commits on.` | The install did not commit itself: you answered no, or it ran without a terminal and could not ask. The git gates it just installed refuse commits on the default branch the message names, apart from this one. | Run the command printed on the next line, `Commit it once with: …`. It makes the one allowed commit on that branch. |

## Starting a change

| What you see | Why | What to do |
| --- | --- | --- |
| `WARN new-worktree: no 'origin' remote - branching from local '<branch>'` | The project has no `origin` remote, so the new worktree branches from your local default branch (`main` or `master`), the one the warning names. | Nothing to do for a local project. Once the project has a remote that holds its default branch, run `git remote add origin <url>` and `git fetch origin`; later worktrees branch from the remote copy of that branch. |
| `WARN new-worktree: uniqueness-vs-merged-PR check skipped (forge unreachable)` | Before it creates a branch, `scripts/worktree.sh` asks the forge whether a merged pull request already used the name, and got no answer: there is no GitHub remote, `gh` is missing or signed out, or the forge timed out. | Nothing to do: the check is skipped, not failed, and the worktree is still created unless a later step fails. The check runs again once the forge answers; for a GitHub project, `gh auth status` should show you signed in. |

## When the delete check stops your agent

The message begins with `block-destructive-commands: destructive command refused`.
Your agent wanted to run a command that can lose work for good. That command did
not run, and nothing is broken. Often the agent reads the message and takes
another way by itself. You can also tell it which one:

- **`git reset --hard`** could lose every change you have not committed.
  `git stash -u` puts the changes aside, and `git stash pop` brings them back.
  To take back the last commit and keep its changes: `git reset HEAD~1`.
- **`git checkout -- <file>`, `git restore <file>`** could lose your changes in
  that file. `git stash push <file>`: the file is as it was, and the changes
  can still be brought back.
- **`git clean -fd`** could lose new files and folders that Git does not
  know yet. `git clean -nd` only lists them. Then delete the files you name,
  one by one: `rm <file>`. Delete a whole new folder in your own terminal.
- **`git push --force`** could lose commits of others on the server.
  `git push --force-with-lease origin <branch>`, on a branch of your own.
- **`rm -r <folder>`** could lose the folder and all that is in it. For a
  folder in Git: `git rm -r <folder>`. It stays in the history, and Git stops
  when a file in it has changes that are not committed.

Do you want exactly the refused command? Read it, then type it in your own
terminal. The check looks at the commands of the agent, never at yours.

Shall the agent run such commands itself, for one session? Start it with the
check off: `DESTRUCTIVE_OK=1 claude`. The check is off until you close that
session.

## Updating and uninstalling

| What you see | Why | What to do |
| --- | --- | --- |
| `checkout has uncommitted changes — refusing to` | The himmel clone has local changes. | Look at them with `git -C ~/himmel status`, then commit or stash them, and update again. |
| `histories diverged; resolve manually, then re-run` | Your himmel clone has commits that the release does not have. | Compare the two before you decide which to keep. |
| `himmel update is NOT complete` | A part of the update was skipped. | The same line names the part. Fix the cause, then update again. |
| `ERROR: non-interactive run without --yes` | The uninstall asks for confirmation, and there is no terminal to answer in. | Run it in your own terminal. |
| `himmelctl: projects remove is operator-only` | You, not an agent, decide to take himmel out of a project. | Run it in your own terminal. |
| `NEEDS YOU` | The uninstall counts here what it left alone, for example because it was changed since the install. | Read the list under it and decide about each line yourself. |
| `Uninstall INCOMPLETE` | At least one step did not run, or something himmel owns is still there. | The lines under it name it. Fix the cause, then uninstall again. |

## Checking the install

The first row is from `himmelctl status`. The others are from `/himmel-doctor`, a longer
check that you start in Claude Code; each of its findings names its own fix.

| What you see | Why | What to do |
| --- | --- | --- |
| `of them desired but not set up: see the n/a rows above` | Your install profile asks for these items, but they are not set up yet. On a starter install most are opt-in, such as the Jira keys, or appear on first use, such as the handover folder. | Read the `n/a` rows: each names what turns it green. An opt-in item you do not use can stay `n/a`. |
| `<n> himmelctl install/wiring finding(s) (delegated from 'himmelctl status --json')` | `/himmel-doctor` found items that `himmelctl status` reports `red` or `degraded`. | Run `himmelctl status` to see them, then `himmelctl ensure` in a terminal (`himmelctl ensure --yes` without one). It installs or rewires each finding it has an action for and prints a hint for the rest, which you fix by hand. |
| `hook(s) wired to a bare interpreter not installed on this host:` | A hook in your settings starts with a program this machine lacks, so every session prints `<interp>: command not found` and the hook never runs. | Install the program it names, or run the install again so it rewires the hook. |
| `plugin(s) enabled but not installed:` | Your settings turn on a plugin that Claude Code has not installed. | Install it with `claude plugin install <id>`, or set it to `false` in the settings file the finding names. |

Without Claude Code, `bash ~/himmel/scripts/himmel-doctor.sh` runs the same check in a terminal.

## No session note appears

Himmel writes a note for each session of a project in T3 Code, once the project has a vault. Go
through these in order:

1. `bash ~/himmel/scripts/luna/t3-notes-cadence.sh status` should say `ARMED`. If it says
   `not armed`, run the same command with `arm` in place of `status`.
2. The project needs a vault:
   [A notes vault for this project](setup/install.md#a-notes-vault-for-this-project-optional).
3. T3 Code has to be running. The note comes up to five minutes after the agent finished its turn.
4. Some sessions get no note: one that lasted less than a minute, one of a sub-agent, and one
   that ended before you switched the job on.

The last line that `status` prints names what the job could not do.

## Still stuck

Ask your agent, and give it the whole message. When you ask other people, share the smallest
piece that shows the problem, and take out names, paths, account details and everything secret
first. Do not post the whole output of `himmelctl status`: it holds such details.

Refusals that people meet who work on himmel itself are on
[When a guardrail stops you](internals/stuck-playbook.md).
