---
name: gh-pr-comments
description: List the review threads on one PR. Use when asked "what comments are on PR 97". Needs a PR number. Not Jira or issue comments.
---

# gh-pr-comments

The user wants to see review threads on a specific PR (open + resolved).

Extract the PR number from the user's message and run this block with it in place of `"$1"`:

Variables the block reads and does not set: `owner` and `name` (set by the `eval` line).

```bash
eval "$(node <himmel>/plugins/himmel-gh/lib/repo-context-cli.mjs)"
himmel-run gh --summary-regex 'threads=(\d+ unresolved=\d+)' -- node <himmel>/plugins/himmel-gh/lib/threads-list-cli.mjs --owner "$owner" --repo "$name" --number "$1"
```

Positionals: `"$1"` is the PR number. Replace the whole token, its quotes included, with the value in single quotes, writing a `'` inside it as `'\''`; drop a whole `${n:+…}` group when its value is absent; for a long body, use the command's `--body-file` or `--desc-file`.

`<himmel>` is the absolute path of the himmel primary checkout: the value of `printenv HIMMEL_REPO`, or, when that prints nothing, the parent folder of `git rev-parse --path-format=absolute --git-common-dir`. Type the path itself into the command, in double quotes. If the first file the block names under `<himmel>` does not exist there, stop and say `HIMMEL_REPO` must name the himmel checkout.

`himmel-run` only shortens the output; when it is not on PATH, run the part after `--` alone.

The rules around the block (what to ask for, what the output means) are in `plugins/himmel-gh/commands/gh-pr-comments.md`: read it before running the block.

Output only the runner's one-line summary (e.g. `threads=5 unresolved=2`). If the user asks for the full table, read `normal.log` in the `himmel-run` gh log directory (see the README) — the per-thread 6-char prefixes shown there feed the gh-pr-reply skill, or the resolve helper `node <himmel>/plugins/himmel-gh/lib/thread-resolve-action-cli.mjs` the worker preface names.
