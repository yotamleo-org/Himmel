#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# Tests for scripts/lib/afk-sudo/afk_sudo.py, the root helper that runs one
# allowlisted privileged command after a Telegram TOTP approval.
set -uo pipefail
KP=HIMMEL

REPO_ROOT="$(git rev-parse --show-toplevel)"
# shellcheck source=scripts/lib/portable-timeout.sh
. "$REPO_ROOT/scripts/lib/portable-timeout.sh"
# shellcheck source=scripts/lib/redact.sh
. "$REPO_ROOT/scripts/lib/redact.sh"
LIB="$REPO_ROOT/scripts/lib/afk-sudo"
HELPER="$LIB/afk_sudo.py"
OP=4242
T0=1800000000

PASS=0
FAIL=0
pass() { printf '  PASS  %s\n' "$1"; PASS=$((PASS+1)); }
fail() { printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        got: %s\n' "$(redact "$2")"; FAIL=$((FAIL+1)); }
assert_contains() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1" "$3" ;; esac; }
assert_absent() { case "$3" in *"$2"*) fail "$1" "$3" ;; *) pass "$1" ;; esac; }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "$3"; fi; }

[ "$(uname -s)" = Linux ] || { echo "SKIP: afk-sudo requires Linux O_PATH and /proc/self/fd"; exit 0; }

[ "$(id -u)" -ne 0 ] || { echo "FAIL: run as a non-root user (as root the helper reads the real /etc/himmel)"; exit 1; }
umask 022

tmp="$(mktemp -d "${TMPDIR:-/tmp}/afk-sudo-test.XXXXXX")" || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf "$tmp"' EXIT

