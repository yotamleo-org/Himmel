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
    # shellcheck disable=SC2016
    put v "$1" "$2" "$(printf '## Verdict\n\n**%s** for head `%s`.\n\nbranch: %s\n\n%s' "$3" "$head" "$4" "${5:-Evidence.}")"
}
put() {
    local f="$tmp/$1/$2/$3.md" mac
    printf '%s\n' "$4" > "$f"
    # read-sink-ok: this fixture just wrote the record in its private directory.
    mac=$(go_verdict_mac scope "$2" "$3" < "$f")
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
long=$(awk 'BEGIN { for (i = 0; i < 4000; i++) printf "Evidence line %04d, long enough to make the record far larger than any pipe holds.\n", i }')
[ "${#long}" -gt 300000 ]
mkdir -p "$tmp/v/c" "$tmp/v/d" "$tmp/scope/verdicts/q"
record c long NO-GO feat/long "$long"
go_import_branch_nogos "$tmp/v" 9 feat/long scope
go_verdict_mac_ok "$tmp/v/c/import-pr9-long.md" scope c import-pr9-long
reads() {
    local got rc=0
    got=$(printf '%s' "$2" | "$1" /dev/stdin || rc=$?; printf 'x%s' "$rc") || return 1
    [ "$got" = "$3x0" ]
}
nl=$'\n'
several="written-at: 2026-12-24T01:02:03Z${nl}written-at: 2026-12-24T09:09:09Z${nl}## Verdict${nl}${nl}**NO-GO** one${nl}${nl}pr: 7${nl}branch: feat/a${nl}${nl}pr: 8${nl}## Verdict${nl}${nl}**GO** two${nl}${nl}pr: 9"
for text in "$several" "$several$nl$long"; do
    reads go_verdict_line "$text" "**NO-GO** one$nl"
    reads go_header_lines "$text" "pr: 7${nl}branch: feat/a$nl"
    reads go_written_at "$text" "2026-12-24T01:02:03Z$nl"
done
reads go_verdict_line "" "$nl"
reads go_header_lines "" ""
reads go_written_at "" ""
put v d unruled "## Verdict${nl}${nl}No ruling yet.${nl}${nl}branch: feat/none${nl}${nl}$long"
rc=0
go_import_branch_nogos "$tmp/v" 9 feat/none scope || rc=$?
[ "$rc" = 2 ]
rc=0
go_import_branch_nogos "$tmp/v" 9 feat/long scope "" "$tmp/v/c/absent.md" || rc=$?
[ "$rc" = 2 ]
for reader in go_verdict_line go_header_lines go_written_at; do
    rc=0
    "$reader" "$tmp/v/c/absent.md" || rc=$?
    [ "$rc" = 2 ]
done
root="writer-session: t3:s${nl}${nl}## Verdict${nl}${nl}**GO** for head \`$head\`.${nl}${nl}pr: 7${nl}branch: feat/a${nl}route_id: 0123456789ab${nl}${nl}"
put scope/verdicts q short "${root}Evidence."
put scope/verdicts q long "$root$long"
# shellcheck disable=SC2329
stubbed() (
    go_verdict_scope() { printf scope; }
    go_trust_policy() { mktemp "$tmp/policy.XXXXXX"; }
    go_check_verdict_route() { return 0; }
    "$@"
)
stubbed go_trust_verdict "$tmp" q "$head" "$tmp" 7
chmod 000 "$tmp/v/b"
rc=0
go_import_branch_nogos "$tmp/v" 7 feat/a scope || rc=$?
chmod 700 "$tmp/v/b"
[ "$(id -u)" = 0 ] || [ "$rc" = 2 ]
old_listing() {
    local files f hdr rc=0
    [ ! -L "$1" ] || return 2
    [ -e "$1" ] || return 0
    [ -d "$1" ] || return 2
    files=$(grep -rl --include='*.md' -e '^branch: ' "$1") || rc=$?
    [ "$rc" -le 1 ] || return 2
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        case "${f#"$1"/}" in */*/*) continue ;; */*) ;; *) continue ;; esac
        hdr=$(go_header_lines "$f") || return 2
        grep -q '^branch: ' <<< "$hdr" || continue
        grep -q '^pr: ' <<< "$hdr" && continue
        printf '%s\n' "$f"
    done <<< "$files"
}
listing_calls() (
    : > "$tmp/calls"
    # shellcheck disable=SC2329
    awk() { echo awk >> "$tmp/calls"; command awk "$@"; }
    # shellcheck disable=SC2329
    grep() { echo grep >> "$tmp/calls"; command grep "$@"; }
    go_branch_records "$1" > "$tmp/listed" || exit 1
    wc -l < "$tmp/calls"
)
many() {
    local i n=$2
    for ((i = 0; i < n; i++)); do
        mkdir -p "$1/q$i"
        printf '## Verdict\n\n**GO** x.\n\nbranch: feat/a\n\nEvidence.\n' > "$1/q$i/j.md"
    done
}
many "$tmp/two" 2
many "$tmp/twenty" 20
two=$(listing_calls "$tmp/two")
twenty=$(listing_calls "$tmp/twenty")
[ "$two" -eq "$twenty" ]
same() {
    local a b ra=0 rb=0
    a=$(old_listing "$1") || ra=$?
    b=$(go_branch_records "$1") || rb=$?
    [ "$a" = "$b" ] && [ "$ra" = "$rb" ]
}
forms=$tmp/forms
mkdir -p "$forms/q/deep"
form() { printf '%b' "$2" > "$forms/q/$1.md"; }
top='## Verdict\n\n**GO** x.\n\n'
form plain "${top}branch: a\n\nEvidence.\n"
form crlf '## Verdict\r\n\r\n**GO** x.\r\n\r\nbranch: a\r\n'
form nonewline "${top}branch: a"
form noheading 'branch: a\n'
form outside "${top}other: 1\n\nbranch: a\n"
form prline "${top}branch: a\npr: 1\n"
form ffbefore "${top}model: m\n\f\nbranch: a\n"
form ffafter "${top}branch: a\n\f\npr: 1\n"
form deep/x "${top}branch: a\n"
printf '%b' "${top}branch: a\n" > "$forms/top.md"
same "$forms"
[ "$(listing_calls "$forms")" -eq 2 ]
[ "$(command grep -c . "$tmp/listed")" = 4 ]
form nul "${top}bra\0nch: a\n\nbranch: z\n"
form nulline "${top}\0\nbranch: a\n"
same "$forms"
[ "$(go_branch_records "$forms" 2>/dev/null | command grep -c .)" = 6 ]
mkdir -p "$tmp/none/q"
printf '%b' "${top}pr: 1\n" > "$tmp/none/q/j.md"
same "$tmp/none"
[ -z "$(go_branch_records "$tmp/none")" ]
refuses() {
    local rc=0
    "$@" > /dev/null 2>&1 || rc=$?
    [ "$rc" = 2 ]
}
ln -s "$tmp/two" "$tmp/linked"
refuses go_branch_records "$tmp/linked"
if [ "$(id -u)" != 0 ]; then
    chmod 000 "$tmp/two/q0/j.md"
    refuses go_branch_records "$tmp/two"
    chmod 600 "$tmp/two/q0/j.md"
    chmod 000 "$tmp/two/q0"
    refuses go_branch_records "$tmp/two"
    chmod 700 "$tmp/two/q0"
