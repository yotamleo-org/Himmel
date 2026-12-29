#!/usr/bin/env bash
# evidence: with no flock program on PATH, t3-batch.sh still queues a head, refuses a second flush while the lock is held, waits for the queue lock, and takes the lock again once the holder is killed.
# not-shown: a real macOS host, and a flush that boots a clean-room VM
# mutate: scripts/lib/flock.sh::elif command -v perl >/dev/null 2>&1; then
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
batch="$PWD/scripts/verify/t3-batch.sh"
lib="$PWD/scripts/lib/flock.sh"
[ -f "$batch" ] || fail 't3-batch.sh absent'

w="$(mktemp -d "${TMPDIR:?}/ev-flock.XXXXXX")" || fail 'no scratch directory' # prim-ok: the driver runs alone in the sandbox, without the shared lib
holder=""
trap '[ -z "$holder" ] || kill "$holder" 2>/dev/null; rm -rf "$w"' EXIT

mkdir "$w/bin" "$w/repo" || fail 'no scratch directory'
for f in /usr/bin/*; do
    [ "${f##*/}" = flock ] || ln -s "$f" "$w/bin/${f##*/}" # prim-ok: hides the lock tool from PATH, takes no lock
done
export PATH="$w/bin"
export HIMMEL_VERIFY_HOME="$w/verify" HIMMEL_VM_AR_LOCK_DIR="$w"
[ -z "$(type -P flock)" ] || fail 'flock is still on PATH' # prim-ok: asserts the lock tool is hidden, takes no lock
echo "1. PATH holds no flock program (stock macOS)"

g() { git -C "$w/repo" "$@"; }
{ g init -q && g config user.name example && g config user.email example@local && g commit -q --allow-empty -m base && g update-ref refs/remotes/origin/main HEAD; } || fail 'fixture repository'
head="$(g rev-parse HEAD)"

out="$(bash "$batch" enqueue --repo "$w/repo" --pr 1 --head "$head" --force 2>&1)"; rc=$?
printf '%s\n' "$out"
echo "2. t3-batch.sh enqueue -> exit $rc"
q="$w/verify/t3-queue.jsonl"
row="$(jq -r .pr "$q" 2>/dev/null)"
[ "$rc" -eq 0 ] && [ "$row" = 1 ] || fail 'the head was not queued'
: > "$q"

flushlock="$q.flush-linux-arch.lock"
try_lock() {
    bash -c '. "$1" || exit 99; exec 9>>"$2" || exit 98; himmel_flock -n 9' _ "$lib" "$flushlock"
}
wait_for() {
    local i
    for ((i = 0; i < 100; i++)); do [ -e "$1" ] && return 0; sleep 0.1; done
    return 1
}

bash -c '. "$1" || exit 99; exec 9>>"$2" || exit 98; himmel_flock -x 9 || exit 97; : > "$3"; exec sleep 30' _ "$lib" "$flushlock" "$w/held" &
holder=$!
wait_for "$w/held" || fail 'the first contender never got the lock'
try_lock; rc=$?
echo "3. second contender, -n while the first holds -> exit $rc"
[ "$rc" -eq 1 ] || fail 'the lock was not refused'
bash "$batch" flush 2>&1; rc=$?
echo "4. t3-batch.sh flush while the lock is held -> exit $rc"
[ "$rc" -eq 3 ] || fail 'a second flush ran'

kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null; holder=""
bash "$batch" flush 2>&1; rc=$?
echo "5. holder killed, t3-batch.sh flush -> exit $rc"
[ "$rc" -eq 0 ] || fail 'the killed holder kept the lock'

BATCH="$batch" QHELD="$w/qheld" RELEASING="$w/releasing" bash -c '. "$BATCH" || exit 99; queue_locked || exit 97; : > "$QHELD"; sleep 2; : > "$RELEASING"; queue_unlock' _ &
holder=$!
wait_for "$w/qheld" || fail 'the queue lock was never taken'
bash "$batch" enqueue --repo "$w/repo" --pr 2 --head "$head" --force 2>&1; rc=$?
[ -e "$w/releasing" ] && waited=yes || waited=no
echo "6. enqueue while another process holds the queue -> exit $rc, waited for release: $waited"
[ "$rc" -eq 0 ] && [ "$waited" = yes ] || fail 'enqueue did not wait for the holder'

echo "EVIDENCE-CLAIM holds"
