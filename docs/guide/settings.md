# Settings

Himmel works with the tickets, tests and reviewers your project already has.
This page shows how to connect them, what people change most, and how it works
with several projects.

## Open the settings

```bash
himmelctl ui
```

The first start takes about a minute. It prints a link and runs until you close
it. Open the link, and choose **Configure**, then **Project settings**.
At the top you choose whom a change is for: **All projects**, or one project.

- **Save** writes the change.
- **Same as all projects again** takes back what you chose for one project.
- **History** shows every saved change. **Put back** brings the old value back.

You can do the same in a terminal. `himmelctl config help` lists the settings
with their values, `himmelctl config history` shows what was changed, and
`himmelctl config put-back <id>` takes one change back.

If `himmelctl` is not on your `PATH`, use
`node ~/himmel/scripts/himmelctl/bin.js` instead. The settings in the browser
need [bun](https://bun.sh); the ones in the terminal do not.

## Keep what your project uses

### Your tickets

Run one of these in the folder of your project:

```bash
himmelctl config set commit.tracker github   # the issues of this project on GitHub
himmelctl config set commit.tracker jira     # a Jira project
himmelctl config set commit.tracker local    # a list that himmel keeps on your computer
himmelctl config set commit.tracker none     # no tickets
```

Then look whether it works:

```bash
himmelctl ticket list
```

You should see the tickets of the project, each with its number, its state and
its title. Your agents use the same command to read a ticket, comment on it and
close it.

- GitHub needs a project that is on GitHub, and the `gh` program, signed in
  with `gh auth login`.
- Jira needs the address of your site, your email, your project key and a token:
  [how to set up Jira](../setup/install.md#minimal-config).
- Once you chose a ticket system, every commit has to name a ticket. To keep
  the tickets without that rule:
  `himmelctl config set commit.ticketIdRequired off`.

### Your tests

There is nothing to connect. Write the command that runs your tests into the
rule file of your project, `AGENTS.md` or `CLAUDE.md`, where your agents look
for it. A worker runs the tests of the part it changed.

Checks that run on GitHub count too: with Claude and Codex, an agent cannot
merge a pull request while one of them is red.

### Your reviewer

An agent of another model family reads each change before an agent merges it.
You can choose another rule, or a reviewer of your own, for each project:
[Cross-family code review](lead-and-worker.md#cross-family-code-review).

If your project uses CodeRabbit, run this in the folder of your project. Its
open remarks then count too: Claude and Codex cannot merge before they are
answered.

```bash
bash ~/himmel/scripts/handover/code-review.sh set coderabbit best-effort
```

## What people change most

| You want | Do this |
|---|---|
| to edit files on main in a project of your own | [Make the project single-writer](../setup/install.md#adapting-himmel-to-a-repo-that-is-not-himmel) |
| to let Claude edit on main once | start it with `EDIT_ON_MAIN_OK=1 claude` |
| commit titles in any form | `himmelctl config set commit.conventional off` |
| the form only for titles of pull requests | `himmelctl config set commit.conventional pull-requests` |
| commits that need no ticket | `himmelctl config set commit.ticketIdRequired off` |
| fewer plugins in each Claude session | `himmelctl profile lean` |
| another reviewer, or none | [Cross-family code review](lead-and-worker.md#cross-family-code-review) |
| session notes in a vault | [A notes vault for this project](../setup/install.md#a-notes-vault-for-this-project-optional) |
| only finished releases, or early ones too | [Release channels](../setup/updating.md#release-channels) |
| a check on or off | [Every guardrail](../every-guardrail.md) |

Every other setting is on [Every setting](../config-settings.md).

## Several projects

Himmel stands on your computer once, in `~/himmel`. Each project gets its own
copies of the checks.

| You want to | Do this |
|---|---|
| add a project | [Install](../setup/install.md) it there, as you did in the first one |
| see which projects have himmel | `himmelctl projects` |
| update himmel and all projects | `bash ~/himmel/scripts/himmel-update.sh --projects`, then commit the result in each project |
| take himmel out of one project | `himmelctl uninstall --scope project` in its folder |

- **Settings.** A choice for one project wins over the one for all projects.
  It stands in `.himmel/project.conf`, in the project. Commit this file, and
  everybody who works on the project has the same settings.
- **Notes.** Each project can have a vault of its own, and a project without
  one writes no notes.
- **Tickets.** Each project has its own ticket system.
