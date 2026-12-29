#!/usr/bin/env bash
# evidence: The updater refuses a bad locked hook runtime before moving HEAD and advances to the pinned commit when the digest matches.
# verify: fix
# mutate: scripts/himmel-update.sh::_sync_locked_runtime "$tip" "$autostash" || sync_rc=$?
# not-shown: the callers still to move onto sync-primary.sh (the chief kit, break-glass, cloud setup, ubuntu and the Mac station installer), and a real himmel-core release download (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/himmel/station-record.sh ] && [ -f scripts/himmel/install-runtime.sh ] || fail "no runtime installer at this ref"
for tool in git tar jq; do command -v "$tool" >/dev/null 2>&1 || fail "no $tool"; done

echo "A locked update needs the matching station record"
. scripts/lib/prim.sh || exit 2
TMP="$(tmpdir)" || exit 2
trap 'rm -rf "$TMP"' EXIT
export SCRIPT="$PWD/scripts/himmel-update.sh"
. scripts/lib/himmel-update-fixtures.sh || exit 2
make_repo_channel || exit 2
co="$CHECKOUT_DIR"
mkdir -p "$co/scripts/himmel" || exit 2
cp scripts/himmel/station-record.sh "$co/scripts/himmel/" || exit 2
cp scripts/lib/prim.sh "$co/scripts/lib/" || exit 2
before=$(git -C "$co" rev-parse HEAD) || exit 2
git clone -q -b main "$co/../upstream.git" "$TMP/publisher" || exit 2
mkdir -p "$TMP/publisher/scripts/himmel" || exit 2
echo locked=1 > "$TMP/publisher/scripts/himmel/runtime.pointer"
git -C "$TMP/publisher" add scripts && git -C "$TMP/publisher" -c user.name=t -c user.email=t commit -qm lock &&
    git -C "$TMP/publisher" push -q origin main || exit 2
if HIMMEL_RUNTIME_HOME="$TMP/empty" HIMMEL_UPDATE_CLAUDE_BIN="$TMP/no-claude" bash "$co/scripts/himmel-update.sh" --only pull > "$TMP/out" 2>&1; then
    fail "updater accepted a lock without a station record"
fi
[ "$(git -C "$co" rev-parse HEAD)" = "$before" ] || fail "checkout advanced"
grep -q 'set --primary' "$TMP/out" || fail "missing station remedy"

step() {
    local n=$1 suite=$2
    echo "$n. $suite"
    local out rc
    out=$(bash "scripts/himmel/$suite" 2>&1)
    rc=$?
    echo "   exit $rc"
    if [ "$suite" = test-sync-refuses-ff-on-install-failure.sh ]; then
        grep -Fxq 'ok - update, bad digest: HEAD did not move' <<<"$out" || fail "updater did not demonstrate refusal"
    fi
    [ "$rc" -eq 0 ] || fail "$suite failed"
    printf '%s\n' "$out" | grep -Eq '^passes=[1-9][0-9]* fails=0$' || fail "$suite ran no passing case"
}

step 1 test-runtime-install.sh
step 2 test-launcher.sh
step 3 test-sync-refuses-ff-on-install-failure.sh

echo "EVIDENCE-CLAIM holds"
