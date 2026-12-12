#!/usr/bin/env bash
# standalone-cli: operator — install a pinned T3 Code build on a leased pool clone and run the t3-compact vacuum drill there
# t3code-on-vm.sh - leases a clone through t3-lifecycle-vm.sh, installs the pinned build, seeds a home with t3 thread start/send, drills himmelctl t3-compact vacuum (holders, low space, doctor under its lock, restore) as a guest user started without PAM, then restores the clone.
# Usage: t3code-on-vm.sh [--vm NAME] [--head SHA] | --selftest | Exit: 0 drill passed; 1 a drill check failed; 2 usage; 3 no free clone; 4 setup failed.
set -uo pipefail

TC_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=t3-lifecycle-vm.sh
. "$TC_HERE/t3-lifecycle-vm.sh"

TC_VERSION="0.1.16-nightly.20261212.6106"
TC_SHA256="3549a85885f2ddcffd48f94795d997d248ae452379c92359e44458ec712504e6"
TC_USER="t3proof"
TC_UP=0

tc_say() { printf 't3code-on-vm: %s\n' "$*" >&2; }

tc_setup_script() {
    printf 'U=%q TREE=%q\n' "$TC_USER" "$1"
    cat <<'EOF'
set -euo pipefail
if ! command -v sqlite3 >/dev/null; then
    if command -v pacman >/dev/null; then sudo -n pacman -Sy --noconfirm sqlite >/dev/null
    else sudo -n apt-get update -q >/dev/null && sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install -y -q sqlite3 >/dev/null; fi
fi
id "$U" >/dev/null 2>&1 || sudo -n useradd -m -s /bin/bash "$U"
sudo -n rm -rf "/home/$U/himmel"
sudo -n cp -R "$TREE" "/home/$U/himmel"
sudo -n install -d "/home/$U/stub"
printf '#!/bin/sh\necho inactive\n' | sudo -n tee "/home/$U/stub/systemctl" >/dev/null
sudo -n chmod 755 "/home/$U/stub/systemctl"
sudo -n chown -R "$U:" "/home/$U"
EOF
}

