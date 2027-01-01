#!/usr/bin/env bash
# evidence: the health check warns when a computer runs the search server, its index is over two days old and no refresh is scheduled, says so when one is scheduled, and does not count a commented-out schedule line.
# verify: feature
# mutate: scripts/himmel-doctor.sh::emit WARN C45-qmd-refresh
# not-shown: the schedule on a real computer and the first refresh it runs (https://github.com/yotamleo-org/Himmel)
# feature: luna
# not-shown: arming and disarming over a commented-out line, which scripts/luna/test-qmd-cadence.sh covers (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

t="$(mktemp -d "${TMPDIR:?}/ev-14302.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/home" "$t/claude" || fail setup-home
echo 4242 >"$t/mcp.pid"
printf '#!/bin/sh\necho "1024 01:00 qmd mcp"\n' >"$t/ps"
printf '#!/bin/sh\necho enabled\n' >"$t/systemctl"
chmod +x "$t/ps" "$t/systemctl" || fail setup-stubs
touch -t 202001010000 "$t/index.sqlite" || fail setup-index

row() {
    printf '#!/bin/sh\n%s\n' "$1" >"$t/crontab"
    chmod +x "$t/crontab"
    HOME="$t/home" CLAUDE_DIR="$t/claude" HIMMEL_DOCTOR_QMD_SYSTEMCTL="$t/systemctl" \
        HIMMEL_DOCTOR_QMD_PIDFILE="$t/mcp.pid" HIMMEL_DOCTOR_QMD_PS="$t/ps" \
        HIMMEL_DOCTOR_QMD_INDEX="$t/index.sqlite" QMD_REFRESH_STAMP="$t/refresh-stamp" \
        QMD_CADENCE_CRONTAB="$t/crontab" bash scripts/himmel-doctor.sh --only C45 --no-color 2>/dev/null |
        grep 'C45-qmd-refresh' | cut -c 1-160
}

nothing="$(row 'echo "no crontab for made-up" >&2; exit 1')"
echo "old index, nothing scheduled: ${nothing:-no row}"
scheduled="$(row 'echo "0 5 * * * /runner # HIMMEL-Qmd-Reindex"')"
echo "old index, refresh scheduled: ${scheduled:-no row}"
commented="$(row 'echo "#0 5 * * * /runner # HIMMEL-Qmd-Reindex"')"
echo "old index, schedule commented out: ${commented:-no row}"

case "$nothing" in "WARN C45-qmd-refresh"*) ;; *) fail no-warning ;; esac
case "$scheduled" in "OK   C45-qmd-refresh"*) ;; *) fail scheduled-not-ok ;; esac
case "$commented" in "WARN C45-qmd-refresh"*) ;; *) fail commented-line-counted ;; esac

echo "EVIDENCE-CLAIM holds"
