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

Stdlib + paramiko + python-dotenv (already deps of the *-vm-setup.py scripts;
invoke via `uv run scripts/lib/vmsdk.py`, which reads the bounded PEP 723
block above). Loopback-only for VM entries. Reads SSH creds from the PRIMARY
checkout's .env (the gitignored .env is NOT copied into worktrees, so it is
resolved via the parent of `git rev-parse --git-common-dir`, matching
scripts/lib/load-dotenv.sh).

CLI: python scripts/lib/vmsdk.py <vm> <up|down|snapshot NAME [--no-secret-scan]|scan-down-snapshot NAME|restore NAME|audit-base NAME|
                                      baseline NAME|clone [REF]|provision|e2e|
                                      push FILE [DEST]|usage|
                                      trigger HANDOVER [--cwd DIR] [--timeout N]>
"""
import contextlib
import datetime
import errno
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
import threading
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
    lane = "(codex-exec)"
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


_MAC_CLAUDE_PROBE = (
    "zsh -lc 'command -v claude' || for p in \"$HOME/.local/bin/claude\" "
    "/opt/homebrew/bin/claude /usr/local/bin/claude; do "
    "[ -x \"$p\" ] && { echo \"$p\"; break; }; done")
_MAC_TIMEOUT = (
    "$t=shift; $p=fork; die unless defined $p; if(!$p){setpgrp; exec @ARGV; exit 127} "
    "$SIG{ALRM}=sub{kill 9,-$p; waitpid $p,0; exit 124}; alarm $t; waitpid $p,0; "
    "exit($?&127 ? 128+($?&127) : $?>>8)")


def _openrouter_key():
    """This computer's OpenRouter test key: a test machine never signs in to Claude."""
    name, lib = "OPENROUTER_TEST_API_KEY", Path(__file__).resolve().parent
    r = subprocess.run(
        [str(lib / "himmel-secrets"), "exec", "--require", "--keys", name, "--root", str(lib.parent.parent),
         "--", "bash", "-c", 'printf %s "$OPENROUTER_TEST_API_KEY"'],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, check=False)
    if r.returncode != 0 or not r.stdout:
        raise VMError(f"a Claude session on a test machine runs on OpenRouter: store the key on this computer with scripts/lib/himmel-secrets put {name}, then start it again")
    return r.stdout


_OPENROUTER_START = (
    "IFS= read -r ANTHROPIC_AUTH_TOKEN; "
    "if [ -e ~/.claude/.credentials.json ]; then "
    'echo "a Claude login is stored on this test machine; remove it there: claude auth logout" >&2; exit 4; fi; '
    "export ANTHROPIC_AUTH_TOKEN ANTHROPIC_BASE_URL=https://openrouter.ai/api ANTHROPIC_API_KEY= "
    + " ".join(f"{n}=MODEL_NAME" for n in (
        "ANTHROPIC_MODEL", "ANTHROPIC_DEFAULT_OPUS_MODEL", "ANTHROPIC_DEFAULT_SONNET_MODEL",
        "ANTHROPIC_DEFAULT_HAIKU_MODEL", "CLAUDE_CODE_SUBAGENT_MODEL"))
    + "; ")


def _openrouter_model():
    return subprocess.run(
        ["node", str(Path(__file__).resolve().parent / "supported-models.cjs"),
         "resolve", "--model", "haiku", "--provider", "openrouter"],
        stdout=subprocess.PIPE, text=True, check=True).stdout.strip()


class GuestSilent(TimeoutError):
    def __init__(self, seconds, output):
        super().__init__(f"cut off: the command printed nothing for {seconds} s. What it had printed is kept. "
                         "It may still run on the guest; a longer silence is allowed with --timeout N")
        self.output = output


class VMError(RuntimeError):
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
    except ImportError as err:
        raise VMError("missing dependency python-dotenv: " + _DEPS_HINT) from err
    values = dotenv_values(_env_path(), interpolate=False)
    for key in keys:
        if values.get(key) is not None:
            os.environ.setdefault(key, values[key])


_POOL_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")


