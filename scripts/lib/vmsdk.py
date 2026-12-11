#!/usr/bin/env python3
# /// script
# requires-python = ">=3.9"
# dependencies = [
#     "paramiko>=3.4,<6",
#     "python-dotenv>=1.0,<2",
# ]
# ///
"""
VM SDK — an easy-to-use class over scripts/lib/vbox.py for driving
the cross-OS test VMs: power, snapshots (so we don't re-provision), shallow
clone, and provision + e2e delegation.

Also covers physical SSH "stations" (registry `kind: "station"`) —
reached via an SSH alias + key auth resolved through ~/.ssh/config instead of
loopback port-forward + password env. Stations share the SSH-generic surface
(run/ssh/trigger_claude/sync_repo/drive_claude) but have no VirtualBox
lifecycle; up/down/snapshot/provision/e2e raise StationLifecycleError.

Stdlib + paramiko + python-dotenv (already deps of the *-vm-setup.py scripts;
invoke via `uv run scripts/lib/vmsdk.py`, which reads the bounded PEP 723
block above). Loopback-only for VM entries. Reads SSH creds from the PRIMARY
checkout's .env (the gitignored .env is NOT copied into worktrees, so it is
resolved via the parent of `git rev-parse --git-common-dir`, matching
scripts/lib/load-dotenv.sh).

CLI: python scripts/lib/vmsdk.py <vm> <up|down|snapshot NAME [--no-secret-scan]|scan-down-snapshot NAME|restore NAME|audit-base NAME|
                                      baseline NAME|clone [REF]|provision|e2e|
                                      push FILE [DEST]|usage|
                                      trigger HANDOVER [--at TIME] [--cwd DIR] [--long-gap] [--timeout N]>
"""
import datetime
import hashlib
import fnmatch
import functools
import io
import json
import os
import platform
import re
import shlex
import shutil
import socket
import subprocess
import sys
import time
import uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import vbox

HOST = "127.0.0.1"
OWNER_REPO = "yotamleo-org/Himmel"  # leak-allow: hostname the actual private repo this SDK clones from  # env-literal-ok: the VM SDK clones this one repo, a fixed identity
PAT_ENVS = ("himmel_github_token_vm", "himmel_github_token_vm2")
_REGISTRY = Path(__file__).resolve().parent / "vms.json"
_LEASE_SH = Path(__file__).resolve().parent.parent / "vm" / "vm-lease.sh"
_LEASE_BOUND = 15
_LEASE_TAKEN = set()
GUEST_USAGE_CACHE = "/tmp/claude/statusline-usage-cache.json"
GUEST_USAGE_MAX_AGE = 600

SECRET_EXCLUDES = (".env", ".env.*", "*.local.json")
_SNAPSHOT_HOME_ROOT = "~"
_SNAPSHOT_STAGING_ROOTS = ("/tmp/himmel-symmetry-vm", "/tmp/himmel-luna-upgrade-vm")
_SCAN_PROFILES = {
    "full": SECRET_EXCLUDES,
    "env": (".env", ".env.*"),
}


_SCAN_SKIPPED_PREFIX = "scan-skipped: "
_SCAN_SYSTEM_TREES = ("//|/proc/*|/sys/*|/dev/*|/run/*|/usr/*|/bin/*|/sbin/*|/lib/*|"
                      "/lib32/*|/lib64/*|/libx32/*|/etc/*|/boot/*|/snap/*|/var/*")
_SCAN_FN_HEAD = (
    '_s() ( n=$(printf "\\n_"); n=${n%_}; q="$1$n"; v=$n; r=; '
    'while [ -n "$q" ]; do x=${q%%"$n"*}; q=${q#*"$n"}; '
    'd=$(CDPATH= cd -P -- "$x" && pwd -P) || exit 1; '
    'case "$v" in *"$n$d$n"*) continue;; esac; v="$v$d$n"; '
    f'if [ -n "$r" ]; then case "$d/" in {_SCAN_SYSTEM_TREES}) '
    'printf "scan-skipped: %s\\n" "$d" >&2; continue;; esac; fi; r=1; '
    'find -H "$d" -xdev \\( ')
_SCAN_FN_TAIL = (
    " \\) ! -name '.env.example' ! -type d -print || exit 1; "
    'k=$(find -H "$d" -xdev -type l ! -exec test -d {} \\; -print) || exit 1; '
    "[ -z \"$k\" ] || printf '%s\\n' \"$k\" | while IFS= read -r y; do "
    't=$(readlink -- "$y" 2>/dev/null; printf _); t=${t%_}; t=${t%"$n"}; '
    'if [ -z "$t" ]; then ok=0; else ok=1; cy="$y"; ct="$t"; hop=0; tsl=; while :; '
    'do case "$ct" in /*) a="$ct";; *) a="${cy%/*}/$ct";; esac; '
    'case "$a" in */) tsl=1;; esac; w=$(printf %s "$a" | LC_ALL=C wc -c); '
    'if [ $((w)) -ge 1024 ]; then ok=0; break; fi; b="/"; s=${a#/}; f=""; ch=; '
    'while [ -n "$s" ]; do e=${s%%/*}; case "$s" in */*) s=${s#*/};; *) s="";; '
    'esac; [ -z "$e" ] && continue; f="$b$e"; if [ ! -e "$f" ] && [ ! -L "$f" ]; '
    'then ok=1; f=""; break; fi; if [ ! -e "$f" ]; then hop=$((hop+1)); '
    'if [ "$hop" -ge 40 ]; then ok=0; f=""; break; fi; '
    'nt=$(readlink -- "$f" 2>/dev/null; printf _); nt=${nt%_}; nt=${nt%"$n"}; '
    'if [ -z "$nt" ]; then ok=1; f=""; break; fi; if [ -n "$s" ]; '
    'then ct="$nt/$s"; else ct="$nt"; fi; cy="$f"; ch=1; break; fi; '
    'if [ -n "$s" ] && { [ ! -d "$f" ] || [ ! -x "$f" ]; }; then ok=0; f=""; '
    'break; fi; b="$f/"; done; [ -n "$ch" ] && continue; [ -z "$f" ] && break; '
    'if [ -e "$f" ]; then if [ -n "$tsl" ] && [ ! -d "$f" ]; then ok=0; else ok=1; '
    'fi; break; fi; done; fi;'
    ' if [ "$ok" = 1 ]; then printf "scan-skipped: %s\\n" "$y" >&2; '
    'else printf "scan-unscanned: %s\\n" "$y" >&2; exit 1; fi; done || exit 1; '
    'l=$(find -H "$d" -xdev -type l -exec test -d {} \\; -print) || exit 1; '
    '[ -z "$l" ] || q="$q$l$n"; done ); ')


def _guest_path(root):
    """`root` as one guest-shell word: a space is allowed and single-quoted
    (a leading `~/` stays outside the quotes so the guest shell still expands it).
    Nothing that could end a word or start an option gets through: no leading
    `-` (it would become a find expression), no quote, `;`, `$`, newline, ...
    (byte-identical to vm_guest_quote_root in vm-guest-excludes.sh)."""
    root = str(root)
    if not re.fullmatch(r"[A-Za-z0-9._/~+][A-Za-z0-9._/~+ -]*", root):
        raise VMError(
            f"secret scan root {root!r}: guest-path characters only (a space is "
            "allowed, not first)")
    if " " not in root:
        return root
    if root.startswith("~/"):
        return "~/'" + root[2:] + "'"
    if root.startswith("~"):
        raise VMError(f"secret scan root {root!r}: a ~user root cannot contain a space")
    return "'" + root + "'"


