---
name: gh-pr-view
description: View one GitHub PR by number. Use when asked to show or summarise a PR such as "PR 97" or "#42". Not Jira keys, CI status, branches, commits, or issues without PR context.
---

# gh-pr-view

The user wants a one-line summary for a specific GitHub PR.

Extract the PR number from the user's message (e.g. "PR 97" → `97`, "#42" → `42`) and run this block with it in place of `"$1"`:

```bash
himmel-run gh --summary-jq '.title + " | " + .state + " | " + (.mergeable // "?")' -- gh pr view "$1" --json state,title,url,mergeable
```

Positionals: `"$1"` is the PR number. Replace the whole token, its quotes included, with the value in single quotes, writing a `'` inside it as `'\''`; drop a whole `${n:+…}` group when its value is absent; for a long body, use the command's `--body-file` or `--desc-file`.

`himmel-run` only shortens the output; when it is not on PATH, run the part after `--` alone.

The rules around the block (what to ask for, what the output means) are in `plugins/himmel-gh/commands/gh-pr-view.md`: read it before running the block.

Output only the runner's one-line summary. If the user asks for more detail (description body, comments, files), follow up with the appropriate `gh` call — but the default response is the one-liner.

If it is unclear whether N is a Jira ticket or a PR (e.g. "show me 97" right after a Jira exchange), ask rather than guess — the two runners hit different systems.
