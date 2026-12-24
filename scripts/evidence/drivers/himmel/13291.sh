#!/usr/bin/env bash
# verify: fix
# mutate: scripts/evidence/secret-scan.mjs::if (l === KEY_STORE_OFF) return
# tools: bun
# evidence: a driver that starts the config page (Bun, https://bun.com/docs/api/http) makes no key-store call when it is run directly, counted with a stand-in tool, and the driver scan accepts the one line that turns the key store off and still refuses another value of that setting
# not-shown: the real key store of a station (https://specifications.freedesktop.org/secret-service/), the drivers other than 12654 and 12764, which scripts/evidence/test-driver-key-store.sh runs, and macOS
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
w="$(mktemp -d "${TMPDIR:?}/ev-13291.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

setting="$(grep -oE "HIMMEL_SECRETS_[A-Z]+ = 'off'" scripts/lib/resolve-secrets.mjs | sed 's/ = .*//' | head -n 1)"
[ -n "$setting" ] || fail "no setting turns the key store off"

echo "1. scan a driver that turns the key store off, and one that turns it on"
scan() {
    printf '%s\n' '# evidence: the claim' '# not-shown: a path' "export $setting=$1" 'unset LANGUAGE' > "$w/$1.sh"
    node scripts/evidence/secret-scan.mjs --driver "$w/$1.sh" > "$w/$1.out" 2>&1
    local rc=$?
    echo "   value $1: exit $rc"
    return "$rc"
}
scan off || fail "the scan refuses the line that turns the key store off"
scan on && fail "the scan accepts a line that turns the key store on"
grep -q "^driver-secret-path .*:3$" "$w/on.out" || fail "the scan refuses the line for another reason"

echo "2. run drivers directly, with a stand-in key-store tool that counts its calls"
mkdir -p "$w/bin" "$w/home"
printf '#!/usr/bin/env bash\necho call >> "%s/calls"\necho "b false"\n' "$w" > "$w/bin/busctl"
chmod 755 "$w/bin/busctl"
for name in 12654 12764; do
    : > "$w/calls"
    env -i PATH="$w/bin:$PATH" HOME="$w/home" TMPDIR="$TMPDIR" LANG=C.UTF-8 DBUS_SESSION_BUS_ADDRESS="unix:path=$w/no-bus" \
        bash "scripts/evidence/drivers/himmel/$name.sh" > "$w/$name.out" 2>&1 || fail "driver $name does not hold"
    calls="$(wc -l < "$w/calls" | tr -d ' ')"
    echo "   driver $name: $calls key-store calls"
    [ "$calls" -eq 0 ] || fail "driver $name asks the key store"
done
echo "EVIDENCE-CLAIM holds"
