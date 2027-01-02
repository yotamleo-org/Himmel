---
allowed-tools: Bash(node:*)
description: "Verify gh auth and its scopes. Prints one-line summary; exit 1 if not authenticated. Run once per machine."
---

## Your task

Run exactly:

```
node $CLAUDE_PROJECT_DIR/plugins/himmel-gh/lib/init-cli.mjs
```

Output the single one-line summary the command prints. Do NOT add commentary.

If it exits non-zero with `gh NOT logged in`, tell the user to run
`gh auth login --web` from their own terminal (interactive browser flow; not
automatable via Claude).