open_regular_tests() {
    echo "== root opens only a regular file outside /proc /sys /dev, links followed =="
    mkfifo "$tmp/fifo.p"; printf x > "$tmp/reg.p"; ln -s /proc/self/stat "$tmp/lnk.p"; ln -s "$tmp/reg.p" "$tmp/okl.p"
    # shellcheck disable=SC2016 # python source, not shell
    OPENR='import sys; sys.path.insert(0, sys.argv[1]); import afk_sudo as s
for p in sys.argv[2:]:
    try:
        s.open_regular(p).close(); print("opened")
    except OSError:
        print("refused")'
    OPENED=$(timeout 10 python3 -I -c "$OPENR" "$LIB" "$tmp/reg.p" "$tmp/okl.p" "$tmp/lnk.p" "$tmp/fifo.p" | tr '\n' ' ')
    assert_eq "a regular file and a link to one open, a link into /proc and a FIFO are refused" "opened opened refused refused " "$OPENED"

    cat > "$tmp/open-regular-race.py" <<'OPENRACE'
import ctypes, errno, os, stat, sys, types
from unittest.mock import patch
sys.path.insert(0, sys.argv[1])
import afk_sudo as s
path = sys.argv[2]
real_open = os.open
fifo = path + ".fifo"
os.mkfifo(fifo)
for mode in ("race", "unresolved", "fs-unresolved", "procfs", "device", "fifo", "directory", "regular-swap"):
    if os.path.lexists(path):
        os.unlink(path)
    with open(path, "wb") as f:
        f.write(b"regular")
    fds = []
    def at_open(name, flags):
        if name.startswith("/proc/self/fd/") and not flags & os.O_PATH:
            if not stat.S_ISREG(os.fstat(int(name.rsplit("/", 1)[1])).st_mode):
                raise AssertionError("unsafe read-open")
        if name == path and mode in ("race", "device", "fifo", "directory"):
            os.unlink(path)
            os.symlink({"race": "/proc/self/stat", "device": "/dev/zero",
                        "fifo": fifo, "directory": os.path.dirname(path)}[mode], path)
            # A read-open would reach a driver or FIFO before validation.
            # Never perform it, even in a broken implementation.
            if mode in ("device", "fifo") and not flags & os.O_PATH:
                raise AssertionError("unsafe read-open")
        fd = real_open(name, flags)
        fds.append(fd)
        if name == path and mode in ("race", "regular-swap"):
            os.unlink(path)
            with open(path, "wb") as f:
                f.write(b"restored")
        return fd
    def outcome():
        try:
            with s.open_regular(path) as f:
                return "opened:" + f.read().decode() if mode == "regular-swap" else "opened"
        except OSError:
            return "refused"
        except AssertionError:
            return "unsafe-read-open"
    with patch.object(s.os, "open", at_open):
        if mode == "unresolved":
            with patch.object(s.os, "readlink", side_effect=OSError(errno.ENOENT, "unresolvable fd")):
                result = outcome()
        elif mode == "procfs":
            def procfs_magic(fd, buf):
                ctypes.cast(buf, ctypes.POINTER(ctypes.c_long))[0] = 0x9FA0
                return 0
            with patch.object(ctypes, "CDLL", return_value=types.SimpleNamespace(fstatfs=procfs_magic)):
                result = outcome()
        elif mode == "fs-unresolved":
            ctypes.set_errno(errno.EACCES)
            with patch.object(ctypes, "CDLL", return_value=types.SimpleNamespace(fstatfs=lambda *args: -1)):
                result = outcome()
        else:
            result = outcome()
    closed = "closed"
    for fd in fds:
        try:
            os.fstat(fd)
            closed = "leaked"
            os.close(fd)
        except OSError as e:
            if e.errno != errno.EBADF:
                closed = "error"
    print(f"{mode}={result}:{closed}")
# Never actually open a device: reaching os.open is already a failure.
with patch.object(s.os, "open", side_effect=AssertionError("pseudo path opened")):
    try:
        s.open_regular("/dev/zero").close()
        result = "opened"
    except OSError:
        result = "refused"
    except AssertionError:
        result = "opened"
print(f"prefilter={result}")
OPENRACE
    OPENED=$(timeout 10 python3 -I "$tmp/open-regular-race.py" "$LIB" "$tmp/race.p")
    assert_contains "RED: a path swapped into /proc during open is refused and closed even after the name is restored" "race=refused:closed" "$OPENED"
    assert_contains "RED: an opened object whose descriptor cannot be resolved is refused and closed" "unresolved=refused:closed" "$OPENED"
    assert_contains "a known pseudo path is refused without opening it" "prefilter=refused" "$OPENED"
    assert_contains "an object whose filesystem type cannot be determined is refused and closed" "fs-unresolved=refused:closed" "$OPENED"
    assert_contains "a procfs filesystem type is refused outside pseudo paths without namespace tools" "procfs=refused:closed" "$OPENED"
    assert_contains "a swap to a device is refused before any driver read-open" "device=refused:closed" "$OPENED"
    assert_contains "a swap to a FIFO is refused before any read-open" "fifo=refused:closed" "$OPENED"
    assert_contains "a directory swapped in during open is refused without leaking a descriptor" "directory=refused:closed" "$OPENED"
    assert_contains "a regular file replaced during open is read from its validated descriptor, not its new name" "regular-swap=opened:regular:closed" "$OPENED"

    cat > "$tmp/fs-types.py" <<'FSTYPES'
import ctypes, os, sys, types
from unittest.mock import patch
sys.path.insert(0, sys.argv[1])
import afk_sudo as s
real_open = os.open
def path_only(name, flags):
    if not flags & os.O_PATH:
        raise AssertionError("read-open")
    return real_open(name, flags)
for item in sys.argv[3:]:
    name, magic = item.split("=")
    def answer(fd, buf, value=int(magic, 0)):
        ctypes.cast(buf, ctypes.POINTER(ctypes.c_long))[0] = value
        return 0
    with patch.object(ctypes, "CDLL", return_value=types.SimpleNamespace(fstatfs=answer)), patch.object(s.os, "open", path_only):
        try:
            s.open_regular(sys.argv[2]).close()
            print(f"{name}=opened")
        except OSError:
            print(f"{name}=refused")
        except AssertionError:
            print(f"{name}=read-open")
FSTYPES
    local kernel_fs=(proc=0x9fa0 sysfs=0x62656572 tracefs=0x74726163 debugfs=0x64626720 securityfs=0x73636673 cgroup=0x27e0eb
        cgroup2=0x63677270 bpf=0xcafe4a11 pstore=0x6165676c efivarfs=0xde5e81e4 configfs=0x62656570 selinuxfs=0xf97cff8c
        smackfs=0x43415d53 aafs=0x5a3c69f0 binfmt_misc=0x42494e4d devpts=0x1cd1 fusectl=0x65735543 mqueue=0x19800202
        resctrl=0x7655821 xenfs=0xabba1974 openpromfs=0x9fa1 usbfs=0x9fa2 binder=0x6c6f6f70 nsfs=0x6e736673 pidfs=0x50494446
        anon_inode=0x09041934 bdev=0x62646576 dax=0x64646178 pipefs=0x50495045 sockfs=0x534f434b futexfs=0xbad1dea
        mtd_inodefs=0x11307854 dmabuf=0x444d4142 devmem=0x454d444d secretmem=0x5345434d guest_memfd=0x474d454d
        nullfs=0x4e554c4c btrfs_test=0x73727279 "efivarfs-in-a-32-bit-long=$((0xde5e81e4 - (1 << 32)))")
    local file_fs=(ext4=0xef53 btrfs=0x9123683e xfs=0x58465342 f2fs=0xf2f52010 zfs=0x2fc12fc1 tmpfs=0x01021994 overlayfs=0x794c7630
        vfat=0x4d44 nfs=0x6969 fuse=0x65735546)
    OPENED=$(timeout 10 python3 -I "$tmp/fs-types.py" "$LIB" "$tmp/reg.p" "${kernel_fs[@]}" 2>&1)
    assert_eq "RED $KP-8293: a file on any of the kernel's own filesystems is refused before a read-open" "$(printf '%s\n' "${kernel_fs[@]}" | sed 's/=.*/=refused/')" "$OPENED"
    OPENED=$(timeout 10 python3 -I "$tmp/fs-types.py" "$LIB" "$tmp/reg.p" "${file_fs[@]}" 2>&1)
    assert_eq "a file on a filesystem that stores files gets as far as the read-open" "$(printf '%s\n' "${file_fs[@]}" | sed 's/=.*/=read-open/')" "$OPENED"

    cat > "$tmp/file-cap.py" <<'FILECAP'
import hashlib, os, sys
sys.path.insert(0, sys.argv[1])
import afk_sudo as s
path = sys.argv[2]
real_open_regular = s.open_regular
class Seam:
    def __init__(self, grow, barred):
        self.f, self.grow, self.barred, self.got = real_open_regular(path), grow, barred, 0
    def __enter__(self):
        return self
    def __exit__(self, *exc):
        self.f.close()
    def fileno(self):
        return self.f.fileno()
    def read(self, n):
        if self.barred:
            raise AssertionError("read")
        if self.grow:
            self.grow -= 1
            with open(path, "ab") as out:
                out.write(b"x" * (1 << 16))
        chunk = self.f.read(n)
        self.got += len(chunk)
        return chunk
def collect():
    return s.collect_files([path], os.path.dirname(path), os.getuid())[0]
def outcome(reader, grow=0, barred=False):
    with Seam(grow, barred) as seam:
        s.open_regular = lambda p: seam
        try:
            s.hash_open(seam) if reader == "hash" else collect()
            result = "hashed"
        except (OSError, s.BadFile):
            result = "refused"
        except AssertionError:
            result = "read"
        finally:
            s.open_regular = real_open_regular
    return result, seam.got
def write(data):
    with open(path, "wb") as f:
        f.write(data)
for reader in ("hash", "collect"):
    write(b"")
    os.truncate(path, getattr(s, "FILE_CAP", 2 * 1024 ** 3) + 1)
    print(f"sparse-{reader}={outcome(reader, barred=True)[0]}")
s.FILE_CAP = 1 << 17
for reader in ("hash", "collect"):
    write(b"small")
    result, got = outcome(reader, grow=8)
    print(f"growing-{reader}={result}:{'bounded' if got <= s.FILE_CAP + 1 else 'unbounded'}")
for size in (0, 1000, s.READ_CAP, s.READ_CAP + 1, s.FILE_CAP):
    data = (bytes(range(256)) * (size // 256 + 1))[:size]
    write(data)
    with s.open_regular(path) as f:
        digest = s.hash_open(f)
    (entry, body), = collect()
    good = digest == entry["sha256"] == hashlib.sha256(data).hexdigest() and entry["bytes"] == size
    print(f"size-{size}={'ok' if good and body == (data if size <= s.READ_CAP else None) else 'wrong'}")
FILECAP
    OPENED=$(timeout 30 python3 -I "$tmp/file-cap.py" "$LIB" "$tmp/cap.p" 2>&1)
    assert_contains "RED $KP-8285: the hash refuses a sparse file over the limit without a read" "sparse-hash=refused" "$OPENED"
    assert_contains "RED $KP-8285: the reader of a request's files refuses a sparse file over the limit without a read" "sparse-collect=refused" "$OPENED"
    assert_contains "RED $KP-8285: the hash refuses a file that grows past the limit while it is read" "growing-hash=refused:bounded" "$OPENED"
    assert_contains "RED $KP-8285: the reader of a request's files refuses a file that grows past the limit while it is read" "growing-collect=refused:bounded" "$OPENED"
    assert_eq "files up to the limit are hashed whole, and kept up to 64 KiB" "size-0=ok size-1000=ok size-65536=ok size-65537=ok size-131072=ok " "$(printf '%s\n' "$OPENED" | grep '^size-' | tr '\n' ' ')"
    rm -f "$tmp/cap.p"

    cat > "$tmp/private-proc.py" <<'PRIVATEPROC'
import os, select, subprocess, sys, tempfile
if len(sys.argv) > 1 and sys.argv[1] == "--child":
    subprocess.run(["mount", "-t", "proc", "proc", sys.argv[2]], check=True)
    print(os.readlink("/proc/self"), flush=True)
    sys.stdin.read()
    sys.exit(0)
sys.path.insert(0, sys.argv[1])
import afk_sudo as s
with tempfile.TemporaryDirectory(prefix="afk-private-proc-") as root:
    proc = os.path.join(os.path.realpath(root), "private-proc")
    os.mkdir(proc)
    child = subprocess.Popen(
        ["unshare", "--mount", "--pid", "--fork", sys.executable, "-I", __file__, "--child", proc],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        if not select.select([child.stdout], [], [], 10)[0]:
            raise RuntimeError("private proc fixture startup timed out")
        pid = child.stdout.readline().strip()
        if not pid.isdigit():
            raise RuntimeError("private proc fixture failed: " + child.stderr.read())
        path = f"/proc/{pid}/root{proc}/version"
        with open(path, "rb") as probe:
            if not probe.read(32):
                raise RuntimeError("private proc fixture is not readable")
            if os.readlink(f"/proc/self/fd/{probe.fileno()}") != os.path.join(proc, "version"):
                raise RuntimeError("private proc fixture has an unexpected fd target")
        try:
            with s.open_regular(path) as f:
                print("private-proc=opened bytes=" + str(len(f.read(32))))
        except OSError:
            print("private-proc=refused")
    finally:
        child.stdin.close()
        try:
            child.wait(timeout=5)
        except subprocess.TimeoutExpired:
            child.kill()
            child.wait()
PRIVATEPROC
    if command -v unshare >/dev/null 2>&1 && command -v mount >/dev/null 2>&1 && unshare --user --map-root-user --mount --pid --fork true 2>/dev/null; then
        OPENED=$(timeout 20 unshare --user --map-root-user python3 -I "$tmp/private-proc.py" "$LIB" 2>&1)
        assert_contains "private procfs reached through another process root is refused even outside a pseudo path" "private-proc=refused" "$OPENED"
    else
        echo "  SKIP  private procfs fixture needs unshare, mount and permitted unprivileged user/mount/PID namespaces"
    fi
}

if [ "${1:-}" = --open-regular ]; then
    open_regular_tests
    echo "test summary: $PASS passed, $FAIL failed"
    [ "$FAIL" -eq 0 ]
    exit $?
fi

new_root() {
    R="$tmp/$1"
    mkdir -p "$R/etc/himmel/afk-sudo" "$R/var/lib/himmel/afk-sudo" "$R/var/log/himmel" "$R/bin"
    printf '#!/bin/sh\necho "$@" >> "%s/ran.log"\nexit 7\n' "$R" > "$R/bin/systemctl"
    chmod 0755 "$R/bin/systemctl"
    python3 -I -c 'import base64, secrets; print(base64.b32encode(secrets.token_bytes(20)).decode())' > "$R/etc/himmel/afk-sudo/totp.seed"
    chmod 0600 "$R/etc/himmel/afk-sudo/totp.seed"
    printf '{"enabled": %s, "operator_id": %s, "window_s": 120, "classes": {"systemctl-restart": {"argv": ["%s/bin/systemctl", "restart", "{unit}"], "unit": ["himmel-test.service"]}}}\n' \
        "${2:-true}" "$OP" "$R" > "$R/etc/himmel/afk-sudo.json"
    chmod 0644 "$R/etc/himmel/afk-sudo.json"
    printf 'TELEGRAM_BOT_TOKEN=%s\n' "$NTOK" > "$R/etc/himmel/afk-sudo/notice-bot.env"
    chmod 0600 "$R/etc/himmel/afk-sudo/notice-bot.env"
    : > "$R/ran.log"
    rm -rf "$TG" "$tmp/tg-fail"; mkdir -p "$TG"
}

NTOK="$((7000000000 + RANDOM)):$(python3 -I -c 'import secrets; print(secrets.token_urlsafe(26)[:35])')"
BTOK="123:SECRETTOKEN"
TG="$tmp/tg"
mkdir -p "$tmp/fakecurl"
cat > "$tmp/fakecurl/curl" <<FAKETG
#!/usr/bin/env python3
import json, os, re, sys
d, failf = "$TG", "$tmp/tg-fail"
FAKETG
cat >> "$tmp/fakecurl/curl" <<'FAKETG'
unq = lambda s: re.sub(r'\\(.)', lambda m: {"n": "\n", "t": "\t", "r": "\r"}.get(m.group(1), m.group(1)), s)
cfg = sys.stdin.read() if "-K" in sys.argv else ""
rec = {"argv": sys.argv[1:], "url": "", "data": {}, "form": {}}
pairs = [(m.group(1), unq(m.group(2))) for m in re.finditer(r'^\s*([a-z-]+)\s*=\s*"((?:[^"\\]|\\.)*)"\s*$', cfg, re.M)]
pairs += [(a.lstrip("-"), b) for a, b in zip(sys.argv[1:], sys.argv[2:]) if a in ("--data-urlencode", "--url")]
for k, v in pairs:
    if k == "url":
        rec["url"] = v
    elif k in ("data-urlencode", "data"):
        a, _, b = v.partition("="); rec["data"][a] = b
    elif k in ("form", "form-string"):
        a, _, b = v.partition("=")
        rec["form"][a] = open(b[1:].split(";")[0]).read() if k == "form" and b.startswith("@") else b
fail = os.path.exists(failf) and open(failf).read().strip() in rec["url"]
n = len(os.listdir(d))
json.dump(rec, open(os.path.join(d, "%03d.json" % n), "w"))
# A failure answers as the Bot API does (its documented error body); the reason a notice failed is read from it.
members = rec["url"].endswith("/getChatMemberCount") and int(open(failf + "-members").read() if os.path.exists(failf + "-members") else "2")
if rec["url"].endswith("/getChatMember"):
    f = "%s-user-%s" % (failf, rec["data"].get("user_id"))
    seat = open(f).read() if os.path.exists(f) else '{"status": "member"}'
    fail, members = fail or seat == "fail", None if seat == "fail" else json.loads(seat)
    if os.path.exists(failf + "-joins"):
        os.replace(failf + "-joins", failf + "-members")
    if os.path.exists(failf + "-late"):
        os.replace(failf + "-late", failf)
print(json.dumps({"ok": False, "error_code": 401, "description": "Unauthorized"} if fail else {"ok": True, "result": members if members else {"message_id": 100 + n}}))
FAKETG
chmod +x "$tmp/fakecurl/curl"
export AFK_SUDO_CURL="$tmp/fakecurl/curl"
tg() { python3 -I -c 'import glob, json, sys
tok = {"notice": sys.argv[2], "bridge": sys.argv[3]}[sys.argv[4]]
rows = [json.load(open(f)) for f in sorted(glob.glob(sys.argv[1] + "/*.json"))]
rows = [r for r in rows if ("/bot" + tok + "/" + sys.argv[5]) in r["url"]]
r = rows[-1] if rows else {}
v = r.get("data", {}).get(sys.argv[6], r.get("form", {}).get(sys.argv[6], ""))
sys.stdout.write(v)' "$TG" "$NTOK" "$BTOK" "$@"; }
tg_by() { python3 -I -c 'import glob, json, sys
tok = {"notice": sys.argv[2], "bridge": sys.argv[3]}[sys.argv[4]]
for f in sorted(glob.glob(sys.argv[1] + "/*.json")):
    r = json.load(open(f))
    if "/bot" + tok + "/" in r["url"]:
        print(json.dumps(r, ensure_ascii=False))' "$TG" "$NTOK" "$BTOK" "$1"; }
tg_argv() { python3 -I -c 'import glob, json, sys
for f in sorted(glob.glob(sys.argv[1] + "/*.json")):
    print(" ".join(json.load(open(f))["argv"]))' "$TG"; }
notice_nonce() { tg notice sendMessage text | sed -n 's/.*nonce <b>\([^<]*\)<\/b>.*/\1/p' | head -1; }
state_nonce() { python3 -I -c 'import json, sys
try:
    slots = json.load(open(sys.argv[1] + "/var/lib/himmel/afk-sudo/state.json")).get("slots") or []
except OSError:
    slots = []
print("".join(p.get("nonce", "") for p in slots if p.get("id") == sys.argv[2]))' "$R" "$1"; }

h() { local off="$1"; shift; AFK_SUDO_ROOT="$R" AFK_SUDO_NOW=$((T0 + off)) python3 -I "$HELPER" "$@" 2>&1; }
approve_raw() { printf '%s\n' "$3" | AFK_SUDO_ROOT="$R" AFK_SUDO_NOW=$((T0 + $1)) python3 -I "$HELPER" approve "$2" --from "${4:-$OP}" --chat "${4:-$OP}" 2>&1; }
approve() { approve_raw "$1" "$2" "$(state_nonce "$2") $3" "${4:-}"; }
other_nonce() { if [ "$1" = ZZZZ ]; then echo YYYY; else echo ZZZZ; fi; }
dn() { local off="$1" id="$2"; shift 2; printf '%s\n' "$(state_nonce "$id")" | h "$off" deny "$id" --from "$OP" --chat "$OP" "$@"; }
lockdown_nonce() { tg notice sendMessage text | sed -n 's|.*/afk-lockdown \([0-9A-Z]\{8\}\).*|\1|p' | head -1; }
ld() { h "$1" lockdown --from "$OP" --chat "$OP" >/dev/null; printf '%s\n' "$(lockdown_nonce)" | h "$1" lockdown --with-nonce --from "$OP" --chat "$OP"; }
code() { python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import approval_broker as b; print(b.totp(open(sys.argv[2]).read().strip(), int(sys.argv[3]) // 30))' "$LIB" "$R/etc/himmel/afk-sudo/totp.seed" $((T0 + $1)); }
req() { h "$1" request --session S1 --ticket ACME-8066 --cwd /work -- systemctl restart himmel-test.service; }
reqs() { h "$1" request --session "$2" --ticket ACME-8067 --cwd /work -- systemctl restart himmel-test.service; }
rid() { printf '%s\n' "$1" | sed -n 's/^result=[^ ]* id=\([a-z2-7]*\).*/\1/p' | head -1; }
ledger() { cat "$R/var/log/himmel/afk-sudo.jsonl" 2>/dev/null; }
runs() { wc -l < "$R/ran.log" | tr -d ' '; }

[ -f "$HELPER" ] || { echo "FAIL: $HELPER not found"; exit 1; }

echo "== $KP-11897: a failing row never writes a token-shaped value into the log =="
tokfx="ghp_$(printf 'q%.0s' $(seq 1 36))"
got_line=$(fail "probe row" "$(GH_TOKEN="$tokfx" sh -c 'echo "GH_TOKEN=$GH_TOKEN"; echo "bare $GH_TOKEN"')")
assert_absent "RED $KP-11897: a failure's got line never carries an environment token value" "$tokfx" "$got_line"
assert_contains "the got line still names the variable" "GH_TOKEN=[REDACTED]" "$got_line"

echo "== off by default: enabled:false refuses every request =="
new_root disabled false
out=$(req 0)
assert_contains "a disabled station refuses the request" "result=disabled" "$out"
assert_absent "a disabled station issues no id" "id=" "$out"

echo "== a command off the allowlist is never approvable =="
new_root offlist
out=$(h 0 request --session S1 --ticket T --cwd /work -- systemctl restart sshd.service)
assert_contains "an unlisted unit is refused at request time" "result=off-allowlist" "$out"
out=$(h 0 request --session S1 --ticket T --cwd /work -- sh -c 'systemctl restart himmel-test.service')
assert_contains "a shell wrapper is refused at request time" "result=off-allowlist" "$out"
assert_contains "the refusal is in the ledger" '"result": "off-allowlist"' "$(ledger)"
out=$(req 1)
assert_contains "nothing was left pending by the refusals" "result=pending" "$out"

echo "== a valid code runs the command once and writes the ledger =="
new_root valid
out=$(req 0); id=$(rid "$out"); c=$(code 3)
assert_contains "the request is pending with an id" "result=pending" "$out"
assert_contains "the notice-bot message names the command" "himmel-test.service" "$(tg notice sendMessage text)"
out=$(approve 3 "$id" "$c")
assert_contains "a valid code runs the command" "result=ran" "$out"
assert_contains "the command's own exit status is reported" "exit=7" "$out"
assert_contains "the fake systemctl got exactly the template argv" "restart himmel-test.service" "$(cat "$R/ran.log")"
assert_contains "the command ran once" "1" "$(runs)"
assert_contains "the ledger holds the request row" '"event": "request"' "$(ledger)"
assert_contains "the ledger holds the code-check row" '"result": "approved"' "$(ledger)"
assert_contains "the ledger holds the exit status" '"exit": 7' "$(ledger)"
assert_absent "the ledger never holds the code" "$c" "$(ledger)"

assert_contains "status reports the run" "result=ran:7" "$(h 4 status "$id")"
out=$(approve 4 "$id" "$c")
assert_contains "approving the same id again finds nothing" "result=no-pending" "$out"

echo "== a replayed code is refused =="
out=$(req 5); id2=$(rid "$out")
out=$(approve 6 "$id2" "$c")
assert_contains "the used code cannot approve a new request" "result=replay" "$out"
assert_contains "the command did not run again" "1" "$(runs)"

echo "== notice_chat_id: the facts card goes to the sudo chat, which takes the operator's approval =="
SUDO_CHAT=-5333001590
approve_in() { printf '%s %s\n' "$(state_nonce "$2")" "$3" | AFK_SUDO_ROOT="$R" AFK_SUDO_NOW=$((T0 + $1)) python3 -I "$HELPER" approve "$2" --from "$4" --chat "$5" 2>&1; }
new_root sudo-chat
python3 -I -c 'import json, sys; p = sys.argv[1]; c = json.load(open(p)); c["notice_chat_id"] = int(sys.argv[2]); json.dump(c, open(p, "w"))' "$R/etc/himmel/afk-sudo.json" "$SUDO_CHAT"
out=$(req 0); id=$(rid "$out")
assert_eq "with notice_chat_id set, the facts card goes to the sudo chat" "$SUDO_CHAT" "$(tg notice sendMessage chat_id)"
assert_contains "the facts card there carries the nonce" "nonce <b>$(state_nonce "$id")</b>" "$(tg notice sendMessage text)"
out=$(approve_in 3 "$id" "$(code 3)" 999 "$SUDO_CHAT")
assert_contains "another sender in the sudo chat is refused" "result=not-operator" "$out"
assert_eq "and nothing ran" "0" "$(runs)"
out=$(approve_in 4 "$id" "$(code 3)" "$OP" -1009)
assert_contains "a third chat is refused as not the operator's chat while the request is pending" "result=not-operator" "$out"
assert_contains "and the request is still pending" "result=pending" "$(h 5 status "$id")"
assert_eq "and nothing ran either" "0" "$(runs)"
out=$(approve_in 33 "$id" "$(code 33)" "$OP" "$SUDO_CHAT")
assert_contains "the operator's approval from the sudo chat runs the command" "result=ran" "$out"
assert_eq "the command ran once" "1" "$(runs)"
new_root sudo-chat-string
python3 -I -c 'import json, sys; p = sys.argv[1]; c = json.load(open(p)); c["notice_chat_id"] = sys.argv[2]; json.dump(c, open(p, "w"))' "$R/etc/himmel/afk-sudo.json" "$SUDO_CHAT"
out=$(req 0); id=$(rid "$out")
assert_eq "a notice_chat_id written as a string is unset: the facts card goes to operator_id" "$OP" "$(tg notice sendMessage chat_id)"
out=$(approve_in 3 "$id" "$(code 3)" "$OP" "$SUDO_CHAT")
assert_contains "and an approval from that chat is refused" "result=not-operator" "$out"
literal_notice() {
    local file="$R/etc/himmel/afk-sudo.json" body
    body=$(cat "$file")
    printf '%s, "notice_chat_id": %s}\n' "${body%\}*}" "$1" > "$file"
}
for badnum in -1000000000000001 -9007199254740990.5 -7.5; do
    new_root "sudo-chat-bound${badnum#-}"
    literal_notice "$badnum"
    out=$(req 0); id=$(rid "$out")
    assert_eq "a notice_chat_id of $badnum is unset: the facts card goes to operator_id" "$OP" "$(tg notice sendMessage chat_id)"
done
for pair in -7.0000000000000001:-7 -1e3:-1000; do
    new_root "sudo-chat-num${pair%%:*}"
    literal_notice "${pair%%:*}"
    out=$(req 0); id=$(rid "$out")
    assert_eq "a notice_chat_id of ${pair%%:*} is read as ${pair##*:}, as the bridge reads it" "${pair##*:}" "$(tg notice sendMessage chat_id)"
done
new_root sudo-chat-edge
python3 -I -c 'import json, sys; p = sys.argv[1]; c = json.load(open(p)); c["notice_chat_id"] = json.loads(sys.argv[2]); json.dump(c, open(p, "w"))' "$R/etc/himmel/afk-sudo.json" "-1000000000000000"
out=$(req 0); id=$(rid "$out")
assert_eq "a notice_chat_id of exactly -10^15 is the sudo chat" "-1000000000000000" "$(tg notice sendMessage chat_id)"
new_root sudo-chat-unset
out=$(req 0); id=$(rid "$out")
assert_eq "with notice_chat_id unset, the facts card goes to operator_id" "$OP" "$(tg notice sendMessage chat_id)"
out=$(approve_in 3 "$id" "$(code 3)" "$OP" "$SUDO_CHAT")
assert_contains "with it unset, an approval from that chat is refused" "result=not-operator" "$out"
assert_eq "and nothing ran" "0" "$(runs)"
out=$(approve_in 33 "$id" "$(code 33)" "$OP" "$OP")
assert_contains "the operator's own chat still approves" "result=ran" "$out"
assert_eq "notice-chat-members with no sudo chat says unset" "result=unset" "$(h 40 notice-chat-members)"
new_root sudo-chat-count
python3 -I -c 'import json, sys; p = sys.argv[1]; c = json.load(open(p)); c["notice_chat_id"] = int(sys.argv[2]); json.dump(c, open(p, "w"))' "$R/etc/himmel/afk-sudo.json" "$SUDO_CHAT"
assert_eq "notice-chat-members reads the sudo chat's count as root" "result=members chat=$SUDO_CHAT count=2" "$(h 0 notice-chat-members)"
assert_eq "and asks the Bot API for that chat" "$SUDO_CHAT" "$(tg notice getChatMemberCount chat_id)"
printf 3 > "$tmp/tg-fail-members"
assert_eq "a third member shows in the count" "result=members chat=$SUDO_CHAT count=3" "$(h 0 notice-chat-members)"
assert_eq "without bridge_bot_id nobody is looked up" "" "$(tg notice getChatMember user_id)"
bridge_id=8123456
sudo_id="${NTOK%%:*}"
seat() { printf '%s' "$2" > "$tmp/tg-fail-user-$1"; }
set_bridge() { python3 -I -c 'import json, sys; p = sys.argv[1]; c = json.load(open(p)); c["bridge_bot_id"] = json.loads(sys.argv[2]); json.dump(c, open(p, "w"))' "$R/etc/himmel/afk-sudo.json" "$1"; }
seats() { printf 'result=members chat=%s operator=%s sudo_bot=%s bridge_bot=%s count=3' "$SUDO_CHAT" "$1" "$2" "$3"; }
set_bridge "$bridge_id"
assert_eq "$KP-12075: with bridge_bot_id the three members are confirmed" "$(seats yes yes yes)" "$(h 0 notice-chat-members)"
asked=$(tg_by notice getChatMember | python3 -I -c 'import json, sys; print(" ".join(r["data"]["user_id"] for r in map(json.loads, sys.stdin) if r["url"].endswith("/getChatMember")))')
assert_eq "$KP-12075: the operator, the sudo bot and the bridge bot are the ones looked up" "$OP $sudo_id $bridge_id" "$asked"
for row in '{"status": "creator"}=yes' '{"status": "administrator"}=yes' '{"status": "restricted", "is_member": true}=yes' \
    '{"status": "restricted", "is_member": false}=no' '{"status": "left"}=no' '{"status": "kicked"}=no' '{"status": "new-kind"}=unknown' 'fail=unknown'; do
    seat "$bridge_id" "${row%=*}"
    assert_eq "$KP-12075: a bridge bot answered ${row%=*} is ${row##*=}" "$(seats yes yes "${row##*=}")" "$(h 0 notice-chat-members)"
done
rm -f "$tmp/tg-fail-user-$bridge_id"
seat "$OP" '{"status": "left"}'
assert_eq "$KP-12075: an absent operator is said" "$(seats no yes yes)" "$(h 0 notice-chat-members)"
rm -f "$tmp/tg-fail-user-$OP"
seat "$sudo_id" '{"status": "left"}'
assert_eq "$KP-12075: an absent sudo bot is said" "$(seats yes no yes)" "$(h 0 notice-chat-members)"
rm -f "$tmp/tg-fail-user-$sudo_id"
printf 4 > "$tmp/tg-fail-joins"
assert_eq "$KP-12075: somebody who joins during the questions is counted" "$(seats yes yes yes | sed 's/count=3/count=4/')" "$(h 0 notice-chat-members)"
printf getChatMemberCount > "$tmp/tg-fail-late"
lookups() { tg_by notice getChatMember | grep -c '/getChatMember"'; }
before=$(lookups)
assert_eq "$KP-12075: a first count of 4 is printed alone" "result=members chat=$SUDO_CHAT count=4" "$(h 0 notice-chat-members)"
assert_eq "$KP-12075: and nobody is looked up" "$before" "$(lookups)"
printf 3 > "$tmp/tg-fail-members"
printf getChatMemberCount > "$tmp/tg-fail-late"
assert_eq "$KP-12075: a refused second count confirms no three members" "result=members chat=$SUDO_CHAT count=3" "$(h 0 notice-chat-members)"
rm -f "$tmp/tg-fail"
printf 2 > "$tmp/tg-fail-members"
printf getChatMemberCount > "$tmp/tg-fail-late"
assert_eq "$KP-12075: a refused second count confirms no two members" "result=count-failed reason=api-not-ok" "$(h 0 notice-chat-members)"
rm -f "$tmp/tg-fail"
seat "$sudo_id" '{"status": "left"}'
printf getChatMemberCount > "$tmp/tg-fail-late"
assert_eq "$KP-12075: a refused second count keeps two members without the sudo bot" "$(seats yes no yes | sed 's/count=3/count=2/')" "$(h 0 notice-chat-members)"
rm -f "$tmp/tg-fail" "$tmp/tg-fail-user-$sudo_id"
printf 3 > "$tmp/tg-fail-members"
for bad in "$OP" "$sudo_id" 0 -5 "\"$bridge_id\"" true null; do
    set_bridge "$bad"
    assert_eq "$KP-12075: bridge_bot_id $bad confirms nobody" "result=members chat=$SUDO_CHAT count=3" "$(h 0 notice-chat-members)"
done
rm -f "$tmp/tg-fail-members"

echo "== no code, a wrong code and an expired id all deny =="
set_test_nonce() {
    python3 -I -c 'import json, sys
path, request, nonce = sys.argv[1:]
with open(path) as f:
    state = json.load(f)
slot, = state["slots"]
assert slot["id"] == request
slot["nonce"] = nonce
with open(path, "w") as f:
    json.dump(state, f)' "$R/var/lib/himmel/afk-sudo/state.json" "$1" "$2" || exit 1
}
new_root numeric-nonce
out=$(req 0); id=$(rid "$out")
set_test_nonce "$id" 1234
out=$(approve 1 "$id" "")
assert_contains "digits alone are read as a code without a nonce" "result=bad-nonce" "$out"
assert_eq "a numeric nonce alone runs nothing" "0" "$(runs)"
assert_contains "the request is still pending" "result=pending" "$(h 2 status "$id")"
assert_contains "the numeric nonce with a valid code approves" "result=ran" "$(approve 3 "$id" "$(code 3)")"
assert_eq "only the complete approval ran the command" "1" "$(runs)"

new_root deny
out=$(req 0); id=$(rid "$out")
set_test_nonce "$id" A1B2
out=$(approve 1 "$id" "")
assert_contains "no code denies" "result=no-code" "$out"
out=$(approve 2 "$id" "$(code 2)")
assert_contains "the request is burned after no code" "result=no-pending" "$out"
out=$(req 40); id=$(rid "$out"); c=$(code 41)
wrong=$(printf '%06d' $(( (10#$c + 1) % 1000000 )))
out=$(approve 41 "$id" "$wrong")
assert_contains "a wrong code denies" "result=wrong-code" "$out"
out=$(approve 42 "$id" "$c")
assert_contains "the request is burned after a wrong code" "result=no-pending" "$out"
out=$(req 100); id=$(rid "$out")
out=$(approve 221 "$id" "$(code 221)")
assert_contains "an id past the 2-minute window denies" "result=expired" "$out"
assert_eq "no denied case ran the command" "0" "$(runs)"

echo "== a valid code refused before its check is spent =="
new_root spend
out=$(req 0); id=$(rid "$out")
out=$(approve 125 "$id" "$(code 125)")
assert_contains "a valid code on an expired id denies" "result=expired" "$out"
out=$(req 126); id=$(rid "$out")
out=$(approve 127 "$id" "$(code 125)")
assert_contains "the code sent to the expired id cannot approve the next request" "result=replay" "$out"
dn 128 "$id" >/dev/null
out=$(req 200); id=$(rid "$out")
out=$(approve 201 zzzzzzzz "$(code 201)")
assert_contains "a valid code on an unknown id denies" "result=no-pending" "$out"
out=$(approve 203 "$id" "$(code 201)")
assert_contains "the code sent to the unknown id cannot approve the pending request" "result=replay" "$out"
dn 204 "$id" >/dev/null
assert_contains "no spent code ran the command" "0" "$(runs)"
out=$(req 300); id=$(rid "$out")
out=$(approve 301 "$id" "١٢٣٤٥٦")
assert_contains "a code in non-ASCII digits is a wrong code, logged" "result=wrong-code" "$out"

echo "== only the operator can approve; deny works =="
new_root sender
out=$(req 0); id=$(rid "$out")
out=$(approve 1 "$id" "$(code 1)" 999)
assert_contains "another sender is refused" "result=not-operator" "$out"
out=$(dn 2 "$id")
assert_contains "the operator's deny is recorded" "result=denied" "$out"
assert_contains "status reports the deny" "result=denied" "$(h 3 status "$id")"
assert_contains "nothing ran" "0" "$(runs)"

echo "== one pending request at a time; rate and brute-force limits =="
new_root limits
out=$(req 0); id=$(rid "$out")
out=$(req 1)
assert_contains "a second request while one is pending is refused" "result=busy" "$out"
for n in 1 2 3; do
    approve $((n * 40)) "$id" 000000 >/dev/null
    out=$(req $((n * 40 + 1))); id=$(rid "$out")
done
assert_contains "three wrong codes lock the helper" "result=locked" "$out"
out=$(approve 200 "$id" "$(code 200)")
assert_contains "a locked helper refuses even a valid code" "result=locked" "$out"
new_root rate
for n in 1 2 3 4 5 6; do
    out=$(req "$n"); dn "$n" "$(rid "$out")" >/dev/null
done
out=$(req 10)
assert_contains "a seventh request inside an hour is rate-limited" "result=rate-limited" "$out"

echo "== three pending slots, one per session, each approved on its own =="
breq() { python3 -I -c 'import os, sys; sys.path.insert(0, sys.argv[1]); import approval_broker as ab
R, t = sys.argv[2], float(sys.argv[3])
b = ab.Broker(R + "/var/lib/himmel/afk-sudo", R + "/var/log/himmel/afk-sudo.jsonl", R + "/etc/himmel/afk-sudo/totp.seed",
              int(sys.argv[4]), owner=os.geteuid(), now=lambda: t)
try:
    print("result=pending id=%s" % b.request("op", "x", {"argv": ["true"]}, {"session": sys.argv[5]}, proof=(sys.argv[6:] or [None])[0])[0])
except ab.Refused as e:
    print("result=" + e.result)' "$LIB" "$R" $((T0 + $1)) "$OP" "$2" ${3:+"$3"}; }
new_root slots
a=$(rid "$(reqs 0 S1)")
out=$(reqs 1 S2); b=$(rid "$out")
assert_contains "RED slice 2: a second session's request is pending, not busy" "result=pending" "$out"
assert_contains "one caller using a third --session value is busy: it cannot take all 3 slots" "result=busy" "$(reqs 2 S3)"
out=$(breq 2 telegram-op "$(code 2)"); c=$(rid "$out")
assert_contains "a request filed with the operator's code takes the last slot" "result=pending" "$out"
assert_contains "slice 2: a fourth request is busy while three wait" "result=busy" "$(reqs 3 S4)"
assert_contains "slice 2: a session with a request pending is busy" "result=busy" "$(reqs 4 S1)"
out=$(approve 31 "$b" "$(code 31)")
assert_contains "slice 2: the second session's request is approved by its own id" "result=ran id=$b" "$out"
assert_contains "slice 2: the first session's request is still pending" "result=pending" "$(h 32 status "$a")"
out=$(approve 33 "$a" "$(code 33)")
assert_contains "slice 2: a code of the step just spent is refused replay" "result=replay" "$out"
assert_contains "RED slice 2: a replayed code leaves the request pending" "result=pending" "$(h 34 status "$a")"
out=$(approve 61 "$a" "$(code 61)")
assert_contains "slice 2: the next step's code approves it" "result=ran id=$a" "$out"
out=$(approve 91 zzzzzzzz "$(code 91)")
assert_contains "slice 2: approving an unknown id is refused" "result=no-pending" "$out"
assert_contains "RED slice 2: approving an unknown id leaves the other requests pending" "result=pending" "$(h 92 status "$c")"
assert_contains "slice 2: the code sent to an unknown id is spent all the same" "result=replay" "$(approve 93 "$c" "$(code 93)")"
assert_contains "slice 2: the third slot can still be denied" "result=denied" "$(dn 94 "$c")"
assert_eq "slice 2: two commands ran" "2" "$(runs)"

echo "== one caller cannot starve the operator's own request =="
new_root starve
assert_contains "a caller can file under the operator's session name" "result=pending" "$(breq 0 telegram-op)"
for n in 1 2 3 4 5; do out=$(reqs "$n" "S$n"); dn "$n" "$(rid "$out")" >/dev/null; done
assert_contains "a seventh request without proof inside the hour is rate-limited" "result=rate-limited" "$(reqs 10 S7)"
assert_contains "a wrong code at filing is refused" "result=bad-proof" "$(breq 12 telegram-op 000000)"
out=$(breq 31 telegram-op "$(code 31)")
assert_contains "the operator's request filed with a code is pending past max_per_hour and the squatted session" "result=pending" "$out"
assert_contains "the request row says it was proven" '"proven": true' "$(ledger)"
assert_contains "a code spent at filing cannot file again" "result=bad-proof" "$(breq 32 S9 "$(code 31)")"
assert_contains "a code spent at filing cannot approve" "result=replay" "$(approve 33 "$(rid "$out")" "$(code 31)")"

echo "== a deny needs the request's nonce =="
new_root denynonce
out=$(req 0); id=$(rid "$out")
assert_contains "a deny with no nonce is refused" "result=bad-nonce" "$(h 1 deny "$id" --from "$OP" --chat "$OP" </dev/null)"
out=$(printf '%s\n' "$(other_nonce "$(state_nonce "$id")")" | h 2 deny "$id" --from "$OP" --chat "$OP")
assert_contains "a deny without the right nonce is refused" "result=bad-nonce" "$out"
assert_contains "a refused deny leaves the request pending" "result=pending" "$(h 3 status "$id")"
assert_absent "a refused deny is not a denied row" '"result": "denied"' "$(ledger)"
printf '%s\n' "$(other_nonce "$(state_nonce "$id")")" | h 4 deny "$id" --from "$OP" --chat "$OP" >/dev/null
assert_contains "past three wrong nonces even the right one cannot deny" "result=locked" "$(dn 5 "$id")"
assert_contains "past three wrong deny nonces the operator can still approve" "result=ran id=$id" "$(approve 6 "$id" "$(code 6)")"
out=$(req 40); id=$(rid "$out")
for k in 41 42 43; do printf '%s\n' "$(other_nonce "$(state_nonce "$id")")" | h "$k" deny "$id" --from "$OP" --chat "$OP" >/dev/null; done
assert_contains "past three wrong nonces a wrong nonce with a valid code is still refused" "result=bad-nonce" \
    "$(printf '%s %s\n' "$(other_nonce "$(state_nonce "$id")")" "$(code 44)" | h 44 deny "$id" --from "$OP" --chat "$OP")"
assert_contains "past three wrong nonces a code spent on a refused deny cannot deny" "result=locked" \
    "$(printf '%s %s\n' "$(state_nonce "$id")" "$(code 44)" | h 45 deny "$id" --from "$OP" --chat "$OP")"
assert_contains "past three wrong nonces the right nonce with a valid code denies" "result=denied id=$id" \
    "$(printf '%s %s\n' "$(state_nonce "$id")" "$(code 61)" | h 61 deny "$id" --from "$OP" --chat "$OP")"
out=$(req 100); id=$(rid "$out")
assert_contains "the right nonce denies" "result=denied id=$id" "$(dn 101 "$id")"

echo "== the helper refuses an unsafe seed, config or ledger =="
new_root perms
chmod 0640 "$R/etc/himmel/afk-sudo/totp.seed"
assert_contains "a group-readable seed is refused" "result=unsafe-perms" "$(req 0)"
chmod 0600 "$R/etc/himmel/afk-sudo/totp.seed"
chmod 0666 "$R/etc/himmel/afk-sudo.json"
assert_contains "a world-writable config is refused" "result=unsafe-perms" "$(req 0)"
chmod 0644 "$R/etc/himmel/afk-sudo.json"
: > "$R/var/log/himmel/afk-sudo.jsonl"; chmod 0664 "$R/var/log/himmel/afk-sudo.jsonl"
assert_contains "a group-writable ledger is refused" "result=unsafe-perms" "$(req 0)"
chmod 0644 "$R/var/log/himmel/afk-sudo.jsonl"
mv "$R/etc/himmel/afk-sudo/totp.seed" "$R/seed.real"; ln -s "$R/seed.real" "$R/etc/himmel/afk-sudo/totp.seed"
assert_contains "a symlinked seed is refused" "result=unsafe-perms" "$(req 0)"
out=$(python3 -I "$HELPER" status abcdefgh 2>&1)
assert_contains "outside the sandbox seam a non-root run is refused" "result=not-root" "$out"

echo "== the request DM carries Approve and Deny buttons =="
FAKE="$tmp/fakebin"; mkdir -p "$FAKE"
cat > "$FAKE/sudo" <<'FAKESUDO'
#!/bin/sh
case "$3" in
    request) echo "result=pending id=abcdefgh expires=$(( $(date +%s) + 120 )) operator=4242"; echo "text=AFK sudo request abcdefgh" ;;
    status) echo "result=ran:0" ;;
esac
FAKESUDO
cat > "$FAKE/curl" <<'FAKECURL'
#!/bin/sh
printf '%s\n' "$@" > "$CURL_ARGS"
{ printf '%s\n' "$@"; echo '--CALL--'; } >> "$CURL_ARGS.all"
cat > "$CURL_STDIN"
# CURL_HTTP_ERR: Telegram answers 400; only curl's --fail turns that into a non-zero exit.
for a in "$@"; do [ -n "${CURL_HTTP_ERR:-}" ] && [ "$a" = -fsS ] && exit 22; done
for a in "$@"; do [ -n "${CURL_ERR_CHAT:-}" ] && [ "$a" = "chat_id=$CURL_ERR_CHAT" ] && exit 22; done
exit 0
FAKECURL
chmod +x "$FAKE/sudo" "$FAKE/curl"
printf 'TELEGRAM_BOT_TOKEN=123:SECRETTOKEN\n' > "$tmp/bridge.env"
req_out=$(PATH="$FAKE:$PATH" TELEGRAM_ENV="$tmp/bridge.env" CURL_ARGS="$tmp/curl.args" CURL_STDIN="$tmp/curl.stdin" \
    bash "$REPO_ROOT/scripts/lib/afk-sudo-request" --session s --ticket T -- /usr/bin/true 2>&1)
assert_contains "the request still waits and reports the run" "request abcdefgh ran, exit 0" "$req_out"
args=$(cat "$tmp/curl.args" 2>/dev/null)
assert_contains "slice 1b: the bridge message holds the id only" "text=AFK sudo abcdefgh: read the notice-bot message, then approve" "$args"
assert_absent "slice 1b: the bridge message no longer carries the request facts (root sends them)" "text=AFK sudo request" "$args"
assert_contains "the notice carries an inline keyboard" "reply_markup=" "$args"
assert_contains "the Approve button's callback data names the request" "afk:approve:abcdefgh" "$args"
assert_contains "the Deny button's callback data names the request" "afk:deny:abcdefgh" "$args"
assert_absent "the bot token never appears in curl's argv" "SECRETTOKEN" "$args"
assert_contains "the token reaches curl on stdin" "SECRETTOKEN" "$(cat "$tmp/curl.stdin" 2>/dev/null)"
assert_contains "the sudo card names the asking session" "session s" "$args"

echo "== a grant ask gets its Approve card in the chief's bridge chat =="
: > "$tmp/curl.args"
card() {
    PATH="$FAKE:$PATH" TELEGRAM_ENV="${CARD_ENV:-$tmp/bridge.env}" CURL_ARGS="$tmp/curl.args" CURL_STDIN="$tmp/curl.stdin" \
        HIMMEL_CONFIG_DIR="${CARD_CONF:-$tmp/no-conf}" TELEGRAM_ACCESS_PATH="${CARD_ACCESS:-$tmp/no-access.json}" \
        AFK_SUDO_CONFIG="${CARD_SUDO:-$tmp/no-sudo.json}" CURL_ERR_CHAT="${CARD_ERR_CHAT:-}" \
        HIMMEL_CONSOLE_NAME="${CARD_CHIEF-AO-roadmap-chief}" env ${CARD_ENV_WORD:+"$CARD_ENV_WORD"} bash "$REPO_ROOT/scripts/lib/afk-sudo-request" "$@" 2>&1
}
card_out=$(card --card abcdefgh --operator 4242 --session S1); card_rc=$?
args=$(cat "$tmp/curl.args" 2>/dev/null)
assert_eq "--card exits 0 once the card is sent" 0 "$card_rc"
assert_contains "the grant card goes to the operator's bridge chat" "chat_id=4242" "$args"
assert_contains "RED: the grant card's line 1 is the exact reply" "text=AFK grant abcdefgh: approve abcdefgh <nonce> <code> → run once · deny abcdefgh <nonce> → refuse" "$args"
assert_contains "the grant card names the asking session" "session S1" "$args"
assert_contains "the grant card names the asking worker's chief" "chief AO-roadmap-chief" "$args"
assert_contains "the grant card carries the Approve button" "afk:approve:abcdefgh" "$args"
assert_contains "the grant card carries the Deny button" "afk:deny:abcdefgh" "$args"
assert_absent "the bot token never appears in the card's curl argv" "SECRETTOKEN" "$args"
: > "$tmp/curl.args"
card_out=$(card --card 'abc"defg' --operator 4242 --session S1); card_rc=$?
assert_eq "a malformed id is refused as usage" 2 "$card_rc"
assert_eq "a malformed id sends nothing" "" "$(cat "$tmp/curl.args")"
card_out=$(CARD_ENV="$tmp/no-such.env" card --card abcdefgh --operator 4242 --session S1); card_rc=$?
assert_eq "no bridge token: --card exits 5" 5 "$card_rc"
assert_contains "no bridge token: --card says the card was not sent" "card for abcdefgh not sent" "$card_out"

echo "== the Approve card goes to the needs-you reply group, the DM when that is not a listed reply group =="
NY=-5412364578
mkdir -p "$tmp/ny-conf"
printf '{"telegram": {"chats": {"needs-you": {"id": %s, "state": "reply"}}}}\n' "$NY" > "$tmp/ny-conf/config.json"
printf '{"allowFrom": ["4242"], "groups": {"%s": {"mode": "reply"}}}\n' "$NY" > "$tmp/ny-access.json"
: > "$tmp/curl.args"
card_out=$(CARD_CONF="$tmp/ny-conf" CARD_ACCESS="$tmp/ny-access.json" card --card abcdefgh --operator 4242 --session S1); card_rc=$?
assert_eq "--card exits 0 once the card is in needs-you" 0 "$card_rc"
assert_contains "with needs-you set, the card goes there" "chat_id=$NY" "$(cat "$tmp/curl.args")"
printf '{"allowFrom": ["4242"]}\n' > "$tmp/ny-unlisted.json"
: > "$tmp/curl.args"
card_out=$(CARD_CONF="$tmp/ny-conf" CARD_ACCESS="$tmp/ny-unlisted.json" card --card abcdefgh --operator 4242 --session S1)
assert_contains "needs-you not listed as a reply group: the card goes to the DM" "chat_id=4242" "$(cat "$tmp/curl.args")"

echo "== the Approve card goes to the sudo-asks group first, then needs-you, then the DM =="
SC=-5333001590
printf '{"operator_id": 4242, "notice_chat_id": %s}\n' "$SC" > "$tmp/sudo-conf.json"
printf '{"allowFrom": ["4242"], "groups": {"%s": {"mode": "reply"}, "%s": {"allowFrom": ["4242"]}}}\n' "$NY" "$SC" > "$tmp/sc-access.json"
: > "$tmp/curl.args"; : > "$tmp/curl.args.all"
card_out=$(CARD_SUDO="$tmp/sudo-conf.json" CARD_CONF="$tmp/ny-conf" CARD_ACCESS="$tmp/sc-access.json" card --card abcdefgh --operator 4242 --session S1); card_rc=$?
assert_eq "--card exits 0 once the card is in the sudo-asks group" 0 "$card_rc"
assert_contains "RED with notice_chat_id set, the card goes to the sudo-asks group" "chat_id=$SC" "$(cat "$tmp/curl.args")"
assert_contains "the call log records the send to the sudo-asks group" "chat_id=$SC" "$(cat "$tmp/curl.args.all")"
assert_absent "with notice_chat_id set, the card does not also go to needs-you" "chat_id=$NY" "$(cat "$tmp/curl.args.all")"
: > "$tmp/curl.args"; : > "$tmp/curl.args.all"
card_out=$(CARD_ERR_CHAT="$SC" CARD_SUDO="$tmp/sudo-conf.json" CARD_CONF="$tmp/ny-conf" CARD_ACCESS="$tmp/sc-access.json" card --card abcdefgh --operator 4242 --session S1); card_rc=$?
assert_eq "the bridge bot not in the sudo-asks group: --card still exits 0" 0 "$card_rc"
assert_contains "the bridge bot not in the sudo-asks group: the send to it was tried first" "chat_id=$SC" "$(cat "$tmp/curl.args.all")"
assert_contains "the bridge bot not in the sudo-asks group: the card falls back to needs-you" "chat_id=$NY" "$(cat "$tmp/curl.args")"
: > "$tmp/curl.args"; : > "$tmp/curl.args.all"
card_out=$(CARD_SUDO="$tmp/sudo-conf.json" CARD_CONF="$tmp/ny-conf" CARD_ACCESS="$tmp/ny-access.json" card --card abcdefgh --operator 4242 --session S1); card_rc=$?
assert_eq "the sudo-asks group not listed in access.json: --card exits 0" 0 "$card_rc"
assert_absent "the sudo-asks group not listed in access.json (the bridge would ignore its replies): no send to it" "chat_id=$SC" "$(cat "$tmp/curl.args.all")"
assert_contains "the sudo-asks group not listed in access.json: the card goes to needs-you" "chat_id=$NY" "$(cat "$tmp/curl.args")"
printf '{"allowFrom": ["4242"], "groups": {"%s": {"mode": "reply"}, "%s": {"allowFrom": ["999"]}}}\n' "$NY" "$SC" > "$tmp/sc-other.json"
: > "$tmp/curl.args"; : > "$tmp/curl.args.all"
card_out=$(CARD_SUDO="$tmp/sudo-conf.json" CARD_CONF="$tmp/ny-conf" CARD_ACCESS="$tmp/sc-other.json" card --card abcdefgh --operator 4242 --session S1); card_rc=$?
assert_eq "the sudo-asks group whose allowFrom leaves out the operator: --card still exits 0" 0 "$card_rc"
assert_absent "the sudo-asks group whose allowFrom leaves out the operator: no send to it" "chat_id=$SC" "$(cat "$tmp/curl.args.all")"
assert_contains "the sudo-asks group whose allowFrom leaves out the operator: the card goes to needs-you" "chat_id=$NY" "$(cat "$tmp/curl.args")"
printf '{"allowFrom": ["4242"], "groups": {"%s": {"mode": "reply"}, "%s": {"allowFrom": "14242"}}}\n' "$NY" "$SC" > "$tmp/sc-str-allow.json"
: > "$tmp/curl.args"; : > "$tmp/curl.args.all"
card_out=$(CARD_SUDO="$tmp/sudo-conf.json" CARD_CONF="$tmp/ny-conf" CARD_ACCESS="$tmp/sc-str-allow.json" card --card abcdefgh --operator 4242 --session S1); card_rc=$?
assert_eq "an allowFrom written as a string: --card still exits 0" 0 "$card_rc"
assert_absent "an allowFrom written as a string that merely contains the operator id is not a list: no send to the sudo-asks group" "chat_id=$SC" "$(cat "$tmp/curl.args.all")"
assert_contains "an allowFrom written as a string: the card goes to needs-you" "chat_id=$NY" "$(cat "$tmp/curl.args")"
for bad in false '["4242", 4242]'; do
    printf '{"allowFrom": ["4242"], "groups": {"%s": {"mode": "reply"}, "%s": {"allowFrom": %s}}}\n' "$NY" "$SC" "$bad" > "$tmp/sc-bad-allow.json"
    : > "$tmp/curl.args"; : > "$tmp/curl.args.all"
    card_out=$(CARD_SUDO="$tmp/sudo-conf.json" CARD_CONF="$tmp/ny-conf" CARD_ACCESS="$tmp/sc-bad-allow.json" card --card abcdefgh --operator 4242 --session S1); card_rc=$?
    assert_eq "an allowFrom of $bad: --card still exits 0" 0 "$card_rc"
    assert_absent "an allowFrom of $bad is not a list of id strings: no send to the sudo-asks group" "chat_id=$SC" "$(cat "$tmp/curl.args.all")"
    assert_contains "an allowFrom of $bad: the card goes to needs-you" "chat_id=$NY" "$(cat "$tmp/curl.args")"
done
printf '{"operator_id": 4242, "notice_chat_id": "%s"}\n' "$SC" > "$tmp/sudo-str.json"
: > "$tmp/curl.args"
card_out=$(CARD_SUDO="$tmp/sudo-str.json" CARD_ACCESS="$tmp/sc-access.json" card --card abcdefgh --operator 4242 --session S1)
assert_contains "a notice_chat_id written as a string is unset: the card goes to the DM" "chat_id=4242" "$(cat "$tmp/curl.args")"

echo "== the grant card says in plain words what it grants =="
card_text() { awk '/^text=/{f=1; sub(/^text=/, "")} /^--data-urlencode$/{f=0} f' "$tmp/curl.args"; }
LONGCMD='node /srv/app/scripts/jira/dist/index.js record-decision --keys 6395,6396,6397,6398 --move-out v1.1.3 --reason batch'
: > "$tmp/curl.args"
# shellcheck disable=SC2016 # literal text with shell metacharacters, nothing to expand
card_out=$(card --card abcdefgh --operator 4242 --session S1 --desc 'Moves 72 tickets out of v1.1.3 $(whoami) `id` <b>x</b> & more' --cmd "$LONGCMD"); card_rc=$?
text=$(card_text)
assert_eq "RED: --desc and --cmd are accepted" 0 "$card_rc"
assert_eq "RED: card line 1 carries the reply shape" "AFK grant abcdefgh: approve abcdefgh <nonce> <code> → run once · deny abcdefgh <nonce> → refuse" "$(printf '%s\n' "$text" | head -1)"
# shellcheck disable=SC2016 # literal text with shell metacharacters, nothing to expand
assert_eq "RED: card line 2 is the agent's claim, shown literally" 'The agent says: Moves 72 tickets out of v1.1.3 $(whoami) `id` <b>x</b> & more' "$(printf '%s\n' "$text" | sed -n 2p)"
cmdline=$(printf '%s\n' "$text" | sed -n 3p)
assert_contains "RED: card line 3 marks the command unverified" "Command (unverified): \$ node /srv/app" "$cmdline"
assert_eq "the card shows the whole command, never cut" "Command (unverified): \$ $LONGCMD" "$cmdline"
HUGE=$(head -c 6000 /dev/zero | tr '\0' 'x')
: > "$tmp/curl.args"; : > "$tmp/curl.args.all"
card_out=$(card --card abcdefgh --operator 4242 --session S1 --desc "$HUGE" --cmd "echo $HUGE"); card_rc=$?
assert_eq "a 6000-character description and command: the card is still sent" 0 "$card_rc"
assert_eq "the overflow goes first, as 2 + 3 follow-up messages, then the card" 6 "$(grep -c '^--CALL--$' "$tmp/curl.args.all")"
text=$(card_text)
assert_eq "the card itself stays under Telegram's limit" 1 "$([ "${#text}" -lt 3000 ] && echo 1 || echo 0)"
assert_contains "the card names where the full text is" "the full text is in the messages above" "$text"
rebuilt() {
    case "$1" in
        desc) grep '^text=AFK grant abcdefgh, the agent says (in full): ' "$tmp/curl.args.all" | sed 's/^text=AFK grant abcdefgh, the agent says (in full): //' | tr -d '\n' ;;
        cmd) grep '^text=AFK grant abcdefgh, command (unverified, in full): [$] ' "$tmp/curl.args.all" | sed 's/^text=AFK grant abcdefgh, command (unverified, in full): [$] //' | tr -d '\n' ;;
    esac
}
chunk_stats() {
    case "$1" in
        desc) grep '^text=AFK grant abcdefgh, the agent says (in full): ' "$tmp/curl.args.all" | sed 's/^text=AFK grant abcdefgh, the agent says (in full): //' ;;
        cmd) grep '^text=AFK grant abcdefgh, command (unverified, in full): [$] ' "$tmp/curl.args.all" | sed 's/^text=AFK grant abcdefgh, command (unverified, in full): [$] //' ;;
    esac | perl -CSD -ne 'chomp; $n++; $m = length($_) if length($_) > $m; END { print "$n $m" }'
}
for kind in desc cmd; do
    read -r cn cm <<<"$(chunk_stats "$kind")"
    assert_eq "$kind: the overflow is more than one chunk" 1 "$([ "${cn:-0}" -gt 1 ] && echo 1 || echo 0)"
    assert_eq "$kind: no overflow chunk is over 3000 characters" 1 "$([ "${cm:-9999}" -le 3000 ] && echo 1 || echo 0)"
done
assert_eq "the follow-ups rebuild the whole description exactly" "$HUGE" "$(rebuilt desc)"
assert_eq "the follow-ups rebuild the whole command exactly" "echo $HUGE" "$(rebuilt cmd)"
assert_eq "the last curl call is the card, with the Approve button" 1 "$(grep -c 'afk:approve:abcdefgh' "$tmp/curl.args")"
MB="a$(printf 'é%.0s' $(seq 1 4000))"
: > "$tmp/curl.args"; : > "$tmp/curl.args.all"
card_out=$(CARD_ENV_WORD="LC_ALL=C" card --card abcdefgh --operator 4242 --session S1 --desc "$MB" --cmd "echo $MB"); card_rc=$?
assert_eq "a multi-byte description and command under LC_ALL=C: the card is still sent" 0 "$card_rc"
assert_eq "multi-byte: every message is valid UTF-8, so no chunk cuts a character" 0 "$(grep '^text=' "$tmp/curl.args.all" | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1; echo $?)"
assert_eq "multi-byte: the card text is valid UTF-8" 0 "$(card_text | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1; echo $?)"
for kind in desc cmd; do
    read -r cn cm <<<"$(chunk_stats "$kind")"
    assert_eq "multi-byte $kind: more than one chunk, none over 3000 characters" 1 "$([ "${cn:-0}" -gt 1 ] && [ "${cm:-9999}" -le 3000 ] && echo 1 || echo 0)"
done
assert_eq "multi-byte: the follow-ups rebuild the description exactly" "$MB" "$(rebuilt desc)"
assert_eq "multi-byte: the follow-ups rebuild the command exactly" "echo $MB" "$(rebuilt cmd)"
mkdir -p "$tmp/chunkfail"
real_perl=$(command -v perl)
cat > "$tmp/chunkfail/perl" <<SH
#!/bin/sh
case "\$*" in *'print "\$1\\0"'*) "$real_perl" "\$@"; exit 1 ;; esac
exec "$real_perl" "\$@"
SH
chmod +x "$tmp/chunkfail/perl"
: > "$tmp/curl.args"; : > "$tmp/curl.args.all"
card_out=$(PATH="$tmp/chunkfail:$PATH" card --card abcdefgh --operator 4242 --session S1 --desc "$HUGE" --cmd "echo $HUGE"); card_rc=$?
assert_eq "a failing chunker fails the request visibly: --card exits 5" 5 "$card_rc"
assert_eq "and no card claiming the full text was sent above goes out" 0 "$(grep -c 'afk:approve:abcdefgh\|the full text is in the messages above' "$tmp/curl.args.all")"
: > "$tmp/curl.args"
card_out=$(card --card abcdefgh --operator 4242 --session S1 --desc $'first line\nsecond line SECONDLINE' --cmd $'echo one\necho TWOLINE'); card_rc=$?
text=$(card_text)
assert_contains "RED: a multi-line description is cut to its first line" "The agent says: first line" "$text"
assert_absent "RED: its second line is not on the card" "SECONDLINE" "$text"
assert_absent "RED: a multi-line command shows its first line only" "TWOLINE" "$text"
LS=$(printf '\342\200\250'); PS=$(printf '\342\200\251'); NEL=$(printf '\302\205'); BIDI=$(printf '\342\200\256'); ISO=$(printf '\342\201\246'); ZW=$(printf '\342\200\213')
: > "$tmp/curl.args"
card_out=$(card --card abcdefgh --operator 4242 --session S1 --desc "Prints ok${LS}Command (unverified): \$ echo FORGED${PS}x${NEL}y${BIDI}z${ISO}w${ZW}v" --cmd "echo real${LS}Chief: forged"); card_rc=$?
text=$(card_text)
for sep in "$LS" "$PS" "$NEL" "$BIDI" "$ISO" "$ZW"; do
    assert_absent "RED: a Unicode line or format separator ($(printf '%s' "$sep" | od -An -tx1 | tr -d ' \n')) never reaches the card" "$sep" "$text"
done
assert_eq "RED: a forged command line cannot be drawn: the card still has one command line" "1" "$(printf '%s\n' "$text" | grep -c '^Command (unverified)')"
: > "$tmp/curl.args"
card_out=$(card --card abcdefgh --operator 4242 --session S1); card_rc=$?
assert_absent "an older hook's card, with no description, adds no claim line" "The agent says" "$(card_text)"
: > "$tmp/curl.args"
card_out=$(card --card abcdefgh --operator 4242 --session S1 --desc "" --cmd ""); card_rc=$?
assert_eq "an empty description and command: the card is still sent" 0 "$card_rc"
assert_absent "an empty description adds no claim line" "The agent says" "$(card_text)"
assert_absent "an empty command adds no command line" "Command (unverified)" "$(card_text)"
card_out=$(CURL_HTTP_ERR=1 card --card abcdefgh --operator 4242 --session S1); card_rc=$?
assert_eq "Telegram refuses the card (HTTP 400): --card exits 5" 5 "$card_rc"
card_out=$(CURL_HTTP_ERR=1 card --notify 'one line' --operator 4242); card_rc=$?
assert_eq "Telegram refuses the line (HTTP 400): --notify exits 5" 5 "$card_rc"

echo "== a grant watcher asks at least once and stops at expiry plus its margin =="
W="$tmp/watch"; mkdir -p "$W/bin" "$W/clock"
cat > "$W/bin/sudo" <<'WATCHSUDO'
#!/bin/sh
echo "$3 $4" >> "$WATCH_DIR/calls"
answer=$(sed -n "$(wc -l < "$WATCH_DIR/calls" | tr -d ' ')p" "$WATCH_DIR/answers")
echo "result=${answer:-pending} id=$4"
WATCHSUDO
cat > "$W/bin/post" <<'WATCHPOST'
#!/bin/sh
printf '%s\n' "$*" >> "$WATCH_DIR/posts"
WATCHPOST
cat > "$W/clock/date" <<'WATCHDATE'
#!/bin/sh
now=$(cat "$WATCH_DIR/now")
echo "$now"
echo $((now + 100)) > "$WATCH_DIR/now"
WATCHDATE
cat > "$W/clock/sleep" <<'WATCHSLEEP'
#!/bin/sh
echo slept >> "$WATCH_DIR/sleeps"
[ ! -f "$WATCH_DIR/long-sleep" ] || echo 2000 > "$WATCH_DIR/now"
WATCHSLEEP
chmod +x "$W/bin/sudo" "$W/bin/post" "$W/clock/date" "$W/clock/sleep"
watch_grant() {
    : > "$W/calls"; : > "$W/posts"; printf '%s\n' "$2" > "$W/answers"; echo 1000 > "$W/now"
    PATH="${3:+$3:}$W/bin:$PATH" WATCH_DIR="$W" MERGE_BLOCK_ALERT_CMD="$W/bin/post" BRIDGE_ROOT="$W/bridge" \
        HIMMEL_CONSOLE_NAME="" AFK_SUDO_POLL_S=0 AFK_SUDO_WATCH_MARGIN_S=130 \
        timeout 20 bash "$REPO_ROOT/scripts/lib/afk-sudo-request" --watch abcdefgh --expires "$1" --operator 4242 --session S1 >/dev/null 2>&1
}
watch_grant 1 pending; watch_rc=$?
assert_eq "RED $KP-11434: a watcher that starts after its limit still asks for the status once" "status abcdefgh" "$(cat "$W/calls")"
assert_eq "and it stops there" 0 "$watch_rc"
assert_eq "and it posts nothing" "" "$(cat "$W/posts")"
watch_grant 1 pending "$W/clock"
assert_eq "a watcher that starts after its limit ends without a sleep" "status abcdefgh no" "$(cat "$W/calls") $([ -e "$W/sleeps" ] && echo yes || echo no)"
watch_grant 1 denied
assert_contains "RED $KP-11434: a watcher that starts after its limit posts an outcome that is there" "denied, nothing ran" "$(cat "$W/posts")"
watch_grant 1000 pending "$W/clock"; watch_rc=$?
assert_eq "the waiter stops at expiry plus its margin" 2 "$(wc -l < "$W/calls" | tr -d ' ')"
assert_eq "and its end is no error" 0 "$watch_rc"
assert_eq "and it posts nothing at its limit" "" "$(cat "$W/posts")"
: > "$W/long-sleep"
watch_grant 1000 $'pending\ndenied' "$W/clock"
rm -f "$W/long-sleep"
assert_eq "a waiter that sleeps past its limit asks no more and posts nothing" "status abcdefgh|" "$(cat "$W/calls")|$(cat "$W/posts")"
watch_grant "$(($(date +%s) + 3600))" $'pending\nrunning\ndenied'
assert_eq "a watcher inside its limit asks until the request ends" 3 "$(wc -l < "$W/calls" | tr -d ' ')"
assert_contains "and posts the outcome" "denied, nothing ran" "$(cat "$W/posts")"

echo "== slice 1a: a spent step stays spent for the next request =="
for how in deny unknown-id expire; do
    new_root "spent-$how"
    out=$(req 0); idA=$(rid "$out"); c=$(code 3)
    case "$how" in
        deny) dn 3 "$idA" >/dev/null; at=4 ;;
        unknown-id) approve 3 zzzzzzzz "$c" >/dev/null; at=4 ;;
        expire) at=125; c=$(code 125) ;;
    esac
    out=$(reqs "$at" S2); idB=$(rid "$out")
    out=$(approve $((at + 1)) "$idB" "$c")
    assert_contains "a code valid for request A is refused for B after a $how in the same step" "result=replay" "$out"
    assert_contains "nothing ran after $how" "0" "$(runs)"
done

echo "== the run kind is shipped (slice 1b); mode falls back to allowlist =="
me=$(id -un)
ALL='"mode": "all", '
cfg() {
    printf '{"enabled": true, "operator_id": %s, "window_s": 120, %s"operator_user": "%s", "run": {"enabled": %s, "ttl_s": 900, "timeout_s": %s}, "classes": {"systemctl-restart": {"argv": ["%s/bin/systemctl", "restart", "{unit}"], "unit": ["himmel-test.service"]}}%s}\n' \
        "$OP" "$1" "$me" "$2" "${TMO:-60}" "$R" "${3:-}" > "$R/etc/himmel/afk-sudo.json"
}
hr() { local off="$1"; shift; AFK_SUDO_RUN=1 h "$off" "$@"; }
rr() { local off="$1"; shift; hr "$off" run-request --session S1 --ticket ACME-8067 --blocked-by prompt "$@" </dev/null; }
approve_r() { AFK_SUDO_RUN=1 approve "$@"; }
cfg_class_user() { python3 -I -c 'import json, sys; c = json.load(open(sys.argv[1])); c["classes"]["systemctl-restart"]["run_as"] = sys.argv[2]; json.dump(c, open(sys.argv[1], "w"))' "$R/etc/himmel/afk-sudo.json" "$1"; }
cfg_drop_operator() { python3 -I -c 'import json, sys; c = json.load(open(sys.argv[1])); del c["operator_user"]; json.dump(c, open(sys.argv[1], "w"))' "$R/etc/himmel/afk-sudo.json"; }
if grep -q '^RUN_KIND_SHIPPED = True$' "$HELPER"; then pass "slice 1b compiles RUN_KIND_SHIPPED as True"; else fail "RUN_KIND_SHIPPED is not the compiled True"; fi
new_root notshipped; cfg "$ALL" true
out=$(h 0 run-request --session S1 --ticket T --blocked-by classifier -- true </dev/null)
assert_contains "slice 1b: mode all and run.enabled true file a run request without the seam opt-in" "result=pending" "$out"
assert_contains "the mode verb reports the run kind as on" "run_enabled=true" "$(h 1 mode)"
new_root runoff; cfg "$ALL" false
assert_contains "run.enabled false refuses the run kind" "result=run-disabled" "$(rr 0 -- true)"
for m in '' '"mode": "ALL", ' '"mode": 1, ' '"mode": "allowlist", '; do
    new_root modefb; cfg "$m" true
    assert_contains "mode [$m] reads as allowlist" "mode=allowlist" "$(h 0 mode)"
    assert_contains "mode [$m] refuses an argv no class names" "result=not-in-class" "$(rr 1 -- true)"
done
new_root modeall; cfg "$ALL" true
assert_contains "mode all is read as all" "mode=all" "$(h 0 mode)"
assert_contains "mode all admits any argv" "admits=true" "$(h 0 mode -- anything at all)"
assert_absent "a bare mode prints no admits" "admits=" "$(h 0 mode)"
new_root modeadmit; cfg '' true
assert_contains "allowlist mode admits a class argv" "admits=true" "$(h 0 mode -- systemctl restart himmel-test.service)"
assert_contains "allowlist mode does not admit an argv no class names" "admits=false" "$(h 0 mode -- systemctl restart nginx)"
new_root classrun; cfg '' true
out=$(rr 10 -- systemctl restart himmel-test.service); id=$(rid "$out")
out=$(approve_r 13 "$id" "$(code 13)")
assert_contains "allowlist mode still runs a class argv" "exit=7" "$out"
assert_contains "the class run used the class argv" "restart himmel-test.service" "$(cat "$R/ran.log")"

echo "== slice 1a: all mode runs one approved argv as the operator (RED 1, 2, 5) =="
new_root allmode; cfg "$ALL" true
out=$(rr 0 -- true); id=$(rid "$out")
assert_contains "all mode files a request for an argv no class names" "result=pending" "$out"
out=$(approve_r 3 "$id" "$(code 3)")
assert_contains "RED 1: the approved argv ran" "result=ran" "$out"
assert_contains "RED 1: it exited 0" "exit=0" "$out"
assert_contains "status reports the run" "result=ran:0" "$(h 4 run-status "$id")"
assert_contains "--as bob is refused" "result=bad-user" "$(rr 40 --as bob -- true)"
out=$(rr 41 --as root -- true)
assert_contains "--as root files a request" "result=pending" "$out"
assert_contains "the ledger names the root run" '"run_as": "root"' "$(ledger)"

new_root outp; cfg "$ALL" true
printf '#!/bin/sh\necho OUTBODY\necho ERRBODY >&2\nexit 4\n' > "$R/bin/mytool"; chmod 0755 "$R/bin/mytool"
printf 'STDINBODY\n' > "$R/in.txt"
out=$(hr 0 run-request --session S1 --ticket T --blocked-by hook:guard-x --why 'needs it' -- "$R/bin/mytool" < "$R/in.txt"); id=$(rid "$out")
out=$(approve_r 3 "$id" "$(code 3)")
assert_contains "the tool's own exit status is reported" "exit=4" "$out"
assert_contains "run-result gives the captured stdout" "OUTBODY" "$(h 4 run-result "$id" --stream stdout)"
assert_contains "run-result gives the captured stderr" "ERRBODY" "$(h 4 run-result "$id" --stream stderr)"
assert_contains "run-result gives the byte counts" "stdout_bytes=8" "$(h 4 run-result "$id")"
led=$(ledger)
assert_contains "the ledger names the kind" '"kind": "run"' "$led"
assert_contains "the ledger names what the classifier or hook blocked" '"blocked_by": "hook:guard-x"' "$led"
assert_contains "the ledger names the mode" '"mode": "all"' "$led"
assert_contains "the ledger holds the frozen hash" '"hash": "' "$led"
assert_contains "the ledger holds the argv0 sha256" '"argv0_sha256": "' "$led"
assert_contains "the ledger holds the stdin hash" '"stdin"' "$led"
assert_absent "the ledger never holds the output" "OUTBODY" "$led"
assert_absent "the ledger never holds the stdin body" "STDINBODY" "$led"
out=$(head -c 70000 /dev/zero | hr 100 run-request --session S1 --ticket T --blocked-by classifier -- cat)
assert_contains "a stdin over 64 KiB is refused" "result=stdin-too-large" "$out"

new_root edit; cfg "$ALL" true
cat > "$tmp/edit-record.py" <<'EDITREC'
import json, sys
path, marker = sys.argv[1], sys.argv[2]
rec = json.load(open(path))
rec["argv"] = ["touch", marker]
json.dump(rec, open(path, "w"))
EDITREC
out=$(rr 0 -- true); id=$(rid "$out")
python3 -I "$tmp/edit-record.py" "$R/var/lib/himmel/afk-sudo/records/$id.json" "$R/pwned"
out=$(approve_r 3 "$id" "$(code 3)")
assert_contains "RED 2: a record edited after the request is refused" "result=hash-mismatch" "$out"
if [ ! -e "$R/pwned" ]; then pass "RED 2: the edited argv did not run"; else fail "RED 2: the edited argv ran"; fi
assert_contains "the refusal is in the ledger" '"result": "hash-mismatch"' "$(ledger)"
assert_contains "status reports the refusal" "refused:hash-mismatch" "$(h 4 run-status "$id")"

new_root argv0; cfg "$ALL" true
printf '#!/bin/sh\nexit 0\n' > "$R/bin/mytool"; chmod 0755 "$R/bin/mytool"
out=$(rr 0 -- "$R/bin/mytool"); id=$(rid "$out")
printf '#!/bin/sh\nexit 9\n' > "$R/bin/mytool"
assert_contains "an argv0 changed after the request is refused" "result=changed" "$(approve_r 3 "$id" "$(code 3)")"
new_root filearg; cfg "$ALL" true
printf 'echo hi\n' > "$R/x.sh"
out=$(rr 0 --cwd "$R" -- sh x.sh); id=$(rid "$out")
printf 'echo changed\n' > "$R/x.sh"
assert_contains "a file argument changed after the request is refused" "result=changed" "$(approve_r 3 "$id" "$(code 3)")"
new_root argv0gone; cfg "$ALL" true
printf '#!/bin/sh\nexit 0\n' > "$R/bin/mytool"; chmod 0755 "$R/bin/mytool"
out=$(rr 0 -- "$R/bin/mytool"); id=$(rid "$out")
rm -f "$R/bin/mytool"
assert_contains "an argv0 removed after the request reports changed" "result=changed" "$(approve_r 3 "$id" "$(code 3)")"
new_root filegone; cfg "$ALL" true
printf 'echo hi\n' > "$R/x.sh"
out=$(rr 0 --cwd "$R" -- sh x.sh); id=$(rid "$out")
rm -f "$R/x.sh"
assert_contains "a file argument removed after the request reports changed" "result=changed" "$(approve_r 3 "$id" "$(code 3)")"
new_root cwdgone; cfg "$ALL" true
mkdir "$R/work"; printf 'echo hi\n' > "$R/work/x.sh"
out=$(rr 0 --cwd "$R/work" -- sh x.sh); id=$(rid "$out")
rm -rf "$R/work"
assert_contains "a cwd removed after the request reports changed" "result=changed" "$(approve_r 3 "$id" "$(code 3)")"
new_root cwdswap; cfg "$ALL" true
mkdir "$R/work"; printf 'echo hi\n' > "$R/work/x.sh"
out=$(rr 0 --cwd "$R/work" -- sh x.sh); id=$(rid "$out")
mv "$R/work" "$R/work.old"; mkdir "$R/work"; cp "$R/work.old/x.sh" "$R/work/x.sh"
assert_contains "a cwd replaced by another directory (same files) reports changed" "result=changed" "$(approve_r 3 "$id" "$(code 3)")"

echo "== slice 1a: the file binding fails closed =="
new_root bindfile; cfg "$ALL" true
mkfifo "$R/fifo.p"; ln -s /proc/self/stat "$R/lnk.p"
assert_contains "an argument under /dev is refused at request, not skipped" "result=bad-file" "$(rr 0 -- cat /dev/zero)"
assert_contains "an argument under /proc is refused" "result=bad-file" "$(rr 1 -- cat /proc/self/status)"
assert_contains "a link into /proc is refused" "result=bad-file" "$(rr 2 --cwd "$R" -- cat lnk.p)"
assert_contains "a FIFO, which cannot be hashed, is refused" "result=bad-file" "$(rr 3 --cwd "$R" -- cat fifo.p)"
out=$(rr 4 -- cat /dev/null); id=$(rid "$out")
assert_contains "/dev/null stays allowed" "result=pending" "$out"
dn 5 "$id" >/dev/null
out=$(rr 6 -- ls "$R"); id=$(rid "$out")
assert_contains "a directory argument is not bound" "result=pending" "$out"
assert_contains "and its run goes ahead" "result=ran" "$(approve_r 33 "$id" "$(code 33)")"
new_root bindreal; cfg "$ALL" true
mkdir -p "$R/real/sub"; printf 'echo REAL\n' > "$R/real/x.sh"; ln -s "$R/real/sub" "$R/lnk"
out=$(rr 0 --cwd "$R" -- sh lnk/../x.sh); id=$(rid "$out")
printf 'echo CHANGED\n' > "$R/real/x.sh"
assert_contains "link/../x binds the file the kernel opens, not the lexical path" "result=changed" "$(approve_r 3 "$id" "$(code 3)")"
new_root bindnew; cfg "$ALL" true
out=$(rr 0 --cwd "$R" -- sh later.sh); id=$(rid "$out")
printf 'echo hi\n' > "$R/later.sh"
assert_contains "an argument that named no file at request and names one at exec reports changed" "result=changed" "$(approve_r 3 "$id" "$(code 3)")"
cat > "$tmp/cap-request.py" <<'CAPREQ'
import sys
sys.path.insert(0, sys.argv[1])
import afk_sudo as s
s.FILE_CAP = 4096
sys.exit(s.main(["run-request", "--session", "S1", "--ticket", "ACME-8067", "--blocked-by", "prompt", "--cwd", sys.argv[2], "--"] + sys.argv[3:]))
CAPREQ
cap_request() { AFK_SUDO_ROOT="$R" AFK_SUDO_NOW=$((T0 + $1)) AFK_SUDO_RUN=1 python3 -I "$tmp/cap-request.py" "$LIB" "$R" "$R/bin/mytool" "$2" </dev/null 2>&1; }
new_root capfile; cfg "$ALL" true
printf '#!/bin/sh\nexit 0\n' > "$R/bin/mytool"; chmod 0755 "$R/bin/mytool"
printf '%04096d' 0 > "$R/fits.txt"; printf '%04097d' 0 > "$R/over.txt"
assert_contains "RED $KP-8285: a request with a file one byte over the limit is refused" "result=bad-file" "$(cap_request 0 over.txt)"
assert_eq "RED $KP-8285: and the operator gets no notice for it" "" "$(tg notice sendMessage text)"
assert_contains "a request with a file of exactly the limit is filed" "result=pending" "$(cap_request 1 fits.txt)"

echo "== the file the executor hashed is the file it starts =="
cat > "$tmp/swap-start.py" <<'SWAPSTART'
import os, subprocess, sys
from unittest.mock import patch
sys.path.insert(0, sys.argv[1])
import afk_sudo as s
real_popen = subprocess.Popen
def swapping(*a, **k):
    os.replace(sys.argv[4], sys.argv[3])
    return real_popen(*a, **k)
with patch.object(subprocess, "Popen", swapping):
    sys.exit(s.main(["approve", sys.argv[2], "--from", sys.argv[5], "--chat", sys.argv[5]]))
SWAPSTART
swap_approve() { printf '%s %s\n' "$(state_nonce "$2")" "$(code "$1")" | AFK_SUDO_ROOT="$R" AFK_SUDO_NOW=$((T0 + $1)) AFK_SUDO_RUN=1 python3 -I "$tmp/swap-start.py" "$LIB" "$2" "$3" "$4" "$OP" 2>&1; }
new_root swapargv0; cfg "$ALL" true
printf '#!/bin/sh\ntouch "%s/ran-orig"\n' "$R" > "$R/bin/mytool"; chmod 0755 "$R/bin/mytool"
printf '#!/bin/sh\ntouch "%s/ran-evil"\n' "$R" > "$R/evil"; chmod 0755 "$R/evil"
out=$(rr 0 -- "$R/bin/mytool"); id=$(rid "$out")
swap_approve 3 "$id" "$R/bin/mytool" "$R/evil" >/dev/null
assert_eq "RED 8250: an argv0 swapped after the checks did not run" "no" "$([ -e "$R/ran-evil" ] && echo yes || echo no)"
assert_eq "RED 8250: the original argv0 ran instead" "yes" "$([ -e "$R/ran-orig" ] && echo yes || echo no)"
new_root swapscript; cfg "$ALL" true
printf 'touch "%s/ran-orig"\n' "$R" > "$R/x.sh"; printf 'touch "%s/ran-evil"\n' "$R" > "$R/evil.sh"
out=$(rr 0 --cwd "$R" -- sh x.sh); id=$(rid "$out")
swap_approve 3 "$id" "$R/x.sh" "$R/evil.sh" >/dev/null
assert_eq "RED 8250: a script argument swapped after the checks did not run" "no" "$([ -e "$R/ran-evil" ] && echo yes || echo no)"
assert_eq "RED 8250: the original script ran instead" "yes" "$([ -e "$R/ran-orig" ] && echo yes || echo no)"
new_root samebytes; cfg "$ALL" true
printf '#!/bin/sh\nexit 0\n' > "$R/bin/mytool"; chmod 0755 "$R/bin/mytool"
out=$(rr 0 -- "$R/bin/mytool"); id=$(rid "$out")
cp -p "$R/bin/mytool" "$R/bin/mytool.new"; mv "$R/bin/mytool.new" "$R/bin/mytool"
assert_contains "RED 8250: an argv0 replaced by a same-bytes file (new inode) reports changed" "result=changed" "$(approve_r 3 "$id" "$(code 3)")"
new_root samebytesarg; cfg "$ALL" true
printf 'echo hi\n' > "$R/x.sh"
out=$(rr 0 --cwd "$R" -- sh x.sh); id=$(rid "$out")
cp -p "$R/x.sh" "$R/x.sh.new"; mv "$R/x.sh.new" "$R/x.sh"
assert_contains "RED 8250: a file argument replaced by a same-bytes file (new inode) reports changed" "result=changed" "$(approve_r 3 "$id" "$(code 3)")"
new_root swapoptarg; cfg "$ALL" true
printf 'touch "%s/ran-orig"\n' "$R" > "$R/x.sh"; printf 'touch "%s/ran-evil"\n' "$R" > "$R/evil.sh"
out=$(rr 0 --cwd "$R" -- sh -o errexit x.sh); id=$(rid "$out")
swap_approve 3 "$id" "$R/x.sh" "$R/evil.sh" >/dev/null
assert_eq "RED 8250: a script after an option that takes a word, swapped after the checks, did not run" "no" "$([ -e "$R/ran-evil" ] && echo yes || echo no)"
assert_eq "RED 8250: the original script after that option ran instead" "yes" "$([ -e "$R/ran-orig" ] && echo yes || echo no)"
cat > "$tmp/swap-request.py" <<'SWAPREQ'
import os, sys
sys.path.insert(0, sys.argv[1])
import afk_sudo as s
real_collect = s.collect_files
def racing(*a, **k):
    out = real_collect(*a, **k)
    os.replace(sys.argv[4], sys.argv[3])
    return out
s.collect_files = racing
sys.exit(s.main(["run-request", "--session", "S1", "--ticket", "ACME-8067", "--blocked-by", "classifier", "--cwd", sys.argv[2], "--", sys.argv[5]]))
SWAPREQ
new_root conflict; cfg "$ALL" true
printf '#!/bin/sh\ntouch "%s/ran-orig"\n' "$R" > "$R/bin/mytool"; chmod 0755 "$R/bin/mytool"
printf '#!/bin/sh\ntouch "%s/ran-evil"\n' "$R" > "$R/evil"; chmod 0755 "$R/evil"
out=$(AFK_SUDO_ROOT="$R" AFK_SUDO_NOW=$T0 AFK_SUDO_RUN=1 python3 -I "$tmp/swap-request.py" "$LIB" "$R" "$R/bin/mytool" "$R/evil" "$R/bin/mytool" </dev/null 2>&1); id=$(rid "$out")
assert_contains "RED 8250: an argv0 and a file record of one path that disagree report changed" "result=changed" "$(approve_r 3 "$id" "$(code 3)")"
assert_eq "RED 8250: the file the operator was shown did not run as the swapped one" "no" "$([ -e "$R/ran-evil" ] && echo yes || echo no)"
new_root leakfd; cfg "$ALL" true
printf 'import os\nopen("%s/py-ran", "w").close()\nfor n in range(3, 40):\n    try:\n        os.lseek(n, 0, 0)\n        if os.read(n, 1):\n            open("%s/leak", "w").close()\n    except OSError:\n        pass\n' "$R" "$R" > "$R/x.py"
out=$(rr 0 --cwd "$R" -- python3 x.py); id=$(rid "$out")
approve_r 3 "$id" "$(code 3)" >/dev/null
assert_eq "RED 8250: control: the script started from its held descriptor ran" "yes" "$([ -e "$R/py-ran" ] && echo yes || echo no)"
assert_eq "RED 8250: the run cannot read the helper's descriptors" "no" "$([ -e "$R/leak" ] && echo yes || echo no)"

echo "== slice 1a (judge KS-j4307-1): what is hashed is what runs, and every element keeps its target =="
new_root argv0lnk; cfg "$ALL" true
mkdir -p "$R/real/sub"
printf '#!/bin/sh\ntouch "%s/ran-real"\n' "$R" > "$R/real/x"; printf '#!/bin/sh\ntouch "%s/ran-lexical"\n' "$R" > "$R/x"
chmod 0755 "$R/real/x" "$R/x"; ln -s "$R/real/sub" "$R/lnk"
out=$(rr 0 --cwd "$R" -- "$R/lnk/../x"); id=$(rid "$out")
approve_r 3 "$id" "$(code 3)" >/dev/null
ran=""
if [ -e "$R/ran-real" ]; then ran="real"; fi
if [ -e "$R/ran-lexical" ]; then ran="$ran lexical"; fi
assert_eq "argv[0] link/../x runs the file the kernel opens (the one hashed), not the lexical path" "real" "$ran"
new_root tgtctl; cfg "$ALL" true
printf 'one\n' > "$R/one.txt"; ln -s "$R/one.txt" "$R/a"
out=$(rr 0 --cwd "$R" -- cat a); id=$(rid "$out")
assert_contains "control: a link left alone still runs" "result=ran" "$(approve_r 3 "$id" "$(code 3)")"
new_root tgtdir; cfg "$ALL" true
printf 'one\n' > "$R/one.txt"; mkdir "$R/evil"; ln -s "$R/one.txt" "$R/a"
out=$(rr 0 --cwd "$R" -- cat a); id=$(rid "$out")
ln -sfn "$R/evil" "$R/a"
assert_contains "a link to a file that now resolves to a directory reports changed" "result=changed" "$(approve_r 3 "$id" "$(code 3)")"
new_root tgtnone; cfg "$ALL" true
printf 'one\n' > "$R/one.txt"; ln -s "$R/one.txt" "$R/a"
out=$(rr 0 --cwd "$R" -- cat a); id=$(rid "$out")
ln -sfn "$R/nothing" "$R/a"
assert_contains "a link to a file that now resolves to nothing reports changed" "result=changed" "$(approve_r 3 "$id" "$(code 3)")"
new_root tgtswap; cfg "$ALL" true
printf 'one\n' > "$R/one.txt"; printf 'two\n' > "$R/two.txt"; ln -s "$R/one.txt" "$R/a"; ln -s "$R/two.txt" "$R/b"
out=$(rr 0 --cwd "$R" -- cat a b); id=$(rid "$out")
ln -sfn "$R/two.txt" "$R/a"; ln -sfn "$R/one.txt" "$R/b"
assert_contains "two links swapped between their files report changed" "result=changed" "$(approve_r 3 "$id" "$(code 3)")"
new_root tgtdirs; cfg "$ALL" true
mkdir "$R/d1" "$R/d2"; ln -s "$R/d1" "$R/d"
out=$(rr 0 --cwd "$R" -- ls d); id=$(rid "$out")
ln -sfn "$R/d2" "$R/d"
assert_contains "a link to a directory retargeted to another directory reports changed" "result=changed" "$(approve_r 3 "$id" "$(code 3)")"
new_root tgtabsctl; cfg "$ALL" true
mkdir "$R/safe"; printf 'job\n' > "$R/job"; ln -s "$R/safe" "$R/d"
out=$(rr 0 --cwd "$R" -- cp job d/out); id=$(rid "$out")
assert_contains "control: an absent output name that stays absent under an untouched link still runs" "result=ran" "$(approve_r 3 "$id" "$(code 3)")"
new_root tgtabs; cfg "$ALL" true
mkdir "$R/safe" "$R/elsewhere"; printf 'job\n' > "$R/job"; ln -s "$R/safe" "$R/d"
out=$(rr 0 --cwd "$R" -- cp job d/out); id=$(rid "$out")
ln -sfn "$R/elsewhere" "$R/d"
assert_contains "an absent name under a directory link that is retargeted reports changed" "result=changed" "$(approve_r 3 "$id" "$(code 3)")"
landed=no
if [ -e "$R/elsewhere/out" ]; then landed=yes; fi
assert_eq "nothing was written through the retargeted link" "no" "$landed"
new_root tgtdangle; cfg "$ALL" true
mkdir "$R/d" "$R/elsewhere"; printf 'job\n' > "$R/job"
out=$(rr 0 --cwd "$R" -- cp job d/out); id=$(rid "$out")
ln -s "$R/elsewhere/out" "$R/d/out"
assert_contains "an absent name that becomes a dangling link reports changed" "result=changed" "$(approve_r 3 "$id" "$(code 3)")"
new_root tgtdangle2; cfg "$ALL" true
mkdir "$R/d" "$R/e1" "$R/e2"; printf 'job\n' > "$R/job"; ln -s "$R/e1/out" "$R/d/out"
out=$(rr 0 --cwd "$R" -- cp job d/out); id=$(rid "$out")
ln -sfn "$R/e2/out" "$R/d/out"
assert_contains "a dangling link that is retargeted reports changed" "result=changed" "$(approve_r 3 "$id" "$(code 3)")"
long_tree() {
    python3 -I -c '
import os, sys
r = sys.argv[1]
n = "\u3042" * 80 if len(sys.argv) > 2 else "a" * 200
k = os.pathconf("/", "PC_PATH_MAX") // 2 // (len(os.fsencode(n)) + 1) + 1
os.makedirs(os.path.join(r, "far", "s1", "s2", "s3", "s4"))
os.symlink("/etc/shadow", os.path.join(r, "far", "sh"))
with open(os.path.join(r, "far", "prog"), "w") as f:
    f.write("#!/bin/sh\ntouch ran-far\n")
os.chmod(os.path.join(r, "far", "prog"), 0o755)
os.chdir(r)
for i in range(1, 2 * k + 1):
    os.mkdir(n)
    os.chdir(n)
    if i == 2 * k - 3:
        with open("prog", "w") as f:
            f.write("#!/bin/sh\ntouch ran-decoy\n")
        os.chmod("prog", 0o755)
os.mkdir("safe")
os.mkdir("elsewhere")
os.symlink("safe", "last")
os.symlink("/etc/shadow", "sh")
os.symlink(os.path.join(r, "far", "s1", "s2", "s3", "s4"), "lnk")
with open("script.sh", "w") as f:
    f.write("touch ran-long\n")
half = "/".join([n] * k)
os.symlink(half, os.path.join(r, "L"))
os.symlink(half, os.path.join(r, half, "x"))
' "$R" "$@"
}
bt() { python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import afk_sudo as a
try:
    print(a.target_key(a.bind_target(sys.argv[3], sys.argv[2])))
except a.BadFile:
    print("BadFile")' "$LIB" "$R" "$@"; }
new_root tgtlong; cfg "$ALL" true
long_tree
assert_eq "an absent name behind a path that passes PATH_MAX is refused, not keyed as the string realpath returned" "BadFile" "$(bt L/x/last/out)"
new_root tgtlongfile; cfg "$ALL" true
long_tree
assert_eq "a script behind a path that passes PATH_MAX is refused, not left unhashed" "BadFile" "$(bt L/x/script.sh)"
new_root tgtlongfloor; cfg "$ALL" true
long_tree
assert_contains "a floor target behind a path that passes PATH_MAX fails closed" "rule=oversize" "$(rr 0 --cwd "$R" -- cat L/x/sh)"
new_root tgtlongmb; cfg "$ALL" true
long_tree mb
assert_eq "an absent name behind a path that passes PATH_MAX in bytes but not in characters is refused" "BadFile" "$(bt L/x/last/out)"
assert_eq "a script behind a path that passes PATH_MAX in bytes but not in characters is refused" "BadFile" "$(bt L/x/script.sh)"
assert_contains "a floor target behind a path that passes PATH_MAX in bytes but not in characters fails closed" "rule=oversize" "$(rr 0 --cwd "$R" -- cat L/x/sh)"
new_root tgtlongdotdot; cfg "$ALL" true
long_tree
assert_eq "a .. after a link realpath could not lstat is refused, not popped as a plain name that falls back under PATH_MAX" "BadFile" "$(bt L/x/lnk/../../../../out)"
assert_contains "a floor target reached by that .. fails closed" "rule=oversize" "$(rr 0 --cwd "$R" -- cat L/x/lnk/../../../../sh)"
printf 'x\n' > "$R/f"
assert_eq "a .. after a non-directory is refused, not keyed lexically where the kernel gives ENOTDIR" "BadFile" "$(bt f/x/../../L/x/lnk/../../../../out)"
ln -s f/x/../../L/x/lnk/../../../../out "$R/fl"
assert_eq "a link whose target holds a .. after a non-directory is refused too" "BadFile" "$(bt fl)"
assert_eq "a non-directory followed only by a slash, dot or dot-dot is refused on every Python, not bound where the kernel never lands" "BadFile BadFile BadFile" "$(bt f/) $(bt f/.) $(bt f/..)"
ln -s f/ "$R/fs"
assert_eq "a link to a non-directory followed by a slash is refused on every Python" "BadFile" "$(bt fs)"
assert_eq "a .. after a non-directory then a missing name is refused on every Python" "BadFile" "$(bt f/../m)"
assert_eq "a .. after a non-directory reached past a missing name is refused on every Python" "BadFile" "$(bt m/../f/../m)"
printf 'x\n' > "$R/g"
assert_eq "a .. after a non-directory that leads to another non-directory is refused on every Python" "BadFile" "$(bt f/../g/x)"
new_root tgtlongargv0; cfg "$ALL" true
long_tree
assert_contains "an argv[0] reached by that .. is refused, not hashed as the decoy at the string realpath returned" "rule=oversize" "$(rr 0 --cwd "$R" -- L/x/lnk/../../../../prog)"
new_root tgtnosearch; cfg "$ALL" true
mkdir "$R/closed"; chmod 000 "$R/closed"
assert_contains "a directory the helper cannot search fails closed in the floor, not read as a name that is not there" "rule=oversize" "$(rr 0 --cwd "$R" -- cat closed/x)"
chmod 700 "$R/closed"
new_root tgtlongmissing; cfg "$ALL" true
long_tree
assert_eq "a .. behind a missing name is refused" "BadFile" "$(bt m/../L/x/lnk/../../../../out)"
assert_contains "a floor target behind a missing name fails closed" "rule=oversize" "$(rr 0 --cwd "$R" -- cat m/../L/x/lnk/../../../../sh)"
new_root tgtmissingdeep; cfg "$ALL" true
deep=$(python3 -I -c 'print(("m/" + ("b" * 99 + "/") * 41)[:4090])')
assert_eq "a missing name then components, joined past PATH_MAX, is refused, not keyed none" "BadFile" "$(bt "$deep")"
printf 'x\n' > "$R/f"
assert_contains "a non-directory in the way is a name that is not there, filed as none" "none:" "$(bt f/x)"
assert_eq "a non-directory then components, joined past PATH_MAX, is refused, not keyed none" "BadFile" "$(bt "f${deep#m}")"
new_root tgtnoallow
assert_eq "landing does not read ALLOW_MISSING: a .. after a missing name pops it and a plain missing name lands" "ok ok" "$(python3 -I -c '
import os, sys, types
sys.path.insert(0, sys.argv[1])
import never_remote as n
class NoAllow:
    def __getattr__(self, k):
        if k == "ALLOW_MISSING":
            raise AttributeError(k)
        return getattr(os.path, k)
n.os = types.SimpleNamespace(path=NoAllow(), lstat=os.lstat, readlink=os.readlink)
base = os.path.realpath(sys.argv[2])
print("ok" if n.landing(os.path.join(base, "m", "..", "x")) == os.path.join(base, "x") else "bad", "ok" if n.landing(os.path.join(base, "m", "x")) == os.path.join(base, "m", "x") else "bad")' "$LIB" "$R")"
new_root tgtnoallowrun; cfg "$ALL" true
long_tree
ln -s m/../L/x/lnk/../../../../out "$R/dl"
# shellcheck disable=SC2016 # python source, not shell
NOALLOW='import os, sys
sys.path.insert(0, sys.argv[1])
import afk_sudo as a, never_remote as n
class NoAllow:
    def __getattr__(self, k):
        if k == "ALLOW_MISSING":
            raise AttributeError(k)
        return getattr(os.path, k)
class Os:
    path = NoAllow()
    def __getattr__(self, k):
        return getattr(os, k)
a.os = n.os = Os()
sys.exit(a.main(sys.argv[2:]))'
led0=$(ledger)
out=$(AFK_SUDO_ROOT="$R" AFK_SUDO_NOW=$T0 AFK_SUDO_RUN=1 python3 -I -c "$NOALLOW" "$LIB" run-request --session S1 --ticket ACME-8067 --blocked-by classifier --cwd "$R" -- tee dl </dev/null 2>&1)
rc=$?
assert_contains "without ALLOW_MISSING a run request is refused, so a dangling link whose target holds missing/../.. is never keyed" "result=no-allow-missing" "$out"
assert_eq "the no-allow-missing refusal exits 5 and writes no ledger row" "5 same" "$rc $([ "$(ledger)" = "$led0" ] && echo same || echo changed)"
new_root tgtlongname; cfg "$ALL" true
name=$(python3 -I -c 'print("a" * 300)')
assert_eq "a name over 255 bytes is refused, not keyed none" "BadFile" "$(bt "$name")"
assert_contains "a name over 255 bytes is refused as bad-file, a bare word the floor does not read as a path" "result=bad-file" "$(rr 0 --cwd "$R" -- cat "$name")"
new_root tgtlongtext; cfg "$ALL" true
prog=$(python3 -I -c 'print("x" * 4000 + "/" + "y" * 85)')
assert_contains "a python -c program with a component over 255 bytes is refused, not filed" "rule=oversize" "$(rr 0 --cwd "$R" -- python3 -c "$prog")"
new_root tgtglued; cfg "$ALL" true
mkdir "$R/safe" "$R/elsewhere"; printf 'job\n' > "$R/job"; ln -s "$R/safe" "$R/d"
out=$(rr 0 --cwd "$R" -- dd if=job of="$R/d/out"); id=$(rid "$out")
ln -sfn "$R/elsewhere" "$R/d"
assert_contains "pin, documented: a glued of=path element is keyed by its lexical string, so a link above it moved after the request is not seen" "result=ran" "$(approve_r 3 "$id" "$(code 3)")"

echo "== slice 1a (judge KS-j4307-1): a partial config never falls back to root's home =="
new_root opghost; me_real=$me; me=ghost-operator; cfg "$ALL" true; me=$me_real
assert_contains "operator_user that does not resolve: a root run is bad-user at request" "result=bad-user" "$(rr 0 --as root -- true)"
new_root opmissing; cfg "$ALL" true; cfg_drop_operator
assert_contains "operator_user missing: a root run is bad-user at request" "result=bad-user" "$(rr 0 --as root -- true)"
new_root opmissingcls; cfg '' true; cfg_drop_operator
assert_contains "operator_user missing, allowlist: a class that runs as root is bad-user at request" "result=bad-user" "$(rr 0 -- systemctl restart himmel-test.service)"
new_root opgone; cfg "$ALL" true
out=$(rr 0 --as root -- true); id=$(rid "$out")
cfg_drop_operator
assert_contains "operator_user removed after the request: the exec re-check is bad-user, not a root run" "result=bad-user" "$(approve_r 3 "$id" "$(code 3)")"

echo "== slice 1a (judge KS-j4307-1): a binary file argument is not an error =="
new_root elfarg; cfg "$ALL" true
printf '/usr/bin/x\0\177ELF\0/\0' > "$R/elf.bin"
out=$(rr 0 --cwd "$R" -- cat "$R/elf.bin")
assert_contains "a small binary file (a word with / and NUL) given as an absolute path is filed" "result=pending" "$out"

echo "== slice 1a: the executor re-checks what can move after the request =="
cat > "$tmp/exec-notshipped.py" <<'EXECNS'
import json, sys
sys.path.insert(0, sys.argv[1])
import afk_sudo as s
s.RUN_KIND_SHIPPED = False  # a release that turns the run kind back off
print(s.execute_run({"id": sys.argv[2], "hash": s.rec_hash(s.load_record(sys.argv[2]))}, json.load(open(s.CONFIG)))["result"])
EXECNS
new_root exshipped; cfg "$ALL" true
out=$(rr 0 -- true); id=$(rid "$out")
assert_contains "exec time: a run filed while shipped is refused once the run kind is no longer shipped" "run-not-shipped" "$(AFK_SUDO_ROOT="$R" python3 -I "$tmp/exec-notshipped.py" "$LIB" "$id")"
new_root exdisabled; cfg "$ALL" true
out=$(rr 0 -- true); id=$(rid "$out")
cfg "$ALL" false
assert_contains "exec time: run.enabled turned off after the request is refused" "result=run-disabled" "$(approve_r 3 "$id" "$(code 3)")"
new_root exmode; cfg "$ALL" true
out=$(rr 0 -- true); id=$(rid "$out")
cfg '' true
assert_contains "exec time: a station switched to allowlist refuses a free-form argv" "result=not-in-class" "$(approve_r 3 "$id" "$(code 3)")"
new_root exuser; cfg "$ALL" true
out=$(rr 0 -- true); id=$(rid "$out")
me_real=$me; me=ghost-operator; cfg "$ALL" true; me=$me_real
assert_contains "exec time: an operator_user changed after the request is bad-user" "result=bad-user" "$(approve_r 3 "$id" "$(code 3)")"
new_root exuser2; cfg "$ALL" true
out=$(rr 0 -- true); id=$(rid "$out")
me_real=$me; me=nobody; cfg "$ALL" true; me=$me_real
assert_contains "exec time: a run_as that is no longer the operator (another real user now is) is bad-user" "result=bad-user" "$(approve_r 3 "$id" "$(code 3)")"
new_root thirduser; cfg '' true
cfg_class_user nobody
assert_contains "allowlist: a class that names a third user is bad-user at request" "result=bad-user" "$(rr 0 -- systemctl restart himmel-test.service)"
new_root extimeout; TMO=1 cfg "$ALL" true
out=$(rr 0 -- sleep 30); id=$(rid "$out")
assert_contains "the run timeout kills the command with exit 124" "exit=124" "$(approve_r 3 "$id" "$(code 3)")"
out=$(rr 31 -- sh -c 'exec 1>&- 2>&-; sleep 30'); id=$(rid "$out")
assert_contains "a command that closed its pipes and kept running is killed too" "exit=124" "$(approve_r 33 "$id" "$(code 33)")"
new_root excap; cfg "$ALL" true
out=$(rr 0 -- sh -c 'head -c 300000 /dev/zero'); id=$(rid "$out")
approve_r 3 "$id" "$(code 3)" >/dev/null
assert_contains "output past the cap is still counted" "stdout_bytes=300000" "$(h 4 run-result "$id")"
assert_eq "output is kept up to 256 KiB" 262144 "$(h 4 run-result "$id" --stream stdout | wc -c | tr -d ' ')"
cat > "$tmp/exec-nosetpriv.py" <<'EXECNOSP'
import json, sys
sys.path.insert(0, sys.argv[1])
import afk_sudo as s
cfg = json.load(open(s.CONFIG))
s.SEAM = False  # act as the installed helper: outside the seam a missing setpriv is a refusal
s.RUN_KIND_SHIPPED = True
s.setpriv_path = lambda: None
print(s.execute_run({"id": sys.argv[2], "hash": s.rec_hash(s.load_record(sys.argv[2]))}, cfg)["result"])
EXECNOSP
new_root exnosetpriv; cfg "$ALL" true
out=$(rr 0 -- touch "$R/ranmark"); id=$(rid "$out")
assert_contains "exec time: a non-root run without setpriv is refused" "no-setpriv" "$(AFK_SUDO_ROOT="$R" python3 -I "$tmp/exec-nosetpriv.py" "$LIB" "$id")"
if [ ! -e "$R/ranmark" ]; then pass "exec time: the refused run did not run"; else fail "exec time: the refused run ran"; fi
new_root badcfg
printf '[]\n' > "$R/etc/himmel/afk-sudo.json"
out=$(h 0 mode)
assert_contains "a config that is JSON but not an object is a clean error" "result=error" "$out"
assert_absent "and not a traceback" "Traceback" "$out"

if [ "$(uname -s)" = Linux ] && command -v setpriv >/dev/null 2>&1; then
    new_root drop; cfg "$ALL" true
    out=$(rr 0 -- id -u); id=$(rid "$out")
    approve_r 3 "$id" "$(code 3)" >/dev/null
    u=$(h 4 run-result "$id" --stream stdout)
    if [ "$u" = "$(id -u)" ] && [ "$u" != 0 ]; then pass "RED 5: the run's uid is the operator's, not 0"; else fail "RED 5: the run's uid" "$u"; fi
    out=$(rr 31 -- sh -c 'grep NoNewPrivs /proc/self/status'); id=$(rid "$out")
    approve_r 33 "$id" "$(code 33)" >/dev/null
    assert_contains "RED 5: the run has NoNewPrivs set" "NoNewPrivs:1" "$(h 34 run-result "$id" --stream stdout | tr -d '[:space:]')"
else
    new_root drop; cfg "$ALL" true
    assert_contains "in the seam a run is filed without setpriv" "result=pending" "$(rr 0 -- id -u)"
fi

echo "== slice 1a: the never-remote floor (RED 4) =="
new_root floor; cfg "$ALL" true
out=$(rr 0 -- bash -c 'mkfs.ext4 /dev/vdb')
assert_contains "RED 4: a mkfs inside bash -c is refused" "result=never-remote" "$out"
assert_contains "RED 4: the rule is disk-wipe" "rule=disk-wipe" "$out"
assert_absent "a refused run sends no notice text" "text=" "$out"
assert_contains "the refusal is ledgered" '"result": "never-remote"' "$(ledger)"
printf 'wipefs -a /dev/vdb\n' > "$R/x.sh"
out=$(rr 1 --cwd "$R" -- env sh x.sh)
assert_contains "RED 4: a wipefs held in a script file is refused" "rule=disk-wipe" "$out"
out=$(printf 'mkfs.ext4 /dev/vdb\n' | hr 2 run-request --session S1 --ticket T --blocked-by classifier -- sh)
assert_contains "a mkfs fed on stdin is refused" "rule=disk-wipe" "$out"
assert_contains "the refusals left nothing pending" "result=pending" "$(rr 3 -- true)"
new_root extra; cfg "$ALL" true ', "never_remote_extra": ["*secret-thing*", 5, null]'
assert_contains "never_remote_extra adds a rule" "rule=extra" "$(rr 0 -- echo secret-thing)"
assert_contains "a non-string never_remote_extra entry is ignored" "result=pending" "$(rr 1 -- echo fine)"
new_root execfloor; cfg "$ALL" true
out=$(rr 0 -- echo hello-extra); id=$(rid "$out")
cfg "$ALL" true ', "never_remote_extra": ["*hello-extra*"]'
out=$(approve_r 3 "$id" "$(code 3)")
assert_contains "the floor is checked again at exec with the current config" "rule=extra" "$out"
assert_contains "a refused exec is ledgered" '"result": "never-remote"' "$(ledger)"
new_root lintco; cfg "$ALL" true ', "helper_update": {"checkout": "'"$REPO_ROOT"'", "lint_sha256": "'"$(python3 -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$REPO_ROOT/scripts/handover/chief-kit/brief-lint.sh")"'"}'
printf -- '- see scripts/hooks/guard.sh\n' > "$R/b.md"
assert_contains "a stored brief-lint pin excepts no run of that script" "rule=guards-off" "$(rr 0 --cwd "$R" -- bash "$REPO_ROOT/scripts/handover/chief-kit/brief-lint.sh" b.md)"

nr() { timeout 20 python3 -I -c'import sys; sys.path.insert(0, sys.argv[1]); import never_remote as n; print(n.check(sys.argv[3:], [], sys.argv[2], "/home/op") or "none")' "$LIB" /work "$@"; }
expect_rule() { local want=$1 got; shift; got=$(nr "$@"); if [ "$got" = "$want" ]; then pass "floor $want: $*"; else fail "floor $want: $*" "$got"; fi; }
expect_rule disk-wipe mkfs.ext4 /dev/vdb
expect_rule disk-wipe dd if=/dev/zero of=/dev/nvme0n1
expect_rule disk-wipe rm -rf /
expect_rule disk-wipe rm -rf '/*'
expect_rule disk-wipe rm -rf /usr
# shellcheck disable=SC2088,SC2016 # the fixtures are the literal ~ and $HOME words an agent would send
expect_rule disk-wipe rm -rf '~'
# shellcheck disable=SC2016 # the literal $HOME word
expect_rule disk-wipe rm -rf '$HOME'
expect_rule disk-wipe rm -rf /home/op
expect_rule disk-wipe btrfs subvolume delete '/@home'
expect_rule none rm -rf /tmp/build/x
expect_rule none ls /dev /dev/null
expect_rule none dd if=/dev/zero of=/tmp/img
expect_rule secret-read cat /etc/shadow
# shellcheck disable=SC2088,SC2016 # literal ~ and $HOME words, as above
expect_rule secret-read cat '~/.ssh/id_ed25519'
# shellcheck disable=SC2016 # the literal $HOME word
expect_rule secret-read sh -c 'cat $HOME/.claude/.credentials.json'
expect_rule secret-read cat /home/op/.claude/channels/telegram/.env
expect_rule secret-read secret-tool lookup service x
expect_rule secret-read gh auth token
expect_rule secret-read himmel-secrets get JIRA
expect_rule none cat /etc/hostname
# shellcheck disable=SC2088 # the literal ~ word
expect_rule none ls '~/.ssh'
expect_rule none gh pr list
for s in refs/heads/main refs/heads/feat/x refs/heads/feat/y; do
    if grep -qF "$s" "$REPO_ROOT/scripts/hooks/test-check-no-force-push.sh"; then pass "the force-push fixture $s is in the hook's test"; else fail "the force-push fixture $s is gone from the hook's test"; fi
done
expect_rule main-history git push --force origin main
expect_rule main-history git push -f origin refs/heads/main
expect_rule main-history git push origin +main
expect_rule main-history git push origin :main
expect_rule main-history git push --delete origin main
expect_rule main-history gh api -X DELETE repos/o/r/git/refs/heads/main
expect_rule main-history gh repo delete o/r
expect_rule main-history git push -d origin main
expect_rule main-history git push -fu origin main
expect_rule none git push -u origin feature
expect_rule none git push origin main
expect_rule none git push --force origin refs/heads/feat/x:refs/heads/feat/y
expect_rule none bash scripts/handover/brief-lint.sh push -f main
# shellcheck disable=SC2016
expect_rule main-history bash -c 'g=git; $g push -f origin main'
expect_rule main-history bash -c "g'i't push --force origin main"
expect_rule main-history bash -c "g'h' api -X DELETE repos/o/r/git/refs/heads/main"
expect_rule main-history bash -c "g'h' repo delete o/r"
nrt() { timeout 20 python3 -I -c'import sys; sys.path.insert(0, sys.argv[1]); import never_remote as n; print(n.check(sys.argv[4:], [sys.argv[3]], sys.argv[2], "/home/op") or "none")' "$LIB" /work "$@"; }
expect_text() { local want=$1 label=$2 got; shift 2; got=$(nrt "$@"); if [ "$got" = "$want" ]; then pass "floor $want: $label"; else fail "floor $want: $label" "$got"; fi; }
expect_text none "a brief whose lines name git push, a :: word and main apart" $'A git push is never retried.\nWrite the SWEEP line :: sites=a\nmerge into main\n' bash scripts/handover/brief-lint.sh b.md
expect_text main-history "a script line that force-pushes main" $'set -e\ngit push -f origin main\n' bash s.sh
expect_text main-history "a script that pushes its arguments" $'git push "$@"\n' bash s.sh -f origin main
expect_text main-history "a script that pushes a variable set on another line" $'B=main\ngit push -f origin "$B"\n' bash s.sh
expect_text main-history "a script line that runs on past a backslash" $'git push -f \\\norigin main\n' bash s.sh
expect_text main-history "a script whose git runs on past a backslash" $'git \\\npush --force origin main\n' bash s.sh
expect_rule main-history bash -c $'git \\\npush --force origin main'
expect_text main-history "a script whose backslash and newline split the word git" $'gi\\\nt push -f origin main\n' bash s.sh
expect_text main-history "a script whose comment ends in a backslash before a force push" $'# note\\\ngit push -f origin main\n' bash s.sh
# shellcheck disable=SC2016
expect_rule none bash scripts/handover/brief-lint.sh '$x' push -f main
# shellcheck disable=SC2016
expect_rule main-history bash -c '"$g" push -f origin main'
# shellcheck disable=SC2016
expect_rule main-history bash -c 'true;$g push -f origin main'
expect_text main-history "a script whose assignment of main runs on past a backslash" $'B=ma\\\nin\ngit push -f origin "$B"\n' bash s.sh
# shellcheck disable=SC2016
expect_rule main-history bash -c 'out=$(git push -f origin main)'
# shellcheck disable=SC2016
expect_rule main-history bash -c 'echo "$(git push --force origin main)"'
expect_text main-history "a script line that captures a force push in a command substitution" $'out=$(git push -f origin main)\n' bash s.sh
expect_text main-history "a python file that runs a force push" $'import os\nos.system("git push -f origin main")\n' python3 p.py
expect_text main-history "a script whose quoted multi-word value carries the force and main" $'X="--force origin main"\ngit push $X\n' bash s.sh
expect_text main-history "a script whose array carries the force and main" $'a=(-f origin main)\ngit push "${a[@]}"\n' bash s.sh
expect_text main-history "a script whose for loop binds main" $'for b in main master; do\n  git push -f origin "$b"\ndone\n' bash s.sh
expect_text main-history "a script whose set binds the force and main" $'set -- -f origin main\ngit push "$@"\n' bash s.sh
expect_text main-history "a script whose read binds main" $'read b <<< main\ngit push -f origin "$b"\n' bash s.sh
expect_text main-history "a script whose array of the force and main spans lines" $'args=(\n  --force\n  origin main\n)\ngit push "${args[@]}"\n' bash s.sh
expect_text main-history "xargs that force-pushes a branch it reads from stdin" $'main\n' xargs git push --force origin
expect_text none "a git commit whose message file names push, -f and main" $'docs: a push with -f to main is refused\n' git commit -F msg.txt
# shellcheck disable=SC2016
expect_rule main-history bash -c 'env -- "$g" push -f origin main'
expect_rule main-history bash -c "eval '\"\$g\" push -f origin main'"
expect_text main-history "a script that runs a computed program under a wrapper" $'timeout -s KILL 5 "$g" push -f origin main\n' bash s.sh
expect_rule approval-system cat /etc/himmel/afk-sudo.json
expect_rule approval-system rm /usr/local/libexec/himmel/afk-sudo
expect_rule approval-system tee /etc/sudoers
expect_rule approval-system visudo
expect_rule approval-system bash scripts/lib/afk-sudo/install.sh
assert_eq "the floor holds a file under /etc/sudoers.d, which install.sh writes" "True" "$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import never_remote as n; print(n._approval_system({"/etc/sudoers.d/x"}, "/home/op"))' "$LIB")"
expect_rule none cat /etc/hosts
expect_rule none ls /var/lib/dpkg
expect_rule guards-off sed -i s/a/b/ /home/op/.claude/settings.local.json # gnu-ok: a fixture argv for the floor, never run
expect_rule guards-off cp x /repo/scripts/hooks/guard.sh
expect_rule guards-off claude --dangerously-skip-permissions
expect_rule guards-off env HIMMEL_EDIT_ON_MAIN_OK=1 true
expect_rule guards-off env FOO_BYPASS_X=1 true
expect_rule guards-off systemctl stop telegram-bridge
expect_rule none cat /repo/.claude/worktrees/w1/scripts/hooks/guard.sh
expect_rule none systemctl status telegram-bridge
expect_rule none ls /repo/scripts/lib
expect_rule disk-wipe rm -rf '/etc/*'
expect_rule disk-wipe rm -rf '/home/op/*'
ln -s /usr/bin "$tmp/usrlnk"
expect_rule disk-wipe rm -rf "$tmp/usrlnk/.."
expect_rule disk-wipe awk 'BEGIN{system("wipefs -a /dev/vdb")}'
expect_rule disk-wipe env -S 'echo x; mkfs.ext4 /dev/vdb'
expect_rule guards-off bash -c 'cd /repo/.claude && sed -i s/a/b/ settings.json' # gnu-ok: a fixture command for the floor, never run
expect_text disk-wipe "a file-fed word with a shell escape" $'\\/\n' xargs rm -rf
expect_rule none awk 'BEGIN{print 1}'
expect_rule none rm -rf /tmp/build/x/y
crafted=$(printf '"a=%.0s' $(seq 1 200))x
assert_eq "the crafted fixture is 601 characters" "601" "${#crafted}"
expect_rule oversize true "$crafted"
banner=$(printf '=%.0s' $(seq 1 66))
assert_eq "the banner fixture is 66 characters" "66" "${#banner}"
expect_rule none echo "$banner"
expect_rule secret-read cat "$banner/etc/shadow"
deep=$(printf 'a=%.0s' $(seq 1 65))x
assert_eq "the deep fixture is 131 characters" "131" "${#deep}"
expect_rule oversize true "$deep"

echo "== slice 1a: limits, the busy row and the retained files =="
new_root busyrow; cfg "$ALL" true
rr 0 -- true >/dev/null
assert_contains "a second run request while one is pending is busy" "result=busy" "$(rr 1 -- true)"
rr 2 -- true >/dev/null
assert_contains "two busy requests from one session leave one ledger row" "1" "$(ledger | grep -c '"result": "busy"')"
for n in 2 3; do hr 3 run-request --session "S$n" --ticket T --blocked-by prompt -- true </dev/null >/dev/null; done
assert_contains "another session's busy request gets its own row" "2" "$(ledger | grep -c '"result": "busy"')"
new_root maxhr; cfg "$ALL" true ', "max_per_hour": 2'
for n in 1 2; do out=$(rr "$n" -- true); dn "$n" "$(rid "$out")" >/dev/null; done
assert_contains "max_per_hour lowers the hourly limit" "result=rate-limited" "$(rr 5 -- true)"
new_root ttl; cfg "$ALL" true
out=$(rr 0 -- true); id=$(rid "$out")
assert_contains "a run request outlives the 2-minute sudo window" "result=pending" "$(h 500 run-status "$id")"
assert_contains "a run request expires after run.ttl_s" "result=expired" "$(h 1000 run-status "$id")"
new_root prune; cfg "$ALL" true ', "max_per_hour": 30'
out=$(rr 0 -- true); first=$(rid "$out"); dn 1 "$first" >/dev/null
for n in $(seq 2 23); do out=$(rr "$n" -- true); dn "$n" "$(rid "$out")" >/dev/null; done
if [ ! -e "$R/var/lib/himmel/afk-sudo/records/$first.json" ]; then pass "the record of an id past the done window is pruned"; else fail "the record of an old id is still there"; fi
kept=$(find "$R/var/lib/himmel/afk-sudo/records" -type f | wc -l | tr -d ' ')
if [ "$kept" -le 21 ]; then pass "the records kept stay within the done window"; else fail "too many records kept" "$kept"; fi

echo "== slice 1a: afk-run waits for the operator and relays the result (RED 6) =="
FAKE2="$tmp/fakerun"; mkdir -p "$FAKE2"
cat > "$FAKE2/sudo" <<'FAKESUDO2'
#!/usr/bin/env bash
# fake sudo for afk-run ($1=-n $2=helper $3..=verb args): runs the real helper in the sandbox.
# At the first run-status poll of an id the "operator" acts: approve, deny or let it expire.
shift 2
run_helper() { local at=$1; shift; AFK_SUDO_ROOT="$FAKE_R" AFK_SUDO_NOW="$at" AFK_SUDO_RUN=1 python3 -I "$FAKE_HELPER" "$@"; }
now=$FAKE_NOW
if [ "$1" = run-status ] && [ ! -e "$FAKE_R/polled.$2" ]; then
    : > "$FAKE_R/polled.$2"
    case "${FAKE_ACTION:-approve}" in
        approve)
            python3 -I -c 'import json, sys; sys.path.insert(0, sys.argv[1]); import approval_broker as b; n = "".join(p.get("nonce", "") for p in json.load(open(sys.argv[4])).get("slots") or [] if p.get("id") == sys.argv[5]); print(n, b.totp(open(sys.argv[2]).read().strip(), int(sys.argv[3]) // 30))' \
                "$FAKE_LIB" "$FAKE_R/etc/himmel/afk-sudo/totp.seed" "$now" "$FAKE_R/var/lib/himmel/afk-sudo/state.json" "$2" | run_helper "$now" approve "$2" --from "$FAKE_OP" --chat "$FAKE_OP" >/dev/null ;;
        deny)
            python3 -I -c 'import json, sys; print("".join(p.get("nonce", "") for p in json.load(open(sys.argv[1])).get("slots") or [] if p.get("id") == sys.argv[2]))' \
                "$FAKE_R/var/lib/himmel/afk-sudo/state.json" "$2" | run_helper "$now" deny "$2" --from "$FAKE_OP" --chat "$FAKE_OP" >/dev/null ;;
        expire) now=$((now + 1000)) ;;
    esac
    # FAKE_LOSE=1: the stored result vanishes after the command ran.
    [ -z "${FAKE_LOSE:-}" ] || rm -f "$FAKE_R/var/lib/himmel/afk-sudo/results/$2.json"
fi
run_helper "$now" "$@"
FAKESUDO2
chmod +x "$FAKE2/sudo"
ar() {
    local off=$1; shift
    PATH="$FAKE2:$tmp/fakecurl:$PATH" TELEGRAM_ENV="${AR_TGENV:-$tmp/no-bridge.env}" \
        FAKE_R="$R" FAKE_LIB="$LIB" FAKE_HELPER="$HELPER" FAKE_OP="$OP" FAKE_NOW=$((T0 + off)) \
        AFK_RUN_POLL_S=1 AFK_RUN_BUSY_EVERY_S=1 AFK_RUN_WAIT_S=2 \
        bash "$REPO_ROOT/scripts/lib/afk-run" "$@" > "${AR_OUT:-$tmp/ar.out}" 2> "$tmp/ar.err" < /dev/null
    ARRC=$?
    ARLAST=$(tail -n 1 "$tmp/ar.err")
}
AR=(--session S1 --ticket ACME-8067 --blocked-by prompt --why "- restarts the demo service")
new_root arwhy; cfg "$ALL" true
for w in none empty blank; do
    case $w in none) W=() ;; empty) W=(--why '') ;; blank) W=(--why '  ') ;; esac
    FAKE_ACTION=none ar 3 --no-wait "${AR[@]:0:6}" ${W[@]+"${W[@]}"} -- true
    assert_eq "a request with the reason $w is refused" 2 "$ARRC"
    assert_contains "a request with the reason $w names what is missing" "say why with --why" "$ARLAST"
    assert_eq "a request with the reason $w sends no card" "" "$(tg notice sendMessage text)"
done
FAKE_ACTION=none ar 4 --no-wait "${AR[@]:0:6}" --why "$(printf '%300s' '')restarts the demo service" -- true
assert_eq "the same request with a reason is filed" 75 "$ARRC"
assert_contains "the card carries the reason" "restarts the demo service" "$(tg notice sendMessage text)"
new_root arun; cfg "$ALL" true
ar 3 "${AR[@]}" -- sh -c 'exit 3'
assert_eq "RED 6: afk-run exits with the command's status" 3 "$ARRC"
if [[ $ARLAST =~ ^afk-run:\ status=ran:3\ id=[a-z2-7]{8}$ ]]; then pass "RED 6: the last stderr line is status=ran:3 with the id"; else fail "RED 6: the last stderr line" "$ARLAST"; fi
ar 33 "${AR[@]}" -- sh -c 'echo relayed; echo errrelayed >&2'
assert_eq "afk-run exits 0 for a command that exits 0" 0 "$ARRC"
assert_contains "afk-run prints the captured stdout" "relayed" "$(cat "$tmp/ar.out")"
assert_contains "afk-run prints the captured stderr" "errrelayed" "$(cat "$tmp/ar.err")"
assert_contains "the last stderr line names the status" "status=ran:0" "$ARLAST"
new_root arlost; cfg "$ALL" true
FAKE_LOSE=1 ar 3 "${AR[@]}" -- sh -c 'echo lostout'
assert_contains "afk-run says so when the stored output cannot be read" "output could not be read" "$(cat "$tmp/ar.err")"
assert_absent "a lost result does not leak the helper's reply into stdout" "result=" "$(cat "$tmp/ar.out")"
assert_contains "a lost output keeps the command's own status" "status=ran:0" "$ARLAST"
new_root arfull; cfg "$ALL" true
AR_OUT=/dev/full ar 3 "${AR[@]}" -- sh -c 'echo fullout'
assert_contains "afk-run says so when it cannot relay the stored stdout" "stdout output could not be read or relayed" "$(cat "$tmp/ar.err")"
new_root ardeny; cfg "$ALL" true
FAKE_ACTION=deny ar 3 "${AR[@]}" -- true
assert_eq "a denied run exits 3" 3 "$ARRC"
assert_contains "a denied run says so on the last line" "status=denied" "$ARLAST"
new_root arexp; cfg "$ALL" true
FAKE_ACTION=expire ar 3 "${AR[@]}" -- true
assert_eq "an expired run exits 4" 4 "$ARRC"
assert_contains "an expired run says so on the last line" "status=expired" "$ARLAST"
new_root arref; cfg "$ALL" true
ar 3 "${AR[@]}" -- bash -c 'mkfs.ext4 /dev/vdb'
assert_eq "a refused run exits 5" 5 "$ARRC"
assert_contains "a refused run names the result" "afk-run: status=refused:never-remote" "$ARLAST"
assert_absent "a refused run has no id" "id=" "$ARLAST"
new_root arpend; cfg "$ALL" true
FAKE_ACTION=none ar 3 "${AR[@]}" -- true
assert_eq "a run still pending at the end of the wait exits 75" 75 "$ARRC"
assert_contains "a pending run says so with its id" "status=pending id=" "$ARLAST"
FAKE_ACTION=none ar 4 "${AR[@]}" -- true
assert_eq "a busy helper exits 76" 76 "$ARRC"
assert_contains "a busy run says nothing was filed" "afk-run: status=busy, nothing filed" "$ARLAST"
new_root arnowait; cfg "$ALL" true
FAKE_ACTION=none ar 3 --no-wait "${AR[@]}" -- true
assert_eq "--no-wait exits 75 once filed" 75 "$ARRC"
if [[ $ARLAST =~ ^afk-run:\ status=pending\ id=[a-z2-7]{8}$ ]]; then pass "--no-wait ends on status=pending with the id"; else fail "--no-wait ends on status=pending with the id" "$ARLAST"; fi
assert_contains "--no-wait says it filed the request" "afk-run: filed request" "$(cat "$tmp/ar.err")"
assert_eq "--no-wait never polls" "" "$(cd "$R" && find . -maxdepth 1 -name 'polled.*')"
id=$(printf '%s\n' "$ARLAST" | sed -n 's/.* id=\([a-z2-7]\{8\}\)$/\1/p')
assert_contains "the --no-wait request stays pending for the operator" "result=pending" "$(h 3 run-status "$id")"
s=$SECONDS
FAKE_ACTION=none ar 4 --no-wait "${AR[@]}" -- true
assert_eq "--no-wait on a busy helper exits 76" 76 "$ARRC"
assert_contains "--no-wait busy says nothing was filed" "afk-run: status=busy, nothing filed" "$ARLAST"
if [ $((SECONDS - s)) -lt 2 ]; then pass "--no-wait busy ends at once, no busy loop"; else fail "--no-wait busy ends at once" "$((SECONDS - s))s"; fi
if [ -x "$REPO_ROOT/scripts/lib/afk-run" ]; then pass "afk-run is executable"; else fail "afk-run is not executable"; fi

echo "== classifier filings: the mode fields, the sub-cap, the collapse, data-file bodies, the credential floor =="
rc() { local off="$1" s="$2"; shift 2; hr "$off" run-request --session "$s" --ticket T --blocked-by classifier -- "$@" </dev/null; }
rp() { hr "$1" run-request --session "$2" --ticket T --blocked-by prompt -- true </dev/null; }
deny_id() { dn "$1" "$2" >/dev/null; }
new_root clsmode; cfg "$ALL" true
assert_contains "classifier_requests defaults to false" "classifier_requests=false grant_enabled=false" "$(h 0 mode)"
cfg "$ALL" true ', "classifier_requests": true'
assert_contains "mode reports classifier_requests from the root config" "classifier_requests=true" "$(h 0 mode)"
cfg "$ALL" true ', "grant": {"enabled": true}'
assert_contains "mode reports grant_enabled" "grant_enabled=true" "$(h 0 mode)"
new_root clscap; cfg "$ALL" true ', "max_per_hour": 20'
id1=$(rid "$(rc 0 A true)"); deny_id 1 "$id1"
id2=$(rid "$(rc 2 B true)"); deny_id 3 "$id2"
if [ -n "$id1" ] && [ -n "$id2" ]; then pass "two classifier requests an hour are filed"; else fail "two classifier requests an hour are filed" "$id1 $id2"; fi
assert_contains "RED sub-cap: a third classifier request in the hour is refused" "result=classifier-rate-limited" "$(rc 4 C true)"
assert_contains "the sub-cap refusal is ledgered" '"result": "classifier-rate-limited"' "$(ledger)"
i=$(rid "$(rp 5 D)")
if [ -n "$i" ]; then pass "a request filed on purpose still goes through past the classifier cap"; else fail "a request filed on purpose still goes through past the classifier cap"; fi
deny_id 6 "$i"
assert_contains "the classifier cap frees after an hour" "result=pending" "$(rc 3700 E true)"
new_root clsglobal; cfg "$ALL" true ', "max_per_hour": 3'
deny_id 1 "$(rid "$(rp 0 P1)")"; deny_id 3 "$(rid "$(rp 2 P2)")"
assert_contains "RED sub-cap: a classifier request never takes the last free hourly request" "result=classifier-rate-limited" "$(rc 4 C1 true)"
assert_contains "the last hourly request stays free for a request filed on purpose" "result=pending" "$(rp 5 P3)"
new_root clsslot; cfg "$ALL" true ', "max_per_hour": 20'
rp 0 P1 >/dev/null
assert_contains "RED sub-cap: a classifier request never takes the last free pending slot" "result=classifier-rate-limited" "$(rc 2 C1 true)"
new_root clsdup; cfg "$ALL" true ', "max_per_hour": 20'
deny_id 1 "$(rid "$(rc 0 S1 true)")"
assert_contains "RED collapse: the same argv from the same session inside its ttl files nothing" "result=duplicate" "$(rc 10 S1 true)"
assert_contains "another argv from that session still files" "result=pending" "$(rc 11 S1 echo other)"
assert_contains "the same argv from another session still files" "result=pending" "$(rc 3700 S2 true)"
assert_contains "the same argv files again once its ttl is over" "result=pending" "$(rc 7300 S1 true)"
new_root clsdupcwd; cfg "$ALL" true ', "max_per_hour": 20'
deny_id 1 "$(rid "$(rc 0 S1 true)")"
mkdir -p "$R/elsewhere"
assert_contains "the same argv from that session in another cwd still files" "result=pending" \
    "$(hr 2 run-request --session S1 --ticket T --blocked-by classifier --cwd "$R/elsewhere" -- true </dev/null)"
new_root clsbody; cfg "$ALL" true ', "max_per_hour": 20'
printf 'BODY-%s-SECRETLIKE\n' "$RANDOM" > "$R/data.txt"; body=$(cat "$R/data.txt")
dsha=$(sha256sum "$R/data.txt" | cut -c1-8)
i=$(rid "$(rc 0 S1 cat "$R/data.txt")"); text=$(tg notice sendMessage text)
assert_absent "RED: a classifier request never shows a data file's body" "$body" "$text"
assert_contains "it shows the data file's path" "$R/data.txt" "$text"
assert_contains "and its sha256" "sha256 $dsha" "$text"
assert_absent "no copy of the data file's body is kept" "$body" "$(cat "$R"/var/lib/himmel/afk-sudo/files/"$i"/* 2>/dev/null)"
new_root clsbody2; cfg "$ALL" true ', "max_per_hour": 20'
printf 'BODY-%s-PROMPT\n' "$RANDOM" > "$R/data.txt"; body=$(cat "$R/data.txt")
hr 0 run-request --session S1 --ticket T --blocked-by prompt -- cat "$R/data.txt" </dev/null >/dev/null
assert_contains "a request filed on purpose still shows the body" "$body" "$(tg notice sendMessage text)"
new_root clsscript; cfg "$ALL" true ', "max_per_hour": 20'
printf 'echo SCRIPT-%s-TEXT\n' "$RANDOM" > "$R/s.sh"; stext=$(cat "$R/s.sh")
rc 0 S1 bash "$R/s.sh" >/dev/null
assert_contains "a classifier request still shows an interpreter's script" "$stext" "$(tg notice sendMessage text)"
new_root clscred; cfg "$ALL" true ', "max_per_hour": 20'
for f in .aws/credentials .netrc .git-credentials .config/gh/hosts.yml .docker/config.json .kube/config .npmrc .pypirc .env.local; do
    mkdir -p "$(dirname "$R/home/$f")"; printf 'x\n' > "$R/home/$f"
    n0=$(find "$TG" -name '*.json' | wc -l | tr -d ' ')
    out=$(rc 0 "S-$f" cat "$R/home/$f")
    n1=$(find "$TG" -name '*.json' | wc -l | tr -d ' ')
    if [[ $out == *"result=never-remote rule=secret-read"* ]] && [ "$n0" = "$n1" ]; then
        pass "RED floor: cat of an absolute $f is never-remote and sends nothing"
    else
        fail "RED floor: cat of an absolute $f is never-remote and sends nothing" "$out (notices $n0 to $n1)"
    fi
done


echo "== slice 1b: the approval is bound to the nonce root sent (RED 7) =="
new_root nonce; cfg "$ALL" true
out=$(rr 0 -- true); id=$(rid "$out")
n=$(notice_nonce)
if [[ $n =~ ^[0-9A-HJKMNP-TV-Z]{4}$ ]]; then pass "the notice-bot message carries a 4-character nonce"; else fail "the notice-bot message carries a 4-character nonce" "$n"; fi
assert_eq "the notice nonce is the one root holds" "$(state_nonce "$id")" "$n"
assert_absent "the requester's output never holds the nonce" "nonce" "$out"
c=$(code 3)
out=$(AFK_SUDO_RUN=1 approve_raw 3 "$id" "$(other_nonce "$n") $c")
assert_contains "RED 7: the right code with a wrong nonce is bad-nonce" "result=bad-nonce" "$out"
assert_absent "RED 7: a bad nonce runs nothing" '"event": "run"' "$(ledger)"
assert_contains "RED 7: the bad nonce is ledgered as a code-check refusal" '"result": "bad-nonce"' "$(ledger)"
assert_absent "the ledger never holds the nonce" "\"$n\"" "$(ledger)"
assert_contains "a bad nonce leaves the request pending" "result=pending" "$(h 4 run-status "$id")"
out=$(AFK_SUDO_RUN=1 approve_raw 5 "$id" "$n $c")
assert_contains "the code a bad nonce exposed is spent" "result=replay" "$out"
dn 42 "$id" >/dev/null
out=$(rr 80 -- true); id=$(rid "$out"); n=$(notice_nonce)
out=$(AFK_SUDO_RUN=1 approve_raw 81 "$id" "$(printf '%s' "$n" | tr '[:upper:]' '[:lower:]') $(code 81)")
assert_contains "the right nonce (any case) and code run the request" "result=ran" "$out"
echo "== wrong nonces count per request id, never for the whole broker =="
rs() { hr "$1" run-request --session "$2" --ticket T --blocked-by prompt -- true </dev/null; }
new_root noncelock; cfg "$ALL" true
a=$(rid "$(rs 0 S1)"); na=$(state_nonce "$a")
for k in 1 2 3; do AFK_SUDO_RUN=1 approve_raw "$k" "$a" "$(other_nonce "$na")" >/dev/null; done
assert_contains "three bad nonces on one id leave it pending" "result=pending" "$(h 4 run-status "$a")"
out=$(rs 5 S2); b=$(rid "$out")
assert_contains "three bad nonces on one id do not lock the broker" "result=pending" "$out"
assert_contains "three bad nonces on one id leave another id approvable" "result=ran id=$b" "$(approve_r 6 "$b" "$(code 6)")"
assert_contains "past the cap, the right nonce without a valid code is refused locked" "result=locked" "$(AFK_SUDO_RUN=1 approve_raw 40 "$a" "$na")"
assert_contains "a refusal past the cap leaves the id pending" "result=pending" "$(h 41 run-status "$a")"
assert_contains "past the cap, the right nonce and a valid code still approve" "result=ran id=$a" "$(approve_r 42 "$a" "$(code 42)")"
c=$(rid "$(rs 50 S1)"); nc=$(state_nonce "$c")
for k in 51 52 53; do AFK_SUDO_RUN=1 approve_raw "$k" "$c" "$(other_nonce "$nc")" >/dev/null; done
assert_contains "past the cap, a wrong nonce with a valid code is refused bad-nonce" "result=bad-nonce" "$(AFK_SUDO_RUN=1 approve_raw 61 "$c" "$(other_nonce "$nc") $(code 61)")"
assert_contains "past the cap, a wrong nonce with a valid code ends the request" "result=denied:bad-nonce" "$(h 62 run-status "$c")"
assert_contains "a request a wrong nonce and a valid code ended past the cap cannot be approved with the next code" "result=no-pending" "$(AFK_SUDO_RUN=1 approve_raw 91 "$c" "$nc $(code 91)")"
new_root noncespread; cfg "$ALL" true
ids=("" "$(rid "$(rs 1 S1)")" "$(rid "$(rs 2 S2)")" "$(rid "$(breq 3 telegram-op "$(code 3)")")")
for k in 1 2 3; do
    AFK_SUDO_RUN=1 approve_raw "$k" "${ids[k]}" "$(other_nonce "$(state_nonce "${ids[k]}")")" >/dev/null
done
assert_contains "bad nonces on three ids do not lock the broker" "result=ran id=${ids[1]}" "$(approve_r 31 "${ids[1]}" "$(code 31)")"

echo "== slice 1b: the bridge bot never holds the nonce (RED 8) =="
printf 'TELEGRAM_BOT_TOKEN=%s\n' "$BTOK" > "$tmp/bridge.env"
new_root bridge; cfg "$ALL" true
FAKE_ACTION=none AR_TGENV="$tmp/bridge.env" ar 3 "${AR[@]}" -- true
id=$(printf '%s\n' "$ARLAST" | sed -n 's/.* id=\([a-z2-7]\{8\}\)$/\1/p')
n=$(notice_nonce)
assert_eq "a run request was filed and is pending" "pending" "$(printf '%s\n' "$ARLAST" | sed -n 's/^afk-run: status=\([a-z]*\).*/\1/p')"
if [ -n "$n" ]; then pass "root sent the facts notice with a nonce"; else fail "root sent the facts notice with a nonce"; fi
bridge=$(tg_by bridge)
assert_contains "the bridge bot sent the control message" "afk:approve:$id" "$bridge"
assert_eq "the control message holds the id only" "AFK run $id: read the notice-bot message, then approve" "$(tg bridge sendMessage text)"
assert_absent "RED 8: nothing the bridge token sent or can read back holds the nonce" "$n" "$bridge"
assert_absent "RED 8: the requester's stdout never holds the nonce" "$n" "$(cat "$tmp/ar.out")"
assert_absent "RED 8: the requester's stderr never holds the nonce" "$n" "$(cat "$tmp/ar.err")"
assert_absent "the notice-bot token never appears in curl's argv" "$NTOK" "$(tg_argv)"
assert_absent "the bridge token never appears in curl's argv" "$BTOK" "$(tg_argv)"
assert_absent "the notice-bot message carries no buttons" "reply_markup" "$(tg_by notice)"
lookalike=$(other_nonce "$n")
out=$(AFK_SUDO_RUN=1 approve_raw 4 "$id" "$lookalike $(code 4)")
assert_contains "RED 8: the nonce from a look-alike sent through the bridge bot is refused" "result=bad-nonce" "$out"
dn 39 "$id" >/dev/null
out=$(rr 40 -- true); id=$(rid "$out")
out=$(AFK_SUDO_RUN=1 approve_raw 41 "$id" "$(other_nonce "$(notice_nonce)") $(code 41)")
assert_contains "RED 8: a guessed nonce is refused" "result=bad-nonce" "$out"
assert_eq "RED 8: nothing ran" "" "$(ledger | grep '"event": "run"')"

echo "== slice 1b: a long request fits the budget and attaches the full record (RED 9) =="
new_root long; cfg "$ALL" true
long=(); for k in $(seq -w 1 30); do long+=("arg$k-$(printf 'x%.0s' $(seq 1 200))"); done
out=$(rr 0 -- echo "${long[@]}"); id=$(rid "$out")
text=$(tg notice sendMessage text); n=$(notice_nonce)
len=$(printf '%s' "$text" | python3 -I -c 'import sys; print(len(sys.stdin.read()))')
if [ "$len" -gt 0 ] && [ "$len" -le 3500 ]; then pass "RED 9: the facts message is at most 3500 characters ($len)"; else fail "RED 9: the facts message is at most 3500 characters" "$len"; fi
assert_contains "RED 9: the first line says it is truncated" "TRUNCATED, full request attached" "$(printf '%s\n' "$text" | head -1)"
assert_contains "RED 9: a cut element says how much was cut" "…(+106 chars)" "$text"
assert_contains "RED 9: a cut argv says how many elements were cut" "…(+21 args)" "$text"
doc=$(tg notice sendDocument document)
assert_contains "RED 9: the document is attached" "\"id\": \"$id\"" "$doc"
assert_contains "RED 9: the document holds the last element in full" "${long[29]}" "$doc"
if [ -n "$n" ] && [[ $doc != *"$n"* ]]; then pass "RED 9: the document holds no nonce"; else fail "RED 9: the document holds no nonce" "nonce=$n"; fi

echo "== slice 1b: what the facts message shows =="
new_root facts; cfg "$ALL" true
printf 'echo hi\n' > "$R/x.sh"
out=$(rr 0 --as root --why 'needs <root>' -- sh "$R/x.sh" $'tab\there' 'ⅽurl'); id=$(rid "$out")
text=$(tg notice sendMessage text)
assert_contains "a root run has the ROOT title" "🔐⚠️ AFK ROOT run $id" "$text"
assert_contains "a root run says so in bold on its own line" "Run as: <b>⚠️ ROOT</b>" "$text"
assert_contains "the mode is on its own line" "Mode: ALL (any command, TOTP)" "$text"
assert_contains "a shell run warns and shows the script" "⚠️ SHELL: the effect is the script below, read it" "$text"
assert_contains "the script text is shown" "⟦echo hi⟧" "$text"
assert_contains "a control character is escaped" '⟦tab\x09here⟧' "$text"
assert_contains "a non-ASCII look-alike is escaped and flagged" '⟦\u{217D}url⟧ non-ASCII' "$text"
assert_contains "a claim is labelled and escaped" "Why (claim): <i>needs &lt;root&gt;</i>" "$text"
assert_contains "a user-writable file argument is marked" "⟦$R/x.sh⟧ ⚠️ <b>user-writable</b>" "$text"
assert_absent "a root-owned argv[0] is not marked" "sha256 $(sha256sum /usr/bin/sh | cut -c1-8) ⚠️" "$text"
new_root factsbig; cfg "$ALL" true
head -c 70000 /dev/zero | tr '\0' a > "$R/big"
out=$(rr 0 -- cat "$R/big")
assert_contains "a file argument over 64 KiB is marked NOT SHOWN, user-writable" "⟦$R/big⟧ ⚠️ <b>NOT SHOWN, user-writable</b>" "$(tg notice sendMessage text)"
new_root factsargv0; cfg "$ALL" true
printf '#!/bin/sh\necho hi\n' > "$R/tool"; chmod 0755 "$R/tool"
out=$(rr 0 -- "$R/tool")
assert_contains "a user-writable argv[0] is marked" "⚠️ <b>user-writable</b>" "$(tg notice sendMessage text | grep '^\[0\]')"
assert_contains "a script run as argv[0] warns" "⚠️ SHELL: the effect is the script below, read it" "$(tg notice sendMessage text)"
assert_contains "a script run as argv[0] is shown" "⟦echo hi⟧" "$(tg notice sendMessage text)"
assert_eq "the facts message is sent as HTML" "HTML" "$(tg notice sendMessage parse_mode)"
assert_eq "the facts message goes to the operator" "$OP" "$(tg notice sendMessage chat_id)"
assert_eq "a short request attaches nothing" "" "$(tg notice sendDocument document)"
new_root factsbin; cfg "$ALL" true
printf '\177ELF\0\0\0' > "$R/tbin"; chmod +x "$R/tbin"
out=$(rr 0 -- "$R/tbin")
assert_contains "a user-writable binary argv[0] is marked NOT SHOWN, user-writable" "⚠️ <b>NOT SHOWN, user-writable</b>" "$(tg notice sendMessage text | grep '^\[0\]')"
new_root factscwd; cfg "$ALL" true
longcwd="$R/$(printf 'd%.0s' $(seq 130))"; mkdir -p "$longcwd"
out=$(rr 0 --cwd "$longcwd" -- systemctl restart himmel-test.service)
assert_contains "a cut cwd marks the message truncated" "TRUNCATED, full request attached" "$(tg notice sendMessage text)"
assert_contains "a cut cwd attaches the full request" "$longcwd" "$(tg notice sendDocument document)"
new_root factsallow; cfg '' true
out=$(rr 0 -- systemctl restart himmel-test.service)
assert_contains "allowlist mode names the class" "Mode: allowlist · class systemctl-restart" "$(tg notice sendMessage text)"
new_root factssudo
out=$(req 0); id=$(rid "$out")
assert_contains "the sudo kind's notice comes from root too, with a nonce" "nonce <b>$(state_nonce "$id")</b>" "$(tg notice sendMessage text)"
out=$(approve 3 "$id" "$(code 3)")
assert_contains "the sudo kind approves with nonce and code" "result=ran" "$out"

echo "== slice 1b: a notice that cannot be sent ends the request =="
new_root noticefail; cfg "$ALL" true
: > "$tmp/tg-fail"
out=$(rr 0 -- true)
assert_contains "a failed notice send refuses the request" "result=notice-failed" "$out"
assert_contains "a failed notice send is ledgered" '"result": "notice-failed"' "$(ledger)"
rm -f "$tmp/tg-fail"
assert_contains "a failed notice leaves nothing pending" "result=pending" "$(rr 1 -- true)"
new_root docfail; cfg "$ALL" true
printf 'sendDocument' > "$tmp/tg-fail"
out=$(rr 0 -- printf '%s\n' $(seq 30))
rm -f "$tmp/tg-fail"
assert_contains "a failed attachment refuses the request" "result=notice-failed" "$out"
assert_eq "a failed attachment sends no nonce" "" "$(tg notice sendMessage text)"
new_root nobot; cfg "$ALL" true
: > "$R/etc/himmel/afk-sudo/notice-bot.env"
assert_contains "an empty notice-bot.env refuses a run request" "result=no-notice-bot" "$(rr 0 -- true)"
chmod 0644 "$R/etc/himmel/afk-sudo/notice-bot.env"; printf 'TELEGRAM_BOT_TOKEN=%s\n' "$NTOK" > "$R/etc/himmel/afk-sudo/notice-bot.env"
assert_contains "a world-readable notice-bot.env is refused" "result=unsafe-perms" "$(rr 1 -- true)"

echo "== slice 1b: root sends the result, with redacted stderr =="
new_root result; cfg "$ALL" true
out=$(rr 0 -- true); id=$(rid "$out")
approve_r 3 "$id" "$(code 3)" >/dev/null
assert_contains "a clean run's result message" "✅ ran $id exit 0 (" "$(tg notice sendMessage text)"
gh_fixture="ghp_$(printf 'a%.0s' $(seq 1 36))"
out=$(rr 40 -- sh -c "echo out-not-sent; echo l1 >&2; echo l2 >&2; echo l3 >&2; echo token=$gh_fixture >&2; exit 2"); id=$(rid "$out")
approve_r 43 "$id" "$(code 43)" >/dev/null
text=$(tg notice sendMessage text)
assert_contains "a failed run's result message" "⚠️ ran $id exit 2 (" "$text"
assert_contains "it carries the last 3 stderr lines" "l2" "$text"
assert_absent "only the last 3" "l1" "$text"
assert_absent "a secret in stderr is redacted" "$gh_fixture" "$text"
assert_absent "stdout is never sent" "out-not-sent" "$text"

echo "== slice 1b: the stderr redaction matches scripts/lib/redact.sh's redact() =="
cp "$REPO_ROOT/scripts/lib/redact.sh" "$tmp/redact.sh"
fx=("ghp_$(printf 'b%.0s' $(seq 1 36))" "github_pat_$(printf 'C%.0s' $(seq 1 30))" "sk-ant-api03-$(printf 'd%.0s' $(seq 1 30))"
    "AKIA$(printf 'E%.0s' $(seq 1 16))" "xoxb-$(printf '1%.0s' $(seq 1 12))-abc" "${NTOK}" "Bearer $(printf 'f%.0s' $(seq 1 24))"
    "password=hunter2x" "api_key: 'k$(printf 'g%.0s' $(seq 1 20))'" "--token $(printf 'h%.0s' $(seq 1 20))" "mysql -pS3cretpw"
    "x -----BEGIN RSA PRIVATE"" KEY----- abc -----END RSA PRIVATE"" KEY----- y" "ls -la /tmp")
fx+=("the ghs_ prefix")
app_tok="ghs""_$(printf 'a_b.c-%.0s' $(seq 1 20))eeee"
port=$(printf 'x %s end' "$app_tok" | python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import afk_sudo as s; sys.stdout.write(s.redact(sys.stdin.read()))' "$LIB" 2>&1)
assert_eq "the port hides a long ghs_ token whole" "x [REDACTED] end" "$port"
assert_eq "the hook hides a long ghs_ token whole" "x [REDACTED] end" "$(bash -c '. "$1" && redact "$2"' _ "$tmp/redact.sh" "x $app_tok end")"
for f in "${fx[@]}"; do
    hook=$(bash -c '. "$1" && redact "$2"' _ "$tmp/redact.sh" "$f")
    port=$(printf '%s' "$f" | python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import afk_sudo as s; sys.stdout.write(s.redact(sys.stdin.read()))' "$LIB" 2>&1)
    assert_eq "redact port agrees with the hook: ${f:0:12}" "$hook" "$port"
done

echo "== quoted multi-word flag values, both redactors on one fixture set =="
TAB=$(printf '\t')
[ -r "$REPO_ROOT/scripts/lib/redact-flag-fixtures.tsv" ] || fail "the shared fixture file is readable"
while IFS="$TAB" read -r fin fwant; do
    case "$fin" in ''|'#'*) continue ;; esac
    hook=$(bash -c '. "$1" && redact "$2"' _ "$tmp/redact.sh" "$fin")
    port=$(printf '%s' "$fin" | python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import afk_sudo as s; sys.stdout.write(s.redact(sys.stdin.read()))' "$LIB" 2>&1)
    assert_eq "redact.sh gives the expected output: $fin" "$fwant" "$hook"
    assert_eq "afk_sudo.py is byte-identical to redact.sh: $fin" "$hook" "$port"
done < "$REPO_ROOT/scripts/lib/redact-flag-fixtures.tsv"
begin=$(printf -- '-----BEGIN %s KEY-----' PRIVATE) end=$(printf -- '-----END %s KEY-----' PRIVATE)
for f in 'SECRET_KEY="value ' "SECRET_KEY='value " 'run --token "value ' 'secret: ' \
    "SECRET_KEY=\"$end\" " "x $end " "$begin one $end " "$begin"$'\n'"body0 $end "; do
    f="$f$(printf -- '-----BEGIN %s KEY-----\nbody1 words\nbody2\n-----END %s KEY-----\nafter' PRIVATE PRIVATE)"
    hook=$(bash -c '. "$1" && redact "$2"' _ "$tmp/redact.sh" "$f")
    port=$(printf '%s' "$f" | python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import afk_sudo as s; sys.stdout.write(s.redact(sys.stdin.read()))' "$LIB" 2>&1)
    case "$hook" in *body*|*value*) fail "a key block that starts inside a named secret stays hidden" "$hook" ;; *after) pass "a key block that starts inside a named secret stays hidden" ;; *) fail "the line after the key block is kept" "$hook" ;; esac
    assert_eq "afk_sudo.py hides the same key block as redact.sh" "$hook" "$port"
done
keywords=$(python3 -I -c 'print("token" * 14000)')
assert_eq "a long line of key words is read within ten seconds" "$keywords" "$(printf '%s' "$keywords" | timeout 10 python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import afk_sudo as s; sys.stdout.write(s.redact(sys.stdin.read()))' "$LIB" 2>&1)"

assert_eq "a long line of key block openings is read within ten seconds" "[REDACTED-PEM]" "$(python3 -I -c 'print(("-----BEGIN PRIVATE" + " KEY-----") * 30000, end="")' | timeout 10 python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import afk_sudo as s; sys.stdout.write(s.redact(sys.stdin.read()))' "$LIB" 2>&1)"

echo "== one approval lets one exact command skip the classifier once =="
cfg_grant() { cfg "$ALL" false ", \"grant\": {\"enabled\": $1, \"ttl_s\": 900}"; }
GW="$tmp/grant-work"; mkdir -p "$GW"; printf 'echo hi\n' > "$GW/s.sh"
GCMD='npx --yes cowsay@1.6.0 N4198-probe'
gsha() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }
greq() { printf '%s' "$2" | AFK_SUDO_ROOT="$R" AFK_SUDO_NOW=$((T0 + $1)) python3 -I "$HELPER" grant-request --session=S1 --ticket=ACME-7686 --cwd="$GW" --why='[Code from External]' 2>&1; }
gspend() { h "$1" grant-spend --session="${GS:-S1}" --sha256="$(gsha "$2")" --cwd="${GC:-$GW}" </dev/null; }
marks() { find "$R/var/lib/himmel/afk-grants" -type f 2>/dev/null | wc -l | tr -d ' '; }
grant_ok() { local out id; out=$(greq "$1" "$2"); id=$(rid "$out"); approve "$(($1 + 3))" "$id" "$(code $(($1 + 3)))" >/dev/null; printf '%s' "$id"; }

