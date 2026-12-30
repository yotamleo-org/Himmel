#!/usr/bin/env bash
# evidence: vm-runner.sh doctor makes no VBoxManage call while no VM unit or lease is active, and still runs the VBoxManage checks once a VM lease exists.
# not-shown: a real VirtualBox host and the VBoxSVC cold start itself, which the sandbox has no VirtualBox to show
# mutate: scripts/handover/chief-kit/vm-runner.sh::local vbm="${VBOXMANAGE_PATH:-/usr/bin/VBoxManage}"
set -u

scrub() { sed -e "s|${w:-/nonexistent}|<scratch>|g" -e 's|[^ ]*/vm-runner\.sh|vm-runner.sh|g'; }
fail() { printf 'EVIDENCE-CLAIM fails: %s\n' "$(printf '%s' "$1" | tr '\n' ' ' | scrub)"; exit 1; }

w="$(mktemp -d "${HOME:?}/ev-12967.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/locks" "$w/units" "$w/state" "$w/home" || fail "fixture folders"

cat >"$w/bin/VBoxManage" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/vbox.argv"
case "$*" in
    "showvminfo himmel-ci-1 --machinereadable") echo 'VMState="poweroff"' ;;
    "snapshot himmel-ci-1 list --machinereadable") echo 'SnapshotName="ci-runner-v3"' ;;
    *) exit 1 ;;
esac
EOF
printf '#!/usr/bin/env bash\necho all_external_contributors\n' >"$w/bin/gh"
printf '#!/usr/bin/env bash\nexit 3\n' >"$w/bin/systemctl"
chmod +x "$w/bin/VBoxManage" "$w/bin/gh" "$w/bin/systemctl"

doctor() {
    STUB="$w" PATH="$w/bin:$PATH" HOME="$w/home" HIMMEL_CI_RUNNER_STOP_FILE="$w/stop" \
        HIMMEL_VM_RUNNER_UNIT_DIR="$w/units" HIMMEL_VM_RUNNER_STATE_DIR="$w/state" HIMMEL_VM_LOCK_DIR="$w/locks" \
        VBOXMANAGE_PATH="$w/bin/VBoxManage" bash scripts/handover/chief-kit/vm-runner.sh doctor
}

out="$(doctor 2>&1)"; rc=$?
echo "idle doctor rc=$rc"
printf '%s\n' "$out" | scrub
[ "$rc" -eq 0 ] || fail "idle doctor exited $rc"
[ ! -e "$w/vbox.argv" ] || fail "idle doctor called VBoxManage: $(cat "$w/vbox.argv")"

mkdir "$w/locks/himmel-vm-lock-himmel-ci-1" || fail "lease fixture" # prim-ok: a fixture lease dir in the driver scratch, not a real lock
out="$(doctor 2>&1)"; rc=$?
echo "leased doctor rc=$rc"
printf '%s\n' "$out" | scrub
[ "$rc" -eq 0 ] || fail "leased doctor exited $rc"
[ -s "$w/vbox.argv" ] || fail "doctor with an active lease never called VBoxManage"
printf '%s\n' "$out" | grep -q 'ci-runner-v3 present' || fail "leased doctor skipped the snapshot check"
echo "OK: idle doctor made zero VBoxManage calls; leased doctor ran the checks"
echo "EVIDENCE-CLAIM holds"
