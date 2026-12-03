---
name: gh-pr-review
description: 'Submit a PR review verdict: approve, request changes or comment. Use when asked to "approve PR 42". Needs a verdict. Not plain comments.'
---

# gh-pr-review

The user wants to submit a review on a specific PR.

Extract the PR number and the verdict (approve / request-changes / comment) from the user's message; if the verdict is unclear, ask in plain text. Then run this block with the PR number in place of `"$1"` and `--<verdict> --body "<body>"` in place of `"${@:2}"`:

```bash
himmel-run gh --summary-regex 'review (added|posted|submitted)|Reviewed' -- gh pr review "$1" "${@:2}"
```

Positionals: `"$1"` is the PR number and `"${@:2}"` is the verdict flag and the `--body` flag with its value, each its own word. Replace the whole token, its quotes included, with the value in single quotes, writing a `'` inside it as `'\''`; drop a whole `${n:+…}` group when its value is absent; for a long body, use the command's `--body-file` or `--desc-file`.

`himmel-run` only shortens the output; when it is not on PATH, run the part after `--` alone.

The rules around the block (what to ask for, what the output means) are in `plugins/himmel-gh/commands/gh-pr-review.md`: read it before running the block.

Output only the runner's one-line summary.
