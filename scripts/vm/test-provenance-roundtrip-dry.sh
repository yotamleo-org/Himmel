#!/usr/bin/env bash
# test-provenance-roundtrip-dry.sh — hermetic coverage for provenance-roundtrip.sh with a fake VBoxManage, venv python and ssh.
# Platform guard (linux-only): a bash harness driving FAKE VBoxManage/ssh. Usage: bash scripts/vm/test-provenance-roundtrip-dry.sh
# No pipefail: every assert is `producer | grep -q`, and an early grep exit would SIGPIPE the producer.
set -u

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/vm/provenance-roundtrip.sh"
SEED="$REPO_ROOT/scripts/vm/lib/seed-provenance.sh"
[ -f "$SCRIPT" ] || { echo "FAIL: $SCRIPT not found" >&2; exit 1; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/test-rt-dry.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT

FAILED=0
pass() { echo "PASS $1"; }
fail_case() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

FAKEBIN="$WORK/bin"
mkdir -p "$FAKEBIN"

cat >"$FAKEBIN/VBoxManage" <<'EOF'
#!/usr/bin/env bash
printf 'VBOX %s\n' "$*" >> "$FAKE_LOG"
if [ "${1:-}" = list ]; then printf '"ubuntu_new" {u0}\n"himmel-ar-1" {u1}\n"himmel-ar-2" {u2}\n'; fi
exit 0
EOF

cat >"$FAKEBIN/fakepy" <<'EOF'
#!/usr/bin/env bash
code="$3"
case "$code" in *'json.load(open(sys.argv[1]))'*) exec python3 -I -c "$code" "${@:4}" ;; esac
shift 4
verb=$(printf '%s\n' "$code" | grep -o 'vbox\.[a-z_]*' | tail -n1)
printf 'PY %s %s\n' "$verb" "$*" >> "$FAKE_LOG"
case "$verb" in
  vbox.get_forwards) echo 2299 ;;
  vbox.wait_for_ssh) echo True ;;
esac
exit 0
EOF

cat >"$FAKEBIN/ssh" <<'EOF'
#!/usr/bin/env bash
for last in "$@"; do :; done
printf 'SSH %s\n' "$last" >> "$FAKE_LOG"
printf '%s ' "${@:1:$#-1}" >>"$FAKE_LOG.argv"
if [ -n "${FAKE_FAIL_MATCH:-}" ] && [[ "$last" == *"$FAKE_FAIL_MATCH"* ]]; then exit 7; fi
case "$last" in
  'command -v rsync'*) exit 1 ;;
  *'-xf -'|'cat > '*) cat >/dev/null ;;
  *assert-provenance.sh*) cat "$FAKE_ASSERT" ;;
  *'bin.js uninstall'*|*'.local/bin/himmelctl uninstall'*)
    case "${FAKE_UNINSTALL:-ok}" in
      halt) echo '[uninstall-log] Halted at: [7/8] Claude marketplaces: uninstall-plugins.sh reported failures'; exit 2 ;;
      rc3) echo '[uninstall-log] boom'; exit 3 ;;
      early) echo '[uninstall-log] Halted at: [3/8] Claude settings: jq failed'; exit 2 ;;
      mkt) echo '[uninstall-log]   marketplace remove: rt-dir-marketplace' ;;
    esac ;;
  *'find '*'.himmel -mindepth 1'*)
    case "${FAKE_HIMMEL_CONTENTS:-config}" in
      config) echo "/home/testuser/.himmel/config.json" ;;
      empty) : ;;
      extra) printf '%s\n' \
        "/home/testuser/.himmel/config.json" \
        "/home/testuser/.himmel/uninstall" \
        "/home/testuser/.himmel/uninstall/bundle.json" ;;
    esac ;;
esac
exit 0
EOF

cat >"$FAKEBIN/docker" <<'EOF'
#!/usr/bin/env bash
tag=$(basename "$0" | tr '[:lower:]' '[:upper:]')
printf '%s %s\n' "$tag" "$*" >> "$FAKE_LOG"
case "${1:-}" in
  info)
    [ "$tag" != DOCKER ] || [ -z "${FAKE_DOCKER_ONLY_FAIL:-}" ] || exit 1
    [ -z "${FAKE_RUNTIME_NO_INFO:-}" ] || exit 1
    exit 0 ;;
  run) echo "${FAKE_CONTAINER_ID:-fakecontainer}"; exit 0 ;;
  cp) exit 0 ;;
  stop) exit 0 ;;
  exec)
    if [[ "$*" == *aur-setup.sh* ]]; then exit 0; fi
    for last in "$@"; do :; done
    if [ -n "${FAKE_FAIL_MATCH:-}" ] && [[ "$last" == *"$FAKE_FAIL_MATCH"* ]]; then exit 7; fi
    case "$last" in
      *'-xf -'|'cat > '*) cat >/dev/null ;;
      *assert-provenance.sh*) cat "$FAKE_ASSERT" ;;
      *'/usr/bin/himmelctl uninstall'*)
        case "${FAKE_UNINSTALL:-ok}" in
          halt) echo '[uninstall-log] Halted at: [7/8] Claude marketplaces: uninstall-plugins.sh reported failures'; exit 2 ;;
          rc3) echo '[uninstall-log] boom'; exit 3 ;;
          early) echo '[uninstall-log] Halted at: [3/8] Claude settings: jq failed'; exit 2 ;;
        esac ;;
      *'[ -e /opt/himmel ]'*) echo gone; echo gone ;;
    esac
    exit 0 ;;
esac
exit 0
EOF
cp "$FAKEBIN/docker" "$FAKEBIN/podman"
chmod +x "$FAKEBIN/VBoxManage" "$FAKEBIN/fakepy" "$FAKEBIN/ssh" "$FAKEBIN/docker" "$FAKEBIN/podman"

