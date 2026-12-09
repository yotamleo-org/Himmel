# himmel-jira

Thin Claude Code plugin wrapping `scripts/jira/` CLI through `scripts/himmel-run/`.

## Install

The plugin lives in this repo. Add via:

```
/plugin install ./plugins/himmel-jira
```

## Auth file location

`/jira-init` needs `JIRA_EMAIL`, `JIRA_API_TOKEN`, and `JIRA_BASE_URL` (all three are required). The plugin reads each from the first of these that holds it: the environment, `~/.himmel/himmel.conf` (`JIRA_EMAIL` and `JIRA_BASE_URL`), the credentials directory, the OS keyring, and last the `.env` file.

When the OS keyring is unlocked and `scripts/lib` is next to the plugin (a himmel checkout), `/jira-init` stores the token in the keyring and writes no token line. Otherwise (locked keyring, or the plugin installed alone) it writes all three to:

- `<repo-root>/.env` if that `.env` file already exists at the repo root; otherwise `~/.config/himmel-cli/jira.env`.

The email and base URL are written there either way. The file is `chmod 600`. A token held in the keyring wins over a token in `.env`; replace it with `himmel-secrets put --stdin JIRA_API_TOKEN`, not by editing `.env`.

## Commands

One slash command per file in [`commands/`](commands/); the frontmatter of each file gives its argument hint and what it returns. `/jira-create` and `/jira-comment` take `--attach <path>` (repeatable), and `/jira-attach <KEY> <path>...` uploads files to an existing issue.

Each command except `/jira-attach` has a matching skill in [`skills/`](skills/) that triggers on Jira intent.

## Logs

The metadata cache (`metadata.json`) is written to `$XDG_CACHE_HOME/himmel-cli/jira/` when `XDG_CACHE_HOME` is set, otherwise `~/.cache/himmel-cli/jira/`. `himmel-run` keeps its `normal.log`, `error.log` and run index in the `himmel-cli/jira/` directory under its own cache root (`env-paths`: the same path on Linux, `~/Library/Caches` on macOS). Inspect any run:

```
himmel-run jira --inspect <run-id-from-summary-line>
```
