# bitbucket-cli — himmel Bitbucket Cloud CLI

The transport layer for himmel's Bitbucket Cloud forge support.
Mirrors `scripts/jira/`: a small `commander` CLI over a thin client, invoked **by
absolute path** as `node scripts/bitbucket/dist/index.js <op>`. It wraps the
`@coderabbitai/bitbucket` SDK (an `openapi-fetch` typed client generated from
Bitbucket's OpenAPI spec) and emits JSON on stdout — the `gh --json` analogue the
shell + plugin forge backends parse.

## Build

`dist/` is gitignored (build artifact). After cloning or editing `src/`:

```bash
cd scripts/bitbucket && npm install && npm run build   # tsc → dist/
npm test                                                # vitest (offline)
```

Callers invoke the built `dist/index.js` from the **primary checkout** (a worktree
has no `dist/` — same constraint as the Jira CLI).

## Auth

Reads `BITBUCKET_EMAIL` + `BITBUCKET_API_TOKEN` from the repo-root `.env`
(auto-loaded, CRLF-safe). The token must be an Atlassian API token created
**"with scopes"** with the **Bitbucket** app selected — the Jira token does NOT
work for Bitbucket (scoped tokens are per app).

## Verbs

`auth status`, `user`, `repo view`, `repo get`, `pr create`, `pr edit`,
`pr merge`, `pr list`, `pr get`, `pr statuses`, `pr comments`, `pr reply`,
`pr resolve`, `issue create`, `issue get`. Run any verb with `--help` for its
options; every verb except these two also names the endpoint it calls:

- `repo view` is `GET /2.0/repositories/{ws}/{repo}` and prints `workspace`,
  `repo_slug`, `full_name` and `default_branch`.
- `repo get` is the same GET plus the raw `README.md` of the default branch
  (`.../src/<default branch>/README.md`). It prints `name`, `description`,
  `language`, `default_branch`, `url`, `updated_on`, `is_private` and `readme`.
  `readme` is `null` when the README is missing (a 404), when the repo has no
  default branch, or when the fetch fails with another HTTP status or returns
  JSON instead of the file; the last two also warn on stderr.

Verbs print JSON on stdout, except
`auth status` (one line, exit 0 = authenticated) and `user --slug` (the bare
slug). `pr comments` and `pr statuses` print `{ threads | statuses, truncated, pages }`:
`truncated` is true when the page cap stopped the listing, so the result may be
incomplete. `pr comments` lists only top-level, non-deleted inline comments
(no replies, no general comments). `pr merge` makes a merge commit unless you
pass `--squash`. Exit codes beyond 0 and 1: `pr merge` exits 2 on a 400 conflict, and
`issue create` and `issue get` exit 3 on a 404 (tracker disabled, or issue gone).

Workspace/repo are derived from the `origin` remote (override with
`BITBUCKET_WORKSPACE` + `BITBUCKET_REPO_SLUG`); the read verbs (`repo get` /
`pr get` / `issue get`) also accept `--repo <ws>/<repo>` to target an
arbitrary URL-named repo (the luna-ingest ingestion path). himmel never lists
workspaces. A live smoke test lives in `tests/live-smoke.sh`
(creds-gated, manual, not CI).
