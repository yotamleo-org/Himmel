#!/usr/bin/env bash
# feature: vms
# evidence: the VM e2e verb stages the tree and runs the suite through the selected guest even when host SSH rejects the key.
# not-shown: a real VirtualBox guest, guest audit logging and the opt-in upgrade and over-install stages.
# verify: fix
# mutate: scripts/test-install-symmetry-vm.sh::ssh_vm() { bash
# shellcheck disable=SC2016 # the stand-ins expand their own arguments
set -u

repo="${EVIDENCE_REPO:-$PWD}"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
tmp="$(mktemp -d "${TMPDIR:?}/ev8047.XXXXXX")" || fail "cannot make fixture directory" # prim-ok: the driver runs on its own
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/home" "$tmp/bin"
printf '#!/bin/sh\necho ssh >> "$HOST_CALLS"\necho "Permission denied (publickey)." >&2\nexit 255\n' > "$tmp/bin/ssh"
printf '#!/bin/sh\necho rsync >> "$HOST_CALLS"\nexit 255\n' > "$tmp/bin/rsync"
printf '#!/bin/sh\nshift\nexec python3 "$@"\n' > "$tmp/bin/uv"
chmod +x "$tmp/bin/ssh" "$tmp/bin/rsync" "$tmp/bin/uv"
cat > "$tmp/sdk.py" <<'PY'
import io
import os
import sys
import tarfile

sep = sys.argv.index("--")
cmd = sys.argv[sep + 1]
data = sys.stdin.buffer.read() if "--stdin" in sys.argv[:sep] else b""
with open(os.environ["GUEST_LOG"], "a") as log:
    if cmd.startswith("tar -C "):
        with tarfile.open(fileobj=io.BytesIO(data)) as archive:
            assert "scripts/lib/vmsdk.py" in archive.getnames()
        print(sys.argv[1], "received the tree", file=log)
    if cmd.endswith(" bash -s") and b"run_suite" in data:
        print(sys.argv[1], "received the suite script", file=log)
PY
: > "$tmp/host.log"
: > "$tmp/guest.log"
env -u HIMMEL_VM_MODE_CONFIG -u HIMMEL_VM_E2E_VM -u HIMMEL_VM_E2E_UPGRADE -u HIMMEL_VM_E2E_OVERINSTALL \
    HOME="$tmp/home" PATH="$tmp/bin:$PATH" HOST_CALLS="$tmp/host.log" GUEST_LOG="$tmp/guest.log" \
    HIMMEL_VMSDK="$tmp/sdk.py" python3 -B - "$repo" > "$tmp/out" 2>&1 <<'PY'
import sys
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(sys.argv[1]) / "scripts/lib"))
import vmsdk

vm = object.__new__(vmsdk.VM)
vm.name, vm.os, vm.user, vm.port = "himmel-or-1", "ubuntu", "himmel", 2239
with patch.object(vmsdk, "open_vm", return_value=vm):
    sys.exit(vmsdk.main([vm.name, "e2e"]))
PY
rc=$?

echo "VM e2e exit: $rc"
echo "Host SSH and rsync calls: $(wc -l < "$tmp/host.log" | tr -d ' ')"
cat "$tmp/guest.log"
[ "$rc" = 0 ] || fail "the e2e verb did not reach the guest"
[ ! -s "$tmp/host.log" ] || fail "the e2e verb used the host SSH transport"
grep -qx 'himmel-or-1 received the tree' "$tmp/guest.log" || fail "the selected guest did not receive the tree"
grep -qx 'himmel-or-1 received the suite script' "$tmp/guest.log" || fail "the selected guest did not receive the suites"
echo "EVIDENCE-CLAIM holds"
