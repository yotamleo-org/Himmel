---
name: gh-pr-comment
description: Add a general comment to a PR, not a thread reply. Use when asked to "comment on PR 42 saying X". Needs a PR number. Not thread replies or Jira.
---

# gh-pr-comment

The user wants to add a general comment to a PR (top-level, not a thread reply).

Extract the PR number and body from the user's message. If the user is replying to a specific reviewer's thread, use the gh-pr-reply skill instead. Otherwise run this block with the number and body in place of `"$1"` and `"$2"`:

```bash
himmel-run gh --summary-regex 'https?://\S+' -- gh pr comment "$1" --body "$2"
```

Positionals: `"$1"` is the PR number and `"$2"` is the comment body. Replace the whole token, its quotes included, with the value in single quotes, writing a `'` inside it as `'\''`; drop a whole `${n:+…}` group when its value is absent; for a long body, use the command's `--body-file` or `--desc-file`.

`himmel-run` only shortens the output; when it is not on PATH, run the part after `--` alone.

The rules around the block (what to ask for, what the output means) are in `plugins/himmel-gh/commands/gh-pr-comment.md`: read it before running the block.

Output only the runner's one-line summary (the new comment's URL).
