#!/usr/bin/env bash
# evidence: A staged sender gets both the message table row and its documentation row in one report.
# verify: feature
# tools: bun
# mutate: scripts/new-file-lists.mjs::add(sender, bridge, 'message class'
# not-shown: Delivery and the choice of routing class stay with the sender's owner.
set -uo pipefail

setup() { printf 'Setup failed at %s\n' "$1" >&2; exit 2; }
fail() { printf 'EVIDENCE-CLAIM fails: %s\n' "$1"; exit 1; }

root="$(pwd -P)" || setup root
command -v git >/dev/null || setup git
command -v node >/dev/null || setup node
command -v bun >/dev/null || setup bun
command -v python3 >/dev/null || setup python
# prim-ok: the recorder supplies a private scratch root
work="$(mktemp -d "${TMPDIR:?}/list-report.XXXXXX")" || exit 2
trap 'rm -rf "$work"' EXIT
cd "$work" || setup directory
git init -q || setup repository
mkdir -p scripts/telegram scripts/lint docs/internals site || setup layout
table='scripts/telegram/message-classes.json'
bridge='docs/internals/telegram-bridge.md'
allow='scripts/lint/no-tmp-literal-allow.tsv'
printf '%s\n' '{"cap":400,"kinds":[]}' > "$table" || setup table
printf '%s\n' '| Kind | Class | Sender | Message |' > "$bridge" || setup documentation
cp "$root/$allow" "$allow" || setup scratch
cli="$root/scripts/new-file-lists.mjs"
[ -f "$cli" ] || fail 'one report for the staged sender is unavailable'
for list in scripts/jira/src/release/version-write-lists.ts scripts/jira/src/release/version-writes.ts scripts/telegram/test-message-classes.sh scripts/cr/test-pr-check-run.sh; do
    mkdir -p "${list%/*}" || setup layout
    cp "$root/$list" "$list" || setup lists
done
printf '%s\n' "export default [{slug: 'docs-map'}]" > site/astro.config.mjs || setup sidebar
printf '%s\n' 'README.md' > site/allowlist.txt || setup pages
printf '%s\n' 'bash scripts/telegram/chief-route.ts reply --kind chief-reply operator ready' > scripts/dispatch.sh || setup sender
git add scripts docs site || setup index

rc=0
out="$(node "$cli" 2>&1)" || rc=$?
case "$rc" in
    0|1) ;;
    *) setup checks ;;
esac
[ "$rc" -eq 1 ] || fail 'sender passed with no rows'
case "$out" in *"$table [protected"*'"kind":"chief-reply"'*'"sender":"scripts/dispatch.sh"'*) ;; *) fail 'message table row' ;; esac
case "$out" in *"$bridge"*"| \`chief-reply\` | escalate | \`scripts/dispatch.sh\` |"*) ;; *) fail 'documentation row' ;; esac
printf '%s\n' 'EVIDENCE-CLAIM holds'
