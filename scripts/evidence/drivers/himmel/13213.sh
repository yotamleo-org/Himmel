#!/usr/bin/env bash
# evidence: himmelctl config sets, reads back and resets status.operatorView in a scratch config folder, unset reads off, and a value other than on or off is refused with nothing written.
# verify: fix
# mutate: scripts/himmelctl/bin.js::if (pathParts.join('.') === 'status.operatorView') return writeConfigVar(
# not-shown: the Status page, which does not read the setting yet (https://github.com/yotamleo-org/Himmel/blob/main/docs/configuration.md), a station's own settings file, and macOS
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="${EVIDENCE_REPO:-$(git rev-parse --show-toplevel)}"
w="$(mktemp -d "${TMPDIR:?}/ev-13213.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
command -v node >/dev/null 2>&1 || fail "node is missing"
mkdir -p "$w/home" "$w/conf" || fail "no scratch folders"
conf="$w/conf/himmel.conf"

cfg() {
    out="$(env -i PATH="$PATH" TMPDIR="$w" HOME="$w/home" HIMMEL_CONFIG_DIR="$w/conf" HIMMELCTL_CACHE_DIR="$w/cache" HIMMELCTL_REPO_ROOT="$repo" \
        node "$repo/scripts/himmelctl/bin.js" config "$@" 2>&1)"
    rc=$?
    out="${out//"$w"/<scratch>}"
    echo "   himmelctl config $* -> rc=$rc: [$out]"
}

echo "1. unset, then get"
cfg get status.operatorView
[ "$rc" -eq 0 ] && [ "$out" = off ] || fail "an unset status.operatorView does not read off"

echo "2. set on, then get"
cfg set status.operatorView on
[ "$rc" -eq 0 ] || fail "set on did not exit 0"
grep -qE '^HIMMEL_STATUS_OPERATOR_VIEW=on$' "$conf" || fail "himmel.conf does not carry HIMMEL_STATUS_OPERATOR_VIEW=on"
cfg get status.operatorView
[ "$out" = on ] || fail "status.operatorView does not read back on"

echo "3. set maybe is refused"
cfg set status.operatorView maybe
[ "$rc" -eq 2 ] || fail "a value other than on or off is not refused with rc 2"
grep -qE '^HIMMEL_STATUS_OPERATOR_VIEW=on$' "$conf" || fail "a refused set changed himmel.conf"

echo "4. reset"
cfg reset status.operatorView
[ "$rc" -eq 0 ] || fail "reset did not exit 0"
if grep -q HIMMEL_STATUS_OPERATOR_VIEW "$conf"; then fail "reset left the key in himmel.conf"; fi
cfg get status.operatorView
[ "$out" = off ] || fail "status.operatorView does not read off after reset"

echo "EVIDENCE-CLAIM holds"
exit 0