BOTH="$WORK/assert-both"
cat >"$BOTH" <<'EOF'
CHECK semantic too-much FAIL context7-enabled — enabledPlugins["context7@claude-plugins-official"] is absent
CHECK semantic too-little FAIL hud-allow-extra-cmd-removed — env.CLAUDE_HUD_ALLOW_EXTRA_CMD still set
CHECK removal too-little PASS no-launcher — ~/.local/bin/himmelctl absent
EOF
ONLY_MUCH="$WORK/assert-much"
grep -v 'too-little FAIL' "$BOTH" >"$ONLY_MUCH"
ONLY_LITTLE="$WORK/assert-little"
grep -v 'too-much FAIL' "$BOTH" >"$ONLY_LITTLE"
ALL_PASS="$WORK/assert-pass"
grep 'PASS' "$BOTH" >"$ALL_PASS"
NO_CHECKS="$WORK/assert-none"
echo "assert-provenance.sh: nothing to report" >"$NO_CHECKS"

N=0
run_rt() {
    local fixture="$1"; shift
    N=$((N + 1))
    LOG="$WORK/log-$N"; : >"$LOG"
    OUT=$(PATH="$FAKEBIN:$PATH" FAKE_LOG="$LOG" FAKE_ASSERT="$fixture" \
        VBOXMANAGE_PATH="$FAKEBIN/VBoxManage" HIMMEL_VM_PYTHON="$FAKEBIN/fakepy" \
        HIMMEL_VM_AR_GUEST_USER="${RT_GUEST_USER-testuser}" HIMMEL_VM_AR_RAM_MB=1 \
        HIMMEL_VM_AR_LOCK_DIR="$WORK/slots-$N" HIMMEL_VM_LOCK_DIR="$WORK/vmlock-$N" \
        HIMMEL_VM_AR_SSH_KEY="$WORK/nokey" \
        bash "$SCRIPT" "$@" 2>&1)
    RC=$?
}
dump() { printf '%s\n' "$OUT" | sed 's/^/    /'; sed 's/^/    log: /' "$LOG"; }

ssh_order() {
    grep '^SSH ' "$1" | while IFS= read -r l; do
        case "$l" in
            *'tar -C /tmp/rt-src'*) echo stage ;;
            *'sha256sum -c himmel-'*) echo tarball-extract ;;
            *seed-provenance.sh*) echo seed ;;
            *'inventory.sh A'*) echo invA ;;
            *'bin.js install'*'--scope project'*) echo install-project ;;
            *'bin.js install'*'--scope user'*) echo install-user ;;
            *'inventory.sh B'*) echo invB ;;
            'SSH rm -rf /tmp/rt-src') echo clone-gone-rm ;;
            *'statusline-probe.txt'*) echo statusline-probe ;;
            *'bin.js uninstall'*|*'.local/bin/himmelctl uninstall'*) echo uninstall ;;
            *'inventory.sh C'*) echo invC ;;
            *assert-provenance.sh*) echo assert ;;
        esac
    done | tr '\n' ' '
}

container_order() {
    grep -E '^(DOCKER|PODMAN) exec' "$1" | while IFS= read -r l; do
        case "$l" in
            *seed-provenance.sh*) echo seed ;;
            *'inventory.sh A'*) echo invA ;;
            *'himmelctl install'*'--scope project'*) echo install-project ;;
            *'himmelctl install'*'--scope user'*) echo install-user ;;
            *'inventory.sh B'*) echo invB ;;
            *'/usr/bin/himmelctl uninstall'*) echo uninstall ;;
            *'inventory.sh C'*) echo invC ;;
            *assert-provenance.sh*) echo assert ;;
            *'pacman -R'*) echo pacman-remove ;;
        esac
    done | tr '\n' ' '
}

run_rt "$BOTH" f73a62f1 --expect-red
want='stage seed invA install-project install-user invB uninstall invC assert '
got=$(ssh_order "$LOG")
if [ "$got" = "$want" ]; then pass "D1 guest step order: $got"; else fail_case "D1 step order: got '$got' want '$want'"; dump; fi
if [ "$RC" -eq 0 ] && grep -q '^RED complete: too-much=1 too-little=1' <<<"$OUT"; then
    pass "D1b --expect-red with both directions exits 0 with RED complete"
else
    fail_case "D1b both directions: rc=$RC"; dump
fi

envline='env -i HOME=/home/testuser PATH=/home/testuser/.local/bin:/usr/local/bin:/usr/bin:/bin HIMMELCTL_CACHE_DIR=/home/testuser/.claude/himmel'  # leak-allow: home-path fixture guest user testuser, not a real home
if grep -qxF "[env] $envline" <<<"$OUT" \
   && [ "$(grep '^SSH ' "$LOG" | grep -c "bin.js install" )" -eq 2 ] \
   && [ "$(grep '^SSH ' "$LOG" | grep "bin.js install" | sed 's/ HIMMEL_USER_SCOPE_INSTALL=1 node / node /' | grep -cF "$envline node ")" -eq 2 ] \
   && grep '^SSH ' "$LOG" | grep 'bin.js uninstall' | grep -qF "$envline node "; then
    pass "D2 printed [env] line equals the env -i passed to both installs and the uninstall"
else
    fail_case "D2 printed env vs passed env"; dump
fi

run_rt "$ONLY_MUCH" f73a62f1 --expect-red
if [ "$RC" -ne 0 ] && grep -qxF 'RED incomplete: too-little direction missing' <<<"$OUT"; then
    pass "D3 --expect-red with only too-much exits $RC: RED incomplete: too-little direction missing"
