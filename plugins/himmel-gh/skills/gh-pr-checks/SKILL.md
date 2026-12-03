---
name: gh-pr-checks
description: 'Show one PR''s CI/check status by number. Use when asked "is PR N passing" or for the CI status of #97. Not Jira, local checks or watching CI.'
---

# gh-pr-checks

The user wants CI check status for a specific PR.

Extract the PR number from the user's message and run this block with it in place of `"$1"`:

```bash
himmel-run gh --summary-jq '[.[] | .bucket] | group_by(.) | map("\(length) \(.[0])") | join(", ")' -- gh pr checks "$1" --json bucket
```

Positionals: `"$1"` is the PR number. Replace the whole token, its quotes included, with the value in single quotes, writing a `'` inside it as `'\''`; drop a whole `${n:+…}` group when its value is absent; for a long body, use the command's `--body-file` or `--desc-file`.

`himmel-run` only shortens the output; when it is not on PATH, run the part after `--` alone.

The rules around the block (what to ask for, what the output means) are in `plugins/himmel-gh/commands/gh-pr-checks.md`: read it before running the block.

Output only the runner's one-line summary (e.g. `3 pass, 1 fail`). If the user asks which specific check failed, follow up with `normal.log` in the `himmel-run` gh log directory (see the README) — or run `himmel-run gh --inspect <run-id>` for the per-check JSON.
