#!/usr/bin/env bash
# evidence: the VM registry names no retired laptop row and no station row, and vmsdk builds every registered row as a loopback VM.
# verify: fix
# mutate: scripts/lib/vmsdk.py::spec = reg.get(name) or _ar_clone_spec(name, reg)
# not-shown: a real VM or a real SSH connection; the hook-layer and pinned files that still name the retired laptop. (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "$PWD" || fail "no checkout"
ubuntu_vm_user=fixture ubuntu_vm_pass=fixture PYTHONDONTWRITEBYTECODE=1 python3 - <<'EOF' || fail "registry or constructor check"
import json, sys
sys.path.insert(0, "scripts/lib")
import vmsdk

reg = json.load(open("scripts/lib/vms.json"))
if "ubuntu_new" not in reg:
    sys.exit("registry lost ubuntu_new")
gone = sorted(n for n, s in reg.items() if n in ("win2", "win11_base_himmel") or "kind" in s)
if gone:
    sys.exit(f"retired rows still registered: {gone}")
vmsdk._load_dotenv_into_env = lambda keys: None
for name, spec in reg.items():
    vm = vmsdk.VM(name)
    if (vm.host, vm.port) != ("127.0.0.1", spec["ssh_port"]):
        sys.exit(f"{name}: built as {vm.host}:{vm.port}")
print(f"{len(reg)} rows, all loopback VMs")
EOF

echo "EVIDENCE-CLAIM holds"
exit 0
