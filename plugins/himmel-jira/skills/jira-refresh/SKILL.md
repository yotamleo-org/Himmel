---
name: jira-refresh
description: Refresh the Jira metadata cache. Use when asked to "refresh jira metadata" or when the jira cache is stale.
---

Run this block. It re-fetches projects, issue types, and transitions into `himmel-cli/jira/metadata.json` under `$XDG_CACHE_HOME` (default `~/.cache`).

```bash
node <himmel>/plugins/himmel-jira/lib/init-cli.mjs --discover
```

Positionals: the block takes none. Replace the whole token, its quotes included, with the value in single quotes, writing a `'` inside it as `'\''`; drop a whole `${n:+…}` group when its value is absent; for a long body, use the command's `--body-file` or `--desc-file`.

`<himmel>` is the absolute path of the himmel primary checkout: the value of `printenv HIMMEL_REPO`, or, when that prints nothing, the parent folder of `git rev-parse --path-format=absolute --git-common-dir`. Type the path itself into the command, in double quotes. If the first file the block names under `<himmel>` does not exist there, stop and say `HIMMEL_REPO` must name the himmel checkout.

The rules around the block (what to ask for, what the output means) are in `plugins/himmel-jira/commands/jira-refresh.md`: read it before running the block.

Output the one-line summary only.