else
    fail_case "D3 only too-much: rc=$RC"; dump
fi

run_rt "$ONLY_LITTLE" f73a62f1 --expect-red
if [ "$RC" -ne 0 ] && grep -qxF 'RED incomplete: too-much direction missing' <<<"$OUT"; then
    pass "D4 --expect-red with only too-little exits $RC: RED incomplete: too-much direction missing"
else
    fail_case "D4 only too-little: rc=$RC"; dump
fi

run_rt "$ALL_PASS" f73a62f1
r_pass=$RC
run_rt "$BOTH" f73a62f1
r_fail=$RC
run_rt "$ALL_PASS" f73a62f1 --expect-red
r_red_green=$RC
if [ "$r_pass" -eq 0 ] && [ "$r_fail" -eq 1 ] && [ "$r_red_green" -eq 1 ]; then
    pass "D5 normal verdict: all-PASS=0, FAIL=1; --expect-red on a green run=1"
else
    fail_case "D5 normal verdict: all-pass=$r_pass fail=$r_fail red-on-green=$r_red_green"; dump
fi

SNAP_FAIL="$WORK/assert-snap-fail"
{ cat "$ALL_PASS"; echo 'CHECK ledger ledger FAIL ledger-snap-adopter-scripts — missing or wrong snapshot for: ~/proj/scripts/w.sh(snap too-large)'; } >"$SNAP_FAIL"
SNAP_SKIP="$WORK/assert-snap-skip"
{ cat "$ALL_PASS"; echo 'CHECK precondition precondition SKIP ledger-snap-hud-config — no class=code file row for hud-config in the ledger'; } >"$SNAP_SKIP"
run_rt "$SNAP_FAIL" f73a62f1
r_snap_fail=$RC; snap_fail_out=$OUT
run_rt "$SNAP_FAIL" f73a62f1 --expect-red
r_snap_red=$RC
run_rt "$SNAP_SKIP" f73a62f1
r_snap_skip=$RC
if [ "$r_snap_fail" -eq 1 ] && grep -q 'ledger=1 ' <<<"$snap_fail_out" && grep -q 'RESULT: FAIL' <<<"$snap_fail_out" \
   && [ "$r_snap_red" -eq 1 ] && [ "$r_snap_skip" -eq 0 ]; then
    pass "D5b a ledger-snap FAIL fails the run as a ledger check (not a RED direction); a SKIP does not"
else
    fail_case "D5b ledger-snap verdict: fail=$r_snap_fail red=$r_snap_red skip=$r_snap_skip"; printf '%s\n' "$snap_fail_out" | sed 's/^/    /'
fi

run_rt "$NO_CHECKS" f73a62f1 --expect-red
if [ "$RC" -eq 2 ]; then pass "D6 zero CHECK lines exits 2"; else fail_case "D6 zero checks: rc=$RC"; dump; fi

run_rt "$BOTH" f73a62f1 --expect-red --purge-state
un=$(grep '^SSH ' "$LOG" | grep 'bin.js uninstall')
if [[ "$un" == *'bin.js uninstall --yes --purge-state'* ]] \
   && ! grep -q 'HIMMEL_UNINSTALL_REAL_HOME' "$LOG"; then
    pass "D7 uninstall runs 'himmelctl uninstall --yes --purge-state'; HIMMEL_UNINSTALL_REAL_HOME not sent on this run"
else
    fail_case "D7 uninstall step: '$un'"; dump
fi

run_rt "$BOTH" f73a62f1 --expect-red --purge-state --keep-backups
pin=HIMMEL_UNINSTALL_REAL_HOME
kb=$(grep '^SSH ' "$LOG" | grep 'uninstall.sh' | grep -e '--keep-backups')
other=$(grep '^SSH ' "$LOG" | grep -v -e '--keep-backups' | grep -c "$pin")
if [[ "$kb" == *"$pin=1"* ]] && [ "$other" -eq 0 ]; then
    pass "D7f the real-home pin rides only on the --keep-backups guest command"
else
    fail_case "D7f real-home pin: kb='$kb' other-lines=$other"; dump
fi

run_rt "$BOTH" f73a62f1 --expect-red
un=$(grep '^SSH ' "$LOG" | grep 'bin.js uninstall')
if [[ "$un" == *'bin.js uninstall --yes'* ]] && [[ "$un" != *purge-state* ]] \
   && grep -qF 'RED complete: too-much=1 too-little=1 variant=(profile=core uninstall=plain)' <<<"$OUT" \
   && grep -qF '[summary] variant=(profile=core uninstall=plain)' <<<"$OUT" \
   && grep -qF '[witness] (profile=core uninstall=plain) context7-enabled FAIL pre-halt (predicted)' <<<"$OUT"; then
    pass "D7b plain variant: 'uninstall --yes' without --purge-state; directions tagged uninstall=plain"
else
    fail_case "D7b plain variant: '$un'"; dump
fi
run_rt "$BOTH" f73a62f1 --expect-red --purge-state --profile all
if grep -qF 'variant=(profile=all uninstall=purge-state)' <<<"$OUT"; then
    pass "D7c purge variant under --profile all is tagged profile=all uninstall=purge-state"
else
    fail_case "D7c purge variant tag"; dump
