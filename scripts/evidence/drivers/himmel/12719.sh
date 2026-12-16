#!/usr/bin/env bash
# evidence: on a non-Linux host the shell-test plan skips the chief-wait-stream suite with its Linux-procfs reason instead of running it, while the same plan on Linux still lists it as a suite to run
# mutate: scripts/ci/run-shell-tests.sh:457
# not-shown: a real macOS run of the other suites changed here (merge-on-green-b agy copy re-sign, impacted-suites fast-local slot loader, fleet-manifest uuid fallback), which only a Darwin host exercises
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT
suite="scripts/handover/chief-kit/test-chief-wait-stream.sh"

plan() {
    # shellcheck disable=SC2016  # the stub's $1 and $@ must reach the file unexpanded
    printf '#!/bin/sh\nif [ "$1" = -s ]; then echo %s; else exec /usr/bin/uname "$@"; fi\n' "$1" > "$w/uname"
    chmod +x "$w/uname"
    rc=0
    out="$(PATH="$w:$PATH" bash scripts/ci/run-shell-tests.sh --list scripts/handover/chief-kit)" || rc=$?
    [ "$rc" -eq 0 ] || fail "the $1 plan exited $rc"
    record="$(grep -F -- "$suite" <<<"$out")"
}

echo "plan on a Darwin host"
plan Darwin
darwin="$record"
echo "  ($(printf '%s' "$darwin" | sed 's|scripts/handover/chief-kit/test-||; s|\.sh||' | cut -c1-110))"
echo "plan on a Linux host"
plan Linux
linux="$record"
echo "  ($(printf '%s' "$linux" | sed 's|scripts/handover/chief-kit/test-||; s|\.sh||' | cut -c1-110))"

case "$darwin" in *$'\n'*) fail "the Darwin plan lists the suite more than once" ;; esac
case "$linux" in *$'\n'*) fail "the Linux plan lists the suite more than once" ;; esac
case "$darwin" in "[SKIP] $suite "*procfs*) ;; *) fail "the Darwin plan does not skip the suite for procfs" ;; esac
[ "$linux" = "[RUN ] $suite" ] || fail "the Linux plan does not list the suite as runnable"
echo "EVIDENCE-CLAIM holds"
exit 0
