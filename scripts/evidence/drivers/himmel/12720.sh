#!/usr/bin/env bash
# evidence: himmelctl cgroup print refuses a station stage that no VM rehearsal has covered, and shows no command for it.
# not-shown: the rehearsal on a leased VM clone; its selftest and three fault runs are in the PR body
# not-shown: capture and check against live units; the node suites cover them on canned show output
set -u

bin="$PWD/scripts/himmelctl/bin.js"
[ -f "$bin" ] || { echo "setup: $bin is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-12720.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

echo "== himmelctl cgroup print --stage 1a, with no rehearsal record"
rc=0
out="$(HOME="$w" HIMMEL_CGROUP_STATE_DIR="$w/state" node "$bin" cgroup print --stage 1a 2>&1)" || rc=$?
printf '%s\n' "$out" | head -n 6 | sed "s|$w|<scratch>|g; s/^/   /"
echo "   exit status $rc ."

case "$rc:$out" in
    1:*'REFUSED: no VM rehearsal'*) ;;
    *) echo "EVIDENCE-CLAIM fails: no-refusal"; exit 1 ;;
esac
case "$out" in
    *set-property*) echo "EVIDENCE-CLAIM fails: command-shown"; exit 1 ;;
esac
echo "EVIDENCE-CLAIM holds"
exit 0