fi
# shellcheck disable=SC2016 # $v is jq's
ov='jq --arg v /home/testuser/luna '"'"'.vault = {mode: "default-template", path: $v} | .cadences = {pipeline: "armed", qmd: "armed"}'"'"
if [ "$(grep '^SSH ' "$LOG" | grep -c "adopter-project.install-profile.json >/tmp/rt-work/profile-all-project.json")" -eq 1 ] \
   && [ "$(grep '^SSH ' "$LOG" | grep -c "adopter-user.install-profile.json >/tmp/rt-work/profile-all-user.json")" -eq 1 ] \
   && grep '^SSH ' "$LOG" | grep 'profile-all-user.json' | grep -qF "$ov" \
   && grep -qF "[overlay] $ov" <<<"$OUT" \
   && grep '^SSH ' "$LOG" | grep -qF 'bin.js install --from-profile /tmp/rt-work/profile-all-user.json --scope user' \
   && grep '^SSH ' "$LOG" | grep 'bin.js install --from-profile' | grep -qF -- 'profile-all-user.json --scope user --without-search' \
   && ! grep '^SSH ' "$LOG" | grep 'bin.js install' | grep -qE -- '--profile |--yes'; then
    pass "D7d --profile all: guest derives adopter-<scope> + printed overlay, installs --from-profile it"
else
    fail_case "D7d profile-all install argv"; dump
fi
run_rt "$BOTH" f73a62f1 --expect-red
if grep '^SSH ' "$LOG" | grep -qF 'bin.js install --scope project --without-search >' \
   && ! grep -q 'profile-all' "$LOG"; then
    pass "D7e core: 'install --scope <s>', no derived profile"
else
    fail_case "D7e core install argv"; dump
fi

FIX="$WORK/d8-repo"
mkdir -p "$FIX/scripts" "$WORK/d8-home"
cat >"$FIX/scripts/uninstall.sh" <<'EOF'
#!/usr/bin/env bash
printf 'argv=%s\n' "$*" >> "$D8_LOG"
exit 0
EOF
D8_LOG="$WORK/d8.log"; : >"$D8_LOG"
if command -v node >/dev/null 2>&1; then
    HOME="$WORK/d8-home" HIMMELCTL_REPO_ROOT="$FIX" D8_LOG="$D8_LOG" \
        node "$REPO_ROOT/scripts/himmelctl/bin.js" uninstall --yes --purge-state </dev/null >/dev/null 2>&1
    d8_yes=$?
    d8_first=$(cat "$D8_LOG")
    HOME="$WORK/d8-home" HIMMELCTL_REPO_ROOT="$FIX" D8_LOG="$D8_LOG" \
        node "$REPO_ROOT/scripts/himmelctl/bin.js" uninstall --purge-state </dev/null >/dev/null 2>&1
    d8_noyes=$?
    if [ "$d8_yes" -eq 0 ] && [ "$d8_first" = 'argv=--yes --purge-state' ] \
       && [ "$d8_noyes" -eq 2 ] && [ "$(cat "$D8_LOG")" = "$d8_first" ]; then
        pass "D8 himmelctl uninstall --yes --purge-state reaches uninstall.sh as '--yes --purge-state'; without --yes: rc 2, uninstall.sh not run"
    else
        fail_case "D8 pass-through: yes-rc=$d8_yes argv='$d8_first' noyes-rc=$d8_noyes log=$(cat "$D8_LOG")"
    fi
else
    echo "SKIP D8: node not on PATH"
fi

LOG="$WORK/log-d9"; : >"$LOG"
OUT=$(env -u VBOXMANAGE_PATH -u HIMMEL_VM_AR_LIVE PATH="$FAKEBIN:$PATH" FAKE_LOG="$LOG" \
    HIMMEL_VM_PYTHON="$FAKEBIN/fakepy" HIMMEL_VM_AR_LOCK_DIR="$WORK/slots-d9" \
    HIMMEL_VM_LOCK_DIR="$WORK/vmlock-d9" bash "$SCRIPT" f73a62f1 --expect-red 2>&1)
RC=$?
if [ "$RC" -ne 0 ] && [ ! -s "$LOG" ]; then
    pass "D9 unset VBOXMANAGE_PATH refuses (rc=$RC) with zero VBoxManage/ssh calls"
else
    fail_case "D9 guard: rc=$RC"; dump
fi

run_rt "$BOTH" f73a62f1 --expect-red
cleanup_order=$(grep -E '^PY vbox\.(power_off|restore_snapshot)' "$LOG" | awk '{print $2}' | tr '\n' ' ')
lockdir="$WORK/vmlock-$N"
if [ "$cleanup_order" = 'vbox.restore_snapshot vbox.power_off vbox.restore_snapshot ' ] \
   && grep -q '^\[cleanup\] himmel-ar-1 powered off, restored to suite-ready-v4, vm-lock released' <<<"$OUT"; then
    pass "D10 cleanup: power_off then restore_snapshot, lock released"
else
    fail_case "D10 cleanup order: '$cleanup_order'"; dump
fi
if OUT=$(HIMMEL_VM_LOCK_DIR="$lockdir" bash -c '. "$1"; vm_lock_acquire himmel-ar-1' _ "$REPO_ROOT/scripts/vm/vm-lock.sh" 2>&1); then
    pass "D10b the vm-lock on himmel-ar-1 is free after the run"; else fail_case "D10b lock still held: $OUT"; fi

run_rt "$BOTH" no-such-ref-acme-3332 --expect-red
if [ "$RC" -eq 2 ] && [ ! -s "$LOG" ]; then pass "D11 bad ref exits 2 before touching VBoxManage"; else fail_case "D11 bad ref: rc=$RC"; dump; fi

run_rt "$BOTH" f73a62f1 --profile bogus
r1=$RC
run_rt "$BOTH"
r2=$RC
if [ "$r1" -eq 2 ] && [ "$r2" -eq 2 ]; then pass "D11b bad --profile / missing ref exit 2"; else fail_case "D11b usage: profile=$r1 noref=$r2"; fi