def _inert_lanes_test():
    """The find sub-expression that is TRUE for the one file the `full`
    scan may let through -- himmelctl's own lane-profile persistence writes
    scripts/lanes/lanes.local.json during an install, so a guest that has ever been
    through one would otherwise fail every full scan of the clone on the NAME alone.
    A regular file there, <=1 KiB, whose bytes (newline/tab/CR read as spaces) match an anchored
    ERE naming exactly lanes / profileAllowlist / profileAllowlistScope with every
    string value from a CLOSED vocabulary (an allowlist of an inert shape, not a hunt
    for secrets). Runs inside `sh -c '...'`, so the JSON quotes are \\" there.
    Byte-identical to _vm_guest_inert_lanes_test in vm-guest-excludes.sh."""
    q = '\\"'
    s = " *"
    lane = "(codex-exec|hermes-oneshot)"
    ids = f"({q}{lane}{q}({s},{s}{q}{lane}{q})*)?"
    entry = (f"\\{{{s}{q}id{q}{s}:{s}{q}{lane}{q}{s},{s}{q}probe{q}{s}:{s}"
             f"\\{{{s}{q}kind{q}{s}:{s}{q}(always|never){q}{s}\\}}{s}\\}}")
    ere = (f"^{s}\\{{{s}{q}lanes{q}{s}:{s}\\[{s}({entry}({s},{s}{entry})*)?{s}\\]"
           f"({s},{s}{q}profileAllowlist{q}{s}:{s}\\[{s}{ids}{s}\\]"
           f"({s},{s}{q}profileAllowlistScope{q}{s}:{s}\\[{s}{ids}{s}\\])?)?{s}\\}}{s}\\$")
    return ("-type f -path '*/scripts/lanes/lanes.local.json' -size -3 "
            "-exec sh -c 'tr \"\\n\\t\\r\" \"   \" <\"$1\" | "
            f"grep -Eq \"{ere}\"' _ {{}} \\;")


def secret_scan_cmd(root, profile="full"):
    """The portable guest-side command that lists secret-bearing files under root
    (byte-identical to vm_guest_scan_cmd in vm-guest-excludes.sh)."""
    q = _guest_path(root)
    if profile not in _SCAN_PROFILES:
        raise VMError(f"unknown secret-scan profile {profile!r} (full|env)")
    names = " -o ".join(f"-name '{g}'" for g in _SCAN_PROFILES[profile])
    if profile == "full":
        names = names.replace(
            "-name '*.local.json'",
            f"\\( -name '*.local.json' ! \\( {_inert_lanes_test()} \\) \\)")
    return f"{_SCAN_FN_HEAD}{names}{_SCAN_FN_TAIL}_s {q}"


class VMError(RuntimeError):
    pass


class StationLifecycleError(VMError):
    """A VM-lifecycle/provisioning op was invoked on a station entry.

    Stations are physical SSH hosts — they have no VirtualBox
    power/snapshot/provision surface, only the SSH-generic exec/trigger surface.
    Subclasses VMError so the CLI's ``except VMError`` handler still reports it
    cleanly instead of dumping a traceback. The message names the entry as a
    station and the op as VM-only.
    """
    pass


def _env_path():
    """Path to the PRIMARY checkout's .env (not the worktree's — it has none)."""
    here = Path(__file__).resolve().parent
    try:
        r = subprocess.run(
            ["git", "rev-parse", "--git-common-dir"],
            cwd=here, capture_output=True, text=True, timeout=10,
        )
        if r.returncode == 0 and r.stdout.strip():
            return (here / r.stdout.strip()).resolve().parent / ".env"
    except Exception:
        pass
    return here.parents[1] / ".env"


_DEPS_HINT = (
    "run vmsdk.py as `uv run scripts/lib/vmsdk.py <vm> <verb>` (the script "
    "block pins python-dotenv>=1.0,<2 and paramiko>=3.4,<6) or `pip install "
    "'python-dotenv>=1.0,<2' 'paramiko>=3.4,<6'`")


def _running_vms():
    """Names of the VMs VirtualBox reports as running (`list runningvms`)."""
    rc, out = vbox._run("list", "runningvms")
    if rc != 0:
        raise VMError(f"readback failed: `list runningvms` rc {rc}: {out.strip()[-200:]}")
    return [ln.split('"')[1] for ln in out.splitlines() if ln.startswith('"')]


def _current_snapshot(vm):
    """CurrentSnapshotName per `showvminfo`, or None when the VM has none."""
    try:
        info = vbox._info(vm)
    except vbox.VBoxError as e:
        raise VMError(f"readback failed: {e}") from e
    for ln in info.splitlines():
        if ln.startswith("CurrentSnapshotName="):
            return ln.split("=", 1)[1].strip().strip('"')
    return None


_RESOLVER = Path(__file__).resolve().parent / "himmel-secrets"


def resolve_secrets(root, names):
    """The Python door to scripts/lib/himmel-secrets (twin of resolve-secrets.mjs).

    Runs this checkout's resolver (found from this file's own path, never the
    cwd) as ``get --root <root> --no-dotenv <names...>`` and parses NAME=value at
    the first "=". The resolver walks environment, CREDENTIALS_DIRECTORY, then
    the keyring; a caller reads its own .env only for a name this omits. A value
    is never logged and never put on argv. A name nobody holds is absent.
    """
    names = list(names)
    out = {}
    if not names or not _RESOLVER.is_file():
        return out
    try:
        r = subprocess.run(
            ["bash", str(_RESOLVER), "get", "--root", str(root), "--no-dotenv", *names],
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            text=True, timeout=10,
        )
    except (OSError, subprocess.SubprocessError):
        return out
    for line in r.stdout.split("\n"):
        name, sep, value = line.partition("=")
        if sep and name in names:
            out[name] = value
    return out


def _load_dotenv_into_env(keys):
    """Load only this VM's credential keys, without overriding live values.

    Order: live environment, then the keyring (himmel-secrets), then .env.
    """
    keys = list(keys)
    for key, value in resolve_secrets(_env_path().parent, keys).items():
        os.environ.setdefault(key, value)
    try:
        from dotenv import dotenv_values
    except ImportError:
        raise VMError("missing dependency python-dotenv: " + _DEPS_HINT)
    values = dotenv_values(_env_path(), interpolate=False)
    for key in keys:
        if values.get(key) is not None:
            os.environ.setdefault(key, values[key])


def _load_registry(path=None):
    p = Path(path) if path else _REGISTRY
    return json.loads(p.read_text())


def _read_ssh_config_text():
    """Return ``~/.ssh/config`` text, or '' if absent/unreadable.

    paramiko does NOT consult ssh_config on connect (the OS ``ssh`` binary
    does), so a station's registry ``host`` is an alias whose real
    HostName/Port/User/IdentityFile live in the operator's ssh_config. This is
    the single read seam — mocked in tests so station ssh() never touches the
    real operator config (hermetic).
    """
    cfg_path = os.path.expanduser("~/.ssh/config")
    try:
        with open(cfg_path) as f:
            return f.read()
    except OSError:
        return ""


def _repo_root():
    return _env_path().parent


_PARSE_OWN_KEYS_RE = re.compile(r"none|[A-Z][A-Z0-9]+-[0-9]+(?:,[A-Z][A-Z0-9]+-[0-9]+)*")


@functools.lru_cache(maxsize=None)
def _live_test_value():
    cli = os.environ.get("HIMMEL_VMSDK_JIRA_CLI") or str(_repo_root() / "scripts" / "jira" / "dist" / "index.js")
    value, why = None, None
    try:
        r = subprocess.run(["node", cli, "live-test", "--json"], capture_output=True, text=True,
                           timeout=60, cwd=os.path.dirname(os.path.abspath(cli)))
        if r.returncode != 0:
            why = f"exit {r.returncode}: {(r.stderr or r.stdout).strip()[:200]}"
        else:
            info = json.loads(r.stdout)
            if info.get("context") is True:
                keys = info.get("own_keys")
                value = ",".join(keys) if isinstance(keys, list) and keys and all(isinstance(k, str) for k in keys) else "none"
            elif info.get("context") is not False:
                why = "its output has no boolean context field"
    except (OSError, subprocess.SubprocessError, ValueError, AttributeError) as e:
        why = f"{type(e).__name__}: {e}"
    if why is not None:
        value = os.environ.get("HIMMEL_JIRA_LIVE_TEST") or None
        print(f"vmsdk: jira live-test --json could not answer ({why}); "
              + ("forwarding this process's own HIMMEL_JIRA_LIVE_TEST into the guest" if value
                 else "this process has no HIMMEL_JIRA_LIVE_TEST, so guest commands go unmarked"), file=sys.stderr)
    if value is not None and not _PARSE_OWN_KEYS_RE.fullmatch(value):
        value = "none"
    return value


_AR_CLONE = re.compile(r"himmel-ar-([1-9][0-9]*)")