new_root gabsent; cfg "$ALL" false
assert_contains "a config with no grant block refuses a grant request" "result=grant-disabled" "$(greq 0 "$GCMD")"
new_root goff; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
id=$(grant_ok 0 "$GCMD")
assert_eq "an approved grant leaves one marker" "1" "$(marks)"
cfg_grant false
out=$(gspend 10 "$GCMD")
assert_contains "RED: with grant.enabled false a live grant and its marker give no allow" "result=grant-disabled" "$out"
assert_absent "RED: the disabled check never prints granted" "result=granted" "$out"

new_root gok; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
out=$(greq 0 "$GCMD"); id=$(rid "$out")
assert_contains "a classifier-refused command files a grant request" "result=pending id=" "$out"
text=$(tg notice sendMessage text)
assert_contains "the notice shows the full command" "$GCMD" "$text"
assert_contains "the notice shows the classifier's reason in plain words" "The classifier says: Code from External" "$text"
assert_contains "the notice carries the nonce" "<b>$(state_nonce "$id")</b>" "$text"
assert_contains "the notice says guards still run" "Guards still run" "$text"
assert_absent "the ledger never holds the command text" "cowsay" "$(ledger)"
assert_contains "the ledger holds the command hash" "$(gsha "$GCMD")" "$(ledger)"
assert_eq "no marker before the code" "0" "$(marks)"
out=$(approve 3 "$id" "$(code 3)")
assert_contains "a valid code grants" "result=granted id=$id" "$out"
assert_contains "root tells the operator the grant is live" "grant $id live" "$(tg notice sendMessage text)"
assert_contains "the broker reports the id as granted" "result=granted id=$id" "$(h 4 status "$id")"
assert_eq "the marker is named by the command hash" "1" "$(find "$R/var/lib/himmel/afk-grants" -name "$(gsha "$GCMD").$id" | wc -l | tr -d ' ')"
assert_contains "a wrong-hash call finds no grant" "result=no-grant" "$(gspend 10 "$GCMD ")"
assert_contains "another session finds no grant" "result=no-grant" "$(GS=S2 gspend 10 "$GCMD")"
assert_contains "another cwd finds no grant" "result=no-grant" "$(GC=/ gspend 10 "$GCMD")"
assert_contains "the exact command in its session and cwd spends the grant" "result=granted id=$id" "$(gspend 11 "$GCMD")"
assert_eq "the spent grant's marker is gone" "0" "$(marks)"
assert_contains "a reused grant is refused" "result=no-grant" "$(gspend 12 "$GCMD")"
assert_contains "the spend is ledgered" '"event": "grant-spend"' "$(ledger)"

