---
name: gh-init
description: Bootstrap or verify GitHub CLI auth. Use when asked to set up gh, check gh auth or whether gh is logged in. Not PR ops or Jira setup.
---

# gh-init

The user wants to verify forge auth (or wants instructions to log in).

Run this block. It detects the forge from the `origin` remote (defaulting to GitHub): on a GitHub repo it verifies `gh` auth + scopes; on a Bitbucket repo it checks the himmel `bitbucket` CLI auth (`BITBUCKET_EMAIL` + `BITBUCKET_API_TOKEN`) instead of `gh` OAuth scopes.

```bash
node <himmel>/plugins/himmel-gh/lib/init-cli.mjs
```

Positionals: the block takes none. Replace the whole token, its quotes included, with the value in single quotes, writing a `'` inside it as `'\''`; drop a whole `${n:+…}` group when its value is absent; for a long body, use the command's `--body-file` or `--desc-file`.

`<himmel>` is the absolute path of the himmel primary checkout: the value of `printenv HIMMEL_REPO`, or, when that prints nothing, the parent folder of `git rev-parse --path-format=absolute --git-common-dir`. Type the path itself into the command, in double quotes. If the first file the block names under `<himmel>` does not exist there, stop and say `HIMMEL_REPO` must name the himmel checkout.

The rules around the block (what to ask for, what the output means) are in `plugins/himmel-gh/commands/gh-init.md`: read it before running the block.

Output the single one-line summary the block prints. If it exits non-zero with `gh NOT logged in`, tell the user to run `gh auth login --web` from their own terminal — that flow is interactive (browser) and cannot be automated. If it exits non-zero with `bitbucket NOT authenticated`, tell the user to set `BITBUCKET_EMAIL` + `BITBUCKET_API_TOKEN`.