def _ar_clone_spec(name, reg):
    """Registry-shaped spec for an after-report clone (himmel-ar-1..HIMMEL_VM_AR_MAX), else None.

    The clones are created by scripts/vm/after-report.sh with a loopback NAT rule
    to guest port 22 on an allocated port, so the port is read back from the
    registered VM; user and password come from the ubuntu_new entry.
    """
    m = _AR_CLONE.fullmatch(name)
    if not m or "ubuntu_new" not in reg:
        return None
    ar_max = os.environ.get("HIMMEL_VM_AR_MAX", "2")
    if not ar_max.isdigit() or int(ar_max) < 1:
        raise VMError(f"HIMMEL_VM_AR_MAX must be a positive integer, got {ar_max!r}")
    if int(m.group(1)) > int(ar_max):
        return None
    try:
        forwards = vbox.get_forwards(name)
    except vbox.VBoxError as e:
        raise VMError(f"cannot read the NAT rules of {name}: {e}") from e
    ports = [int(f[3]) for f in forwards
             if f[1].lower() == "tcp" and f[2] in ("", "127.0.0.1") and f[5] == "22"]
    if not ports:
        raise VMError(f"{name} has no loopback NAT rule to guest port 22; "
                      f"re-run scripts/vm/after-report.sh to create it")
    spec = {k: v for k, v in reg["ubuntu_new"].items() if k != "ssh_port"}
    spec["ssh_port"] = ports[0]
    return spec