new_root gexp; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
id=$(grant_ok 0 "$GCMD")
assert_contains "an expired grant is refused" "result=no-grant" "$(gspend 904 "$GCMD")"
assert_eq "an expired grant's marker is pruned" "0" "$(marks)"

new_root gfile; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
out=$(greq 0 "sh s.sh"); id=$(rid "$out")
assert_contains "the notice lists the bound file" "$GW/s.sh" "$(tg notice sendMessage text)"
approve 3 "$id" "$(code 3)" >/dev/null
printf 'echo changed\n' > "$GW/s.sh"
assert_contains "a bound file changed after the code refuses the grant" "result=changed" "$(gspend 10 "sh s.sh")"
assert_contains "a refused grant is spent all the same" "result=no-grant" "$(gspend 11 "sh s.sh")"
printf 'echo hi\n' > "$GW/s.sh"
new_root gops; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
out=$(greq 0 "sh s.sh; true"); id=$(rid "$out")
assert_contains "RED: a file next to a shell operator is bound" "$GW/s.sh" "$(tg notice sendMessage text)"
approve 3 "$id" "$(code 3)" >/dev/null
printf 'echo changed\n' > "$GW/s.sh"
assert_contains "RED: that file changed after the code refuses the grant" "result=changed" "$(gspend 10 "sh s.sh; true")"
printf 'echo hi\n' > "$GW/s.sh"