fi
gone_after_search() (
    # shellcheck disable=SC2329
    grep() {
        local r=0
        command grep "$@" || r=$?
        [ "$1" != -rl ] || rm -f "$tmp/two/q0/j.md"
        return "$r"
    }
    go_branch_records "$tmp/two"
)
refuses gone_after_search
gone_after_count() (
    # shellcheck disable=SC2329
    awk() { rm -f "$tmp/two/q1/j.md"; command awk "$@"; }
    go_branch_records "$tmp/two"
)
many "$tmp/two" 2
refuses gone_after_count
narrow_store() {
    local i others=$2
    mkdir -p "$tmp/$1/mine"
    # shellcheck disable=SC2016
    put "$1" mine judge "$(printf '## Verdict\n\n**NO-GO** for head `%s`.\n\nbranch: feat/narrow\n\nEvidence.' "$head")"
    for ((i = 0; i < others; i++)); do
        mkdir -p "$tmp/$1/q$i"
        printf '## Verdict\n\n**GO** x.\n\nbranch: feat/other\n\nEvidence.\nmac: %064d\n' 0 > "$tmp/$1/q$i/j.md"
    done
}
checked() (
    eval "real_$(declare -f go_verdict_snapshot)"
    # shellcheck disable=SC2329
    go_verdict_snapshot() { echo x >> "$tmp/checked"; real_go_verdict_snapshot "$@"; }
    : > "$tmp/checked"
    go_import_branch_nogos "$1" 11 feat/narrow scope >/dev/null || exit 1
    wc -l < "$tmp/checked"
)
narrow_store n2 2
narrow_store n12 12
few=$(checked "$tmp/n2")
many_checked=$(checked "$tmp/n12")
[ "$few" -eq "$many_checked" ]
[ -f "$tmp/n12/mine/import-pr11-judge.md" ]
refused_beside() {
    local rc=0
    go_import_branch_nogos "$tmp/n2" 12 feat/narrow scope "" "$1"$'\n'"$tmp/n2/mine/judge.md" 2>/dev/null || rc=$?
    [ "$rc" = 2 ]
}
: > "$tmp/n2/q0/empty.md"
refused_beside "$tmp/n2/q0/empty.md"
printf '## Verdict\n\n**GO** x.\n\nbranch: feat/other\0\n' > "$tmp/n2/q0/nul.md"
refused_beside "$tmp/n2/q0/nul.md"
refused_beside "$tmp/n2/q0/gone.md"
if [ "$(id -u)" != 0 ]; then
    chmod 000 "$tmp/n2/q1/j.md"
    refused_beside "$tmp/n2/q1/j.md"
    chmod 600 "$tmp/n2/q1/j.md"