class VM:
    def __init__(self, name, registry_path=None):
        reg = _load_registry(registry_path)
        spec = reg.get(name) or _ar_clone_spec(name, reg)
        if spec is None:
            raise VMError(f"unknown VM {name!r}; known: {', '.join(sorted(reg))}")
        self.name = name
        self.os = spec["os"]
        self.kind = spec.get("kind", "vm")
        self.auth = spec.get("auth", "key" if self.kind == "station" else "password")
        self._client = None
        if self.kind == "station":
            if "host" not in spec:
                raise VMError(f"station {name!r} requires a 'host' (SSH alias)")
            self.host = spec["host"]
            self.port = None
            self.user = spec.get("user")
            self.password = None
            repo_path = spec.get("repo_path")
            self.repo_path = os.path.expanduser(repo_path) if repo_path else None
        else:
            self.port = spec["ssh_port"]
            self.host = HOST
            _load_dotenv_into_env([spec["pass_env"]] + ([] if spec.get("user") else [spec["user_env"]]))
            self.user = spec.get("user") or self._req_env(spec["user_env"])
            self.password = self._req_env(spec["pass_env"])
            self.repo_path = None

    @staticmethod
    def _req_env(key):
        val = os.environ.get(key)
        if not val:
            raise VMError(f"required env key {key!r} not set (check primary .env)")
        return val

    def _require_vm(self, op):
        """Guard a VirtualBox/VM-lifecycle op: stations have no such surface."""
        if self.kind == "station":
            raise StationLifecycleError(
                f"{self.name!r} is a station (physical SSH host), not a "
                f"VirtualBox guest — {op!r} is a VM-only operation")

    def up(self):
        self._require_vm("up")
        vbox.ensure_running(self.name)
        banner = vbox.wait_for_ssh(self.host, self.port)
        if self.name not in _running_vms():
            raise VMError(f"up readback: {self.name} is not in `list runningvms`")
        self._lease("take")
        return banner

    def ensure_up(self):
        self._require_vm("ensure_up")
        try:
            with socket.create_connection((self.host, self.port), timeout=3):
                return None
        except OSError:
            return self.up()

    def down(self, graceful=True):
        self._require_vm("down")
        vbox.power_off(self.name, graceful=graceful)
        self._invalidate()
        if self.name in _running_vms():
            raise VMError(f"down readback: {self.name} is still in `list runningvms`")
        self._lease("drop")

    def _lease(self, verb):
        try:
            r = subprocess.run(["bash", str(_LEASE_SH), verb, self.name], stdin=subprocess.DEVNULL,
                               stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True,
                               timeout=_LEASE_BOUND)
        except (OSError, subprocess.SubprocessError) as e:
            print(f"vm-lease: {verb} {self.name}: {e}", file=sys.stderr)
            return
        if r.returncode not in (0, 5):
            why = (r.stderr or "").strip().splitlines()
            why = why[0].removeprefix("vm-lease: ") if why else f"exit {r.returncode}"
            print(f"vm-lease: {verb} {self.name}: {why}", file=sys.stderr)

    def _known_hosts_file(self):
        """This VM's own known_hosts, apart from the station's ~/.ssh/known_hosts:
        a snapshot restore regenerates the guest host key, so restore() resets it."""
        return Path(os.path.expanduser("~/.himmel/vm/known_hosts")) / self.name

    def _invalidate(self):
        if self._client is not None:
            try:
                self._client.close()
            except Exception:
                pass
            self._client = None

    def ssh(self):
        if self._client is not None:
            return self._client
        try:
            import paramiko
        except ImportError:
            raise VMError("missing dependency paramiko: " + _DEPS_HINT) from None
        client = paramiko.SSHClient()
        client.set_missing_host_key_policy(paramiko.AutoAddPolicy())
        if self.kind == "station":
            cfg = paramiko.SSHConfig()
            cfg.parse(io.StringIO(_read_ssh_config_text()))
            resolved = cfg.lookup(self.host)
            hostname = resolved.get("hostname", self.host)
            port = int(resolved.get("port", 22))
            user = resolved.get("user") or self.user
            if not user:
                raise VMError(
                    f"station {self.name!r} (alias {self.host!r}) has no SSH user "
                    f"— set 'user' in the vms.json registry entry or 'User' in the "
                    f"~/.ssh/config Host block for {self.host!r}")
            identityfiles = resolved.get("identityfile")
            key_filename = os.path.expanduser(identityfiles[0]) if identityfiles else None
            try:
                client.connect(hostname=hostname, port=port, username=user,
                               key_filename=key_filename, timeout=10)
            except Exception as e:
                raise VMError(
                    f"ssh to station {self.name} (alias {self.host!r}) failed: {e}") from e
            self._client = client
            return client
        try:
            client.connect(hostname=self.host, port=self.port,
                           username=self.user, password=self.password, timeout=10)
        except paramiko.AuthenticationException as pw_err:
            key = os.path.expanduser("~/.ssh/id_ed25519")
            try:
                client.connect(hostname=self.host, port=self.port,
                               username=self.user, key_filename=key, timeout=10)
            except Exception as key_err:
                raise VMError(
                    f"ssh to {self.name} failed: password auth ({pw_err}); "
                    f"key auth ({key_err})") from key_err
        self._client = client
        if self.name not in _LEASE_TAKEN:
            _LEASE_TAKEN.add(self.name)
            self._lease("take")
        return client

    def _live_test_cmd(self, cmd):
        value = None if self.os == "windows" else _live_test_value()
        return cmd if value is None else f"export HIMMEL_JIRA_LIVE_TEST={shlex.quote(value)}; {cmd}"

    def run(self, cmd, sudo=False, timeout=300):
        if sudo and self.os == "windows":
            raise VMError("sudo is not meaningful on a windows VM")
        cmd = self._live_test_cmd(cmd)
        client = self.ssh()
        if sudo:
            wrapped = f"echo '{self.password}' | sudo -S bash -c {repr(cmd)}"
            _in, out, _err = client.exec_command(wrapped, get_pty=True, timeout=timeout)
            text = out.read().decode(errors="replace")
            return out.channel.recv_exit_status(), text
        _in, out, err = client.exec_command(cmd, timeout=timeout)
        text = out.read().decode(errors="replace") + err.read().decode(errors="replace")
        return out.channel.recv_exit_status(), text

    def guest_usage_percent(self):
        """The guest account's usage percentage, or "unknown".

        Reads the usage cache the guest's own statusline writes
        (GUEST_USAGE_CACHE): the higher of its five_hour and seven_day
        utilization. "unknown" whenever the guest does not expose a fresh, sane
        figure (no cache, stale or unstamped, malformed, guest unreachable): never
        a guess, and never a credential file. Goes through guest_exec, so the
        target is proven a test VM first.
        """
        try:
            rc, out = self.guest_exec("cat " + GUEST_USAGE_CACHE, timeout=20)
        except Exception:
            return "unknown"
        if rc != 0:
            return "unknown"
        try:
            cache = json.loads(out)
            stamp = cache["primaries_refreshed_at"]
            age = datetime.datetime.now(datetime.timezone.utc).timestamp() - stamp
            if isinstance(stamp, bool) or not 0 <= age <= GUEST_USAGE_MAX_AGE:
                return "unknown"
            figures = []
            for window in ("five_hour", "seven_day"):
                u = (cache.get(window) or {}).get("utilization")
                if u is None:
                    continue
                if isinstance(u, bool) or not isinstance(u, (int, float)) or not 0 <= u < float("inf"):
                    return "unknown"
                figures.append(u)
        except (ValueError, KeyError, TypeError, AttributeError):
            return "unknown"
        return max(figures) if figures else "unknown"

    def _assert_test_vm(self):
        """Prove this entry is a himmel test VM before a command reaches it.

        Refused unless it is an ubuntu VirtualBox guest (never a station), is in
        `list runningvms`, and VirtualBox itself forwards the registry port on
        the loopback to guest port 22. A port that belongs to something else on
        the station (its own sshd, another service) therefore never passes.
        """
        self._require_vm("guest-exec")
        if self.os != "ubuntu":
            raise VMError(f"{self.name!r} is a {self.os} guest; guest-exec drives ubuntu test VMs only")
        if self.name not in _running_vms():
            raise VMError(f"{self.name!r} is not running; boot it with `vmsdk.py {self.name} up` "
                          f"or `restore` first")
        try:
            forwards = vbox.get_forwards(self.name)
        except vbox.VBoxError as e:
            raise VMError(f"cannot read the NAT rules of {self.name}: {e}") from e
        if not any(f[1].lower() == "tcp" and f[2] == "127.0.0.1"
                   and f[3] == str(self.port) and f[5] == "22" for f in forwards):
            raise VMError(f"port {self.port} is not a loopback NAT forward to guest port 22 "
                          f"of {self.name!r}; refusing to treat it as a test VM")

    def guest_exec(self, cmd, sudo=False, timeout=300):
        """Run `cmd` in this test VM after `_assert_test_vm`.

        Every command is appended to ~/.himmel/vm/guest-exec.log
        (HIMMEL_GUEST_EXEC_LOG overrides) as one JSON line with its outcome
        (rc, error or refused); a command that ran is logged as sent, with
        the live-test marker `run` puts in front of it. Returns (rc, output) like `run`.
        """
        log = Path(os.environ.get("HIMMEL_GUEST_EXEC_LOG")
                   or os.path.expanduser("~/.himmel/vm/guest-exec.log"))
        logged = cmd

        def record(status):
            stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
            row = {"v": 1, "ts": stamp, "host": socket.gethostname(), "source": "vmsdk",
                   "kind": "guest-exec", "vm": self.name, "sudo": int(sudo),
                   "status": status, "cmd": logged}
            log.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            with os.fdopen(os.open(log, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600), "a") as f:
                os.fchmod(f.fileno(), 0o600)
                f.write(json.dumps(row) + "\n")

        try:
            self._assert_test_vm()
        except VMError as e:
            record(f"refused ({e})".replace("\n", " "))
            raise
        logged = self._live_test_cmd(cmd)
        try:
            rc, out = self.run(cmd, sudo=sudo, timeout=timeout)
        except Exception as e:
            record(f"error ({type(e).__name__})")
            raise
        record(f"rc={rc}")
        return rc, out

    def close(self):
        self._invalidate()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    def snapshots(self):
        self._require_vm("snapshots")
        return vbox.list_snapshots(self.name)

    def assert_guest_clean(self, root="~", profile="env"):
        """Refuse (VMError) if the guest holds a secret-bearing file under
        `root`, or cannot be scanned — an unverified guest is not a clean one.
        A snapshot is durable, so it must never carry a host .env."""
        try:
            rc, out = self.run(secret_scan_cmd(root, profile))
        except VMError:
            raise
        except Exception as e:  # noqa: BLE001 - any transport failure = unverified guest
            raise VMError(
                f"REFUSING: could not scan {self.name}:{root} for secrets: {e!r}") from e
        if rc != 0:
            raise VMError(
                f"REFUSING: could not scan {self.name}:{root} for secrets "
                f"(find rc {rc}): {out.strip()[-200:]}")
        lines = [ln for ln in out.splitlines() if ln.strip()]
        skipped = [ln for ln in lines if ln.startswith(_SCAN_SKIPPED_PREFIX)]
        hits = [ln for ln in lines if not ln.startswith(_SCAN_SKIPPED_PREFIX)]
        if skipped:
            print(f"{self.name}:{root}: secret scan did not follow {len(skipped)} "
                  f"nested link(s) (system tree, non-directory or dangling "
                  f"target); first: {skipped[0][len(_SCAN_SKIPPED_PREFIX):]}",
                  file=sys.stderr)
        if hits:
            raise VMError(
                f"REFUSING: secret-bearing files on {self.name} under {root}: "
                + ", ".join(hits[:10]) + (" ..." if len(hits) > 10 else ""))

    def _assert_image_clean(self):
        """The snapshot scan surface: ~ (env profile) plus any staged tree (full)."""
        self.assert_guest_clean(_SNAPSHOT_HOME_ROOT, "env")
        for root in _SNAPSHOT_STAGING_ROOTS:
            rc, _ = self.run(f"test -d {root}")
            if rc != 1:
                self.assert_guest_clean(root, "full")

    def audit_base(self, name):
        """Restore snapshot `name`, scan it for host secrets, power off.

        Raises VMError (REFUSING) on a hit or an unscannable guest. The audit
        restores over the VM's current state, so run it on a VM you can spare."""
        self._require_vm("audit-base")
        self.restore(name)
        try:
            self.up()
            self._assert_image_clean()
        except VMError:
            try:
                self.down()
            except VMError:
                pass
            raise
        self.down()

    def snapshot(self, name, skip_secret_scan=False):
        """Take a named snapshot — after asserting the guest carries no .env.

        A powered-off guest cannot be scanned and is refused; bring it up first.
        `skip_secret_scan=True` (CLI: --no-secret-scan) is the explicit, loud
        escape for an image the operator has verified another way."""
        self._require_vm("snapshot")
        if skip_secret_scan:
            print(f"WARNING: snapshot {name!r} of {self.name} taken WITHOUT the "
                  "secret scan (--no-secret-scan)", file=sys.stderr)
        elif not vbox.is_running(self.name):
            raise VMError(
                f"refusing to snapshot {self.name}: it is not running, so it "
                "cannot be scanned for host secrets (.env). Bring it up first, "
                "or pass --no-secret-scan if you verified the image another way.")
        else:
            self._assert_image_clean()
        self._take_snapshot_checked(name)

    def _take_snapshot_checked(self, name):
        vbox.take_snapshot(self.name, name)
        current = _current_snapshot(self.name)
        if current != name:
            raise VMError(
                f"snapshot readback: asked for snapshot {name!r} but "
                f"CurrentSnapshotName of {self.name} is {current!r}; the "
                "snapshot was NOT taken")

    def scan_down_snapshot(self, name):
        """Scan the RUNNING guest for host secrets, power it off, then snapshot it.

        A hit or an unscannable guest raises before power off and before any snapshot."""
        self._require_vm("scan-down-snapshot")
        if not vbox.is_running(self.name):
            raise VMError(
                f"refusing to scan {self.name}: it is not running, so it cannot "
                "be scanned for host secrets (.env). Bring it up first.")
        self._assert_image_clean()
        self.down()
        self._take_snapshot_checked(name)

    def restore(self, name):
        self._require_vm("restore")
        vbox.restore_snapshot(self.name, name)
        self._invalidate()
        current = _current_snapshot(self.name)
        if current != name:
            raise VMError(
                f"restore readback: asked for snapshot {name!r} but "
                f"CurrentSnapshotName of {self.name} is {current!r}; the VM "
                "was NOT restored, do not trust its state")
        self._known_hosts_file().unlink(missing_ok=True)

    def baseline(self, snap="clean"):
        self._require_vm("baseline")
        if snap in self.snapshots():
            self.restore(snap)
            self.up()
            return "restored"
        self.up()
        self.provision()
        self.snapshot(snap)
        return "provisioned"

    _ASKPASS = (b'#!/bin/sh\n'
                b'case "$1" in Username*) echo x-access-token;; '
                b'*) cat "$(dirname "$0")/token";; esac\n')

    @staticmethod
    def _scrub(text, token):
        """Drop the PAT and any user:pass@ URL userinfo from git output."""
        text = re.sub(r"(https?://)[^/@\s]+@", r"\1***@", text)
        return text.replace(token, "***")

    def _git_with_token(self, git_cmd, token):
        """Run a git command that needs the PAT without it ever reaching a guest
        command line (ps shows argv): the token and a GIT_ASKPASS helper are
        uploaded over SFTP into a private temp dir, removed again on every path."""
        rc, out = self.run("umask 077 && mktemp -d")
        lines = out.strip().splitlines()
        d = lines[-1].strip() if lines else ""
        if rc != 0 or not d:
            raise VMError(f"could not create a private temp dir on {self.name} (rc {rc})")
        try:
            self.push_file(Path("askpass"), f"{d}/askpass", data=self._ASKPASS)
            self.push_file(Path("token"), f"{d}/token", data=token.encode())
            rc, out = self.run(f"chmod 700 {d}/askpass")
            if rc != 0:
                raise VMError(f"chmod of the askpass helper failed on {self.name} (rc {rc})")
            return self.run(f"GIT_ASKPASS={d}/askpass {git_cmd}")
        finally:
            rc, out = self.run(f"rm -rf {d}")
            if rc != 0:
                raise VMError(
                    f"could not remove {d} on {self.name} (rc {rc}); the token file "
                    f"may persist there: {out.strip()[-200:]}")

    def clone_himmel(self, ref="main", depth=1, dest=None):
        """Shallow-clone the private repo onto the guest. ref = branch/tag (not a SHA)."""
        if not re.fullmatch(r"[A-Za-z0-9._/][A-Za-z0-9._/-]*", ref):
            raise VMError(f"invalid ref {ref!r}: branch/tag characters only")
        if self.os != "ubuntu":
            raise VMError(
                f"clone_himmel on windows guest {self.name} is unsupported: the PAT "
                "could only reach git on a command line there")
        _load_dotenv_into_env(list(PAT_ENVS))
        token_key = next((k for k in PAT_ENVS if os.environ.get(k)), None)
        token = os.environ[token_key] if token_key else None
        if not token:
            raise VMError(f"required env key {' or '.join(PAT_ENVS)} not set (check primary .env)")
        url = f"https://github.com/{OWNER_REPO}.git"
        if dest is None:
            dest = "~/himmel"

        exists_rc, _ = self.run(f"test -e {dest}")
        if exists_rc == 0:
            self._update_existing_checkout(dest, ref, token, url)
            return dest

        rc, out = self._git_with_token(f"git clone --depth {depth} --branch {ref} {url} {dest}", token)
        if rc != 0:
            hint = ""
            if token_key == PAT_ENVS[1] and re.search(
                    r"not found|403|404|denied|authentication failed", out, re.I):
                hint = (f" [{token_key} is documented as a read-only token for public "
                        f"repos and may lack access to the private repo; try "
                        f"{PAT_ENVS[0]}]")
            raise VMError(f"git clone failed on {self.name} (rc {rc}): "
                          f"{self._scrub(out, token).strip()[-200:]}{hint}")
        return dest

    def _update_existing_checkout(self, dest, ref, token, url):
        """A leftover git checkout at dest (the baked-in one in suite-ready-v4) is
        fetched and detached at ref; a non-git or locally modified dest is refused."""
        rc, _ = self.run(f"git -C {dest} rev-parse --is-inside-work-tree")
        if rc != 0:
            raise VMError(f"clone dest {dest} already exists on {self.name} and is not a git checkout")
        rc, out = self.run(f"git -C {dest} status --porcelain --untracked-files=no")
        if rc != 0 or out.strip():
            raise VMError(f"clone dest {dest} on {self.name} has local changes; "
                          f"refusing to move it to {ref}")
        rc, out = self._git_with_token(f"git -C {dest} fetch --depth 1 {url} {ref}", token)
        if rc != 0:
            raise VMError(f"git fetch failed on {self.name} (rc {rc}): "
                          f"{self._scrub(out, token).strip()[-200:]}")
        rc, out = self.run(f"git -C {dest} checkout --detach --no-overwrite-ignore FETCH_HEAD")
        if rc != 0:
            raise VMError(f"git checkout failed on {self.name} (rc {rc}): {out.strip()[-200:]}")

    def provision(self):
        self._require_vm("provision")
        if self.os != "ubuntu":
            raise VMError(f"provision on {self.os} guest {self.name} is unsupported: "
                          "provisioning supports only ubuntu guests")
        root = _repo_root()
        env = {**os.environ, "PYTHONUTF8": "1"}
        argv = [sys.executable, str(root / "scripts/machine-setup/ubuntu-vm-setup.py"),
                "--vm-name", self.name]
        r = subprocess.run(argv, cwd=str(root), env=env)
        if r.returncode != 0:
            raise VMError(f"provision {self.name} failed (rc {r.returncode})")

    def sync_repo(self, local_root, dest="~/github/himmel",
                  excludes=(".git", "node_modules", ".claude/worktrees") + SECRET_EXCLUDES):
        """Stage a local checkout onto the guest via a tar-over-ssh pipe.

        Uses a KEY-BASED ssh subprocess (not paramiko) so the tar stream
        flows through a real OS pipe.
        """
        bash = "bash"
        local_fwd = str(local_root).replace("\\", "/")
        excludes = tuple(excludes) + tuple(e for e in SECRET_EXCLUDES if e not in excludes)
        exclude_flags = " ".join(shlex.quote(f"--exclude={e}") for e in excludes)
        if self.kind == "station":
            target = f"{self.user}@{self.host}" if self.user else self.host
            ssh_target = (f"-o BatchMode=yes -o StrictHostKeyChecking=accept-new "
                          f"{target}")
        else:
            key = os.path.expanduser("~/.ssh/id_ed25519").replace("\\", "/")
            known_hosts = self._known_hosts_file()
            known_hosts.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            os.close(os.open(known_hosts, os.O_CREAT | os.O_WRONLY, 0o600))
            os.chmod(known_hosts, 0o600)
            kh_opt = shlex.quote(f'UserKnownHostsFile="{known_hosts.as_posix()}"')
            ssh_target = (f"-p {self.port} -i {shlex.quote(key)} "
                          f"-o BatchMode=yes -o StrictHostKeyChecking=accept-new "
                          f"-o {kh_opt} "
                          f"{self.user}@127.0.0.1")
        try:
            secret_scan_cmd(dest, "full")
            guest_dest = _guest_path(dest)
        except VMError as e:
            raise EnvironmentError(str(e)) from e
        remote = f"mkdir -p {guest_dest} && tar xzf - -C {guest_dest}"
        pipe = (
            f"tar czf - {exclude_flags} -C {local_fwd} . "
            f"| ssh {ssh_target} {shlex.quote(remote)}"
        )
        argv = [bash, "-c", pipe]
        r = subprocess.run(argv, capture_output=True)
        if r.returncode != 0:
            stderr = r.stderr.decode(errors="replace") if isinstance(r.stderr, bytes) else str(r.stderr)
            raise EnvironmentError(
                f"sync_repo failed (rc {r.returncode}): {stderr.strip()[-200:]}")
        try:
            self.assert_guest_clean(dest, "full")
        except VMError as e:
            raise EnvironmentError(str(e)) from e
        return dest

    def install_plugin(self, marketplace_dir, plugin):
        """Install ONE marketplace plugin on the guest and verify presence.

        Steps (each via self.run, checking rc):
        1. Read the marketplace name from marketplace.json (parsed on the host).
        2. Register the marketplace with `claude plugin marketplace add`.
        3. Install the plugin via `claude plugin install <plugin>@<name> --scope user`
           (nonzero rc tolerated — the CLI may exit nonzero on already-installed).
        4. Verify via `claude plugin list` that <plugin>@<name> is present.

        Returns None on success. Raises EnvironmentError on any failure.
        """
        rc, out = self.run(f"cat {marketplace_dir}/.claude-plugin/marketplace.json")
        if rc != 0:
            raise EnvironmentError(
                f"failed to read marketplace.json from {marketplace_dir} (rc {rc}): {out.strip()[-200:]}")
        name = json.loads(out)["name"]

        rc, out = self.run(f"bash -lc 'claude plugin marketplace add {marketplace_dir}'")
        if rc != 0:
            raise EnvironmentError(
                f"claude plugin marketplace add failed (rc {rc}): {out.strip()[-200:]}")

        spec = f"{plugin}@{name}"
        self.run(f"bash -lc 'claude plugin install {spec} --scope user'")

        rc, out = self.run("bash -lc 'claude plugin list'")
        if rc != 0 or spec not in out:
            raise EnvironmentError(
                f"plugin {spec!r} not found after install (rc {rc}): {out.strip()[-200:]}")

    def drive_claude(self, prompt, cwd, timeout=600):
        """Drive an interactive claude session on the guest VM.

        Steps (each via self.run):
        1. Locate the claude binary — raises EnvironmentError if absent.
        2. Resolve cwd to an absolute guest path via `cd … && pwd` — raises
           EnvironmentError on failure (~ expansion must happen on the guest
           so that the trust-seed cd can operate in double-quotes).
        3. Pre-seed workspace trust (non-fatal — ignore rc).
        4. Launch: timeout --signal=KILL … bash -lc '…' and return (rc, out).
           rc 124 = guest timeout kill; caller decides whether to retry/raise.

        Positional prompt (not -p/--print) keeps the invocation non-headless
        and billing-safe.
        """
        rc, claude_path = self.run("bash -lc 'command -v claude'")
        if rc != 0 or not claude_path.strip():
            raise EnvironmentError(
                "claude not found on guest (command -v claude failed or returned empty)")
        claude_bin = claude_path.strip()

        rc, abscwd = self.run(f"cd {cwd} && pwd")
        if rc != 0:
            raise EnvironmentError(
                f"could not resolve cwd {cwd!r} on guest (rc {rc}): {abscwd.strip()[-200:]}")
        abscwd = abscwd.strip()

        self.run(f"bash ~/github/himmel/scripts/lib/ensure-workspace-trust.sh {abscwd}")

        inner = f"cd {abscwd} && {claude_bin} {shlex.quote(prompt)} --dangerously-skip-permissions < /dev/null"
        outer = f"timeout --signal=KILL {timeout} bash -lc {shlex.quote(inner)}"
        return self.run(outer)

    @staticmethod
    def _safe_guest_path(p, what):
        """Charset-validate a guest path interpolated into a shell command.

        Guest paths must stay unquoted so the guest shell expands `~`
        (drive_claude's documented constraint), so injection is prevented by
        VALIDATION instead — same pattern as clone_himmel's ref check.
        """
        if not re.fullmatch(r"[A-Za-z0-9._/~-]+", str(p)):
            raise VMError(
                f"{what} {p!r}: guest-path characters only "
                "([A-Za-z0-9._/~-]; no spaces or shell metacharacters)")
        return str(p)

    def push_file(self, local, remote, data=None, skip_if_exists=False):
        """Copy ONE local file (or `data` bytes) to the guest via SFTP,
        atomically: upload to a hidden temp name in the destination dir, then
        posix_rename() into place (mkdir -p the parent first).

        Refuses `.env*` basenames — the same secrets rule sync_repo enforces
        with tar excludes (VM creds + the GitHub PAT must never land on the
        guest). `remote` may use `~` — the parent dir is resolved to an
        absolute guest path first (SFTP does not expand `~`).

        `data`, if given, uploads exactly those bytes instead of re-reading
        `local` from disk — closes a TOCTOU window for callers (trigger_claude)
        that already computed a content digest from bytes read once: without
        this, an edit to `local` between the digest read and this call would
        upload bytes that no longer match the digest `remote` was tagged with.
        `local` is still used for the `.env*` basename guard and (when `data`
        is None) the existence check.

        `skip_if_exists=True` (trigger_claude's digest-addressed inbox paths
        only — a plain `push` overwrites unconditionally) skips the upload
        entirely when `remote` already exists on the guest: the path already
        encodes the content digest, so same path implies same content, and
        skipping removes the rewrite window a same-digest retry would
        otherwise open on a file an already-armed job may be reading.

        Returns the absolute remote path.
        """
        lp = Path(local)
        if data is None and not lp.is_file():
            raise VMError(f"push_file: local file not found: {local}")
        if lp.name.startswith(".env") or any(
                fnmatch.fnmatchcase(lp.name, g) for g in SECRET_EXCLUDES):
            raise VMError(
                "push_file: refusing to push a secret-bearing file "
                f"({'/'.join(SECRET_EXCLUDES)}) to the guest")
        self._safe_guest_path(remote, "push_file: remote")
        remote_dir, _, remote_name = str(remote).rpartition("/")
        if not remote_dir:
            remote_dir = "~"
        if not remote_name:
            remote_name = lp.name
        try:
            rc, out = self.run(f"mkdir -p {remote_dir} && cd {remote_dir} && pwd")
        except Exception as e:
            raise VMError(f"push_file: mkdir -p {remote_dir} failed on {self.name}: {e}") from e
        if rc != 0:
            raise VMError(
                f"push_file: mkdir -p {remote_dir} failed on {self.name} "
                f"(rc {rc}): {out.strip()[-200:]}")
        absdir = out.strip().splitlines()[-1].strip()
        absremote = f"{absdir}/{remote_name}"
        if skip_if_exists:
            try:
                exists_rc, _ = self.run(f"test -f {absremote}")
            except Exception as e:
                raise VMError(
                    f"push_file: existence check for {absremote} failed on {self.name}: {e}") from e
            if exists_rc == 0:
                return absremote
        if data is None:
            data = lp.read_bytes()
        tmp_remote = f"{absdir}/.{remote_name}.tmp-{uuid.uuid4().hex[:8]}"
        sftp = self.ssh().open_sftp()
        try:
            try:
                sftp.putfo(io.BytesIO(data), tmp_remote)
            except Exception as e:
                raise VMError(f"push_file: upload to {self.name} failed ({tmp_remote}): {e}") from e
            try:
                sftp.posix_rename(tmp_remote, absremote)
            except Exception as e:
                raise VMError(f"push_file: rename to {absremote} failed on {self.name}: {e}") from e
        finally:
            sftp.close()
        return absremote

    def trigger_claude(self, handover, cwd=None,
                       when=None, timeout=600, inbox="~/handover-inbox",
                       long_gap=False):
        """Fire a claude session ON the guest from a HOST handover file
        (the host->VM session-trigger seam).

        Delivers the handover via push_file, then either:
        - when=None: drives an immediate bounded session (drive_claude, which
          keeps the positional-prompt billing guard) whose prompt tells claude
          to load the delivered handover; returns its (rc, out) verbatim
          (rc 124 = guest timeout kill, caller decides).
        - when=<time>: arms the GUEST's own scheduler through the guest
          checkout's arm-resume.sh (Linux at/atd backend — never a hand-rolled
          scheduler). Raises VMError if arming fails; returns
          (0, out) on success.

        cwd=None (sentinel, codex-adv CR): the caller did NOT ask for a
        specific resume cwd. Locating arm-resume.sh (which checkout to `cd`
        into to find the script) is a separate concern from resume ROUTING —
        so a default checkout is still used to find the script, but --cwd is
        NOT passed to arm-resume.sh, letting its own priority run as designed
        (1. --cwd, 2. resume_cwd: frontmatter, 3. auto-detect). Passing --cwd
        unconditionally would hard-fail a resume_worktree: handover (--cwd and
        --worktree are mutually exclusive in arm-resume.sh) and silently
        override resume_cwd: frontmatter on every other one. Only an
        EXPLICITLY passed cwd is forwarded as --cwd.

        The guest session runs on the guest's own claude login (its own quota)
        and commits with the guest's own credentials. Single-writer stays with
        the caller: do not trigger a ticket another writer owns.

        long_gap: forward arm-resume.sh's --long-gap so a far
          --at TIME (more than 60 min out) does not trip the long-gap guard
          (rc 9). Only meaningful for a SCHEDULED arm (when is set); passing it
          with when=None raises VMError rather than silently ignoring a flag
          the caller believes is in effect.
        """
        locate_cwd = cwd if cwd is not None else "~/Documents/github/himmel"  # leak-allow: hostname default guest working dir for the private repo checkout
        if long_gap and when is None:
            raise VMError(
                "trigger_claude: long_gap=True requires a scheduled arm (when=...)")
        self._safe_guest_path(locate_cwd, "trigger_claude: cwd")
        src = Path(handover).resolve()
        if not src.is_file():
            raise VMError(f"trigger: handover file not found: {handover}")
        data = src.read_bytes()
        tag = hashlib.sha1(str(src).encode()).hexdigest()[:8]
        digest = hashlib.sha1(data).hexdigest()[:8]
        guest_handover = self.push_file(
            handover, f"{inbox}/{tag}-{digest}-{src.name}",
            data=data, skip_if_exists=True)
        if when is None:
            prompt = (f"Resume from handover: load {guest_handover} and "
                      f"execute its cold-start instructions.")
            return self.drive_claude(prompt, cwd=locate_cwd, timeout=timeout)
        arm = (f"cd {locate_cwd} && bash scripts/handover/arm-resume.sh"
               f" --time {shlex.quote(when)}"
               f" --handover {shlex.quote(guest_handover)}"
               f" --source-key {tag}")
        if cwd is not None:
            arm += f" --cwd {cwd}"
        if long_gap:
            arm += " --long-gap"
        try:
            rc, out = self.run(f"bash -lc {shlex.quote(arm)}", timeout=120)
        except Exception as e:
            raise VMError(f"arm-resume on {self.name} failed: {e}") from e
        if rc != 0:
            raise VMError(
                f"arm-resume on {self.name} failed (rc {rc}): {out.strip()[-300:]}")
        return rc, out

    def run_e2e(self):
        self._require_vm("e2e")
        if self.os != "ubuntu":
            raise NotImplementedError(
                "run_e2e is Ubuntu-only today")
        root = Path(__file__).resolve().parents[2]
        ident = os.path.expanduser("~/.ssh/id_ed25519").replace("\\", "/")
        argv = ["bash", "scripts/test-install-symmetry-vm.sh",
                f"{self.user}@localhost", str(self.port), ident]
        r = subprocess.run(argv, cwd=str(root))
        return r.returncode


