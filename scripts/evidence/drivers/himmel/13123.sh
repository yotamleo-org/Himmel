#!/usr/bin/env bash
# verify: feature
# mutate: scripts/cr/review-round.sh::[ -z "$_vb_got" ] || rr_offline_stop base-sha-verify
# evidence: A worker's READY wake fails loud: with no delegated parent and no chief thread ready-wake.sh refuses with rc 2 and a no-chief-wake-target message, a chief send that fails exits non-zero naming the target and rc, a delegated child and a working send both succeed; and an offline GitHub during a review round's base check still exits 8 but prints an OFFLINE-STOP reason=github-unreachable line with a recovery hint, while a diverged base prints none (https://github.com/yotamleo-org/Himmel).
# not-shown: a live chief thread receiving the wake through the real T3 send, which needs the operator's running T3 server (https://github.com/yotamleo-org/Himmel)
set -u
export HIMMEL_SECRETS_KEYRING=off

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

root="$(pwd)"
rr="$root/scripts/cr/review-round.sh"
mkdir "$w/bin" "$w/repo"
git init -q -b feat "$w/repo"
git -C "$w/repo" -c user.email=ev -c user.name=ev commit -q --allow-empty -m base
base="$(git -C "$w/repo" rev-parse HEAD)"
# shellcheck disable=SC2016  # the stub's $* and ${...} must stay literal
printf '#!/bin/sh\ncase "$*" in\n*default_branch*) [ -n "${GH_DEFAULT_OK:-}" ] && echo main || exit 1 ;;\n*compare*) [ -n "${GH_COMPARE_OUT:-}" ] && echo "$GH_COMPARE_OUT" || exit 1 ;;\n*) exit 1 ;;\nesac\n' > "$w/bin/gh"
chmod +x "$w/bin/gh"

review() {
    (cd "$w/repo" && env -u GH_DEFAULT_OK -u GH_COMPARE_OUT PATH="$w/bin:$PATH" "$@" bash "$rr" start --branch feat --head "$base" --base-sha "$base") >"$w/out" 2>&1
    rc=$?
}
echo "== review round: GitHub unreachable at the default-branch read"
review GH_UNUSED=1
if ! { [ "$rc" = 8 ] && grep -q "OFFLINE-STOP reason=github-unreachable step=base-sha-verify exit=8 recovery=" "$w/out"; }; then bad="$bad offline-default-unlabeled"; sed 's/^/  /' "$w/out" | head -5; fi
echo "== review round: GitHub unreachable at the compare read"
review GH_DEFAULT_OK=1
if ! { [ "$rc" = 8 ] && grep -q "OFFLINE-STOP reason=github-unreachable" "$w/out"; }; then bad="$bad offline-compare-unlabeled"; sed 's/^/  /' "$w/out" | head -5; fi
echo "== review round: a diverged base is a real refusal"
cmp=diverged
review GH_DEFAULT_OK=1 "GH_COMPARE_OUT=$cmp"
if ! { [ "$rc" = 8 ] && ! grep -q "OFFLINE-STOP" "$w/out"; }; then bad="$bad diverged-labeled-offline"; sed 's/^/  /' "$w/out" | head -5; fi

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
exit 0