FAKE_FAIL_MATCH='--scope user' run_rt "$BOTH" f73a62f1 --expect-red
got=$(ssh_order "$LOG")
if [ "$RC" -eq 2 ] && [ "$got" = 'stage seed invA install-project install-user ' ] \
   && grep -q '^PY vbox.power_off' "$LOG" \
   && grep -q 'step install-user failed' <<<"$OUT"; then
    pass "D12 failed install-user step: rc 2, stops there, cleanup powered off"
else
    fail_case "D12 failed step: rc=$RC order='$got'"; dump
fi

SH="$WORK/d13-home"; mkdir -p "$SH"
out=$(env -u HIMMEL_RT_GUEST HOME="$SH" bash "$SEED" 2>&1); r_noflag=$?
mkdir -p "$SH/.claude"; echo '# mine' >"$SH/.claude/CLAUDE.md"
out2=$(HIMMEL_RT_GUEST=1 HOME="$SH" bash "$SEED" 2>&1); r_exists=$?
if [ "$r_noflag" -eq 2 ] && [ "$r_exists" -eq 2 ] && [ "$(ls -A "$SH")" = .claude ] \
   && [ "$(ls -A "$SH/.claude")" = CLAUDE.md ] && [[ "$out2" == *'.claude/CLAUDE.md'* ]]; then
    pass "D13 seed refuses without HIMMEL_RT_GUEST=1 and over an existing target, writing nothing"
else
    fail_case "D13 seed refusals: noflag=$r_noflag exists=$r_exists out='$out' out2='$out2' ls=$(ls -A "$SH")"
fi

POST="$WORK/assert-post"
cat >"$POST" <<'EOF'
CHECK semantic too-much FAIL context7-enabled — enabledPlugins["context7@claude-plugins-official"] is absent
CHECK removal too-little FAIL claude-himmel-dir-removed — ~/.claude/himmel present
CHECK residue too-little FAIL left:~/.local/bin/himmelctl — 1 path(s) left behind
EOF
FAKE_UNINSTALL=halt run_rt "$POST" f73a62f1 --expect-red
if [ "$RC" -eq 1 ] && grep -qxF 'uninstall-exit rc=2 halted-at=[7/8]' <<<"$OUT" \
   && grep '^SSH ' "$LOG" | grep -q 'inventory.sh C' \
   && grep -qxF '[halt] post-halt too-little claude-himmel-dir-removed' <<<"$OUT" \
   && grep -qxF '[halt] post-halt too-little left:~/.local/bin/himmelctl' <<<"$OUT" \
   && grep -qxF 'RED incomplete: too-little direction missing' <<<"$OUT"; then
    pass "D14 halt at [7/8]: rc line printed, inventory C taken, [8/8]/launcher witnesses post-halt, RED incomplete"
else
    fail_case "D14 halted uninstall rc=$RC"; dump
fi
cat "$BOTH" "$POST" >"$WORK/assert-both-post"
FAKE_UNINSTALL=halt run_rt "$WORK/assert-both-post" f73a62f1 --expect-red
if [ "$RC" -eq 0 ] && grep -qF 'RED complete: too-much=2 too-little=1 ' <<<"$OUT" \
   && grep -qF 'hud-allow-extra-cmd-removed FAIL pre-halt (predicted)' <<<"$OUT"; then
    pass "D14b halt: a pre-halt too-little witness still completes the RED"
else
    fail_case "D14b halt with a pre-halt witness rc=$RC"; dump
fi
run_rt "$POST" f73a62f1 --expect-red
if [ "$RC" -eq 0 ] && grep -qxF 'uninstall-exit rc=0 halted-at=none' <<<"$OUT" \
   && ! grep -q '^\[halt\]' <<<"$OUT" \
   && grep -qF 'RED complete: too-much=1 too-little=2 ' <<<"$OUT"; then
    pass "D14c no halt: the same witnesses are all pre-halt"
else
    fail_case "D14c no halt rc=$RC"; dump
fi
FAKE_UNINSTALL=rc3 run_rt "$BOTH" f73a62f1 --expect-red
if [ "$RC" -eq 2 ] && grep -qF "step uninstall failed (rc=3) with no 'Halted at:' line" <<<"$OUT" \
   && ! grep '^SSH ' "$LOG" | grep -q 'inventory.sh C'; then
    pass "D14d a failed uninstall with no halt line is a harness failure (rc 2)"
else
    fail_case "D14d unexplained uninstall failure rc=$RC"; dump
fi
FAKE_UNINSTALL=early run_rt "$BOTH" f73a62f1 --expect-red
if [ "$RC" -eq 2 ] && grep -qF 'uninstall halted at [3/8]; the pre/post-halt owner map only resolves' <<<"$OUT" \
   && ! grep '^SSH ' "$LOG" | grep -q 'inventory.sh C'; then
    pass "D14f a halt before [7/8] is refused (rc 2): the owner map cannot attribute it"
else
    fail_case "D14f early halt rc=$RC"; dump
fi
run_rt "$BOTH" f73a62f1 --expect-red --profile all
if ! grep -q 'UNOBSERVABLE' <<<"$OUT" && ! grep -q '^install-exit ' <<<"$OUT"; then
    pass "D14e --profile all: no UNOBSERVABLE witness, no tolerated install exit"
else
    fail_case "D14e cadence witness"; dump
fi
FAKE_FAIL_MATCH='bin.js install' run_rt "$BOTH" f73a62f1 --expect-red --profile all
if [ "$RC" -eq 2 ] && grep -qF 'step install-project failed (rc=7)' <<<"$OUT" \
   && ! grep '^SSH ' "$LOG" | grep -q 'inventory.sh C'; then
    pass "D14g --profile all: a failed install ends the run (rc 2) before inventory C"
