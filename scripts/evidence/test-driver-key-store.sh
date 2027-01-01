#!/usr/bin/env bash
# Promise: a driver that starts the config page never asks the key store, also when it is run directly.
# Layer: runs each driver that uses the config page's code with stand-in key-store tools first on PATH and a bus address that leads nowhere, and counts the calls.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
. "$REPO/scripts/lib/prim.sh" || exit 1
command -v bun >/dev/null 2>&1 || { echo "SKIP: no bun"; exit 0; }
[ "$(uname -s)" = Linux ] || { echo "SKIP: the stand-ins replace the Linux key-store tools"; exit 0; }
w="$(tmpdir)" || exit 1
trap 'rm -rf "$w"' EXIT

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

name_of() { local n="${1#"$HERE/drivers/"}"; n="${n#"$w/"}"; n="${n%.sh}"; printf '%s\n' "${n//\//-}"; }

run_counted() {
    local driver="$1" d="$w/$2"
    mkdir -p "$d/bin" "$d/home" "$d/tmp"
    : > "$d/calls"
    printf '#!/usr/bin/env bash\necho busctl >> "%s/calls"\necho "b false"\n' "$d" > "$d/bin/busctl"
    printf '#!/usr/bin/env bash\necho secret-tool >> "%s/calls"\nexit 1\n' "$d" > "$d/bin/secret-tool"
    chmod 755 "$d/bin/busctl" "$d/bin/secret-tool"
    (cd "$REPO" && env -i PATH="$d/bin:$PATH" HOME="$d/home" TMPDIR="$d/tmp" LANG=C.UTF-8 \
        DBUS_SESSION_BUS_ADDRESS="unix:path=$d/no-bus" EVIDENCE_REPO="$REPO" bash "$driver") > "$d/log" 2>&1
    echo "$?" > "$d/rc"
}

drivers="$(grep -rlE 'config-ui|startServer' "$HERE/drivers" | sort)"
if [ -z "$drivers" ]; then echo "FAIL: no driver uses the config page, so nothing was checked"; exit 1; fi
sed 's/NODE_ENV: "test", //' "$HERE/drivers/himmel/12654.sh" > "$w/without-setting.sh"

while IFS= read -r driver; do
    while [ "$(jobs -rp | wc -l)" -ge 4 ]; do sleep 0.2; done
    run_counted "$driver" "$(name_of "$driver")" &
done <<< "$drivers
$w/without-setting.sh"
wait

while IFS= read -r driver; do
    name="$(name_of "$driver")"
    calls="$(grep -c . "$w/$name/calls")"
    outcome="exit $(cat "$w/$name/rc"): $(awk '/^EVIDENCE-CLAIM/ { last = $0 } END { print last }' "$w/$name/log")"
    if [ "$outcome" != "exit 0: EVIDENCE-CLAIM holds" ]; then
        bad "$name does not hold, so its call count proves nothing: $outcome"
        grep -E -A6 '\(fail\)|^ *FAIL |^error|timed out' "$w/$name/log" | head -n 40 | sed 's/^/   | /'
    fi
    if [ "$calls" -eq 0 ]; then pass "$name asks the key store 0 times"; else bad "$name asks the key store $calls times"; fi
done <<< "$drivers"

calls="$(grep -c . "$w/without-setting/calls")"
if [ "$calls" -gt 0 ]; then pass "a driver without the setting is caught ($calls calls)"; else bad "a driver without the setting was counted as clean"; fi

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
