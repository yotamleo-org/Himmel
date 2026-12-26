# Upstream watch

`scripts/upstreams/upstream-watch.sh` is a daily, delta-gated, zero-token scan
of the operator's open upstream PRs/issues. bash + `gh` + `jq` + `node`; it
never invokes claude. (`node` is used for exactly one thing — the handover-registry
lookup that resolves the report bucket — and is guarded with `command -v` like
the others, so a missing interpreter refuses with its own message instead of
misreporting as an unmatched registry entry. A planned follow-up replaces it
with jq, restoring the pure bash+gh+jq contract.) Scheduled via `scripts/upstreams/upstream-watch-cadence.sh` (one
daily scheduled task, default 06:00 local).

## Report location

The report lands at:

```text
<handover-root>/<user>/<repo-bucket>/specs/reports/upstream-watch-<date>.md
```

the same bucketed layout every other report writer uses — never the bare
`<handover-root>/specs/reports/`. `handover_root` (`scripts/lib/handover-path.sh`)
is single-root by design (its own header says the bucket layer is applied by
callers), so this script resolves the `<user>/<repo-bucket>` segment itself,
the same way the rest of the handover system does: via the handover registry
(`${HANDOVER_REGISTRY:-~/.claude/handover/registry.json}`, shape
`{"repos": {"<key>": {"path": ..., "user": ..., "bucket_name": ...}}}`). It
matches the registry entry whose `path` is THIS checkout (resolved via the
script's own `resolve_himmel_root`, which honours `UPSTREAM_WATCH_HIMMEL_ROOT`
for tests) and uses that entry's `bucket_name` (falling back to the registry
key) plus its `user` (falling back to `user_slug()` when the entry carries
none). This mirrors — in the forward direction — the reverse (bucket → path)
lookup `arm-resume.sh` does for its own registry fallback
(`scripts/handover/arm-resume.sh`, the `bucket_name` match).

**Path matching:** a registry path matches when it equals this checkout after
trailing-slash stripping, or when both name the same file (`stat` dev+ino, read
as bigints; an inode of 0 is no identity), which covers symlinks and
case-insensitive volumes without folding two distinct checkouts together.