else
    fail_case "D14g all-profile install failure rc=$RC"; dump
fi
FAKE_FAIL_MATCH='bin.js install' run_rt "$BOTH" f73a62f1 --expect-red
if [ "$RC" -eq 2 ] && grep -qF 'step install-project failed (rc=7)' <<<"$OUT"; then
    pass "D14h --profile core: a failed install still ends the run (rc 2)"
else
    fail_case "D14h core install failure rc=$RC"; dump
fi

for prof in core all; do
    run_rt "$BOTH" f73a62f1 --expect-red --profile "$prof"
    if grep '^SSH ' "$LOG" | grep 'seed-provenance.sh' | grep -qF "HIMMEL_RT_GUEST=1 RT_PROFILE=$prof RT_QMD=0 bash /tmp/rt-work/seed-provenance.sh"; then
        pass "D15 seed step carries RT_PROFILE=$prof"
    else
        fail_case "D15 seed step under $prof"; dump
    fi
done
if grep '^SSH ' "$LOG" | grep 'inventory.sh B' | grep -qF 'crontab -l >/tmp/rt-work/crontab-B.txt'; then
    pass "D15b inventory B step captures crontab -l to crontab-B.txt"
else
    fail_case "D15b crontab capture"; dump
fi


run_rt "$ALL_PASS" f73a62f1 --clone-gone
want='stage seed invA install-project install-user invB clone-gone-rm statusline-probe uninstall invC assert '
got=$(ssh_order "$LOG")
un=$(grep '^SSH ' "$LOG" | grep 'himmelctl uninstall')
if [ "$got" = "$want" ] && [[ "$un" == *'/home/testuser/.local/bin/himmelctl uninstall --yes'* ]] \
   && ! grep '^SSH ' "$LOG" | grep -q 'bin.js uninstall'; then
    pass "D16 --clone-gone: rm -rf's the clone after inventory B, uninstall runs through the PATH launcher"
else
    fail_case "D16 clone-gone step order/launcher: got='$got' un='$un'"; dump
fi

sl=$(grep '^SSH ' "$LOG" | grep 'statusline-probe.txt')
if [[ "$sl" == *'statusLine.command'* ]] && [[ "$sl" == *'/tmp/rt-work/statusline-probe.txt'* ]]; then
    pass "D16f statusline-probe reads settings.json's statusLine.command and writes to \$WORKDIR"
else
    fail_case "D16f statusline-probe command shape: sl='$sl'"; dump
fi
run_rt "$ALL_PASS" f73a62f1
if ! grep '^SSH ' "$LOG" | grep -q 'statusline-probe.txt'; then
    pass "D16g without --clone-gone, no statusline-probe step at all"
else
    fail_case "D16g statusline-probe ran without --clone-gone"; dump
fi

run_rt "$ALL_PASS" f73a62f1 --with-qmd
qenv='env -i HOME=/home/testuser PATH=/home/testuser/.bun/bin:/home/testuser/.local/bin:/usr/local/bin:/usr/bin:/bin HIMMELCTL_CACHE_DIR=/home/testuser/.claude/himmel'  # leak-allow: home-path fixture guest user testuser, not a real home
if grep -qxF "[env] $qenv" <<<"$OUT" \
   && grep '^SSH ' "$LOG" | grep -qF -- ' install --scope project --with-search ' && ! grep -qF -- '--without-search' "$LOG" \
   && grep '^SSH ' "$LOG" | grep 'seed-provenance.sh' | grep -qF 'RT_QMD=1 bash /tmp/rt-work/seed-provenance.sh' \
   && grep '^SSH ' "$LOG" | grep 'assert-provenance.sh' | grep -qF 'RT_QMD=1 bash /tmp/rt-work/assert-provenance.sh'; then
    pass "D16h --with-qmd prepends bun to PATH and threads RT_QMD=1 into seed + assert"
else
    fail_case "D16h --with-qmd PATH/RT_QMD threading"; dump
fi

run_rt "$ALL_PASS" f73a62f1
if grep '^SSH ' "$LOG" | grep 'seed-provenance.sh' | grep -qF 'RT_QMD=0 bash /tmp/rt-work/seed-provenance.sh' \
   && grep '^SSH ' "$LOG" | grep 'assert-provenance.sh' | grep -qF 'RT_QMD=0 bash /tmp/rt-work/assert-provenance.sh' \
   && ! grep -q '\.bun/bin' <<<"$OUT"; then
    pass "D16i without --with-qmd: RT_QMD=0, no bun on PATH"
else
    fail_case "D16i baseline PATH/RT_QMD"; dump
fi

FAKE_UNINSTALL=mkt run_rt "$ALL_PASS" f73a62f1 --clone-gone
if grep -qxF '[marketplace-remove] [uninstall-log]   marketplace remove: rt-dir-marketplace' <<<"$OUT"; then
    pass "D16b marketplace-remove line captured verbatim from the uninstall log"
else
    fail_case "D16b marketplace-remove capture"; dump
fi
run_rt "$ALL_PASS" f73a62f1 --clone-gone
if grep -qxF '[marketplace-remove] no marketplace-related line observed in the uninstall log' <<<"$OUT"; then
    pass "D16c marketplace-remove absence is its own reported observation, not a harness bug"
else
    fail_case "D16c marketplace-remove absence"; dump
fi
run_rt "$ALL_PASS" f73a62f1
if ! grep -q '^\[marketplace-remove\]' <<<"$OUT"; then
    pass "D16d without --clone-gone, no marketplace-remove line at all"
else
    fail_case "D16d marketplace-remove printed without --clone-gone"; dump
fi

