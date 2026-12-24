#!/usr/bin/env bash
# evidence: the merge check refuses a list of tests that grew after the last check and passes it when CI ran the new test, and the push of a certified head still goes through after main's list grew
# verify: feature
# mutate: scripts/handover/chief-kit/ready-check.sh::then s17_cond="lister moved"; return 1; fi
# not-shown: the real selector's list, for which a two-line stand-in answers here (https://github.com/yotamleo-org/Himmel)
# not-shown: a live merge and a live push against https://github.com/yotamleo-org/Himmel
# shellcheck disable=SC2016
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
tree="$PWD"
merge_suite="$tree/scripts/handover/chief-kit/test-ready-check-g.sh"
push_suite="$tree/scripts/hooks/test-check-cr-before-push.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-13339.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/tmp" || fail "fixture folders"
printf 'printf "%%s\\n" scripts/test-s17-a.sh scripts/test-s17-b.sh\n' >"$w/list.sh" || fail "stand-in list"

merge_rows="$(awk '
    !sourced { print; if ($0 ~ /test-ready-check-f\.sh"$/) { sourced = 1; print "S17_REAL=\"$EV_LIST\"" } next }
    /^S17_LID=/ { helpers = 1 }
    helpers { print; if (in_last && $0 == "}") helpers = 0; if ($0 ~ /^s17_falls_back\(\)/) in_last = 1; next }
    /^S17_LIST_A=/ { rows = 1 }
    rows && /^s17_clear; s17_good; S17_MB="\$S17_H1"$/ { rows = 0 }
    rows { print }
    END { print "exit \"$fails\"" }
' "$merge_suite")" || fail "cannot read the merge rows"
case "$merge_rows" in *'19 R4b'*) ;; *) fail "the merge suite has no rows for a grown list" ;; esac

push_rows="$(awk '
    /^export PUSH_FOREIGN_REF_OK=/ { next }
    /^echo "TEST: handover\/with state-only diff/ { head_done = 1 }
    !head_done { print; next }
    /^Z40=/ { print; next }
    /^REPO="\$TMP_ROOT\/certified"$/ { rows = 1 }
    rows { print; if ($0 ~ /list of tests grew"$/) rows = 0 }
    END { print "exit \"$FAIL\"" }
' "$push_suite" | sed 's/\${BASH_SOURCE\[0\]}/${BASH_SOURCE[0]:-$0}/')" || fail "cannot read the push rows"
case "$push_rows" in *'list of tests grew'*) ;; *) fail "the push suite has no row for a grown list" ;; esac

merge_out="$(env HOME="$w/home" TMPDIR="$w/tmp" EV_LIST="$w/list.sh" bash -c "$merge_rows" "$merge_suite" 2>&1)"
merge_rc=$?
printf '%s\n' "$merge_out" | grep -E '^(ok|FAIL) - 19 R4b' | sed 's/: output does not contain .*//; s/: \[.*//'
[ "$merge_rc" = 0 ] || fail "a merge check row for a grown list is red"
[ "$(printf '%s\n' "$merge_out" | grep -c '^ok - 19 R4b')" = 5 ] || fail "not all five merge check rows ran"

push_out="$(env HOME="$w/home" TMPDIR="$w/tmp" bash -c "$push_rows" "$push_suite" 2>&1)"
push_rc=$?
printf '%s\n' "$push_out" | grep -E '^  (PASS|FAIL): active push'
[ "$push_rc" = 0 ] || fail "a push row for a certified head is red"
[ "$(printf '%s\n' "$push_out" | grep -c '^  PASS: active push')" = 3 ] || fail "not all three push rows ran"

echo "EVIDENCE-CLAIM holds"
