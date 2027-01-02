#!/usr/bin/env bash
# test-t3.sh - T0 checks for the T3 harness: the macOS 2-VM cap, the canary-only .env, Arch-first VM choice, the frozen artifact schema and the inventory verdict. Touches no real VM.
# Usage: bash scripts/verify/test-t3.sh
# Exit: 0 all passed; 1 a check failed.
# shellcheck disable=SC2016
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "${TMPDIR:-$HOME/himmel_tmp}"
TMP="$(mktemp -d "${TMPDIR:-$HOME/himmel_tmp}/test-t3.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
export HIMMEL_VERIFY_HOME="$TMP/verify"
export HIMMEL_VM_MODE_CONFIG="$TMP/no-config.json"
export HIMMEL_VERIFY_VBOX=/bin/false HIMMEL_VERIFY_LEASE=/dev/null VBOXMANAGE_PATH=/bin/false HIMMEL_VM_AR_LOCK_DIR="$TMP"
FAILS=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; FAILS=$((FAILS + 1)); }
check() { if "${@:2}"; then ok "$1"; else bad "$1"; fi; }
refuses() { ! "$@" >/dev/null 2>&1; }

LIFE="$HERE/t3-lifecycle-vm.sh"
inlib() { bash -c '. "$1"; snippet="$2"; shift 2; eval "$snippet"' _ "$LIFE" "$@"; }

check "sourcing the lifecycle script runs nothing" test -z "$(inlib ':' 2>&1)"
mkdir -p "$TMP/home" "$TMP/old" "$TMP/vm/lib"
printf '. %q\nvm_legacy_tmp() { printf "%%s\\n" %q; }\n' "$HERE/../vm/lib/vm-clone.sh" "$TMP/old" > "$TMP/vm/lib/vm-clone.sh"
inslot() { HOME="$TMP/home" HIMMEL_VM_AR_LOCK_DIR="" VMS="$TMP/vm" OLD="$TMP/old" T2="$HERE/t2.sh" inlib '. "$T2"; VM_DIR="$VMS"; NEW="$HOME/.himmel/state/vm-locks"; '"$1"; } # read-sink-ok: sources t2.sh beside this suite
check "the clone-slot lock file comes from vm-clone.sh" test "$(inslot 'slot_lock_file himmel-vm-ar-1.lock')" = "$TMP/home/.himmel/state/vm-locks/himmel-vm-ar-1.lock"
if command -v flock >/dev/null 2>&1 && bash -c '[ "${BASH_VERSINFO[0]}" -ge 4 ]'; then
    for take in 'lx_slot_lock himmel-ar-1' 'lx_slot_lock_shared himmel-ar-1 -s'; do
        check "${take%% *} holds the slot in both places and frees both" inslot "$take"' || exit 1
            ! flock -n "$NEW/himmel-vm-ar-1.lock" true && ! flock -n "$OLD/himmel-vm-ar-1.lock" true || exit 1
            slot_close; flock -n "$NEW/himmel-vm-ar-1.lock" true && flock -n "$OLD/himmel-vm-ar-1.lock" true'
        check "${take%% *} is refused beside an old copy and gives the new half back" inslot 'exec {o}>"$OLD/himmel-vm-ar-1.lock"; flock -n "$o" || exit 1
            ! '"$take"' 2>/dev/null && [ -e "$NEW/himmel-vm-ar-1.lock" ] && flock -n "$NEW/himmel-vm-ar-1.lock" true'
    done
    check "two T2 jobs share both halves, and the first one out is not the last" inslot 'lx_slot_lock_shared himmel-ar-1 -s || exit 1
        ( SLOT_FD="" SLOT_OLD_FD=""; lx_slot_lock_shared himmel-ar-1 -s && ! slot_flock -n -x )'
else
    ok "SKIP: the slot rows need flock and bash 4"
fi

mkdir -p "$TMP/bin"
cat >"$TMP/bin/tart" <<'EOF'
#!/usr/bin/env bash
[ "$1" = list ] && cat "$TART_FIXTURE" # read-sink-ok: test stub reads suite-owned scratch fixture
EOF
cat >"$TMP/bin/VBoxManage" <<'EOF'
#!/usr/bin/env bash
case "$1" in
    list) printf '"ubuntu_new" {1}\n"himmel-ar-1" {2}\n"himmel-ar-2" {3}\n"himmel-ci-1" {4}\n' ;;
    showvminfo) if [ "$2" = himmel-ar-2 ]; then echo 'ostype="Arch Linux (64-bit)"'; else echo 'ostype="Ubuntu (64-bit)"'; fi ;;
    *) exit 1 ;;
esac
EOF
cat >"$TMP/bin/lease" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = status ]; then cat "$LEASE_FIXTURE"; fi # read-sink-ok: test stub reads suite-owned scratch fixture
EOF
chmod +x "$TMP/bin/tart" "$TMP/bin/VBoxManage" "$TMP/bin/lease"

echo '[{"Name":"a","State":"running"},{"Name":"b","State":"running"}]' >"$TMP/two.json"
echo '[{"Name":"a","State":"running"},{"Name":"b","State":"stopped"}]' >"$TMP/one.json"
guard() { HIMMEL_TART_BIN="$TMP/bin/tart" TART_FIXTURE="$1" HIMMEL_TART_MAX="${2:-}" inlib 'tart_guard' 2>/dev/null; }
check "tart guard refuses at 2 running macOS VMs" refuses guard "$TMP/two.json"
check "tart guard allows 1 running" guard "$TMP/one.json"
check "tart cap cannot be raised above 2" refuses guard "$TMP/two.json" 9
check "the Tart slot pool holds at most 2" inlib 'tart_slot_take && tart_slot_take && ! tart_slot_take 2>/dev/null'
check "a Tart slot whose holder died is reclaimed" inlib 'tart_slot_take && tart_slot_take'

