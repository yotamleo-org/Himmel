# What holds for your agent

Himmel's checks do not reach every agent in the same way. This table says what
holds in your own project after you installed Himmel there.

- **yes**: the check is on after the install. With Codex you approve the checks
  first, see [below](#with-codex-approve-the-checks-once).
- **partly**: it covers only some tools or paths. The limits under the table say which.
- **with full access**: it works in T3 Code threads that run with full access.
- **if switched on**: it is off by default.
- **no**: Himmel does not check this for that agent.

Gemini means Gemini in Antigravity, Grok means Grok Build.

<!-- The part between the two marks is made from scripts/guardrails/checks.json. Do not edit it here; run: node scripts/docs/gen-checks-pages.mjs -->
<!-- checks-by-agent:start -->

| What the check gives you | Claude | Codex | Gemini | Grok |
|---|---|---|---|---|
| **Secrets are not read.** An agent cannot open or print the files that usually hold passwords and keys. | yes | yes | yes | with full access |
| **No key in a web search.** An access key of a known form does not land in a web search or in the address of a page that is opened. | if switched on | no | no | no |
| **No secret in a commit.** A password or key in a file is found before it is saved for good. | yes | yes | yes | yes |
| **Nothing is destroyed.** An agent cannot delete whole folders, overwrite your history or kill programs by force. | yes | yes | yes | with full access |
| **Servers and databases stay.** An agent cannot tear down servers or databases, or start a container with power over your computer. | if switched on | no | no | no |
| **No edit on main.** An agent does not edit files while your project is on its main version. | yes | yes | yes | with full access |
| **Main is safe.** A push to main is refused, also one that would overwrite its history. | yes | yes | yes | yes |
| **No merge with open findings.** An agent cannot merge a change while a check is red or its review is not settled. | yes | yes | no | with full access |
| **No half-finished merge.** A commit that still holds conflict marks from a merge is refused. | yes | yes | yes | yes |
| **Commit text in the agreed form.** Your history stays readable, and each change can be found again. | yes | yes | yes | yes |
| **Private folders stay here.** The add-ons of Himmel do not send a folder that you marked as private to an outside service. | partly | if switched on | no | no |
| **After foreign text, only answering.** An agent that read a message from a foreign agent can only answer it. | if switched on | if switched on | no | no |
| **No private traces.** Names of people, computers and private network addresses stay out of files that others can read. | if switched on | if switched on | if switched on | if switched on |
| **Harmless commands run without asking.** You are not asked "may I?" for commands that only look. | yes | no | no | no |
| **Known shell faults.** Typical mistakes in shell scripts are found before they are saved. | if switched on | if switched on | if switched on | if switched on |
| **No huge file, no stray spaces.** A commit that adds or changes a very large file, or adds stray spaces at the end of lines, is refused. | if switched on | if switched on | if switched on | if switched on |

## What a check does not cover

- **Secrets are not read.** It knows the files by their name and place, for example .env. A password inside an ordinary note is not noticed.
- **No key in a web search.** It looks at the web search and the page reader that are built in, not at other tools that open pages.
- **No secret in a commit.** If your project has its own .pre-commit-config.yaml, only that list runs, so this check has to stand in it.
- **Nothing is destroyed.** Build and cache folders such as node_modules may still be deleted. A program or script that deletes files by itself is not noticed.
- **No edit on main.** It looks at the tools that edit files, not at a command that writes one. Files that git ignores can still be changed.
- **Main is safe.** It guards what you push. Your own copy of main can still be changed on your computer. If your project has its own .pre-commit-config.yaml, only that list runs, so this check has to stand in it.
- **No merge with open findings.** It reads the remarks of CodeRabbit. An open remark of a person alone does not stop the merge. A merge that you click on GitHub is not checked.
- **No half-finished merge.** If your project has its own .pre-commit-config.yaml, only that list runs, so this check has to stand in it.
- **Commit text in the agreed form.** Himmel's own git hooks ask for a ticket number once you chose a ticket system. TICKET_ID_REQUIRED=0 turns that off, and so does TRACKER=none unless you require a number yourself. Where only the project pack runs, a number is asked for only if you switched that on. If your project has its own .pre-commit-config.yaml, only that list runs, so this check has to stand in it.
- **Private folders stay here.** In your own project it covers Builder.io and Higgsfield. Graphify is covered only in Himmel's own folder. Other connected tools, other agents and the web are not stopped. With Codex it holds only once you add Himmel's plugin himmel-ops to Codex yourself.
- **After foreign text, only answering.** With Codex it holds only once you add Himmel's plugin himmel-ops to Codex yourself.
- **No private traces.** If your project has its own .pre-commit-config.yaml, only that list runs, so this check has to stand in it.
- **Known shell faults.** If your project has its own .pre-commit-config.yaml, only that list runs, so this check has to stand in it.
- **No huge file, no stray spaces.** If your project has its own .pre-commit-config.yaml, only that list runs, so this check has to stand in it.

<!-- checks-by-agent:end -->

## With Codex: approve the checks once

Open `codex` in your project, type `/hooks`, read the checks and approve them.
Until you do, Codex runs without the checks on tool calls. The checks on a
commit and a push are git hooks. They need no approval and run for every agent.

What the install sets up for each agent is on
[Install on your project](setup/install.md#which-agents-are-checked-in-your-project).
