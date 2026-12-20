#!/usr/bin/env bash
# evidence: the offline route replay carries every required class in both its frozen parity set and its Go-only set, and each manifest equals the required list in fixtures.go, so a lost fixture class turns the replay red before a cutover.
# verify: feature
# mutate: controlplane/internal/route/replay/fixtures.go:30
# not-shown: the Go race tests (https://go.dev/doc/articles/race_detector), the pinned pre-cutover program runs and the report diff, which need a Go toolchain; scripts/himmel/test-route-replay.sh runs them, and macOS
# billed-exempt: reads committed fixture files only; no model call is made
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="${EVIDENCE_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)}"
replay="$ROOT/controlplane/internal/route/replay"
[ -d "$replay/testdata" ] || fail "controlplane/internal/route/replay is absent at this commit"

bad=""
check_set() {
    local name="$1" manifest="$2" fixtures="$3" var="$4" total=0 missing="" class golist
    [ -s "$manifest" ] && [ -s "$fixtures" ] || { bad="$bad $name-files"; echo "$name: manifest or fixtures missing"; return; }
    while IFS= read -r class; do
        [ -n "$class" ] || continue
        total=$((total + 1))
        grep -qF "{\"class\":\"$class\"," "$fixtures" || missing="$missing $class"
    done < "$manifest"
    golist=$(sed -n "/^var $var = /,/^}/p" "$replay/fixtures.go" | grep -o '"[^"]*"' | tr -d '"' | sort)
    [ "$golist" = "$(sort "$manifest")" ] || { missing="$missing manifest-differs-from-$var"; }
    echo "$name: $total required classes, missing:${missing:- none}"
    [ "$total" -gt 0 ] || bad="$bad $name-empty-manifest"
    [ -z "$missing" ] || bad="$bad $name-missing:${missing# }"
}

echo "1. the parity set carries every required class"
check_set parity "$replay/testdata/parity/required.txt" "$replay/testdata/parity/snapshots.jsonl" ParityRequired
echo "2. the Go-only set carries every required class"
check_set goonly "$replay/testdata/goonly/required.txt" "$replay/testdata/goonly/cases.jsonl" GoOnlyRequired

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
