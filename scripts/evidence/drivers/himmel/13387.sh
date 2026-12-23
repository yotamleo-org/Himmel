#!/usr/bin/env bash
# evidence: the runner test's wait for the lock line never opens a .env under the directory it searches, and still sees the line in a runner log.
# verify: fix
# mutate: scripts/ci/test-run-shell-tests.sh::--exclude=.env
# not-shown: the canary run itself, whose access time check needs a mount that records reads and runs in the shell-unit shards (https://docs.github.com/en/actions)
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-13387.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
fn=$(sed -n '/^held_() {$/,/^}$/p' scripts/ci/test-run-shell-tests.sh)
[ -n "$fn" ] || { echo "setup: held_ not found in the runner test"; exit 2; }
eval "$fn"
# shellcheck disable=SC2329
ev_() { :; }
# shellcheck disable=SC2329
sleep() { :; }
bad=""

mkdir -p "$w/bait/sb/home" "$w/log/sb" || { echo "setup: no fixture"; exit 2; }
printf 'WAITING: host suite lock\n' >"$w/bait/sb/home/.env"
printf 'WAITING: host suite lock\n' >"$w/log/sb/runner.log"

echo "== a .env holding the line is never opened"
if held_ "$w/bait"; then bad="$bad env-opened"; else echo "   the search did not see the line"; fi
echo "== control: the line in a runner log is seen"
if held_ "$w/log"; then echo "   seen"; else bad="$bad runner-log-missed"; fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
