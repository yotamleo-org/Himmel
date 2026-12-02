---
name: jira-get
description: Show one Jira issue by key. Use when asked to show or read a Jira issue such as PROJ-46 ("show me PROJ-46"). Needs a key [A-Z]+-\d+. Not PR numbers, comments or transitions.
---

Run this block with the exact key the user mentioned in place of `"$1"`:

```bash
himmel-run jira --summary-regex '^([A-Z]+-\d+\s+\S+\s+\S+\s+.*)$' -- node <himmel>/scripts/jira/dist/index.js get "$1"
```

Positionals: `"$1"` is the issue key. Replace the whole token, its quotes included, with the value in single quotes, writing a `'` inside it as `'\''`; drop a whole `${n:+…}` group when its value is absent; for a long body, use the command's `--body-file` or `--desc-file`.

`<himmel>` is the absolute path of the himmel primary checkout: the value of `printenv HIMMEL_REPO`, or, when that prints nothing, the parent folder of `git rev-parse --path-format=absolute --git-common-dir`. Type the path itself into the command, in double quotes. If the first file the block names under `<himmel>` does not exist there, stop and say `HIMMEL_REPO` must name the himmel checkout.

`himmel-run` only shortens the output; when it is not on PATH, run the part after `--` alone.

The rules around the block (what to ask for, what the output means) are in `plugins/himmel-jira/commands/jira-get.md`: read it before running the block.
