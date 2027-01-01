# Something is wrong

Three steps, in this order:

1. **Search this page** for the message you saw. Each row starts with the message as himmel
   prints it; `<branch>` or `<n>` stands for a value of your own.
2. **Check the install.** In your project, run `himmelctl status`. Each row is `green`,
   `degraded`, `red` or `n/a`. Look at the `red` and `degraded` rows.
3. **Repair.** `himmelctl ensure` repairs what it can and names what you must do by hand.
   Then run `himmelctl status` again.

If your terminal does not know `himmelctl`, write `node ~/himmel/scripts/himmelctl/bin.js`
in its place.

## himmel refused something

A refusal means that himmel works. Read its first line; most say why, and how to go on.

| What you see | Why | What to do |
| --- | --- | --- |
| `ERROR: Committing directly on 'main' is not allowed.` | Changes are made on a branch, in a folder of their own. | Run `bash scripts/worktree.sh new feat/my-change` in your project and work in the folder it prints. |
| `ERROR: Direct push to 'main' is not allowed.` | Changes reach main through a pull request. | Push your branch and open a pull request. |
| `COMMIT REJECTED: no ticket reference matched:` | Every commit message needs a ticket reference by default. The pattern printed right after the message is the one in force. On a starter install it is `#` and a number, such as `#1`; your own pattern, a Jira project key or a tracker prefix changes it. | Add a reference that matches the printed pattern, for example `git commit -m "feat: add hello #1"`. To drop the rule for every project on this machine, run `himmelctl config set commit.tracker none`. |
| `COMMIT REJECTED: message does not match conventional commit format.` | Commit messages follow the conventional format `type(scope): message`, with a type such as `feat`, `fix`, `docs` or `chore`. | Reword the message, for example `git commit -m "docs: explain the setup #1"`. The refusal lists every type it accepts. |
| `gitleaks not found on PATH` | Every commit is searched for secrets, and the program that does it is missing. | Install gitleaks; the message says how. Then commit again. |
| `gitleaks found a secret in the staged changes` | The commit holds something that looks like a key or a password. | The lines above the message name the file and the line. Take the secret out, `git add` the file and commit again. |
| `block-edit-on-main: refusing to edit` | The agent tried to change a file in the main folder of your project. Switching the branch there does not help. | Make a folder for the change, as in the first row, and let the agent work there. |
| `block-read-secrets: refusing` | The agent tried to read a file that may hold passwords or keys. | Nothing: this is what the check is for. Tell the agent what it needs to know, without the secret. |

The two `block-` checks work with Claude Code and Codex. Codex runs them only after you have
opened `codex` in the project, typed `/hooks` and approved them.

## While installing

| What you see | Why | What to do |
| --- | --- | --- |
| `WARN: 'bun' not found — qmd search will be skipped;` | qmd, the local search, runs on bun. A starter install sets up both; this line means bun is missing and could not be installed, so the search is left out. | Install bun from <https://bun.sh> and run the install again. If you do not want the search, add `--without-search` to the install command. |
| `The install is uncommitted on <branch>, which the git gates now refuse commits on.` | The install did not commit itself: you answered no, or it ran without a terminal and could not ask. The git gates it just installed refuse commits on the default branch the message names, apart from this one. | Run the command printed on the next line, `Commit it once with: …`. It makes the one allowed commit on that branch. |

## Starting a change

| What you see | Why | What to do |
| --- | --- | --- |
| `WARN new-worktree: no 'origin' remote - branching from local '<branch>'` | The project has no `origin` remote, so the new worktree branches from your local default branch (`main` or `master`), the one the warning names. | Nothing to do for a local project. Once the project has a remote that holds its default branch, run `git remote add origin <url>` and `git fetch origin`; later worktrees branch from the remote copy of that branch. |
| `WARN new-worktree: uniqueness-vs-merged-PR check skipped (forge unreachable)` | Before it creates a branch, `scripts/worktree.sh` asks the forge whether a merged pull request already used the name, and got no answer: there is no GitHub remote, `gh` is missing or signed out, or the forge timed out. | Nothing to do: the check is skipped, not failed, and the worktree is still created unless a later step fails. The check runs again once the forge answers; for a GitHub project, `gh auth status` should show you signed in. |

## Updating and uninstalling

| What you see | Why | What to do |
| --- | --- | --- |
| `checkout has uncommitted changes — refusing to` | Somebody changed files in the himmel download. | Look at them with `git -C ~/himmel status`, then commit them or put them aside, and update again. |
| `histories diverged; resolve manually, then re-run` | Your himmel download holds commits that himmel does not have. | Look at both before you choose. |
| `himmel update is NOT complete` | A part of the update was skipped. | The same line names the part. Put it right, then update again. |
| `ERROR: non-interactive run without --yes` | The uninstall asks before it starts, and here nobody can answer. | Run it in your own terminal. |
| `himmelctl: projects remove is operator-only` | You, not an agent, decide to take himmel out of a project. | Run it in your own terminal. |
| `NEEDS YOU` | The uninstall counts here what it left alone, for example because it was changed since the install. | Read the list under it and decide about each line yourself. |
| `Uninstall INCOMPLETE` | At least one step did not run. | The lines under it name the steps. Put the cause right, then uninstall again. |

## Checking the install

The first row is from `himmelctl status`. The others are from `/himmel-doctor`, a longer
check that you start in Claude Code; each of its findings names its own fix.

| What you see | Why | What to do |
| --- | --- | --- |
| `of them desired but not set up: see the n/a rows above` | Your install profile asks for these items, but they are not set up yet. On a starter install most are opt-in, such as the Jira keys, or appear on first use, such as the handover folder. | Read the `n/a` rows: each names what turns it green. An opt-in item you do not use can stay `n/a`. |
| `<n> himmelctl install/wiring finding(s) (delegated from 'himmelctl status --json')` | `/himmel-doctor` found items that `himmelctl status` reports `red` or `degraded`. | Run `himmelctl status` to see them, then `himmelctl ensure` in a terminal (`himmelctl ensure --yes` without one). It installs or rewires each finding it has an action for and prints a hint for the rest, which you fix by hand. |
| `hook(s) wired to a bare interpreter not installed on this host:` | A hook in your settings starts with a program this machine lacks, so every session prints `<interp>: command not found` and the hook never runs. | Install the program it names, or run the install again so it rewires the hook. |
| `plugin(s) enabled but not installed:` | Your settings turn on a plugin that Claude Code has not installed. | Install it with `claude plugin install <id>`, or set it to `false` in the settings file the finding names. |

## Still stuck

Ask your agent, and give it the whole message. When you ask other people, share the smallest
piece that shows the problem, and take out names, paths, account details and everything secret
first. Do not post the whole output of `himmelctl status`: it holds such details.

Refusals that people meet who work on himmel itself are on
[When a guardrail stops you](internals/stuck-playbook.md).
