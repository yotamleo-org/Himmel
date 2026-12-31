#!/usr/bin/env bash
# feature: install
# evidence: uninstall unloads the recorded Telegram LaunchAgent and removes its plist, but keeps user entries
# verify: fix
# mutate: scripts/uninstall.sh::&& ledger_teardown_bridge_agent
# not-shown: native launchd on macOS, the fixture substitutes launchctl and never starts a bridge
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD"
. scripts/lib/prim.sh || fail "missing scratch helper"
[ -n "${TMPDIR:-}" ] || fail "no scratch root"
w=$(tmpdir) || fail "cannot create scratch directory"
trap 'rm -rf -- "$w"' EXIT
w=$(cd -P "$w" && pwd) || fail "scratch path"
mkdir -p "$w/bin" "$w/user/project" || fail "fixture directories"
cd "$w/user/project" || fail "fixture project"
label=$(env -i HOME="$w/user" PATH="$PATH" node -p 'require(process.argv[1]).LAUNCHD_LABEL' "$src/scripts/himmelctl/lib/bridge-persistence.js") || fail "job label"
plist="$w/user/Library/LaunchAgents/$label.plist"
cat > "$w/bin/launchctl" <<'STUB'
#!/bin/sh
case "$1" in
    print) test -f "$HOME/loaded" || exit 113 ;;
    bootstrap) test "$3" = "$PLIST" && test -f "$3" && touch "$HOME/loaded" ;;
    bootout)
        echo "$2" >> "$HOME/calls"
        test "$2" = "gui/$(id -u)/$LABEL" && test -f "$PLIST" || exit 5
        test ! -f "$HOME/refuse" || exit 5
        rm -f "$HOME/loaded" ;;
    *) exit 1 ;;
esac
STUB
printf '#!/bin/sh\nexit 0\n' > "$w/bin/plutil"
chmod +x "$w/bin/launchctl" "$w/bin/plutil" || fail "fixture commands"
fixture() {
    env -i HOME="$w/user" TMPDIR="$w" PATH="$w/bin:$PATH" PLIST="$plist" LABEL="$label" \
        HIMMELCTL_PLATFORM=darwin HIMMEL_PROVENANCE_DIR="$w/user/prov" HIMMEL_LUNA_CONFIG_PATH="$w/user/config.json" "$@"
}
install_agent() {
    fixture node "$src/scripts/himmelctl/bin.js" bridge enable > "$w/enable" || fail "bridge enable: $(tail -1 "$w/enable")"
    [ -f "$plist" ] && [ -f "$w/user/loaded" ] || fail "fixture agent missing"
}
uninstall() {
    fixture bash "$src/scripts/uninstall.sh" --yes --skip-tasks --skip-plugins --skip-hooks --skip-settings "$@" > "$w/out" 2>&1 || {
        tail -5 "$w/out"
        return 1
    }
}

install_agent
uninstall --dry-run || fail "dry run"
[ -f "$plist" ] && [ ! -e "$w/user/calls" ] || fail "preview changed the agent"
uninstall || fail "uninstall"
[ ! -e "$plist" ] && [ ! -e "$w/user/loaded" ] || fail "recorded agent survived uninstall"
echo "1. Uninstall unloaded the job before removing its file."

echo personal > "$plist"
rm -f "$w/user/calls"
mv "$w/user/prov" "$w/first-install" || fail "isolate the first install"
uninstall || fail "personal entry"
grep -Fq "kept $plist" "$w/out" && grep -qx personal "$plist" && [ ! -e "$w/user/calls" ] || fail "personal entry not kept and named"
install_agent
touch "$w/user/refuse"
if uninstall >/dev/null; then fail "bootout failure went unreported"; fi
grep -Fq "could not unload" "$w/out" || fail "wrong failure"
[ -f "$plist" ] && [ -f "$w/user/loaded" ] || fail "lost file on failed bootout"
rm "$w/user/refuse"
uninstall || fail "retry"
grep -qx personal "$plist" && [ ! -e "$w/user/loaded" ] || fail "original not restored"
echo "2. A failed bootout kept the file. Retry restored the personal entry."

install_agent
echo changed > "$plist"
rm -f "$w/user/calls"
uninstall || fail "edited entry"
grep -Fq "kept $plist" "$w/out" && grep -qx changed "$plist" && [ ! -e "$w/user/calls" ] || fail "edited entry not kept and named"
echo "3. Uninstall left the edited entry alone."
echo "EVIDENCE-CLAIM holds"
