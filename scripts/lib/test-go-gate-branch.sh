#!/usr/bin/env bash
# Promise: a branch veto survives the transition to PR-scoped readers in another qid.
# Layer: signed record integration.
# Nearest test: test-go-gate.sh covers PR verdicts without importing branch records. Seen failing: go_origin_slug was absent on the base. Deterministic: scratch key, local Git fixture, no network.
set -uo pipefail
trap 'echo "failed at $LINENO" >&2; exit 1' ERR
# shellcheck source=scripts/lib/go-gate.sh
. "$(dirname "$0")/go-gate.sh"
. "$(dirname "$0")/himmel-tmp.sh"
tmp=$(himmel_tmp_mkdir branch-gate) || exit 1
trap 'rm -rf "$tmp"' EXIT
export HOME=$tmp
mkdir -p "$HOME/.config/himmel" "$tmp/v/a" "$tmp/v/b"
printf '%064d\n' 1 > "$(go_key_file)"
git init -q "$tmp/repo"
for url in https://example.org/Owner/Name.git git@example.org:OWNER/Name ssh://git@example.org/Owner/Name.git; do
    git -C "$tmp/repo" config remote.origin.url "$url"
    [ "$(go_origin_slug "$tmp/repo")" = owner/name ]
    [ "$(go_origin_slug "$tmp/repo" --qualified)" = example.org/owner/name ]
done
git -C "$tmp/repo" config remote.origin.url "$tmp/origin"
if go_origin_slug "$tmp/repo"; then exit 1; fi
head=$(printf '%040d' 1)
record() {
    local f="$tmp/v/$1/$2.md" mac
    # shellcheck disable=SC2016
    printf '## Verdict\n\n**%s** for head `%s`.\n\nbranch: %s\n\nEvidence.\n' "$3" "$head" "$4" > "$f"
    # read-sink-ok: this fixture just wrote the record in its private directory.
    mac=$(go_verdict_mac scope "$1" "$2" < "$f")
    printf 'mac: %s\n' "$mac" >> "$f"
}
record a judge NO-GO feat/a
record b judge GO feat/a
record b other NO-GO feat/b
go_nogo_after "$tmp/v" 7 "$tmp/repo" "$head"
go_import_branch_nogos "$tmp/v" 7 feat/a scope
copy="$tmp/v/a/import-pr7-judge.md"
go_verdict_mac_ok "$copy" scope a import-pr7-judge
grep -qx 'imported-from: judge.md' "$copy"
[ ! -e "$tmp/v/b/import-pr7-judge.md" ] && [ ! -e "$tmp/v/b/import-pr7-other.md" ] || exit 1
ln "$copy" "$tmp/first"
go_import_branch_nogos "$tmp/v" 7 feat/a scope
[ "$copy" -ef "$tmp/first" ]
rc=0
why=$(go_nogo_after "$tmp/v" 7 "$tmp/repo" "$head") || rc=$?
[ "$rc" = 1 ]
case "$why" in *"holds a NO-GO for head"*) ;; *) exit 1 ;; esac
record a lane NO-GO feat/lane
record a "lane-$head" NO-GO feat/lane
go_import_branch_nogos "$tmp/v" 8 feat/lane scope --lane
go_import_branch_nogos "$tmp/v" 8 feat/lane scope --lane
set -- "$tmp/v/lane-pr8/"*.md
[ "$#" = 2 ]
for item in "$@"; do
    file=${item##*/}
    go_verdict_mac_ok "$item" scope lane-pr8 "${file%.md}"
done
chmod 000 "$tmp/v/b"
rc=0
go_import_branch_nogos "$tmp/v" 7 feat/a scope || rc=$?
chmod 700 "$tmp/v/b"
[ "$(id -u)" = 0 ] || [ "$rc" = 2 ]
echo 'branch veto imported once and verified'
node --test "$(dirname "$0")/../api-lane/judge-call-branch-bind.test.mjs"