If the registry is missing, has no matching entry, the matched entry's user
cannot be resolved, or either resolved segment is not a single safe path
component (empty, `.`, `..`, or containing `/` or `\` — a registry value
walking the report out of `<handover-root>`), the run refuses (exit 2)
rather than guessing at a location, and the state file is left untouched so
the same delta is retried next run instead of being silently marked "seen"
with no report ever written for it.

## Exit codes

See the header of `scripts/upstreams/upstream-watch.sh`.

## A single `jq` wrapper strips CR

A captured key that carries an invisible trailing `\r` never matches a real
key, and its lookup reads `null`. The script guards this at a **single
chokepoint**: a local `jq()` shell function, defined once near the top of the
script (right before `GH_BIN=`), wraps every `jq` invocation in the file with
`| tr -d '\r'`. Do not additionally strip `\r` at individual capture sites —
that treats the wrapper as optional and invites its removal. Where `jq`
already emits LF the `tr` is a no-op.

As defense in depth, `build_report` also refuses outright (exit 2, state
untouched) if a required render field (title/url) still comes back
null/empty — so a null row can never render as `- [...](null) — null`,
even from a capture path the wrapper does not cover.

## Test seams

See the header of `scripts/upstreams/upstream-watch.sh` and `scripts/upstreams/test-upstream-watch.sh`.

## Filing on an outside repo

An issue we file on a repo we do not own is searched for first, so we stop filing duplicates
(pingdotgg/t3code 46528 was closed as a duplicate of an older report). Before any filing path
(`gh issue create -R`, `gh api repos/<o>/<r>/issues`, `/upstream-file`, a T3 or Codex thread
brief), run the helper:

```bash
bash scripts/lib/outside-issue-search.sh --repo <owner/repo> --ticket <KEY> --query "<title keywords>" [--action new|comment|link]
```

It runs `gh search issues` and `gh search prs` (open and closed) for the query and its adjacent
keyword pairs (a full-title query alone only finds a report that shares every word), then lists the
merged hits, narrow queries weighing more. At most 8 queries run (the full query and up to 7
pairs) and only the 15 top-scoring hits are shown and recorded, so a related report can still fall
outside the list: read the hits, and search the repo by hand when the list looks off. With no hit
it records `new`. With a hit it asks for `--action`: `comment` or `link` instead of a new issue is
the intent, `new` is allowed when the hits are a different problem. The record lands at
`${HIMMEL_STATE_DIR:-$HOME/.himmel/state}/outside-issue-search/<KEY>/<owner>__<repo>.json`
(repo, ticket, query, hits, action, timestamp); the file name is lowercase. A search deletes the
earlier record for its repo and ticket first, so a failed search leaves no stale `new`.
`--check --repo <r> [--ticket <K>] [--max-age <s>] [--need-action <a> [--title <text>]]` exits 0 on
a record no older than `--max-age` (default 86400 s). With `--need-action` it also needs that
action, and with `--title` a query that shares a keyword with the title (a keyword is a lowercase
run of three or more letters, digits or underscores that is not a stop word). It exits 4 when the
fresh records hold no such action, 5 when none shares a keyword, 6 when the title has no keyword.

A `new` item also needs a reproduction witness. Reproduce the failure on the upstream default-branch
HEAD, then record it, after the search (a later search for the same ticket and repo removes it):

```bash
bash scripts/lib/outside-issue-search.sh --witness --repo <owner/repo> --ticket <KEY> --sha <HEAD sha> --command "<command>" --failure "<observed failure>"
```

It reads the upstream HEAD from GitHub and records it with the command, the failure and the time next
to the search record. Each search record has its own random id and the witness stores it: `--witness`
fails without a record, and the check refuses a witness made for an earlier search. `--check --need-action <a> --need-witness` also needs a witness no older than
`--max-age` and exits 8 without one. A witness is the session's claim, not proof that the command ran.

The guard `scripts/hooks/guard-outside-issue-create.sh` runs before every Bash call in a himmel
checkout, in Claude and Codex sessions, and refuses an outside create that has no fresh search
record that chose `new` and shares a keyword with the literal title, or has no fresh reproduction
witness for that repo and ticket. It reads three forms:
`gh issue create` (or `new`), `gh api repos/<o>/<r>/issues` with a POST, and an api create by
repository id, also through `rtk`, `env`, `bash -c` and quote splitting. Our own owner (the owner
of the himmel checkout's `origin`) passes with no record. Any other owner needs a literal
`--repo <owner>/<repo>` on github.com and a literal `--title` (or `-f title=`) with a real keyword.
It refuses with one of five messages:

- no fresh record that chose `new` and matches this title: search first (the message prints the
  helper command);
- the fresh record chose `comment` or `link`: comment on or link the matching report, or record
  `--action new` when the hits are a different problem;
- no fresh reproduction witness: reproduce the failure and record it with `--witness` (the message
  prints the command);
- the guard cannot check the create, with a reason: `repo not literal`, `title not literal`,
  `title has no keyword`, `host is not github.com`, `unquoted substitution`,
  `no --repo in a multi-remote or moved checkout`, `GH_REPO or GH_HOST in the command` (name the
  repo as `github.com/<owner>/<repo>`) or `helper failed`;
- the command mentions `gh` and `issue` but cannot be read: retry with the text in single quotes,
  or pass the body from a file.

The bypass is `OUTSIDE_ISSUE_SEARCH_OK=1`, set in the launching shell (an operator grant). Forms a
text guard cannot see are not covered: a command word built at run time, `gh` inside a script, a
GraphQL create and another HTTP client.