def _vm_config():
    cfg = Path(os.environ.get("HIMMEL_VM_MODE_CONFIG") or Path.home() / ".himmel" / "config.json")
    if not (cfg.exists() or cfg.is_symlink()):
        return {}
    try:
        j = json.loads(cfg.read_text())
    except (OSError, ValueError) as e:
        raise VMError(f"cannot read {cfg}: {e}") from e
    v = j.get("vm", {}) if isinstance(j, dict) else None
    if not isinstance(v, dict):
        raise VMError(f"{cfg}: vm is not a JSON object")
    return v


def _pool_config():
    pool = _vm_config().get("pool", {})
    if not isinstance(pool, dict):
        raise VMError("vm.pool is not a JSON object")
    out = {"source": "ubuntu_new", "snapshot": "suite-ready-v4", "prefix": "himmel-ar-", "max": "2"}
    for k in ("source", "snapshot", "prefix"):
        if k in pool:
            if not isinstance(pool[k], str) or not _POOL_NAME.fullmatch(pool[k]):
                raise VMError(f"vm.pool.{k} is not a plain name")
            out[k] = pool[k]
    if "max" in pool:
        m = pool["max"]
        if isinstance(m, bool) or not isinstance(m, int) or m < 1:
            raise VMError("vm.pool.max is not a positive integer")
        out["max"] = str(m)
    out["source"] = os.environ.get("HIMMEL_VM_AR_SOURCE_VM") or out["source"]
    out["snapshot"] = os.environ.get("HIMMEL_VM_AR_SNAPSHOT") or out["snapshot"]
    out["max"] = os.environ.get("HIMMEL_VM_AR_MAX") or out["max"]
    return out


def _load_registry(path=None):
    if path:
        return json.loads(Path(path).read_text())
    reg = json.loads(_REGISTRY.read_text())
    extra = _vm_config().get("registry", {})
    if not isinstance(extra, dict) or not all(
            isinstance(v, dict) and isinstance(v.get("os"), str) and v["os"].strip()
            and type(v.get("ssh_port")) is int and 0 < v["ssh_port"] < 65536 for v in extra.values()):
        raise VMError("vm.registry must map names to objects with a non-empty os and an integer ssh_port 1..65535")
    creds = {k: v for k, v in reg.get("ubuntu_new", {}).items() if k in ("user", "user_env", "pass_env")}
    for name, v in extra.items():
        spec = {**reg.get(name, creds), **v}
        if "user_env" in v and "user" not in v:
            spec.pop("user", None)
        reg[name] = spec
    return reg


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


_BVL_CLONE = re.compile(r"himmel-bvl-([1-9][0-9]*)")
_CLONE_CREATOR = {"ar": "scripts/vm/after-report.sh", "bvl": "scripts/vm/builder-vm-loop.sh"}


