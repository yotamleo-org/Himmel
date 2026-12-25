#!/usr/bin/env bash
# evidence: The scheduled history copy is off until armed, two runs copy the sessions that aged in between and leave the source untouched, and the doctor warns when the last good copy is older than retention minus copy age and stays quiet otherwise.
# verify: feature
# mutate: scripts/lib/doctor-history-checks.sh::gap=$((retention - older))
set -u
# not-shown: A real crontab, a real session store and Claude Code's own deletion sweep (https://code.claude.com/docs/en/settings-reference.md); the store, the clock and the crontab are synthetic fixtures.

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/history/transcript-archive-cadence.sh ] || fail "no scheduled history copy at this ref"
[ -f scripts/lib/doctor-history-checks.sh ] || fail "no doctor check for the history copy at this ref"
command -v zstd >/dev/null 2>&1 || fail "zstd is missing"
command -v jq >/dev/null 2>&1 || fail "jq is missing"
tree="$PWD"
. "$tree/scripts/lib/prim.sh"
. "$tree/scripts/lib/portable-time.sh"
work="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$work"' EXIT

export HOME="$work/home" CLAUDE_CONFIG_DIR="$work/claude" HIMMEL_STATE_DIR="$work/state" HIMMEL_JOBS_DIR="$work/state/jobs"
export HISTORY_ARCHIVE_RUNNER_DIR="$work/runner" HIMMEL_DOCTOR_NOW=1800000000
mkdir -p "$HOME" "$CLAUDE_CONFIG_DIR" "$HIMMEL_JOBS_DIR" "$work/bin" "$work/store"
cat > "$work/bin/crontab" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "-l" ]; then [ -s "$work/tab" ] && { cat "$work/tab"; exit 0; }; echo "no crontab for test" >&2; exit 1; fi
cat > "$work/tab"
EOF
chmod +x "$work/bin/crontab"
export HISTORY_ARCHIVE_CRONTAB="$work/bin/crontab"
cad=scripts/history/transcript-archive-cadence.sh
store="$work/store"
dest="$work/archive"

mk() {
    mkdir -p "$store/$(dirname "$1")"
    awk -v f="$1" 'BEGIN { for (i = 0; i < 100; i++) printf "{\"n\":%d,\"file\":\"%s\"}\n", i, f }' > "$store/$1"
    portable_touch_ago $(($2 * 1440)) "$store/$1"
}
snap() { (cd "$store" && find . -type f | sort | while IFS= read -r f; do printf '%s %s %s\n' "$f" "$(cksum < "$f")" "$(portable_mtime "$f")"; done) | cksum; }
copies() { find "$dest" -name '*.zst' 2>/dev/null | wc -l | tr -d ' '; }

ok=1
echo "-- off until armed"
status_out="$(bash "$cad" status 2>&1)"
echo "$status_out" | head -n 1
case "$status_out" in "not armed  HIMMEL-HistoryArchive"*) ;; *) ok=0 ;; esac
[ ! -s "$work/tab" ] || ok=0

echo "-- two scheduled runs"
mk proj-a/old1.jsonl 60
mk proj-a/old2.jsonl 45
mk proj-b/old3.jsonl 30
mk proj-a/aging.jsonl 12
before="$(snap)"
bash "$cad" run --source "$store" --dest "$dest" --older-than 20 | tail -n 1
n1="$(copies)"
portable_touch_ago $((25 * 1440)) "$store/proj-a/aging.jsonl"
before2="$(snap)"
bash "$cad" run --source "$store" --dest "$dest" --older-than 20 | tail -n 1
n2="$(copies)"
echo "copies after run 1: $n1, after run 2: $n2"
[ "$n1" = 3 ] && [ "$n2" = 4 ] || ok=0
[ "$(snap)" = "$before2" ] && [ "$before" != "$before2" ] || ok=0
echo "source unchanged by the runs: $([ "$(snap)" = "$before2" ] && echo yes || echo no)"

doctor() { bash scripts/himmel-doctor.sh --only C149 --no-color --root "$tree" 2>&1 | grep 'C149'; }
age() {
    local t
    t=$((HIMMEL_DOCTOR_NOW - $1 * 86400))
    local c="$HIMMEL_STATE_DIR/history-archive/config"
    { grep -v '^ok_ts=' "$c"; printf 'ok_ts=%s\n' "$t"; } > "$c.next" && mv -f "$c.next" "$c"
}

echo "-- doctor, last good copy 15 days ago (retention 30 by default, copy age 20)"
age 15
stale="$(doctor)"
echo "$stale"
case "$stale" in "WARN C149-history-copy-schedule"*) ;; *) ok=0 ;; esac
echo "-- doctor, last good copy 5 days ago"
age 5
fresh="$(doctor)"
echo "$fresh"
case "$fresh" in "OK   C149-history-copy-schedule"*) ;; *) ok=0 ;; esac

[ "$ok" -eq 1 ] && { echo "EVIDENCE-CLAIM holds"; exit 0; }
echo "EVIDENCE-CLAIM fails: the scheduled copy or its doctor warning does not behave as claimed"
exit 1