tc_drill_script() {
    printf 'V=%q SHA=%q\n' "$TC_VERSION" "$TC_SHA256"
    cat <<'EOF'
set -euo pipefail
B="$HOME/.t3"
T="$B/bin/t3"
D="$B/userdata/statev2.sqlite"
BACKUPS="$HOME/.himmel/state/t3-compact/backups"
REAL="$B/runtime/versions/$V/t3"
SERVER=""

say() { printf '== %s\n' "$*"; }
fail() { printf 'DRILL FAIL: %s\n' "$*"; exit 1; }
vacuum() { node "$HOME/himmel/scripts/himmelctl/bin.js" t3-compact vacuum; }

stop_server() {
    [ -z "$SERVER" ] || kill "$SERVER" 2>/dev/null || true
    SERVER=""
    for _ in $(seq 1 30); do
        pgrep -u "$(id -u)" -f "runtime/versions" >/dev/null || return 0
        pkill -u "$(id -u)" -f "runtime/versions" || true
        sleep 1
    done
    fail "T3 processes would not stop"
}
trap stop_server EXIT

start_server() {
    : >"$HOME/serve.log"
    "$T" serve --base-dir "$B" --port 3773 --no-browser >"$HOME/serve.log" 2>&1 </dev/null &
    SERVER=$!
    for _ in $(seq 1 180); do
        grep -q "Listening on" "$HOME/serve.log" && return 0
        sleep 1
    done
    fail "t3 serve did not listen: $(tail -n 5 "$HOME/serve.log")"
}

fragment() {
    sqlite3 "$D" "PRAGMA journal_mode=DELETE; PRAGMA auto_vacuum=NONE; VACUUM; PRAGMA journal_mode=WAL;" >/dev/null
}

refused() {
    local want="$1" out rc=0
    out="$(vacuum </dev/null 2>&1)" || rc=$?
    printf '%s\n' "$out"
    [ "$rc" -eq 1 ] || fail "vacuum exited $rc, wanted a refusal"
    grep -q -- "$want" <<<"$out" || fail "the refusal does not say: $want"
}

phase_seed() {
    say "install T3 Code $V"
    mkdir -p "$B/runtime/versions/$V" "$B/bin"
    curl -fsSL -o "$HOME/t3.tar.gz" "https://github.com/pingdotgg/t3code/releases/download/v$V/t3-$V-linux-x64.tar.gz"
    echo "$SHA  $HOME/t3.tar.gz" | sha256sum -c -
    tar -xf "$HOME/t3.tar.gz" -C "$B/runtime/versions/$V" --strip-components=1
    printf '%s\n' "$V" >"$B/runtime/versions/$V/.install-complete"
    ln -sfn "$REAL" "$T"
    "$T" --version
    say "seed the home through t3 thread start and send"
    mkdir -p "$HOME/seed-project"
    git -C "$HOME/seed-project" init -q
    git -C "$HOME/seed-project" -c user.name=t3 -c user.email=t3@himmel.invalid commit -q --allow-empty -m seed
    start_server
    "$T" project add "$HOME/seed-project"
    local id
    id="$("$T" thread start --base-dir "$B" --provider claudeAgent --model claude-haiku-4-5 --json "$HOME/seed-project" "seed message one" | jq -r .threadId)"
    "$T" thread send --base-dir "$B" "$id" "seed message two"
    printf '%s\n' "$id" >"$HOME/thread-id"
    say "refusal: a running T3 server holds the database"
    refused "the database is open in pid"
    [ ! -d "$BACKUPS" ] || [ -z "$(ls -A "$BACKUPS")" ] || fail "a backup was taken while T3 held the database"
    stop_server
    say "refusal: an injected sqlite3 -readonly holder"
    mkfifo "$HOME/holder.fifo"
    sqlite3 -readonly "$D" <"$HOME/holder.fifo" >/dev/null &
    local holder=$!
    exec 9>"$HOME/holder.fifo"
    sleep 1
    refused "the database is open in pid $holder"
    exec 9>&-
    wait "$holder"
    rm -f "$HOME/holder.fifo"
}

phase_lowspace() {
    say "refusal: the backup filesystem is too small"
    refused "not enough space on the backup filesystem"
}

phase_doctor() {
    say "test setup on this clone: live filler, freed pages, and no automatic shrinking so T3 recommends compaction"
    sqlite3 "$D" "CREATE TABLE himmel_filler(b); WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM c WHERE i<700) INSERT INTO himmel_filler SELECT randomblob(1048576) FROM c;"
    fragment
    sqlite3 "$D" "DELETE FROM himmel_filler WHERE rowid <= 100;"
    say "doctor --dry-run then --fix, and T3 started while doctor holds the lock"
    printf 'y\n' | vacuum >"$HOME/vacuum.log" 2>&1 &
    local job=$! pid="" locked="" rc=0 served=0
    for _ in $(seq 1 6000); do
        pid="$(pgrep -u "$(id -u)" -f "doctor --base-dir .* --fix" | head -n 1 || true)"
        if [ -n "$pid" ] && grep -q "server-owner.sqlite" <<<"$(ls -l "/proc/$pid/fd" 2>/dev/null || true)"; then locked=1; break; fi
        kill -0 "$job" 2>/dev/null || break
        sleep 0.05
    done
    if [ -n "$locked" ]; then
        timeout 60 "$T" serve --base-dir "$B" --port 3774 --no-browser >"$HOME/serve-locked.log" 2>&1 </dev/null || served=$? # gnu-ok: runs only inside the Linux guest
        kill -0 "$pid" 2>/dev/null && say "doctor was still running when serve returned" || say "doctor had finished when serve returned"
        say "t3 serve during doctor exited $served:"
        grep -v -i token "$HOME/serve-locked.log" | grep -i -E "error|already|in use|lock" | head -n 3 | cut -c1-200
    fi
    rc=0
    wait "$job" || rc=$?
    cat "$HOME/vacuum.log"
    [ -n "$locked" ] || fail "never saw doctor --fix holding the server home lock"
    [ "$served" -ne 0 ] && grep -q "ServerAlreadyRunningError" "$HOME/serve-locked.log" || fail "T3 was not refused by the server home lock (serve exited $served)"
    [ "$rc" -eq 0 ] || fail "vacuum exited $rc"
    grep -q "Dry run: nothing changed" "$HOME/vacuum.log" || fail "no dry run"
    grep -q "result: doctor --fix ran; reclaimed [1-9]" "$HOME/vacuum.log" || fail "doctor --fix reclaimed nothing"
    grep -q "quick_check $D: ok" "$HOME/vacuum.log" || fail "quick_check did not print ok"
}

phase_restore() {
    say "restore drill: a doctor --fix that damages the database and dies"
    rm -rf "$BACKUPS"
    sqlite3 "$D" "DROP TABLE himmel_filler;"
    fragment
    rm -f "$T"
    printf '#!/bin/sh\ncase "$*" in *--fix*) printf damaged | dd of=%s conv=notrunc status=none; exit 1 ;; esac\nexec %s "$@"\n' "$D" "$REAL" >"$T"
    chmod 755 "$T"
    local rc=0 commands out
    out="$(printf 'y\n' | vacuum 2>&1)" || rc=$?
    printf '%s\n' "$out"
    [ "$rc" -eq 1 ] || fail "vacuum exited $rc on a failed doctor"
    if sqlite3 -readonly "$D" "PRAGMA quick_check;" >/dev/null 2>&1; then fail "the database was not damaged"; fi
    commands="$(grep -E '^  (cp|rm|sqlite3) ' <<<"$out")" || fail "no restore commands printed"
    say "running the printed restore commands"
    out="$(sh -ec "$commands")" || fail "the restore commands failed"
    printf '%s\n' "$out"
    [ "$out" = ok ] || fail "quick_check after restore did not print ok"
    ln -sfn "$REAL" "$T"
    start_server
    local ids
    ids="$("$T" thread list --base-dir "$B" --project "$HOME/seed-project" --json | jq -r '.[].threadId')"
    grep -qxF "$(cat "$HOME/thread-id")" <<<"$ids" || fail "the seeded thread is gone after restore"
    say "T3 starts on the restored database and lists the seeded thread"
}

"phase_$1"
EOF
}

