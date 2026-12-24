# scripts/jira (Jira CLI source)

Loads only when working in this subtree. The repo-wide **prefer-plugin-
over-MCP** rule lives in `docs/internals/claude-md-detail.md` ("Jira — prefer
plugin over MCP"), not restated here.

## What this is
The Jira CLI itself (`jira-cli`). Run it by the primary checkout's absolute path,
`node <primary-checkout>/scripts/jira/dist/index.js <op>`; a relative path breaks in
a worktree, where `dist/` is not built. ESM (`"type": "module"`),
arg-parsing via `commander`. One file per op in `src/commands/`.
A second binary ships from the same package: the **Confluence CLI**
(`node <primary-checkout>/scripts/jira/dist/confluence.js <op>`, entry `src/confluence.ts`,
ops under `src/commands/confluence/`), shares `client.ts` auth + ADF
helpers.

## Editing conventions
- **`dist/` is gitignored, not committed.** After editing `src/`, run
  `npm run build` (`tsc`) or the `dist/index.js` callers run stale code.
- Tests are colocated `*.test.ts`; run `npm run test` (vitest) after edits.
- Flag and refusal behaviour of each op: read `src/commands/<op>.ts` or run the op with
  `--help`; it is not restated here.
- `jira mcp` is a thin bridge: each tool runs one fixed CLI verb with an argv array
  (`src/mcp-cli.ts`, no shell) and holds no rule or REST call of its own. Himmel Jira
  work is CLI-only: `block-backend-tier.sh` denies every Atlassian Jira MCP method,
  reads included (`MCP_JIRA_OK=1` bypasses).
- Verify every `create`/`move` by checking the printed `Created HIMMEL-N`.
- `JIRA_PROJECT_KEY` is required at runtime. No `HIMMEL` fallback.
- **The site URL comes from the CLI, never a secrets file or the Jira MCP.** `jira config`
  prints every Jira setting with its source (email and token only as set or not set, plus
  the source kind); `get`, `create`, `edit`, `transition` and `move` print a `browse:` link
  (`src/browse-line.ts`; no link when no site URL is set).

## Reference
- Op ↔ MCP mapping: [`docs/internals/jira-plugin.md`](../../docs/internals/jira-plugin.md).
