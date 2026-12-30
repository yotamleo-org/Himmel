#!/usr/bin/env bash
# verify: feature
# evidence: vm_pool_load takes the clone pool (source VM, snapshot, prefix, max) from vm.pool in the himmel config, with the HIMMEL_VM_AR_* env vars on top, and falls back to the shipped defaults only when neither is set.
# not-shown: a live after-report clone run on VirtualBox
# mutate: scripts/lib/vm-mode.sh:141
set -u

fail() { echo "EVIDENCE-CLAIM fails: $(printf '%s' "$1" | tr '\n' ' ')"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -e .git ] || { git init -q && git add -A && git -c user.name=evidence -c user.email=evidence@invalid commit -qm tree --no-verify; } || fail "cannot make a throwaway repo"

[ -f scripts/lib/vm-mode.sh ] || fail "no scripts/lib/vm-mode.sh"
d="$(mktemp -d "${TMPDIR:?}/ev-12988.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$d"' EXIT
printf '%s' '{"vm":{"pool":{"source":"my_vm","snapshot":"snap-x","prefix":"p-","max":5}}}' > "$d/c.json"

probe() {
    local cfg="$1"; shift
    # shellcheck disable=SC2016  # the probe body expands inside the child shell
    env -u HIMMEL_VM_AR_SOURCE_VM -u HIMMEL_VM_AR_SNAPSHOT -u HIMMEL_VM_AR_MAX "$@" \
        HIMMEL_VM_MODE_CONFIG="$cfg" bash -c '. scripts/lib/vm-mode.sh; vm_pool_load
            echo "$VM_POOL_SOURCE $VM_POOL_SNAPSHOT $VM_POOL_PREFIX $VM_POOL_MAX [$VM_POOL_ERROR]"' 2>&1
}

a="$(probe "$d/c.json")"; echo "1. config:    $a"
b="$(probe "$d/c.json" HIMMEL_VM_AR_MAX=3 HIMMEL_VM_AR_SOURCE_VM=envvm)"; echo "2. env over:  $b"
c="$(probe "$d/none.json")"; echo "3. no config: $c"

[ "$a" = "my_vm snap-x p- 5 []" ] || fail "config values not read: $a"
[ "$b" = "envvm snap-x p- 3 []" ] || fail "env override not applied: $b"
[ "$c" = "ubuntu_new suite-ready-v4 himmel-ar- 2 []" ] || fail "defaults changed: $c"
echo "EVIDENCE-CLAIM holds"