cat >"$TMP/bin/tart-prune" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = list ]; then cat "$TART_FIXTURE"; fi # read-sink-ok: test stub reads suite-owned scratch fixture
if [ "$1" = delete ]; then echo "$2" >>"$TART_DELETED"; fi
EOF
chmod +x "$TMP/bin/tart-prune"
true &
DEADPID=$!
wait "$DEADPID"
sleep 60 &
LIVEPID=$!
true &
UNSUREPID=$!
wait "$UNSUREPID"
mkdir -p "$TMP/psbin"
cat >"$TMP/psbin/ps" <<'EOF'
#!/usr/bin/env bash
if [ "$2" = "$UNSURE_PID" ]; then echo "ps: cannot read the process table" >&2; exit 1; fi
exec /bin/ps "$@"
EOF
chmod +x "$TMP/psbin/ps"
SHA=0123456789ab
DEAD_CK="t3-run-$SHA-fresh-$DEADPID-installed"
DEAD_UP="t3-run-$SHA-upgrade-$DEADPID-upgraded"
LIVE_CK="t3-run-$SHA-fresh-$LIVEPID-installed"
RUN_CK="t3-run-$SHA-upgrade-$DEADPID-installed"
UNSURE_CK="t3-run-$SHA-fresh-$UNSUREPID-installed"
SMUGGLED_CK="t3-run-111111111111-fresh-$DEADPID-installed"
TRAILING_CK="t3-run-111111111111-upgrade-$DEADPID-upgraded"
printf '[{"Name":"%s","State":"stopped"},{"Name":"%s","State":"stopped"},{"Name":"%s","State":"stopped"},{"Name":"ubuntu_new","State":"stopped"},{"Name":"macos-golden","State":"stopped"},{"Name":"t3-run-notmine-%s","State":"stopped"},{"Name":"himmel-t3-%s","State":"stopped"},{"Name":"%s","State":"running"},{"Name":"%s","State":"stopped"},{"Name":"%s","State":"stopped"},{"Name":"%s","State":"stopped"}]\n' \
    "$DEAD_CK" "$DEAD_UP" "$LIVE_CK" "$DEADPID" "$DEADPID" "$RUN_CK" "$UNSURE_CK" "unrelated\n$SMUGGLED_CK" "$TRAILING_CK\n" >"$TMP/prune.json"
: >"$TMP/deleted.txt"
PATH="$TMP/psbin:$PATH" UNSURE_PID="$UNSUREPID" HIMMEL_TART_BIN="$TMP/bin/tart-prune" TART_FIXTURE="$TMP/prune.json" TART_DELETED="$TMP/deleted.txt" inlib 'be_acquire macos-tart' >/dev/null 2>&1
ACQRC=$?
check "macOS acquire succeeds after pruning" test "$ACQRC" = 0
check "macOS acquire deletes a dead-pid checkpoint clone" grep -qx "$DEAD_CK" "$TMP/deleted.txt"
check "macOS acquire deletes a dead-pid upgrade checkpoint clone" grep -qx "$DEAD_UP" "$TMP/deleted.txt"
check "macOS acquire keeps a live-pid checkpoint clone" refuses grep -qx "$LIVE_CK" "$TMP/deleted.txt"
check "macOS acquire keeps a running checkpoint clone whose pid is dead" refuses grep -qx "$RUN_CK" "$TMP/deleted.txt"
check "macOS acquire keeps a clone when the pid probe is inconclusive" refuses grep -qx "$UNSURE_CK" "$TMP/deleted.txt"
check "macOS acquire ignores a checkpoint name after a newline in a VM name" refuses grep -qx "$SMUGGLED_CK" "$TMP/deleted.txt"
check "macOS acquire ignores a VM name with a trailing newline" refuses grep -qx "$TRAILING_CK" "$TMP/deleted.txt"
check "macOS acquire never deletes non-checkpoint Tart VMs" test "$(wc -l <"$TMP/deleted.txt" | tr -d ' ')" = 2
kill "$LIVEPID" 2>/dev/null
wait "$LIVEPID" 2>/dev/null

CAN="$TMP/canary.env"
check "canary generator writes a canary file" bash "$LIFE" --gen-canary-env "$CAN"
check "every generated line is a canary" refuses grep -v 'CANARY-T3-' "$CAN"
printf 'JIRA_API_TOKEN=ATATT3xFfGF0realLookingTokenValue1234567890\n' >"$TMP/real.env"
check "canary check rejects a real-looking secret" inlib '! canary_env_check "$1"' "$TMP/real.env"
printf 'A=CANARY-T3-%024d\nB=plain\n' 0 >"$TMP/mixed.env"
check "canary check rejects a mixed file" inlib '! canary_env_check "$1"' "$TMP/mixed.env"