_TART_GUESTS = {
    "mac_tahoe": {"os": "macos", "image": "tahoe-dev-base"},
}
_TART_CAP_CPU, _TART_CAP_MEM_MB = 4, 8192
_TART_MAX_MACOS_RUNNING = 2
_TART_SNAP_SEP = "--snap-"
_TART_SNAP_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")


def _tart_guests():
    """Guests the tart backend serves: the built-ins plus the file named by
    HIMMEL_TART_GUESTS (default ~/.himmel/vm/tart.json), shaped
    `{"<name>": {"os": "macos"|"ubuntu", "image": "<local tart image>"}}`.
    A name there that is also a VirtualBox registry name takes over on Darwin only."""
    guests = dict(_TART_GUESTS)
    f = Path(os.environ.get("HIMMEL_TART_GUESTS")
             or os.path.expanduser("~/.himmel/vm/tart.json"))
    try:
        extra = json.loads(f.read_text())
    except FileNotFoundError:
        return guests
    except ValueError as e:
        raise VMError(f"{f}: not valid JSON: {e}") from e
    if not isinstance(extra, dict) or not all(
            isinstance(v, dict) and v.get("os") and v.get("image") for v in extra.values()):
        raise VMError(f"{f}: want {{name: {{os, image}}}} entries")
    for name, spec in extra.items():
        if platform.system() == "Darwin" or name not in _load_registry():
            guests[name] = spec
    return guests


