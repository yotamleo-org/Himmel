## 6. Ticket

Every PR carries a Jira ticket. Search first:

```bash
node <repo-root>/scripts/jira/dist/index.js list --jql "project = HIMMEL AND summary ~ 'graphify' AND statusCategory != Done" --limit 10
```

Reuse an open ticket for this exact bump if one exists; otherwise file one
(absolute path from the primary checkout, `--desc-file` for the body — a
heredoc/`$( )` shape gets refused by `block-jira-compound-write.sh`):

```bash
node <repo-root>/scripts/jira/dist/index.js create --type Task --title "Bump <name> pin <old> -> <new> (fork-drift)" --sector "Deployment" --labels standalone --proposed-version <current version> --desc-file <path>
```

`create` also refuses a Task, Story or Bug with no `--sector` or with neither `--parent <EPIC>` nor `--labels standalone`, and one with no placement: `--proposed-version <v>` files it with a `proposed-<v>` label and no fixVersion, and queues its INTAKE request toward `<v>` (refused when no release is declared), while `--fix-version <v>` places it in that version. The line above carries all three.

`create` refuses a body without the seven sections `## Impact` / `## What` /
`## Why` / `## Plan` / `## DoD` / `## Proof` / `## Agent detail`, where Plan and DoD each hold
a real bullet or numbered line. Put the plain block
first (what a user would notice, in plain words); the Agent detail section should
name: the drift guard line, the two files moved, the tracking issue number, and
that this was applied by the nightly cadence.
