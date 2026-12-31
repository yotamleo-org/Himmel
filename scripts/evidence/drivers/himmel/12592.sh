#!/usr/bin/env bash
# evidence: chief-target.sh pass-on makes a thread that the primary chief launched the primary chief in one step, and refuses a thread somebody else launched.
# verify: feature
# mutate: scripts/handover/chief-target.sh::elif $r.launchedFrom != $o and ($r.createdBy != "user"
# not-shown: the record read from T3's own database (a stand-in answers here), the guard that lets only the primary chief call it, and a real changeover (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
. scripts/lib/prim.sh || fail "no prim.sh"
T="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/co/scripts/handover" "$T/state"
cp -R scripts/lib "$T/co/scripts/lib"
cp -R scripts/handover/chief-kit "$T/co/scripts/handover/chief-kit"
cp scripts/handover/chief-target.sh scripts/handover/row.sh "$T/co/scripts/handover/" || exit 2
git init -q "$T/co" && git -C "$T/co" remote add origin https://github.com/acme/app.git || exit 2
: > "$T/next.md"
cat > "$T/answer.sh" <<EOF
cat "$T/answer.json"
EOF
answer() {
    printf '{"threads":[{"threadId":"next","state":"running","launchedFrom":"%s","parentThreadId":null,"delegated":false,"settled":false,"turnRan":true,"queued":false}]}' "$1" > "$T/answer.json"
}
printf '{"v":1,"chiefs":{"old":{"nwo":"acme/app","mode":"t3","state":"active","doc":"/d/old.md","manifest":null,"epoch":3,"registered_at":"x","registered_epoch":1,"press":"chief","primary":true,"threadId":"first"}}}\n' > "$T/state/chief-target.json"
export CP_STATE_DIR="$T/state" CHIEF_TARGET_THREAD_LIST="sh $T/answer.sh"
pass_on() { bash "$T/co/scripts/handover/chief-kit/chief-target.sh" pass-on --chief new --thread next --doc "$T/next.md" --from old > /dev/null 2> "$T/err"; }
primary() { jq -r '[.chiefs | to_entries[] | select(.value.primary == true) | "\(.key) (thread \(.value.threadId))"] | join(", ")' "$T/state/chief-target.json"; }

echo "primary before: $(primary)"
answer somebody-else
rc=0
pass_on || rc=$?
echo "a thread somebody else launched: rc=$rc, primary: $(primary)"
[ "$rc" -ne 0 ] && [ "$(primary)" = "old (thread first)" ] || fail "a thread somebody else launched became primary"
answer first
rc=0
pass_on || rc=$?
echo "a thread the primary chief launched: rc=$rc, primary: $(primary)"
[ "$rc" = 0 ] && [ "$(primary)" = "new (thread next)" ] || fail "the chief's own thread did not become primary"
echo "EVIDENCE-CLAIM holds"