class TartVM(VM):
    """A test VM on Apple silicon through `tart` (macOS guest, or a Linux guest).

    The tart VM `<prefix><name>` (prefix: HIMMEL_TART_PREFIX, default `himmel-`)
    is a clone of the golden image the guest names; the golden is never run or
    changed. Capped at 4 vCPU / 8 GB. tart has no snapshots, so a snapshot is a
    CLONE: `snapshot NAME` scans the guest, stops it, clones it to
    `<vm>--snap-NAME` and starts it again if it was running; `restore NAME`
    (alias `revert`) deletes the working VM and clones the snapshot back over it,
    leaving it stopped. A guest is reached over SSH as `admin` with the key
    ~/.ssh/tart_vm_ed25519 (HIMMEL_TART_KEY); there is no guest agent, so
    `tart exec` is not used. Apple's licence allows two macOS VMs at a time per
    Mac, and `up` refuses a third running VM. It passes no vm-lease, which
    tracks VirtualBox VMs only, and `sudo` runs as `sudo -n` (the images give
    admin passwordless sudo).
    """

    def __init__(self, name, spec):
        self.name = name
        self.os = spec["os"]
        self.kind = "tart"
        self.auth = "key"
        self.image = spec["image"]
        self.vm = os.environ.get("HIMMEL_TART_PREFIX", "himmel-") + name
        if self.vm == self.image:
            raise VMError(f"working VM {self.vm!r} is the golden image {self.image!r}; "
                          "set HIMMEL_TART_PREFIX so the two differ")
        self.host = None
        self.port = None
        self.user = spec.get("user", "admin")
        self.password = None
        self.repo_path = None
        self._client = None

    @staticmethod
    def _exe():
        exe = shutil.which("tart") or (
            "/opt/homebrew/bin/tart" if os.access("/opt/homebrew/bin/tart", os.X_OK) else None)
        if exe is None:
            raise VMError("tart not found: install it on the Mac (brew install cirruslabs/cli/tart)")
        return exe

    def _tart(self, *args, timeout=600):
        try:
            r = subprocess.run([self._exe(), *args], stdin=subprocess.DEVNULL,
                               capture_output=True, text=True, timeout=timeout)
        except subprocess.TimeoutExpired:
            raise VMError(f"tart {args[0]} timed out after {timeout}s") from None
        if r.returncode != 0:
            raise VMError(f"tart {' '.join(args[:2])} rc {r.returncode}: {r.stderr.strip()[-300:]}")
        return r.stdout

    def _list(self):
        try:
            rows = json.loads(self._tart("list", "--source", "local", "--format", "json"))
            return {r["Name"]: bool(r.get("Running")) for r in rows}
        except (ValueError, KeyError, TypeError) as e:
            raise VMError(f"readback failed: tart list printed no VM list: {e}") from e

    def _running(self):
        return self._list().get(self.vm, False)

    def _snap_vm(self, name):
        if not _TART_SNAP_RE.fullmatch(name):
            raise VMError(f"snapshot name {name!r}: letters, digits, . _ - only")
        return self.vm + _TART_SNAP_SEP + name

    def _ip(self, wait=0):
        out = self._tart("ip", self.vm, "--wait", str(wait), timeout=wait + 60).strip()
        if not re.fullmatch(r"(?:[0-9]{1,3}\.){3}[0-9]{1,3}", out):
            raise VMError(f"tart ip {self.vm} printed no IPv4 address: {out[-80:]!r}")
        return out

    def _wait_ssh(self, boot):
        deadline = time.monotonic() + boot
        ip = self._ip(wait=boot)
        while True:
            try:
                with socket.create_connection((ip, 22), timeout=5) as s:
                    s.settimeout(5)
                    banner = s.recv(128).decode(errors="replace").strip()
                if banner.startswith("SSH-"):
                    return banner
            except OSError:
                pass
            if time.monotonic() > deadline:
                raise VMError(f"{self.vm} ({ip}) did not answer ssh within {boot}s")
            time.sleep(2)

    def _lease(self, verb):
        return None

    def up(self):
        listed = self._list()
        if not listed.get(self.vm):
            if self.os == "macos" and sum(listed.values()) >= _TART_MAX_MACOS_RUNNING:
                raise VMError(f"refusing to start {self.vm}: {sum(listed.values())} VMs already "
                              f"run (Apple's licence allows {_TART_MAX_MACOS_RUNNING} macOS VMs per Mac)")
            if self.vm not in listed:
                if self.image not in listed:
                    raise VMError(f"golden image {self.image!r} is not a local tart image; "
                                  "build it first (docs/setup/vms.md, Mac VMs)")
                self._tart("clone", self.image, self.vm, timeout=1800)
                try:
                    self._tart("set", self.vm, "--cpu", str(_TART_CAP_CPU),
                               "--memory", str(_TART_CAP_MEM_MB))
                except VMError:
                    self._tart("delete", self.vm, timeout=300)
                    raise
            self._proc = subprocess.Popen([self._exe(), "run", "--no-graphics", "--no-audio", "--no-clipboard", self.vm],
                             stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL, start_new_session=True)
        banner = self._wait_ssh(int(os.environ.get("HIMMEL_TART_BOOT_TIMEOUT", "300")))
        if not self._running():
            raise VMError(f"up readback: {self.vm} is not running")
        return banner

    def ensure_up(self):
        return None if self._running() else self.up()

    def down(self, graceful=True):
        self._invalidate()
        if self._running():
            self._tart("stop", self.vm, "--timeout", "60", timeout=180)
        if self._running():
            raise VMError(f"down readback: {self.vm} is still running")

    def snapshots(self):
        pre = self.vm + _TART_SNAP_SEP
        return sorted(n[len(pre):] for n in self._list() if n.startswith(pre))

    def snapshot(self, name, skip_secret_scan=False):
        snap = self._snap_vm(name)
        if snap in self._list():
            raise VMError(f"snapshot {name!r} of {self.vm} already exists; remove it with "
                          f"`tart delete {snap}` first")
        was_running = self._running()
        if skip_secret_scan:
            print(f"WARNING: snapshot {name!r} of {self.name} taken WITHOUT the "
                  "secret scan (--no-secret-scan)", file=sys.stderr)
        elif not was_running:
            raise VMError(
                f"refusing to snapshot {self.vm}: it is not running, so it cannot be scanned "
                "for host secrets (.env). Bring it up first, or pass --no-secret-scan.")
        else:
            self._assert_image_clean()
        self.down()
        self._tart("clone", self.vm, snap, timeout=1800)
        if snap not in self._list():
            raise VMError(f"snapshot readback: {snap} was NOT created")
        if was_running:
            self.up()

    def restore(self, name):
        snap = self._snap_vm(name)
        if snap not in self._list():
            raise VMError(f"no snapshot {name!r} of {self.vm}; have: {', '.join(self.snapshots()) or 'none'}")
        self.down()
        if self.vm in self._list():
            self._tart("delete", self.vm, timeout=300)
        self._tart("clone", snap, self.vm, timeout=1800)
        listed = self._list()
        if self.vm not in listed or listed[self.vm]:
            raise VMError(f"restore readback: {self.vm} is missing or running; do not trust its state")
        self._known_hosts_file().unlink(missing_ok=True)

    revert = restore

    def ssh(self):
        if self._client is not None:
            return self._client
        try:
            import paramiko
        except ImportError:
            raise VMError("missing dependency paramiko: " + _DEPS_HINT) from None
        key = os.path.expanduser(os.environ.get("HIMMEL_TART_KEY") or "~/.ssh/tart_vm_ed25519")
        client = paramiko.SSHClient()
        client.set_missing_host_key_policy(paramiko.AutoAddPolicy())
        try:
            client.connect(hostname=self._ip(), port=22, username=self.user,
                           key_filename=key, timeout=10)
        except Exception as e:
            raise VMError(f"ssh to {self.vm} failed: {e}") from e
        self._client = client
        return client

    def run(self, cmd, sudo=False, timeout=300):
        if sudo:
            cmd = f"sudo -n bash -c {shlex.quote(cmd)}"
        return super().run(cmd, sudo=False, timeout=timeout)

    def _assert_test_vm(self):
        if not self._running():
            raise VMError(f"{self.name!r} is not running; boot it with `vmsdk.py {self.name} up` "
                          "or `restore` first")

    def provision(self):
        raise NotImplementedError("a tart golden image is built by hand (docs/setup/vms.md, Mac VMs)")

    def run_e2e(self):
        raise NotImplementedError("run_e2e is Ubuntu VirtualBox only today")


