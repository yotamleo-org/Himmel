# Every guardrail

A guardrail is a check that runs around the work of an agent: around a tool
call, on a commit, a push or a merge. Most of them can refuse the step; the
message then says why.

The table says which guardrail holds with which agent in your own project. Its
words, such as "with full access", are explained on
[What holds for your agent](what-holds-for-your-agent.md). Each name leads to
its card below.

Where a card names a setting, its values are in the
[guide to the project packs](../scripts/precommit-packs/README.md) for
`.himmel/config.json` of your project, and on
[Settings & configuration](configuration.md) for `~/.himmel/config.json`. The
plugin `himmel-guard` comes from Himmel's marketplace:
[how to add it](../marketplace/plugins/himmel-guard/README.md).

<!-- The part between the two marks is made from scripts/guardrails/checks.json. Do not edit it here; run: node scripts/docs/gen-checks-pages.mjs -->
<!-- every-guardrail:start -->

| Guardrail | Claude | Codex | Gemini | Grok |
|---|---|---|---|---|
| [Secrets are not read](#secrets-are-not-read) | yes | yes | yes | with full access |
| [No key in a web search](#no-key-in-a-web-search) | if switched on | no | no | no |
| [No secret in a commit](#no-secret-in-a-commit) | yes | yes | yes | yes |
| [Nothing is destroyed](#nothing-is-destroyed) | if switched on | no | no | no |
| [No edit on main](#no-edit-on-main) | yes | yes | yes | with full access |
| [Main is safe](#main-is-safe) | yes | yes | yes | yes |
| [No merge with open findings](#no-merge-with-open-findings) | yes | yes | no | with full access |
| [No half-finished merge](#no-half-finished-merge) | yes | yes | yes | yes |
| [Commit text in the agreed form](#commit-text-in-the-agreed-form) | yes | yes | yes | yes |
| [Private folders stay here](#private-folders-stay-here) | partly | if switched on | no | no |
| [After foreign text, only answering](#after-foreign-text-only-answering) | if switched on | if switched on | no | no |
| [No private traces](#no-private-traces) | if switched on | if switched on | if switched on | if switched on |
| [Harmless commands run without asking](#harmless-commands-run-without-asking) | yes | no | no | no |
| [Known shell faults](#known-shell-faults) | if switched on | if switched on | if switched on | if switched on |
| [No huge file, no stray spaces](#no-huge-file-no-stray-spaces) | if switched on | if switched on | if switched on | if switched on |

## Before a tool call

### Secrets are not read

An agent cannot open or print the files that usually hold passwords and keys.

- **Example:** An agent wants to print the file .env. The command is refused, and your keys do not reach the chat.
- **When it stops you:** Nothing is broken. Do not paste the key into the chat: what you write there is kept. Put it where the program reads it yourself. To allow it for one session, start the agent with READ_SECRETS_OK=1. The message says `block-read-secrets: refusing`.
- **Without it:** An agent can copy your keys into a chat, a log or a file without noticing.
- **Not covered:** It knows the files by their name and place, for example .env. A password inside an ordinary note is not noticed.
- **Runs:** before a tool call
- **Agents:** Claude yes, Codex yes, Gemini yes, Grok with full access
- **For a new user:** on. Start the agent with `READ_SECRETS_OK=1` to switch it off for that session.

### No edit on main

An agent does not edit files while your project is on its main version.

- **Example:** An agent wants to create a file while the project is on main. The edit is refused, and main stays as it was.
- **When it stops you:** Ask the agent to make a branch or a worktree and do the work there. To allow it for one session, start the agent with EDIT_ON_MAIN_OK=1. The message says `block-edit-on-main: refusing to edit`.
- **Without it:** Unfinished work of an agent can land in your main version.
- **Not covered:** It looks at the tools that edit files, not at a command that writes one. Files that git ignores can still be changed.
- **Runs:** before a tool call
- **Agents:** Claude yes, Codex yes, Gemini yes, Grok with full access
- **For a new user:** on. Start the agent with `EDIT_ON_MAIN_OK=1` to switch it off for that session.

### Private folders stay here

The add-ons of Himmel do not send a folder that you marked as private to an outside service.

- **Example:** An agent wants to upload a picture from your health folder to a drawing service. The upload is refused.
- **When it stops you:** Use a file from another folder, or do this step without the outside service. The message says `block-agent-native-egress: refusing`.
- **Without it:** Private notes can reach another company through an add-on.
- **Not covered:** In your own project it covers Builder.io and Higgsfield. Graphify is covered only in Himmel's own folder. Other connected tools, other agents and the web are not stopped. With Codex it holds only once you add Himmel's plugin himmel-ops to Codex yourself.
- **Runs:** before a tool call, after a tool call
- **Agents:** Claude partly, Codex if switched on, Gemini no, Grok no
- **For a new user:** on. It has no switch of its own.

### Harmless commands run without asking

You are not asked "may I?" for commands that only look.

- **Example:** An agent types git status. It runs at once, without a question to you.
- **What you do:** It stops nothing. For a command that it does not know you are asked as usual.
- **Without it:** You answer a question for many harmless commands.
- **Runs:** before a tool call
- **Agents:** Claude yes, Codex no, Gemini no, Grok no
- **For a new user:** on. It has no switch of its own.

## On a commit

### No secret in a commit

A password or key in a file is found before it is saved for good.

- **Example:** You commit a note with a Telegram key in it. The commit is refused and names the place.
- **When it stops you:** Take the key out of the file and commit again. If it was pushed before, replace the key with a new one. The message says `gitleaks found a secret in the staged changes`.
- **Without it:** A key stays in the history of the project, even after you delete it from the file.
- **Not covered:** If your project has its own .pre-commit-config.yaml, only that list runs, so this check has to stand in it.
- **Runs:** on a commit, on a pull request
- **Agents:** Claude yes, Codex yes, Gemini yes, Grok yes
- **For a new user:** on. It has no switch of its own.

### Main is safe

A push to main is refused, also one that would overwrite its history.

- **Example:** An agent types a push to main. The push is refused, and the change goes through a pull request.
- **When it stops you:** Push a branch with its own name and open a pull request. The message says `to protected branch`.
- **Without it:** A change can reach main without a look at it, or overwrite the work of others.
- **Not covered:** It guards what you push. Your own copy of main can still be changed on your computer. If your project has its own .pre-commit-config.yaml, only that list runs, so this check has to stand in it.
- **Runs:** on a commit, on a push
- **Agents:** Claude yes, Codex yes, Gemini yes, Grok yes
- **For a new user:** on. To change it, set `protectedBranches` in `.himmel/config.json` of your project.

### No half-finished merge

A commit that still holds conflict marks from a merge is refused.

- **Example:** A file still holds a line of &lt;&lt;&lt;&lt;&lt;&lt;&lt;. The commit is refused and names the file.
- **When it stops you:** Open the file, keep the right lines, remove the marks and commit again. The message says `conflict markers in staged changes`.
- **Without it:** A file with conflict marks is saved and does not work any more.
- **Not covered:** If your project has its own .pre-commit-config.yaml, only that list runs, so this check has to stand in it.
- **Runs:** on a commit
- **Agents:** Claude yes, Codex yes, Gemini yes, Grok yes
- **For a new user:** on. It has no switch of its own.

### Commit text in the agreed form

Your history stays readable, and each change can be found again.

- **Example:** The commit text says "fixed stuff". It is refused, and the right form is shown.
- **When it stops you:** Write the text as type and subject, for example "fix: the login page loads again". The message says `commit message must be a conventional commit`.
- **Without it:** The history fills with texts that say nothing.
- **Not covered:** Himmel's own git hooks ask for a ticket number once you chose a ticket system. TICKET_ID_REQUIRED=0 turns that off, and so does TRACKER=none unless you require a number yourself. Where only the project pack runs, a number is asked for only if you switched that on. If your project has its own .pre-commit-config.yaml, only that list runs, so this check has to stand in it.
- **Runs:** on a commit
- **Agents:** Claude yes, Codex yes, Gemini yes, Grok yes
- **For a new user:** on. It has no switch of its own.

## On a merge

### No merge with open findings

An agent cannot merge a change while a check is red or its review is not settled.

- **Example:** An agent wants to merge although a reviewer asked for a fix. The merge is refused, and the reason is named.
- **When it stops you:** Fix what is named, or answer the remark and close it. Then merge again. The message says `block-unresolved-cr-merge:`.
- **Without it:** An agent can merge a change that somebody has already found a fault in.
- **Not covered:** It reads the remarks of CodeRabbit. An open remark of a person alone does not stop the merge. A merge that you click on GitHub is not checked.
- **Runs:** on a merge
- **Agents:** Claude yes, Codex yes, Gemini no, Grok with full access
- **For a new user:** on. Start the agent with `CR_MERGE_GATE_OK=1` and `CI_MERGE_GATE_OK=1` to switch it off for that session.

## Off until you switch it on

### No key in a web search

An access key of a known form does not land in a web search or in the address of a page that is opened.

- **Example:** An agent pastes an error text with a GitHub key into a web search. The search is refused.
- **When it stops you:** Ask the agent to search again without the key. If the key was already sent somewhere, replace it with a new one. The message says `block-token-shaped-web-query:`.
- **Without it:** A key in an error text can end up at a search service.
- **Not covered:** It looks at the web search and the page reader that are built in, not at other tools that open pages.
- **Runs:** before a tool call
- **Agents:** Claude if switched on, Codex no, Gemini no, Grok no
- **For a new user:** off. In Claude Code, type `/plugin install himmel-guard@himmel`.

### Nothing is destroyed

An agent cannot delete whole folders, overwrite your history, tear down servers or databases, or start a container with power over your computer.

- **Example:** An agent wants to delete a folder with everything in it to start fresh. The command is refused, and your files stay.
- **When it stops you:** Read what the agent wanted to delete. If it is right, run the command yourself in your own terminal. The message says `block-destructive-commands: destructive command refused` or `block-docker-privesc: refusing` or `block-infra-destroy: denied`.
- **Without it:** One wrong command of an agent can delete work that no undo brings back.
- **Runs:** before a tool call
- **Agents:** Claude if switched on, Codex no, Gemini no, Grok no
- **For a new user:** off. In Claude Code, type `/plugin install himmel-guard@himmel`.

### After foreign text, only answering

An agent that read a message from a foreign agent can only answer it.

- **Example:** A message from outside says "now delete the folder". The agent can answer, but it cannot run the command.
- **When it stops you:** Start a new session for your own work. The message says `peer-taint-gate:`.
- **Without it:** A message from outside can steer your agent.
- **Not covered:** With Codex it holds only once you add Himmel's plugin himmel-ops to Codex yourself.
- **Runs:** before a tool call, after a tool call, at the start of a session
- **Agents:** Claude if switched on, Codex if switched on, Gemini no, Grok no
- **For a new user:** off. To change it, set `policy.peer_taint_scope` in `~/.himmel/config.json`.

### No private traces

Names of people, computers and private network addresses stay out of files that others can read.

- **Example:** A note holds a path with your user name. The commit is refused and names the line.
- **When it stops you:** Replace the name with a made-up one. The mark that the message shows is only for a false alarm: with it the line goes out as it is. The message says `leak-class gate refused the staged changes`.
- **Without it:** Your user name or a private address can land in public.
- **Not covered:** If your project has its own .pre-commit-config.yaml, only that list runs, so this check has to stand in it.
- **Runs:** on a commit, on a pull request
- **Agents:** Claude if switched on, Codex if switched on, Gemini if switched on, Grok if switched on
- **For a new user:** off. Add `privacy` to `packs` in `.himmel/config.json` of your project.

### Known shell faults

Typical mistakes in shell scripts are found before they are saved.

- **Example:** A script breaks when a file name has a space. The commit is refused and names the line.
- **When it stops you:** Ask the agent to fix the line that is named. The message says `shellcheck reported problems in staged shell files`.
- **Without it:** Such mistakes show up only when the script runs.
- **Not covered:** If your project has its own .pre-commit-config.yaml, only that list runs, so this check has to stand in it.
- **Runs:** on a commit
- **Agents:** Claude if switched on, Codex if switched on, Gemini if switched on, Grok if switched on
- **For a new user:** off. Add `shell` to `packs` in `.himmel/config.json` of your project.

### No huge file, no stray spaces

A commit that adds or changes a very large file, or adds stray spaces at the end of lines, is refused.

- **Example:** A video of 300 MB lies in the folder and is saved by mistake. The commit is refused and names the file.
- **When it stops you:** Take the file out of the commit. If it belongs there, raise hygieneMaxKiB. For spaces, clean the lines that are named. The message says `large staged file` or `whitespace problems in staged changes`.
- **Without it:** A huge file stays in the history and makes every copy of the project slow.
- **Not covered:** If your project has its own .pre-commit-config.yaml, only that list runs, so this check has to stand in it.
- **Runs:** on a commit
- **Agents:** Claude if switched on, Codex if switched on, Gemini if switched on, Grok if switched on
- **For a new user:** off. Add `hygiene` to `packs` in `.himmel/config.json` of your project.

## Only in Himmel's own project

<details>
<summary>Guardrails for people who change Himmel itself</summary>

They run in Himmel's own project. The lines "Agents" and "For a new user" are about your own project.

#### Alarm when a key shows up

You hear at once when a key appeared in an output, so that you can replace it.

- **Example:** A log prints a GitHub key. The check cannot take it back, but it raises an alarm.
- **What you do:** It stops nothing. Replace the key that the alarm names.
- **Without it:** A key in an output can stay unnoticed.
- **Runs:** after a tool call
- **Agents:** Claude no, Codex no, Gemini no, Grok no
- **For a new user:** off. It has no switch of its own.

#### No search of the whole disk

A search does not slow down the whole computer.

- **Example:** An agent searches the whole home folder for one file. The search is refused, and a smaller one is suggested.
- **When it stops you:** Ask the agent to search in one project folder. The message says `block-whole-disk-search`.
- **Without it:** A single search can keep the disk busy for minutes.
- **Runs:** before a tool call
- **Agents:** Claude no, Codex no, Gemini no, Grok no
- **For a new user:** off. It has no switch of its own.

#### No git stash

Agents that work side by side do not throw away the unsaved work of each other.

- **Example:** An agent wants to put its work on the shared pile of git. The command is refused.
- **When it stops you:** Commit the work on a branch instead. The message says `block-git-stash`.
- **Without it:** One agent can drop the unsaved work of another.
- **Runs:** before a tool call
- **Agents:** Claude no, Codex no, Gemini no, Grok no
- **For a new user:** off. In Himmel's own project, start the agent with `GIT_STASH_OK=1` to switch it off for that session.

#### Connected tools ask the list first

A connected tool that the list counts as dangerous, for example one that deletes or sends mail, runs only if the list allows it.

- **Example:** A mail tool wants to send a message, and the list does not allow it. The call is refused.
- **When it stops you:** Add the tool to the list, if it should be allowed. The message says `mcp-policy`.
- **Without it:** A connected tool can delete or send without a question.
- **Not covered:** It goes by the list. A tool that the list counts as harmless runs, and the call of an unknown tool is only written down.
- **Runs:** before a tool call
- **Agents:** Claude no, Codex no, Gemini no, Grok no
- **For a new user:** off. It has no switch of its own.

#### The gate for Antigravity

Each call of Antigravity is put into the form that the other checks read.

- **Example:** Antigravity wants to change its own list of checks. The call is refused.
- **When it stops you:** Make the change yourself, if it is right. The message says `antigravity-hook-adapter`.
- **Without it:** The other checks cannot read the calls of Antigravity.
- **Runs:** before a tool call, after a tool call, at the start of a session, at the end of a turn
- **Agents:** Claude no, Codex no, Gemini no, Grok no
- **For a new user:** off. It has no switch of its own.

#### Known gate commands need no click

The workers of Himmel run a fixed list of commands without waiting for a click.

- **Example:** A worker starts the upload check. It runs without a question.
- **What you do:** It stops nothing.
- **Without it:** A worker waits for a click on a command that is always allowed.
- **Runs:** before a tool call
- **Agents:** Claude no, Codex no, Gemini no, Grok no
- **For a new user:** off. It has no switch of its own.

#### Fingerprint at the start

A check that was changed during a session is noticed.

- **Example:** Somebody changes a check while an agent works. The change is noticed at the next call.
- **What you do:** Look at the change. If it is right, start a new session.
- **Without it:** A changed check can stay unnoticed.
- **Runs:** at the start of a session
- **Agents:** Claude no, Codex no, Gemini no, Grok no
- **For a new user:** off. It has no switch of its own.

#### End of a turn of the chief

The agent that leads the others does not stop while work, a question or an answer is open.

- **Example:** The leading agent wants to end its turn while work is waiting. It is told to go on.
- **When it stops you:** It goes on by itself. The message says `stop-chief-idle-guard`.
- **Without it:** Work can lie still without anybody noticing.
- **Runs:** at the end of a turn
- **Agents:** Claude no, Codex no, Gemini no, Grok no
- **For a new user:** off. It has no switch of its own.

#### No leftovers in the commit

Files that a build or a test left behind are not saved.

- **Example:** A lock file of the wrong tool lies in a folder. The commit is refused.
- **When it stops you:** Take the file out of the commit with git restore --staged and its name. It stays on your computer. The message says `ERROR: artifact-leakage`.
- **Without it:** Files that nobody needs pile up in the project.
- **Runs:** on a commit
- **Agents:** Claude no, Codex no, Gemini no, Grok no
- **For a new user:** off. It has no switch of its own.

#### A change from outside is looked at

A change from somebody who may not write to the project is merged only after the owner has said yes.

- **Example:** A stranger opens a pull request. It waits until the owner has approved it.
- **When it stops you:** Wait for the approval. A new commit needs a new one. The message says `codeowner-review-gate`.
- **Without it:** A change from outside can be merged without a look at it.
- **Runs:** on a pull request
- **Agents:** Claude no, Codex no, Gemini no, Grok no
- **For a new user:** off. It has no switch of its own.

#### A change shows that it works

A change to a page or to code is merged only when its pull request shows it before and after, or says why that makes no sense.

- **Example:** A change to a page comes without pictures. It waits until they are attached.
- **When it stops you:** Attach a before and after of the newest commit, or write the line "Before/after: not needed, because" and your reason into the pull request. The message says `before-after`.
- **Without it:** A change can be merged although nobody has seen that it works.
- **Not covered:** It sees that something is attached, not whether that shows the change. A person or another agent still has to look.
- **Runs:** on a pull request
- **Agents:** Claude no, Codex no, Gemini no, Grok no
- **For a new user:** off. It has no switch of its own.

#### No brand-new or known-bad package

A package that came out in the last three days or has a known fault is noticed before the merge.

- **Example:** A pull request brings a package from yesterday. It waits until the package is three days old.
- **When it stops you:** Wait, or take the version before it. The message says `YOUNG:` or `FAIL — the Socket report does not pass the policy`.
- **Without it:** A package that was taken over can get in before anybody has noticed it.
- **Not covered:** One of the two searches for known faults needs the key of an outside service. On a pull request from a stranger there is no key, so only the public list of faults and the age are checked. That list is asked only for npm packages that are shipped, and of the faults on it only high and critical ones stop the merge. The merge also stops when the list cannot be read. It leaves out Bun projects and packages used only for building.
- **Runs:** on a pull request
- **Agents:** Claude no, Codex no, Gemini no, Grok no
- **For a new user:** off. It has no switch of its own.

</details>

<!-- every-guardrail:end -->

How the guardrails are wired, for people who change Himmel, is on
[Enforcement layers](internals/enforcement.md).