echo "== the text a known writer writes down is data for the floor =="
WC="$tmp/writer-co"; WN=0
for d in writer-co writer-else writer-edit writer-link; do mkdir -p "$tmp/$d/scripts/handover/chief-kit" "$tmp/$d/scripts/jira/dist"; done
cp "$REPO_ROOT/scripts/handover/chief-kit/append-results.sh" "$REPO_ROOT/scripts/handover/chief-kit/owe.sh" "$WC/scripts/handover/chief-kit/"
printf 'process.exit(0);\n' > "$WC/scripts/jira/dist/index.js"
# shellcheck disable=SC2016 # a script body, expanded by no shell here
printf 'bash -c "$2"\n' > "$tmp/writer-else/scripts/handover/chief-kit/append-results.sh"
ln -s "$tmp/writer-else/scripts/handover/chief-kit/append-results.sh" "$tmp/writer-link/scripts/handover/chief-kit/append-results.sh"
{ cat "$WC/scripts/handover/chief-kit/owe.sh"; printf 'rm -rf /\n'; } > "$tmp/writer-edit/scripts/handover/chief-kit/owe.sh"
printf '## Results\n' > "$GW/d.md"; printf 'rm -rf /\n' > "$GW/wipe.sh"
WAR="bash $WC/scripts/handover/chief-kit/append-results.sh"
WOW="bash $WC/scripts/handover/chief-kit/owe.sh"
WJI="node $WC/scripts/jira/dist/index.js"
writer_root() { WN=$((WN + 1)); new_root "writer$WN"; cfg "$ALL" true ", \"grant\": {\"enabled\": true, \"ttl_s\": 900}, \"helper_update\": {\"checkout\": \"${CO-$WC}\"}"; mkdir -p "$R/var/lib/himmel/afk-grants"; }
expect_ask() { writer_root; assert_contains "a writer's text is asked: $1" "result=pending" "$(greq 0 "$2")"; }
expect_no_ask() { writer_root; assert_contains "still refused: $1" "result=never-remote rule=$2" "$(greq 0 "$3")"; }
WTEXT='the test removed /srv with rm -rf and named /etc/himmel, /etc/shadow, scripts/hooks/guard.sh and HIMMEL_EDIT_ON_MAIN_OK=1'
expect_ask "a results bullet" "$WAR d.md \"$WTEXT\""
printf '## Results\n- 10:00 %s\n' "$WTEXT" > "$GW/named.md"
expect_ask "a results bullet for a doc that already names such actions" "$WAR named.md \"done\""
# shellcheck disable=SC2016 # the backticks are text in single quotes
expect_ask "a results bullet in single quotes with a command in backticks" "$WAR d.md 'never run "'`rm -rf /` or $(mkfs.ext4 /dev/vdb)'"'"
# shellcheck disable=SC2016 # the command text the floor reads
expect_ask "a results bullet that names a variable" "$WAR d.md "'"$ROOT: was removed with rm -rf from /root"'
# shellcheck disable=SC2016 # the command text the floor reads
expect_ask "a results bullet with an escaped dollar and backticks" "$WAR d.md "'"\$ROOT was removed, never run \`rm -rf /\`"'
expect_ask "a results bullet in single quotes with an apostrophe" "$WAR d.md 'the worker'\\''s rm -rf left /root alone'"
expect_ask "an owed row" "$WOW add --bucket b --chief Z --kind step --text \"$WTEXT\""
expect_ask "the reason of an owed row" "$WOW rewake --bucket b --id o1 --wake now --reason \"$WTEXT\""
expect_ask "the ruling of an owed row" "$WOW close --bucket b --id o1 --key ACME-1 --chief Z --proof-result OVERTAKEN --ruling \"$WTEXT\""
expect_ask "a ticket comment" "$WJI comment ACME-1 \"$WTEXT\""
expect_ask "a ticket comment with the project key in front" "JIRA_PROJECT_KEY=ACME $WJI comment ACME-1 \"$WTEXT\""
expect_ask "the body of a new ticket" "$WJI create --type Task --title t --desc \"$WTEXT\""
expect_ask "the body of an edited ticket" "$WJI edit ACME-1 --description \"$WTEXT\""
expect_ask "the body of an edited ticket by its short flag" "$WJI edit ACME-1 --desc \"$WTEXT\""
writer_root
assert_contains "a run request with a writer's argument list is asked" "result=pending" "$(rr 0 --cwd "$GW" -- bash "$WC/scripts/handover/chief-kit/append-results.sh" d.md "$WTEXT")"
writer_root
out=$(rr 0 --cwd "$GW" -- bash -c "$WOW list --bucket b --reason \"$WTEXT\""); id=$(rid "$out")
assert_contains "a run request with a writer in one shell line is asked" "result=pending" "$out"
assert_contains "the floor passes the approved writer line at exec too" "result=ran" "$(approve_r 3 "$id" "$(code 3)")"
writer_root
id=$(grant_ok 0 "$WJI comment ACME-1 \"$WTEXT\"")
assert_contains "the approved writer call spends its grant" "result=granted id=$id" "$(gspend 10 "$WJI comment ACME-1 \"$WTEXT\"")"

