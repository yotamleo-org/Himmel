#!/usr/bin/env bash
# evidence: A newer signed GO pinning the same-head NO-GO lifts thin-question while a pinned defect still blocks.
# verify: fix
# mutate: scripts/lib/go-gate.sh::ci|outside-code|authority|thin-question) printf '%s
# not-shown: A live Gemini call (https://ai.google.dev/) or a replay of PR #7448.
set -uo pipefail
umask 077

# shellcheck source=scripts/lib/go-gate.sh
. scripts/lib/go-gate.sh || exit 2
work=$(mktemp -d "${TMPDIR:?}/verdicts.XXXXXX") || exit 2 # prim-ok: isolated verdicts and signing key in the recorder sandbox
trap 'rm -rf "$work"' EXIT
export HOME="$work"
go_key_ensure || exit 2
head=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
older=2026-01-01T00:00:00Z
newer=2026-01-01T00:00:01Z

record() {
    local file="$work/$1/judge.md" mac
    mkdir -p "$work/$1" || exit 2
    # shellcheck disable=SC2016  # literal verdict syntax
    printf '# VERDICT %s - judge\n\nwritten-at: %s\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: 93\n%s\n\n%s\n' \
        "$1" "$2" "$3" "$head" "$4" "$5" > "$file" || exit 2
    mac=$(go_verdict_mac fixture "$1" judge < "$file") || exit 2 # read-sink-ok: driver scratch file under $work created by this script
    printf 'mac: %s\n' "$mac" >> "$file" || exit 2
}

for cause in defect thin-question; do
    record K "$older" NO-GO "nogo-cause: $cause" "class: other
class-reason: $cause"
    digest=$(go_record_sha256 < "$work/K/judge.md") || exit 2
    record J "$newer" GO "supersedes: K/judge:$digest" "Checked the full diff for K."
    pins=$(go_supersede_of "$work/J" "$head" fixture 93) || exit 2
    [ "$pins" = "$newer"$'\n'"K judge $digest" ] || exit 2
    rc=0
    result=$(go_nogo_after "$work" 93 "$PWD" "$head" "$pins" fixture) || rc=$?
    printf '%s with a newer signed GO at the same head (exit %s): %s\n' "$cause" "$rc" "$result"
    if [ "$cause" = defect ]; then
        [ "$rc" = 1 ] || { echo 'EVIDENCE-CLAIM fails: a defect must block'; exit 1; }
    elif [ "$rc" != 0 ] || [ "$result" != "superseded K judge $head $newer" ]; then
        echo 'EVIDENCE-CLAIM fails: the pinned thin-question NO-GO still blocks'
        exit 1
    fi
done
echo 'EVIDENCE-CLAIM holds'
