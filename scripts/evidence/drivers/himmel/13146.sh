#!/usr/bin/env bash
# verify: feature
# evidence: A builder loop clone with no source record is checked against the hypervisor before reuse: one made from another image is refused by a default start and the refusal names that image, one made from ubuntu_new is reused, one whose source cannot be read is refused with the delete command, and a source that was read is recorded so the next start reads no disk.
# mutate: scripts/vm/builder-vm-loop.sh::others = users(medium) - {vm}
# not-shown: a real VirtualBox linked clone; the hypervisor is a fake VBoxManage that prints the documented showvminfo and showmediuminfo fields (https://www.virtualbox.org/manual/)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/vm/builder-vm-loop.sh ] || fail "no builder-vm-loop.sh at this ref"
PY="$(command -v python3)" || fail "no python3"

work="$(mktemp -d "${TMPDIR:?}/ev-13146.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf -- "$work"' EXIT

cat > "$work/VBoxManage" <<'STUB'
#!/usr/bin/env bash
echo "$1" >> "$FAKE_LOG"
case "$1 $2" in
    "list vms") printf '"%s" {%s-id}\n' ubuntu_new ubuntu_new altimage altimage himmel-bvl-1 himmel-bvl-1 ;;
    "showvminfo himmel-bvl-1") printf 'name="himmel-bvl-1"\n"SATA-0-0"="/vms/clone/now.vdi"\n"SATA-ImageUUID-0-0"="disk-now"\n' ;;
    "showmediuminfo disk")
        [ "$FAKE_SOURCE" != unreadable ] || exit 1
        case "$3" in
            disk-now) printf 'UUID:           disk-now\nParent UUID:    disk-base\nIn use by VMs:  himmel-bvl-1 (UUID: clone-id)\n' ;;
            disk-base) printf 'UUID:           disk-base\nParent UUID:    base\nIn use by VMs:  %s (UUID: source-id) [suite-ready-v4 (UUID: snap-id)]\n' "$FAKE_SOURCE" ;;
            *) exit 1 ;;
        esac ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$work/VBoxManage"
record="$work/slots/himmel-bvl-1/clone-source"
mkdir -p "${record%/*}" "$work/home"

ask() {
    : > "$work/log"
    # shellcheck disable=SC2016  # the inner bash expands it
    out="$(env -i PATH="$PATH" HOME="$work/home" TMPDIR="$work" HIMMEL_TMP_ROOT="$work" HIMMEL_BVL_SLOTS="$work/slots" \
        VBOXMANAGE_PATH="$work/VBoxManage" HIMMEL_VM_PYTHON="$PY" FAKE_LOG="$work/log" FAKE_SOURCE="$1" \
        bash -c '. scripts/vm/builder-vm-loop.sh && bvl_clone_init && clone_source_match himmel-bvl-1' 2>&1)"
    rc=$?
    reads="$(grep -c '^showmediuminfo$' "$work/log")"
    printf '   exit %s, disk reads %s, record: %s ;\n' "$rc" "$reads" "$(cat "$record" 2>/dev/null || echo none)"
}

echo "1. a default start finds an unrecorded clone made from altimage"
ask altimage
[ "$rc" -eq 3 ] || fail "an unrecorded clone made from another image was accepted for reuse (exit $rc)"
grep -q "made from 'altimage'" <<< "$out" || fail "the refusal does not name the image the clone was made from"
grep -qx 'source=altimage' "$record" || fail "the source that was read was not recorded"

echo "2. the next default start refuses from the record"
ask altimage
[ "$rc" -eq 3 ] && [ "$reads" -eq 0 ] || fail "the recorded source was read again or not refused"

echo "3. the source cannot be read"
rm -f "$record"
ask unreadable
[ "$rc" -eq 3 ] || fail "a clone with an unreadable source was accepted for reuse (exit $rc)"
grep -qF 'VBoxManage unregistervm himmel-bvl-1 --delete' <<< "$out" || fail "the refusal does not name the delete command"
[ ! -e "$record" ] || fail "an unread source was recorded"

echo "4. an unrecorded clone made from ubuntu_new is reused"
ask ubuntu_new
[ "$rc" -eq 0 ] || fail "a clone made from ubuntu_new was refused (exit $rc)"
grep -qx 'source=ubuntu_new' "$record" || fail "the source that was read was not recorded"
ask ubuntu_new
[ "$rc" -eq 0 ] && [ "$reads" -eq 0 ] || fail "the recorded source was read again or refused"

echo "EVIDENCE-CLAIM holds"