def open_vm(name, registry_path=None):
    """The backend for `name`: tart for a tart guest, else the VirtualBox VM."""
    spec = _tart_guests().get(name)
    return TartVM(name, spec) if spec else VM(name, registry_path)


_USAGE = ("usage: vmsdk.py <vm> "
          "<up|down|snapshot NAME [--no-secret-scan]|scan-down-snapshot NAME|restore|revert NAME|audit-base NAME|baseline NAME|clone [REF]|provision|e2e|"
          "push FILE [DEST]|usage|"
          "exec [--sudo] [--timeout N] -- CMD...|"
          "trigger HANDOVER [--at TIME] [--cwd DIR] [--long-gap] [--timeout N]>")


def _parse_exec_args(rest):
    """Parse `exec [--sudo] [--timeout N] -- CMD...`; ValueError when malformed."""
    if "--" not in rest:
        raise ValueError("missing `--` before the command")
    flags, cmd = rest[:rest.index("--")], rest[rest.index("--") + 1:]
    if not cmd:
        raise ValueError("no command after `--`")
    kw, i = {}, 0
    while i < len(flags):
        if flags[i] == "--sudo":
            kw["sudo"] = True
            i += 1
        elif flags[i] == "--timeout" and i + 1 < len(flags) and flags[i + 1].isdigit() \
                and int(flags[i + 1]) > 0:
            kw["timeout"] = int(flags[i + 1])
            i += 2
        else:
            raise ValueError(f"unknown or incomplete flag {flags[i]!r}")
    return " ".join(cmd), kw