run_rt "$ALL_PASS" f73a62f1 --clone-gone
un=$(grep '^SSH ' "$LOG" | grep 'himmelctl uninstall')
if [[ "$un" == 'SSH cd /home/testuser/proj &&'* ]]; then
    pass "D16e --clone-gone: uninstall runs from \$GHOME/proj, not \$GHOME"
else
    fail_case "D16e clone-gone uninstall cwd: un='$un'"; dump
fi

FAKE_HIMMEL_CONTENTS=config run_rt "$ALL_PASS" f73a62f1 --clone-gone --purge-state
if [ "$RC" -eq 0 ] && grep -qxF '[clone-gone-purge] ~/.himmel contents: /home/testuser/.himmel/config.json' <<<"$OUT" \
   && [ "$(printf '%s\n' "$OUT" | grep -n '^\[step\] assert$' | head -n1 | cut -d: -f1)" -lt \
        "$(printf '%s\n' "$OUT" | grep -n '^\[clone-gone-purge\]' | head -n1 | cut -d: -f1)" ]; then
    pass "D17 clone-gone --purge-state: only baseline-A config.json left, checked after the assert step"
else
    fail_case "D17 clone-gone-purge pass case (config.json only): rc=$RC"; dump
fi

FAKE_HIMMEL_CONTENTS=empty run_rt "$ALL_PASS" f73a62f1 --clone-gone --purge-state
if [ "$RC" -eq 0 ] && grep -qxF '[clone-gone-purge] ~/.himmel contents: (empty)' <<<"$OUT"; then
    pass "D17a clone-gone --purge-state: ~/.himmel fully gone also passes (nothing beyond A, vacuously)"
else
    fail_case "D17a clone-gone-purge pass case (empty): rc=$RC"; dump
fi

FAKE_HIMMEL_CONTENTS=extra run_rt "$ALL_PASS" f73a62f1 --clone-gone --purge-state
if [ "$RC" -eq 2 ] \
   && grep -qxF '[clone-gone-purge] ~/.himmel contents: /home/testuser/.himmel/config.json /home/testuser/.himmel/uninstall /home/testuser/.himmel/uninstall/bundle.json' <<<"$OUT" \
   && grep -q 'clone-gone --purge-state left unexpected ~/.himmel content:.*uninstall' <<<"$OUT" \
   && grep -q '^\[step\] assert$' <<<"$OUT" \
   && grep -q '^CHECK ' <<<"$OUT"; then
    pass "D17b clone-gone-purge failure (rc 2) names the unexpected paths and still preserves the invdiff/assert diagnostic output"
else
    fail_case "D17b clone-gone-purge fail case: rc=$RC"; dump
fi

run_rt "$ALL_PASS" f73a62f1 --clone-gone
if ! grep -q '^\[clone-gone-purge\]' <<<"$OUT"; then
    pass "D17c --clone-gone without --purge-state: no clone-gone-purge check"
else
    fail_case "D17c clone-gone-purge ran without --purge-state"; dump
fi

FAKE_HIMMEL_CONTENTS=config run_rt "$ALL_PASS" f73a62f1 --clone-gone --purge-state
if grep -q '^SSH .*find -L .*\.himmel -mindepth 1' "$LOG"; then
    pass "D17d clone-gone-purge listing uses find -L (traverses a symlinked ~/.himmel)"
else
    fail_case "D17d clone-gone-purge listing did not use find -L"; dump
fi

FAKE_FAIL_MATCH='find -L ' run_rt "$ALL_PASS" f73a62f1 --clone-gone --purge-state
if [ "$RC" -eq 2 ] \
   && grep -qF 'clone-gone --purge-state listing failed (rc=7)' <<<"$OUT" \
   && ! grep -q '^RESULT: PASS' <<<"$OUT"; then
    pass "D17e clone-gone-purge SSH/find failure fails the run (rc 2) instead of passing as empty"
else
    fail_case "D17e clone-gone-purge ssh failure: rc=$RC"; dump
fi

FAKE_HIMMEL_CONTENTS=config run_rt "$ALL_PASS" f73a62f1 --clone-gone --purge-state
remote_list_cmd=$(grep '^SSH ' "$LOG" | grep 'find -L ' | tail -n1 | sed 's/^SSH //')
probe_home="$WORK/d17f-home"
mkdir -p "$probe_home"
remote_local_cmd=$(printf '%s\n' "$remote_list_cmd" | sed "s|/home/testuser|$probe_home|g")
d17f_absent_out=$(sh -c "$remote_local_cmd" 2>&1); d17f_absent_rc=$?
mkdir -p "$probe_home/.himmel"
: > "$probe_home/.himmel/config.json"
d17f_present_out=$(sh -c "$remote_local_cmd" 2>&1); d17f_present_rc=$?
rm -rf "$probe_home/.himmel"
ln -s "$probe_home/.himmel" "$probe_home/.himmel"
d17f_broken_out=$(sh -c "$remote_local_cmd" 2>&1); d17f_broken_rc=$?
if [ "$d17f_absent_rc" -eq 0 ] && [ -z "$d17f_absent_out" ] \
   && [ "$d17f_present_rc" -eq 0 ] && [ "$d17f_present_out" = "$probe_home/.himmel/config.json" ] \
   && [ "$d17f_broken_rc" -ne 0 ]; then
    pass "D17f remote clone-gone-purge command succeeds on absent/valid ~/.himmel and exits nonzero when find -L fails"
else
    fail_case "D17f remote command behavior: absent=($d17f_absent_rc,'$d17f_absent_out') present=($d17f_present_rc,'$d17f_present_out') broken=($d17f_broken_rc,'$d17f_broken_out')"
fi