fi
printf '## Verdict\r\n\r\n**GO** x.\r\n\r\nbranch: feat/a.b\r\nmac: %064d\r\n' 0 > "$tmp/n2/q0/crlf.md"
printf '## Verdict\r\n\r\n**GO** x.\r\n\r\nbranch: feat/axb\r\nmac: %064d\r\n' 0 > "$tmp/n2/q0/nearcrlf.md"
printf '## Verdict\n\n**GO** x.\n\nbran\rch: feat/a.b\nmac: %064d\n' 0 > "$tmp/n2/q0/midcr.md"
printf '## Verdict\n\n**GO** x.\n\nbranch: feat/axb\nmac: %064d\n' 0 > "$tmp/n2/q0/near.md"
printf '## Verdict\n\n**GO** x.\n\nbran' > "$tmp/n2/q0/cut.md"
mkdir -p "$tmp/noawk"
printf '#!/bin/sh\nexit 127\n' > "$tmp/noawk/awk"
chmod +x "$tmp/noawk/awk"
kept=$(PATH="$tmp/noawk:$PATH"; hash -r; _go_branch_candidates "$tmp/n2/q0/crlf.md"$'\n'"$tmp/n2/q0/midcr.md"$'\n'"$tmp/n2/q0/near.md"$'\n'"$tmp/n2/q0/nearcrlf.md"$'\n'"$tmp/n2/q0/cut.md"$'\n' feat/a.b)
[ "$kept" = "$tmp/n2/q0/crlf.md"$'\n'"$tmp/n2/q0/midcr.md"$'\n'"$tmp/n2/q0/cut.md" ]
echo 'branch veto imported once and verified'
[ "${HIMMEL_JS_JOBS_RUN:-}" = 1 ] || bash "$(dirname "$0")/js-tests-end.sh" -- node --test "$(dirname "$0")/../api-lane/judge-call-branch-bind.test.mjs"
