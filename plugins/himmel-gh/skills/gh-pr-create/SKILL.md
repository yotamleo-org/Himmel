---
name: gh-pr-create
description: Open a GitHub pull request. Use when asked to "open a PR" or "create a pull request". Not GitHub or Jira issue creation.
---

# gh-pr-create

The user wants to open a new GitHub PR.

Before running the block:
1. A PR is visible to the team. If the user asked for this PR or your brief grants it, go ahead; otherwise confirm the title and body with the user first.
2. Build a `--title '...' --body '...'` invocation; without both flags the runner hangs on interactive prompts.
3. Run the block with `"$@"` replaced by the constructed args: `--title '...' --body '...' [--base BRANCH] [--head BRANCH]`.

```bash
ARGV_FILE=$(mktemp -t guard-argv.XXXXXX) || { echo "gh-pr-create: mktemp failed" >&2; exit 2; }
trap 'rm -f "$ARGV_FILE"' EXIT
GUARD_OUT=$(bash scripts/guardrails/guard-gh.sh pr-create "$@" 2>&1 >"$ARGV_FILE")
GUARD_RC=$?
if [ "$GUARD_RC" -eq 2 ]; then
    printf '%s\n' "$GUARD_OUT" >&2
    exit 2
fi
if [ "$GUARD_RC" -eq 1 ]; then
    printf '%s\n' "$GUARD_OUT" >&2
fi
if ! mapfile -t CLEAN_ARGS < "$ARGV_FILE"; then
    echo "gh-pr-create: failed to read cleaned argv from $ARGV_FILE" >&2
    exit 2
fi
himmel-run gh -- gh pr create "${CLEAN_ARGS[@]+"${CLEAN_ARGS[@]}"}"
```

Positionals: `"$@"` is the whole argument list: each flag and each value is its own word. Replace the whole token, its quotes included, with the value in single quotes, writing a `'` inside it as `'\''`; drop a whole `${n:+…}` group when its value is absent; for a long body, use the command's `--body-file` or `--desc-file`.

Run this from the himmel repository root; if `scripts/guardrails/guard-gh.sh` is not there, stop.

`himmel-run` only shortens the output; when it is not on PATH, run the part after `--` alone.

The rules around the block (what to ask for, what the output means) are in `plugins/himmel-gh/commands/gh-pr-create.md`: read it before running the block.

Output only the runner's one-line summary (typically the PR URL).
