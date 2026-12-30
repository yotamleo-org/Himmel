#!/usr/bin/env bash
# evidence: a himmel-ar clone of a source VM other than ubuntu_new is described by that VM's registry entry, so it logs in with that account.
# not-shown: a real VirtualBox clone and its login; the machine's port rule is stood in (https://www.virtualbox.org/manual/ch06.html).
# verify: fix
# mutate: scripts/lib/vmsdk.py::source = os.environ.get("HIMMEL_VM_AR_SOURCE_VM")
set -u

repo="${EVIDENCE_REPO:-$PWD}"

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tmp="$(mktemp -d "${TMPDIR:?}/ev7493.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
printf '%s\n' \
    'import json, os, sys' \
    'from unittest import mock' \
    'sys.path.insert(0, os.path.join(sys.argv[1], "scripts", "lib"))' \
    'import vmsdk' \
    'reg = json.loads(vmsdk._REGISTRY.read_text())' \
    'reg["customsrc"] = {"os": "ubuntu", "ssh_port": 2299, "user_env": "ev_user", "pass_env": "ev_pass"}' \
    'os.environ.update(ev_user="builder", ev_pass="made-up", ubuntu_vm_user="other", ubuntu_vm_pass="other-made-up",' \
    '                  HIMMEL_VM_AR_SOURCE_VM="customsrc", HIMMEL_VM_AR_MAX="2")' \
    'info = """name="himmel-ar-2"\nForwarding(0)="ssh,tcp,127.0.0.1,2233,,22"\n"""' \
    'mock.patch.object(vmsdk, "_load_registry", return_value=reg).start()' \
    'mock.patch.object(vmsdk, "_load_dotenv_into_env").start()' \
    'mock.patch.object(vmsdk.vbox, "_info", return_value=info).start()' \
    'vm = vmsdk.VM("himmel-ar-2")' \
    'print("clone of customsrc logs in as %s on port %s" % (vm.user, vm.port))' \
    'sys.exit(0 if (vm.user, vm.password, vm.port) == ("builder", "made-up", 2233) else 1)' \
    > "$tmp/drive.py" || fail "cannot write the driver"

out="$(python3 -I "$tmp/drive.py" "$repo" 2>&1)"
rc=$?
printf '%s\n' "${out##*$'\n'}"
[ "$rc" = 0 ] || fail "the clone is not described by its source VM's entry"

echo "EVIDENCE-CLAIM holds"
