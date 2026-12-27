#!/usr/bin/env bash
# evidence: himmelctl uninstall no longer warns that wiring-pretooluse is left over when only the himmel checkout's own project hooks wire the guards; install --scope user --with-codex selects the codex lane with no terminal instead of exiting 2; himmelctl bridge disable undoes bridge enable (unit or LaunchAgent removed, bridge.enabled back to false) and a second disable changes nothing.
# verify: fix
# mutate: scripts/himmelctl/bin.js::cfg.doc.bridge.enabled = false;
# not-shown: macOS itself and its stock BSD tools (the launchd leg runs against a launchctl stub), a live systemd user manager or launchd, the real uninstall.sh teardown (a stub stands in) and linger, which bridge disable leaves alone (https://github.com/yotamleo-org/Himmel)
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
command -v node >/dev/null 2>&1 || fail "node is not on PATH"

w="$(mktemp -d "${TMPDIR:?}/ev-12668b.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"
repo="$PWD"
bin="$repo/scripts/himmelctl/bin.js"
[ -f "$bin" ] || fail "run this from the repo root"
fh="$w/fh"
cfg="$fh/.him""mel/config.json"
export HOME="$fh" "HIMMEL_""LUNA_CONFIG_PATH"="$cfg" HIMMEL_POLICY_FOLLOWS_HOME=1 \
    HIMMEL_CONFIG_DIR="${cfg%/*}" HIMMEL_CONFIG_AUDIT_DIR="$w/audit" HIMMEL_CONFIG_AUDIT_ENV_FILE="$w/no-audit-env"
stubs="$w/stubs"
mkdir -p "$fh/.claude" "$fh/.local/bin" "$fh/units" "$fh/agents" "$stubs" || fail "fixture folders"
printf '{}\n' >"$fh/.claude/settings.json"

scrub() { sed -e "s|$w|<rand>|g"; }
bad=""
check() {
    echo "$2 -> $1"
    [ "$1" = ok ] || bad="$bad [$2]"
}

echo "item 6: uninstall in the himmel checkout, user settings already empty (a stub stands in for uninstall.sh)"
printf '#!/bin/sh\nexit 0\n' >"$fh/stubbash"
chmod +x "$fh/stubbash"
out6="$(HOME="$fh" HIMMELCTL_BASH="$fh/stubbash" HIMMELCTL_CACHE_DIR="$fh/cache" \
    HIMMELCTL_BIN_DIR="$fh/.local/bin" node "$bin" uninstall --yes </dev/null 2>&1)"
rc6=$?
echo "rc=$rc6"
echo "$out6" | grep 'still present after uninstall' | scrub
if [ "$rc6" -ne 0 ] || ! echo "$out6" | grep -q -e 'derived:'; then
    check bad "uninstall ran to its end (rc=$rc6)"
elif echo "$out6" | grep -q 'still present after uninstall'; then
    check bad "uninstall reports leftover wiring"
else
    check ok "uninstall reports no leftover wiring"
fi

echo "item 7: install --scope user --with-codex, no terminal"
fix="$fh/fix"
mkdir -p "$fix/scripts/lanes" "$fix/scripts/machine-setup" || fail "install fixture"
cp "$repo/scripts/lanes/lanes.json" "$fix/scripts/lanes/lanes.json" || fail "lanes registry"
printf '{"plugins":[]}\n' >"$fix/scripts/machine-setup/full-plugin-enable.json"
printf '#!/bin/sh\nexit 0\n' >"$fix/scripts/adopt.sh"
chmod +x "$fix/scripts/adopt.sh"
out7="$(HOME="$fh" HIMMELCTL_CACHE_DIR="$fh/cache7" HIMMELCTL_INTERACTIVE=0 \
    HIMMELCTL_REPO_ROOT="$fix" HIMMEL_USER_SCOPE_INSTALL=1 node "$bin" install --dry-run --scope user --with-codex </dev/null 2>&1)"
rc7=$?
echo "rc=$rc7"
echo "$out7" | grep -e 'cannot be combined' -e 'lane codex' | head -3 | scrub
if [ "$rc7" -eq 0 ] && echo "$out7" | grep -q 'lane codex'; then check ok "the codex lane is selected"; else check bad "the codex lane is selected"; fi

echo "item 8: bridge enable, then bridge disable twice"
cat >"$stubs/systemctl" <<'STUB'
#!/bin/sh
echo "systemctl $*" >>"$STUB_LOG"
case "$2" in
    is-enabled) [ -f "$STUB_STATE" ] && exit 0; exit 1 ;;
    enable) : >"$STUB_STATE"; exit 0 ;;
    disable) case "$*" in *--now*) rm -f "$STUB_STATE" ;; esac; exit 0 ;;
esac
exit 0
STUB
cat >"$stubs/loginctl" <<'STUB'
#!/bin/sh
echo "loginctl $*" >>"$STUB_LOG"
case "$1" in show-user) echo Linger=yes ;; esac
exit 0
STUB
cat >"$stubs/launchctl" <<'STUB'
#!/bin/sh
echo "launchctl $*" >>"$STUB_LOG"
case "$1" in
    print) [ -f "$STUB_STATE" ] && exit 0; exit 113 ;;
    bootstrap) : >"$STUB_STATE"; exit 0 ;;
    bootout) rm -f "$STUB_STATE"; exit 0 ;;
esac
exit 0
STUB
chmod +x "$stubs/systemctl" "$stubs/loginctl" "$stubs/launchctl"

bridge() {
    local platform="$1"
    shift
    HOME="$fh" PATH="$stubs:$PATH" STUB_LOG="$fh/stub.log" STUB_STATE="$fh/loaded" HIMMELCTL_PLATFORM="$platform" \
        HIMMELCTL_SYSTEMD_USER_UNIT_DIR="$fh/units" HIMMELCTL_LAUNCH_AGENTS_DIR="$fh/agents" \
        node "$bin" bridge "$1" </dev/null 2>&1
}
flag() { node -e 'process.stdout.write(String(JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).bridge.enabled))' "$cfg" 2>/dev/null; }
sum() { cksum "$cfg" 2>/dev/null | cut -d' ' -f1; }

for leg in linux darwin; do
    if [ "$leg" = linux ]; then artefact="$fh/units"; else artefact="$fh/agents"; fi
    rm -f "$cfg" "$fh/loaded" "$fh/stub.log"
    bridge "$leg" enable >/dev/null
    if [ -n "$(ls -A "$artefact")" ] && [ -e "$fh/loaded" ] && [ "$(flag)" = true ]; then check ok "$leg: enable installed it and set the flag"; else check bad "$leg: enable installed it and set the flag"; fi
    d1="$(bridge "$leg" disable)"
    rc1=$?
    echo "$d1" | tail -1 | scrub
    if [ -z "$(ls -A "$artefact")" ] && [ ! -e "$fh/loaded" ] && [ "$(flag)" = false ]; then check ok "$leg: disable removed it, stopped the service and cleared the flag"; else check bad "$leg: disable removed it, stopped the service and cleared the flag"; fi
    before="$(sum)"
    bridge "$leg" disable >/dev/null
    rc2=$?
    if [ "$rc2" -eq 0 ] && [ "$(sum)" = "$before" ] && [ -z "$(ls -A "$artefact")" ]; then check ok "$leg: a second disable changes nothing"; else check bad "$leg: a second disable changes nothing"; fi
    [ "$rc1" -eq 0 ] || bad="$bad [$leg: first disable rc=$rc1]"
done

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
