#!/usr/bin/env bash
# evidence: a run of the usage computation with nothing new, one with a new call and one after a preview of the correction of copied calls, and one without a handover folder, leave the record file unread, and each new or changed ticket is written once (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/usage/usage-compute.sh::if [ -f "$STAMP" ] && [ ! -L "$STAMP" ]
# not-shown: a read by a program other than grep, jq, cat, tail, head, sed and awk, the time saved, and the live usage store of a station (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || { echo "setup: no checkout"; exit 2; }
repo="$PWD"
for t in node jq; do command -v "$t" >/dev/null 2>&1 || { echo "setup: $t is not on PATH"; exit 2; }; done
w="$(mktemp -d "${TMPDIR:?}/ev-13728.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" TZ=UTC HIMMELCTL_CACHE_DIR="$w/cache" HIMMEL_ROUTE_LEDGER="$w/none.jsonl" HIMMEL_AGENTS_DIR="$w/agents"
p="$w/projects/slug"
mkdir -p "$HOME" "$p" "$w/bin" "$w/agents" "$w/handovers"
: > "$w/ledger.jsonl"
for t in grep jq cat tail head sed awk; do
    {
        printf "#!/bin/sh\nREAL='%s'\nREADS='%s'\n" "$(command -v "$t")" "$w/reads"
        cat <<'G'
for a in "$@"; do case "$a" in */store/records.jsonl) echo read >> "$READS" ;; esac; done
exec "$REAL" "$@"
G
    } > "$w/bin/$t"
    chmod +x "$w/bin/$t"
done
bad=""
call() {
    printf '{"type":"assistant","sessionId":"%s","timestamp":"2026-11-04T10:%s:00.000Z","requestId":"r%s","message":{"id":"%s-%s","model":"claude-opus-5-5","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":1000,"output_tokens":100,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}\n' "$1" "$2" "$2" "$1" "$2"
}
session() {
    printf '{"type":"custom-title","customTitle":"%s"}\n' "$2"
    call "$1" 00
}
tickets() { jq -rs '[.[] | select(.ticket != null and .digest != null) | .ticket] | group_by(.) | map("\(.[0]) \(length)") | join(", ")' "$w/store/records.jsonl"; }
step() {
    : > "$w/reads"
    PATH="$w/bin:$PATH" bash "$repo/scripts/usage/usage-compute.sh" --projects "$w/projects" --ledger "$w/ledger.jsonl" --store "$w/store" --handover-dir "${4:-$w/handovers}" > "$w/log" 2>&1 || { cat "$w/log"; echo "setup: the collector failed"; exit 2; }
    got="$(tickets)"
    echo "$1: records per ticket: $got"
    reads="$(wc -l < "$w/reads" | tr -d ' ')"
    echo "   programs that read the whole record file: $reads"
    [ "$got" = "$2" ] || fail "expected records per ticket: $2"
    [ "${3:-}" != unread ] || [ "$reads" = 0 ] || bad="the record file was read by a run that had no need to"
}

one=aaaaaaaa-1212-4111-8111-000000000001
two=aaaaaaaa-1212-4111-8111-000000000002
session "$one" ACME-9951-N1-a > "$p/$one.jsonl"
step "1. a first session" "ACME-9951 1"
call "$one" 01 >> "$p/$one.jsonl"
session "$two" ACME-9952-N2-b > "$p/$two.jsonl"
step "2. a new call in it and a second session" "ACME-9951 2, ACME-9952 1"
step "3. nothing new" "ACME-9951 2, ACME-9952 1" unread
call "$two" 01 >> "$p/$two.jsonl"
step "4. a new call in the second session" "ACME-9951 2, ACME-9952 2" unread
echo "== the preview of the correction of copied calls"
if [ -f "$repo/scripts/usage/correct-copies.mjs" ]; then
    preview="$(node "$repo/scripts/usage/correct-copies.mjs" --store "$w/store" --projects "$w/projects" 2>&1)" || bad="${bad:-the preview did not finish}"
    echo "$preview"
    case "$preview" in *"nothing to do"*) ;; *) bad="${bad:-the preview did not finish}" ;; esac
else
    echo "skipped evidence: no correction command at this ref to verify the preview"
    [ -z "$bad" ] || fail "$bad"
    exit 2
fi
step "5. nothing new after it" "ACME-9951 2, ACME-9952 2" unread
step "6. nothing new, without a handover folder" "ACME-9951 2, ACME-9952 2" unread "$w/absent"
[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