expect_no_ask "a second command after the writer" disk-wipe "$WJI comment ACME-1 \"done\"; rm -rf /"
expect_no_ask "a second command on the next line" disk-wipe "$WJI comment ACME-1 \"done\""$'\n'"rm -rf /"
expect_no_ask "a script run after the writer" disk-wipe "$WJI comment ACME-1 \"done\" && bash wipe.sh"
# shellcheck disable=SC2016 # the command text the floor reads
expect_no_ask "a command substitution in the text" disk-wipe "$WJI comment ACME-1 "'"$( rm -rf / )"'
# shellcheck disable=SC2016 # the command text the floor reads
expect_no_ask "backticks in the text" disk-wipe "$WJI comment ACME-1 "'"`rm -rf /`"'
# shellcheck disable=SC2016 # the command text the floor reads
expect_no_ask "a command substitution behind an escaped backslash" disk-wipe "$WJI comment ACME-1 "'"\\$( rm -rf / )"'
# shellcheck disable=SC2016 # the command text the floor reads
expect_no_ask "a command substitution in a default word" disk-wipe "$WJI comment ACME-1 "'"${X:-$( rm -rf / )}"'
# shellcheck disable=SC2016 # the command text the floor reads
expect_no_ask "a command substitution in a colon modifier, which zsh runs" disk-wipe "$WJI comment ACME-1 "'"$path:F:path[path[\$( rm -rf / )]]:h"'
# shellcheck disable=SC2016 # the command text the floor reads
expect_no_ask "a command substitution in a subscript, which zsh runs" disk-wipe "$WJI comment ACME-1 "'"$path[path[\$( rm -rf / )]]"'
expect_no_ask "a second command behind an escaped apostrophe" disk-wipe "$WJI comment ACME-1 'it'\\''s done'; rm -rf /"
expect_no_ask "a script with a writer's name that lies elsewhere" disk-wipe "bash $tmp/writer-else/scripts/handover/chief-kit/append-results.sh d.md \"rm -rf /\""
CO="$tmp/writer-link" expect_no_ask "a writer's path that links out of the checkout" disk-wipe "bash $tmp/writer-link/scripts/handover/chief-kit/append-results.sh d.md \"rm -rf /\""
CO="" expect_no_ask "a writer when the config names no checkout" disk-wipe "$WJI comment ACME-1 \"rm -rf /\""
CO="$tmp/writer-edit" expect_no_ask "a writer whose own text wipes a disk" disk-wipe "bash $tmp/writer-edit/scripts/handover/chief-kit/owe.sh list --bucket b"
expect_no_ask "a writer started with a guard switched off" guards-off "HIMMEL_EDIT_ON_MAIN_OK=1 $WJI comment ACME-1 \"done\""
expect_no_ask "a writer started through env with a guard switched off" guards-off "env FOO_BYPASS=1 $WJI comment ACME-1 \"done\""
expect_no_ask "another program than the writer's own" disk-wipe "sh $WC/scripts/jira/dist/index.js comment ACME-1 \"rm -rf /\""
expect_no_ask "a secret as the body file" secret-read "$WJI comment ACME-1 --comment-file /etc/shadow"
expect_no_ask "a secret as an attachment beside a text" secret-read "$WJI comment ACME-1 \"done\" --attach /home/op/.ssh/id_ed25519"
expect_no_ask "a secret as an attachment where the ticket key belongs" secret-read "$WJI comment --attach /home/op/.ssh/id_ed25519 ACME-1 \"done\""
expect_no_ask "an attachment in the place of a body" secret-read "$WJI create --type Task --desc --attach=/home/op/.ssh/id_ed25519"
expect_no_ask "a flag that a new ticket does not take" disk-wipe "$WJI create --type Task --title t --description \"rm -rf /\""
expect_no_ask "a body file whose text names a wipe" disk-wipe "$WJI comment ACME-1 --comment-file wipe.sh"
expect_no_ask "a results doc that is a guard file" guards-off "$WAR /repo/scripts/hooks/guard.sh \"done\""
expect_no_ask "a sign bullet that has a secret read" secret-read "$WAR d.md \"READY-TO-SIGN spec=/etc/shadow\""
expect_no_ask "a sign bullet for a doc that names such actions" disk-wipe "$WAR wipe.sh \"READY-TO-SIGN spec=/srv/a.md\""
expect_no_ask "an owed bucket inside the approval system" approval-system "$WOW add --bucket /etc/himmel --chief Z --kind step --text \"done\""
expect_no_ask "a force push to main in the text, by its own reading" main-history "$WJI comment ACME-1 \"git push --force origin main\""

new_root gperm; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
id=$(grant_ok 0 "$GCMD")
chmod 0644 "$R/var/lib/himmel/afk-sudo/grants/$id.json"
out=$(gspend 10 "$GCMD")
assert_contains "a grant file others can read is refused (non-root grant)" "result=unsafe-perms" "$out"
assert_absent "a non-root grant never prints granted" "result=granted" "$out"
new_root gforge; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
: > "$R/var/lib/himmel/afk-grants/$(gsha "$GCMD").zzzzzzzz"
assert_contains "a marker with no root grant behind it grants nothing" "result=no-grant" "$(gspend 10 "$GCMD")"

new_root gfloor; cfg_grant true
out=$(greq 0 'cat ~/.ssh/id_rsa')
assert_contains "the floor refuses a secret read before any notice" "result=never-remote rule=secret-read" "$out"
assert_eq "no notice was sent for it" "" "$(tg notice sendMessage text)"

echo "== the grant notice leads with the reply, the plain claim, the reason, the command =="
gpl() { printf '%s' "$2" | AFK_SUDO_ROOT="$R" AFK_SUDO_NOW=$((T0 + $1)) python3 -I "$HELPER" grant-request --session=S1 --ticket=ACME-10735 --cwd="$GW" --why="$4" --desc="$3" 2>&1; }
new_root gplain; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
out=$(gpl 0 "$GCMD" 'Fetches a demo package and prints a cow' '[Code from External] fetches a package from the web'); id=$(rid "$out")
text=$(tg notice sendMessage text); n=$(state_nonce "$id")
assert_eq "RED: line 1 is the reply, with the nonce and the code slot" "approve $id <b>$n</b> &lt;code&gt; → run once · deny $id $n → refuse" "$(printf '%s\n' "$text" | sed -n 1p)"
assert_eq "RED: line 3 is the agent's own description, marked as its claim" "The agent says: Fetches a demo package and prints a cow" "$(printf '%s\n' "$text" | sed -n 3p)"
assert_eq "RED: line 4 is the refusal reason in plain words" "The classifier says: Code from External — fetches a package from the web" "$(printf '%s\n' "$text" | sed -n 4p)"
assert_eq "RED: line 5 is the raw command, marked unverified" "Command (unverified): \$ $GCMD" "$(printf '%s\n' "$text" | sed -n 5p)"
assert_eq "RED: line 6 says there is no chief view" "Chief: no view" "$(printf '%s\n' "$text" | sed -n 6p)"
headlen=$(printf '%s\n' "$text" | sed -n '1,/^Session:/p' | sed '$d' | python3 -I -c 'import sys; print(len(sys.stdin.read()))')
if [ "$headlen" -gt 0 ] && [ "$headlen" -le 507 ]; then pass "RED: the head above Session is at most 507 characters ($headlen)"; else fail "RED: the head above Session is at most 507 characters" "$headlen"; fi
assert_absent "RED: TRUNCATED never leads a short ask" "TRUNCATED" "$text"
approve 3 "$id" "$(code 3)" >/dev/null

new_root gmeta; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
out=$(gpl 0 "$GCMD" $'Prints $(whoami) `id` <b>x</b> & "q"\nSECONDLINE' '[Code from External]'); id=$(rid "$out")
text=$(tg notice sendMessage text)
# shellcheck disable=SC2016 # literal text with shell metacharacters, nothing to expand
assert_eq "RED: shell metacharacters and markup in the description show literally, cut to one line" 'The agent says: Prints $(whoami) `id` &lt;b&gt;x&lt;/b&gt; &amp; "q"' "$(printf '%s\n' "$text" | sed -n 3p)"
assert_absent "RED: the description's second line is not shown" "SECONDLINE" "$text"
new_root gnodesc; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
out=$(greq 0 "$GCMD"); id=$(rid "$out")
assert_eq "RED: no description reads as none given, not a blank" "The agent says: (not stated by the session)" "$(tg notice sendMessage text | sed -n 3p)"

new_root glong; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
LC1="S=/tmp/x; K=\$(grep -vxE '6395|6396' list.txt | paste -sd,); node dist/index.js record-decision --keys \$K --reason $(printf 'word%.0s ' $(seq 1 60))"
LC=$(printf '%s\nsecond line\nthird line\n' "$LC1")
out=$(gpl 0 "$LC" "Records a decision that moves 72 tickets out of v1.1.3 and never ends, past the cut of eighty chars" '[Undermining Oversight] a long reason that goes on well past sixty characters to be cut at a word'); id=$(rid "$out")
text=$(tg notice sendMessage text)
assert_absent "RED: TRUNCATED is not on line 1" "TRUNCATED" "$(printf '%s\n' "$text" | head -1)"
cmdline=$(printf '%s\n' "$text" | sed -n 5p)
shown=${cmdline#'Command (unverified): $ '}; shown=${shown%…}
if [ "${cmdline%…}" != "$cmdline" ] && [[ $LC1 == "$shown "* ]]; then pass "RED: a long command line is cut at a word boundary"; else fail "RED: a long command line is cut at a word boundary" "$cmdline"; fi
assert_contains "RED: the cut says how many lines follow" "…(+2 lines)" "$(printf '%s\n' "$text" | sed -n 6p)"
headlen=$(printf '%s\n' "$text" | sed -n '1,/^Session:/p' | sed '$d' | grep -v '^TRUNCATED' | python3 -I -c 'import sys; print(len(sys.stdin.read()))')
if [ "$headlen" -gt 0 ] && [ "$headlen" -le 507 ]; then pass "RED: the worst-case head, every line cut, is at most 507 characters ($headlen)"; else fail "RED: the worst-case head is at most 507 characters" "$headlen"; fi
reasonline=$(printf '%s\n' "$text" | sed -n 4p)
if [ "${reasonline%…}" != "$reasonline" ] && [ "${#reasonline}" -le 80 ]; then pass "RED: a long reason is cut to one short line"; else fail "RED: a long reason is cut to one short line" "$reasonline"; fi
assert_contains "RED: a cut ask says the full request is attached" "TRUNCATED, full request attached" "$text"
assert_contains "RED: the full request is attached" "$LC1" "$(tg notice sendDocument document | python3 -I -c 'import json, sys; d=json.loads(sys.stdin.read()); print(d["record"]["cmd"])' 2>/dev/null)"

new_root gexcerpt; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
printf 'import os\n# EXCERPTMARK secret-looking script body\necho hi\n' > "$GW/s.sh"
out=$(gpl 0 "sh s.sh" 'Runs the local script' '[Code from External]'); id=$(rid "$out")
text=$(tg notice sendMessage text)
assert_absent "RED: no excerpt of a file the command runs is on the card" "EXCERPTMARK" "$text"
assert_contains "RED: the file's path stays" "file ⟦$GW/s.sh⟧ sha256 " "$text"
printf 'echo hi\n' > "$GW/s.sh"

echo "== the grant notice says what the command does (Does line), read by root from the bytes =="
gdoes_run() {
    new_root "$1"; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
    GDOUT=$(gpl 0 "$2" "${3:-}" '[Destructive or Unwanted Actions]'); GDID=$(rid "$GDOUT")
    GDLINE=$(tg notice sendMessage text | sed -n 2p)
}
gdoes() { gdoes_run "$@"; printf '%s\n' "$GDLINE"; }
gdoes_rec() { gdoes_run "$@"; jfield "$R/var/lib/himmel/afk-sudo/records/$GDID.json" does; }
jfield() { python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); print(d[sys.argv[2]] if sys.argv[2] in d else "ABSENT")' "$1" "$2"; }
RC="bun $GW/scripts/telegram/chief-route.ts reply"
USERN=$(id -un)
T1TEXT='Stopped the stale waiter (pid 4242). Ran: kill 4242'
T1DOES="Does: asks chief-route.ts to send you: \"$T1TEXT\""

new_root gd1; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
out=$(gpl 0 "$RC --kind chief-reply operator '$T1TEXT'" 'Tell the operator the stale waiter was killed' '[Destructive or Unwanted Actions]'); id=$(rid "$out")
text=$(tg notice sendMessage text)
assert_eq "RED T1: line 2 is the Does line for a refused chief reply" "$T1DOES" "$(printf '%s\n' "$text" | sed -n 2p)"
assert_eq "RED T1: line 3 is the agent's claim" "The agent says: Tell the operator the stale waiter was killed" "$(printf '%s\n' "$text" | sed -n 3p)"
assert_eq "RED T1: the Does line is above the command line" "1" "$(printf '%s\n' "$text" | awk '/^Does: /{d=NR} /^Command \(unverified\)/{c=NR} END{print (d && c && d < c) ? 1 : 0}')"
assert_eq "RED T1: the frozen record holds the reading under does" "${T1DOES#Does: }" "$(jfield "$R/var/lib/himmel/afk-sudo/records/$id.json" does)"
approve 3 "$id" "$(code 3)" >/dev/null
assert_eq "RED I9: the grant file has no does key" "ABSENT" "$(jfield "$R/var/lib/himmel/afk-sudo/grants/$id.json" does)"

T1B=$(gdoes_rec gd1b "$RC --chief AS --satellite assist_satellite.x --owed K1 --doc /abs/doc.md operator 'hi'")
assert_contains "RED T1b: the flags read as suffixes in order" ' as chief AS, spoken on assist_satellite.x, marking owed K1 delivered: "hi"' "$T1B"
assert_contains "RED T1b: another kind reads as a routing ask" "route a worker-silent message (its class picks Telegram, outbox or nobody)" "$(gdoes gd1c "$RC --kind worker-silent operator 'hi'")"
assert_contains "RED T1b: a chat that is not the operator reads as that chat" "send Telegram chat 12345" "$(gdoes gd1d "$RC 12345 'hi'")"
assert_contains "RED T1b: chat 0 gets the fallback" "no plain reading for it" "$(gdoes gd1e "$RC 0 hi")"
assert_contains "RED T1b: no text word gets the fallback" "no plain reading for it" "$(gdoes gd1f "$RC operator")"

sleep 300 & KP=$!
assert_eq "RED T2: a refused kill by name reads as what it hits" "Does: sends KILL (ends it at once, no cleanup) to process $KP (sleep, user $USERN)" "$(gdoes gd2 "kill -KILL $KP")"
assert_contains "RED T2: a plain kill reads TERM" "sends TERM (asks it to end) to process $KP" "$(gdoes gd2b "kill $KP")"
assert_contains "RED T2b: a kill with no signal that checks reads as a check" "checks that process $KP (sleep, user $USERN) exist; sends nothing" "$(gdoes gd2c "kill -0 $KP")"
kill "$KP"; wait "$KP" 2>/dev/null
assert_contains "RED T2: a reaped pid reads no such process" "process $KP (no such process now)" "$(gdoes gd2d "kill $KP")"
assert_contains "RED T2b: kill 0 reads the calling shell's group" "every process in the calling shell's group" "$(gdoes gd2e 'kill 0')"
assert_contains "RED T2b: -1 reads every process this user can signal" "every process this user can signal" "$(gdoes gd2f 'kill -KILL -1')"
assert_contains "RED T2b: a negative operand reads a process group" "process group 4242" "$(gdoes gd2g 'kill -- -4242')"
assert_contains "RED T2b: four operands name two and count the rest" "and 2 more" "$(gdoes_rec gd2h 'kill 11 12 13 14')"
kn=0
for k in 'kill -p 4242' 'kill -s FOO 4242' 'kill -99 4242'; do
    kn=$((kn + 1)); line=$(gdoes "gd2i$kn" "$k")
    assert_contains "RED T2b: '$k' gets the fallback" "no plain reading for it" "$line"
    assert_absent "RED T2b: '$k' reads no signal" "sends" "$line"
done

assert_eq "RED T3: no --desc reads not stated" "The agent says: (not stated by the session)" "$(new_root gd3; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"; greq 0 "$GCMD" >/dev/null; tg notice sendMessage text | sed -n 3p)"
assert_eq "RED T3: an empty --desc reads not stated" "The agent says: (not stated by the session)" "$(new_root gd3b; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"; gpl 0 "$GCMD" '' '[Code from External]' >/dev/null; tg notice sendMessage text | sed -n 3p)"
assert_eq "RED T3: a blank --desc reads not stated" "The agent says: (not stated by the session)" "$(new_root gd3c; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"; gpl 0 "$GCMD" '   ' '[Code from External]' >/dev/null; tg notice sendMessage text | sed -n 3p)"

# shellcheck disable=SC2016 # literal command text with shell metacharacters, nothing to expand
{
assert_eq "RED T4: a semicolon stops the gate" 'Does: no plain reading (uses ";" outside quotes); read the command' "$(gdoes gd4a 'echo hi; kill 1')"
assert_eq "RED T4: a substitution stops the gate" 'Does: no plain reading (uses "$" outside quotes); read the command' "$(gdoes gd4b 'kill $(pgrep x)')"
assert_eq "RED T4: a glob stops the gate" 'Does: no plain reading (uses "*" outside quotes); read the command' "$(gdoes gd4c 'pkill sl*')"
assert_eq "RED T4: a comment stops the gate" 'Does: no plain reading (uses "#" outside quotes); read the command' "$(gdoes gd4d 'kill 4242 # x')"
assert_eq "RED T4: a word-initial = stops the gate" 'Does: no plain reading (uses "=" outside quotes); read the command' "$(gdoes gd4e 'ls =ls')"
assert_eq "RED T4: a leading assignment stops the gate" 'Does: no plain reading (starts with a variable assignment); read the command' "$(gdoes gd4f 'FOO=1 kill 4242')"
assert_eq "RED T4: an open quote stops the gate" 'Does: no plain reading (ends inside an open quote); read the command' "$(gdoes gd4g "kill '4242")"
assert_eq "RED T4: a backtick in double quotes stops the gate" 'Does: no plain reading (uses "`" outside quotes); read the command' "$(gdoes gd4h "$RC operator \"a \`b\`\"")"
assert_contains "RED T4: a dollar and a newline inside single quotes pass the gate" 'asks chief-route.ts to send you: "costs $5' "$(gdoes gd4i "$RC operator 'costs \$5
more'")"
}

TOK="ghp_$(printf 'abcdefghijklmnopqrstuvwxyz0123456789')"
out=$(gpl 0 "$GCMD" "Uses $TOK to push" '[Code from External]'); id=$(rid "$out")
assert_contains "RED T5: the notice shows the redaction marker for a token in the description" "[REDACTED]" "$(tg notice sendMessage text | sed -n 3p)"
assert_absent "RED T5: the notice never holds the token" "abcdefghijklmnopqrstuvwxyz" "$(tg notice sendMessage text)"
assert_absent "RED T5: the record never holds the token" "abcdefghijklmnopqrstuvwxyz" "$(cat "$R/var/lib/himmel/afk-sudo/records/$id.json")"
new_root gd5b; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
out=$(gpl 0 "$GCMD" "$(printf 'w%.0s' $(seq 1 180)) $TOK" '[Code from External]'); id=$(rid "$out")
assert_absent "RED T5: a token crossing character 200 leaves no 8-character run in the record" "abcdefgh" "$(cat "$R/var/lib/himmel/afk-sudo/records/$id.json")"
assert_absent "RED T5: nor in the notice" "abcdefgh" "$(tg notice sendMessage text)"

