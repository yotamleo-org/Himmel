#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
# Promise: the builder loop starts on its own slot and clone, sends exactly the allowed tree, ends at its limit, and never boots a real VM.
# Usage: bash scripts/vm/test-builder-vm-loop.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/vm/builder-vm-loop.sh"
ROOT="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp}"
mkdir -p "$ROOT" || exit 1
WORK="$(mktemp -d "$ROOT/bvl-test.XXXXXX")" || exit 1
BG_PIDS=""
cleanup() {
    local p
    for p in $BG_PIDS; do kill "$p" 2>/dev/null; done
    rm -rf "$WORK"
}
trap cleanup EXIT

umask 022
export HOME="$WORK/home"
mkdir -p "$HOME"
GUEST="$WORK/guest"
FAKE_VBOX_STATE="$WORK/vbox-state"
mkdir -p "$WORK/bin" "$GUEST" "$FAKE_VBOX_STATE"
cat > "$WORK/bin/lease" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$BVL_LOG"
case "$1" in
    take) exit "${BVL_TAKE_RC:-0}" ;;
    drop) [ ! -e "$BVL_GUEST/../dropfail" ] || exit 1
          exit "${BVL_DROP_RC:-0}" ;;
    port) [ -n "${BVL_PORT_EMPTY:-}" ] || echo 2222 ;;
esac
exit 0
STUB
cat > "$WORK/bin/gexec" <<'STUB'
#!/usr/bin/env bash
echo "gexec $1" >> "$BVL_LOG"
shift
[ "$1" = "--" ] && shift
cmd="$*"
cd "$BVL_GUEST" && HOME="$BVL_GUEST" bash -c "$cmd"
STUB
cat > "$WORK/bin/ssh" <<'STUB'
#!/usr/bin/env bash
while [ $# -gt 1 ]; do
    case "$1" in
        -i | -p | -o) shift 2 ;;
        *@*) break ;;
        *) shift ;;
    esac
done
target="$1"
shift
echo "ssh" >> "$BVL_LOG"
echo "sshuser ${target%@*}" >> "$BVL_LOG"
if [ -n "${BVL_SSH_FAIL:-}" ]; then [ -t 0 ] || cat > /dev/null; exit 255; fi
if [ -n "${BVL_RM_FAIL:-}" ]; then
    case "$1" in *'plan=$(cat)'*) cat > /dev/null; exit 1 ;; esac
fi
if [ -n "${BVL_CLEAN_FAIL:-}" ]; then
    case "$1" in "rm -rf "*) exit 1 ;; esac
fi
if [ -t 0 ]; then HOME="$BVL_GUEST" bash -c "$1"; else cat | HOME="$BVL_GUEST" bash -c "$1"; fi
rc=$?
if [ -n "${BVL_PLANT:-}" ]; then
    case "$1" in "tar -C"*) HOME="$BVL_GUEST" bash -c "set -- ${1#tar -C }; : > \"\$1/.env\"" ;; esac
fi
if [ -n "${BVL_TAR_FAIL:-}" ]; then
    case "$1" in "tar -C"*) exit 1 ;; esac
fi
exit "$rc"
STUB
cat > "$WORK/bin/VBoxManage" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
STATE="${FAKE_VBOX_STATE:?}"
echo "vbox $*" >> "${BVL_LOG:-/dev/null}"
reg_file="$STATE/registered.list"; touch "$reg_file"
state_file() { echo "$STATE/$1.state"; }
fwd_file() { echo "$STATE/$1.forwards"; }
snap_file() { echo "$STATE/$1.snapshots"; }
is_registered() { grep -qxF "$1" "$reg_file" 2>/dev/null; }
parent_of() { cat "$STATE/$1.parent" 2>/dev/null; }
case "${1:-}" in
    list)
        if [ "${2:-}" = "vms" ]; then
            while IFS= read -r name; do [ -n "$name" ] && printf '"%s" {%s-uuid}\n' "$name" "$name"; done < "$reg_file"
        fi ;;
    showvminfo)
        vm="$2"
        is_registered "$vm" || { echo "VBoxManage: error: Could not find a registered machine named '$vm'" >&2; exit 1; }
        printf 'VMState="%s"\n' "$(cat "$(state_file "$vm")" 2>/dev/null || echo poweroff)"
        printf '"SATA-0-0"="/vms/%s/now.vdi"\n"SATA-ImageUUID-0-0"="now:%s"\n' "$vm" "$vm"
        printf '"IDE-0-0"="/iso/seed.iso"\n"IDE-ImageUUID-0-0"="iso:seed"\n'
        ff="$(fwd_file "$vm")"
        if [ -f "$ff" ]; then
            i=0
            while IFS= read -r rule; do
                [ -n "$rule" ] || continue
                printf 'Forwarding(%d)="%s"\n' "$i" "$rule"
                i=$((i + 1))
            done < "$ff"
        fi ;;
    showmediuminfo)
        [ -z "${FAKE_MEDIUM_FAIL:-}" ] && [ "$2" = disk ] || { echo "VBoxManage: error: Could not open the medium" >&2; exit 1; }
        vm="${3#*:}"
        case "$3" in
            now:*) up="snap:$vm"; at="" ;;
            snap:*) up="$(parent_of "$vm")"; up="${up:+snap:$up}"; at=" [suite-ready-v4 (UUID: $vm-snap-uuid)]" ;;
            *) echo "VBoxManage: error: Could not find file for the medium '$3'" >&2; exit 1 ;;
        esac
        printf 'UUID:           %s\nParent UUID:    %s\nState:          created\n' "$3" "${up:-base}"
        [ "$vm" = "${FAKE_ORPHAN:-}" ] || printf 'In use by VMs:  %s (UUID: %s-uuid)%s\n' "$vm" "$vm" "$at"
        printf 'Child UUIDs:    child-uuid\n' ;;
    clonevm)
        source="$2"; shift 2; name=""; snap=""
        while [ $# -gt 0 ]; do
            case "$1" in --name) name="$2"; shift 2 ;; --snapshot) snap="$2"; shift 2 ;; *) shift ;; esac
        done
        is_registered "$source" || { echo "clonevm: source $source not registered" >&2; exit 1; }
        echo "$source" > "$STATE/$name.parent"
        echo "$name" >> "$reg_file"; echo poweroff > "$(state_file "$name")"; : > "$(fwd_file "$name")"; : > "$(snap_file "$name")"
        [ -n "$snap" ] && echo "$snap" >> "$(snap_file "$name")"
        echo "Machine has been successfully cloned as \"$name\"" ;;
    snapshot)
        vm="$2"; op="$3"; name="${4:-}"
        is_registered "$vm" || { echo "snapshot: $vm not registered" >&2; exit 1; }
        case "$op" in
            take) echo "$name" >> "$(snap_file "$vm")"; echo "Snapshot taken. UUID: $name-uuid" ;;
            restore) grep -qxF "$name" "$(snap_file "$vm")" 2>/dev/null || { echo "restore: '$name' not found on $vm" >&2; exit 1; }; echo "Restoring snapshot '$name'" ;;
            list)
                i=0
                while IFS= read -r sname; do
                    [ -n "$sname" ] || continue
                    if [ "$i" -eq 0 ]; then printf 'SnapshotName="%s"\n' "$sname"; else printf 'SnapshotName-%d="%s"\n' "$i" "$sname"; fi
                    i=$((i + 1))
                done < "$(snap_file "$vm")" ;;
        esac ;;
    startvm)
        vm="$2"
        is_registered "$vm" || { echo "startvm: $vm not registered" >&2; exit 1; }
        if [ -n "${FAKE_BOOT_WAIT:-}" ]; then
            : > "$STATE/booting.$vm"
            while [ ! -e "$FAKE_BOOT_WAIT" ]; do sleep 0.1; done
        fi
        echo running > "$(state_file "$vm")" ;;
    controlvm)
        vm="$2"; op="$3"
        is_registered "$vm" || { echo "controlvm: $vm not registered" >&2; exit 1; }
        case "$op" in acpipowerbutton | poweroff) echo poweroff > "$(state_file "$vm")" ;; esac ;;
    modifyvm)
        vm="$2"; shift 2
        if [ "${1:-}" = "--natpf1" ]; then
            shift; ff="$(fwd_file "$vm")"
            if [ "${1:-}" = "delete" ]; then
                grep -v "^${2}," "$ff" 2>/dev/null > "$ff.tmp" || true
                mv "$ff.tmp" "$ff" 2>/dev/null || : > "$ff"
            else
                echo "$1" >> "$ff"
            fi
        fi ;;
    *) echo "fake VBoxManage: unhandled command: $*" >&2; exit 1 ;;
esac
exit 0
STUB
cat > "$WORK/listener.py" <<'PY'
import socket, sys, threading

def serve(s):
    while True:
        c, _ = s.accept()
        c.sendall(b"SSH-2.0-fake\r\n")
        c.close()

base = 24000
while True:
    socks = []
    try:
        for p in range(base, base + 4):
            s = socket.socket()
            s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            s.bind(("127.0.0.1", p))
            s.listen(8)
            socks.append(s)
        break
    except OSError:
        for s in socks:
            s.close()
        base += 7
for s in socks:
    threading.Thread(target=serve, args=(s,), daemon=True).start()
print(base, flush=True)
threading.Event().wait()
PY
cat > "$WORK/sig.py" <<'PY'
import hashlib, os, sys

root = sys.argv[1]
skip = set(sys.argv[2:])
rows = []
for d, dirs, files in os.walk(root, followlinks=False):
    dirs[:] = [x for x in dirs if x != ".git"]
    names = list(files) + [x for x in dirs if os.path.islink(os.path.join(d, x))]
    for n in names:
        if n == ".git" and d == root:
            continue
        p = os.path.join(d, n)
        rel = os.path.relpath(p, root)
        if rel in skip:
            continue
        if os.path.islink(p):
            rows.append("L\t%s\t%s" % (rel, os.readlink(p)))
        else:
            h = hashlib.sha256(open(p, "rb").read()).hexdigest()
            rows.append("F\t%s\t%o\t%s" % (rel, os.stat(p).st_mode & 0o777, h))
