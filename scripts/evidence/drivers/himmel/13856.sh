#!/usr/bin/env bash
# evidence: the hourly temp cleanup line that arm writes keeps the earlier run readable as a compressed copy, drops copies older than seven days, still runs the job when no copy can be made, and uninstall removes the copies.
# verify: fix
# mutate: scripts/luna/tmp-reap-cadence.sh::prune_history "$history"
# not-shown: the system cron daemon and the real cleanup job; the line is run by hand with a stand-in job, and crontab and disk-check stand-ins answer (https://man7.org)
# not-shown: the live station, macOS and a log path set by hand; the full update around arm is not run
set -u

repo="$PWD"
# shellcheck source=scripts/lib/portable-time.sh
. "$repo/scripts/lib/portable-time.sh"
fail() { echo "EVIDENCE-CLAIM fails:$1"; exit 1; }
w="$(mktemp -d "$TMPDIR/ev-log.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/bin" "$w/tmp" "$w/proj" || fail " no scratch home"
export HOME="$w/home" HIMMEL_TMP_ROOT="$w/tmp"
tab="$w/crontab.txt"
: >"$tab"
cat >"$w/bin/crontab" <<EOF
#!/bin/sh
case "\${1:-}" in -l) cat "$tab" ;; -) cat >"$tab" ;; *) exit 1 ;; esac
EOF
printf '#!/bin/sh\necho ext2/ext3\n' >"$w/bin/stat"
# prim-ok: a pass-through, so that arm puts the stand-in folder first on the line's PATH
printf '#!/bin/sh\nPATH=/usr/local/bin:/usr/bin:/bin exec jq "$@"\n' >"$w/bin/jq"
printf 'cat "%s"\n' "$w/say" >"$w/job.sh"
chmod +x "$w/bin/crontab" "$w/bin/stat" "$w/bin/jq"
bad=""

PATH="$w/bin:$PATH" TMP_REAP_CADENCE_CRONTAB="$w/bin/crontab" bash "$repo/scripts/luna/tmp-reap-cadence.sh" arm >/dev/null 2>&1 || fail " arm-failed"
cmd="$(sed -n 's/^\([^ ]* \)\{5\}\(.*\) # HIMMEL-TmpReap$/\2/p' "$tab")"
reaper="$(printf '%q' "$repo/scripts/tmp-reap.sh") --apply --max-reap 5000"
case "$cmd" in *"$reaper"*) ;; *) fail " no-cleanup-line" ;; esac
cmd="${cmd/"$reaper"/"$(printf '%q' "$w/job.sh")"}"
case "$cmd" in "PATH=$(printf '%q' "$w/bin"):"*) ;; *) fail " line-path-unexpected" ;; esac
log="$(printf '%s\n' "$cmd" | sed -n 's/.* log \([^ ]*\) .*/\1/p')"
[ -n "$log" ] || log="$(printf '%s\n' "$cmd" | sed -n 's/.* >\([^ ]*\) 2>&1$/\1/p')"
[ -n "$log" ] || fail " no-log-in-line"
tick() {
    printf '%s\n' "$1" >"$w/say"
    sh -c "$cmd" >/dev/null 2>&1
}
copies() { find "$log.d" -name 'run.*.gz' 2>/dev/null | wc -l | tr -d ' '; }
kept() { find "$log.d" -name 'run.*.gz' -exec gzip -dc {} + 2>/dev/null | grep -qx "$1"; }
show() { echo "   log now: $(tr '\n' ' ' <"$log")| compressed copies: $(copies)"; }

echo "1. the line that arm wrote runs twice"
tick "run one" || bad="$bad first-run"
tick "run two" || bad="$bad second-run"
show
grep -qx 'run two' "$log" || bad="$bad log-without-run-two"
if kept "run one"; then echo "   run one is readable in a copy"; else echo "   run one is gone"; bad="$bad run-one-lost"; fi

echo "2. a copy 8 days old and one 6 days old, then another run"
mkdir -p "$log.d" || fail " no-copy-folder"
printf 'old\n' | gzip -c >"$log.d/run.eightday.gz"
printf 'young\n' | gzip -c >"$log.d/run.sixdays0.gz"
portable_touch_ago 11520 "$log.d/run.eightday.gz" || fail " could-not-age-old-copy"
portable_touch_ago 8640 "$log.d/run.sixdays0.gz" || fail " could-not-age-young-copy"
tick "run three" || bad="$bad third-run"
show
if [ -e "$log.d/run.eightday.gz" ]; then echo "   8 day copy: still there"; bad="$bad old-copy-kept"; else echo "   8 day copy: removed"; fi
if [ -e "$log.d/run.sixdays0.gz" ]; then echo "   6 day copy: kept"; else echo "   6 day copy: gone"; bad="$bad young-copy-lost"; fi

echo "3. the compress tool fails, the job must still run"
printf '#!/bin/sh\nexit 1\n' >"$w/bin/gzip"
chmod +x "$w/bin/gzip"
before="$(copies)"
tick "run four" || bad="$bad fourth-run"
rm -f "$w/bin/gzip"
show
grep -qx 'run four' "$log" || bad="$bad job-did-not-run"
grep -qx 'run three' "$log" || bad="$bad run-three-lost"
[ "$(copies)" = "$before" ] || bad="$bad empty-copy-left"

echo "4. uninstall"
git -C "$w/proj" init -q || fail " no-project"
rc=0
(cd "$w/proj" && HIMMEL_UNINSTALL_REAL_HOME=1 bash "$repo/scripts/uninstall.sh" --yes --skip-tasks --skip-plugins </dev/null >"$w/un.out" 2>&1) || rc=$?
[ "$rc" -eq 0 ] || bad="$bad uninstall-exit-$rc"
if [ -e "$log" ]; then echo "   log: still there"; bad="$bad log-left"; else echo "   log: removed"; fi
if [ -e "$log.d" ]; then echo "   copies: $(copies) still there"; bad="$bad copies-left"; else echo "   copies and their folder: removed"; fi

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
