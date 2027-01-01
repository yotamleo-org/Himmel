#!/usr/bin/env bash
# evidence: slice 1 of the chief-kit macOS port — the silent-worker merge and its suite dropped their Linux-only calls (stat, touch, timeout), and the suite left the skip list (off Linux).
# not-shown: the suite result under stock macOS bash 3.2 (the macOS run proves it)
# not-shown: the remaining chief-kit scripts (chief-wait.sh, tick.sh, ...) which stay Linux-only until slice 2
set -u

kit="scripts/handover/chief-kit"
sgm="scripts/handover/silent-go-merge.sh"
tst="$kit/test-silent-go-merge.sh"
lib="scripts/lib/portable-time.sh"
runner="scripts/ci/run-shell-tests.sh"
for f in "$sgm" "$tst" "$lib" "$runner"; do
    [ -f "$f" ] || { echo "EVIDENCE-CLAIM fails: $f is absent at this commit"; exit 1; }
done

bad=""
expect() {
    local got
    got=$(grep -F -c -- "$4" "$2")
    echo "$1: $got line(s), wanted $3"
    [ "$got" = "$3" ] || bad="$bad $1"
}

expect sgm-no-linux-tag "$sgm" 0 'gnu-ok: Linux-only kit'
expect tst-no-linux-tag "$tst" 0 'gnu-ok: Linux-only kit'
expect sgm-no-stat-c "$sgm" 0 'stat -c'
expect tst-no-touch-d "$tst" 0 'touch -d'
# shellcheck disable=SC2016  # literal source text, not an expansion
expect sgm-uses-portable-mtime "$sgm" 1 'mtime() { portable_mtime "$1"; }'
expect sgm-sources-timeout "$sgm" 1 'scripts/lib/portable-timeout.sh" || exit 2'
expect sgm-sources-time "$sgm" 1 'scripts/lib/portable-time.sh" || exit 2'
expect runner-unskipped "$runner" 0 'scripts/handover/chief-kit/test-silent-go-merge.sh'

for f in "$sgm" "$tst" "$lib"; do
    if /bin/bash -n "$f"; then echo "bash -n ${f##*/}: ok"; else echo "bash -n ${f##*/}: FAILED"; bad="$bad parse-${f##*/}"; fi
done

if [ -n "$bad" ]; then echo "EVIDENCE-CLAIM fails:$bad"; exit 1; fi
echo "EVIDENCE-CLAIM holds"
