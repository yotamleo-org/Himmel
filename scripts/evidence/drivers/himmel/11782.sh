#!/usr/bin/env bash
# evidence: the doctor warns when the hourly clean-up of the temp folder is not in the crontab, and names the command that puts it back
# verify: fix
# mutate: scripts/himmel-doctor.sh::run_check C152 check_c152_tmp_reap_cadence
# not-shown: a real crontab or cron tick (a stand-in answers crontab -l, https://man7.org/linux/man-pages/man1/crontab.1.html), a line that runs a gone script (the suite covers it) and a user who disarmed it on purpose
set -uo pipefail

[ -f scripts/himmel-doctor.sh ] || { echo "setup: no doctor"; exit 2; }
t="$(mktemp -d -t ev-11782.XXXXXX)" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/bin" "$t/home" "$t/claude"
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$1" = -l ] && echo "0 0 * * * true"\n' > "$t/bin/crontab"
chmod +x "$t/bin/crontab"

out="$(PATH="$t/bin:$PATH" HOME="$t/home" HIMMEL_TMP_ROOT="$t/tmp" CLAUDE_DIR="$t/claude" bash scripts/himmel-doctor.sh --root "$PWD" --only C152 --no-color 2>&1)"
printf '%s\n' "$out"

if grep 'WARN C152-tmp-reap: .*not in the crontab' <<< "$out" >/dev/null \
    && grep 'tmp-reap-cadence.sh arm' <<< "$out" >/dev/null; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: a crontab without the clean-up line draws no warning"
exit 1
