#!/usr/bin/env bash
# evidence: A second session cannot take a job whose holder has been quiet for years, on this machine or another one; an explicit takeover gets it and is logged; a start that is killed halfway does not block the next one.
# verify: fix
# not-shown: a real second machine; the holder's machine is only a name in the lock file.
# mutate: scripts/handover/queue-lock.sh::if [ "$dead" -eq 1 ] ||
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

lock="${EVIDENCE_REPO:-.}/scripts/handover/queue-lock.sh"
[ -f "$lock" ] || { echo "setup: queue-lock.sh is missing" >&2; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-10367.XXXXXX")" || exit 2 # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/h" "$w/run" "$w/bin"
chmod 700 "$w/run"
export HANDOVER_DIR="$w/h" XDG_RUNTIME_DIR="$w/run" HANDOVER_REGISTRY="$w/none.json" QUEUE_LOCK_ON_BEHALF=1

n=0
for host in "$(hostname)" another-machine; do
    n=$((n + 1))
    doc="$w/h/job-$n.md"
    held="$w/h/.locks/queue/job-$n.lock"
    : > "$doc"
    bash "$lock" acquire "$doc" first > /dev/null 2>&1 || fail "the first session got no lock"
    printf '{"session":"first","host":"%s","handover":"%s","started":"2020-01-01T00:00:00Z","heartbeat":"2020-01-01T00:00:00Z"}\n' "$host" "$doc" > "$held/owner.json"
    bash "$lock" acquire "$doc" second > /dev/null 2>&1
    rc=$?
    echo "quiet holder $n: the second session gets code $rc, the holder is $(jq -r .session "$held/owner.json")"
    [ "$rc" -eq 2 ] || fail "a quiet holder lost its job by age"
    QUEUE_LOCK_TAKEOVER=1 bash "$lock" acquire "$doc" second > /dev/null 2>&1 || fail "the explicit takeover was refused"
    echo "explicit takeover: $(grep -o 'reason=forced' "$held/takeovers.log" || echo 'not logged as forced')"
    grep -q 'reason=forced' "$held/takeovers.log" || fail "the takeover is not logged as forced"
done

doc="$w/h/killed.md"
: > "$doc"
REAL_MKDIR="$(command -v mkdir)"
export REAL_MKDIR
# shellcheck disable=SC2016  # the stand-in expands these itself
printf '%s\n' '#!/usr/bin/env bash' '"$REAL_MKDIR" "$@" || exit "$?"' 'case "$*" in "$KILL_AT"*) kill -9 "$PPID" ;; esac' > "$w/bin/mkdir"
chmod +x "$w/bin/mkdir"
( PATH="$w/bin:$PATH" KILL_AT="$w/h/.locks/queue/killed.lock" bash "$lock" acquire "$doc" victim ) > /dev/null 2>&1
rc=$?
[ "$rc" -eq 137 ] || { echo "setup: the first start was not killed (code $rc)" >&2; exit 2; }
bash "$lock" acquire "$doc" later > /dev/null 2>&1
rc=$?
echo "after a killed start: the next session gets code $rc"
[ "$rc" -eq 0 ] || fail "a killed start blocks the next one"
echo "EVIDENCE-CLAIM holds"