tc_selftest() {
    local bad=0
    [[ $TC_SHA256 =~ ^[0-9a-f]{64}$ ]] || { tc_say "the pinned sha256 is not 64 hex digits"; bad=1; }
    [[ $TC_VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.]+)?$ ]] || { tc_say "the pinned version is not a version"; bad=1; }
    tc_setup_script /x | bash -n || { tc_say "the guest setup script does not parse"; bad=1; }
    tc_drill_script | bash -n || { tc_say "the guest drill script does not parse"; bad=1; }
    [ "$bad" -eq 0 ] && echo "t3code-on-vm: selftest ok (T3 Code $TC_VERSION)"
    return "$bad"
}

tc_cleanup() {
    local rc=$?
    if [ "$TC_UP" = 1 ]; then
        mux_reset
        vbox_py 'vbox.power_off(sys.argv[1], graceful=False)' "$VM" >/dev/null 2>&1
        ( vm_restore "$BASE_SNAPSHOT" ) >/dev/null 2>&1 || { tc_say "WARNING: could not restore $VM to $BASE_SNAPSHOT"; [ "$rc" -ne 0 ] || rc=4; }
    fi
    be_release
    exit "$rc"
}

tc_phase() {
    vexec "sudo -n setpriv --reuid=$TC_USER --regid=$TC_USER --init-groups env -i HOME=/home/$TC_USER USER=$TC_USER PATH=/home/$TC_USER/stub:/usr/bin:/bin bash /home/$TC_USER/drill.sh $1"
}

tc_mount() {
    local dir="/home/$TC_USER/.himmel/state/t3-compact/backups"
    if [ "$1" = on ]; then
        vexec "sudo -n setpriv --reuid=$TC_USER --regid=$TC_USER --init-groups mkdir -p $dir && sudo -n mount -t tmpfs -o size=64k,mode=0700,uid=\$(id -u $TC_USER),gid=\$(id -g $TC_USER) tmpfs $dir"
    else
        vexec "sudo -n umount $dir"
    fi
}

tc_run() {
    local head="$1" tree
    trap tc_cleanup EXIT
    trap 'exit 143' HUP INT TERM
    tree="$(extract_tree "$REPO_ROOT" "$head")" || return 4
    TMP_DIRS+=("$tree")
    be_acquire linux-arch || return 3
    load_vm_clone || return 4
    CLONE_NAME="$VM"
    export CLONE_NAME
    vm_conn
    pick_vm "$VM" >/dev/null || return 3
    TC_UP=1
    lx_up "$BASE_SNAPSHOT" || return 4
    lease take "$VM" >/dev/null || return 3
    # shellcheck disable=SC2034
    LEASED=1
    guest_tree_set || return 4
    os_release
    [ -z "$(BE=linux-arch arch_note)" ] || tc_say "ARCH-UNAVAILABLE: $VM runs $OS_ID $OS_VER, so this run is NOT Arch coverage"
    printf 'vm=%s os=%s %s head=%s t3=%s\n' "$VM" "$OS_ID" "$OS_VER" "$head" "$TC_VERSION"
    stage_tree "$tree" || return 4
    vexec "$(tc_setup_script "$GUEST_TREE")" || { tc_say "guest setup failed"; return 4; }
    vmux "sudo -n tee /home/$TC_USER/drill.sh >/dev/null" < <(tc_drill_script) || return 4
    tc_phase seed || return 1
    tc_mount on || return 4
    tc_phase lowspace || return 1
    tc_mount off || return 4
    tc_phase doctor || return 1
    tc_phase restore || return 1
    echo "t3code-on-vm: DRILL PASS"
}

# shellcheck disable=SC2034
tc_main() {
    local head=""
    # shellcheck disable=SC2034
    WANT_VM=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --vm) [ $# -ge 2 ] || { tc_say "--vm needs a value"; return 2; }; WANT_VM="$2"; shift ;;
            --head) [ $# -ge 2 ] || { tc_say "--head needs a value"; return 2; }; head="$2"; shift ;;
            --selftest) tc_selftest; return ;;
            *) tc_say "unknown argument: $1"; return 2 ;;
        esac
        shift
    done
    head="$(git -C "$REPO_ROOT" rev-parse "${head:-HEAD}" 2>/dev/null)" || { tc_say "cannot resolve the head"; return 2; }
    tc_run "$head"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then tc_main "$@"; fi
