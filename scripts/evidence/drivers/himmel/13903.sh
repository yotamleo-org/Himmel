#!/usr/bin/env bash
# evidence: a line another program adds to the job list through the shared crontab lock while the stability scorecard is being armed or disarmed is still there afterwards (https://man7.org/linux/man-pages/man5/crontab.5.html)
# verify: fix
# mutate: scripts/eval/stability-scorecard.sh::crontab_locked_rmw "$CRONTAB_BIN" arm_edit
# not-shown: a real crontab, the job list here is a file behind a stand-in; a writer that does not take the shared lock
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/eval/stability-scorecard.sh ] && [ -f scripts/lib/crontab-locked-rmw.sh ] || { echo "setup: no scorecard or no lock helper"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-13903.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" HANDOVER_DIR="$w/handover" USER_SLUG=made-up HIMMEL_CRONTAB_LOCK="$w/crontab.lock" SCORECARD_RUNNER_DIR="$w/runner"
mkdir -p "$HOME" "$HANDOVER_DIR" || { echo "setup: fixture folders"; exit 2; }
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
git init -q "$w/primary" || { echo "setup: no repository for arm to find"; exit 2; }
export GIT_DIR="$w/primary/.git"
# shellcheck disable=SC2016  # the stand-ins expand their own arguments
printf '#!/usr/bin/env bash\ncase "$1" in -l) cat "%s/tab" ;; -) cat >"%s/tab" ;; esac\n' "$w" "$w" > "$w/fast"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\n[ "$1" != - ] || { : >"%s/writing"; sleep 3; }\nexec "%s/fast" "$@"\n' "$w" "$w" > "$w/slow"
chmod +x "$w/fast" "$w/slow"
export SCORECARD_CRONTAB="$w/slow"
# shellcheck source=/dev/null
. scripts/lib/crontab-locked-rmw.sh || { echo "setup: cannot source the lock helper"; exit 2; }
late_writer() { printf '%s\n' "$CRON_TAB"; echo '0 5 * * * late-writer'; }

lines() { grep -c -- "$1" "$w/tab" || true; }
two_writers() {
    local p n=0 rc
    rm -f "$w/writing"
    bash scripts/eval/stability-scorecard.sh "$1" > "$w/$1.log" 2>&1 & p=$!
    while [ ! -e "$w/writing" ] && [ "$n" -lt 300 ] && kill -0 "$p" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done
    crontab_locked_rmw "$w/fast" late_writer || fail "the other writer could not write"
    wait "$p"; rc=$?
    echo "$1: exit $rc; late-writer lines $(lines late-writer), other-job lines $(lines other-job), scorecard lines $(lines HIMMEL-StabilityScorecard)"
    [ "$rc" -eq 0 ] || fail "$1 failed: $(tail -3 "$w/$1.log")"
    [ "$(lines late-writer)" = 1 ] || fail "$1 lost the other writer's line"
    [ "$(lines other-job)" = 1 ] || fail "$1 lost the unrelated job"
    [ "$(lines HIMMEL-StabilityScorecard)" = "$2" ] || fail "$1 left the scorecard entry wrong"
}

printf '0 1 * * * other-job\n' > "$w/tab"
two_writers arm 1
printf '0 1 * * * other-job\n20 6 * * * x # HIMMEL-StabilityScorecard\n' > "$w/tab"
two_writers disarm 0
echo "EVIDENCE-CLAIM holds"
