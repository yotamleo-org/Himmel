#!/usr/bin/env bash
# evidence: chief-target.sh pass-on changes the primary chief only while that chief is the one the call names, also from a checkout whose path holds a space.
# verify: fix
# mutate: scripts/handover/chief-target.sh::[ "$from" = "$old" ]
# not-shown: a lookup that hangs, a successor whose only turn was stopped, macOS, and a real changeover (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
. scripts/lib/prim.sh || fail "no prim.sh"
T="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/state" || exit 2
: > "$T/next.md"
printf '{"threads":[{"threadId":"next","state":"running","launchedFrom":"first","parentThreadId":null,"delegated":false,"settled":false,"turnRan":true,"queued":false}]}' > "$T/answer.json"
for co in plain "a checkout"; do
    CO="$T/$co"
    mkdir -p "$CO/scripts/handover" "$CO/scripts/t3" || exit 2
    cp -R scripts/lib "$CO/scripts/lib" && cp -R scripts/handover/chief-kit "$CO/scripts/handover/chief-kit" || exit 2
    cp scripts/handover/chief-target.sh scripts/handover/row.sh "$CO/scripts/handover/" || exit 2
    git init -q "$CO" && git -C "$CO" remote add origin https://github.com/acme/app.git || exit 2
    printf 'cat "%s"\n' "$T/answer.json" > "$CO/scripts/t3/thread-list.sh"
done
printf '{"v":1,"chiefs":{"old":{"nwo":"acme/app","mode":"t3","state":"active","doc":"/d/old.md","manifest":null,"epoch":3,"registered_at":"x","registered_epoch":1,"press":"chief","primary":true,"threadId":"first"}}}\n' > "$T/state/chief-target.json"
export CP_STATE_DIR="$T/state"
unset CHIEF_TARGET_THREAD_LIST
NAMED=1; grep -qF -- '--from)' scripts/handover/chief-target.sh || NAMED=0
pass_on() {
    local co="$T/$1" from="$2"
    set -- --chief new --thread next --doc "$T/next.md"
    [ "$NAMED" = 0 ] || set -- "$@" --from "$from"
    bash "$co/scripts/handover/chief-kit/chief-target.sh" pass-on "$@" > /dev/null 2> "$T/err"
}
primary() { jq -r '[.chiefs | to_entries[] | select(.value.primary == true) | "\(.key) (thread \(.value.threadId))"] | join(", ")' "$T/state/chief-target.json"; }

echo "primary before: $(primary)"
rc=0
pass_on plain earlier || rc=$?
echo "a call meant for a chief that is not the primary one: rc=$rc, primary: $(primary), said: $(cat "$T/err")"
[ "$rc" -ne 0 ] && [ "$(primary)" = "old (thread first)" ] || fail "a call that names another chief changed the primary chief"
rc=0
pass_on "a checkout" old || rc=$?
echo "the primary chief's own call, from a path with a space: rc=$rc, primary: $(primary), said: $(cat "$T/err")"
[ "$rc" = 0 ] && [ "$(primary)" = "new (thread next)" ] || fail "the primary chief's own call was refused"
echo "EVIDENCE-CLAIM holds"