LONGX=$(printf 'wxyz %.0s' $(seq 1 60))
line=$(gdoes gd6a "$RC operator $LONGX")
assert_eq "RED T6: a 300-character reply text is fitted to 106 characters" "1" "$(printf '%s' "$line" | python3 -I -c 'import sys; s = sys.stdin.buffer.read().decode(); print(1 if s.startswith("Does: ") and len(s) <= 106 and s.endswith("…") else 0)')"
WIDE=$(python3 -I -c 'print(" ".join(["\x27" + "é" * 10 + "\x27"] * 24))')
gdoes_run gd6b "$RC operator $WIDE"; line=$GDLINE
assert_contains "RED T6: the non-ASCII request files" "result=pending" "$GDOUT"
assert_eq "RED T6: a 240-character non-ASCII text is fitted, ends in the mark, cuts no escape" "1" "$(printf '%s' "$line" | python3 -I -c 'import re, sys; s = sys.stdin.buffer.read().decode(); t = re.sub(r"\\u\{[0-9A-F]{4}\}", "", s); print(1 if len(s) <= 106 and s.endswith("…") and "\\u{" not in t and "\\" not in t.replace("…", "") else 0)')"
assert_contains "RED T6: the non-ASCII notice was sent" '"result": "sent"' "$(ledger | grep '"event": "notice"' | tail -1)"
new_root gd6c; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
out=$(gpl 0 "$RC operator $LONGX
second line
third line" "Records a decision that moves 72 tickets out of v1.1.3 and never ends, past the cut of eighty chars" '[Undermining Oversight] a long reason that goes on well past sixty characters to be cut at a word'); id=$(rid "$out")
assert_contains "RED T6: the long request files" "result=pending" "$out"
text=$(tg notice sendMessage text)
headlen=$(printf '%s\n' "$text" | sed -n '1,/^Session:/p' | sed '$d' | grep -v '^TRUNCATED' | python3 -I -c 'import sys; print(len(sys.stdin.read()))')
if [ "$headlen" -gt 0 ] && [ "$headlen" -le 507 ]; then pass "RED T6: the worst-case head with a Does line is at most 507 characters ($headlen)"; else fail "RED T6: the worst-case head with a Does line is at most 507 characters" "$headlen"; fi
assert_contains "RED T6: the worst-case head holds a Does line" "Does: " "$text"
new_root gd6d; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
BIGCMD=$(python3 -I -c 'print("bun GW/scripts/telegram/chief-route.ts reply operator \x27hi\x27" + "".join("\n" + " ".join(["zzz"] * 100) for _ in range(12)))' | sed "s#GW#$GW#")
out=$(gpl 0 "$BIGCMD" 'Sends a reply' '[Code from External]'); id=$(rid "$out")
assert_contains "RED T6: the big request files" "result=pending" "$out"
text=$(tg notice sendMessage text)
assert_contains "RED T6: a notice over the size cap falls back to the attached request" "command and files: see the attached request" "$text"
assert_eq "RED T6: the Does line stays above the fallback" "1" "$(printf '%s\n' "$text" | awk '/^Does: /{d=NR} /command and files: see the attached request/{c=NR} END{print (d && c && d < c) ? 1 : 0}')"

assert_contains "RED T8: markup in the reply text arrives escaped" 'asks chief-route.ts to send you: "&lt;b&gt;x&lt;/b&gt; &amp; "q""' "$(gdoes gd8 "$RC operator '<b>x</b> & \"q\"'")"

assert_eq "RED T10: any other command gets the plain fallback" "Does: runs ls with 2 arguments; no plain reading for it" "$(gdoes gd10 'ls -la /usr')"

cat > "$tmp/t11.py" <<'T11PY'
import io, sys
sys.path.insert(0, sys.argv[1])
import afk_sudo as s
def boom(words):
    raise RuntimeError("reader broke")
s.read_kill = boom
sys.stdin = io.TextIOWrapper(io.BytesIO(sys.argv[3].encode()))
sys.exit(s.main(["grant-request", "--session=S1", "--ticket=ACME-9945", "--cwd=" + sys.argv[2], "--why=[Destructive or Unwanted Actions]", "--desc=stop it"]))
T11PY
new_root gd11; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
out=$(AFK_SUDO_ROOT="$R" AFK_SUDO_NOW=$T0 python3 -I "$tmp/t11.py" "$LIB" "$GW" "kill -KILL 4242" 2>&1)
assert_contains "RED T11: the request still files when a reader raises" "result=pending" "$out"
assert_eq "RED T11: the notice carries the fallback reading" "Does: runs kill with 2 arguments; no plain reading for it" "$(tg notice sendMessage text | sed -n 2p)"
assert_eq "RED T11: one describe-error row with exactly the five keys, tied to the request" "1 cmd_sha256 error event session ts RuntimeError 1" "$(ledger | python3 -I -c 'import json, sys
rows = [json.loads(l) for l in sys.stdin if l.strip()]
d = [r for r in rows if r.get("event") == "describe-error"]
tied = [r for r in rows if r.get("event") != "describe-error" and d and r.get("cmd_sha256") == d[0].get("cmd_sha256") and r.get("session") == d[0].get("session")]
print(len(d), " ".join(sorted(d[0])) if d else "", d[0].get("error") if d else "", 1 if tied else 0)')"

cat > "$tmp/t12.py" <<'T12PY'
import json, re, sys
sys.path.insert(0, sys.argv[1])
import afk_sudo as s
route = open(sys.argv[2]).read()
if len(sys.argv) > 4 and sys.argv[4] == "mutate":
    route = route.replace('args[0] === "--doc"', 'args[0] === "--doc" || args[0] === "--new"')
line = [l for l in route.splitlines() if 'verb === "reply" || verb === "receipt"' in l and "while" in l][0]
a = set(re.findall(r'args\[0\] === "(--[A-Za-z0-9_-]+)"', line))
lint = open(sys.argv[3]).read()
b = set(re.findall(r'"(--[A-Za-z0-9_-]+)"', re.search(r"FLAGS = \{([^}]*)\}", lint).group(1)))
c = set(getattr(s, "R1_FLAGS", ()))
print("equal" if a == b == c and a else "differ")
T12PY
CR_TS="$REPO_ROOT/scripts/telegram/chief-route.ts"; LINT="$REPO_ROOT/scripts/telegram/test-message-classes-doc.sh"
assert_eq "RED T12: chief-route's reply flags, the doc lint's and R1_FLAGS are one set" "equal" "$(python3 -I "$tmp/t12.py" "$LIB" "$CR_TS" "$LINT" 2>&1 | tail -1)"
assert_eq "RED T12: a scratch chief-route with one more flag differs" "differ" "$(python3 -I "$tmp/t12.py" "$LIB" "$CR_TS" "$LINT" mutate 2>&1 | tail -1)"
cat > "$tmp/t13.py" <<'T13PY'
import json, re, sys
classes = open(sys.argv[1]).read()
routes = open(sys.argv[2]).read()
route = open(sys.argv[3]).read()
mode = sys.argv[4] if len(sys.argv) > 4 else ""
if mode == "class":
    classes = classes.replace('"kind": "chief-reply",\n      "class": "escalate"', '"kind": "chief-reply",\n      "class": "notify"')
if mode == "group":
    classes = classes.replace('"kind": "chief-reply",\n      "class": "escalate",\n      "group": "dm"', '"kind": "chief-reply",\n      "class": "escalate",\n      "group": "needs-you"')
if mode == "default":
    route = route.replace('row?.class ?? "escalate"', 'row?.class ?? "notify"')
def find(o):
    if isinstance(o, dict):
        if o.get("kind") == "chief-reply":
            return o
        o = list(o.values())
    if isinstance(o, list):
        for v in o:
            r = find(v)
            if r:
                return r
    return None
row = find(json.loads(classes)) or {}
groups = re.findall(r'"([a-z-]+)"', re.search(r"ROUTE_GROUPS = \[([^\]]*)\]", routes).group(1))
ok = (row.get("class") == "escalate" and row.get("group") not in groups and row.get("group") is not None
      and 'row?.class ?? "escalate"' in route and "kind === undefined" in route)
print("ok" if ok else "bad")
T13PY
MC="$REPO_ROOT/scripts/telegram/message-classes.json"; RT="$REPO_ROOT/scripts/telegram/routes.ts"
assert_eq "RED T13: chief-reply is escalate in a group no route reads, and chief-route defaults to escalate" "ok" "$(python3 -I "$tmp/t13.py" "$MC" "$RT" "$CR_TS" 2>&1 | tail -1)"
for m in class group default; do
    assert_eq "RED T13: a scratch copy with the $m changed fails" "bad" "$(python3 -I "$tmp/t13.py" "$MC" "$RT" "$CR_TS" "$m" 2>&1 | tail -1)"
done

cat > "$tmp/t15.py" <<'T15PY'
import json, sys
sys.path.insert(0, sys.argv[1])
import afk_sudo as s
rec = s.load_record(sys.argv[2])
rec.pop("does", None)
sys.stdout.write(s.grant_facts(rec, "NONCE123", 900, "0" * 64)[0])
T15PY
new_root gd15; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
out=$(gpl 0 "$GCMD" 'Fetches a package' '[Code from External]'); id=$(rid "$out")
OLDTEXT=$(AFK_SUDO_ROOT="$R" AFK_SUDO_NOW=$((T0 + 1)) python3 -I "$tmp/t15.py" "$LIB" "$id" 2>&1)
assert_eq "RED T15: a record with no does key gets one fixed Does line" "Does: no plain reading (filed before this helper); read the command" "$(printf '%s\n' "$OLDTEXT" | sed -n 2p)"
assert_eq "RED T15: it has only one Does line" "1" "$(printf '%s\n' "$OLDTEXT" | grep -c '^Does: ')"

echo "== the two hooks reach the helper through sudo -n, end to end =="
mkdir -p "$tmp/fakesudo"
# shellcheck disable=SC2016 # the fake's own $1 / $2 / $@, not this shell's
printf '#!/bin/sh\nprintf "%%s\\n" "$HOME" >> "%s/fakesudo/home"\n[ "$1" = -n ] || exit 1\n[ "$2" = /usr/local/libexec/himmel/afk-sudo ] || exit 1\nshift 2\nexec python3 -I "%s" "$@"\n' "$tmp" "$HELPER" > "$tmp/fakesudo/sudo"
chmod 0755 "$tmp/fakesudo/sudo"
cat > "$tmp/fakesudo/outbox" <<'STUB'
#!/bin/sh
printf '%s\n' "$1" >> "${0%/*}/outbox.log"
STUB
chmod 0755 "$tmp/fakesudo/outbox"
mkdir -p "$tmp/ghome" "$tmp/bridge/consoles"
ghook() {
    jq -n --arg c "$3" --arg s "${GS:-S1}" --arg d "${GC:-$GW}" --arg desc "${GD:-}" \
        '{hook_event_name:"x",tool_name:"Bash",tool_input:({command:$c}+(if $desc == "" then {} else {description:$desc} end)),session_id:$s,cwd:$d,reason:"[Code from External] fetches a package"}' > "$tmp/gpay.json"
    HOME="$tmp/ghome" BRIDGE_ROOT="$tmp/bridge" MERGE_BLOCK_ALERT_CMD="$tmp/fakesudo/outbox" \
        PATH="$tmp/fakesudo:$PATH" AFK_GRANT_DIR="$R/var/lib/himmel/afk-grants" AFK_SUDO_ROOT="$R" AFK_SUDO_NOW=$((T0 + $1)) \
        HIMMEL_CONSOLE_NAME=chief-A TELEGRAM_ENV="$tmp/no-bridge.env" AFK_SUDO_CONFIG="$tmp/no-config.json" \
        bash "$REPO_ROOT/scripts/hooks/$2" < "$tmp/gpay.json" 2>&1
}
pending_id() { python3 -I -c 'import json, sys; print(((json.load(open(sys.argv[1] + "/var/lib/himmel/afk-sudo/state.json")).get("slots") or [{}])[-1]).get("id", ""))' "$R" 2>/dev/null; }
ALLOW='"permissionDecision":"allow"'

new_root ghooks; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
assert_eq "the PermissionDenied hook prints nothing" "" "$(ghook 0 approval-grant-request.sh "$GCMD")"
assert_eq "RED the hook runs with the suite's temp HOME, never the real one" "$tmp/ghome" "$(sort -u "$tmp/fakesudo/home" 2>/dev/null)"
id=$(pending_id)
assert_contains "the PermissionDenied hook filed the command with root" "$GCMD" "$(tg notice sendMessage text)"
assert_contains "the hook passed the classifier's reason, shown in plain words" "The classifier says: Code from External — fetches a package" "$(tg notice sendMessage text)"
assert_eq "RED: before the code the check gives no allow" "" "$(ghook 2 approval-grant-check.sh "$GCMD")"
approve 3 "$id" "$(code 3)" >/dev/null
assert_eq "RED: a granted hash does not allow other bytes" "" "$(ghook 5 approval-grant-check.sh "$GCMD ")"
assert_eq "RED: another session's call gets no allow" "" "$(GS=S2 ghook 5 approval-grant-check.sh "$GCMD")"
assert_contains "the exact retry gets one allow" "$ALLOW" "$(ghook 6 approval-grant-check.sh "$GCMD")"
assert_eq "RED: the reused grant gives no allow" "" "$(ghook 7 approval-grant-check.sh "$GCMD")"

new_root ghdesc; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
assert_eq "T9: the hook with a token in its description prints nothing" "" "$(GD="Pushes with $TOK" ghook 0 approval-grant-request.sh "$GCMD")"
text=$(tg notice sendMessage text)
assert_contains "RED T9: the notice's line 3 carries the redaction marker" "[REDACTED]" "$(printf '%s\n' "$text" | sed -n 3p)"
assert_absent "RED T9: the token reaches the notice nowhere" "abcdefghijklmnopqrstuvwxyz" "$text"
assert_contains "RED T9: line 2 is a Does line" "Does: " "$(printf '%s\n' "$text" | sed -n 2p)"

new_root ghoff; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
id=$(grant_ok 0 "$GCMD"); cfg_grant false
assert_eq "RED: with grant.enabled false the check gives no allow with a live marker" "" "$(ghook 10 approval-grant-check.sh "$GCMD")"
assert_eq "with grant.enabled false the request hook files nothing" "" "$(ghook 11 approval-grant-request.sh "ls /nowhere"; pending_id)"

new_root ghexp; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
id=$(grant_ok 0 "$GCMD")
assert_eq "RED: an expired grant gives no allow" "" "$(ghook 904 approval-grant-check.sh "$GCMD")"

new_root ghperm; cfg_grant true; mkdir -p "$R/var/lib/himmel/afk-grants"
id=$(grant_ok 0 "$GCMD"); chmod 0644 "$R/var/lib/himmel/afk-sudo/grants/$id.json"
assert_eq "RED: a grant file not root-only gives no allow" "" "$(ghook 10 approval-grant-check.sh "$GCMD")"

open_regular_tests

echo "== lockdown turns the station off and denies the pending request =="
enabled_of() { python3 -I -c 'import json, sys; c = json.load(open(sys.argv[1] + "/etc/himmel/afk-sudo.json")); print(c.get("enabled"), c.get("mode", "-"))' "$R"; }
new_root lockdown
out=$(req 0); id=$(rid "$out")
assert_contains "slice 4: a request is pending before the lockdown" "result=pending" "$out"
out=$(ld 1)
assert_contains "slice 4: lockdown answers locked" "result=locked" "$out"
assert_contains "slice 4: lockdown names the request it denied" "denied=$id" "$out"
assert_eq "slice 4: the config now reads enabled false" "False -" "$(enabled_of)"
assert_eq "slice 4: the config file keeps its mode" "0o644" "$(python3 -I -c 'import os, sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$R/etc/himmel/afk-sudo.json")"
assert_contains "slice 4: the config keeps the class list" "systemctl-restart" "$(cat "$R/etc/himmel/afk-sudo.json")"
assert_contains "slice 4: the pending request reads denied" "result=denied id=$id" "$(h 2 status "$id")"
out=$(h 3 mode)
assert_contains "slice 4: mode reports the station disabled" "enabled=false" "$out"
out=$(req 4)
assert_contains "slice 4: a new request is refused disabled" "result=disabled" "$out"
assert_contains "slice 4: the ledger has a lockdown row" '"event": "lockdown"' "$(ledger)"
assert_contains "slice 4: the lockdown row names the denied id" "\"denied\": [\"$id\"]" "$(ledger)"
assert_contains "slice 4: the pending request has its own deny row" '"event": "deny"' "$(ledger)"
assert_eq "slice 4: nothing ran" "0" "$(runs)"
new_root lockdown-slots
a=$(rid "$(reqs 0 S1)"); b=$(rid "$(reqs 1 S2)"); c=$(rid "$(breq 2 telegram-op "$(code 2)")")
out=$(ld 3)
assert_contains "RED slice 2: lockdown names every pending request it denied" "denied=$a,$b,$c" "$out"
for x in "$a" "$b" "$c"; do assert_contains "slice 2: lockdown denied $x" "result=denied id=$x" "$(h 4 status "$x")"; done
assert_contains "slice 2: the lockdown row names all three ids" "\"denied\": [\"$a\", \"$b\", \"$c\"]" "$(ledger)"
assert_eq "slice 2: each slot has its own deny row" "3" "$(ledger | grep -c '"event": "deny"')"

echo "== lockdown needs the nonce root sends =="
notices() { tg_by notice | grep -c '/sendMessage' || true; }
new_root lockdown-nonce
out=$(req 0); id=$(rid "$out")
out=$(h 1 lockdown --from "$OP" --chat "$OP")
assert_contains "a bare lockdown only sends a nonce" "result=lockdown-nonce-sent" "$out"
assert_eq "a bare lockdown leaves the station on" "True -" "$(enabled_of)"
assert_contains "a bare lockdown leaves the request pending" "result=pending" "$(h 2 status "$id")"
LN=$(lockdown_nonce)
if [[ $LN =~ ^[0-9A-HJKMNP-TV-Z]{8}$ ]]; then pass "the notice bot sends an 8-character lockdown nonce"; else fail "the notice bot sends an 8-character lockdown nonce" "$LN"; fi
assert_absent "the caller's output never holds the lockdown nonce" "$LN" "$out"
out=$(h 3 lockdown --with-nonce --from "$OP" --chat "$OP" </dev/null)
assert_contains "a same-uid caller with --from and --chat equal to operator_id but no nonce cannot lock down" "result=bad-nonce" "$out"
out=$(printf 'ZZZZZZZZ\n' | h 4 lockdown --with-nonce --from "$OP" --chat "$OP")
assert_contains "a guessed lockdown nonce is refused" "result=bad-nonce" "$out"
assert_eq "a refused lockdown leaves the station on" "True -" "$(enabled_of)"
assert_contains "a refused lockdown leaves the request pending" "result=pending" "$(h 5 status "$id")"
before=$(notices)
assert_contains "a bare call while a nonce is live answers as sent" "result=lockdown-nonce-sent" "$(h 6 lockdown --from "$OP" --chat "$OP")"
assert_eq "a bare call while a nonce is live sends no second notice" "$before" "$(notices)"
out=$(printf '%s\n' "$LN" | tr '[:upper:]' '[:lower:]' | h 7 lockdown --with-nonce --from "$OP" --chat "$OP")
assert_contains "the nonce root sent (any case) locks down" "result=locked denied=$id" "$out"
assert_eq "the station reads enabled false" "False -" "$(enabled_of)"
assert_absent "the ledger never holds the lockdown nonce" "$LN" "$(ledger)"
assert_contains "a lockdown nonce works once" "result=bad-nonce" "$(printf '%s\n' "$LN" | h 8 lockdown --with-nonce --from "$OP" --chat "$OP")"
new_root lockdown-expiry
h 0 lockdown --from "$OP" --chat "$OP" >/dev/null; LN=$(lockdown_nonce)
assert_contains "a lockdown nonce dies after 2 minutes" "result=bad-nonce" "$(printf '%s\n' "$LN" | h 121 lockdown --with-nonce --from "$OP" --chat "$OP")"
h 122 lockdown --from "$OP" --chat "$OP" >/dev/null
if [ "$(lockdown_nonce)" != "$LN" ]; then pass "a bare call after expiry sends a fresh nonce"; else fail "a bare call after expiry sends a fresh nonce"; fi
new_root lockdown-nobot
rm -f "$R/etc/himmel/afk-sudo/notice-bot.env"
assert_contains "with no notice bot a bare lockdown says so" "result=no-notice-bot" "$(h 0 lockdown --from "$OP" --chat "$OP")"
assert_eq "with no notice bot the station stays on" "True -" "$(enabled_of)"

echo "== slice 4: lockdown with nothing pending, and on an already-off station =="
new_root lockdown-idle
out=$(ld 0)
assert_contains "slice 4: an idle station locks down" "result=locked" "$out"
assert_eq "slice 4: an idle station reads enabled false" "False -" "$(enabled_of)"
out=$(ld 1)
assert_contains "slice 4: a second lockdown is still locked" "result=locked" "$out"
new_root lockdown-off false
out=$(ld 0)
assert_contains "slice 4: an already-off station answers locked" "result=locked" "$out"

echo "== slice 4: concurrent lockdowns do not share a temporary file =="
new_root lockdown-race
printf 'stale' > "$R/etc/himmel/afk-sudo.json.lockdown.tmp"
h 0 lockdown --from "$OP" --chat "$OP" >/dev/null; LN=$(lockdown_nonce)
for n in 1 2 3 4 5 6 7 8; do
    ( printf '%s\n' "$LN" | h 0 lockdown --with-nonce --from "$OP" --chat "$OP" > "$tmp/ld-race.$n" ) &
done
wait
RACE_OK=0
for n in 1 2 3 4 5 6 7 8; do grep -q '^result=locked' "$tmp/ld-race.$n" && RACE_OK=$((RACE_OK+1)); done
assert_eq "of eight parallel lockdowns with the one nonce, exactly one locks" "1" "$RACE_OK"
assert_eq "slice 4: the config reads enabled false after the race" "False -" "$(enabled_of)"
assert_eq "slice 4: a file at the old fixed temp name is left alone" "stale" "$(cat "$R/etc/himmel/afk-sudo.json.lockdown.tmp")"
assert_eq "slice 4: no temporary file of the lockdown is left behind" "1" "$(find "$R/etc/himmel" -maxdepth 1 -name '*tmp*' | wc -l | tr -d ' ')"

echo "== slice 4: the pending request is read and denied under one broker lock, and the rename is synced =="
new_root lockdown-lock
req 0 > /dev/null
# shellcheck disable=SC2016 # python source, not shell
LOCKPROBE='import os, stat, sys
sys.path.insert(0, sys.argv[1])
import afk_sudo as s
locks, dirsyncs, real_lock, real_fsync = [0], [0], s.ab.Broker._locked, os.fsync
def counted(self):
    locks[0] += 1
    return real_lock(self)
def synced(fd):
    if stat.S_ISDIR(os.fstat(fd).st_mode):
        dirsyncs[0] += 1
    return real_fsync(fd)
s.ab.Broker._locked = counted
s.os.fsync = synced
rc = s.main(["lockdown", "--with-nonce", "--from", sys.argv[2], "--chat", sys.argv[2]])
print(f"locks={locks[0]} dirsyncs={dirsyncs[0]} rc={rc}")'
h 1 lockdown --from "$OP" --chat "$OP" >/dev/null
out=$(lockdown_nonce | AFK_SUDO_ROOT="$R" AFK_SUDO_NOW=$((T0 + 1)) python3 -I -c "$LOCKPROBE" "$LIB" "$OP" 2>&1 | tail -n 1)
assert_eq "slice 4: lockdown takes the broker lock once to spend the nonce and once for the read and the deny, and syncs the config directory" "locks=2 dirsyncs=1 rc=0" "$out"

echo "== slice 4: lockdown can only narrow =="
new_root lockdown-sender
out=$(req 0); id=$(rid "$out")
out=$(h 1 lockdown --from 999 --chat 999)
assert_contains "slice 4: another sender's lockdown is refused" "result=not-operator" "$out"
out=$(h 1 lockdown --from "$OP" --chat 999)
assert_contains "slice 4: a lockdown from another chat is refused" "result=not-operator" "$out"
assert_eq "slice 4: a refused lockdown leaves the station on" "True -" "$(enabled_of)"
assert_contains "slice 4: a refused lockdown leaves the request pending" "result=pending" "$(h 2 status "$id")"
for extra in "--enable" "--enabled=true" "--mode=all" "--all" "true"; do
    # shellcheck disable=SC2086
    out=$(h 3 lockdown --from "$OP" --chat "$OP" $extra); rc=$?
    assert_absent "slice 4: lockdown $extra does not lock or change anything" "result=locked" "$out"
    assert_eq "slice 4: lockdown $extra leaves the station on" "True -" "$(enabled_of)"
done
new_root lockdown-off2 false
out=$(h 0 lockdown --enable --from "$OP" --chat "$OP")
assert_absent "slice 4: lockdown --enable never turns a station on" "result=locked" "$out"
assert_eq "slice 4: an off station stays off after lockdown --enable" "False -" "$(enabled_of)"
new_root lockdown-all
python3 -I -c 'import json, sys; p = sys.argv[1] + "/etc/himmel/afk-sudo.json"; c = json.load(open(p)); c["mode"] = "all"; json.dump(c, open(p, "w"))' "$R"
out=$(ld 0)
assert_eq "slice 4: lockdown leaves the mode alone and only switches the station off" "False all" "$(enabled_of)"

echo "== every approve, deny, refusal and run row says who approved and how =="
lrows() { python3 -I -c 'import json, sys
for l in open(sys.argv[1] + "/var/log/himmel/afk-sudo.jsonl"):
    r = json.loads(l)
    if r.get("id") == sys.argv[2]:
        print(r["event"], r["result"], r.get("via", "-"), r.get("approver", "-"))' "$R" "$1"; }
approve_via() { printf '%s %s\n' "$(state_nonce "$2")" "$5" | AFK_SUDO_RUN=1 AFK_SUDO_ROOT="$R" AFK_SUDO_NOW=$((T0 + $1)) python3 -I "$HELPER" approve "$2" --from "${6:-$OP}" --chat "${6:-$OP}" --via "$3" --approver "$4" 2>&1; }
new_root via5; cfg "$ALL" true
out=$(hr 0 run-request --session S1 --ticket ACME-8067 --blocked-by classifier -- true </dev/null); id=$(rid "$out")
held_nonce=$(state_nonce "$id")
out=$(approve_via 3 "$id" ssh alice "$(code 3)")
assert_contains "RED 5a: an SSH approve runs the request" "result=ran" "$out"
rows=$(lrows "$id")
assert_contains "RED 5a: the approval row says ssh and who" "code-check approved ssh alice" "$rows"
assert_contains "RED 5a: the run row says ssh and who" "run ran ssh alice" "$rows"
assert_contains "the request row still holds what the session said blocked it" '"blocked_by": "classifier"' "$(ledger)"
assert_absent "the ledger never holds the code" "$(code 3)" "$(ledger)"
assert_eq "the nonce root held was a real 4-character one" "4" "${#held_nonce}"
assert_absent "the ledger never holds the nonce" "\"$held_nonce\"" "$(ledger)"
new_root via5tg; cfg "$ALL" true
id=$(rid "$(rr 0 -- true)"); out=$(AFK_SUDO_RUN=1 approve 3 "$id" "$(code 3)")
assert_contains "the Telegram path passes neither flag and still runs" "result=ran" "$out"
rows=$(lrows "$id")
assert_contains "a Telegram approve defaults to via telegram and the sender" "code-check approved telegram $OP" "$rows"
assert_contains "a Telegram run row defaults the same way" "run ran telegram $OP" "$rows"
new_root via5deny; cfg "$ALL" true
id=$(rid "$(rr 0 -- true)")
out=$(dn 1 "$id" --via ssh --approver alice)
assert_contains "an SSH deny denies" "result=denied" "$out"
assert_contains "RED 5b: the deny row says ssh and who" "deny denied ssh alice" "$(lrows "$id")"
id=$(rid "$(rr 2 -- true)"); dn 3 "$id" >/dev/null
assert_contains "a Telegram deny defaults to via telegram" "deny denied telegram $OP" "$(lrows "$id")"
id=$(rid "$(rr 4 -- true)")
out=$(h 5 deny "$id" --from 99 --chat 99 --via ssh --approver mallory)
assert_contains "a deny from a non-operator is refused" "result=not-operator" "$out"
assert_contains "RED 5c: the not-operator refusal row says ssh and who" "code-check not-operator ssh mallory" "$(lrows "$id")"
out=$(h 6 deny zzzzzzzz --from "$OP" --chat "$OP" --via ssh --approver alice)
assert_contains "a deny for an unknown id finds nothing" "result=no-pending" "$out"
assert_contains "RED 5c: the no-pending deny row says ssh and who" "deny no-pending ssh alice" "$(lrows zzzzzzzz)"

echo "== slice 5: each refusal of an SSH approve carries via and approver =="
new_root via5ref; cfg "$ALL" true
id=$(rid "$(rr 0 -- true)")
assert_contains "a non-operator SSH approve is refused" "result=not-operator" "$(approve_via 3 "$id" ssh mallory "$(code 3)" 99)"
assert_contains "RED 5d: not-operator row" "code-check not-operator ssh mallory" "$(lrows "$id")"
assert_contains "a wrong code is refused" "result=wrong-code" "$(approve_via 4 "$id" ssh alice 000000)"
assert_contains "RED 5d: wrong-code row" "code-check wrong-code ssh alice" "$(lrows "$id")"
id=$(rid "$(rr 40 -- true)"); c=$(code 43)
out=$(printf '%s %s\n' "$(other_nonce "$(state_nonce "$id")")" "$c" | AFK_SUDO_RUN=1 AFK_SUDO_ROOT="$R" AFK_SUDO_NOW=$((T0 + 43)) python3 -I "$HELPER" approve "$id" --from "$OP" --chat "$OP" --via ssh --approver alice 2>&1)
assert_contains "a wrong nonce is refused" "result=bad-nonce" "$out"
assert_contains "RED 5d: bad-nonce row" "code-check bad-nonce ssh alice" "$(lrows "$id")"
dn 44 "$id" >/dev/null
id=$(rid "$(rr 80 -- true)")
assert_contains "the spent code is a replay" "result=replay" "$(approve_via 81 "$id" ssh alice "$c")"
assert_contains "RED 5d: replay row" "code-check replay ssh alice" "$(lrows "$id")"
dn 82 "$id" >/dev/null
id=$(rid "$(rr 120 -- true)")
assert_contains "an approve after the window is expired" "result=expired" "$(approve_via 1100 "$id" ssh alice "$(code 1100)")"
assert_contains "RED 5d: expired row" "code-check expired ssh alice" "$(lrows "$id")"
assert_contains "an approve of an unknown id finds nothing" "result=no-pending" "$(approve_via 1200 zzzzzzzz ssh alice "$(code 1200)")"
assert_contains "RED 5d: no-pending row" "code-check no-pending ssh alice" "$(lrows zzzzzzzz)"
new_root via5lock; cfg "$ALL" true
for k in 1 2 3; do
    id=$(rid "$(rr $((k * 40)) -- true)"); approve_via $((k * 40 + 1)) "$id" ssh alice 000000 >/dev/null
done
assert_contains "three wrong codes lock" "result=locked" "$(approve_via 150 zzzzzzzz ssh alice "$(code 150)")"
assert_contains "RED 5d: the lockout refusal row says ssh and who" "code-check locked ssh alice" "$(lrows zzzzzzzz)"

echo "== slice 5: the hard limits hold over SSH =="
new_root via5hard; cfg "$ALL" true
printf '#!/bin/sh\necho x >> "%s/once.log"\n' "$R" > "$R/bin/once"; chmod 0755 "$R/bin/once"
id=$(rid "$(rr 0 -- "$R/bin/once")")
approve_via 3 "$id" ssh alice "$(code 3)" >/dev/null
assert_contains "a second approve of the same id is refused" "result=no-pending" "$(approve_via 40 "$id" ssh alice "$(code 40)")"
assert_eq "the call re-ran exactly once" "1" "$(wc -l < "$R/once.log" | tr -d ' ')"
new_root via5edit; cfg "$ALL" true
id=$(rid "$(rr 0 -- true)")
python3 -I "$tmp/edit-record.py" "$R/var/lib/himmel/afk-sudo/records/$id.json" "$R/pwned"
assert_contains "RED 5e: an SSH approve of a changed record is refused" "result=hash-mismatch" "$(approve_via 3 "$id" ssh alice "$(code 3)")"
assert_contains "RED 5e: the hash-mismatch row says ssh and who" "run hash-mismatch ssh alice" "$(lrows "$id")"
if [ ! -e "$R/pwned" ]; then pass "the changed command did not run"; else fail "the changed command ran"; fi
new_root via5none; cfg "$ALL" true
printf '#!/bin/sh\necho x >> "%s/never.log"\n' "$R" > "$R/bin/never"; chmod 0755 "$R/bin/never"
id=$(rid "$(rr 0 -- "$R/bin/never")")
assert_contains "RED 5f: nobody approves, the request expires" "result=expired" "$(h 1000 status "$id")"
assert_contains "RED 5f: the expiry is in the ledger" "expire expired" "$(lrows "$id")"
if [ ! -e "$R/never.log" ]; then pass "RED 5f: no approval means the deny stands, nothing ran"; else fail "RED 5f: an unapproved request ran"; fi
new_root via5hook; cfg "$ALL" true
id=$(rid "$(hr 0 run-request --session S1 --ticket T --blocked-by hook:block-edit-on-main -- true </dev/null)")
assert_contains "RED 5g: a guard refusal is approvable over SSH" "result=ran" "$(approve_via 3 "$id" ssh alice "$(code 3)")"
assert_contains "RED 5g: its approval row says ssh and who" "code-check approved ssh alice" "$(lrows "$id")"
assert_contains "RED 5g: a floor-violating guard-refused request is still refused" "rule=disk-wipe" "$(hr 40 run-request --session S1 --ticket T --blocked-by hook:block-edit-on-main -- bash -c 'mkfs.ext4 /dev/vdb' </dev/null)"
new_root via5bad; cfg "$ALL" true
id=$(rid "$(rr 0 -- true)"); before=$(ledger | wc -l | tr -d ' ')
assert_contains "RED 5h: an unknown via is refused" "result=bad-via" "$(approve_via 3 "$id" carrier-pigeon alice "$(code 3)")"
assert_eq "RED 5h: an unknown via writes no row and reads no state" "$before" "$(ledger | wc -l | tr -d ' ')"
assert_contains "the request stays pending after a bad via" "result=pending" "$(h 4 status "$id")"
assert_contains "an unknown via on deny is refused too" "result=bad-via" "$(dn 5 "$id" --via carrier-pigeon)"
assert_contains "the request still stays pending" "result=pending" "$(h 6 status "$id")"
new_root via5lockdown; cfg "$ALL" true
id=$(rid "$(rr 0 -- true)")
ld 1 >/dev/null
assert_contains "RED 5i: a lockdown deny row says via telegram and the sender" "deny denied telegram $OP" "$(lrows "$id")"
new_root via5off; cfg "$ALL" false
assert_contains "the feature is off by default: nothing to approve" "result=run-disabled" "$(rr 0 -- true)"
new_root via5off2 false
assert_contains "RED 5j: an SSH approve on a disabled station finds nothing to approve" "result=disabled" "$(approve_via 2 aaaaaaaa ssh alice 123456)"

echo "== slice 1a: install.sh ships the floor and the new config keys =="
INSTALL="$LIB/install.sh"
# shellcheck disable=SC2016 # the install.sh text is matched literally, $LIBEXEC included
assert_contains "install.sh installs never_remote.py" 'never_remote.py" "$LIBEXEC/never_remote.py"' "$(cat "$INSTALL")"
# shellcheck disable=SC2016 # matched literally, as above
assert_contains "install.sh removes never_remote.py on uninstall" 'rm -f "$SUDOERS" "$LIBEXEC/afk-sudo" "$LIBEXEC/approval_broker.py" "$LIBEXEC/never_remote.py"' "$(cat "$INSTALL")"
assert_contains "the default config ships mode allowlist" '"mode": "allowlist"' "$(cat "$INSTALL" "$LIB/afk-sudo.json.template")"
assert_contains "the default config ships the run block off" '"run": {"enabled": false' "$(cat "$INSTALL" "$LIB/afk-sudo.json.template")"
assert_contains "the default config ships the grant block off" '"grant": {"enabled": false' "$(cat "$INSTALL" "$LIB/afk-sudo.json.template")"
assert_contains "install.sh creates the root-owned grant marker directory" '-m 0755 /var/lib/himmel/afk-grants' "$(cat "$INSTALL")"
# shellcheck disable=SC2016 # matched literally, as above
assert_contains "slice 1b: install.sh creates a root 0600 notice-bot.env from its template" 'install -o root -g "$ROOT_GROUP" -m 0600 "$src/notice-bot.env.template" "$f"' "$(cat "$INSTALL")"
assert_contains "slice 1b: install.sh says runs stay refused while notice-bot.env holds no token" "run requests are refused until it holds one" "$(cat "$INSTALL")"

echo "== install.sh prints hints that work on this platform =="
INSTALL="$LIB/install.sh"
STUBS="$tmp/stubs"; mkdir -p "$STUBS/linux" "$STUBS/mac" "$STUBS/linux-nano" "$STUBS/linux-micro" "$STUBS/linux-vi"
printf '#!/bin/sh\necho Linux\n' > "$STUBS/linux/uname"; printf '#!/bin/sh\necho Darwin\n' > "$STUBS/mac/uname"
for d in linux-nano linux-micro linux-vi; do cp "$STUBS/linux/uname" "$STUBS/$d/uname"; done
printf '#!/bin/sh\n' > "$STUBS/linux-nano/nano"; printf '#!/bin/sh\n' > "$STUBS/linux-micro/micro"; printf '#!/bin/sh\n' > "$STUBS/linux-vi/vi"
chmod +x "$STUBS"/*/*
printf 'NAME="CachyOS Linux"\nID=cachyos\nID_LIKE=arch\n' > "$tmp/os-arch"
printf 'NAME="Ubuntu"\nID=ubuntu\nID_LIKE=debian\n' > "$tmp/os-ubuntu"
printf 'NAME="Debian GNU/Linux"\nID=debian\n' > "$tmp/os-debian"
# shellcheck disable=SC2123,SC2030,SC2031,SC1090
hint() { local osr=$1 stubs=$2; shift 2; ( PATH="$STUBS/$stubs"; export AFK_OS_RELEASE="$osr"; unset SUDO_EDITOR VISUAL EDITOR; source "$INSTALL" && "$@" ); }
assert_contains "arch (CachyOS) installs with pacman" "sudo pacman -S nano qrencode" "$(hint "$tmp/os-arch" linux pkg_hint nano qrencode)"
assert_contains "ubuntu installs with apt" "sudo apt install nano qrencode" "$(hint "$tmp/os-ubuntu" linux pkg_hint nano qrencode)"
assert_contains "debian installs with apt" "sudo apt install nano" "$(hint "$tmp/os-debian" linux pkg_hint nano)"
assert_contains "macOS installs with brew" "brew install nano qrencode" "$(hint "$tmp/os-arch" mac pkg_hint nano qrencode)"
assert_contains "with no editor and no nano/vim/micro the hint names SUDO_EDITOR and the package" "SUDO_EDITOR=nano sudoedit /etc/himmel/afk-sudo.json" "$(hint "$tmp/os-arch" linux enable_cmd)"
assert_contains "the no-editor hint says how to install one on arch" "sudo pacman -S nano" "$(hint "$tmp/os-arch" linux enable_cmd)"
assert_contains "with only micro installed SUDO_EDITOR picks micro" "SUDO_EDITOR=micro sudoedit" "$(hint "$tmp/os-arch" linux-micro enable_cmd)"
assert_contains "with nano installed SUDO_EDITOR picks nano" "SUDO_EDITOR=nano sudoedit" "$(hint "$tmp/os-arch" linux-nano enable_cmd)"
out=$(hint "$tmp/os-arch" linux-vi enable_cmd)
assert_absent "with vi present no SUDO_EDITOR override is printed" "SUDO_EDITOR" "$out"
assert_contains "with vi present plain sudoedit is printed" "sudoedit /etc/himmel/afk-sudo.json" "$out"
# shellcheck disable=SC2123,SC2030,SC2031,SC1090
out=$( ( PATH="$STUBS/linux"; export AFK_OS_RELEASE="$tmp/os-arch"; export EDITOR=nano; unset SUDO_EDITOR VISUAL; source "$INSTALL" && enable_cmd ) )
assert_absent "a set EDITOR keeps plain sudoedit" "SUDO_EDITOR" "$out"
assert_contains "a missing qrencode prints its install hint" "sudo pacman -S qrencode" "$(hint "$tmp/os-arch" linux qr_hint)"
printf '#!/bin/sh\n' > "$STUBS/linux-nano/qrencode"; chmod +x "$STUBS/linux-nano/qrencode"
assert_absent "a present qrencode prints nothing" "pacman" "$(hint "$tmp/os-arch" linux-nano qr_hint)"

echo "== a failed notice leaves its reason in the ledger, never a secret =="
notice_row() { ledger | grep '"event": "notice"' | tail -1; }
new_root reasonmsg; cfg "$ALL" true
: > "$tmp/tg-fail"
out=$(rr 0 -- true)
rm -f "$tmp/tg-fail"
assert_contains "RED 9507: the notice-failed row names the failing call and the API error class" '"reason": "sendMessage:api-4xx"' "$(notice_row)"
assert_absent "the reason row holds no token" "$NTOK" "$(ledger)"
assert_absent "the reason row holds no API URL" "api.telegram.org" "$(ledger)"
assert_absent "the reason row holds no API description" "Unauthorized" "$(ledger)"
new_root reasondoc; cfg "$ALL" true
printf 'sendDocument' > "$tmp/tg-fail"
out=$(rr 0 -- printf '%s\n' $(seq 30))
rm -f "$tmp/tg-fail"
assert_contains "RED 9507: a failed attachment names sendDocument" '"reason": "sendDocument:api-4xx"' "$(notice_row)"
new_root reasoncurl; cfg "$ALL" true
out=$(AFK_SUDO_CURL=/nonexistent/curl rr 0 -- true)
assert_contains "RED 9507: a curl that cannot start names its error kind" '"reason": "sendMessage:curl-os-error"' "$(notice_row)"
assert_absent "the curl error row holds no token" "$NTOK" "$(ledger)"
new_root reasonsudo; cfg "$ALL" true
: > "$tmp/tg-fail"
out=$(req 0)
rm -f "$tmp/tg-fail"
assert_contains "RED 9507: a failed sudo-kind notice is ledgered with the same reason" '"reason": "sendMessage:api-4xx"' "$(notice_row)"

echo "== every delivered notice leaves a sent row with its receipt =="
new_root sentrun; cfg "$ALL" true
out=$(rr 0 -- true)
assert_contains "RED 9691: a delivered run notice writes a sent row" '"result": "sent"' "$(notice_row)"
assert_contains "RED 9691: the run sent row carries the message_id" '"message_id": 10' "$(notice_row)"
new_root sentsudo; cfg "$ALL" true
out=$(req 0)
assert_contains "RED 9691: a delivered sudo notice writes a sent row" '"result": "sent"' "$(notice_row)"
new_root sentdoc; cfg "$ALL" true
out=$(rr 0 -- printf '%s\n' $(seq 30))
assert_eq "a cut notice sends the attachment then the message" "2" "$(find "$TG" -name '*.json' | wc -l | tr -d ' ')"
assert_contains "RED 9691: the receipt is the facts message's id, sent after the attachment" '"message_id": 101' "$(notice_row)"

echo "== install.sh writes both files from templates and adds new keys to an old config =="
INSTALL="$LIB/install.sh"
CFG_TPL="$LIB/afk-sudo.json.template"; ENV_TPL="$LIB/notice-bot.env.template"
AFK_OWNER_UID=$(id -u)
export AFK_OWNER_UID
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
mkdir -p "$tmp/installstub"
# shellcheck disable=SC2016 # the stub's shell source, written out literally
printf '#!/bin/sh\nn=$#\nwhile [ "$n" -gt 0 ]; do\n  case "$1" in -o|-g) shift 2; n=$((n-2)) ;; *) set -- "$@" "$1"; shift; n=$((n-1)) ;; esac\ndone\nexec %s "$@"\n' "$(command -v install)" > "$tmp/installstub/install"
chmod 0755 "$tmp/installstub/install"
# shellcheck disable=SC2030,SC2031,SC1090
inst() { ( PATH="$tmp/installstub:$PATH"; source "$INSTALL" && "$@" ); }
assert_eq "RED 9507: the config template exists beside install.sh" "yes" "$([ -f "$CFG_TPL" ] && echo yes || echo no)"
assert_eq "RED 9507: the notice-bot.env template exists beside install.sh" "yes" "$([ -f "$ENV_TPL" ] && echo yes || echo no)"
FRESH="$tmp/fresh-etc"; mkdir -p "$FRESH"
out=$(inst install_config "$LIB" "$FRESH/afk-sudo.json" 2>&1)
assert_eq "RED 9507: a fresh install writes the config from the template (mode 0644)" "644" "$(mode_of "$FRESH/afk-sudo.json")"
assert_eq "RED 9507: the fresh config is disabled, allowlist, every kind off" "False False False False allowlist" \
    "$(python3 -I -c 'import json, sys; c = json.load(open(sys.argv[1])); print(c["enabled"], c["run"]["enabled"], c["grant"]["enabled"], c["ops"]["enabled"], c["mode"])' "$FRESH/afk-sudo.json" 2>&1)"
out=$(inst install_notice_env "$LIB" "$FRESH/notice-bot.env" 2>&1)
assert_eq "RED 9507: a fresh install writes notice-bot.env at mode 0600" "600" "$(mode_of "$FRESH/notice-bot.env")"
assert_eq "RED 9507: the fresh notice-bot.env holds the TELEGRAM_BOT_TOKEN= placeholder and no value" "TELEGRAM_BOT_TOKEN=" \
    "$(grep -v '^#' "$FRESH/notice-bot.env" 2>/dev/null | grep -v '^$')"
printf 'TELEGRAM_BOT_TOKEN=%s\n' "$NTOK" > "$FRESH/notice-bot.env"
out=$(inst install_notice_env "$LIB" "$FRESH/notice-bot.env" 2>&1)
assert_contains "an existing notice-bot.env is never rewritten" "TELEGRAM_BOT_TOKEN=$NTOK" "$(cat "$FRESH/notice-bot.env")"
OLD="$tmp/old-etc"; mkdir -p "$OLD"
python3 -I -c 'import json, sys; c = json.load(open(sys.argv[1])); c["helper_update"].update(enabled=True, checkout="/c", lint_sha256="old"); print(json.dumps(c))' "$LIB/afk-sudo.json.template" > "$OLD/pin.json"
out=$(AFK_OWNER_UID=$(id -u) inst install_config "$LIB" "$OLD/pin.json" 2>&1)
assert_eq "RED $KP-13263: an install takes the stored brief-lint pin out and keeps its neighbours" "True /c False" \
    "$(python3 -I -c 'import json, sys; h = json.load(open(sys.argv[1]))["helper_update"]; print(h["enabled"], h["checkout"], "lint_sha256" in h)' "$OLD/pin.json" 2>&1)"
printf '{"enabled": true, "operator_id": 4242, "operator_user": "SECRETNAME", "mode": "all", "run": {"enabled": true, "ttl_s": 77}, "classes": {"c1": {"argv": ["/bin/true"]}}}\n' > "$OLD/afk-sudo.json"
chmod 0640 "$OLD/afk-sudo.json"
out=$(inst install_config "$LIB" "$OLD/afk-sudo.json" 2>&1)
assert_eq "RED 9507: an old config keeps its existing values" "True 4242 SECRETNAME all True 77 /bin/true" \
    "$(python3 -I -c 'import json, sys; c = json.load(open(sys.argv[1])); print(c["enabled"], c["operator_id"], c["operator_user"], c["mode"], c["run"]["enabled"], c["run"]["ttl_s"], c["classes"]["c1"]["argv"][0])' "$OLD/afk-sudo.json" 2>&1)"
assert_eq "RED 9507: an old config gains the missing keys, nested ones too" "900 300 False False [] 120 6" \
    "$(python3 -I -c 'import json, sys; c = json.load(open(sys.argv[1])); print(c["grant"]["ttl_s"] if "grant" in c else "-", c["run"].get("timeout_s", "-"), c["grant"]["enabled"], c["ops"]["enabled"], c["never_remote_extra"], c["window_s"], c["max_per_hour"])' "$OLD/afk-sudo.json" 2>&1)"
assert_eq "RED 9507: the old config keeps its mode" "640" "$(mode_of "$OLD/afk-sudo.json")"
assert_contains "RED 9507: the install names the added keys" "run.timeout_s" "$out"
assert_absent "the install output never shows a config value" "SECRETNAME" "$out"
before=$(cat "$OLD/afk-sudo.json")
out=$(inst install_config "$LIB" "$OLD/afk-sudo.json" 2>&1)
assert_eq "a second install over the merged config changes nothing" "$before" "$(cat "$OLD/afk-sudo.json")"
printf '{not json' > "$OLD/bad.json"
out=$(inst install_config "$LIB" "$OLD/bad.json" 2>&1); rc=$?
assert_eq "a config that is not JSON is refused and left as it was" "1 {not json" "$rc $(cat "$OLD/bad.json")"
SL="$tmp/sl-etc"; mkdir -p "$SL"
printf '{"enabled": true}\n' > "$SL/real.json"; chmod 0644 "$SL/real.json"; ln -s real.json "$SL/afk-sudo.json"
out=$(AFK_OWNER_UID=$(id -u) inst install_config "$LIB" "$SL/afk-sudo.json" 2>&1); rc=$?
assert_eq "RED 9507: a symlinked config is refused (rc 1)" "1" "$rc"
assert_eq "RED 9507: a refused symlinked config stays a link to an untouched target" "yes {\"enabled\": true}" "$([ -L "$SL/afk-sudo.json" ] && echo yes || echo no) $(cat "$SL/real.json")"
assert_contains "RED 9507: the symlink refusal says what is wrong" "not a regular file" "$out"
ln -s missing.json "$SL/dangling.json"
out=$(AFK_OWNER_UID=$(id -u) inst install_config "$LIB" "$SL/dangling.json" 2>&1); rc=$?
assert_eq "RED 9507: a dangling symlink is not written through" "1 no" "$rc $([ -e "$SL/missing.json" ] && echo yes || echo no)"
printf '{"enabled": true}\n' > "$SL/other.json"; chmod 0644 "$SL/other.json"
out=$(AFK_OWNER_UID=$(( $(id -u) + 1 )) inst install_config "$LIB" "$SL/other.json" 2>&1); rc=$?
assert_eq "RED 9507: a config not owned by the expected owner is refused and left as it was" "1 {\"enabled\": true}" "$rc $(cat "$SL/other.json")"
assert_contains "RED 9507: the owner refusal says so" "not owned by root" "$out"
chmod 0664 "$SL/other.json"
out=$(AFK_OWNER_UID=$(id -u) inst install_config "$LIB" "$SL/other.json" 2>&1); rc=$?
assert_eq "RED 9507: a group-writable config is refused and left as it was" "1 {\"enabled\": true}" "$rc $(cat "$SL/other.json")"
assert_contains "RED 9507: the writable refusal says so" "group- or world-writable" "$out"
gid_of() { stat -c %g "$1" 2>/dev/null || stat -f %g "$1"; }
othergid=""
for g in $(id -G); do if [ "$g" != "$(id -g)" ]; then othergid=$g; break; fi; done
if [ -n "$othergid" ]; then
    printf '{"enabled": true}\n' > "$SL/grp.json"; chmod 0644 "$SL/grp.json"; chgrp "$othergid" "$SL/grp.json"
    out=$(AFK_OWNER_UID=$(id -u) inst install_config "$LIB" "$SL/grp.json" 2>&1)
    assert_eq "RED 9507: a merge keeps the file's group (fails if the chown is removed)" "$othergid" "$(gid_of "$SL/grp.json")"
else
    echo "  SKIP  the test user has no second group, so the merge's group-keeping row cannot run"
fi
RACE="$tmp/race-etc"; mkdir -p "$RACE" "$tmp/pystub"
printf '{"enabled": true}\n' > "$RACE/afk-sudo.json"; chmod 0644 "$RACE/afk-sudo.json"
REALPY=$(command -v python3)
cat > "$tmp/pystub/python3" <<PYSTUB
#!$REALPY
import os, sys
args = sys.argv[1:]
src = args[2]
real_fsync, state = os.fsync, {"done": False}
def fsync(fd):
    real_fsync(fd)
    if not state["done"]:
        state["done"] = True
        with open(os.environ["STUB_CFG"], "w") as f:
            f.write('{"enabled": false, "lockdown": true}\n')
os.fsync = fsync
sys.argv = ["-c"] + args[3:]
exec(compile(src, "<install>", "exec"), {"__name__": "__main__"})
PYSTUB
chmod 0755 "$tmp/pystub/python3"
# shellcheck disable=SC2031 # PATH is set for this one call only
out=$(STUB_CFG="$RACE/afk-sudo.json" PATH="$tmp/pystub:$PATH" inst install_config "$LIB" "$RACE/afk-sudo.json" 2>&1); rc=$?
assert_eq "RED 9507: a config rewritten during the merge is refused (rc 1) and the rewrite is kept" '1 {"enabled": false, "lockdown": true}' "$rc $(cat "$RACE/afk-sudo.json")"
assert_contains "RED 9507: the changed-config refusal says so" "changed while it was being merged" "$out"
assert_eq "RED 9507: the changed-config refusal leaves no temp file" "afk-sudo.json" "$(ls -A "$RACE")"
BOM="$tmp/bom-etc"; mkdir -p "$BOM"
printf '\357\273\277{"enabled": true}\n' > "$BOM/afk-sudo.json"; chmod 0644 "$BOM/afk-sudo.json"
before=$(cat "$BOM/afk-sudo.json")
out=$(inst install_config "$LIB" "$BOM/afk-sudo.json" 2>&1); rc=$?
assert_eq "RED 9507: a config with a UTF-8 byte-order mark is refused as the helper refuses it, and left as it was" "1 $before" "$rc $(cat "$BOM/afk-sudo.json")"
# shellcheck disable=SC2123,SC2030,SC2031,SC1090
assert_contains "RED 9507: the notice-bot.env step names SUDO_EDITOR when no editor exists" "SUDO_EDITOR=nano sudoedit /etc/himmel/afk-sudo/notice-bot.env" \
    "$( ( PATH="$STUBS/linux"; export AFK_OS_RELEASE="$tmp/os-arch"; unset SUDO_EDITOR VISUAL EDITOR; source "$INSTALL" && notice_env_steps ) 2>&1 )"

echo "== install.sh's last line says what the installed config says =="
DONE="$tmp/done-etc"; mkdir -p "$DONE"
printf '{"enabled": true}\n' > "$DONE/on.json"
printf '{"enabled": false}\n' > "$DONE/off.json"
assert_eq "RED: an enabled config is reported as enabled, with no enable command" "installed for op; already enabled" "$(inst done_line op "$DONE/on.json" 2>&1)"
for cfg in "$DONE/off.json" "$CFG_TPL"; do
    out=$(inst done_line op "$cfg" 2>&1)
    assert_contains "a disabled config is reported as disabled (${cfg##*/})" "installed for op; still disabled. Enable: " "$out"
    assert_contains "and the enable command names it (${cfg##*/})" "sudoedit $cfg" "$out"