: >"$TMP/none"
echo "himmel-ar-2 owned lease x 3m" >"$TMP/ar2"
printf 'himmel-ar-2 owned lease x 3m\nhimmel-ar-1 owned lease y 1m\n' >"$TMP/both"
pick() { HIMMEL_VERIFY_VBOX="$TMP/bin/VBoxManage" HIMMEL_VERIFY_LEASE="$TMP/bin/lease" LEASE_FIXTURE="$1" bash "$LIFE" --pick-vm "${@:2}" 2>/dev/null; }
check "pick prefers the Arch VM" test "$(pick "$TMP/none")" = himmel-ar-2
check "pick falls back to Ubuntu when the Arch VM is leased" test "$(pick "$TMP/ar2")" = himmel-ar-1
check "pick fails when every pool VM is leased" refuses pick "$TMP/both"
check "pick refuses ubuntu_new" refuses pick "$TMP/none" --vm ubuntu_new
check "pick refuses a leased VM named with --vm" refuses pick "$TMP/ar2" --vm himmel-ar-2
POOL="$(HIMMEL_VERIFY_VBOX="$TMP/bin/VBoxManage" HIMMEL_VERIFY_LEASE="$TMP/bin/lease" LEASE_FIXTURE="$TMP/none" inlib 'free_candidates' | tr '\n' ' ')"
check "the pool never lists himmel-ci or ubuntu_new" test "$POOL" = "himmel-ar-2 himmel-ar-1 "

AUTH_OUT="$(HIMMEL_VM_AR_SNAPSHOT=suite-ready-v4-auth-20261208 inlib 'BE=linux-arch; VM=x; lx_bring_up' 2>&1)"
check "a base snapshot named -auth- is refused" grep -q 'refusing base snapshot' <<<"$AUTH_OUT"
VAN_OUT="$(HIMMEL_VERIFY_VANILLA_SNAPSHOT=suite-ready-v4-auth-20261208 inlib 'BE=linux-arch; VM=x; lx_bring_up' 2>&1)"
check "a vanilla snapshot named -auth- is refused" grep -q 'refusing base snapshot' <<<"$VAN_OUT"
check "an upgrade from the head itself is a setup failure" inlib 't3_run_head "$REPO_ROOT" abc abc upgrade 2>/dev/null; [ $? -eq 4 ]'
check "a failed adopter seed is a setup failure, not a verdict" inlib '
    VERIFY_HOME="$1"; BE=linux-arch; seed_adopter() { false; }
    run_path fresh abc abc x y >/dev/null 2>&1; [ $? -eq 4 ]' "$TMP/setup"
