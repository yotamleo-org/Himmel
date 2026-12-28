#!/usr/bin/env bash
# evidence: the line `arm` writes for the stalled-save check looks four times an hour and never in a minute in which the save starts.
# verify: fix
# mutate: scripts/luna/vault-stall-cadence.sh::entry="7,22,37,52
# not-shown: installing the line into a real crontab or a scheduled run of the check; only the line a dry run of `arm` prints is read
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
chk=scripts/luna/vault-stall-cadence.sh
save=scripts/luna/vault-sweep-cadence.sh
[ -f "$chk" ] && [ -f "$save" ] || { echo "setup: the check or the save is absent"; exit 2; }
command -v flock >/dev/null 2>&1 || { echo "setup: no flock"; exit 2; }
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/vault" "$w/repo" || exit 2
git -C "$w/vault" init -q || { echo "setup: no scratch vault"; exit 2; }
cp -R scripts "$w/repo/" || { echo "setup: no copy of the scripts for arm"; exit 2; }
git -C "$w/repo" init -q || { echo "setup: no scratch checkout for arm"; exit 2; }
printf '#!/bin/sh\necho "no crontab for t" >&2\nexit 1\n' > "$w/crontab"
chmod +x "$w/crontab"

step="$(sed -n 's/.*entry="\*\/\([0-9]*\) \* \* \* \*.*/\1/p' "$save")"
[ -n "$step" ] || { echo "setup: the save's step is not readable"; exit 2; }
out="$(HOME="$w/home" VAULT_STALL_CRONTAB="$w/crontab" VAULT_STALL_RUNNER_DIR="$w/runner" \
    bash "$w/repo/$chk" arm --dry-run --vault "$w/vault" 2>&1)" || { printf '%s\n' "$out" | sed "s|$w|<scratch>|g"; fail "arm wrote no line"; }
field="$(printf '%s\n' "$out" | sed -n 's/.*and install: \([^ ]*\) .*/\1/p')"
echo "the check's minutes: ${field:-none}; the save starts every $step minutes"

minutes="$(awk -v f="$field" 'BEGIN { n = split(f, p, ",")
    for (i = 1; i <= n; i++) {
        if (p[i] ~ /^\*\/[0-9]+$/) { s = substr(p[i], 3) + 0; for (m = 0; s > 0 && m < 60; m += s) print m }
        else if (p[i] ~ /^[0-9]+$/) print p[i] + 0
    } }')"
count="$(printf '%s\n' "$minutes" | grep -c .)"
shared="$(printf '%s\n' "$minutes" | awk -v s="$step" 'NF && $1 % s == 0 { printf "%s ", $1 }')"
[ "$count" -eq 4 ] || fail "the check looks $count times an hour, not 4"
[ -z "$shared" ] || fail "the check starts in a minute of the save: $shared"
echo "EVIDENCE-CLAIM holds"