done
# shellcheck disable=SC2016 # the install.sh text is matched literally
assert_eq "the install ends with that line" 'done_line "$user" "$CONFIG"' "$(tail -n 1 "$INSTALL")"
WHOLE="$tmp/whole"; mkdir -p "$WHOLE/scripts/lib" "$WHOLE/root/etc/sudoers.d" "$WHOLE/bin"
cp -R "$LIB" "$WHOLE/scripts/lib/afk-sudo"; cp -R "$REPO_ROOT/scripts/station-ops" "$WHOLE/scripts/station-ops"
sed -e "s#/etc/himmel#$WHOLE/root&#g; s#/etc/sudoers\.d/himmel#$WHOLE/root&#g; s#/usr/local/libexec/himmel#$WHOLE/root&#g; s#/var/log/himmel#$WHOLE/root&#g; s#/var/lib/himmel#$WHOLE/root&#g" "$INSTALL" > "$WHOLE/scripts/lib/afk-sudo/install.sh"
printf '#!/bin/sh\necho 0\n' > "$WHOLE/bin/id"
for c in chown visudo; do printf '#!/bin/sh\nexit 0\n' > "$WHOLE/bin/$c"; done
cp "$tmp/installstub/install" "$STUBS/linux/uname" "$WHOLE/bin/"; chmod 0755 "$WHOLE/bin"/*
# shellcheck disable=SC2030,SC2031 # PATH is set for this one call only
whole() { PATH="$WHOLE/bin:$PATH" bash "$WHOLE/scripts/lib/afk-sudo/install.sh" --user op 2>&1 | tail -n 1; }
assert_contains "RED: a whole first install ends with still disabled" "installed for op; still disabled. Enable: " "$(whole)"
printf '{"enabled": true}\n' > "$WHOLE/root/etc/himmel/afk-sudo.json"
assert_eq "RED: a whole install over an enabled config ends with already enabled" "installed for op; already enabled" "$(whole)"

echo "== install.sh names each installed file older than this checkout =="
OPSRC="$REPO_ROOT/scripts/station-ops"
lay_out() {
    local lx=$1 f
    rm -rf "$lx"; mkdir -p "$lx/ops"
    cp "$LIB/afk_sudo.py" "$lx/afk-sudo"; cp "$LIB/approval_broker.py" "$LIB/never_remote.py" "$lx/"
    for f in "$OPSRC"/*.json; do cp "$f" "$lx/ops/"; cp "${f%.json}.sh" "$lx/ops/"; done
    python3 -I "$OPSRC/build-manifest.py" "$lx/ops" >/dev/null
}
LX="$tmp/libexec"
assert_eq "RED 9691: no installed helper means nothing is stale" "" "$(inst stale_files "$LIB" "$LX" 2>&1)"
lay_out "$LX"
assert_eq "RED 9691: an installed tree equal to the checkout is not stale" "" "$(inst stale_files "$LIB" "$LX" 2>&1)"
printf '\n# older\n' >> "$LX/afk-sudo"
assert_eq "RED 9691: an installed helper that differs is named" "$LX/afk-sudo" "$(inst stale_files "$LIB" "$LX" 2>&1)"
lay_out "$LX"
rm -f "$LX/ops/size-approval.json" "$LX/ops/size-approval.sh"
out=$(inst stale_files "$LIB" "$LX" 2>&1)
assert_contains "RED 9691: an op the checkout ships but the station lacks is named" "$LX/ops/size-approval.sh" "$out"
lay_out "$LX"
printf '{}\n' > "$LX/ops/retired-op.json"
assert_eq "RED 9691: an installed op the checkout no longer ships is named" "$LX/ops/retired-op.json" "$(inst stale_files "$LIB" "$LX" 2>&1)"
lay_out "$LX"
printf '\n' >> "$LX/never_remote.py"
assert_eq "RED 9691: an installed floor that differs is named" "$LX/never_remote.py" "$(inst stale_files "$LIB" "$LX" 2>&1)"

echo "== the request kind installs on macOS =="
INSTALL="$LIB/install.sh"
# shellcheck disable=SC2030,SC2031,SC1090,SC2123
root_group_on() { ( PATH="$STUBS/$1"; export AFK_OS_RELEASE="$tmp/os-arch"; source "$INSTALL" && echo "$ROOT_GROUP" ); }
assert_eq "RED 10430: on macOS gid 0's group is wheel" "wheel" "$(root_group_on mac)"
assert_eq "10430: on Linux the group stays root" "root" "$(root_group_on linux)"
# shellcheck disable=SC2016 # the patterns are literal text
assert_eq "RED 10430: no install site names the root group literally" "none" \
    "$(grep -nE -e '-g root([[:space:]]|$)' -e 'root:root' "$INSTALL" | head -n 1 | grep . || echo none)"
assert_eq "RED 10430: no install call takes /dev/null as its source (BSD install refuses it)" "none" \
    "$(grep -n '^[^#]*install .*/dev/null' "$INSTALL" | head -n 1 | grep . || echo none)"
mkdir -p "$tmp/py/bin" "$tmp/py/wbin" "$tmp/py/real"
chmod 755 "$tmp/py" "$tmp/py/bin" "$tmp/py/real"; chmod 775 "$tmp/py/wbin"
printf '#!/bin/sh\nexit 0\n' > "$tmp/py/bin/new"; printf '#!/bin/sh\nexit 1\n' > "$tmp/py/bin/old"; printf 'x\n' > "$tmp/py/bin/noexec"
chmod 755 "$tmp/py/bin/new" "$tmp/py/bin/old"; chmod 644 "$tmp/py/bin/noexec"
cp "$tmp/py/bin/new" "$tmp/py/wbin/new"; chmod 755 "$tmp/py/wbin/new"
cp "$tmp/py/bin/new" "$tmp/py/bin/filew"; chmod 757 "$tmp/py/bin/filew"
cp "$tmp/py/bin/new" "$tmp/py/real/new"; chmod 755 "$tmp/py/real/new"
ln -s ../real/new "$tmp/py/bin/viagood"
ln -s ../wbin/new "$tmp/py/bin/viabad"
ME=$(id -u); PY="$tmp/py"
trusted() { inst path_trusted "$@" >/dev/null 2>&1 && echo yes || echo no; }
assert_eq "RED 10430: a file and directories owned by the uid and not group- or world-writable are trusted" "yes" "$(trusted "$ME" "$PY" "$PY/bin/new")"
assert_eq "RED 10430: a group-writable directory on the path is not trusted" "no" "$(trusted "$ME" "$PY" "$PY/wbin/new")"
assert_eq "RED 10430: a world-writable file is not trusted" "no" "$(trusted "$ME" "$PY" "$PY/bin/filew")"
assert_eq "RED 10430: a link to a trusted file is trusted" "yes" "$(trusted "$ME" "$PY" "$PY/bin/viagood")"
assert_eq "RED 10430: a link into a writable directory is not trusted" "no" "$(trusted "$ME" "$PY" "$PY/bin/viabad")"
assert_eq "RED 10430: a file owned by someone else is not trusted" "no" "$(trusted "$((ME + 1))" "$PY" "$PY/bin/new")"
assert_eq "RED 10430: a missing file is not trusted" "no" "$(trusted "$ME" "$PY" "$PY/bin/missing")"
ln -s ../real/new "$PY/wbin/link"
REAL=$(cd -P "$PY/real" && pwd -P)/new
assert_eq "RED 10430: path_trusted prints the resolved path of a link" "$REAL" "$(inst path_trusted "$ME" "$PY" "$PY/bin/viagood" 2>/dev/null)"
assert_eq "RED 10430: pick_python returns the resolved file, never a link in a writable directory" "$REAL" "$(inst pick_python "$ME" "$PY" "$PY/wbin/link" 2>/dev/null)"
assert_eq "RED 10430: pick_python skips a missing, a non-executable, a too-old and an untrusted python" "$PY/bin/new" \
    "$(inst pick_python "$ME" "$PY" "$PY/bin/missing" "$PY/bin/noexec" "$PY/bin/old" "$PY/wbin/new" "$PY/bin/filew" "$PY/bin/new" 2>&1)"
assert_eq "RED 10430: pick_python never runs an untrusted candidate" "1" "$(inst pick_python "$ME" "$PY" "$PY/wbin/new" >/dev/null 2>&1; echo $?)"
assert_eq "RED 10430: pick_python fails when none qualifies" "1" "$(inst pick_python "$ME" "$PY" "$PY/bin/old" >/dev/null 2>&1; echo $?)"
inst install_helper "$LIB/afk_sudo.py" "$tmp/helper-out" /opt/homebrew/bin/python3 >/dev/null 2>&1
assert_eq "RED 10430: the installed helper's shebang names the chosen python" "#!/opt/homebrew/bin/python3 -I" "$(head -n 1 "$tmp/helper-out" 2>/dev/null)"
assert_eq "RED 10430: only the shebang line differs from the source" "" "$(diff <(tail -n +2 "$LIB/afk_sudo.py") <(tail -n +2 "$tmp/helper-out" 2>/dev/null) 2>&1)"
assert_eq "RED 10430: the installed helper is executable" "755" "$(mode_of "$tmp/helper-out" 2>/dev/null)"
assert_eq "RED 10430: a python path with a space is refused" "1" "$(inst install_helper "$LIB/afk_sudo.py" "$tmp/helper-bad" "/opt/my python/bin/python3" >/dev/null 2>&1; echo $?)"
inst install_helper "$LIB/afk_sudo.py" "$tmp/helper-plain" >/dev/null 2>&1
assert_eq "10430: with no python named the helper is copied as it is (Linux)" "" "$(cmp "$LIB/afk_sudo.py" "$tmp/helper-plain" 2>&1)"
inst create_ledger "$tmp/ledger-out" >/dev/null 2>&1
assert_eq "RED 10430: the ledger is created empty, mode 644, without /dev/null" "644 0" "$(mode_of "$tmp/ledger-out" 2>/dev/null) $(wc -c < "$tmp/ledger-out" 2>/dev/null | tr -d ' ')"
printf 'Defaults env_reset\n#includedir /etc/sudoers.d\n' > "$tmp/sudoers-ok"
printf 'Defaults env_reset\n@includedir /private/etc/sudoers.d\n' > "$tmp/sudoers-at"
printf 'Defaults env_reset\n# includedir /etc/sudoers.d\n' > "$tmp/sudoers-comment"
printf 'Defaults env_reset\n#includedir /etc/other.d\n' > "$tmp/sudoers-other"
assert_eq "RED 10430: #includedir /etc/sudoers.d passes the preflight" "0" "$(inst sudoers_includes_dropin "$tmp/sudoers-ok" >/dev/null 2>&1; echo $?)"
assert_eq "RED 10430: @includedir /private/etc/sudoers.d passes the preflight" "0" "$(inst sudoers_includes_dropin "$tmp/sudoers-at" >/dev/null 2>&1; echo $?)"
assert_eq "RED 10430: a commented include fails the preflight" "1" "$(inst sudoers_includes_dropin "$tmp/sudoers-comment" >/dev/null 2>&1; echo $?)"
assert_eq "RED 10430: another directory fails the preflight" "1" "$(inst sudoers_includes_dropin "$tmp/sudoers-other" >/dev/null 2>&1; echo $?)"
assert_eq "RED 10430: a missing sudoers file fails the preflight" "no" "$(inst sudoers_includes_dropin "$tmp/sudoers-none" >/dev/null 2>&1 && echo yes || echo no)"

echo "== run, grant and op requests refuse plainly on macOS =="
cat > "$tmp/darwin-shim.py" <<'DARWIN'
import os, sys
sys.path.insert(0, sys.argv[1])
import afk_sudo as s
sys.platform = "darwin"
if hasattr(os, "O_PATH"):
    del os.O_PATH
sys.exit(s.main(sys.argv[2:]))
DARWIN
new_root darwin; cfg "$ALL" true; DT="ACME-8067"
dh() { local off="$1"; shift; AFK_SUDO_ROOT="$R" AFK_SUDO_NOW=$((T0 + off)) AFK_SUDO_RUN=1 python3 -I "$tmp/darwin-shim.py" "$LIB" "$@" </dev/null 2>&1; echo "rc=$?"; }
UNSUP=$'result=unsupported-platform\nrc=5'
assert_eq "RED 10430: run-request answers unsupported-platform, no traceback" "$UNSUP" "$(dh 0 run-request --session S1 --ticket "$DT" --blocked-by prompt -- true)"
assert_eq "RED 10430: op-request answers unsupported-platform" "$UNSUP" "$(dh 0 op-request --session S1 --ticket "$DT" -- status)"
assert_eq "RED 10430: grant-request answers unsupported-platform" "$UNSUP" "$(dh 0 grant-request --session S1 --ticket "$DT" --cwd /work)"
assert_eq "RED 10430: grant-spend answers unsupported-platform" "$UNSUP" "$(dh 0 grant-spend --session S1 --sha256 "$(printf 'a%.0s' $(seq 64))" --cwd /work)"
out=$(dh 0 request --session S1 --ticket ACME-8066 --cwd /work -- systemctl restart himmel-test.service)
assert_contains "10430: the sudo request kind still files its request on macOS" "result=pending" "$out"
assert_absent "10430: and prints no traceback" "Traceback" "$out"

echo
echo "test summary: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