def _ar_clone_spec(name, reg):
    """Registry-shaped spec for a clone of its source VM (<vm.pool.prefix><n> or himmel-bvl-<n>), else None.

    The pool clones come from scripts/vm/after-report.sh and
    himmel-bvl-1..HIMMEL_VM_BVL_MAX from scripts/vm/builder-vm-loop.sh. Both get
    a loopback NAT rule to guest port 22 on an allocated port, so the port is
    read back from the registered VM; user and password come from the source
    VM's entry. The pool clones vm.pool.source; the loop clones
    HIMMEL_VM_AR_SOURCE_VM (default ubuntu_new).
    """
    pool = _pool_config()
    m = re.fullmatch(re.escape(pool["prefix"]) + r"([1-9][0-9]*)", name)
    source = "ubuntu_new"
    if m:
        kind, max_env, clone_max = "ar", "HIMMEL_VM_AR_MAX", pool["max"]
        source = pool["source"]
    else:
        m = _BVL_CLONE.fullmatch(name)
        kind, max_env, clone_max = "bvl", "HIMMEL_VM_BVL_MAX", os.environ.get("HIMMEL_VM_BVL_MAX", "2")
        if not m:
            return None
        source = os.environ.get("HIMMEL_VM_AR_SOURCE_VM") or source
    if source not in reg:
        return None
    if not clone_max.isdigit() or int(clone_max) < 1:
        raise VMError(f"{max_env} must be a positive integer, got {clone_max!r}")
    if int(m.group(1)) > int(clone_max):
        return None
    try:
        forwards = vbox.get_forwards(name)
    except vbox.VBoxError as e:
        raise VMError(f"cannot read the NAT rules of {name}: {e}") from e
    ports = [int(f[3]) for f in forwards
             if f[1].lower() == "tcp" and f[2] in ("", "127.0.0.1") and f[5] == "22"]
    if not ports:
        raise VMError(f"{name} has no loopback NAT rule to guest port 22; "
                      f"re-run {_CLONE_CREATOR[kind]} to create it")
    spec = {k: v for k, v in reg[source].items() if k != "ssh_port"}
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
        self._client = None
        self.port = spec["ssh_port"]
        self.host = HOST
        _load_dotenv_into_env([spec["pass_env"]] + ([] if spec.get("user") else [spec["user_env"]]))
        self.user = spec.get("user") or self._req_env(spec["user_env"])
        self.password = self._req_env(spec["pass_env"])

    @staticmethod
    def _req_env(key):
        val = os.environ.get(key)
        if not val:
            raise VMError(f"required env key {key!r} not set (check primary .env)")
        return val

    def up(self):
        vbox.ensure_running(self.name)
        banner = vbox.wait_for_ssh(self.host, self.port)
        if self.name not in _running_vms():
            raise VMError(f"up readback: {self.name} is not in `list runningvms`")
        self._lease("take")
        return banner

    def ensure_up(self):
        try:
            with socket.create_connection((self.host, self.port), timeout=3):
                return None
        except OSError:
            return self.up()

    def down(self, graceful=True):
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
        value = _live_test_value()
        return cmd if value is None else f"export HIMMEL_JIRA_LIVE_TEST={shlex.quote(value)}; {cmd}"

    def run(self, cmd, sudo=False, timeout=300, stdin=None):
        if sudo and stdin is not None:
            raise VMError("stdin is not supported with sudo")
        cmd = self._live_test_cmd(cmd)
        client = self.ssh()
        if sudo:
            wrapped = f"echo '{self.password}' | sudo -S bash -c {repr(cmd)}"
            _in, out, _err = client.exec_command(wrapped, get_pty=True, timeout=timeout)
            text = self._read_all(out, _err, timeout)
            return out.channel.recv_exit_status(), text
        _in, out, err = client.exec_command(cmd, timeout=timeout)
        if stdin is not None:
            return self._run_with_input(out.channel, stdin, timeout)
        text = self._read_all(out, err, timeout)
        return out.channel.recv_exit_status(), text

    @staticmethod
    def _run_with_input(channel, data, timeout):
        channel.set_combine_stderr(True)
        send_errors, output = [], []

        def send():
            try:
                if data:
                    channel.sendall(data)
                channel.shutdown_write()
            except Exception as e:
                send_errors.append(e)

        writer = threading.Thread(target=send)
        writer.start()
        try:
            while chunk := channel.recv(65536):
                output.append(chunk)
            rc = channel.recv_exit_status()
        except socket.timeout as e:
            raise GuestSilent(timeout, b"".join(output).decode(errors="replace")) from e
        finally:
            try:
                with contextlib.suppress(EOFError):
                    channel.close()
            finally:
                writer.join()
        if rc == 0 and send_errors:
            raise VMError(f"could not send all stdin to the guest: {send_errors[0]}") from send_errors[0]
        return rc, b"".join(output).decode(errors="replace")

    @staticmethod
    def _read_all(out, err, timeout):
        text, warnings, ended = [], [], False
        while not ended:
            try:
                while chunk := out.channel.recv(65536):
                    text.append(chunk)
                warnings.append(err.read())
                ended = True
            except socket.timeout as e:
                if not err.channel.recv_stderr_ready():
                    raise GuestSilent(timeout, b"".join(text + warnings).decode(errors="replace")) from e
                while err.channel.recv_stderr_ready():
                    warnings.append(err.channel.recv_stderr(65536))
        return b"".join(text + warnings).decode(errors="replace")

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

        Refused unless it is an ubuntu VirtualBox guest, is in
        `list runningvms`, and VirtualBox itself forwards the registry port on
        the loopback to guest port 22. A port that belongs to something else on
        the station (its own sshd, another service) therefore never passes.
        """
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

    def guest_exec(self, cmd, sudo=False, timeout=300, stdin=None):
        """Run `cmd` in this test VM after `_assert_test_vm`.

        Every command is appended to ~/.himmel/vm/guest-exec.log
        (HIMMEL_GUEST_EXEC_LOG overrides) as one JSON line with its outcome
        (rc, error or refused); a command that ran is logged as sent, with
        the live-test marker `run` puts in front of it. Returns (rc, output) like `run`.
        """
        log = Path(os.environ.get("HIMMEL_GUEST_EXEC_LOG")
                   or os.path.expanduser("~/.himmel/vm/guest-exec.log"))
        logged = cmd
        data = None

        def record(status):
            stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
            row = {"v": 1, "ts": stamp, "host": socket.gethostname(), "source": "vmsdk",
                   "kind": "guest-exec", "vm": self.name, "sudo": int(sudo),
                   "status": status, "cmd": logged}
            if data is not None:
                row["stdin_bytes"] = len(data)
                row["stdin_sha256"] = hashlib.sha256(data).hexdigest()
            log.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            with os.fdopen(os.open(log, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600), "a") as f:
                os.fchmod(f.fileno(), 0o600)
                f.write(json.dumps(row) + "\n")

        try:
            if stdin is not None and (sudo or os.environ.get("HIMMEL_VM_E2E_VM") != self.name):
                raise VMError("stdin requires the selected e2e VM and cannot be used with sudo")
            self._assert_test_vm()
        except VMError as e:
            record(f"refused ({e})".replace("\n", " "))
            raise
        logged = self._live_test_cmd(cmd)
        try:
            if stdin is not None:
                data = stdin.read()
            extra = {} if data is None else {"stdin": data}
            rc, out = self.run(cmd, sudo=sudo, timeout=timeout, **extra)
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
        if not vbox.is_running(self.name):
            raise VMError(
                f"refusing to scan {self.name}: it is not running, so it cannot "
                "be scanned for host secrets (.env). Bring it up first.")
        self._assert_image_clean()
        self.down()
        self._take_snapshot_checked(name)

    def restore(self, name):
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
                f"clone_himmel on {self.os} guest {self.name} is unsupported: "
                "only ubuntu guests take the token without a command line")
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
        excludes = tuple(excludes) + tuple(e for e in SECRET_EXCLUDES if e not in excludes)
        exclude_flags = " ".join(shlex.quote(f"--exclude={e}") for e in excludes)
        key = os.path.expanduser("~/.ssh/id_ed25519")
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
            f"tar czf - {exclude_flags} -C {shlex.quote(str(local_root))} . "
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
        """Drive an interactive claude session on the guest VM, through OpenRouter.

        The key is the first line of the session's input, so no command line,
        log or guest file holds it. A Claude login stored on the guest stops
        the start with rc 4: a test machine keeps none.

        Steps (each via self.run):
        1. Locate the claude binary — raises EnvironmentError if absent.
        2. Resolve cwd to an absolute guest path via `cd … && pwd` — raises
           EnvironmentError on failure (~ expansion must happen on the guest
           so that the trust-seed cd can operate in double-quotes).
        3. Pre-seed workspace trust (non-fatal — ignore rc).
        4. Launch: timeout --signal=KILL … bash -lc '…' and return (rc, out).
           rc 124 = guest timeout kill; caller decides whether to retry/raise.
           A macOS guest uses zsh, and perl for the time limit.

        Positional prompt (not -p/--print) keeps the invocation non-headless
        and billing-safe.
        """
        key, model = _openrouter_key(), _openrouter_model()
        mac = self.os == "macos"
        probe = _MAC_CLAUDE_PROBE if mac else "bash -lc 'command -v claude'"
        rc, claude_path = self.run(probe)
        if rc != 0 or not claude_path.strip():
            raise EnvironmentError(
                "claude not found on guest (command -v claude failed or returned empty)")
        lines = claude_path.strip().splitlines()
        claude_bin = next((p for p in reversed(lines) if p.startswith("/")), lines[-1])

        rc, abscwd = self.run(f"cd {cwd} && pwd")
        if rc != 0:
            raise EnvironmentError(
                f"could not resolve cwd {cwd!r} on guest (rc {rc}): {abscwd.strip()[-200:]}")
        abscwd = abscwd.strip()

        self.run(f"bash ~/github/himmel/scripts/lib/ensure-workspace-trust.sh {abscwd}")

        inner = _OPENROUTER_START.replace("MODEL_NAME", model) + f"cd {abscwd} && {claude_bin} {shlex.quote(prompt)} --dangerously-skip-permissions < /dev/null"
        limit = f"perl -e {shlex.quote(_MAC_TIMEOUT)}" if mac else "timeout --signal=KILL"
        outer = f"{limit} {timeout} {'zsh' if mac else 'bash'} -lc {shlex.quote(inner)}"
        return self.run(outer, stdin=key + b"\n")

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

    def trigger_claude(self, handover, cwd=None, timeout=600,
                       inbox="~/handover-inbox"):
        """Fire a claude session ON the guest from a HOST handover file
        (the host->VM session-trigger seam).

        Delivers the handover via push_file, then drives an immediate bounded
        session (drive_claude, which keeps the positional-prompt billing guard)
        whose prompt tells claude to load the delivered handover; returns its
        (rc, out) verbatim (rc 124 = guest timeout kill, caller decides).

        The guest session runs on this computer's OpenRouter test key
        and commits with the guest's own credentials. Single-writer stays with
        the caller: do not trigger a ticket another writer owns.
        """
        locate_cwd = cwd if cwd is not None else "~/Documents/github/himmel"  # leak-allow: hostname default guest working dir for the private repo checkout
        self._safe_guest_path(locate_cwd, "trigger_claude: cwd")
        src = Path(handover).resolve()
        if not src.is_file():
            raise VMError(f"trigger: handover file not found: {handover}")
        _openrouter_key()
        data = src.read_bytes()
        tag = hashlib.sha1(str(src).encode()).hexdigest()[:8]
        digest = hashlib.sha1(data).hexdigest()[:8]
        guest_handover = self.push_file(
            handover, f"{inbox}/{tag}-{digest}-{src.name}",
            data=data, skip_if_exists=True)
        prompt = (f"Resume from handover: load {guest_handover} and "
                  f"execute its cold-start instructions.")
        return self.drive_claude(prompt, cwd=locate_cwd, timeout=timeout)

    def run_e2e(self):
        if self.os != "ubuntu":
            raise NotImplementedError(
                "run_e2e is Ubuntu-only today")
        root = Path(__file__).resolve().parents[2]
        ident = os.path.expanduser("~/.ssh/id_ed25519")
        argv = ["bash", "scripts/test-install-symmetry-vm.sh",
                f"{self.user}@localhost", str(self.port), ident]
        r = subprocess.run(argv, cwd=str(root), stdin=subprocess.DEVNULL,
                           env={**os.environ, "HIMMEL_VM_E2E_VM": self.name})
        return r.returncode


_TART_GUESTS = {
    "mac_tahoe": {"os": "macos", "image": "tahoe-dev-base-v2"},
}
_TART_CAP_CPU, _TART_CAP_MEM_MB = 4, 8192
_TART_MAX_MACOS_RUNNING = 2
_TART_SNAP_SEP = "--snap-"
_TART_SNAP_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")


@contextlib.contextmanager
def _tart_admission_lock(timeout=None):
    """Host-wide flock serialising the macOS-cap check with the VM start, so two
    concurrent `up` calls cannot both pass the licence check before either runs."""
    import fcntl
    if timeout is None:
        timeout = float(os.environ.get("HIMMEL_TART_LOCK_TIMEOUT", "2400"))
    path = Path(os.path.expanduser("~/.himmel/vm/tart-admission.lock"))
    path.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
    try:
        deadline = time.monotonic() + timeout
        locked = False
        while not locked:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                locked = True
            except OSError as e:
                if e.errno not in (errno.EAGAIN, errno.EACCES):
                    raise
                if time.monotonic() >= deadline:
                    raise VMError(f"tart admission lock {path} busy for {timeout:.0f}s; "
                                  "another `up` is still starting a VM") from None
                time.sleep(0.2)
        try:
            yield
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
    finally:
        os.close(fd)


class _PinnedHostKeyPolicy:
    """Trust-on-first-use host key pinning, keyed by the stable VM name (the guest
    IP is DHCP and changes between boots). First boot records the key; any later
    connect must present that same key, else it is refused."""

    def __init__(self, path, label):
        self.path, self.label = Path(path), label

    def missing_host_key(self, client, hostname, key):
        import fcntl
        self.path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        with open(f"{self.path}.lock", "a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self._pin_or_match(hostname, key)

    def _pin_or_match(self, hostname, key):
        import paramiko
        keys = paramiko.HostKeys()
        try:
            keys.load(str(self.path))
        except FileNotFoundError:
            pass
        except (OSError, ValueError) as e:
            raise VMError(f"unreadable pinned host keys {self.path}: {e}") from e
        pinned = keys.lookup(self.label)
        if pinned is None:
            keys.add(self.label, key.get_name(), key)
            tmp = self.path.with_name(self.path.name + f".tmp{os.getpid()}")
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            os.close(fd)
            keys.save(str(tmp))
            os.replace(tmp, self.path)
            return
        pinned_key = pinned.get(key.get_name())
        if pinned_key is None or pinned_key != key:
            raise VMError(f"host key MISMATCH for {self.label} ({hostname}): presented "
                          f"{key.get_name()} {key.get_fingerprint().hex()} differs from the pinned key in "
                          f"{self.path}; refusing to connect (restore/revert the VM to re-pin)")


def _tart_guests():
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
    def __init__(self, name, spec):
        self.name = name
        self.os = spec["os"]
        self.image = spec["image"]
        self.vm = os.environ.get("HIMMEL_TART_PREFIX", "himmel-") + name
        if self.vm == self.image:
            raise VMError(f"working VM {self.vm!r} is the golden image {self.image!r}; "
                          "set HIMMEL_TART_PREFIX so the two differ")
        self.host = None
        self.port = None
        self.user = spec.get("user", "admin")
        self.password = None
        self._client = None

    @staticmethod
    def _exe():
        exe = shutil.which("tart") or (
            "/opt/homebrew/bin/tart" if os.access("/opt/homebrew/bin/tart", os.X_OK) else None)
        if exe is None:
            raise VMError("tart not found: install it on the Mac "
                          "(brew trust --formula openai/tools/softnet && brew install openai/tools/tart)")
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

    def _guest_os(self, name):
        """Guest OS per `tart get` ('darwin'/'linux'), None when it cannot be told."""
        try:
            out = json.loads(self._tart("get", name, "--format", "json", timeout=60))
            val = out.get("OS")
        except (VMError, ValueError, AttributeError):
            return None
        return val.strip().lower() if isinstance(val, str) and val.strip() else None

    def _macos_running(self, listed):
        """Running guests that count against Apple's 2-VM macOS cap: everything not
        positively known to be Linux (unknown OS is counted, conservatively)."""
        return sorted(n for n, run in listed.items() if run and self._guest_os(n) != "linux")

    def _await_running(self, limit=60):
        deadline = time.monotonic() + limit
        try:
            while time.monotonic() < deadline:
                if self._running():
                    return
                if self._proc.poll() is not None:
                    if self._running():
                        return
                    raise VMError(f"tart run {self.vm} exited rc {self._proc.returncode} before it was running")
                time.sleep(0.5)
            raise VMError(f"tart run {self.vm}: not listed as running after {limit}s")
        except BaseException:
            self._proc.kill()
            raise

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
        while time.monotonic() <= deadline:
            try:
                with socket.create_connection((ip, 22), timeout=5) as s:
                    s.settimeout(5)
                    banner = s.recv(128).decode(errors="replace").strip()
                if banner.startswith("SSH-"):
                    return banner
            except OSError:
                pass
            time.sleep(2)
        raise VMError(f"{self.vm} ({ip}) did not answer ssh within {boot}s")

    def _lease(self, verb):
        return None

    def up(self):
        with _tart_admission_lock():
            listed = self._list()
            if not listed.get(self.vm):
                if self.os == "macos":
                    counted = self._macos_running(listed)
                    if len(counted) >= _TART_MAX_MACOS_RUNNING:
                        raise VMError(f"refusing to start {self.vm}: {len(counted)} macOS/unknown-OS VMs "
                                      f"already run (Apple's licence allows {_TART_MAX_MACOS_RUNNING} macOS VMs per Mac)")
                if self.vm not in listed:
                    if self.image not in listed:
                        raise VMError(f"golden image {self.image!r} is not a local tart image; "
                                      "build it first (docs/setup/vms.md, Mac VMs)")
                    self._tart("clone", self.image, self.vm, timeout=1800)
                    self._known_hosts_file().unlink(missing_ok=True)
                self._tart("set", self.vm, "--cpu", str(_TART_CAP_CPU),
                           "--memory", str(_TART_CAP_MEM_MB))
                self._proc = subprocess.Popen([self._exe(), "run", "--no-graphics", "--no-audio", "--no-clipboard", self.vm],
                                 stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                 stderr=subprocess.DEVNULL, start_new_session=True)
                self._await_running()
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
        client.set_missing_host_key_policy(_PinnedHostKeyPolicy(self._known_hosts_file(), self.vm))
        try:
            client.connect(hostname=self._ip(), port=22, username=self.user,
                           key_filename=key, timeout=10)
        except Exception as e:
            client.close()
            raise VMError(f"ssh to {self.vm} failed: {e}") from e
        self._client = client
        return client

    def run(self, cmd, sudo=False, timeout=300, stdin=None):
        if sudo and stdin is not None:
            raise VMError("stdin is not supported with sudo")
        if sudo:
            cmd = f"sudo -n bash -c {shlex.quote(cmd)}"
        extra = {} if stdin is None else {"stdin": stdin}
        return super().run(cmd, sudo=False, timeout=timeout, **extra)

    def _assert_test_vm(self):
        if not self._running():
            raise VMError(f"{self.name!r} is not running; boot it with `vmsdk.py {self.name} up` "
                          "or `restore` first")

    def provision(self):
        raise NotImplementedError("a tart golden image is built by hand (docs/setup/vms.md, Mac VMs)")

    def run_e2e(self):
        raise NotImplementedError("run_e2e is Ubuntu VirtualBox only today")


def open_vm(name, registry_path=None):
    spec = _tart_guests().get(name)
    return TartVM(name, spec) if spec else VM(name, registry_path)


_USAGE = ("usage: vmsdk.py <vm> "
          "<up|down|snapshot NAME [--no-secret-scan]|scan-down-snapshot NAME|restore|revert NAME|audit-base NAME|baseline NAME|clone [REF]|provision|e2e|"
          "push FILE [DEST]|usage|"
          "exec [--sudo] [--stdin] [--timeout N] -- CMD...|"
          "trigger HANDOVER [--cwd DIR] [--timeout N]>")


def _parse_exec_args(rest):
    """Parse `exec [--sudo] [--stdin] [--timeout N] -- CMD...`; ValueError when malformed."""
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
        elif flags[i] == "--stdin":
            kw["stdin"] = True
            i += 1
        elif flags[i] == "--timeout" and i + 1 < len(flags) and flags[i + 1].isdigit() \
                and int(flags[i + 1]) > 0:
            kw["timeout"] = int(flags[i + 1])
            i += 2
        else:
            raise ValueError(f"unknown or incomplete flag {flags[i]!r}")
    if kw.get("sudo") and "stdin" in kw:
        raise ValueError("--stdin cannot be used with --sudo")
    return " ".join(cmd), kw


def _parse_trigger_args(rest):
    """Parse `trigger HANDOVER [--cwd DIR] [--timeout N]`.

    Returns (handover, kwargs) or raises ValueError on a malformed flag.
    """
    handover, opts, kw = rest[0], rest[1:], {}
    i = 0
    while i < len(opts):
        flag = opts[i]
        if i + 1 >= len(opts):
            raise ValueError(f"missing value for {flag}")
        val = opts[i + 1]
        if flag == "--cwd":
            kw["cwd"] = val
        elif flag == "--timeout":
            kw["timeout"] = int(val)
        else:
            raise ValueError(f"unknown flag {flag}")
        i += 2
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
            if kw.pop("stdin", False):
                kw["stdin"] = sys.stdin.buffer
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
    except GuestSilent as e:
        print(e.output, end="" if e.output.endswith("\n") else "\n", flush=True)
        print(e, file=sys.stderr)
        return 124
    except VMError as e:
        print(e, file=sys.stderr)
        return 1
    except EnvironmentError as e:
        print(e, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
