---
name: jira-list
description: List Jira issues. Use when asked "what jira tickets are open" or to "list HIMMEL stories". Not PR lists or unscoped issues.
---

Run this block with the project and (optional) status the user mentioned. For each of the groups `${1:+--project "$1"}` and `${2:+--status "$2"}`: when its value was given, write the group's text with `"$1"` or `"$2"` replaced by the value as the rule below says (for example `--project 'HIMMEL'`); when it was not given, drop the whole group. When no project is given, the CLI falls back to `JIRA_PROJECT_KEY`.

```bash
himmel-run jira --summary-regex '^(\d+) issues?' -- node <himmel>/scripts/jira/dist/index.js list ${1:+--project "$1"} ${2:+--status "$2"}
```

Positionals: `${1:+--project "$1"}` is the project and `${2:+--status "$2"}` is the status. Replace the whole token, its quotes included, with the value in single quotes, writing a `'` inside it as `'\''`; drop a whole `${n:+…}` group when its value is absent; for a long body, use the command's `--body-file` or `--desc-file`.

`<himmel>` is the absolute path of the himmel primary checkout: the value of `printenv HIMMEL_REPO`, or, when that prints nothing, the parent folder of `git rev-parse --path-format=absolute --git-common-dir`. Type the path itself into the command, in double quotes. If the first file the block names under `<himmel>` does not exist there, stop and say `HIMMEL_REPO` must name the himmel checkout.

`himmel-run` only shortens the output; when it is not on PATH, run the part after `--` alone.

The rules around the block (what to ask for, what the output means) are in `plugins/himmel-jira/commands/jira-list.md`: read it before running the block.
