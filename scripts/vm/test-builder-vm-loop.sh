#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
# test-builder-vm-loop.sh - hermetic coverage for builder-vm-loop.sh: fake lease, guest-exec and ssh run the "guest" in a local folder.
# Usage: bash scripts/vm/test-builder-vm-loop.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/vm/builder-vm-loop.sh"
ROOT="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp}"
mkdir -p "$ROOT" || exit 1
WORK="$(mktemp -d "$ROOT/bvl-test.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT

GUEST="$WORK/guest"
mkdir -p "$WORK/bin" "$GUEST"
cat > "$WORK/bin/lease" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$BVL_LOG"
case "$1" in
    take) exit "${BVL_TAKE_RC:-0}" ;;
    drop) exit "${BVL_DROP_RC:-0}" ;;
    port) echo 2222 ;;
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
if [ -t 0 ]; then HOME="$BVL_GUEST" bash -c "$1"; else cat | HOME="$BVL_GUEST" bash -c "$1"; fi
STUB
chmod +x "$WORK/bin/lease" "$WORK/bin/gexec" "$WORK/bin/ssh"

export BVL_LOG="$WORK/log" BVL_GUEST="$GUEST" HIMMEL_TMP_ROOT="$WORK/tmproot"
printf '{"vm1": {"user": "himmel"}}\n' > "$WORK/vms.json"
unset HIMMEL_BVL_GUEST_USER
export HIMMEL_BVL_VMS_JSON="$WORK/vms.json"
export HIMMEL_BVL_LEASE="$WORK/bin/lease" HIMMEL_BVL_GUEST_EXEC="$WORK/bin/gexec"
export PATH="$WORK/bin:$PATH"
: > "$BVL_LOG"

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
loop() { bash "$SCRIPT" "$@"; }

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

out=$(loop start --vm vm1 --worktree "$PRIMARY" 2>&1); rc=$?
check "the primary checkout on main is refused (3)" rc_is 3
check "a refusal names the primary checkout" grep -q 'primary checkout' <<< "$out"
check "a refusal takes no lease" count_is take 0

P2="$WORK/primary2"
git init -q -b main "$P2"
git -C "$P2" -c user.email=t@example.invalid -c user.name=t commit -q --allow-empty -m init
git -C "$P2" checkout -q --detach
git -C "$P2" worktree add -q "$WORK/wt-main" main
out=$(loop start --vm vm1 --worktree "$WORK/wt-main" 2>&1); rc=$?
check "a linked worktree on main is refused (3)" rc_is 3

out=$(loop start --vm vm1 --worktree "$WORK/not-here" 2>&1); rc=$?
check "a missing worktree path is refused (3)" rc_is 3

printf 'echo new-untracked\n' > "$WT/fresh.sh"
printf 'SECRET=1\n' > "$WT/.env"
printf '{}\n' > "$WT/x.local.json"
printf 'TOKEN=1\n' > "$WT/.npmrc"
printf 'dash\n' > "$WT/-n"
printf 'pad\n' > "$WT/ lead "
printf 'exit 1\n' > "$WT/probe.sh"
sess=$(loop start --vm vm1 --worktree "$WT"); rc=$?
check "start succeeds on a feature worktree" rc_is 0
check "start prints a session id" test -n "$sess"
check "start took exactly one lease" count_is take 1
check "the state file is under HIMMEL_TMP_ROOT" test -f "$HIMMEL_TMP_ROOT/builder-vm-loop/$sess.json"
G="$GUEST/himmel-bvl/$sess"
check "a tracked file is staged" test -f "$G/keep.txt"
check "an untracked file is staged" test -f "$G/fresh.sh"
check "an uncommitted edit is staged" has 'exit 1' "$G/probe.sh"
check "a gitignored secret is not staged" missing "$G/.env"
check "a *.local.json file is not staged" missing "$G/x.local.json"
check "an .npmrc token file is not staged" missing "$G/.npmrc"
check "a file named like a tar option is staged as a file" test -f "$G/-n"
check "a file name with edge spaces is staged verbatim" test -f "$G/ lead "

