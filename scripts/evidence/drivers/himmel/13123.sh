#!/usr/bin/env bash
# verify: feature
# mutate: scripts/t3/ready-wake.sh:45
# evidence: A worker's READY wake fails loud: with no delegated parent and no chief thread ready-wake.sh refuses with rc 2 and a no-chief-wake-target message, a chief send that fails exits non-zero naming the target and rc, a delegated child and a working send both succeed (https://github.com/yotamleo-org/Himmel).
# not-shown: a live chief thread receiving the wake through the real T3 send, which needs the operator's running T3 server (https://github.com/yotamleo-org/Himmel)
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-13123.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
sut="scripts/t3/ready-wake.sh"
printf '#!/bin/sh\nexit 0\n' > "$w/send-ok"
printf '#!/bin/sh\nexit 7\n' > "$w/send-fail"
chmod +x "$w/send-ok" "$w/send-fail"

run() {
    env -u T3_DELEGATED_CHILD -u T3_PARENT_THREAD_ID -u HIMMEL_CHIEF_THREAD_ID "$@" >"$w/out" 2>"$w/err"
    rc=$?
    echo "rc=$rc $(cat "$w/out" "$w/err" | tr '-' ' ')"
}

bad=""
echo "== no delegated parent and no chief thread"
run READY_WAKE_SEND_CMD="$w/send-ok" bash "$sut" send --pr 1
[ "$rc" = 2 ] && grep -q "READY-WAKE REFUSED: no chief wake target reachable" "$w/err" || bad="$bad no-target-not-refused"
echo "== chief send fails"
run READY_WAKE_SEND_CMD="$w/send-fail" bash "$sut" send --chief-thread chief-1 --pr 1
[ "$rc" = 1 ] && grep -q "chief thread 'chief-1' exited rc=7" "$w/err" || bad="$bad send-failure-silent"
echo "== chief send works"
run READY_WAKE_SEND_CMD="$w/send-ok" bash "$sut" send --chief-thread chief-1 --pr 1
[ "$rc" = 0 ] || bad="$bad send-success-refused"
echo "== delegated child"
run READY_WAKE_SEND_CMD="$w/send-fail" T3_DELEGATED_CHILD=1 bash "$sut" send --pr 1
[ "$rc" = 0 ] && grep -q "mode=delegated-completion" "$w/out" || bad="$bad delegated-not-woken"

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
exit 0
