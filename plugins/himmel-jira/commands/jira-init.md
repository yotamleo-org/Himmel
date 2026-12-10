---
allowed-tools: Bash(node:*), AskUserQuestion
description: "Bootstrap Jira auth (keyring or .env) + metadata cache ($XDG_CACHE_HOME or ~/.cache, then himmel-cli/jira/metadata.json). Run once per machine."
---

## Context

- Jira keys still missing from the environment, keyring, himmel.conf and `.env` (names only): !`node $CLAUDE_PROJECT_DIR/plugins/himmel-jira/lib/check-env.mjs 2>&1 || true`

## Your task

1. Run `node plugins/himmel-jira/lib/init-cli.mjs --check`.
   - If it prints `needs-prompt: ...`, use AskUserQuestion to collect each missing value. The three required keys are:
     - `JIRA_EMAIL` — your Atlassian account email address.
     - `JIRA_API_TOKEN` — your Atlassian API token (do NOT echo back to the user).
     - `JIRA_BASE_URL` — your Jira cloud base URL, e.g. `https://<your-org>.atlassian.net` (no trailing slash).
   - Then run `node plugins/himmel-jira/lib/init-cli.mjs --write-env --email <e> --base-url <url>` with whichever flags correspond to missing keys. Pass a missing token on stdin, never on the command line (argv shows in `ps` and shell history): add `--token-stdin` and feed the token as a heredoc, with the token alone on its line:

     ```bash
     node plugins/himmel-jira/lib/init-cli.mjs --write-env --email <e> --token-stdin --base-url <url> <<'EOF'
     <t>
     EOF
     ```
2. Re-run `node plugins/himmel-jira/lib/init-cli.mjs --discover`.
3. Output the single one-line summary the command prints. Do NOT add commentary.
