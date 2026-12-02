---
name: jira-transition
description: Move a Jira issue to another status. Use when asked to "move PROJ-46 to In Progress". Needs a key and a target status. Not PR status changes.
---

Run this block with the key and target status from the user's message in place of `"$1"` and `"$2"`. The block resolves the transition ID from the metadata cache.

```bash
TID=$(node <himmel>/plugins/himmel-jira/lib/transition-resolver.mjs --key "$1" --status "$2")
himmel-run jira --summary-regex '^Transitioned ' -- node <himmel>/scripts/jira/dist/index.js transition "$1" "$TID"
```

Positionals: `"$1"` is the issue key and `"$2"` is the target status name. Replace the whole token, its quotes included, with the value in single quotes, writing a `'` inside it as `'\''`; drop a whole `${n:+…}` group when its value is absent; for a long body, use the command's `--body-file` or `--desc-file`.

`<himmel>` is the absolute path of the himmel primary checkout: the value of `printenv HIMMEL_REPO`, or, when that prints nothing, the parent folder of `git rev-parse --path-format=absolute --git-common-dir`. Type the path itself into the command, in double quotes. If the first file the block names under `<himmel>` does not exist there, stop and say `HIMMEL_REPO` must name the himmel checkout.

`himmel-run` only shortens the output; when it is not on PATH, run the part after `--` alone.

The rules around the block (what to ask for, what the output means) are in `plugins/himmel-jira/commands/jira-transition.md`: read it before running the block.
