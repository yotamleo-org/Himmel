#!/usr/bin/env bash
# scripts/cr/ci-fail-record.sh <owner/repo> <pr> <head> [<run id>...]
# Append the CI failure ledger rows for a red at a PR head: one `fail` row per
# impacted suite (`unselected` for any other) whose manifest `ran` line is nonzero in each named run, and a `round`
# row for every earlier failed head of that PR. The run's shell shard manifests and
# its JS suite manifests are downloaded apart, so a JS red in a run with no shell
# artifact still gets its row. check-ci.sh calls it the moment a red is known (the
# step every worker passes at final CI); ready-check's item 19 writes the same rows,
# keyed alike, for a shell suite only, so a row is never doubled; a JS row comes only
# from this script.
#
# Ledger: $READY_CHECK_FAIL_LEDGER, else ~/.himmel/state/suite-evidence/ci-failures.jsonl
# (append-only, dir 700, file 600). Row shapes are scripts/cr/suite-fail-ledger.sh's.
# Advisory: any unreadable read leaves its rows out; the exit code is always 0 once
# the arguments parse (2 on a usage error), so a caller's verdict never moves.
# The impacted list comes from impacted-suites.sh in this checkout (origin/main..<head>,
# so <head> must be a local commit); CI_FAIL_RECORD_IMPACTED names a file of suites
# to use instead (a test seam).
set -uo pipefail
usage() { echo "usage: ci-fail-record.sh <owner/repo> <pr> <head> [<run id>...]" >&2; exit 2; }
[ $# -ge 3 ] || usage
nwo="$1"; pr="$2"; head="$3"; shift 3
case "$nwo" in */*) ;; *) usage ;; esac
case "$pr" in ''|*[!0-9]*) usage ;; esac
[ -n "$head" ] || usage
for r in "$@"; do case "$r" in ''|*[!0-9]*) usage ;; esac; done

here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/git-clean.sh
. "$here/../lib/git-clean.sh" || exit 0
git_env_scrub
ledger="${READY_CHECK_FAIL_LEDGER:-${HOME:-/tmp}/.himmel/state/suite-evidence/ci-failures.jsonl}"
js_art='js-suite-manifest-*'
js_file='manifest-js-*.txt'
_TIMEOUT_BIN=""
# shellcheck source=../lib/timeout-bin.sh
. "$here/../lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""  # swallow-ok: an empty _TIMEOUT_BIN skips the advisory write below
if [ -z "$_TIMEOUT_BIN" ]; then
    echo "ci-fail-record: no timeout binary, so no read here can be bounded; no ledger row written"
    exit 0
fi
d=$(mktemp -d "${TMPDIR:-/tmp}/ci-fail-record.XXXXXX") || exit 0  # swallow-ok: advisory  # prim-ok: this script sources no prim.sh (same as ready-check item 19); a failed mktemp writes no row
trap 'rm -rf "$d"' EXIT
rd() { "$_TIMEOUT_BIN" -k 5 "$1" bash "$here/../lib/gh-read.sh" "${@:2}" < /dev/null; }

add() {
    local row
    row=$(printf '%s' "$1" | jq -c --arg h "${HOSTNAME:-$(uname -n)}" '{v: 1} + . + {host: $h, source: "check-ci"}') || { echo "ci-fail-record: CI failure ledger row not built"; return 0; }
    mkdir -p "$(dirname "$ledger")" 2>/dev/null && chmod 700 "$(dirname "$ledger")" 2>/dev/null  # swallow-ok: an unwritable ledger only loses the advisory row
    ( umask 077; printf '%s\n' "$row" >> "$ledger" ) 2>/dev/null || echo "ci-fail-record: CI failure ledger not written ($ledger)"
}

n=0
if [ $# -gt 0 ]; then
    selected=0
    if [ -n "${CI_FAIL_RECORD_IMPACTED:-}" ]; then
        sort -u "$CI_FAIL_RECORD_IMPACTED" > "$d/imp" 2>/dev/null && selected=1  # swallow-ok: an unreadable list records no row
    else
        "$_TIMEOUT_BIN" -k 5 30 bash "$here/impacted-suites.sh" "refs/remotes/origin/main..$head" < /dev/null > "$d/raw" 2>/dev/null &&
            sed '/^$/d' "$d/raw" | sort -u > "$d/imp" && selected=1  # swallow-ok: an unreadable list records no row
    fi
    [ "$selected" = 1 ] || : > "$d/imp"
    common=$(git rev-parse --git-common-dir 2>/dev/null) || common=""  # swallow-ok: advisory; no record means nothing is named
    : > "$d/ran" && : > "$d/add" || exit 0
    has_final_receipt=0
    if [ -n "$common" ]; then
        {
            find "$common/cr-prepublish" -type f -path '*.suites' -exec awk -v h="$head" '$1 == h && NF >= 2 {print $2}' {} + 2>/dev/null  # swallow-ok: advisory
            find "$common/cr-prepublish-google" -type f -exec awk -v h="$head" '$1 == h && NF >= 2 {print $2}' {} + 2>/dev/null  # swallow-ok: advisory
        } >> "$d/ran"
        [ ! -s "$d/ran" ] || has_final_receipt=1
        awk -F '\t' 'NF == 6 && ($2 == "pass" || $2 == "fail") {print $1}' "$common/fast-local/$head.tsv" >> "$d/ran" 2>/dev/null  # swallow-ok: advisory
    fi
    git show "$head:scripts/ci/final-check-scans.txt" > "$d/list" 2>/dev/null || cp "$here/../ci/final-check-scans.txt" "$d/list" 2>/dev/null || : > "$d/list"  # swallow-ok: advisory; an empty list names the suite
    for run in "$@"; do
        rd 15 api "repos/$nwo/actions/runs/$run" --jq .head_sha > "$d/hs" 2>/dev/null || continue
        [ "$(tr -d '[:space:]' < "$d/hs")" = "$head" ] || continue
        rm -rf "$d/m" "$d/j"
        : > "$d/man"
        if mkdir "$d/m" && rd 30 run download "$run" -R "$nwo" -p 'shell-unit-manifest-ubuntu-latest-shard*' -D "$d/m" > /dev/null 2>&1; then
            find "$d/m" -type f -name 'manifest-shard*.txt' -exec cat {} + >> "$d/man" 2>/dev/null  # swallow-ok: advisory
        fi
        if mkdir "$d/j" && rd 30 run download "$run" -R "$nwo" -p "$js_art" -D "$d/j" > /dev/null 2>&1; then
            find "$d/j" -type f -name "$js_file" -exec cat {} + >> "$d/man" 2>/dev/null  # swallow-ok: advisory
        fi
        tr -d '\r' < "$d/man" \
            | awk '$1 == "ran" && $2 ~ /^[0-9]+$/ && $2 != "0" && NF == 3 { print $2, $3 }' > "$d/red" || continue  # swallow-ok: advisory
        : > "$d/log"
        if [ -s "$d/red" ]; then rd 60 run view "$run" -R "$nwo" --log-failed > "$d/log" 2>/dev/null || : > "$d/log"; fi  # swallow-ok: no log gives no seconds
        while read -r rc s; do
            kind=fail
            if ! grep -Fxq -- "$s" "$d/imp"; then
                [ "$selected" = 1 ] || continue
                kind=unselected
            fi
            secs=$(awk -v s="$s" '{for (i = 1; i < NF - 1; i++) if ($i == "[FAIL]" && $(i + 1) == s) {v = $NF; sub(/s\)$/, "", v); if (v ~ /^[0-9]+$/ && v + 0 >= m) {m = v + 0; f = 1}}} END {if (f) print m; else print "null"}' "$d/log") || secs=null
            left=null
            if grep -Fxq -- "$s" "$d/ran"; then
                left=false
            elif [ "$has_final_receipt" = 1 ]; then
                left=true
            fi
            case "$s" in
                *.sh)
                    if [ "$left" = true ] && [ "$secs" != null ] && [ "$secs" -lt 20 ] &&
                        ! awk -F '\t' -v s="$s" '$1 == s && $2 == "run" {found = 1} END {exit !found}' "$d/list" 2>/dev/null; then  # swallow-ok: an unreadable list names the suite
                        printf '%s\n' "$s" >> "$d/add"
                    fi ;;
            esac
            if [ -r "$ledger" ] && jq -R -e --arg r "$nwo" --argjson p "$pr" --arg h "$head" --arg s "$s" --argjson u "$run" --arg k "$kind" '
                fromjson? | select(type == "object" and .kind == $k and .repo ==$r and .pr == $p and .head == $h and .suite == $s and .run == $u)' "$ledger" > /dev/null 2>&1; then
                continue
            fi
            add "$(jq -nc --arg r "$nwo" --argjson p "$pr" --arg h "$head" --arg s "$s" --argjson u "$run" --argjson c "$rc" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg k "$kind" --argjson secs "$secs" --argjson left "$left" \
                '{kind: $k, ts: $t, repo: $r, pr: $p, head: $h, suite: $s, run: $u, rc: $c, secs: $secs, left_out: $left}')"
            n=$((n + 1))
        done < "$d/red"
    done
    sort -u "$d/add" | sed 's/^/ci-fail-record: add to the list: /'
fi

if [ -r "$ledger" ]; then
    jq -n -R -r --arg r "$nwo" --argjson p "$pr" --arg h "$head" '
        [inputs | fromjson? | select(type == "object" and .repo == $r and .pr == $p)] as $rows
        | ($rows | map(select(.kind == "round") | .head)) as $done
        | $rows | map(select((.kind == "fail" or .kind == "unselected") and .head != $h) | .head) | unique[]
        | select(. as $x | $done | index($x) | not)' "$ledger" 2>/dev/null | while IFS= read -r old; do  # swallow-ok: an unreadable ledger records no round
        add "$(jq -nc --arg r "$nwo" --argjson p "$pr" --arg h "$old" --arg n "$head" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
            '{kind: "round", ts: $t, repo: $r, pr: $p, head: $h, next: $n}')"
    done
fi
[ "$n" -eq 0 ] || echo "ci-fail-record: CI failure ledger +$n row(s) ($ledger)"
exit 0