def _parse_trigger_args(rest):
    """Parse `trigger HANDOVER [--at TIME] [--cwd DIR] [--long-gap] [--timeout N]`.

    Returns (handover, kwargs) or raises ValueError on a malformed flag.
    --long-gap is a bare flag (forwards arm-resume.sh's --long-gap
    past the long-gap guard) and is only valid alongside --at; on its own it
    raises ValueError so the CLI surfaces exit 2 rather than arming an immediate
    drive with a meaningless flag.
    """
    handover, opts, kw = rest[0], rest[1:], {}
    i = 0
    while i < len(opts):
        flag = opts[i]
        if flag == "--long-gap":
            kw["long_gap"] = True
            i += 1
            continue
        if i + 1 >= len(opts):
            raise ValueError(f"missing value for {flag}")
        val = opts[i + 1]
        if flag == "--at":
            kw["when"] = val
        elif flag == "--cwd":
            kw["cwd"] = val
        elif flag == "--timeout":
            kw["timeout"] = int(val)
        else:
            raise ValueError(f"unknown flag {flag}")
        i += 2
    if kw.get("long_gap") and "when" not in kw:
        raise ValueError(
            "--long-gap requires --at TIME (it modifies a scheduled arm only)")
    return handover, kw


def main(argv):
    if len(argv) < 2:
        print(_USAGE, file=sys.stderr)
        return 2
    name, cmd, rest = argv[0], argv[1], argv[2:]
    try:
        vm = open_vm(name)
    except VMError as e:
        if cmd == "usage":
            print(e, file=sys.stderr)
            print("unknown")
            return 0
        print(e, file=sys.stderr)
        return 2

    try:
        if cmd == "up":
            print(vm.up())
        elif cmd == "down":
            vm.down()
        elif cmd == "snapshot" and rest:
            vm.snapshot(rest[0], skip_secret_scan="--no-secret-scan" in rest[1:])
        elif cmd == "scan-down-snapshot" and rest:
            vm.scan_down_snapshot(rest[0])
        elif cmd in ("restore", "revert") and rest:
            vm.restore(rest[0])
        elif cmd == "audit-base" and rest:
            vm.audit_base(rest[0])
        elif cmd == "baseline" and rest:
            print(vm.baseline(rest[0]))
        elif cmd == "clone":
            vm._assert_test_vm()
            print(vm.clone_himmel(ref=rest[0] if rest else "main"))
        elif cmd == "provision":
            vm.provision()
        elif cmd == "e2e":
            return vm.run_e2e()
        elif cmd == "push" and rest:
            dest = rest[1] if len(rest) > 1 else f"~/handover-inbox/{Path(rest[0]).name}"
            print(vm.push_file(rest[0], dest))
        elif cmd == "usage":
            print(vm.guest_usage_percent())
        elif cmd == "exec":
            try:
                guest_cmd, kw = _parse_exec_args(rest)
            except ValueError as e:
                print(f"exec: {e}", file=sys.stderr)
                print(_USAGE, file=sys.stderr)
                return 2
            rc, out = vm.guest_exec(guest_cmd, **kw)
            print(out, end="" if out.endswith("\n") else "\n")
            return rc
        elif cmd == "trigger" and rest:
            try:
                handover, kw = _parse_trigger_args(rest)
            except ValueError as e:
                print(f"trigger: {e}", file=sys.stderr)
                print(_USAGE, file=sys.stderr)
                return 2
            rc, out = vm.trigger_claude(handover, **kw)
            print(out)
            return rc
        else:
            print(_USAGE, file=sys.stderr)
            return 2
    except NotImplementedError as e:
        print(e, file=sys.stderr)
        return 4
    except VMError as e:
        print(e, file=sys.stderr)
        return 1
    except EnvironmentError as e:
        print(e, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
