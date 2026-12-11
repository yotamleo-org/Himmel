#!/usr/bin/env bash
# Promise: a T2 run never exposes host secrets or sockets to a container, and never passes a failed install, doctor or uninstall.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1
root="$(git -C "$here" rev-parse --show-toplevel)" || exit 1
t2="$here/t2-podman.sh"

if [ "$(uname -s)" != Linux ] || ! command -v podman >/dev/null 2>&1 \
    || [ "$(podman info --format '{{.Host.Security.Rootless}}' 2>/dev/null)" != true ]; then
    echo "SKIP: test-t2-podman needs rootless podman on Linux"
    exit 0
fi

# shellcheck source=../lib/himmel-tmp.sh
. "$root/scripts/lib/himmel-tmp.sh" || exit 1
work="$(himmel_tmp_mkdir test-t2-podman)" || exit 1
trap 'rm -rf "$work"' EXIT
export GIT_AUTHOR_NAME=t2-test GIT_AUTHOR_EMAIL=t2-test@example.invalid
export GIT_COMMITTER_NAME=t2-test GIT_COMMITTER_EMAIL=t2-test@example.invalid

failures=0
ok() { echo "PASS: $1"; }
bad() {
    echo "FAIL: $1" >&2
    [ -z "${2:-}" ] || cat "$2" >&2 # read-sink-ok: every caller passes a log this test wrote under its own scratch dir
    failures=$((failures + 1))
}

fixture() {
    git init -q "$1" && printf 'tracked\n' > "$1/tracked.txt" && git -C "$1" add tracked.txt \
        && git -C "$1" -c core.hooksPath=/dev/null commit -qm fixture
}

fixture "$work/committed" || exit 1
printf 'CANARY=planted\n' > "$work/committed/.env"
git -C "$work/committed" add -f .env && git -C "$work/committed" -c core.hooksPath=/dev/null commit -qm env || exit 1
HIMMEL_VERIFY_DIR="$work/v-refuse" bash "$t2" --distro ubuntu --src "$work/committed" --cmd true >"$work/refuse.log" 2>&1
rc=$?
if [ "$rc" = 2 ] && grep -q '^REFUSING: .env' "$work/refuse.log" && ! grep -q 'image .* ready' "$work/refuse.log" \
    && [ ! -e "$work/v-refuse" ]; then
    ok "a committed .env is refused before any mount"
else
    bad "committed .env not refused (rc=$rc)" "$work/refuse.log"
fi

fixture "$work/dirty" || exit 1
printf 'gone\n' > "$work/dirty/gone.txt"
git -C "$work/dirty" add gone.txt && git -C "$work/dirty" -c core.hooksPath=/dev/null commit -qm gone \
    && git -C "$work/dirty" rm -q gone.txt || exit 1
printf 'stale\n' > "$work/dirty/dropped.txt"
git -C "$work/dirty" add dropped.txt && git -C "$work/dirty" -c core.hooksPath=/dev/null commit -qm dropped \
    && git -C "$work/dirty" rm -q --cached dropped.txt || exit 1
printf 'dropped.txt\n' >> "$work/dirty/.git/info/exclude"
printf 'CANARY=planted\n' > "$work/dirty/.env"
printf 'untracked\n' > "$work/dirty/new.txt"
if HIMMEL_VERIFY_DIR="$work/v-dirty" bash "$t2" --distro ubuntu --src "$work/dirty" --dirty \
    --cmd 'test -e /src/tracked.txt && test -e /src/new.txt && test ! -e /src/.env && test ! -e /work/himmel/.env && test ! -e /src/gone.txt && test ! -e /src/dropped.txt && echo T2-ENV-ABSENT' \
    >"$work/dirty.log" 2>&1 && grep -qx 'T2-ENV-ABSENT' "$work/dirty.log"; then
    ok "an untracked .env and a git-removed file never reach /src; other dirty files do"
else
    bad "dirty staging leaked .env or lost files" "$work/dirty.log"
fi

fixture "$work/linked" || exit 1
mkdir -p "$work/outside" "$work/linked/scripts" || exit 1
printf '{}\n' > "$work/outside/package.json"
printf '{}\n' > "$work/outside/package-lock.json"
ln -s "$work/outside" "$work/linked/scripts/jira" || exit 1
git -C "$work/linked" add scripts && git -C "$work/linked" -c core.hooksPath=/dev/null commit -qm link || exit 1
HIMMEL_VERIFY_DIR="$work/v-linked" bash "$t2" --distro ubuntu --src "$work/linked" --cmd true >"$work/linked.log" 2>&1
rc=$?
if [ "$rc" = 2 ] && grep -q 'jira package manifests must stay inside the staged tree' "$work/linked.log"; then
    ok "a manifest folder linked outside the staged tree is refused"
else
    bad "a linked manifest folder reached the image build (rc=$rc)" "$work/linked.log"
fi

