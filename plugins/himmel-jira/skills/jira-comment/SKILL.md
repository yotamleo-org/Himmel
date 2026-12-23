---
name: jira-comment
description: Add a comment to a Jira issue. Use when asked to "comment on PROJ-46 saying ...". Needs an explicit Jira key. Not PR or GitHub comments.
---

Run this block with the key and the body text the user wants to post in place of `"$1"` and `"$2"`. If the user described the comment but gave no exact text, write it from their description; ask in plain text only when you cannot tell what it should say. Replace `"${@:3}"` with each `--attach <path>` the user named (repeatable), or with nothing.

```bash
himmel-run jira --summary-regex '(comment added|OK)' -- node <himmel>/scripts/jira/dist/index.js comment "$1" "$2" "${@:3}"
```

Positionals: `"$1"` is the issue key, `"$2"` is the comment body and `"${@:3}"` is any `--attach <path>` flags, each its own word. Replace the whole token, its quotes included, with the value in single quotes, writing a `'` inside it as `'\''`; drop a whole `${n:+…}` group when its value is absent; for a long body, use the command's `--body-file` or `--desc-file`.

`<himmel>` is the absolute path of the himmel primary checkout: the value of `printenv HIMMEL_REPO`, or, when that prints nothing, the parent folder of `git rev-parse --path-format=absolute --git-common-dir`. Type the path itself into the command, in double quotes. If the first file the block names under `<himmel>` does not exist there, stop and say `HIMMEL_REPO` must name the himmel checkout.

`himmel-run` only shortens the output; when it is not on PATH, run the part after `--` alone.

The rules around the block (what to ask for, what the output means) are in `plugins/himmel-jira/commands/jira-comment.md`: read it before running the block.