print("\n".join(sorted(rows)))
PY
mkdir -p "$WORK/racebin"
cat > "$WORK/racebin/git" <<'STUB'
#!/bin/sh
"$BVL_REAL_GIT" "$@"
rc=$?
case " $* " in *" hash-object "*) [ -z "${BVL_RACE_FILE:-}" ] || printf '//example.invalid/:_authToken=raced\n' >> "$BVL_RACE_FILE" ;; esac
exit "$rc"
STUB
BVL_REAL_GIT="$(command -v git)"
export BVL_REAL_GIT
chmod +x "$WORK/bin/lease" "$WORK/bin/gexec" "$WORK/bin/ssh" "$WORK/bin/VBoxManage" "$WORK/racebin/git"
python3 -I "$WORK/listener.py" > "$WORK/listener.out" &
BG_PIDS="$BG_PIDS $!"
n=0
while [ ! -s "$WORK/listener.out" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
PORTBASE="$(head -n 1 "$WORK/listener.out")"

export BVL_LOG="$WORK/log" BVL_GUEST="$GUEST" HIMMEL_TMP_ROOT="$WORK/tmproot" FAKE_VBOX_STATE
printf '{"vm1": {"user": "himmel"}, "ubuntu_new": {"user": "clonehome"}}\n' > "$WORK/vms.json"
unset HIMMEL_BVL_GUEST_USER HIMMEL_VM_AR_GUEST_USER FAKE_BOOT_WAIT LIVE_VM
export HIMMEL_BVL_VMS_JSON="$WORK/vms.json"
export HIMMEL_BVL_LEASE="$WORK/bin/lease" HIMMEL_BVL_GUEST_EXEC="$WORK/bin/gexec"
export HIMMEL_BVL_SLOTS="$WORK/slots" HIMMEL_VM_LOCK_DIR="$WORK/locks" HIMMEL_VM_AR_BASE_PORT="$PORTBASE"
PYBIN="$(command -v python3)"
export VBOXMANAGE_PATH="$WORK/bin/VBoxManage" HIMMEL_VM_PYTHON="$PYBIN"
export HIMMEL_VM_AR_RAM_MB=1 HIMMEL_VM_AR_SSH_WAIT=30 HIMMEL_VM_BVL_MAX=2 HIMMEL_BVL_STOP_WAIT=2
export PATH="$WORK/bin:$PATH"
mkdir -p "$WORK/locks"
echo ubuntu_new > "$FAKE_VBOX_STATE/registered.list"
echo poweroff > "$FAKE_VBOX_STATE/ubuntu_new.state"
echo suite-ready-v4 > "$FAKE_VBOX_STATE/ubuntu_new.snapshots"
: > "$FAKE_VBOX_STATE/ubuntu_new.forwards"
: > "$BVL_LOG"

sleep 3000 &
HOLDER1=$!
sleep 3000 &
HOLDER2=$!
BG_PIDS="$BG_PIDS $HOLDER1 $HOLDER2"
export CLAUDE_PID="$HOLDER1"

FAILED=0
CASES=0
check() {
    local label="$1"; shift
    CASES=$((CASES + 1))
    if "$@"; then echo "PASS $label"; else echo "FAIL $label"; FAILED=$((FAILED + 1)); fi
}
count() { grep -c "^$1" "$BVL_LOG"; }
count_is() { [ "$(count "$1")" = "$2" ]; }
rc_is() { [ "$rc" -eq "$1" ]; }
has() { grep -q -- "$1" "$2"; }
missing() { [ ! -e "$1" ]; }
lineno() { grep -n "^$1" "$BVL_LOG" | head -n 1 | cut -d: -f1; }
loop() { bash "$SCRIPT" "$@"; }
SDIR="$HIMMEL_TMP_ROOT/builder-vm-loop"
SLOTD="$HIMMEL_BVL_SLOTS"
state_of() { sed -n "s/^  \"$2\": \"\(.*\)\",\{0,1\}\$/\1/p" "$SDIR/$1.json" | head -n 1; }
state_files() { compgen -G "$SDIR/*.json" 2>/dev/null; }
slot_session() { sed -n 's/^session=//p' "$SLOTD/$1/session" 2>/dev/null | head -n 1; }
age_session() { sed "s/\"started\": \"[0-9]*\"/\"started\": \"1000\"/" "$SDIR/$1.json" > "$SDIR/$1.json.new" && mv "$SDIR/$1.json.new" "$SDIR/$1.json"; }
sig_of() { python3 -I "$WORK/sig.py" "$@"; }
same_tree() { local wt="$1" g="$2"; shift 2; [ "$(sig_of "$wt" "$@")" = "$(sig_of "$g")" ]; }
vbox_count() { grep -c "^vbox $1" "$BVL_LOG"; }
gone_proc() { ! kill -0 "$1" 2>/dev/null; }
ident_of() { proc_tree_process_identity "$1"; }
# shellcheck source=scripts/lib/proc-tree.sh
. "$REPO_ROOT/scripts/lib/proc-tree.sh"

[ -f "$SCRIPT" ] || { echo "FAIL $SCRIPT not found"; exit 1; }

PRIMARY="$WORK/primary"
git init -q -b main "$PRIMARY"
git -C "$PRIMARY" config user.email t@example.invalid
git -C "$PRIMARY" config user.name t
printf 'echo old\n' > "$PRIMARY/probe.sh"
printf 'keep\n' > "$PRIMARY/keep.txt"
printf '.env\n' > "$PRIMARY/.gitignore"
git -C "$PRIMARY" add -A
git -C "$PRIMARY" commit -qm init
WT="$WORK/wt"
git -C "$PRIMARY" worktree add -q -b feat/x "$WT"

out=$(loop); rc=$?
check "no verb exits 2" rc_is 2
out=$(loop start --vm vm1); rc=$?
check "start without --worktree exits 2" rc_is 2
out=$(loop start --vm 'a;b' --worktree "$WT" 2>&1); rc=$?
check "a vm name with metacharacters exits 2" rc_is 2
out=$(loop start --vm vm1 --worktree "$WT" --target hyperv 2>&1); rc=$?
check "an unknown target exits 2" rc_is 2
out=$(loop start --worktree "$WT" --target tart 2>&1); rc=$?
check "a tart start without --vm exits 2" rc_is 2

out=$(loop start --vm vm1 --worktree "$PRIMARY" 2>&1); rc=$?
check "start: primary checkout refused" rc_is 3
check "a refusal names the primary checkout" grep -q 'primary checkout' <<< "$out"
check "a refusal takes no lease" count_is take 0

out=$(loop start --vm ubuntu_new --worktree "$WT" 2>&1); rc=$?
check "start: ubuntu_new refused" rc_is 3
check "start: ubuntu_new refusal takes nothing" count_is take 0

P2="$WORK/primary2"
git init -q -b main "$P2"
git -C "$P2" -c user.email=t@example.invalid -c user.name=t commit -q --allow-empty -m init
git -C "$P2" checkout -q --detach
git -C "$P2" worktree add -q "$WORK/wt-main" main
out=$(loop start --vm vm1 --worktree "$WORK/wt-main" 2>&1); rc=$?
check "a linked worktree on main is refused (3)" rc_is 3
git -C "$P2" tag main
out=$(loop start --vm vm1 --worktree "$WORK/wt-main" 2>&1); rc=$?
check "start: branch main refused with a tag main present" rc_is 3

out=$(loop start --vm vm1 --worktree "$WORK/not-here" 2>&1); rc=$?
check "a missing worktree path is refused (3)" rc_is 3

mkdir -p "$WT/sub"
out=$(loop start --vm vm1 --worktree "$WT/sub" 2>&1); rc=$?
check "start: path below the worktree top refused" rc_is 3
check "start: a path below the top names the top" grep -q 'below the worktree top' <<< "$out"
rmdir "$WT/sub"
check "the refusals took nothing" count_is take 0

printf 'echo new-untracked\n' > "$WT/fresh.sh"
printf 'SECRET=1\n' > "$WT/.env"
printf '{}\n' > "$WT/x.local.json"
printf 'TOKEN=1\n' > "$WT/.npmrc"
printf 'dash\n' > "$WT/-n"
printf 'pad\n' > "$WT/ lead "
printf 'exit 1\n' > "$WT/probe.sh"
sess=$(loop start --vm vm1 --worktree "$WT" 2>"$WORK/start.err"); rc=$?
check "start succeeds on a feature worktree" rc_is 0
check "start: a clean start prints no removal error" test -z "$(grep -i 'directory' "$WORK/start.err")"
check "start prints a session id" test -n "$sess"
check "start took exactly one lease" count_is take 1
check "the state file is under HIMMEL_TMP_ROOT" test -f "$SDIR/$sess.json"
check "the state file records started, max_minutes, slot and backend" \
    test "$(state_of "$sess" max_minutes)" = 120 -a "$(state_of "$sess" slot)" = vm1 -a "$(state_of "$sess" backend)" = vbox -a -n "$(state_of "$sess" started)"
check "start: the slot of a registered VM names the session" test "$(slot_session vm1)" = "$sess"
G="$GUEST/himmel-bvl/$sess"
check "a tracked file is staged" test -f "$G/keep.txt"
check "an untracked file is staged" test -f "$G/fresh.sh"
check "an uncommitted edit is staged" has 'exit 1' "$G/probe.sh"
check "start: untracked secret files are skipped (a gitignored .env)" missing "$G/.env"
check "start: untracked secret files are skipped (*.local.json)" missing "$G/x.local.json"
check "start: untracked secret files are skipped (.npmrc)" missing "$G/.npmrc"
check "a file named like a tar option is staged as a file" test -f "$G/-n"
check "a file name with edge spaces is staged verbatim" test -f "$G/ lead "
check "start: the guest tree equals the worktree without the skipped secrets" same_tree "$WT" "$G" .env x.local.json .npmrc

out=$(loop start --vm vm1 --worktree "$WT" 2>&1); rc=$?
check "start: two sessions on one registered VM refuse" rc_is 3
check "start: the refused second session took no lease" count_is take 1
check "start: the first session still owns the slot" test "$(slot_session vm1)" = "$sess"

out=$(loop run --session "$sess" -- bash probe.sh); rc=$?
check "run returns the failing exit code" rc_is 1
out=$(loop run --session "$sess" -- bash -c 'exit 7'); rc=$?
check "run returns the exact exit code (7)" rc_is 7
out=$(loop run --session "$sess" -- printf '%s|%s' 'a b' "c'd"); rc=$?
check "run keeps argument boundaries" test "$out" = "a b|c'd"
check "run goes through guest-exec on vbox" test "$(count gexec)" -ge 3
out=$(loop run --session "$sess" -- pwd); rc=$?
check "run starts inside the staged checkout" test "$out" = "$G"
check "run leaves no process group file behind" missing "$GUEST/himmel-bvl/$sess.pid"
check "the guest login user comes from vms.json, never the host user" test "$(grep -c '^sshuser himmel$' "$BVL_LOG")" -ge 1
check "no ssh login used another user" test "$(grep '^sshuser ' "$BVL_LOG" | grep -vc '^sshuser himmel$')" = 0

printf 'echo fixed\n' > "$WT/probe.sh"
printf 'a\n' > "$WT/gone1.txt"; printf 'b\n' > "$WT/gone2.txt"; printf 'c\n' > "$WT/gone3.txt"
out=$(loop sync --session "$sess"); rc=$?
check "sync stages three files that are about to be deleted" test -f "$G/gone3.txt"
rm "$WT/keep.txt" "$WT/gone1.txt" "$WT/gone2.txt" "$WT/gone3.txt"
out=$(loop sync --session "$sess"); rc=$?
check "sync succeeds" rc_is 0
check "sync reports one changed, four removed" grep -q 'synced 0 changed, 4 removed' <<< "$out"
check "sync: deleted file leaves the guest equal to the worktree" same_tree "$WT" "$G" .env x.local.json .npmrc
check "sync removes every deleted file, not just the first" test ! -e "$G/gone1.txt" -a ! -e "$G/gone2.txt" -a ! -e "$G/gone3.txt"
check "sync stages the edit" has fixed "$G/probe.sh"
out=$(loop sync --session "$sess"); rc=$?
check "a no-change sync copies nothing" grep -q 'synced 0 changed, 0 removed' <<< "$out"
out=$(loop run --session "$sess" -- bash probe.sh); rc=$?
check "run passes after the edit" rc_is 0
check "the passing run printed the new output" test "$out" = fixed
check "the whole loop took still one lease" count_is take 1
check "no lease drop before stop" count_is drop 0

chmod +x "$WT/fresh.sh"
out=$(loop sync --session "$sess"); rc=$?
check "sync: mode change is sent" same_tree "$WT" "$G" .env x.local.json .npmrc
check "sync: mode change makes the guest file executable" test -x "$G/fresh.sh"
chmod -x "$WT/fresh.sh"
out=$(loop sync --session "$sess"); rc=$?
check "sync: a mode change back is sent too" test ! -x "$G/fresh.sh"

printf '*.dat filter=strip\n' > "$WT/.gitattributes"
git -C "$WT" config filter.strip.clean 'tr -d x'
printf 'abc\n' > "$WT/a.dat"
loop sync --session "$sess" >/dev/null
printf 'abxc\n' > "$WT/a.dat"
loop sync --session "$sess" >/dev/null; rc=$?
check "sync: filtered bytes reach the guest as they are in the worktree" same_tree "$WT" "$G" .env x.local.json .npmrc
check "sync: filtered bytes are the raw bytes" test "$(cat "$G/a.dat")" = abxc

ln -s no-such-target "$WT/dangling"
out=$(loop sync --session "$sess"); rc=$?
check "sync: dangling link is sent as a link" test "$(readlink "$G/dangling")" = no-such-target
check "sync: dangling link leaves the trees equal" same_tree "$WT" "$G" .env x.local.json .npmrc
rm "$WT/dangling"; ln -s probe.sh "$WT/dangling"
loop sync --session "$sess" >/dev/null
check "sync: a link whose target changed is sent again" test "$(readlink "$G/dangling")" = probe.sh

printf 'plain\n' > "$WT/fd"
loop sync --session "$sess" >/dev/null
rm "$WT/fd"; mkdir "$WT/fd"; printf 'inner\n' > "$WT/fd/x"
out=$(loop sync --session "$sess"); rc=$?
check "sync: file to directory succeeds" rc_is 0
check "sync: file to directory leaves the trees equal" same_tree "$WT" "$G" .env x.local.json .npmrc
rm -r "$WT/fd"; printf 'plain again\n' > "$WT/fd"
out=$(loop sync --session "$sess"); rc=$?
check "sync: directory to file succeeds" rc_is 0
check "sync: directory to file leaves the trees equal" same_tree "$WT" "$G" .env x.local.json .npmrc
ln -s probe.sh "$WT/lnk2d"
loop sync --session "$sess" >/dev/null
check "sync: the guest holds the link before it turns into a directory" test -L "$G/lnk2d"
rm "$WT/lnk2d"; mkdir "$WT/lnk2d"; printf 'inner\n' > "$WT/lnk2d/x"
out=$(loop sync --session "$sess" 2>&1); rc=$?
check "sync: a link turned into a directory succeeds" rc_is 0
check "sync: a link turned into a directory leaves the trees equal" same_tree "$WT" "$G" .env x.local.json .npmrc
rm -r "$WT/lnk2d"
loop sync --session "$sess" >/dev/null
mkdir -p "$WT/tgt"; ln -s nowhere "$WT/tgt/sub"; ln -s tgt "$WT/l3"
loop sync --session "$sess" >/dev/null
rm "$WT/l3"; mkdir -p "$WT/l3/sub"; printf 'inner\n' > "$WT/l3/sub/x"
out=$(loop sync --session "$sess" 2>&1); rc=$?
check "sync: a link over a folder holding a link turns into a directory" rc_is 0
check "sync: that link-to-directory sync leaves the trees equal" same_tree "$WT" "$G" .env x.local.json .npmrc
rm -r "$WT/l3" "$WT/tgt"
loop sync --session "$sess" >/dev/null
printf 'guest-made\n' > "$G/build-output.txt"
rm "$WT/fd"; mkdir "$WT/fd"; printf 'inner\n' > "$WT/fd/x"
loop sync --session "$sess" >/dev/null
rm -r "$WT/fd"; printf 'file with guest junk\n' > "$WT/fd"
mkdir -p "$G/fd"; printf 'junk\n' > "$G/fd/guest-only"
out=$(loop sync --session "$sess"); rc=$?
check "sync: directory to file works when the guest added files to the directory" test "$rc" -eq 0 -a -f "$G/fd" -a ! -d "$G/fd"
rm -f "$G/build-output.txt"

printf 'x\n' > "$WT/$(printf 'new\nline')"
before="$(sig_of "$G")"
out=$(loop sync --session "$sess" 2>&1); rc=$?
check "sync: newline in a name refuses and sends nothing (exit 3)" rc_is 3
check "sync: a newline refusal names the file" grep -q 'newline' <<< "$out"
check "sync: a newline refusal left the guest unchanged" test "$before" = "$(sig_of "$G")"
rm "$WT/$(printf 'new\nline')"
out=$(loop sync --session "$sess"); rc=$?
check "sync: after the newline name is gone the next sync works" rc_is 0

printf 'late\n' > "$WT/.env.late"
printf 'k\n' > "$WT/late.pem"
out=$(loop sync --session "$sess"); rc=$?
check "sync: secret file added later is not sent (.env.late)" missing "$G/.env.late"
check "sync: secret file added later is not sent (late.pem)" missing "$G/late.pem"
check "sync: an untracked secret name does not fail the sync" rc_is 0
rm "$WT/.env.late" "$WT/late.pem"

printf 'registry=https://example.invalid/\n' > "$WT/.npmrc"
git -C "$WT" add -f .npmrc
out=$(loop sync --session "$sess"); rc=$?
check "sync: a tracked .npmrc without a credential is sent" test -f "$G/.npmrc"
printf '//example.invalid/:_authToken=abc\n' >> "$WT/.npmrc"
out=$(loop sync --session "$sess" 2>&1); rc=$?
check "sync: a token typed into a tracked .npmrc refuses" rc_is 3
check "sync: the .npmrc refusal names the file" grep -q '\.npmrc' <<< "$out"
check "sync: the refused .npmrc did not reach the guest" test -f "$G/.npmrc" -a -z "$(grep _authToken "$G/.npmrc")"
printf 'registry=https://bvl:hunter2@example.invalid/\n' > "$WT/.npmrc"
out=$(loop sync --session "$sess" 2>&1); rc=$?
check "sync: a password inside a registry URL in a tracked .npmrc refuses" rc_is 3
check "sync: the URL password did not reach the guest" test -z "$(grep hunter2 "$G/.npmrc")"
printf 'registry=https://bvl@example.invalid:8443/\n' > "$WT/.npmrc"
out=$(loop sync --session "$sess" 2>&1); rc=$?
check "sync: a registry URL with a user and a port but no password is sent" test "$rc" -eq 0 -a -n "$(grep 8443 "$G/.npmrc")"
printf 'registry=https://example.invalid/raced/\n' > "$WT/.npmrc"
out=$(PATH="$WORK/racebin:$PATH" BVL_RACE_FILE="$WT/.npmrc" loop sync --session "$sess" 2>&1); rc=$?
check "sync: a token typed in after the scan does not reach the guest" test -f "$G/.npmrc" -a -z "$(grep raced "$G/.npmrc" | grep _authToken)"
check "sync: the guest holds the bytes that were scanned" test "$(cat "$G/.npmrc")" = 'registry=https://example.invalid/raced/'
out=$(loop sync --session "$sess" 2>&1); rc=$?
check "sync: the next sync refuses the token typed in during the last one" rc_is 3
git -C "$WT" rm -q -f --cached .npmrc
rm "$WT/.npmrc"
loop sync --session "$sess" >/dev/null

printf 'will fail to delete\n' > "$WT/del-me.txt"
loop sync --session "$sess" >/dev/null
rm "$WT/del-me.txt"
out=$(BVL_RM_FAIL=1 loop sync --session "$sess" 2>&1); rc=$?
check "sync: failed delete exits 1" rc_is 1
check "sync: failed delete left the file on the guest" test -f "$G/del-me.txt"
out=$(loop sync --session "$sess"); rc=$?
check "sync: the next sync deletes" test "$rc" -eq 0 -a ! -e "$G/del-me.txt"
check "sync: after the retried delete the trees are equal" same_tree "$WT" "$G" .env x.local.json

mkdir -p "$WT/esc" "$WORK/guest-outside"
printf 'in\n' > "$WT/esc/a.txt"
loop sync --session "$sess" >/dev/null
printf 'OUTSIDE\n' > "$WORK/guest-outside/a.txt"
rm -rf "$G/esc"; ln -s "$WORK/guest-outside" "$G/esc"
rm -rf "$WT/esc"
out=$(loop sync --session "$sess" 2>&1); rc=$?
check "sync: no delete goes through a guest folder swapped for a link" test -f "$WORK/guest-outside/a.txt"
check "sync: a guest link in place of a folder refuses the sync (exit 3)" rc_is 3
check "sync: the guest link refusal names the link" grep -q "'esc'" <<< "$out"
mkdir -p "$WT/esc2"; printf 'new\n' > "$WT/esc2/b.txt"
ln -s "$WORK/guest-outside" "$G/esc2"
out=$(loop sync --session "$sess" 2>&1); rc=$?
check "sync: no copy is written through a guest folder swapped for a link" missing "$WORK/guest-outside/b.txt"
rm -f "$G/esc" "$G/esc2"
out=$(loop sync --session "$sess" 2>&1); rc=$?
check "sync: once the guest link is gone the sync works again" test "$rc" -eq 0 -a -f "$G/esc2/b.txt"
rm -rf "$WT/esc2"
loop sync --session "$sess" >/dev/null
printf 'keep\n' > "$WT/rm-then.txt"
loop sync --session "$sess" >/dev/null
rm "$WT/rm-then.txt"; mkdir -p "$WT/esc3"; printf 'new\n' > "$WT/esc3/c.txt"
ln -s "$WORK/guest-outside" "$G/esc3"
out=$(loop sync --session "$sess" 2>&1); rc=$?
check "sync: a copy refused under a guest link deletes nothing first" test "$rc" -eq 3 -a -f "$G/rm-then.txt"
rm -f "$G/esc3"; printf 'keep\n' > "$WT/rm-then.txt"
out=$(loop sync --session "$sess" 2>&1); rc=$?
check "sync: after a refused sync a restored file is still on the guest" test "$rc" -eq 0 -a -f "$G/rm-then.txt"
rm -rf "$WT/esc3"; rm "$WT/rm-then.txt"
loop sync --session "$sess" >/dev/null
long=$(printf 'n%.0s' $(seq 1 240))
mkdir -p "$WT/big/$long"
for i in $(seq 1000 1599); do : > "$WT/big/$long/$long$i"; done
loop sync --session "$sess" >/dev/null
rm -r "$WT/big"; mkdir -p "$WT/esc4"; printf 'new\n' > "$WT/esc4/c.txt"
ln -s "$WORK/guest-outside" "$G/esc4"
out=$(loop sync --session "$sess" 2>&1); rc=$?
check "sync: a long plan refused under a guest link deletes nothing first" test "$rc" -eq 3 -a -f "$G/big/$long/${long}1000"
rm -f "$G/esc4"; rm -rf "$WT/esc4"
loop sync --session "$sess" >/dev/null

loop stop --session "$sess"; rc=$?
check "stop succeeds" rc_is 0
check "stop drops the lease once" count_is drop 1
check "stop cleans the guest checkout" missing "$G"
check "stop removes the state file" missing "$SDIR/$sess.json"
check "stop releases the slot" test -z "$(slot_session vm1)"
out=$(loop run --session "$sess" -- true 2>&1); rc=$?
check "a stopped session cannot run" rc_is 1
out=$(loop sync --session 'x;y' 2>&1); rc=$?
check "a session id with metacharacters exits 2" rc_is 2

: > "$BVL_LOG"
rm -f "$WT/.gitattributes" "$WT/a.dat" "$WT/dangling"
printf 'tracked\n' > "$WT/.env.secret"
git -C "$WT" add -f .env.secret
out=$(loop start --vm vm1 --worktree "$WT" 2>&1); rc=$?
check "start: a tracked secret name refuses" rc_is 3
check "start: a tracked secret refusal names the file" grep -q '\.env\.secret' <<< "$out"
check "start: a tracked secret refusal takes no lease" count_is take 0
check "start: a tracked secret refusal copies nothing" test -z "$(ls "$GUEST/himmel-bvl" 2>/dev/null)"
git -C "$WT" rm -q -f --cached .env.secret
rm "$WT/.env.secret"
printf 'registry=https://example.invalid/\n' > "$WT/.npmrc"
git -C "$WT" add -f .npmrc
sess=$(loop start --vm vm1 --worktree "$WT"); rc=$?
check "start: a tracked .npmrc without a credential is sent" test "$rc" -eq 0 -a -f "$GUEST/himmel-bvl/$sess/.npmrc"
loop stop --session "$sess"
printf '//example.invalid/:_authToken=abc\n' > "$WT/.npmrc"
out=$(loop start --vm vm1 --worktree "$WT" 2>&1); rc=$?
check "start: a tracked .npmrc with a credential refuses" rc_is 3
check "start: a credential refusal leaves no slot behind" test -z "$(slot_session vm1)"
git -C "$WT" rm -q -f --cached .npmrc
rm "$WT/.npmrc"

: > "$BVL_LOG"
out=$(BVL_TAKE_RC=1 loop start --vm vm1 --worktree "$WT" 2>&1); rc=$?
check "a failed lease take fails start" rc_is 1
check "a failed take leaves no state file" test -z "$(state_files)"
check "a failed take leaves no slot" test -z "$(slot_session vm1)"

: > "$BVL_LOG"
out=$(BVL_SSH_FAIL=1 loop start --vm vm1 --worktree "$WT" 2>&1); rc=$?
check "an unreachable guest fails start" rc_is 1
check "a staging failure drops the lease" count_is drop 1
check "a staging failure leaves no state file" test -z "$(state_files)"
check "a staging failure leaves no slot" test -z "$(slot_session vm1)"

: > "$BVL_LOG"
staged_on_guest() { find "$GUEST/himmel-bvl" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' '; }
STAGED_BEFORE="$(staged_on_guest)"
out=$(BVL_TAR_FAIL=1 loop start --vm vm1 --worktree "$WT" 2>&1); rc=$?
check "start: a copy that fails partway on a registered VM fails start" rc_is 1
check "start: a failed copy on a registered VM removes the partial copy" test "$(staged_on_guest)" = "$STAGED_BEFORE"
check "start: a failed copy on a registered VM drops the lease and the slot" test "$(count drop)" = 1 -a -z "$(slot_session vm1)" -a -z "$(state_files)"
rm -rf "$GUEST/himmel-bvl"/bvl-*

: > "$BVL_LOG"
STAGED_BEFORE="$(staged_on_guest)"
out=$(BVL_PLANT=1 loop start --vm vm1 --worktree "$WT" 2>&1); rc=$?
check "start: a scan hit on a registered VM refuses" rc_is 3
check "start: a scan hit on a registered VM removes the staged copy" test "$(staged_on_guest)" = "$STAGED_BEFORE"
check "start: a scan hit on a registered VM drops the lease and the slot" test "$(count drop)" = 1 -a -z "$(slot_session vm1)"
rm -rf "$GUEST/himmel-bvl"/bvl-*

: > "$BVL_LOG"
STAGED_BEFORE="$(staged_on_guest)"
out=$(BVL_PLANT=1 BVL_CLEAN_FAIL=1 loop start --vm vm1 --worktree "$WT" 2>&1); rc=$?
check "start: a scan hit whose guest cleanup fails refuses" rc_is 3
check "start: a failed cleanup on a registered VM keeps the session, slot and lease for stop" \
    test -n "$(state_files)" -a -n "$(slot_session vm1)" -a "$(count drop)" = 0
check "start: a failed cleanup names stop" grep -q 'stop --session' <<< "$out"
kept="$(slot_session vm1)"
if [ -n "$kept" ]; then loop stop --session "$kept" >/dev/null 2>&1; fi
check "stop: the kept session's stop removes the planted copy" test "$(staged_on_guest)" = "$STAGED_BEFORE" -a -z "$(slot_session vm1)"
rm -rf "$GUEST/himmel-bvl"/bvl-*

: > "$BVL_LOG"
out=$(BVL_PORT_EMPTY=1 BVL_DROP_RC=1 loop start --vm vm1 --worktree "$WT" 2>&1); rc=$?
check "start: lease drop fails after a port failure is reported, exit 1" rc_is 1
check "start: the failed drop is named in the message" grep -q 'lease drop vm1 failed' <<< "$out"
rm -rf "$SLOTD/vm1"

: > "$BVL_LOG"
sess=$(loop start --vm vm1 --worktree "$WT"); rc=$?
out=$(BVL_DROP_RC=1 loop stop --session "$sess" 2>&1); rc=$?
check "a failed lease drop fails stop" rc_is 1
check "a failed lease drop keeps the session for a retry" test -f "$SDIR/$sess.json"
check "a failed lease drop keeps the slot" test "$(slot_session vm1)" = "$sess"
loop stop --session "$sess"; rc=$?
check "a retried stop succeeds and removes the session" rc_is 0
check "the retried stop removed the state file" missing "$SDIR/$sess.json"

: > "$BVL_LOG"
printf '#!/usr/bin/env bash\necho 127.0.0.1\n' > "$WORK/bin/tart"
chmod +x "$WORK/bin/tart"
export HIMMEL_BVL_TART="$WORK/bin/tart"
sess=$(loop start --vm tvm --worktree "$WT" --target tart); rc=$?
check "a tart target starts" rc_is 0
check "a tart target takes no vbox lease" count_is take 0
check "a tart session holds a slot too" test "$(slot_session tvm)" = "$sess"
check "a tart state file says backend tart" test "$(state_of "$sess" backend)" = tart
out=$(loop run --session "$sess" -- bash probe.sh); rc=$?
check "a tart run goes over ssh, not guest-exec" test "$out" = fixed
check "a tart run never calls guest-exec" count_is gexec 0
loop stop --session "$sess"; rc=$?
check "a tart stop drops no lease" count_is drop 0
check "a tart stop releases the slot" test -z "$(slot_session tvm)"

: > "$BVL_LOG"
sess=$(loop start --worktree "$WT"); rc=$?
check "start: a clone start succeeds" rc_is 0
check "start: a clone start prints only the session id" test "$sess" = "$(basename "$sess")" -a "$(printf '%s\n' "$sess" | wc -l | tr -d ' ')" = 1 -a "${sess#bvl-}" != "$sess"
check "start: the first clone is himmel-bvl-1" test "$(state_of "$sess" vm)" = himmel-bvl-1
check "start: the clone state records backend vbox and clone 1" test "$(state_of "$sess" backend)" = vbox -a "$(state_of "$sess" clone)" = 1
check "start: the clone is made from ubuntu_new at the suite snapshot" has 'clonevm ubuntu_new --snapshot suite-ready-v4' "$BVL_LOG"
check "start: the clone was restored and booted" test "$(vbox_count 'snapshot himmel-bvl-1 restore')" = 1 -a "$(vbox_count 'startvm himmel-bvl-1')" = 1
check "lease: taken after the boot" test "$(lineno 'vbox startvm himmel-bvl-1')" -lt "$(lineno 'take himmel-bvl-1')"
check "lease: the clone leases by its own name" count_is 'take himmel-bvl-1' 1
check "start: the clone guest user is the source VM's" test "$(grep -c '^sshuser clonehome$' "$BVL_LOG")" -ge 1
check "start: the clone guest tree equals the worktree" same_tree "$WT" "$GUEST/himmel-bvl/$sess" .env x.local.json
check "start: the clone slot names the session" test "$(slot_session himmel-bvl-1)" = "$sess"
check "start: the clone slot records the holder and identity" grep -q '^identity=posix:' "$SLOTD/himmel-bvl-1/session"
check "start: the verb lock is released after start" missing "$SLOTD/himmel-bvl-1/verb.lock"
check "limit: default is 120 minutes" test "$(state_of "$sess" max_minutes)" = 120

sess2=$(CLAUDE_PID="$HOLDER2" loop start --worktree "$WT"); rc=$?
check "start: second session takes the other slot" test "$rc" -eq 0 -a "$(state_of "$sess2" vm)" = himmel-bvl-2
check "start: the two sessions hold two slots" test "$(slot_session himmel-bvl-1)" = "$sess" -a "$(slot_session himmel-bvl-2)" = "$sess2"
out=$(loop start --worktree "$WT" 2>&1); rc=$?
check "start: all slots held refuses" rc_is 3
check "start: all slots held names the slots" grep -q 'no free clone slot' <<< "$out"
check "start: all slots held restored nothing more" test "$(vbox_count 'snapshot himmel-bvl-.* restore')" = 2
loop stop --session "$sess2"; rc=$?
check "stop: a clone is powered off" test "$rc" -eq 0 -a "$(cat "$FAKE_VBOX_STATE/himmel-bvl-2.state")" = poweroff
check "stop: a clone's lease is dropped by its name" count_is 'drop himmel-bvl-2' 1
check "stop: a clone's slot is released" test -z "$(slot_session himmel-bvl-2)"

unregister() {
    grep -vxF "$1" "$FAKE_VBOX_STATE/registered.list" > "$FAKE_VBOX_STATE/registered.tmp"
    mv "$FAKE_VBOX_STATE/registered.tmp" "$FAKE_VBOX_STATE/registered.list"
}
register_source() {
    echo "$1" >> "$FAKE_VBOX_STATE/registered.list"
    echo poweroff > "$FAKE_VBOX_STATE/$1.state"
    echo suite-ready-v4 > "$FAKE_VBOX_STATE/$1.snapshots"
    : > "$FAKE_VBOX_STATE/$1.forwards"
}
register_source rogue
register_source altsrc
printf '{"vm1": {"user": "himmel"}, "ubuntu_new": {"user": "clonehome"}, "altsrc": {"user": "altuser"}}\n' > "$WORK/vms.json"
src_start() {
    unregister himmel-bvl-2
    : > "$BVL_LOG"
    s=$(CLAUDE_PID="$HOLDER2" loop start --worktree "$WT" 2> "$WORK/src.err"); rc=$?
    if [ "$rc" -eq 0 ]; then loop stop --session "$s" >/dev/null 2>&1; fi
    return 0
}
HIMMEL_VM_AR_SOURCE_VM=rogue HIMMEL_VM_AR_GUEST_USER=himmel src_start
check "start: a source image missing from vms.json is refused (exit 3)" rc_is 3
check "start: a refused source image clones nothing and takes no slot" test "$(vbox_count clonevm)" = 0 -a "$(count take)" = 0
check "start: the source refusal names the source" grep -q rogue "$WORK/src.err"
HIMMEL_VM_AR_SOURCE_VM='a;b' src_start
check "start: a source image name with metacharacters is refused (exit 2)" rc_is 2
HIMMEL_VM_AR_SOURCE_VM=himmel-bvl-1 src_start
check "start: a loop clone as the source image is refused (exit 3)" rc_is 3
HIMMEL_VM_AR_SNAPSHOT='a b' src_start
check "start: a snapshot name with a space is refused (exit 2)" rc_is 2
HIMMEL_VM_AR_SOURCE_VM=altsrc src_start
check "start: a source image listed in vms.json clones from it" test "$rc" -eq 0 -a "$(vbox_count 'clonevm altsrc')" = 1
check "start: the clone of a listed source logs in as that source's user" test "$(grep -c '^sshuser altuser$' "$BVL_LOG")" -ge 1
: > "$BVL_LOG"
s=$(CLAUDE_PID="$HOLDER2" loop start --worktree "$WT" 2> "$WORK/src.err"); rc=$?
if [ "$rc" -eq 0 ]; then loop stop --session "$s" >/dev/null 2>&1; fi
check "start: a clone made from another source is not reused (exit 3)" rc_is 3
check "start: the reuse refusal names the source the clone was made from" grep -q altsrc "$WORK/src.err"
check "start: a refused reuse leaves the slot free" test -z "$(slot_session himmel-bvl-2)"

RECORD="$SLOTD/himmel-bvl-2/clone-source"
default_start() {
    : > "$BVL_LOG"
    s=$(CLAUDE_PID="$HOLDER2" loop start --worktree "$WT" 2> "$WORK/src.err"); rc=$?
    if [ "$rc" -eq 0 ]; then loop stop --session "$s" >/dev/null 2>&1; fi
}
rm -f "$RECORD"
default_start
check "start: an unrecorded clone made from another source is not reused (exit 3)" rc_is 3
check "start: the unrecorded clone was neither restored nor booted nor leased" test "$(vbox_count 'snapshot himmel-bvl-2 restore')" = 0 -a "$(vbox_count startvm)" = 0 -a "$(count take)" = 0
check "start: the unrecorded refusal names the real source" grep -q "made from 'altsrc'" "$WORK/src.err"
check "start: the source read from the hypervisor is recorded" grep -qsx 'source=altsrc' "$RECORD"
default_start
check "start: a recorded source is not read from the hypervisor again" test "$rc" -eq 3 -a "$(vbox_count showmediuminfo)" = 0
unregister himmel-bvl-2

default_start
rm -f "$RECORD"
FAKE_MEDIUM_FAIL=1 default_start
check "start: an unrecorded clone with an unreadable source is not reused (exit 3)" rc_is 3
check "start: the unreadable-source refusal names the delete command" grep -qF 'VBoxManage unregistervm himmel-bvl-2 --delete' "$WORK/src.err"
check "start: an unreadable source records nothing and frees the slot" test ! -s "$RECORD" -a -z "$(slot_session himmel-bvl-2)"
mv "$FAKE_VBOX_STATE/himmel-bvl-2.parent" "$WORK/parent.keep"
default_start
check "start: an unrecorded clone with no parent machine is not reused (exit 3)" test "$rc" -eq 3 -a ! -s "$RECORD"
mv "$WORK/parent.keep" "$FAKE_VBOX_STATE/himmel-bvl-2.parent"
default_start
check "start: an unrecorded clone made from ubuntu_new is reused" test "$rc" -eq 0 -a "$(vbox_count clonevm)" = 0 -a "$(vbox_count 'startvm himmel-bvl-2')" = 1
check "start: the reused clone gets its source recorded" grep -qsx 'source=ubuntu_new' "$RECORD"
default_start
check "start: the next start of the reused clone reads no disk" test "$rc" -eq 0 -a "$(vbox_count showmediuminfo)" = 0
rm -f "$RECORD"
echo altsrc > "$FAKE_VBOX_STATE/himmel-bvl-2.parent"
echo ubuntu_new > "$FAKE_VBOX_STATE/altsrc.parent"
FAKE_ORPHAN=altsrc default_start
check "start: an unrecorded clone over a disk no VM holds is not reused (exit 3)" test "$rc" -eq 3 -a ! -s "$RECORD"
rm -f "$FAKE_VBOX_STATE/altsrc.parent"
unregister himmel-bvl-2

: > "$BVL_LOG"
kill "$HOLDER2"; wait "$HOLDER2" 2>/dev/null
sleep 3000 &
HOLDER2=$!
BG_PIDS="$BG_PIDS $HOLDER2"
sleep 3000 & DEADPID=$!
BG_PIDS="$BG_PIDS $DEADPID"
loop stop --session "$sess" >/dev/null
export HIMMEL_VM_BVL_MAX=1
sessA=$(CLAUDE_PID="$DEADPID" loop start --worktree "$WT"); rc=$?
kill "$DEADPID"; wait "$DEADPID" 2>/dev/null
sessB=$(CLAUDE_PID="$HOLDER2" loop start --worktree "$WT" 2>/dev/null); rc=$?
check "start: dead holder and free lock is taken over" test "$rc" -eq 0 -a "$(slot_session himmel-bvl-1)" = "$sessB"
check "start: a takeover restores the clone for the new owner" test "$(vbox_count 'snapshot himmel-bvl-1 restore')" = 2
DROPS_BEFORE="$(count drop)"; POFF_BEFORE="$(grep -c '^vbox controlvm himmel-bvl-1' "$BVL_LOG")"
loop stop --session "$sessA"; rc=$?
check "stop: a session whose slot was taken leaves the new owner's clone alone" test "$rc" -eq 0 -a "$(slot_session himmel-bvl-1)" = "$sessB" -a -d "$GUEST/himmel-bvl/$sessB"
check "stop: a taken slot's stop dropped no lease and powered nothing off" test "$(count drop)" = "$DROPS_BEFORE" -a "$(grep -c '^vbox controlvm himmel-bvl-1' "$BVL_LOG")" = "$POFF_BEFORE"
check "stop: a taken slot's stop clears its own state" missing "$SDIR/$sessA.json"
out=$(loop sync --session "$sessB"); rc=$?
check "stop: the new owner still syncs" rc_is 0
loop stop --session "$sessB" >/dev/null

sessA=$(CLAUDE_PID="$HOLDER2" loop start --worktree "$WT")
out=$(loop sync --session "$sessA"); rc=$?
check "limit: sync before the limit works" rc_is 0
sed "s/^limit=.*/limit=1000/" "$SLOTD/himmel-bvl-1/session" > "$SLOTD/himmel-bvl-1/session.new" && mv "$SLOTD/himmel-bvl-1/session.new" "$SLOTD/himmel-bvl-1/session"
sessB=$(CLAUDE_PID="$HOLDER1" loop start --worktree "$WT"); rc=$?
check "start: a passed limit and free lock is taken over" test "$rc" -eq 0 -a "$(slot_session himmel-bvl-1)" = "$sessB"
loop stop --session "$sessA" >/dev/null
loop stop --session "$sessB" >/dev/null

DEADPID2=0
sleep 3000 & DEADPID2=$!
BG_PIDS="$BG_PIDS $DEADPID2"
sessA=$(CLAUDE_PID="$DEADPID2" loop start --worktree "$WT")
kill "$DEADPID2"; wait "$DEADPID2" 2>/dev/null
sleep 3000 & VERBPID=$!
BG_PIDS="$BG_PIDS $VERBPID"
printf 'session=other\npid=%s\nidentity=%s\n' "$VERBPID" "$(ident_of "$VERBPID")" > "$SLOTD/himmel-bvl-1/verb.lock"
RESTORES="$(vbox_count 'snapshot himmel-bvl-1 restore')"
out=$(CLAUDE_PID="$HOLDER1" loop start --worktree "$WT" 2>&1); rc=$?
check "start: dead holder but a verb still running is not taken" test "$rc" -eq 3 -a "$(slot_session himmel-bvl-1)" = "$sessA"
check "start: a slot with a running verb is not restored" test "$(vbox_count 'snapshot himmel-bvl-1 restore')" = "$RESTORES"
rm -f "$SLOTD/himmel-bvl-1/verb.lock"
kill "$VERBPID"; wait "$VERBPID" 2>/dev/null
loop stop --session "$sessA" >/dev/null
export HIMMEL_VM_BVL_MAX=2

rm -f "$FAKE_VBOX_STATE"/booting.* "$WORK/gate1"
export HIMMEL_VM_BVL_MAX=1
: > "$BVL_LOG"
FAKE_BOOT_WAIT="$WORK/gate1" CLAUDE_PID="$HOLDER1" loop start --worktree "$WT" > "$WORK/boot1.out" 2> "$WORK/boot1.err" &
BOOTPID=$!
BG_PIDS="$BG_PIDS $BOOTPID"
n=0
while [ ! -e "$FAKE_VBOX_STATE/booting.himmel-bvl-1" ] && [ "$n" -lt 150 ]; do sleep 0.1; n=$((n + 1)); done
check "start: the first session is booting (race set up)" test -e "$FAKE_VBOX_STATE/booting.himmel-bvl-1"
RESTORES="$(vbox_count 'snapshot himmel-bvl-1 restore')"
out=$(CLAUDE_PID="$HOLDER2" loop start --worktree "$WT" 2>&1); rc=$?
check "start: a slot whose clone is still booting is not taken" rc_is 3
check "start: a booting slot was not restored again" test "$(vbox_count 'snapshot himmel-bvl-1 restore')" = "$RESTORES"
check "start: a booting slot was not leased by the second session" count_is take 0
: > "$WORK/gate1"
wait "$BOOTPID"; rc=$?
sessR="$(cat "$WORK/boot1.out")"
check "start: the booting session finishes and keeps the slot" test "$rc" -eq 0 -a "$(slot_session himmel-bvl-1)" = "$sessR"
loop stop --session "$sessR" >/dev/null
export HIMMEL_VM_BVL_MAX=2
rm -f "$FAKE_VBOX_STATE"/booting.*

: > "$BVL_LOG"
out=$(BVL_TAKE_RC=1 loop start --worktree "$WT" 2>&1); rc=$?
check "lease: a failed take tears down" test "$rc" -eq 1 -a "$(cat "$FAKE_VBOX_STATE/himmel-bvl-1.state")" = poweroff
check "lease: a failed take powers the clone off" has 'vbox controlvm himmel-bvl-1' "$BVL_LOG"
check "lease: a failed take releases the slot and leaves no state" test -z "$(slot_session himmel-bvl-1)" -a -z "$(state_files)"

: > "$BVL_LOG"
STAGED_BEFORE="$(find "$GUEST/himmel-bvl" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)"
out=$(BVL_PLANT=1 loop start --worktree "$WT" 2>&1); rc=$?
check "start: the guest scan runs after the copy and a hit refuses" rc_is 3
check "start: a scan hit names the planted file" grep -q '\.env' <<< "$out"
check "start: a scan hit tears the clone down" test "$(cat "$FAKE_VBOX_STATE/himmel-bvl-1.state")" = poweroff -a -z "$(slot_session himmel-bvl-1)"
check "start: a scan hit drops the lease" count_is 'drop himmel-bvl-1' 1
check "start: a scan hit removes the staged copy from the guest" test "$(find "$GUEST/himmel-bvl" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)" = "$STAGED_BEFORE"

sess=$(loop start --worktree "$WT" --max-minutes 7); rc=$?
check "limit: --max-minutes is recorded" test "$(state_of "$sess" max_minutes)" = 7
out=$(loop start --worktree "$WT" --max-minutes 241 2>&1); rc=$?
check "limit: 241 minutes refused" rc_is 2
out=$(loop start --worktree "$WT" --max-minutes 0 2>&1); rc=$?
check "limit: 0 minutes refused" rc_is 2
out=$(loop start --worktree "$WT" --max-minutes abc 2>&1); rc=$?
check "limit: a non-number refused" rc_is 2
sessM=$(CLAUDE_PID="$HOLDER2" loop start --worktree "$WT" --max-minutes 240); rc=$?
check "limit: 240 minutes is the most" test "$rc" -eq 0 -a "$(state_of "$sessM" max_minutes)" = 240
loop stop --session "$sessM" >/dev/null
age_session "$sess"
out=$(loop sync --session "$sess" 2>&1); rc=$?
check "limit: sync after it exits 4" rc_is 4
check "limit: the refusal names stop" grep -q 'stop' <<< "$out"
out=$(loop run --session "$sess" -- true 2>&1); rc=$?
check "limit: run after it exits 4" rc_is 4
loop stop --session "$sess"; rc=$?
check "limit: stop after it works" test "$rc" -eq 0 -a ! -e "$SDIR/$sess.json" -a -z "$(slot_session himmel-bvl-1)"

sess=$(loop start --worktree "$WT")
printf 'fresh\n' > "$WT/hung-probe.txt"
loop sync --session "$sess" > /dev/null
rm -f "$GUEST/hung.pid"
HUNG="trap '' TERM; echo \$\$ > \"$GUEST/hung.pid\"; while :; do sleep 1; done"
loop run --session "$sess" -- bash -c "$HUNG" > "$WORK/hung.out" 2>&1 &
RUNPID=$!
BG_PIDS="$BG_PIDS $RUNPID"
n=0
while [ ! -s "$GUEST/hung.pid" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
check "stop: the hung run is up" test -s "$GUEST/hung.pid"
check "run: the guest process group is recorded beside the copy" test -s "$GUEST/himmel-bvl/$sess.pid"
check "run: the recorded group is not inside the copy" missing "$GUEST/himmel-bvl/$sess/$sess.pid"
GUESTPID="$(cat "$GUEST/hung.pid")"
check "run: the verb holds the slot lock while it runs" has "^session=$sess" "$SLOTD/himmel-bvl-1/verb.lock"
out=$(loop sync --session "$sess" 2>&1); rc=$?
check "run: a second verb of the session while one runs is refused" rc_is 1
loop stop --session "$sess"; rc=$?
check "stop: a hung run of the same session is ended, host and guest side" test "$rc" -eq 0
wait "$RUNPID" 2>/dev/null
check "stop: the host side verb process is gone" gone_proc "$RUNPID"
check "stop: the guest command ignoring TERM is gone" gone_proc "$GUESTPID"
check "stop: the hung run's guest group file is gone" missing "$GUEST/himmel-bvl/$sess.pid"
check "stop: the hung run's slot, state and guest copy are gone" test -z "$(slot_session himmel-bvl-1)" -a ! -e "$SDIR/$sess.json" -a ! -e "$GUEST/himmel-bvl/$sess"

sess=$(loop start --worktree "$WT")
sleep 3000 & OTHERVERB=$!
BG_PIDS="$BG_PIDS $OTHERVERB"
rm -f "$SLOTD/himmel-bvl-1/verb.lock"
printf 'session=someone-else\npid=%s\nidentity=%s\n' "$OTHERVERB" "$(ident_of "$OTHERVERB")" > "$SLOTD/himmel-bvl-1/verb.lock"
out=$(loop stop --session "$sess" 2>&1); rc=$?
check "stop: a lock still held after the wait exits 1 and keeps the session" test "$rc" -eq 1 -a -f "$SDIR/$sess.json" -a "$(slot_session himmel-bvl-1)" = "$sess"
kill -0 "$OTHERVERB" 2>/dev/null && ALIVE=yes || ALIVE=no
check "stop: a running verb of another session is left alone" test "$ALIVE" = yes
check "stop: the held-lock message names the pid" grep -q "pid $OTHERVERB" <<< "$out"
kill "$OTHERVERB"; wait "$OTHERVERB" 2>/dev/null
loop stop --session "$sess"; rc=$?
check "stop: once the other verb is gone stop finishes" test "$rc" -eq 0 -a ! -e "$SDIR/$sess.json"

sess=$(loop start --worktree "$WT")
mkdir "$SDIR/$sess.manifest.s"
out=$(loop sync --session "$sess" 2>&1); rc=$?
check "sync: a sync plan that cannot be written fails" rc_is 1
check "sync: a failed plan write names the state directory" grep -q 'cannot write the sync plan' <<< "$out"
rmdir "$SDIR/$sess.manifest.s"
out=$(loop sync --session "$sess" 2>&1); rc=$?
check "sync: the next sync works once the plan can be written" rc_is 0
loop stop --session "$sess" >/dev/null

sess=$(loop start --worktree "$WT")
G="$GUEST/himmel-bvl/$sess"
mkdir -p "$WORK/failbin"
printf '#!/bin/sh\ncase "$*" in *-13*) exit 1 ;; esac\nexec /usr/bin/comm "$@"\n' > "$WORK/failbin/comm"
chmod +x "$WORK/failbin/comm"
printf 'late\n' > "$WT/pipefail-late.txt"
MANI_BEFORE="$(cksum < "$SDIR/$sess.manifest")"
PATH="$WORK/failbin:$PATH" bash -c '. "$1"; load_session "$2"; push_changes delta' _ "$SCRIPT" "$sess" >/dev/null 2>&1; rc=$?
check "lib: a failed comm fails the plan when the loop is sourced without pipefail" rc_is 1
check "lib: a failed plan keeps the manifest" test "$(cksum < "$SDIR/$sess.manifest")" = "$MANI_BEFORE"
check "lib: a failed plan sends nothing" test ! -e "$G/pipefail-late.txt"
rm -f "$WT/pipefail-late.txt"
loop stop --session "$sess" >/dev/null

mkdir -p "$WT/lk" "$WORK/outside"
printf 'inside\n' > "$WT/lk/inner.txt"
git -C "$WT" add -f lk/inner.txt
rm -rf "$WT/lk"
printf 'FROM-OUTSIDE\n' > "$WORK/outside/inner.txt"
ln -s "$WORK/outside" "$WT/lk"
sess=$(loop start --worktree "$WT"); rc=$?
G="$GUEST/himmel-bvl/$sess"
check "start: a tracked directory swapped for a link starts" rc_is 0
bash -c '. "$1"; manifest "$2" "$3"' _ "$SCRIPT" "$WT" "$WORK/swap.manifest" >/dev/null 2>&1; rc=$?
check "start: the manifest of a swapped link builds" rc_is 0
check "start: nothing under a swapped link is listed for sending" test -z "$(grep -F 'lk/inner.txt' "$WORK/swap.manifest")"
check "start: the swapped link itself is still sent as a link" test "$(readlink "$G/lk")" = "$WORK/outside"
loop stop --session "$sess" >/dev/null
rm -f "$WT/lk"
git -C "$WT" rm -q -f --cached lk/inner.txt

for v in start sync run prove stop; do
    : > "$BVL_LOG"
    out=$(LIVE_VM=guest1 loop "$v" 2>&1); rc=$?
    check "verbs: $v exits 3 when LIVE_VM is set" test "$rc" -eq 3
done
out=$(LIVE_VM=guest1 loop start --vm vm1 --worktree "$WT" 2>&1); rc=$?
check "live check: a check that calls start fails" test "$rc" -eq 3 -a "$(count take)" = 0 -a -z "$(state_files)"
check "live check: the refusal names LIVE_VM" grep -q 'LIVE_VM' <<< "$out"

check "lib: the marker line is in the first lines" test -n "$(head -n 6 "$SCRIPT" | grep -x '# loop-lib: 1')"
rm -rf "$WORK/libtmp"
out=$(HIMMEL_TMP_ROOT="$WORK/libtmp" bash -c '. "$1"; echo "sourced rc=$?"; declare -F push_changes manifest lock_try >/dev/null && echo funcs-defined' _ "$SCRIPT" 2>&1)
check "lib: sourcing defines the functions and runs no verb" test "$out" = "$(printf 'sourced rc=0\nfuncs-defined')"
check "lib: sourcing creates no state or slot folder" test ! -e "$WORK/libtmp"
LIBWT="$WORK/libwt"; mkdir -p "$LIBWT" "$WORK/libguest"
git -C "$LIBWT" init -q
printf 'one\n' > "$LIBWT/f1"; printf 'two\n' > "$LIBWT/f2"; printf 'three\n' > "$LIBWT/f3"
git -C "$LIBWT" add -A
out=$(HIMMEL_TMP_ROOT="$WORK/libtmp" bash -c ' # read-sink-ok: argv 1 is the SCRIPT path of this suite, never a host-supplied file
    . "$1"; mkdir -p "$STATE_DIR"
    G_SESSION=libcheck; G_WT="$2"; G_TARGET=vbox; G_VM=vm1; G_PORT=2222; G_DIR="\$HOME/himmel-bvl/libcheck"
    ( push_changes full >/dev/null ) || exit 11
    printf "changed\n" > "$2/f1"; chmod +x "$2/f2"; rm "$2/f3"
    ( push_changes delta >/dev/null ) || exit 12
    echo done
' _ "$SCRIPT" "$LIBWT" 2>&1)
check "lib: a sourced check copies, changes bytes and a mode, deletes, and syncs again" test "$out" = "done"
check "lib: the sourced copy equals the tree" same_tree "$LIBWT" "$GUEST/himmel-bvl/libcheck"
check "lib: the sourced copy claimed no slot and took no lease" test "$(count take)" = 0 -a -z "$(ls "$SLOTD"/*/session 2>/dev/null)"

RL="$WORK/lockrace"
rm -rf "$RL" "$SLOTD/racevm"; mkdir -p "$RL" "$SLOTD/racevm"
sleep 3000 & DEADV=$!
DEADV_ID="$(ident_of "$DEADV")"
kill "$DEADV"; wait "$DEADV" 2>/dev/null
printf 'session=dead\npid=%s\nidentity=%s\n' "$DEADV" "$DEADV_ID" > "$SLOTD/racevm/verb.lock"
wait_for() { local n=0; while [ ! -e "$1" ] && { [ -z "${2:-}" ] || [ ! -e "$2" ]; } && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done; }
lock_holder() { # read-sink-ok: argv 1 is the SCRIPT path of this suite, argv 2 the race folder of this suite
    bash -c '. "$1"; R="$2"; who="$3"
        if lock_try racevm "$who"; then echo own > "$R/$who.rc"; else echo none > "$R/$who.rc"; fi
        n=0; while [ ! -e "$R/end" ] && [ "$n" -lt 300 ]; do sleep 0.1; n=$((n + 1)); done' _ "$SCRIPT" "$RL" "$1" &
    BG_PIDS="$BG_PIDS $!"
}
bash -c '. "$1"; R="$2" # read-sink-ok: argv 1 is the SCRIPT path of this suite, argv 2 the race folder of this suite
    pause() { : > "$R/$1"; n=0; while [ ! -e "$R/$2" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done; }
    eval "orig_$(declare -f proc_tree_liveness_matches)"
    proc_tree_liveness_matches() { local rc=0; orig_proc_tree_liveness_matches "$@" || rc=$?; pause B.judged go1; return "$rc"; }
    eval "orig_$(declare -f kv)"
    kv() { case "$1" in *.stale.*) pause B.moved go2 ;; esac; orig_kv "$@"; }
    if lock_try racevm B; then echo own > "$R/B.rc"; else echo none > "$R/B.rc"; fi' _ "$SCRIPT" "$RL" &
BPID=$!
BG_PIDS="$BG_PIDS $BPID"
wait_for "$RL/B.judged"
lock_holder A
wait_for "$RL/A.rc"
: > "$RL/go1"
wait_for "$RL/B.moved" "$RL/B.rc"
lock_holder C
wait_for "$RL/C.rc"
: > "$RL/go2"
wait "$BPID" 2>/dev/null
owners="$(cat "$RL"/A.rc "$RL"/B.rc "$RL"/C.rc 2>/dev/null | grep -c '^own$')"
check "lock: a stale lock reclaimed by racing verbs has one owner" test "$owners" = 1
check "lock: the first reclaimer owns the lock and the lock file names it" \
    test "$(cat "$RL/A.rc" 2>/dev/null)" = own -a "$(sed -n 's/^session=//p' "$SLOTD/racevm/verb.lock")" = A
check "lock: no reclaim leftovers stay in the slot" test -z "$(find "$SLOTD/racevm" -name '*.stale.*' 2>/dev/null)"
: > "$RL/end"
sleep 3000 & DEADV=$!
DEADV_ID="$(ident_of "$DEADV")"
kill "$DEADV"; wait "$DEADV" 2>/dev/null
sleep 0.5
printf 'session=dead\npid=%s\nidentity=%s\n' "$DEADV" "$DEADV_ID" > "$SLOTD/racevm/verb.lock"
out=$(bash -c '. "$1"; lock_try racevm solo && sed -n "s/^session=//p" "$(slot_dir racevm)/verb.lock"' _ "$SCRIPT"); rc=$? # read-sink-ok: argv 1 is the SCRIPT path of this suite
check "lock: a lone verb reclaims a stale lock" test "$rc" -eq 0 -a "$out" = solo
rm -rf "$SLOTD/racevm"

export HIMMEL_VM_BVL_MAX=1 CLAUDE_PID="$HOLDER1"
mkdir -p "$HOME/.config/himmel"
openssl rand -hex 32 > "$HOME/.config/himmel/go-hmac.key"
PP="$WORK/pprimary"
git init -q -b main "$PP"
git -C "$PP" config user.email t@example.invalid
git -C "$PP" config user.name t
mkdir -p "$PP/scripts/vm"
printf 'echo v1\n' > "$PP/scripts/vm/own.sh"
git -C "$PP" add -A
git -C "$PP" commit -qm base
git -C "$PP" update-ref refs/remotes/origin/main HEAD
PWT="$WORK/pwt"
git -C "$PP" worktree add -q -b feat/p "$PWT"
CHECKP=scripts/evidence/drivers/live/himmel/9001-full_vm.sh
mkdir -p "$PWT/${CHECKP%/*}"
printf 'echo v2\n' > "$PWT/scripts/vm/own.sh"
write_check() {
    printf '#!/usr/bin/env bash\n# runs-on: %s\n' "$1" > "$PWT/$CHECKP"
    cat >> "$PWT/$CHECKP" <<EOF
cd "\$(dirname "\$0")/../../../../.." || exit 9
W='$WORK'
side=before; grep -q v2 scripts/vm/own.sh && side=after
cat scripts/vm/own.sh >> "\$W/seen"
env | sed 's/=.*//' | sort > "\$W/checkenv"
if [ -f "\$W/mode.\$side" ]; then . "\$W/mode.\$side"; fi
if [ \$side = before ]; then echo 'LIVE-CLAIM fails: old'; exit 1; fi
echo 'LIVE-CLAIM holds'
EOF
}
pcommit() { git -C "$PWT" add -A && git -C "$PWT" commit -qm "$1"; }
write_check station
pcommit change
RCPT="$HOME/.himmel/verify"
receipts() { find "$RCPT" -path '*/live/*' -type f 2>/dev/null | wc -l | tr -d ' '; }
no_receipt() { [ "$(receipts)" = 0 ]; }
pstart() { : > "$BVL_LOG"; rm -rf "$RCPT" "$WORK/seen" "$WORK"/mode.*; PS_ID=$(loop start --worktree "$PWT"); }
prove() { out=$(loop prove --session "$PS_ID" --key DEMO-9001 --target full_vm 2>&1); rc=$?; }
pstop() { rm -f "$WORK/dropfail"; loop stop --session "$PS_ID" >/dev/null 2>&1; rm -rf "$SLOTD/himmel-bvl-1/session" "$SLOTD/himmel-bvl-1/verb.lock"; }
all_down() { [ ! -e "$SDIR/$PS_ID.json" ] && [ -z "$(slot_session himmel-bvl-1)" ] && [ "$(cat "$FAKE_VBOX_STATE/himmel-bvl-1.state")" = poweroff ] && [ ! -e "$GUEST/himmel-bvl/$PS_ID" ]; }

pstart; prove
check "prove: a passing run exits 0" rc_is 0
check "prove: it writes one receipt" test "$(receipts)" = 1
check "prove: it prints the Live proof line with the receipt's hash" grep -qE "^Live proof: DEMO-9001 full_vm $(git -C "$PWT" rev-parse HEAD) $(find "$RCPT" -path '*/live/*' -type f -exec sha256sum {} + | cut -d' ' -f1)\$" <<< "$out"
check "prove: the receipt verifies" bash "$REPO_ROOT/scripts/verify/live-receipt.sh" verify --repo "$PWT" --key DEMO-9001 --target full_vm --base "$(git -C "$PWT" rev-parse origin/main)" --tip "$(git -C "$PWT" rev-parse HEAD)"
check "prove: restore and boot run before each side" test "$(vbox_count 'snapshot himmel-bvl-1 restore')" = 3 -a "$(vbox_count 'startvm himmel-bvl-1')" = 3
check "lease: taken after each of the three boots" count_is 'take himmel-bvl-1' 3
check "prove: teardown leaves no session, slot, running clone or copy" all_down
check "prove: Before is the merge base tree with the check of HEAD" test "$(tr '\n' ' ' < "$WORK/seen")" = 'echo v1 echo v2 '
check "prove: runs-on station gets LIVE_VM and LIVE_PORT and a fixed environment" test -n "$(grep -x LIVE_VM "$WORK/checkenv")" -a -n "$(grep -x LIVE_PORT "$WORK/checkenv")" -a -z "$(grep -E '^(BVL_LOG|CLAUDE_PID|HIMMEL_TMP_ROOT)$' "$WORK/checkenv")"

pstart
printf 'echo dirty\n' >> "$PWT/scripts/vm/own.sh"
prove
check "prove: uncommitted file refuses" rc_is 3
git -C "$PWT" checkout -q -- scripts/vm/own.sh
printf 'x\n' > "$PWT/stray"
prove
check "prove: untracked file refuses" rc_is 3
rm "$PWT/stray"
check "prove: a refusal boots nothing again" test "$(vbox_count startvm)" = 1
out=$(loop prove --session "$PS_ID" --key DEMO-9002 --target full_vm 2>&1); rc=$?
check "prove: no check file refuses" test "$rc" -eq 3 -a -n "$(grep 'no live check' <<< "$out")"
out=$(loop prove --session "$PS_ID" --key DEMO-9001 --target tart 2>&1); rc=$?
check "prove: a target of another backend refuses" rc_is 3
pstop

pstart
printf 'echo dirty >> "%s"\n' "$PWT/scripts/vm/own.sh" > "$WORK/mode.before"
prove
check "prove: a worktree that changed after the check is not what is copied" test "$rc" -eq 0 -a "$(tr '\n' ' ' < "$WORK/seen")" = 'echo v1 echo v2 '
git -C "$PWT" checkout -q -- scripts/vm/own.sh

pstart
rm -f "$FAKE_VBOX_STATE"/booting.* "$WORK/gate2"
FAKE_BOOT_WAIT="$WORK/gate2" loop prove --session "$PS_ID" --key DEMO-9001 --target full_vm > "$WORK/rprove.out" 2>&1 &
PROVEPID=$!
BG_PIDS="$BG_PIDS $PROVEPID"
n=0
while [ ! -e "$FAKE_VBOX_STATE/booting.himmel-bvl-1" ] && [ "$n" -lt 200 ]; do sleep 0.1; n=$((n + 1)); done
out=$(CLAUDE_PID="$HOLDER2" loop start --worktree "$PWT" 2>&1); rc=$?
check "start: a slot whose proof is restoring is not taken" test "$rc" -eq 3 -a "$(slot_session himmel-bvl-1)" = "$PS_ID"
: > "$WORK/gate2"
wait "$PROVEPID"; rc=$?
check "prove: the refused second start did not disturb the proof" rc_is 0
rm -f "$FAKE_VBOX_STATE"/booting.*

broken() {
    local label="$1" side="$2" body="$3"
    pstart
    printf '%s\n' "$body" > "$WORK/mode.$side"
    prove
    check "$label" test "$rc" -eq 1 -a "$(receipts)" = 0
    check "$label: the machine is torn down" all_down
}
broken "prove: Before that passes writes no receipt" before "echo 'LIVE-CLAIM holds'; exit 0"
broken "prove: Before exit 127 writes no receipt" before "exit 127"
broken "prove: Before exit 255 writes no receipt" before "echo 'LIVE-CLAIM fails: lost'; exit 255"
broken "prove: Before exit 2 writes no receipt" before "echo 'LIVE-CLAIM fails: usage'; exit 2"
broken "prove: Before exit 1 without a claim line writes no receipt" before "exit 1"
broken "prove: After exit 0 without a claim line writes no receipt" after "exit 0"
broken "prove: failing After writes no receipt" after "echo 'LIVE-CLAIM fails: still'; exit 1"
check "prove: a broken side keeps its output and names it" grep -q 'Output: .*prove-after.log' <<< "$out"

pstart
echo ": > '$WORK/dropfail'" > "$WORK/mode.after"
prove
check "prove: failed teardown writes no receipt" test "$rc" -eq 1 -a "$(receipts)" = 0
check "prove: failed teardown keeps the session for stop" test -e "$SDIR/$PS_ID.json" -a "$(slot_session himmel-bvl-1)" = "$PS_ID"
pstop

pstart
echo "echo \$\$ > '$WORK/hung'; sleep 1000" > "$WORK/mode.before"
rm -f "$WORK/hung"
loop prove --session "$PS_ID" --key DEMO-9001 --target full_vm > "$WORK/hprove.out" 2>&1 &
PROVEPID=$!
BG_PIDS="$BG_PIDS $PROVEPID"
n=0
while [ ! -s "$WORK/hung" ] && [ "$n" -lt 200 ]; do sleep 0.1; n=$((n + 1)); done
loop stop --session "$PS_ID" >/dev/null 2>&1; rc=$?
wait "$PROVEPID" 2>/dev/null
check "stop: a hung prove is ended, torn down and writes no receipt" test "$rc" -eq 0 -a "$(receipts)" = 0
check "stop: a hung prove leaves nothing behind" all_down
check "stop: the hung check is gone" gone_proc "$(cat "$WORK/hung")"

pstart
age_session "$PS_ID"
prove
check "limit: prove after it exits 4" rc_is 4
pstop

pstart
sed "s/\"started\": \"[0-9]*\"/\"started\": \"$(($(date +%s) - 45))\"/; s/\"max_minutes\": \"[0-9]*\"/\"max_minutes\": \"1\"/" "$SDIR/$PS_ID.json" > "$SDIR/$PS_ID.json.new" && mv "$SDIR/$PS_ID.json.new" "$SDIR/$PS_ID.json"
echo 'sleep 100' > "$WORK/mode.before"
T0=$SECONDS
prove
check "limit: prove gives its sides only the time left" test "$rc" -eq 1 -a $((SECONDS - T0)) -lt 60 -a -n "$(grep 'exit 124' <<< "$out")"
pstop

PS_ID=$(loop start --vm vm1 --worktree "$PWT")
prove
check "prove: a session on a registered VM refuses" test "$rc" -eq 3 -a -e "$SDIR/$PS_ID.json"
loop stop --session "$PS_ID" >/dev/null 2>&1

write_check guest
pcommit guest-check
pstart; : > "$BVL_LOG"; prove
check "prove: runs-on guest uses guest-exec" test "$rc" -eq 0 -a "$(count gexec)" -ge 2
[ "$rc" -eq 0 ] || { echo "rc=$rc"; printf '%s\n' "$out"; cat "$SDIR"/*-prove-*.log 2>/dev/null; }

for bad in nowhere ''; do
    write_check "$bad"
    pcommit "runs-on ${bad:-empty}"
    pstart; prove
    check "prove: ${bad:+unknown}${bad:-missing} runs-on refuses" test "$rc" -eq 3 -a "$(receipts)" = 0
    pstop
done
write_check station
pcommit station-check

pstart
printf 'S=1\n' > "$PWT/.env.committed"
git -C "$PWT" add -f .env.committed
git -C "$PWT" commit -qm secret
prove
check "prove: a committed secret name refuses" test "$rc" -eq 3 -a -n "$(grep '\.env\.committed' <<< "$out")" -a "$(receipts)" = 0
git -C "$PWT" reset -q --hard HEAD~1
pstop

PDOC="$WORK/pdoc"
git -C "$PP" worktree add -q -b feat/docs "$PDOC"
mkdir -p "$PDOC/${CHECKP%/*}"
cp "$PWT/$CHECKP" "$PDOC/$CHECKP"
printf 'doc\n' > "$PDOC/README.md"
git -C "$PDOC" add -A
git -C "$PDOC" commit -qm docs
PS_ID=$(loop start --worktree "$PDOC")
prove
check "prove: a change with no runtime path refuses" test "$rc" -eq 3 -a -n "$(grep 'no runtime file' <<< "$out")"
pstop

cat > "$WORK/bin/tart" <<STUB
#!/usr/bin/env bash
echo "tart \$*" >> '$BVL_LOG'
case "\$1" in
    list) n=\$(cat '$WORK/tart-running' 2>/dev/null || echo 1)
          printf '['; i=0; while [ \$i -lt \$n ]; do [ \$i = 0 ] || printf ,; printf '{"State":"running"}'; i=\$((i + 1)); done; printf ']\n' ;;
    ip) echo 127.0.0.1 ;;
esac
exit 0
STUB
CHECKT=scripts/evidence/drivers/live/himmel/9001-tart.sh
cp "$PWT/$CHECKP" "$PWT/$CHECKT"
pcommit tart-check
export HIMMEL_BVL_TART_IMAGE=vanilla-image
tstart() { : > "$BVL_LOG"; rm -rf "$RCPT" "$WORK"/mode.*; PS_ID=$(loop start --vm tvm --worktree "$PWT" --target tart); }
tprove() { out=$(loop prove --session "$PS_ID" --key DEMO-9001 --target tart 2>&1); rc=$?; }
tstart; tprove
check "prove: tart passes" test "$rc" -eq 0 -a "$(receipts)" = 1
check "prove: tart clones the image for each side" test "$(grep -c '^tart clone vanilla-image tvm-bvl-' "$BVL_LOG")" = 2
check "prove: tart deletes the clone" test "$(grep -c '^tart delete tvm-bvl-' "$BVL_LOG")" = 2 -a ! -e "$SDIR/$PS_ID.tartclone" -a -z "$(slot_session tvm)"
tstart
echo 2 > "$WORK/tart-running"
tprove
check "start: tart refuses at two running guests" test "$rc" -eq 3 -a "$(grep -c '^tart clone' "$BVL_LOG")" = 0 -a "$(receipts)" = 0
rm -f "$WORK/tart-running"
loop stop --session "$PS_ID" >/dev/null 2>&1; rm -f "$SLOTD/tvm/session"
unset HIMMEL_BVL_TART_IMAGE

mkdir -p "$WORK/livebin"
cat > "$WORK/livebin/ssh" <<STUB
#!/usr/bin/env bash
while [ \$# -gt 1 ]; do case "\$1" in -i | -p | -o) shift 2 ;; *@*) break ;; *) shift ;; esac; done
shift
cd '$GUEST' || exit 255
if [ -t 0 ]; then HOME='$GUEST' bash -c "\$1"; else cat | HOME='$GUEST' bash -c "\$1"; fi
STUB
cat > "$WORK/livebin/uv" <<STUB
#!/usr/bin/env bash
while [ \$# -gt 0 ] && [ "\$1" != -- ]; do shift; done
shift
cd '$GUEST' && HOME='$GUEST' bash -c "\$*"
STUB
chmod +x "$WORK/livebin/ssh" "$WORK/livebin/uv"
LP="$WORK/lprimary"
git init -q -b main "$LP"
git -C "$LP" config user.email t@example.invalid
git -C "$LP" config user.name t
mkdir -p "$LP/scripts"
cp -R "$REPO_ROOT/scripts/vm" "$REPO_ROOT/scripts/lib" "$LP/scripts/"
sed 's/prove_secrets/absent_on_the_base/g' "$SCRIPT" > "$LP/scripts/vm/builder-vm-loop.sh"
git -C "$LP" add -A
git -C "$LP" commit -qm base
git -C "$LP" update-ref refs/remotes/origin/main HEAD
LWT="$WORK/lwt"
git -C "$LP" worktree add -q -b feat/l "$LWT"
CHECKL=scripts/evidence/drivers/live/himmel/13102-full_vm.sh
mkdir -p "$LWT/${CHECKL%/*}"
cp "$REPO_ROOT/$CHECKL" "$LWT/$CHECKL"
cp "$SCRIPT" "$LWT/scripts/vm/builder-vm-loop.sh"
git -C "$LWT" add -A
git -C "$LWT" commit -qm change
rm -rf "$RCPT"
PS_ID=$(PATH="$WORK/livebin:$PATH" loop start --worktree "$LWT")
out=$(PATH="$WORK/livebin:$PATH" loop prove --session "$PS_ID" --key DEMO-13102 --target full_vm 2>&1); rc=$?
check "live check: committed 13102-full_vm.sh fails on the old tree and holds on the new one" test "$rc" -eq 0 -a "$(receipts)" = 1
[ "$rc" -eq 0 ] || { printf '%s\n' "$out"; cat "$SDIR"/*-prove-*.log 2>/dev/null; }
sed "s|^TREE=.*|&\nbash \"\$TREE/scripts/vm/builder-vm-loop.sh\" start --worktree '$LWT' >/dev/null 2>\&1; echo \$? >> '$WORK/startrc'; exit 3|" "$REPO_ROOT/$CHECKL" > "$LWT/$CHECKL"
git -C "$LWT" commit -qam calls-start
rm -rf "$RCPT"
PS_ID=$(PATH="$WORK/livebin:$PATH" loop start --worktree "$LWT")
out=$(PATH="$WORK/livebin:$PATH" loop prove --session "$PS_ID" --key DEMO-13102 --target full_vm 2>&1); rc=$?
check "live check: a check that calls start sees exit 3 and gets no receipt" test "$rc" -eq 1 -a "$(head -n 1 "$WORK/startrc")" = 3 -a "$(receipts)" = 0
export HIMMEL_VM_BVL_MAX=2

check "lib: the header names every exit code" test -n "$(head -n 4 "$SCRIPT" | grep -E '^# .*Exit:.* 2 .* 3 .* 4 .* 1 ')"
check "the script has no literal tmp path" test -z "$(grep -nE '(^|[^A-Za-z0-9_./}])/(tmp|var/tmp)([^A-Za-z0-9_-]|$)' "$SCRIPT")"
check "the script has no secret list of its own" test -z "$(grep -n 'secret_path' "$SCRIPT")"
sys_bash_ver="$(/bin/bash --version 2>/dev/null | head -n 1)"
if [ -x /bin/bash ] && [[ "$sys_bash_ver" == *'version 3'* ]]; then
    check "the script parses under bash 3.2" /bin/bash -n "$SCRIPT"
else
    check "the script parses under bash" bash -n "$SCRIPT"
fi

echo "builder-vm-loop: $((CASES - FAILED)) passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