fixture "$work/crash" || exit 1
mkdir "$work/crash/scripts" || exit 1
printf 'exit 0\n' > "$work/crash/scripts/setup.sh"
printf 'exit 3\n' > "$work/crash/scripts/himmel-doctor.sh"
printf 'exit 0\n' > "$work/crash/scripts/uninstall.sh"
git -C "$work/crash" add scripts && git -C "$work/crash" -c core.hooksPath=/dev/null commit -qm scripts || exit 1
HIMMEL_VERIFY_DIR="$work/v-crash" bash "$t2" --distro ubuntu --src "$work/crash" >"$work/crash.log" 2>&1
rc=$?
if [ "$rc" = 1 ] && jq -e '.rc_head != 0 and .doctor_fail_count == -1' "$work"/v-crash/*/t2-ubuntu.json >/dev/null; then
    ok "a doctor that crashes without output fails the run"
else
    bad "a crashed doctor passed (rc=$rc)" "$work/crash.log"
fi

# shellcheck disable=SC2016
probe() {
    printf 'for p in /run/dbus /run/podman /var/run/docker.sock %q /work/home/.claude /work/home/.local/share/keyrings /work/home/.gitconfig; do [ ! -e "$p" ] || { echo "T2-EXPOSED $p"; exit 1; }; done\n' "$1"
    printf '%s\n' \
        'if [ -n "$(ls -A /run/user 2>/dev/null)" ] || grep -q " /run/user" /proc/self/mountinfo; then echo "T2-EXPOSED /run/user"; exit 1; fi' \
        'if env | grep -E "^(DBUS_SESSION_BUS_ADDRESS|XDG_RUNTIME_DIR|SSH_AUTH_SOCK)="; then exit 1; fi' \
        's=$(find / \( -path /proc -o -path /sys \) -prune -o -type s -print 2>/dev/null); [ -z "$s" ] || { echo "T2-EXPOSED socket $s"; exit 1; }' \
        'n=$(ls /sys/class/net); [ "$n" = lo ] || { echo "T2-EXPOSED net $n"; exit 1; }' \
        'echo T2-ISOLATED'
}

HIMMEL_VERIFY_DIR="$work/v-red" bash "$t2" --distro ubuntu --cmd "$(probe /src)" >"$work/red.log" 2>&1
rc=$?
if [ "$rc" = 1 ] && grep -qx 'T2-EXPOSED /src' "$work/red.log"; then
    ok "the isolation probe reports an exposed path (red control)"
else
    bad "isolation probe cannot fail (rc=$rc)" "$work/red.log"
fi

if HIMMEL_VERIFY_DIR="$work/v-iso" bash "$t2" --distro both --cmd "$(probe "$HOME")" >"$work/iso.log" 2>&1 \
    && [ "$(grep -cx 'T2-ISOLATED' "$work/iso.log")" = 2 ]; then
    ok "no host HOME, /run/user, D-Bus, keyring, socket or network in either distro"
else
    bad "host exposure in a container" "$work/iso.log"
fi

image="$(jq -r .image_digest "$work"/v-iso/*/t2-ubuntu-custom.json)"
pids=()
for i in 1 2 3 4; do
    podman run --rm --network none --pull=never "$image" python3 -c '
import socket, time
s = socket.socket()
s.bind(("127.0.0.1", 8765))
s.listen()
start = time.time_ns()
time.sleep(5)
print(start, time.time_ns())
' >"$work/port-$i.log" 2>&1 &
    pids+=("$!")
done
port_fail=0
for p in "${pids[@]}"; do wait "$p" || port_fail=1; done
if [ "$port_fail" = 0 ] \
    && cat "$work"/port-*.log | awk '{ if ($1 > s) s = $1; if (!e || $2 < e) e = $2; n++ } END { exit !(n == 4 && s < e) }'; then
    ok "4 containers held :8765 at the same time"
else
    cat "$work"/port-*.log >&2
    bad "parallel :8765 binds failed or did not overlap"
fi

ticket="HIMMEL-$$"
if HIMMEL_VERIFY_DIR="$work/v-e2e" bash "$t2" --distro both --ticket "$ticket" >"$work/e2e.log" 2>&1; then
    cat "$work/e2e.log"
    for d in arch ubuntu; do
        if jq -e --arg d "$d" --arg t "$ticket" '.schema == 1 and .tier == "T2" and .distro == $d and .ticket == $t and .rc_head == 0
            and .doctor_fail_count == 0 and .uninstall_rc == 0 and .net == "none" and .creds == []
            and .cost_usd == 0 and (.image_digest | length) > 0 and .wall_ms > 0' \
            "$work"/v-e2e/*/t2-"$d".json >/dev/null; then
            ok "$d setup + doctor + uninstall green, artifact valid"
        else
            bad "$d artifact wrong" "$work/e2e.log"
        fi
    done
else
    bad "end-to-end t2-podman.sh --distro both failed" "$work/e2e.log"
fi

if [ "$failures" -gt 0 ]; then
    echo "test-t2-podman: $failures failure(s)" >&2
    exit 1
fi
echo "test-t2-podman: all passed"
