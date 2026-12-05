# Upstream watch

`scripts/upstreams/upstream-watch.sh` is a daily, delta-gated, zero-token scan
of the operator's open upstream PRs/issues. bash + `gh` + `jq` + `node`; it
never invokes claude. (`node` is used for exactly one thing — the handover-registry
lookup that resolves the report bucket — and is guarded with `command -v` like
the others, so a missing interpreter refuses with its own message instead of
misreporting as an unmatched registry entry. A planned follow-up replaces it
with jq, restoring the pure bash+gh+jq contract.) Armed via `scripts/upstreams/upstream-watch-cadence.sh` (one
daily scheduled task, default 06:00 local).

Each run builds the inventory of open PRs/issues authored by the operator
(across every tracked repo, excluding the operator's own), enriches every
item (comments, reviews, CI conclusion at the current head SHA, mergeable
state), diffs the result against the previous run's
snapshot (`$STATE_DIR/last_seen.json`), and — only on a delta — writes a
dated report and sends one Telegram line. A no-delta run touches nothing but
the state file and costs zero tokens.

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
