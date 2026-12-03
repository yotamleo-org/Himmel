---
name: gh-pr-reply
description: Reply to one PR review thread by its 6-char prefix. Use when asked to "reply to thread a3f2c1". Not general PR comments or Jira.
---

# gh-pr-reply

The user wants to post a reply to a specific PR review thread, identified by 6-char prefix from the gh-pr-comments skill's output.

Extract the prefix and the reply body from the user's message. If the user has not yet run the gh-pr-comments skill on this PR this session, run it first so the prefix cache is populated. Then run this block with the prefix and the body in place of `"$1"` and `"$2"`:

Variables the block reads and does not set: `owner` and `name` (set by the `eval` line); `pr_n` (ask in plain text for the PR number if it is not known, and put `pr_n=<number>` as the block's first line).

```bash
eval "$(node <himmel>/plugins/himmel-gh/lib/repo-context-cli.mjs)"
himmel-run gh --summary-regex 'reply: ok' -- node <himmel>/plugins/himmel-gh/lib/thread-reply-cli.mjs --owner "$owner" --repo "$name" --number "$pr_n" --prefix "$1" --body "$2"
```

Positionals: `"$1"` is the thread prefix and `"$2"` is the reply body. Replace the whole token, its quotes included, with the value in single quotes, writing a `'` inside it as `'\''`; drop a whole `${n:+…}` group when its value is absent; for a long body, use the command's `--body-file` or `--desc-file`.

`<himmel>` is the absolute path of the himmel primary checkout: the value of `printenv HIMMEL_REPO`, or, when that prints nothing, the parent folder of `git rev-parse --path-format=absolute --git-common-dir`. Type the path itself into the command, in double quotes. If the first file the block names under `<himmel>` does not exist there, stop and say `HIMMEL_REPO` must name the himmel checkout.

`himmel-run` only shortens the output; when it is not on PATH, run the part after `--` alone.

The rules around the block (what to ask for, what the output means) are in `plugins/himmel-gh/commands/gh-pr-reply.md`: read it before running the block.

Output only the runner's one-line summary. If the block exits 1 (no-match, ambiguous, or no-cache), surface the runner's stderr to the user and suggest the gh-pr-comments skill to refresh the cache.