check "a macOS artifact never overwrites t3.json" test "$(inlib 'BE=macos-tart; art_suffix')" = -macos-tart
check "mac leftovers scan runs under bash, not the guest zsh" inlib 'vmux() { case "$1" in "bash -c "*) return 0;; *) return 1;; esac; }; mac_leftovers'
mac_restart() {
    inlib '
        BE=macos-tart; VM=mac; N="$1"; LOGINS="$2"; : >"$N"
        tart_guard() { :; }; sleep() { :; }
        tart_bin() { if [ "$1" = ip ]; then echo 192.0.2.7; fi; }
        vmux() { case "$1" in *shutdown*) return 0 ;; esac; echo try >>"$N"; [ "$(wc -l <"$N")" -ge "$LOGINS" ]; }
        checkpoint t3-run-x installed' "$TMP/logins" "$1" 2>"$TMP/login.err"
}
mac_halt() {
    inlib '
        BE=macos-tart; VM=mac; O="$1"; HALTS="$2"; : >"$O"
        /bin/sleep 300 & TART_RUN=$!
        guest=$TART_RUN; trap "kill $guest 2>/dev/null" EXIT
        tart_guard() { :; }; say() { echo "$*" >>"$O"; }
        tart_bin() {
            case "$1" in
                ip) echo 192.0.2.7 ;;
                stop) if kill -0 "$guest" 2>/dev/null; then echo "cut off"; else echo "stopped after the guest"; fi >>"$O"; kill "$guest" 2>/dev/null ;;
                clone) echo clone >>"$O" ;;
            esac
        }
        vmux() { case "$1:$HALTS" in *shutdown*:yes) kill "$guest" ;; esac; }
        HIMMEL_TART_HALT_TIMEOUT="$3" checkpoint t3-run-x installed' "$TMP/halt" "$1" "$2"
}
check "a Mac checkpoint lets the guest write everything before the machine stops" mac_halt yes 60
check "the machine was stopped after the guest" grep -qx "stopped after the guest" "$TMP/halt"
check "a Mac that does not end by itself fails the checkpoint" refuses mac_halt no 0
check "and is not copied" refuses grep -qx clone "$TMP/halt"
check "a Mac checkpoint goes on only after the machine lets us log in" mac_restart 3
check "it asked until the login worked" test "$(wc -l <"$TMP/logins")" -eq 3
check "a Mac that never lets us log in fails the checkpoint" refuses env HIMMEL_TART_BOOT_TIMEOUT=0 bash -c "$(declare -f inlib mac_restart); LIFE=$(printf %q "$LIFE") TMP=$(printf %q "$TMP"); mac_restart 999"
check "and says why" grep -q 'lets nobody log in' "$TMP/login.err"
if command -v jq >/dev/null 2>&1; then
    adopter() { HOME="$TMP/adopter" inlib '
        vexec() { bash -c "$1"; }
        BE=linux-arch
        inventory() { :; }
        inv_offenders() { :; }
    '"$1"; }
    check "the adopter starts with a Claude config" adopter 'seed_adopter && [ -f "$HOME/.claude.json" ]'
    echo '{"projects":{}}' >"$TMP/adopter/.claude.json"
    check "seeding keeps an existing Claude config" adopter 'seed_adopter && grep -q projects "$HOME/.claude.json"'
    echo '{"projects":{},"tipsHistory":{}}' >"$TMP/adopter/.claude.json"
    jq '.cleanupPeriodDays = 180' "$TMP/adopter/.claude/settings.json" >"$TMP/adopter/installed.json"
    mv "$TMP/adopter/installed.json" "$TMP/adopter/.claude/settings.json"
    check "the uninstall verdict allows Claude to update its config" adopter 'o="$(verdict unused)" && [ -z "$o" ]'
    rm "$TMP/adopter/.claude.json"
    check "the uninstall verdict reports a deleted Claude config" adopter 'o="$(verdict unused)" && grep -qF ".claude.json" <<<"$o"'
    mkdir -p "$TMP/sk/.claude" "$TMP/sk/.t3-harness" "$TMP/oldhead/scripts/install" "$TMP/nowriter/scripts/install"
    echo '{"items":[]}' >"$TMP/oldhead/scripts/install/manifest.json"
    jq -c . "$HERE/../install/manifest.json" >"$TMP/nowriter/scripts/install/manifest.json"
    echo '{"env":{"A":"1"}}' >"$TMP/sk/.t3-harness/seed-settings.json"
    echo '{"cleanupPeriodDays":180,"env":{"A":"1"},"enabledPlugins":{},"extraKnownMarketplaces":{}}' >"$TMP/sk/.claude/settings.json"
    check "settings compare ignores empty claude-CLI containers" env HOME="$TMP/sk" bash -c '. "$1"; vexec() { bash -c "$1"; }; seed_settings_kept' _ "$LIFE"
    echo '{"env":{"A":"1"}}' >"$TMP/sk/.claude/settings.json"
    check "settings compare flags a session history period that the uninstall removed" refuses env HOME="$TMP/sk" bash -c '. "$1"; vexec() { bash -c "$1"; }; seed_settings_kept' _ "$LIFE"
    check "settings compare expects no number from a head whose install list does not name it" env HOME="$TMP/sk" bash -c '. "$1"; vexec() { bash -c "$1"; }; KEPT="$(kept_after "$2")"; seed_settings_kept' _ "$LIFE" "$TMP/oldhead"
    check "an install list that cannot be read is a setup failure" inlib '
        VERIFY_HOME="$1"; HOME="$1/home"; mkdir -p "$HOME/himmel_tmp"; BE=macos-tart; seed_adopter() { :; }; stage_tree() { echo staged >"$VERIFY_HOME/staged"; false; }
        o="$(run_path fresh abc abc "$1/no-tree" y 2>&1)"; [ $? -eq 4 ] && grep -q "cannot read the install list" <<<"$o" && [ ! -e "$VERIFY_HOME/staged" ]' "$TMP/setup"
    check "a head that lists the number and lost its writer is still expected to leave it" test "$(inlib 'kept_after "$1"' "$TMP/nowriter")" = '{cleanupPeriodDays: 180}'
    echo '{"cleanupPeriodDays":180,"env":{"A":"1"},"enabledPlugins":{"x@y":true}}' >"$TMP/sk/.claude/settings.json"
    check "settings compare still flags a leftover plugin entry" refuses env HOME="$TMP/sk" bash -c '. "$1"; vexec() { bash -c "$1"; }; seed_settings_kept' _ "$LIFE"
    rm "$TMP/sk/.claude/settings.json" "$TMP/sk/.t3-harness/seed-settings.json"
    check "settings compare fails when neither settings file is readable" refuses env HOME="$TMP/sk" bash -c '. "$1"; vexec() { bash -c "$1"; }; seed_settings_kept' _ "$LIFE"
fi
if command -v zsh >/dev/null 2>&1; then
    mkdir -p "$TMP/zhome"
    check "mac leftovers scan survives zero glob matches under zsh" test -z "$(HOME="$TMP/zhome" inlib 'PATH=/usr/bin:/bin; vmux() { zsh -c "$1"; }; mac_leftovers' 2>&1)"
fi

SCHEMA='["base","check_blob","check_path","class","cost_usd","creds","deterministic","distro","ended","harness_blob","head","image_or_snapshot_id","merge_base","net","observable_base","observable_head","rc_base","rc_head","schema","started","tier"]'
check "t3.json has exactly the frozen v1 keys" inlib '
    VERIFY_HOME="$1"; BE=linux-arch; VM=himmel-ar-1; OS_ID=ubuntu; OS_VER=24.04
    h="$(git -C "$REPO_ROOT" rev-parse HEAD)"
    write_artifact "$REPO_ROOT" "$h" "$h" "$h" 2026-01-01T00:00:00Z 0 obs "" "" || exit 1
    [ "$(jq -c keys "$1/$h/t3.json")" = "$2" ] && [ "$(jq -r ".schema,.tier,.creds" "$1/$h/t3.json" | tr "\n" " ")" = "1 T3 canary " ]' "$TMP/schema" "$SCHEMA"
check "a non-Arch guest is noted arch-unavailable" test "$(inlib 'BE=linux-arch; OS_ID=ubuntu; arch_note')" = arch-unavailable
check "an Arch guest carries no arch note" test -z "$(inlib 'BE=linux-arch; OS_ID=arch; arch_note')"

INV="$TMP/inv"
mkdir -p "$INV/inv-vanilla" "$INV/inv-uninstalled"
for d in vanilla uninstalled; do
    printf 'd\t755\t0\t/home/h\t\nf\t644\t1\t/home/h/.profile\t\n' >"$INV/inv-$d/home.meta"
    printf 'abc  /home/h/.profile\n' >"$INV/inv-$d/home.sha"
    : >"$INV/inv-$d/etc.sha"
    : >"$INV/inv-$d/sys.meta"
    : >"$INV/inv-$d/tmp.meta"
    printf '## dpkg\nbash 5.2-1\n' >"$INV/inv-$d/pkgs.txt"
done
check "inventory verdict: uninstalled equal to vanilla has no offenders" inlib 'o="$(inv_offenders "$1")" && [ -z "$o" ]' "$INV"
printf 'f\t644\t1\t/home/h/.claude/himmel/state.json\t\n' >>"$INV/inv-uninstalled/home.meta"
check "inventory verdict: a leftover file is an offender" inlib 'grep -q "himmel/state.json" <<<"$(inv_offenders "$1")"' "$INV"
check "inventory verdict: a broken allowlist regex is a setup failure" inlib 'INV_ALLOW="("; inv_offenders "$1" >/dev/null 2>&1; [ $? -eq 4 ]' "$INV"
check "inventory verdict: the allowlist hides a known cache" inlib 'INV_ALLOW="/\.claude/himmel/"; o="$(inv_offenders "$1")" && [ -z "$o" ]' "$INV"
{
    printf 'd\t755\t0\t/home/h\t\nf\t644\t1\t/home/h/.profile\t\n'
    for p in .claude.json .claude.json.lock .claude/backups/.claude.json.backup.1 .claude/plugins/installed_plugins.json .claude/plugins/known_marketplaces.json .npm/_update-notifier-last-checked .cache/qmd/index.sqlite .config/qmd/index.yml .himmel/session-runs.jsonl .himmel/state/doctor-cadence/last.tsv .himmel/stop-queue/queue.jsonl .himmel/qmd-fork/dist/cli/qmd.js; do
        printf 'f\t644\t1\t/home/h/%s\t\n' "$p"
    done
    for p in .config/systemd/user .local/bin .bun/install/global/node_modules/@tobilu .himmel/qmd-fork .himmel/qmd-fork/dist/cli; do printf 'd\t755\t0\t/home/h/%s\t\n' "$p"; done
    printf 'l\t777\t0\t/home/h/.bun/install/global/node_modules/@tobilu/qmd\t/home/h/.himmel/qmd-fork\n'
} >"$INV/inv-uninstalled/home.meta"
printf 'd\t755\t0\t/tmp/bunx-1000-node-gyp@latest\t\nd\t755\t0\t/tmp/claude-1000\t\n' >"$INV/inv-uninstalled/tmp.meta"
printf '  kept: /home/h/.himmel/qmd-fork (not confirmed). To remove the search tool yourself, delete this folder.\n' >"$TMP/uninstall.log"
check "inventory verdict: the kept and non-himmel host files are allowed by default" inlib 'o="$(inv_offenders "$1" "$2")" && [ -z "$o" ]' "$INV" "$TMP/uninstall.log"
check "inventory verdict: a leftover qmd checkout the uninstall named passes" inlib '! grep -q -F qmd-fork <<<"$(inv_offenders "$1" "$2")"' "$INV" "$TMP/uninstall.log"
printf '  kept: /home/h/.himmel/qmd-fork/.himmel-build-ok (already-absent)\n' >"$TMP/uninstall-silent.log"
check "inventory verdict: a leftover qmd checkout the uninstall did not name fails" inlib 'grep -q -F -x /home/h/.himmel/qmd-fork <<<"$(inv_offenders "$1" "$2")"' "$INV" "$TMP/uninstall-silent.log"
check "inventory verdict: the qmd link of a checkout the uninstall did not name fails" inlib 'grep -q -F -x /home/h/.bun/install/global/node_modules/@tobilu/qmd <<<"$(inv_offenders "$1" "$2")"' "$INV" "$TMP/uninstall-silent.log"
cp -R "$INV" "$TMP/inv-stale"
sed 's|/home/h/\.himmel/qmd-fork$|/home/h/elsewhere|' "$INV/inv-uninstalled/home.meta" >"$TMP/inv-stale/inv-uninstalled/home.meta"
check "inventory verdict: a qmd link to somewhere else fails beside a named checkout" inlib 'grep -q -F -x /home/h/.bun/install/global/node_modules/@tobilu/qmd <<<"$(inv_offenders "$1" "$2")"' "$TMP/inv-stale" "$TMP/uninstall.log"
sed 's|/home/h/\.himmel/qmd-fork$|/home/h/.himmel/qmd-fork/../elsewhere|' "$INV/inv-uninstalled/home.meta" >"$TMP/inv-stale/inv-uninstalled/home.meta"
check "inventory verdict: a qmd link that climbs out of the checkout fails" inlib 'grep -q -F -x /home/h/.bun/install/global/node_modules/@tobilu/qmd <<<"$(inv_offenders "$1" "$2")"' "$TMP/inv-stale" "$TMP/uninstall.log"
for bad in .local/bin/himmelctl .local/bin/himmel .local/bin/himmelctl.js .local/bin/qmd .config/systemd/user/qmd-daemon.service .config/systemd/user/default.target.wants/qmd-daemon.service .himmel/qmd-fork-other .himmel/provenance.jsonl .claude/himmel/state.json .himmel/state/qmd-daemon.env; do
    printf 'f\t644\t1\t/home/h/%s\t\n' "$bad" >>"$INV/inv-uninstalled/home.meta"
    check "inventory verdict: a leftover $bad still fails by default" inlib 'grep -q -F -- "$2" <<<"$(inv_offenders "$1")"' "$INV" "/home/h/$bad"
done
printf 'd\t755\t0\t/tmp/himmel-leftover\t\n' >>"$INV/inv-uninstalled/tmp.meta"
TP="/t""mp"
check "inventory verdict: a leftover temp path of himmel's is an offender, bun and Claude scratch is not" inlib 'o="$(inv_offenders "$1")"; grep -q -F "$2" <<<"$o" && ! grep -q -E "bunx|claude-1000" <<<"$o"' "$INV" "$TP/himmel-leftover"
printf 'd\t755\t0\t/tmp/claude-1000/himmel-leftover\t\nd\t755\t0\t/tmp/bunx-1000-node-gyp@latest/himmel-leftover\t\nd\t755\t0\t/tmp/bunx-1000-node-gyp@latest/node_modules/abbrev\t\n' >>"$INV/inv-uninstalled/tmp.meta"
check "inventory verdict: a himmel leftover under the claude-1000 scratch dir is an offender" inlib 'grep -q -F "$2" <<<"$(inv_offenders "$1")"' "$INV" "$TP/claude-1000/himmel-leftover"
check "inventory verdict: a himmel leftover directly under the bunx node-gyp dir is an offender" inlib 'grep -q -F "$2" <<<"$(inv_offenders "$1")"' "$INV" "$TP/bunx-1000-node-gyp@latest/himmel-leftover"
printf 'f\t644\t1\t/tmp/bunx-1000-node-gyp@latest/bun.lock.himmel-leftover\t\nf\t644\t1\t/tmp/bunx-1000-node-gyp@latest/package.json.himmel-leftover\t\n' >>"$INV/inv-uninstalled/tmp.meta"
check "inventory verdict: a himmel file named like bun.lock with a suffix is an offender" inlib 'grep -q -F bun.lock.himmel-leftover <<<"$(inv_offenders "$1")"' "$INV"
check "inventory verdict: a himmel file named like package.json with a suffix is an offender" inlib 'grep -q -F package.json.himmel-leftover <<<"$(inv_offenders "$1")"' "$INV"
check "inventory verdict: the bunx node_modules tree stays allowed" inlib 'o="$(inv_offenders "$1" "$2")" && ! grep -q -F node_modules <<<"$o"' "$INV" "$TMP/uninstall.log"
check "inventory verdict: an allowlist that reads as a grep option does not hide offenders" inlib 'INV_ALLOW="-e.*"; o="$(inv_offenders "$1")"; grep -q -F "$2" <<<"$o"' "$INV" "$TP/himmel-leftover"

printf 'd\t755\t0\t%s/himmel'"'"'s-residue\t\n' "$TP" >>"$INV/inv-uninstalled/tmp.meta"
check "inventory verdict: a temp path with an apostrophe is an offender" inlib 'grep -q -F -- "$2" <<<"$(inv_offenders "$1")"' "$INV" "$TP/himmel's-residue"

INV3="$TMP/inv3"
mk_inv3() {
    rm -rf "$INV3"
    mkdir -p "$INV3/inv-vanilla" "$INV3/inv-uninstalled"
    local d
    for d in vanilla uninstalled; do
        printf 'd\t755\t0\t/home/h\t\nf\t644\t1\t/home/h/.profile\t\n' >"$INV3/inv-$d/home.meta"
        printf 'abc  /home/h/.profile\n' >"$INV3/inv-$d/home.sha"
        : >"$INV3/inv-$d/etc.sha"
        : >"$INV3/inv-$d/sys.meta"
        : >"$INV3/inv-$d/tmp.meta"
        printf '## dpkg\nbash 5.2-1\n' >"$INV3/inv-$d/pkgs.txt"
    done
}
mk_inv3
printf 'd\t755\t0\t/home/h/.local/bin\t\n' >>"$INV3/inv-uninstalled/home.meta"
check "inventory verdict: a directory at a directory-only allowlisted path is allowed" inlib 'o="$(inv_offenders "$1")" && [ -z "$o" ]' "$INV3"
check "inventory verdict: a strict HIMMEL_T3_INV_ALLOW override reports that directory too" env HIMMEL_T3_INV_ALLOW='^$' bash -c '. "$1"; grep -q -F -- "$3" <<<"$(inv_offenders "$2")"' _ "$LIFE" "$INV3" "/home/h/.local/bin"
check "inventory verdict: an empty HIMMEL_T3_INV_ALLOW override reports that directory too" env HIMMEL_T3_INV_ALLOW='' bash -c '. "$1"; grep -q -F -- "$3" <<<"$(inv_offenders "$2")"' _ "$LIFE" "$INV3" "/home/h/.local/bin"
mk_inv3
printf '%s\n' 'd	755	0	/home/h/.cache	' 'd	755	0	/home/h/.cache/uv	' 'f	644	1	/home/h/.cache/uv/CACHEDIR.TAG	' 'd	755	0	/home/h/.local/share	' \
    'd	755	0	/home/h/.local/share/uv	' 'f	644	1	/home/h/.local/share/uv/tools/pre-commit/uv-receipt.toml	' 'l	777	9	/home/h/.local/bin/pre-commit	/home/h/.local/share/uv/tools/pre-commit/bin/pre-commit' >>"$INV3/inv-uninstalled/home.meta"
check "inventory verdict: what uv keeps after the uninstall is allowed" inlib 'o="$(inv_offenders "$1")" && [ -z "$o" ]' "$INV3"
printf '%s\n' 'd	700	0	/home/h/.cache/crontab	' 'f	600	1	/home/h/.cache/crontab/crontab.bak	' >>"$INV3/inv-uninstalled/home.meta"
check "inventory verdict: the copy crontab keeps of its last table is allowed" inlib 'o="$(inv_offenders "$1")" && [ -z "$o" ]' "$INV3"
printf 'f\t600\t0\t/var/spool/cron/h\t\n' >>"$INV3/inv-uninstalled/sys.meta"
check "inventory verdict: an empty crontab is allowed" inlib 'o="$(inv_offenders "$1")" && [ -z "$o" ]' "$INV3"
printf 'f\t600\t40\t/var/spool/cron/h\t\n' >"$INV3/inv-uninstalled/sys.meta"
check "inventory verdict: a crontab with a job in it is an offender" inlib 'grep -q -F /var/spool/cron/h <<<"$(inv_offenders "$1")"' "$INV3"
: >"$INV3/inv-uninstalled/sys.meta"
printf 'f\t644\t1\t/home/h/.local/share/himmel-planted\t\n' >>"$INV3/inv-uninstalled/home.meta"
check "inventory verdict: a file of ours beside the uv files is still an offender" inlib '[ "$(inv_offenders "$1")" = /home/h/.local/share/himmel-planted ]' "$INV3"
mk_inv3
printf 'f\t644\t1\t/home/h/.local/bin\t\n' >>"$INV3/inv-uninstalled/home.meta"
check "inventory verdict: a regular file at a directory-only allowlisted path is an offender" inlib 'grep -q -F -- "$2" <<<"$(inv_offenders "$1")"' "$INV3" "/home/h/.local/bin"
mk_inv3
printf 'l\t777\t1\t/home/h/.local/bin\t/elsewhere\n' >>"$INV3/inv-uninstalled/home.meta"
check "inventory verdict: a symlink at a directory-only allowlisted path is an offender" inlib 'grep -q -F -- "$2" <<<"$(inv_offenders "$1")"' "$INV3" "/home/h/.local/bin"
mk_inv3
printf 'd\t755\t0\t/home/h/.local/bin\t\n' >>"$INV3/inv-vanilla/home.meta"
printf 'l\t777\t1\t/home/h/.local/bin\t/elsewhere\n' >>"$INV3/inv-uninstalled/home.meta"
check "inventory verdict: a directory-only allowlisted path replaced by a symlink is an offender" inlib 'grep -q -F -- "$2" <<<"$(inv_offenders "$1")"' "$INV3" "/home/h/.local/bin"
mk_inv3
printf 'f\t644\t1\t/home/h/.local/bin himmel-residue\t\n' >>"$INV3/inv-uninstalled/home.meta"
check "inventory verdict: a file with a space in its name keeps the whole name and is an offender" inlib 'grep -q -F -- "$2" <<<"$(inv_offenders "$1")"' "$INV3" "/home/h/.local/bin himmel-residue"
mk_inv3
for d in vanilla uninstalled; do printf 'd\t755\t0\t/home/h/.local/bin\t\n' >>"$INV3/inv-$d/home.meta"; done
printf 'd\t755\t0\t/home/h/.local/bin: himmel-residue\t\n' >>"$INV3/inv-vanilla/home.meta"
printf 'd\t700\t0\t/home/h/.local/bin: himmel-residue\t\n' >>"$INV3/inv-uninstalled/home.meta"
check "inventory verdict: a changed path that extends an allowed directory's name after a colon is an offender, whole" inlib 'grep -q -F -- "$2" <<<"$(inv_offenders "$1")"' "$INV3" "/home/h/.local/bin: himmel-residue"
mk_inv3
printf 'f\t644\t1\t/home/h/.npm/_update-notifier-last-checked\xe2\x80\xa8###residue\t\n' >>"$INV3/inv-uninstalled/home.meta"
check "inventory verdict: a file name holding a Unicode line separator stays one offender, whole" inlib 'grep -q -F -- "$2" <<<"$(inv_offenders "$1")"' "$INV3" $'/home/h/.npm/_update-notifier-last-checked\xe2\x80\xa8###residue'
mk_inv3
printf '\\abc  /home/h/.npm/_update-notifier-last-checked\\r\n' >"$INV3/inv-vanilla/home.sha"
printf '\\def  /home/h/.npm/_update-notifier-last-checked\\r\n' >"$INV3/inv-uninstalled/home.sha"
check "inventory verdict: a changed file whose name ends in a carriage return stays an offender, whole" inlib 'grep -q -F -- "$2" <<<"$(inv_offenders "$1")"' "$INV3" $'/home/h/.npm/_update-notifier-last-checked\r'
check "inventory verdict: an unparseable invdiff line is a setup failure, not a clean pass" bash -c 'printf "%s\n" "== tmp.meta: added=[broken removed=[] meta-changed=[]" | python3 -I "$1/t3-inv-offenders.py" "$2" "" "" >/dev/null 2>&1; [ $? -eq 4 ]' _ "$HERE" "$INV3"

mk_inv3
printf 'extra-tool 1.0\nrtk 0.43.0\n' >>"$INV3/inv-uninstalled/pkgs.txt"
check "inventory verdict: an extra package is named as a package, the updater's own is not" inlib 'o="$(inv_offenders "$1")"; grep -q -x "package added: extra-tool 1.0" <<<"$o" && ! grep -q rtk <<<"$o"' "$INV3"

mk_inv3
for p in .cache/pre-commit .codex .codex/.tmp .codex/skills .codex/skills/.system .local/state/gh .npm .npm/_logs; do
    printf 'd\t755\t0\t/home/h/%s\t\n' "$p" >>"$INV3/inv-uninstalled/home.meta"
done
for p in .cache/pre-commit/db.db .codex/installation_id .codex/logs_2.sqlite-wal .codex/.tmp/plugins.sync.lock .codex/skills/.system/imagegen/SKILL.md .codex/tmp/arg0-x .local/state/gh/device-id; do
    printf 'f\t644\t1\t/home/h/%s\t\n' "$p" >>"$INV3/inv-uninstalled/home.meta"
done
session=claude-1001/-home-h-himmel/00c680ee-9e2f-46d4-b850-536e6b8f0292
for p in claude-1001/-home-h-himmel "$session" "$session/started"; do
    printf 'd\t700\t0\t/t''mp/%s\t\n' "$p" >>"$INV3/inv-uninstalled/tmp.meta"
done
for p in claude-host-1001 claude-host-1001/command-ca-0a1b.d claude-host-1001/command-ca-0a1b.d/002c0b4f.0 claude-host-1001/command-ca-0a1b.pem claude-host-1001/command-git-0a1b.gitconfig; do
    printf 'f\t644\t1\t/t''mp/%s\t\n' "$p" >>"$INV3/inv-uninstalled/tmp.meta"
done
printf 'abc  /etc/cups/subscriptions.conf\n' >"$INV3/inv-vanilla/etc.sha"
printf 'def  /etc/cups/subscriptions.conf\nabc  /etc/cups/subscriptions.conf.O\n' >"$INV3/inv-uninstalled/etc.sha"
check "inventory verdict: what other programs write during the run is allowed" inlib 'o="$(inv_offenders "$1")" && [ -z "$o" ]' "$INV3"
planted=(.codex/config.toml .codex/hooks.json .codex/skills/himmel-planted .cache/pre-commit/himmel-planted .local/state/gh/himmel-planted .npm/himmel-planted)
for p in "${planted[@]}"; do printf 'f\t644\t1\t/home/h/%s\t\n' "$p" >>"$INV3/inv-uninstalled/home.meta"; done
planted_tmp=(claude-host-1001/himmel-planted claude-1001/-home-h-himmel/himmel-planted "$session/himmel-planted" "$session/started/himmel-planted")
for p in "${planted_tmp[@]}"; do printf 'f\t644\t1\t/t''mp/%s\t\n' "$p" >>"$INV3/inv-uninstalled/tmp.meta"; done
printf 'abc  /etc/himmel-planted\n' >>"$INV3/inv-uninstalled/etc.sha"
for p in "${planted[@]/#//home/h/}" "${planted_tmp[@]/#/$TP/}" /etc/himmel-planted; do
    check "inventory verdict: a planted $p is reported beside the allowed paths" inlib 'grep -q -F -- "$2" <<<"$(inv_offenders "$1")"' "$INV3" "$p"
done
check "inventory verdict: an emptied /etc allow list allows no /etc path" inlib 'INV_ALLOW_ETC=(); INV_ALLOW="$(inv_allow_default)"; o="$(inv_offenders "$1")"; grep -q -F /etc/himmel-planted <<<"$o" && grep -q -F /etc/cups/subscriptions.conf <<<"$o"' "$INV3"
for p in claude-1001/-home-h-himmel "$session" "$session/started"; do
    for kind in f l; do
        mk_inv3
        printf '%s\t700\t0\t/t''mp/%s\t\n' "$kind" "$p" >>"$INV3/inv-uninstalled/tmp.meta"
        check "inventory verdict: a $kind entry named like the session folder $p is an offender" inlib 'grep -q -F -x -- "$2" <<<"$(inv_offenders "$1")"' "$INV3" "$TP/$p"
    done
done

mk_inv3
printf 'abc  /etc/cups/subscriptions.conf\n' >"$INV3/inv-vanilla/etc.sha"
check "inventory verdict: a removed /etc path is reported even when its name is allowed" inlib 'grep -q -F /etc/cups/subscriptions.conf <<<"$(inv_offenders "$1")"' "$INV3"
check "inventory verdict: an /etc name with a final newline is not the allowed name" bash -c '. "$1"; o="$(printf "%s\n" "$3" | python3 -I "$2/t3-inv-offenders.py" "$4" "$INV_ALLOW" "")" && grep -q -F subscriptions.conf <<<"$o"' _ "$LIFE" "$HERE" "== /etc: added=['/etc/cups/subscriptions.conf\\n'] removed=[] changed=[]" "$INV3"

DRY="$(bash "$LIFE" --dry-run 2>&1)"
check "dry run prints both chains" grep -q "upgrade: vanilla" <<<"$DRY"
check "dry run names the inventory verdict" grep -q "uninstalled == vanilla" <<<"$DRY"

if [ "$FAILS" -eq 0 ]; then echo "all passed"; else echo "$FAILS failed"; fi
[ "$FAILS" -eq 0 ]