run_rt "$BOTH" f73a62f1 --install-from bogus
if [ "$RC" -eq 2 ] && [ ! -s "$LOG" ]; then
    pass "D18 bad --install-from value exits 2 before touching VBoxManage"
else
    fail_case "D18 bad --install-from: rc=$RC"; dump
fi

FAKE_RUNTIME_NO_INFO=1 run_rt "$BOTH" f73a62f1 --install-from aur
if [ "$RC" -eq 3 ] && [ "$(grep -cE '^(DOCKER|PODMAN) info$' "$LOG")" -eq 2 ] \
   && ! grep -qE '^(DOCKER|PODMAN) (run|exec|cp|stop)' "$LOG" \
   && ! grep -q '^VBOX ' "$LOG" \
   && grep -qF 'no container runtime answers' <<<"$OUT"; then
    pass "D18b aur: no container runtime answers refuses (rc=3) after probing docker then podman info, nothing else runs"
else
    fail_case "D18b aur no-runtime refusal: rc=$RC"; dump
fi

run_rt "$BOTH" f73a62f1 --install-from aur --clone-gone
if [ "$RC" -eq 2 ] && [ ! -s "$LOG" ] \
   && grep -qF -- <<<"$OUT" '--clone-gone is not supported with --install-from aur'; then
    pass "D18b2 aur + --clone-gone refuses (rc=2) before touching any runtime"
else
    fail_case "D18b2 aur clone-gone: rc=$RC"; dump
fi

run_rt "$ALL_PASS" f73a62f1
got=$(ssh_order "$LOG")
if grep -qE '^\[run\] .*install-from=clone ' <<<"$OUT" \
   && [ "$got" = 'stage seed invA install-project install-user invB uninstall invC assert ' ]; then
    pass "D18c default --install-from is clone; guest step order unchanged: $got"
else
    fail_case "D18c clone default: order='$got'"; dump
fi

HIMMEL_RT_TARBALL_NO_BUILD=1 run_rt "$ALL_PASS" f73a62f1 --install-from tarball
got=$(ssh_order "$LOG")
want='tarball-extract seed invA install-project install-user invB uninstall invC assert '
bin_ok=0
if [ "$(grep '^SSH ' "$LOG" | grep -c '\.local/share/himmel/current/scripts/himmelctl/bin\.js install')" -eq 2 ] \
   && grep '^SSH ' "$LOG" | grep -q '\.local/share/himmel/current/scripts/himmelctl/bin\.js uninstall'; then
    bin_ok=1
fi
if [ "$RC" -eq 0 ] && [ "$got" = "$want" ] && [ "$bin_ok" -eq 1 ] \
   && grep -qE '^\[run\] .*install-from=tarball ' <<<"$OUT" \
   && grep -qxF '[step] build-tarball' <<<"$OUT" \
   && grep -qE '^asset: .*himmel-0\.0\.0-rt[0-9a-f]+-linux\.tar\.gz$' <<<"$OUT"; then
    pass "D18d --install-from tarball: real build-tarball.sh ran, guest installs from the extracted ~/.local/share/himmel/current tree, no stage/git-init: $got"
else
    fail_case "D18d tarball mode: rc=$RC order='$got' bin_ok=$bin_ok"; dump
fi

AUR_REF=f8ef4333e3f0e03bc540da932a09a3eb84696d67
HIMMEL_RT_TARBALL_NO_BUILD=1 run_rt "$ALL_PASS" "$AUR_REF" --install-from aur
got=$(container_order "$LOG")
want='seed invA install-project install-user invB uninstall pacman-remove invC assert '
if [ "$RC" -eq 0 ] && [ "$got" = "$want" ] \
   && grep -qE '^\[run\] .*install-from=aur .*runtime=docker image=archlinux:base-devel guest-user=builder$' <<<"$OUT" \
   && grep -qxF '[step] container-boot runtime=docker image=archlinux:base-devel' <<<"$OUT" \
   && grep -qxF '[step] container-setup' <<<"$OUT" \
   && grep -qxF '[step] makepkg' <<<"$OUT" \
   && grep -qE '^asset: .*himmel-0\.0\.0-rt[0-9a-f]+-linux\.tar\.gz$' <<<"$OUT" \
   && grep -qxF '[pacman-payload] /opt/himmel=gone /usr/bin/himmelctl=gone' <<<"$OUT"; then
    pass "D19 --install-from aur: full hermetic round trip through the container, guest steps in order: $got"
else
    fail_case "D19 aur hermetic green: rc=$RC order='$got'"; dump
fi

FAKE_DOCKER_ONLY_FAIL=1 HIMMEL_RT_TARBALL_NO_BUILD=1 run_rt "$ALL_PASS" "$AUR_REF" --install-from aur
if grep -qE '^\[run\] .*runtime=podman ' <<<"$OUT"; then
    pass "D19b docker refusing 'info' falls back to podman"
else
    fail_case "D19b docker->podman fallback"; dump
fi

RT_GUEST_USER='' HIMMEL_VM_AR_SOURCE_VM=lab_src run_rt "$BOTH" f73a62f1 --expect-red
want_user=$(sed -n 's/.*"ubuntu_new".*"user": *"\([^"]*\)".*/\1/p' "$REPO_ROOT/scripts/lib/vms.json")
if [ "$RC" -eq 0 ] && [ -n "$want_user" ] && grep -qF " $want_user@127.0.0.1 " "$LOG.argv"; then
    pass "D20 a vm.pool source without a vms.json row logs in as the ubuntu_new user"
else
    fail_case "D20 guest user of an unlisted source"; dump
fi

echo
if [ "$FAILED" -eq 0 ]; then echo "ALL PASS"; exit 0; fi
echo "$FAILED FAILED"; exit 1
