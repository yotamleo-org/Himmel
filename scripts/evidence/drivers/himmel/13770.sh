#!/usr/bin/env bash
# evidence: the real tmp-reap-cadence.sh arm leaves a crontab whose temp cleanup line is commented out byte for byte as it was, exits 2 with a line saying it is paused, and status says paused.
# verify: fix
# mutate: scripts/luna/tmp-reap-cadence.sh::paused() { [
set -u
# not-shown: the system cron daemon, which skips a line whose first non-blank is # (https://man7.org/linux/man-pages/man5/crontab.5.html); crontab and disk-check stand-ins answer; the full update around this step and macOS are not run

repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-paused.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/bin" "$w/tmp" || { echo "EVIDENCE-CLAIM fails: no scratch home"; exit 1; }
export HOME="$w/home" HIMMEL_TMP_ROOT="$w/tmp"
tab="$w/crontab.txt"
printf '%s\n' '15 4 * * * unrelated-job' '#2520# 17 * * * * bash tmp-reap.sh --apply # HIMMEL-TmpReap' >"$tab"
cp "$tab" "$w/before.txt"
cat >"$w/bin/crontab" <<EOF
#!/bin/sh
case "\${1:-}" in -l) cat "$tab" ;; -) cat >"$tab" ;; *) exit 1 ;; esac
EOF
printf '#!/bin/sh\necho ext2/ext3\n' >"$w/bin/stat"
chmod +x "$w/bin/crontab" "$w/bin/stat"
export PATH="$w/bin:/usr/local/bin:/usr/bin:/bin"
export TMP_REAP_CADENCE_CRONTAB="$w/bin/crontab"
bad=""
show() { sed 's/^/   | /' "$tab" | cut -c1-90; }

echo "1. a crontab with a paused temp cleanup line and another job"
show
echo "2. arm"
out="$(bash "$repo/scripts/luna/tmp-reap-cadence.sh" arm 2>&1)"
rc=$?
printf '%s\n' "$out" | tail -n 1 | sed "s|$w|<scratch>|g; s|$repo|<repo>|g" | cut -c1-160 | sed 's/^/   | /'
echo "   arm exit code: $rc"
[ "$rc" -eq 2 ] || bad="$bad arm-exit-$rc"
case "$out" in *"is paused in the crontab"*) ;; *) bad="$bad no-paused-line" ;; esac
echo "   crontab afterwards:"
show
cmp -s "$tab" "$w/before.txt" || bad="$bad crontab-changed"
echo "3. status"
out="$(bash "$repo/scripts/luna/tmp-reap-cadence.sh" status 2>&1)"
printf '%s\n' "$out" | head -n 1 | cut -c1-120 | sed 's/^/   | /'
case "$out" in "paused "*) ;; *) bad="$bad status-not-paused" ;; esac

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