out=$(loop run --session "$sess" -- bash probe.sh); rc=$?
check "run returns the failing exit code" rc_is 1
out=$(loop run --session "$sess" -- bash -c 'exit 7'); rc=$?
check "run returns the exact exit code (7)" rc_is 7
out=$(loop run --session "$sess" -- printf '%s|%s' 'a b' "c'd"); rc=$?
check "run keeps argument boundaries" test "$out" = "a b|c'd"
check "run goes through guest-exec on vbox" test "$(count gexec)" -ge 3
out=$(loop run --session "$sess" -- pwd); rc=$?
check "run starts inside the staged checkout" test "$out" = "$G"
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
check "sync removes every deleted file, not just the first" test ! -e "$G/gone1.txt" -a ! -e "$G/gone2.txt" -a ! -e "$G/gone3.txt"
check "sync stages the edit" has fixed "$G/probe.sh"
check "sync removes a deleted file" missing "$G/keep.txt"
out=$(loop sync --session "$sess"); rc=$?
check "a no-change sync copies nothing" grep -q 'synced 0 changed, 0 removed' <<< "$out"
out=$(loop run --session "$sess" -- bash probe.sh); rc=$?
check "run passes after the edit" rc_is 0
check "the passing run printed the new output" test "$out" = fixed
check "the whole loop took still one lease" count_is take 1
check "no lease drop before stop" count_is drop 0

loop stop --session "$sess"; rc=$?
check "stop succeeds" rc_is 0
check "stop drops the lease once" count_is drop 1
check "stop cleans the guest checkout" missing "$G"
check "stop removes the state file" missing "$HIMMEL_TMP_ROOT/builder-vm-loop/$sess.json"
out=$(loop run --session "$sess" -- true 2>&1); rc=$?
check "a stopped session cannot run" rc_is 1
out=$(loop sync --session 'x;y' 2>&1); rc=$?
check "a session id with metacharacters exits 2" rc_is 2

: > "$BVL_LOG"
out=$(BVL_TAKE_RC=1 loop start --vm vm1 --worktree "$WT" 2>&1); rc=$?
check "a failed lease take fails start" rc_is 1
check "a failed take leaves no state file" test -z "$(ls "$HIMMEL_TMP_ROOT/builder-vm-loop" 2>/dev/null)"

: > "$BVL_LOG"
out=$(BVL_SSH_FAIL=1 loop start --vm vm1 --worktree "$WT" 2>&1); rc=$?
check "an unreachable guest fails start" rc_is 1
check "a staging failure drops the lease" count_is drop 1
check "a staging failure leaves no state file" test -z "$(ls "$HIMMEL_TMP_ROOT/builder-vm-loop"/*.json 2>/dev/null)"

: > "$BVL_LOG"
sess=$(loop start --vm vm1 --worktree "$WT"); rc=$?
out=$(BVL_DROP_RC=1 loop stop --session "$sess" 2>&1); rc=$?
check "a failed lease drop fails stop" rc_is 1
check "a failed lease drop keeps the session for a retry" test -f "$HIMMEL_TMP_ROOT/builder-vm-loop/$sess.json"
loop stop --session "$sess"; rc=$?
check "a retried stop succeeds and removes the session" rc_is 0
check "the retried stop removed the state file" missing "$HIMMEL_TMP_ROOT/builder-vm-loop/$sess.json"

: > "$BVL_LOG"
printf '#!/usr/bin/env bash\necho 127.0.0.1\n' > "$WORK/bin/tart"
chmod +x "$WORK/bin/tart"
export HIMMEL_BVL_TART="$WORK/bin/tart"
sess=$(loop start --vm tvm --worktree "$WT" --target tart); rc=$?
check "a tart target starts" rc_is 0
check "a tart target takes no vbox lease" count_is take 0
out=$(loop run --session "$sess" -- bash probe.sh); rc=$?
check "a tart run goes over ssh, not guest-exec" test "$out" = fixed
check "a tart run never calls guest-exec" count_is gexec 0
loop stop --session "$sess"; rc=$?
check "a tart stop drops no lease" count_is drop 0

check "the script has no literal tmp path" test -z "$(grep -nE '(^|[^A-Za-z0-9_./}])/(tmp|var/tmp)([^A-Za-z0-9_-]|$)' "$SCRIPT")"
sys_bash_ver="$(/bin/bash --version 2>/dev/null | head -n 1)"
if [ -x /bin/bash ] && [[ "$sys_bash_ver" == *'version 3'* ]]; then
    check "the script parses under bash 3.2" /bin/bash -n "$SCRIPT"
else
    check "the script parses under bash" bash -n "$SCRIPT"
fi

echo "builder-vm-loop: $((CASES - FAILED)) passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
