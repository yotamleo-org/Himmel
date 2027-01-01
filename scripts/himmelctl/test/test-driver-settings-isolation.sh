#!/usr/bin/env bash
# Promise: evidence drivers leave the account settings intact and list only fixture lanes.
set -uo pipefail
repo="$(CDPATH='' cd "$(dirname "$0")/../../.." && pwd)" || exit 1
cd "$repo" || exit 1
# shellcheck source=scripts/himmelctl/test/_hermetic-home.sh
. "$repo/scripts/himmelctl/test/_hermetic-home.sh"
unset HIMMEL_POLICY_FOLLOWS_HOME "HIMMEL_""LUNA_CONFIG_PATH"
preload="$repo/scripts/evidence/fixtures/fake-account-home.cjs"
fails=0
ok() { echo "ok - $1"; }
no() { echo "not ok - $1"; fails=$((fails + 1)); }

w="$(mktemp -d "${TMPDIR:?}/drv-iso.XXXXXX")" || exit 1 # prim-ok: one scratch directory, removed by the trap
trap 'rm -rf "$w"' EXIT
account="$w/account"
cfg="$account/.him""mel/config.json"
own="$w/own.json"
mkdir -p "${cfg%/*}" "$w/tmp" "$w/home" || exit 1
printf '{"bridge":{"enabled":true},"sentinel":"station"}\n' >"$cfg"
cp "$cfg" "$w/before"

export HOME="$w/home"
run() { NODE_OPTIONS="--require=$preload" FAKE_ACCOUNT_HOME="$account" TMPDIR="$w/tmp" "$@"; }

seen="$(run node -e 'process.stdout.write(require("os").userInfo().homedir)')"
[ "$seen" = "$account" ] || { echo "not ok - the fake account home is not active, driver not run"; exit 1; }
ok "control: node resolves the fake account home"

export OWN="$own"
run node -e 'const c = require("./scripts/himmelctl/lib/luna-config.js"); c.update((d) => ({ ...d, bridge: { enabled: false } }), { file: require("node:process").env.OWN });' >"$w/control.log" 2>&1
if [ -s "$own" ] && cmp -s "$cfg" "$w/before"; then ok "control: a writer that names its own file leaves the account's alone"; else
    no "control: a writer that names its own file leaves the account's alone"
    cat "$w/control.log"
fi

for id in 12668 6395; do
    cp "$w/before" "$cfg"
    run bash "scripts/evidence/drivers/himmel/$id.sh" >"$w/driver.log" 2>&1
    rc=$?
    if [ "$rc" -eq 0 ] && grep -q '^EVIDENCE-CLAIM holds' "$w/driver.log"; then ok "driver $id holds"; else
        no "driver $id holds (rc=$rc)"
        tail -20 "$w/driver.log"
    fi
    if cmp -s "$cfg" "$w/before"; then ok "driver $id left the account settings unchanged"; else no "driver $id wrote the account settings"; fi
done

printf '{"version":1,"overlays":{"lanes":{"gemini":"on"}},"sentinel":"station"}\n' >"$cfg" || exit 1
if HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LUNA_CONFIG_PATH="$cfg" run node scripts/himmelctl/bin.js config list lanes >"$w/list" &&
    grep -q 'unknown key: sentinel' "$w/list"; then
    ok "control: listing lanes exposes the account marker"
else
    no "control: the marker was not visible"
fi
if run bash scripts/evidence/drivers/himmel/12815.sh >"$w/driver.log" 2>&1 &&
    grep -q '^EVIDENCE-CLAIM holds' "$w/driver.log" && ! grep -q 'unknown key: sentinel' "$w/driver.log"; then
    ok "the lane list driver used its own settings"
else
    no "the lane list driver failed or exposed the account marker"
    tail -20 "$w/driver.log"
fi

mkdir -p "${cfg%/*}/state" || exit 1
printf 'not json\n' >"${cfg%/*}/state/lane-policy.json" || exit 1
if run node scripts/lanes/route.mjs ask --kind judge --no-lanes >"$w/route" 2>&1; then
    no "control: the router ignored the account's lane policy"
elif grep -q 'cannot read lane-policy' "$w/route"; then
    ok "control: the router reads the account's lane policy"
else
    no "control: the router failed for another reason"
    tail -5 "$w/route"
fi
for id in 11980 12680 12733 12815 12830 13048 14177; do
    if run bash "scripts/evidence/drivers/himmel/$id.sh" >"$w/driver.log" 2>&1 && grep -q '^EVIDENCE-CLAIM holds' "$w/driver.log"; then
        ok "driver $id does not read the account's lane policy"
    else
        no "driver $id read the account's lane policy"
        tail -5 "$w/driver.log"
    fi
done

[ "$fails" -eq 0 ]
