# himmel-gh

Thin Claude Code plugin wrapping the `gh` CLI through `scripts/himmel-run/`.
Forge-aware: commands route to `gh` on GitHub repos and to the himmel `bitbucket`
CLI on Bitbucket Cloud repos, chosen per-repo from the `origin` remote.

## Install

The plugin lives in this repo. Add via:

```
/plugin install ./plugins/himmel-gh
```

Requires `gh` CLI on PATH (install separately from https://cli.github.com/) and `himmel-run` on PATH. The launcher is `scripts/himmel-run/bin/himmel-run`; it needs `npm install && npm run build` in `scripts/himmel-run` first and follows a symlink.

## Auth

`gh` owns its own credentials in `~/.config/gh/hosts.yml`. Bootstrap once per machine:

```
gh auth login --web
```

Then run `/gh-init` to verify scopes.

`GH_TOKEN` env var also works, but scope checks are skipped (token is opaque). To use a fine-grained PAT, leave `gh auth status` showing the env-token path; ensure your PAT carries `repo`, `read:org`, `workflow`.

## Commands

One slash command per file in [`commands/`](commands/); the frontmatter of each file gives its argument hint and what it returns. `/gh-pr-merge` refuses `--admin` unless `GH_ADMIN_MERGE_OK=1` is set in the shell that launched Claude.

`/gh-pr-reply` and `/gh-pr-resolve` take a 6-char thread prefix, expanded against the cache `/gh-pr-comments <N>` writes. The cache is keyed by `(owner, repo, PR-N)`, so if no PR is in session context the command asks for the PR number first. `/gh-pr-resolve` requires a reason (`fixed <sha>`, `followup <KEY-n>` or `rejected <why>`) and posts it as a thread reply before the resolve.

The three thread commands are **forge-aware**: on a `github.com` repo they use GitHub GraphQL; on a `bitbucket.org` repo they route through the `bitbucket` CLI's `pr comments|reply|resolve` REST verbs (Bitbucket Cloud has no GraphQL, so its flat comment+`parent` model is mapped into the same thread abstraction). The prefix cache is identical across forges. The resolve CLI's `--thread-id` (a full id, no cache) is GitHub-only: there it is checked against the named PR first, and on Bitbucket it is refused.

Each command except `/gh-pr-merge` has a matching skill in [`skills/`](skills/) that triggers on PR intent. Jira keys (`HIMMEL-N`) go to the himmel-jira plugin.

## Logs + cache

Plugin-owned cache files live in `$XDG_CACHE_HOME/himmel-cli/gh/`, or `~/.cache/himmel-cli/gh/` when `XDG_CACHE_HOME` is unset:

- `repo-context.json` — cached `(owner, name)` keyed by cwd; refreshed when cwd changes.
- `threads/<owner>-<repo>-<N>.json` — per-PR 6-char prefix → full thread-id map. Written by every `/gh-pr-comments` call.

`himmel-run` writes its logs and metadata under its own cache root (`env-paths`: `$XDG_CACHE_HOME` or `~/.cache` on Linux, `~/Library/Caches` on macOS), in the `himmel-cli/gh/` directory:

- `normal.log` — append-only stdout (rotated at 10MB).
- `error.log` — append-only stderr.
- `index/<run-id>.json` — per-call metadata for `himmel-run gh --inspect <run-id>`.

Inspect any run:

```
himmel-run gh --inspect <run-id-from-summary-line>
```
