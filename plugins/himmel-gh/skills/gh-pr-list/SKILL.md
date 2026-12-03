---
name: gh-pr-list
description: List or count open GitHub PRs; add --author "@me" for my PRs. Use when asked to list PRs or show open pull requests. Not Jira lists.
---

# gh-pr-list

The user wants a count + summary of open PRs in the current repo.

Run this block. Replace `$@` with `--author "@me"` if the user said "my" / "mine" / "I opened" (gh has no `--mine` flag; `--author "@me"` is the idiomatic substitute), else with nothing:

```bash
himmel-run gh --summary-jq 'length | tostring + " open PR(s)"' -- gh pr list --json number,title,state,author --limit 30 $@
```

Positionals: `$@` is the optional extra `gh pr list` flags. Replace the whole token, its quotes included, with the value in single quotes, writing a `'` inside it as `'\''`; drop a whole `${n:+…}` group when its value is absent; for a long body, use the command's `--body-file` or `--desc-file`.

`himmel-run` only shortens the output; when it is not on PATH, run the part after `--` alone.

The rules around the block (what to ask for, what the output means) are in `plugins/himmel-gh/commands/gh-pr-list.md`: read it before running the block.

Output only the runner's one-line summary (e.g. `3 open PR(s)`). For the full list (numbers + titles), point the user at `normal.log` in the `himmel-run` gh log directory (see the README).
