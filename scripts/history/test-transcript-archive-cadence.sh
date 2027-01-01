#!/usr/bin/env bash
# Suite for scripts/history/transcript-archive-cadence.sh and the doctor's C149 history-copy check, on synthetic transcripts only.
# Promise: the scheduled copy is off until armed, two runs copy what aged in between and change nothing in the source, and the doctor warns exactly when the last good copy is older than retention minus copy age.
# shellcheck disable=SC2015  # `A && pass || fail`: pass() cannot fail
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
CAD="$HERE/transcript-archive-cadence.sh"
. "$HERE/../lib/himmel-tmp.sh" || exit 1
. "$HERE/../lib/portable-time.sh" || exit 1
failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

command -v zstd >/dev/null 2>&1 || { echo "SKIP test-transcript-archive-cadence: zstd not on PATH"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP test-transcript-archive-cadence: jq not on PATH"; exit 0; }

ROOT="$(himmel_tmp_root)" || exit 1
mkdir -p "$ROOT" || exit 1
WORK="$(mktemp -d "$ROOT/test-transcript-archive-cadence.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HIMMEL_TMP_ROOT="$ROOT"
export HOME="$WORK/home" CLAUDE_CONFIG_DIR="$WORK/claude" HIMMEL_STATE_DIR="$WORK/state" HIMMEL_JOBS_DIR="$WORK/state/jobs"
unset SHIM_SLEEP
mkdir -p "$HOME" "$CLAUDE_CONFIG_DIR" "$HIMMEL_JOBS_DIR"
SRC="$WORK/store"
DEST="$WORK/archive"
MIN_PER_DAY=1440

STUB="$WORK/stub"
mkdir -p "$STUB" "$WORK/shim"
cat > "$STUB/crontab" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "-l" ]; then [ -s "$WORK/tab" ] && { cat "$WORK/tab"; exit 0; }; echo "no crontab for test" >&2; exit 1; fi
cat > "$WORK/tab"
EOF
chmod +x "$STUB/crontab"
cat > "$WORK/shim/zstd" <<'SHIM'
#!/usr/bin/env bash
case " $* " in
    *" -c "*) [ -z "${SHIM_SLEEP:-}" ] || sleep "$SHIM_SLEEP" ;;
esac
exec "$REAL_ZSTD" "$@"
SHIM
chmod +x "$WORK/shim/zstd"
REAL_ZSTD="$(command -v zstd)"; export REAL_ZSTD
export HISTORY_ARCHIVE_CRONTAB="$STUB/crontab" HISTORY_ARCHIVE_RUNNER_DIR="$WORK/runner"

mk() {
    local rel="$1" days="$2"
    mkdir -p "$SRC/$(dirname "$rel")"
    awk -v f="$rel" 'BEGIN { for (i = 0; i < 200; i++) printf "{\"n\":%d,\"file\":\"%s\"}\n", i, f }' > "$SRC/$rel"
    portable_touch_ago $((days * MIN_PER_DAY)) "$SRC/$rel"
}
snapshot() { (cd "$SRC" && find . -type f | sort | while IFS= read -r f; do printf '%s %s %s\n' "$f" "$(cksum < "$f")" "$(portable_mtime "$f")"; done; find . | sort) | cksum; }
ledger_rows() { [ -f "$DEST/ledger.tsv" ] && wc -l < "$DEST/ledger.tsv" | tr -d ' ' || echo 0; }
zst_count() { find "$DEST" -name '*.zst' 2>/dev/null | wc -l | tr -d ' '; }
run() { PATH="$WORK/shim:$PATH" bash "$CAD" run "$@" 2>&1; }
job_field() { jq -r --arg k "$1" '.[$k] // empty | tostring' "$HIMMEL_JOBS_DIR/history-archive.json" 2>/dev/null; }

echo "== off until armed"
[ ! -s "$WORK/tab" ] && pass "no crontab entry exists before arm" || fail "crontab not empty before arm"
out="$(bash "$CAD" status 2>&1)"
grep -q '^not armed  HIMMEL-HistoryArchive' <<< "$out" && pass "status reads not armed" || fail "status before arm: $out"
out="$(bash "$CAD" arm --dry-run --dest "$DEST" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ ! -s "$WORK/tab" ] && [ ! -e "$WORK/runner" ] && grep -q 'DRY transcript-archive-cadence' <<< "$out" && pass "arm --dry-run writes nothing" || fail "dry-run wrote or failed rc=$rc: $out"
bash "$CAD" arm >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && [ ! -s "$WORK/tab" ] && pass "arm without --dest exits 1 and arms nothing" || fail "arm without dest rc=$rc"
bash "$CAD" arm --dest "$DEST" --time 25:00 >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && pass "arm --time 25:00 exits 1" || fail "bad time rc=$rc"
bash "$CAD" arm --dest "$DEST" --older-than 0 >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && pass "arm --older-than 0 exits 1" || fail "older-than 0 rc=$rc"
bash "$CAD" arm --dest "$DEST" --bogus >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && pass "arm with an unknown argument exits 1" || fail "bogus arg rc=$rc"

echo "== arm, status, disarm"
bash "$CAD" arm --dest "$DEST" --older-than 20 >"$WORK/arm.out" 2>&1; rc=$?
[ "$rc" -eq 0 ] && [ "$(grep -c '# HIMMEL-HistoryArchive' "$WORK/tab")" = 1 ] && grep -q '^30 03 \* \* \* ' "$WORK/tab" && pass "arm installs one daily entry at 03:30" || fail "arm rc=$rc tab: $(cat "$WORK/tab" 2>/dev/null)"
runner_now() { sed -n 's/^[^"]*"\([^"]*\)" # HIMMEL-HistoryArchive$/\1/p' "$WORK/tab"; }
runners() { find "$WORK/runner" -name 'transcript-archive-cadence.*' ! -name '*.log*' | wc -l | tr -d ' '; }
R1="$(runner_now)"
[ -x "$R1" ] && grep -q ' run --dest ' "$R1" && grep -q -- '--older-than 20' "$R1" && grep -q '\[exit rc=' "$R1" && pass "the runner is executable and runs the copy with its age" || fail "runner wrong"
grep -qxF "$(printf 'export HIMMEL_STATE_DIR=%q' "$HIMMEL_STATE_DIR")" "$R1" && grep -qxF "$(printf 'export HIMMEL_JOBS_DIR=%q' "$HIMMEL_JOBS_DIR")" "$R1" && pass "the runner keeps the state folders of the shell that armed it" || fail "runner lacks the state folders: $(cat "$R1")"
grep -qx 'older_than=20' "$HIMMEL_STATE_DIR/history-archive/armed" && grep -qxF "source=$CLAUDE_CONFIG_DIR/projects" "$HIMMEL_STATE_DIR/history-archive/armed" && grep -qxF "dest=$DEST" "$HIMMEL_STATE_DIR/history-archive/armed" && grep -qxF "config_dir=$CLAUDE_CONFIG_DIR" "$HIMMEL_STATE_DIR/history-archive/armed" && pass "arm records the age, the store and the folder of the schedule for the doctor" || fail "no record of the schedule"
! grep -qE 'settings\.json|cleanupPeriodDays|rm |--delete' "$R1" && pass "the runner touches no setting and deletes nothing" || fail "runner mentions a setting or a delete"
out="$(bash "$CAD" status 2>&1)"
grep -q '^ARMED      HIMMEL-HistoryArchive (30 03 \* \* \*)' <<< "$out" && pass "status reads ARMED with the cron fields" || fail "status after arm: $out"
bash "$CAD" arm --dest "$DEST" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 3 ] && [ "$(grep -c '# HIMMEL-HistoryArchive' "$WORK/tab")" = 1 ] && pass "a second arm exits 3 and leaves one entry" || fail "second arm rc=$rc"
[ "$(runner_now)" = "$R1" ] && [ "$(runners)" = 1 ] && pass "a refused second arm leaves the runner in force alone" || fail "second arm touched the runner"
cp "$WORK/tab" "$WORK/tab.kept"; r1_sum="$(cksum < "$R1")"
# shellcheck disable=SC2016  # the stub expands its own first argument
printf '#!/usr/bin/env bash\n[ "$1" = "-l" ] && exec cat "%s"\nexit 1\n' "$WORK/tab" > "$STUB/crontab-broken"; chmod +x "$STUB/crontab-broken"
HISTORY_ARCHIVE_CRONTAB="$STUB/crontab-broken" bash "$CAD" arm --dest "$WORK/other" --force --older-than 5 >/dev/null 2>&1; rc=$?
[ "$rc" -eq 4 ] && cmp -s "$WORK/tab" "$WORK/tab.kept" && [ "$(cksum < "$R1")" = "$r1_sum" ] && [ "$(runners)" = 1 ] && pass "a failed crontab write exits 4 and the old schedule keeps its own runner" || fail "failed write rc=$rc, $(runners) runners"
grep -qx 'older_than=20' "$HIMMEL_STATE_DIR/history-archive/armed" && pass "a failed arm leaves the record of the schedule alone" || fail "a failed arm changed the record"
bash "$CAD" arm --dest "$DEST" --force --time 04:45 >/dev/null 2>&1
[ "$(runner_now)" != "$R1" ] && [ -x "$(runner_now)" ] && [ "$(runners)" = 1 ] && pass "arm --force installs a new runner and removes the old one" || fail "force arm: $(runners) runners"
[ "$(grep -c '# HIMMEL-HistoryArchive' "$WORK/tab")" = 1 ] && grep -q '^45 04 \* \* \* ' "$WORK/tab" && pass "arm --force replaces the entry" || fail "force arm: $(cat "$WORK/tab")"
bash "$CAD" disarm --dry-run >/dev/null 2>&1
grep -q '# HIMMEL-HistoryArchive' "$WORK/tab" && pass "disarm --dry-run keeps the entry" || fail "dry-run disarm removed it"
bash "$CAD" disarm --dryrun >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && grep -q '# HIMMEL-HistoryArchive' "$WORK/tab" && pass "disarm with a mistyped --dry-run exits 1 and keeps the entry" || fail "mistyped dry-run rc=$rc"
out="$(HISTORY_ARCHIVE_CRONTAB="$STUB/crontab-absent" bash "$CAD" disarm 2>&1)"; rc=$?
[ "$rc" -eq 4 ] && [ -e "$HIMMEL_STATE_DIR/history-archive/armed" ] && ! grep -q 'nothing armed' <<< "$out" && pass "disarm without a crontab program exits 4 and keeps the record" || fail "disarm without crontab rc=$rc: $out"
out="$(HISTORY_ARCHIVE_CRONTAB="$STUB/crontab-absent" bash "$CAD" status 2>&1)"; rc=$?
[ "$rc" -eq 1 ] && ! grep -q 'not armed' <<< "$out" && pass "status without a crontab program does not say not armed" || fail "status without crontab rc=$rc: $out"
COPY="$WORK/copy"; mkdir -p "$COPY/scripts/history" "$COPY/scripts/lib"
cp "$CAD" "$COPY/scripts/history/"; cp "$HERE/../lib/"*.sh "$COPY/scripts/lib/"
printf '#!/usr/bin/env bash\nexit 126\n' > "$COPY/scripts/lib/test-run-guard"
git init -q "$COPY" || fail "setup: no repository for the copy of the scripts"
broken_guard() {
    out="$(bash "$COPY/scripts/history/transcript-archive-cadence.sh" "$@" 2>&1)"; rc=$?
    [ "$rc" -eq 2 ] && grep -q 'the test-run guard failed (exit 126)' <<< "$out" && grep -q '^45 04 .*# HIMMEL-HistoryArchive' "$WORK/tab" && [ "$(runners)" = 1 ] && pass "a guard that cannot run stops $1 before any change" || fail "broken guard, $1 rc=$rc: $out"
}
broken_guard disarm
broken_guard arm --force --dest "$DEST"
sed 's/^45/# 45/' "$WORK/tab" > "$WORK/tab.off"; cp "$WORK/tab" "$WORK/tab.kept"; cp "$WORK/tab.off" "$WORK/tab"
out="$(bash "$CAD" status 2>&1)"
grep -q '^not armed' <<< "$out" && pass "an entry that is commented out reads not armed" || fail "commented entry: $out"
bash "$CAD" disarm --dry-run >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && [ -e "$HIMMEL_STATE_DIR/history-archive/armed" ] && pass "disarm --dry-run exits 0 and keeps the record of the schedule" || fail "dry-run disarm rc=$rc, or it removed the record"
cp "$HIMMEL_STATE_DIR/history-archive/armed" "$WORK/armed.kept"
bash "$CAD" disarm >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && [ ! -e "$HIMMEL_STATE_DIR/history-archive/armed" ] && cmp -s "$WORK/tab" "$WORK/tab.off" && pass "disarm of a commented-out entry forgets the schedule and leaves the line" || fail "disarm of a commented entry rc=$rc"
cp "$WORK/armed.kept" "$HIMMEL_STATE_DIR/history-archive/armed"
cp "$WORK/tab.kept" "$WORK/tab"
bash "$CAD" disarm >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && ! grep -q '# HIMMEL-HistoryArchive' "$WORK/tab" && [ "$(runners)" = 0 ] && [ ! -e "$HIMMEL_STATE_DIR/history-archive/armed" ] && pass "disarm removes the entry and the runner" || fail "disarm rc=$rc"
bash "$CAD" disarm >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && pass "disarm with nothing armed exits 0" || fail "second disarm rc=$rc"
cat > "$STUB/crontab-raced" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "-l" ]; then echo "no crontab for test" >&2; exit 1; fi
cat > /dev/null
EOF
chmod +x "$STUB/crontab-raced"
HISTORY_ARCHIVE_CRONTAB="$STUB/crontab-raced" bash "$CAD" arm --dest "$DEST" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 4 ] && [ ! -e "$HIMMEL_STATE_DIR/history-archive/armed" ] && [ "$(runners)" = 0 ] && pass "an entry that is gone again when arm ends exits 4 and leaves no record" || fail "raced arm rc=$rc, $(runners) runners"
ARMED="$HIMMEL_STATE_DIR/history-archive/armed"
other="15 05 * * * \"$WORK/runner/transcript-archive-cadence.other1\" # HIMMEL-HistoryArchive"
printf 'armed_ts=1\nolder_than=7\ndest=/other\n' > "$ARMED"; cp "$ARMED" "$WORK/armed.other"
cat > "$STUB/crontab-replaced" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "-l" ]; then cat "$WORK/tab"; exit 0; fi
cat > /dev/null
printf '%s\n' '$other' > "$WORK/tab"
EOF
chmod +x "$STUB/crontab-replaced"
HISTORY_ARCHIVE_CRONTAB="$STUB/crontab-replaced" bash "$CAD" arm --force --dest "$DEST" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 4 ] && cmp -s "$ARMED" "$WORK/armed.other" && [ "$(runners)" = 0 ] && pass "an arm that another arm replaced exits 4 and leaves the other schedule's record" || fail "replaced arm rc=$rc, $(runners) runners, record: $(cat "$ARMED" 2>&1)"
cat > "$STUB/crontab-late" <<EOF
#!/usr/bin/env bash
if [ -e "$WORK/late" ]; then cat "$WORK/tab"; else : > "$WORK/late"; echo "no crontab for test" >&2; exit 1; fi
EOF
chmod +x "$STUB/crontab-late"
HISTORY_ARCHIVE_CRONTAB="$STUB/crontab-late" bash "$CAD" disarm >/dev/null 2>&1
cmp -s "$ARMED" "$WORK/armed.other" && pass "a disarm that read an empty table keeps the record of a job armed since" || fail "disarm forgot a job that was armed meanwhile"
: > "$WORK/tab"; rm -f "$ARMED"; mkdir "$ARMED"
out="$(bash "$CAD" disarm 2>&1)"; rc=$?
[ "$rc" -eq 4 ] && grep -q 'could not be removed' <<< "$out" && pass "a record that cannot be removed makes disarm exit 4" || fail "unremovable record rc=$rc: $out"
rmdir "$ARMED"
cat > "$STUB/crontab-unread" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "-l" ]; then [ ! -e "$WORK/unread" ] || { echo "permission denied" >&2; exit 1; }; echo "no crontab for test" >&2; exit 1; fi
cat > /dev/null
: > "$WORK/unread"
EOF
chmod +x "$STUB/crontab-unread"
out="$(HISTORY_ARCHIVE_CRONTAB="$STUB/crontab-unread" bash "$CAD" arm --dest "$DEST" 2>&1)"; rc=$?
[ "$rc" -eq 4 ] && ! grep -q 'cadence ARMED' <<< "$out" && pass "an arm whose entry cannot be read back exits 4 and does not say ARMED" || fail "unread arm rc=$rc: $out"
rm -rf "${HISTORY_ARCHIVE_RUNNER_DIR:?}"; rm -f "$ARMED"
{
    printf '# my jobs\n\n0 1 * * * /bin/true\n\n# note: see # HIMMEL-HistoryArchive\n'
    printf '0 1 * * * /usr/local/bin/report # HIMMEL-HistoryArchive-report\n'
    printf '0 2 * * * /bin/echo "# HIMMEL-HistoryArchive" >/dev/null\n'
    printf '0 3 * * * /usr/bin/other # HIMMEL-HistoryArchive\n'
    printf '0 4 * * * /usr/bin/wrap "%s/transcript-archive-cadence.abc123" # HIMMEL-HistoryArchive\n' "$WORK/runner"
} > "$WORK/tab"; cp "$WORK/tab" "$WORK/tab.mine"
grep -q '^not armed' <<< "$(bash "$CAD" status 2>&1)" && pass "another job's row with a tag like ours is not ours" || fail "status took another job for ours: $(bash "$CAD" status 2>&1)"
bash "$CAD" disarm >/dev/null 2>&1
cmp -s "$WORK/tab" "$WORK/tab.mine" && pass "disarm with nothing of ours leaves every other row" || fail "disarm removed another job: $(cat "$WORK/tab")"
cp "$WORK/tab.mine" "$WORK/tab"
bash "$CAD" arm --dest "$DEST" >/dev/null 2>&1
grep -v '^30 03 .*# HIMMEL-HistoryArchive$' "$WORK/tab" | cmp -s - "$WORK/tab.mine" && pass "arm keeps the blank lines, the comments and the other jobs of the user's crontab" || fail "arm changed other lines: $(cat "$WORK/tab")"
bash "$CAD" arm --force --dest "$DEST" >/dev/null 2>&1
grep -v '^30 03 .*# HIMMEL-HistoryArchive$' "$WORK/tab" | cmp -s - "$WORK/tab.mine" && pass "arm --force keeps the other jobs" || fail "arm --force changed other lines: $(cat "$WORK/tab")"
bash "$CAD" disarm >/dev/null 2>&1
cmp -s "$WORK/tab" "$WORK/tab.mine" && pass "disarm gives the user's crontab back unchanged" || fail "disarm changed other lines: $(cat "$WORK/tab")"
: > "$WORK/tab"; rm -rf "${HISTORY_ARCHIVE_RUNNER_DIR:?}" "${HIMMEL_STATE_DIR:?}/history-archive"
bash "$CAD" bogus >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && pass "an unknown verb exits 1" || fail "bogus verb rc=$rc"

echo "== a change that is not confirmed is on record before the crontab changes"
PENDING="$HIMMEL_STATE_DIR/history-archive/pending"
pending_doctor() { bash "$REPO/scripts/himmel-doctor.sh" --only C149 --no-color --root "$REPO" 2>&1; }
cat > "$STUB/crontab-lost" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "-l" ]; then
    [ ! -e "$WORK/lost" ] || { echo "permission denied" >&2; exit 1; }
    [ -s "$WORK/tab" ] && { cat "$WORK/tab"; exit 0; }; echo "no crontab for test" >&2; exit 1
fi
[ ! -e "$PENDING" ] || : > "$WORK/pending-first"
cat > "$WORK/tab"; : > "$WORK/lost"
EOF
chmod +x "$STUB/crontab-lost"
lost() { rm -f "$WORK/lost" "$WORK/pending-first"; HISTORY_ARCHIVE_CRONTAB="$STUB/crontab-lost" bash "$CAD" "$@" >/dev/null 2>&1; }
bash "$CAD" arm --dest "$DEST" >/dev/null 2>&1; bash "$CAD" disarm >/dev/null 2>&1
lost arm --dest "$DEST"; rc=$?
[ "$rc" -eq 4 ] && [ -e "$WORK/pending-first" ] && pass "arm records the change as pending before the crontab changes" || fail "arm rc=$rc, no pending record before the install"
out="$(pending_doctor)"
case "$out" in *"WARN C149-history-copy-schedule"*"not confirmed"*) pass "after a switch-off, an unconfirmed arm is WARN, not switched off" ;; *) fail "unconfirmed arm: $out" ;; esac
bash "$CAD" arm --force --dest "$DEST" >/dev/null 2>&1
[ ! -e "$PENDING" ] && pass "a confirmed arm removes the pending record" || fail "pending record left after a confirmed arm"
R1="$(runner_now)"
lost arm --force --dest "$WORK/other"; rc=$?
[ "$rc" -eq 4 ] && [ -x "$R1" ] && [ "$(runners)" = 2 ] && [ -e "$PENDING" ] && pass "a forced replacement that is not confirmed keeps the old runner and stays pending" || fail "unconfirmed replacement rc=$rc, $(runners) runners"
lost disarm; rc=$?
[ "$rc" -eq 4 ] && [ -e "$WORK/pending-first" ] && [ -e "$PENDING" ] && pass "an unconfirmed disarm stays pending" || fail "unconfirmed disarm rc=$rc"
case "$(pending_doctor)" in *"WARN C149"*"not confirmed"*) pass "an unconfirmed disarm is WARN" ;; *) fail "unconfirmed disarm: $(pending_doctor)" ;; esac
bash "$CAD" disarm >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && [ ! -e "$PENDING" ] && pass "a confirmed disarm removes the pending record" || fail "disarm rc=$rc, pending record left"
: > "$WORK/tab"; rm -rf "${HISTORY_ARCHIVE_RUNNER_DIR:?}" "${HIMMEL_STATE_DIR:?}/history-archive"

echo "== two scheduled runs copy what aged in between, and the source never changes"
rm -rf "$SRC" "$DEST" "${HIMMEL_JOBS_DIR:?}"/*
mk proj-a/old1.jsonl 60
mk proj-a/old2.jsonl 45
mk proj-b/sub/agent-old3.jsonl 30
mk proj-a/aging.jsonl 12
mk proj-a/fresh.jsonl 1
before="$(snapshot)"
out="$(run --source "$SRC" --dest "$DEST" --older-than 20)"; rc=$?
[ "$rc" -eq 0 ] && pass "first run exits 0" || fail "first run rc=$rc: $out"
[ "$(zst_count)" = 3 ] && [ "$(ledger_rows)" = 3 ] && pass "first run copies the three old transcripts" || fail "first run: $(zst_count) copies, $(ledger_rows) rows"
[ "$(snapshot)" = "$before" ] && pass "source unchanged after run 1" || fail "source changed by run 1"
[ "$(job_field status)" = ok ] && [ "$(job_field exit_code)" = 0 ] && [[ "$(job_field last_success_ts)" =~ ^[0-9]+$ ]] && pass "run 1 wrote one ok status file for the job" || fail "status file: $(cat "$HIMMEL_JOBS_DIR/history-archive.json" 2>&1)"
grep -q '^transcript-archive-cadence: ok ' <<< "$out" && pass "run 1 prints one status line" || fail "no status line: $out"
grep -qx 'older_than=20' "$HIMMEL_STATE_DIR/history-archive/config" && pass "run 1 records the copy age for the doctor" || fail "config: $(cat "$HIMMEL_STATE_DIR/history-archive/config" 2>&1)"
portable_touch_ago $((25 * MIN_PER_DAY)) "$SRC/proj-a/aging.jsonl"
before="$(snapshot)"
out="$(run --source "$SRC" --dest "$DEST" --older-than 20)"; rc=$?
[ "$rc" -eq 0 ] && [ "$(zst_count)" = 4 ] && [ "$(ledger_rows)" = 4 ] && pass "second run copies exactly the transcript that aged in between" || fail "second run rc=$rc: $(zst_count) copies, $(ledger_rows) rows"
[ "$(snapshot)" = "$before" ] && pass "source unchanged after run 2" || fail "source changed by run 2"
out="$(run --source "$SRC" --dest "$DEST" --older-than 20)"
[ "$(zst_count)" = 4 ] && [ "$(ledger_rows)" = 4 ] && pass "a third run with nothing new copies nothing" || fail "third run copied again"
zstd -t -q "$DEST/proj-a/aging.jsonl.zst" 2>/dev/null && pass "the new copy decompresses" || fail "new copy corrupt"

echo "== failures and partial runs"
first_ok="$(job_field last_success_ts)"
out="$(run --source "$WORK/does-not-exist" --dest "$DEST")"; rc=$?
[ "$rc" -eq 2 ] && [ "$(job_field status)" = failed ] && [ "$(job_field error_code)" = rc-2 ] && [ "$(job_field last_success_ts)" = "$first_ok" ] && pass "a refused run exits 2, records failed and keeps the last success" || fail "refused run rc=$rc: $(cat "$HIMMEL_JOBS_DIR/history-archive.json")"
run --source "$WORK/does-not-exist" --dest "$DEST" --older-than 1 >/dev/null
grep -qx 'older_than=20' "$HIMMEL_STATE_DIR/history-archive/config" && pass "a failed run leaves the copy age of the last good copy alone" || fail "a failed run changed the copy age"
out="$(run --dest)"; rc=$?
[ "$rc" -eq 1 ] && pass "run with a flag as the --dest value exits 1" || fail "run bad usage rc=$rc"
out="$(run --source "$SRC" --dest "$DEST" --bogus)"; rc=$?
[ "$rc" -eq 1 ] && pass "run with an unknown argument exits 1" || fail "run bogus rc=$rc"
rm -rf "$DEST"
out="$(SHIM_SLEEP=2 run --source "$SRC" --dest "$DEST" --older-than 20 --budget-seconds 1)"; rc=$?
[ "$rc" -eq 3 ] && [ "$(job_field status)" = partial ] && [ "$(job_field last_success_ts)" = "$first_ok" ] && pass "a budget-limited run exits 3, records partial and does not count as a success" || fail "partial run rc=$rc: $(cat "$HIMMEL_JOBS_DIR/history-archive.json")"

echo "== the doctor warns when the last good copy is older than retention minus copy age"
NOW=1800000000
export HIMMEL_DOCTOR_NOW=$NOW
doctor() { bash "$REPO/scripts/himmel-doctor.sh" --only C149 --no-color --root "$REPO" 2>&1; }
job_file() { printf '{"job": "history-archive", "last_run_ts": %s, "last_success_ts": %s, "exit_code": %s, "status": "%s", "error_code": ""}\n' "$1" "$2" "$3" "$4" > "$HIMMEL_JOBS_DIR/history-archive.json"; }
status_file() {
    local c="$HIMMEL_STATE_DIR/history-archive/config"
    job_file "$@"
    [ ! -f "$c" ] || { grep -v '^ok_ts=' "$c" > "$c.new"; printf 'ok_ts=%s\n' "$2" >> "$c.new"; mv -f "$c.new" "$c"; }
}
days_ago() { echo $((NOW - $1 * 86400)); }
config() { mkdir -p "$HIMMEL_STATE_DIR/history-archive"; printf 'older_than=%s\nsource=%s\ndest=%s\n' "$1" "$SRC" "$DEST" > "$HIMMEL_STATE_DIR/history-archive/config"; }
retention() { printf '{"cleanupPeriodDays": %s}\n' "$1" > "$CLAUDE_CONFIG_DIR/settings.json"; }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1: [$2] lacks [$3]" ;; esac; }
lacks() { case "$2" in *"$3"*) fail "$1: [$2] has [$3]" ;; *) pass "$1" ;; esac; }

rm -f "$HIMMEL_JOBS_DIR"/*.json "$CLAUDE_CONFIG_DIR/settings.json"
rm -rf "$HIMMEL_STATE_DIR/history-archive"
out="$(doctor)"
has "no status file is INFO: the schedule is opt-in" "$out" "INFO C149-history-copy-schedule"
lacks "no status file is not a WARN" "$out" "WARN C149"

retention 0
out="$(doctor)"
has "a refused retention value is WARN before anything ever ran" "$out" "WARN C149-history-copy-schedule"
rm -f "$CLAUDE_CONFIG_DIR/settings.json"

armed_since() { mkdir -p "$HIMMEL_STATE_DIR/history-archive"; printf 'armed_ts=%s\nolder_than=%s\nsource=%s\ndest=%s\nconfig_dir=%s\n' "$(days_ago "$1")" "${2:-20}" "$SRC" "$DEST" "${3:-$CLAUDE_CONFIG_DIR}" > "$HIMMEL_STATE_DIR/history-archive/armed"; }
armed_since 1
out="$(doctor)"
has "armed yesterday and not run yet is INFO" "$out" "INFO C149-history-copy-schedule"
armed_since 3
out="$(doctor)"
has "armed three days ago and never run is WARN" "$out" "WARN C149-history-copy-schedule"
has "the WARN says the schedule never ran" "$out" "has never run"
armed_since 2 29
has "with a safe gap of 1 day a schedule armed 2 days ago that never ran is WARN" "$(doctor)" "has never run"
armed_since 1 30
has "a scheduled copy age that can never be safe is WARN before the first run" "$(doctor)" "is not below the retention in force"
armed_since 3 29; config 20
status_file "$(days_ago 1)" "$(days_ago 4)" 2 failed
out="$(doctor)"
has "after a change from 20 to 29 days the gap of the new schedule counts" "$out" "longest safe gap is 1 days"
has "the recovery command takes the copy age of the schedule" "$out" " --older-than 29 "
armed_since 3 20; config 5
status_file "$(days_ago 1)" "$(days_ago 15)" 0 ok
has "a good run by hand with a smaller copy age does not widen the gap" "$(doctor)" "longest safe gap is 10 days"
rm -f "$HIMMEL_JOBS_DIR"/*.json
rm -f "$HIMMEL_STATE_DIR/history-archive/armed"

config 20
status_file "$(days_ago 1)" "$(days_ago 15)" 0 ok
out="$(doctor)"
has "the recovery command keeps the copy age" "$out" " --older-than 20 "
KEEP="$DEST"; DEST="$WORK/two words;x"; config 10; DEST="$KEEP"; status_file "$(days_ago 1)" "$(days_ago 25)" 0 ok
has "the recovery command quotes the folder" "$(doctor)" "$(printf 'run --dest %q --older-than 10' "$WORK/two words;x")"
config 20; status_file "$(days_ago 1)" "$(days_ago 15)" 0 ok
out="$(doctor)"
has "default retention 30, copy age 20, last copy 15 days ago: WARN" "$out" "WARN C149-history-copy-schedule"
has "the WARN names the safe gap" "$out" "longest safe gap is 10 days"
has "the WARN names the age of the last copy" "$out" "15 days ago"
status_file "$(days_ago 1)" "$(days_ago 5)" 0 ok
out="$(doctor)"
has "a last copy 5 days ago is OK" "$out" "OK   C149-history-copy-schedule"
lacks "a fresh copy raises no WARN" "$out" "WARN C149"
status_file "$(days_ago 1)" "$(days_ago 10)" 0 ok
out="$(doctor)"
has "exactly at the safe gap is still OK" "$out" "OK   C149-history-copy-schedule"
status_file "$(days_ago 1)" "$(days_ago 11)" 0 ok
out="$(doctor)"
has "one day past the safe gap is WARN" "$out" "WARN C149-history-copy-schedule"

config 30; armed_since 1 20; status_file "$(days_ago 1)" "$(days_ago 1)" 0 ok
out="$(doctor)"
has "a corrected copy age whose first copy is still to come is WARN" "$out" "WARN C149-history-copy-schedule"
has "its advice is to run the copy with the corrected age" "$out" " --older-than 20 "
lacks "it does not ask for the re-arm that was already done" "$out" " --force"
rm -f "$HIMMEL_STATE_DIR/history-archive/armed"; config 20

retention 3650
status_file "$(days_ago 1)" "$(days_ago 15)" 0 ok
out="$(doctor)"
has "a retention override of 3650 widens the gap, so 15 days is OK" "$out" "OK   C149-history-copy-schedule"
retention 21
status_file "$(days_ago 1)" "$(days_ago 2)" 0 ok
out="$(doctor)"
has "retention 21 with copy age 20 leaves a 1 day gap: 2 days is WARN" "$out" "WARN C149-history-copy-schedule"
has "the WARN names the retention in force" "$out" "retention 21"
retention 15
status_file "$(days_ago 1)" "$(days_ago 1)" 0 ok
out="$(doctor)"
has "a copy age at or above retention can never be safe: WARN" "$out" "WARN C149-history-copy-schedule"
retention 0
status_file "$(days_ago 1)" "$(days_ago 5)" 0 ok
out="$(doctor)"
has "a retention value that Claude Code refuses is WARN" "$out" "WARN C149-history-copy-schedule"
has "that WARN names the setting" "$out" "cleanupPeriodDays"
rm -f "$CLAUDE_CONFIG_DIR/settings.json"

echo "== the doctor warns when a Claude home keeps history for less than 180 days"
export HIMMEL_DOCTOR_MANAGED_DIR="$WORK/managed"
mkdir -p "$WORK/claudebin"; printf '#!/bin/sh\nexit 0\n' > "$WORK/claudebin/claude"; chmod +x "$WORK/claudebin/claude"
period() { PATH="$WORK/claudebin:$PATH" bash "$REPO/scripts/himmel-doctor.sh" --only C156 --no-color --root "$REPO" 2>&1; }
no_claude() { PATH="$no_claude_path" HOME="$WORK/laneonly" CLAUDE_CONFIG_DIR="$WORK/laneonly/.claude" bash "$REPO/scripts/himmel-doctor.sh" --only C156 --no-color --root "$REPO" 2>&1; }
mkdir -p "$WORK/laneonly" "$WORK/plain-tools"
for tool in git jq node; do ln -s "$(command -v "$tool")" "$WORK/plain-tools/$tool"; done
# shellcheck source=scripts/lib/hermetic-path.sh
# shellcheck disable=SC1091
no_claude_path="$WORK/plain-tools:$(. "$REPO/scripts/lib/hermetic-path.sh" && scrub_path "$PATH" claude)"
has "no Claude Code at all: not checked" "$(no_claude)" "INFO C156-history-retention: Claude Code is not on this computer"
mkdir -p "$WORK/laneonly/.claude-deepseek"
has "only a DeepSeek home and no claude on the path: WARN" "$(no_claude)" "WARN C156-history-retention"
out="$(period)"
has "no settings file means 30 days: WARN" "$out" "WARN C156-history-retention"
has "the WARN has the repair in one line" "$out" "set \"cleanupPeriodDays\": 180 in $CLAUDE_CONFIG_DIR/settings.json"
for days in 30 179; do
    retention "$days"
    has "a chosen $days is WARN" "$(period)" "$CLAUDE_CONFIG_DIR ($days days)"
done
for days in 180 3650; do
    retention "$days"
    has "$days is OK" "$(period)" "OK   C156-history-retention"
done
printf '{"cleanupPeriodDays": "canary-value", "env": {"X": "canary-value"}}\n' > "$CLAUDE_CONFIG_DIR/settings.json"
out="$(period)"
has "a value that is no number is WARN" "$out" "WARN C156-history-retention"
lacks "nothing of the file is printed" "$out" "canary-value"
retention 180
for extra in .claude-deepseek .claude-openrouter; do
    mkdir -p "$HOME/$extra"
    printf '{"cleanupPeriodDays": 30}\n' > "$HOME/$extra/settings.json"
    out="$(period)"
    has "an extra home below 180 is WARN: $extra" "$out" "$HOME/$extra (30 days)"
    lacks "the main home is not blamed for $extra" "$out" "$CLAUDE_CONFIG_DIR (180 days)"
    rm -rf "${HOME:?}/$extra"
done
proj="$WORK/period-project"; mkdir -p "$proj/.claude" "$proj/sub" "$HIMMEL_DOCTOR_MANAGED_DIR/managed-settings.d"; git -C "$proj" init -q
in_proj() { (cd "$proj/sub" && period); }
days_in() { printf '{"cleanupPeriodDays": %s}\n' "$2" > "$1"; }
days_in "$proj/.claude/settings.json" 30
out="$(in_proj)"
has "a project's own 30 stands over the user's 180: WARN" "$out" "$proj/.claude/settings.json (30 days, it stands over your own number in this project)"
has "a traced git does not hide the project's 30" "$(cd "$proj/sub" && GIT_TRACE=1 period)" "$proj/.claude/settings.json (30 days"
has "its repair names that file" "$out" "180 in $proj/.claude/settings.json, or remove it there"
retention 30; has "with both below 180 the repair names both files" "$(in_proj)" "180 in $CLAUDE_CONFIG_DIR/settings.json; the extra homes take it over when they are seeded again; raise cleanupPeriodDays to 180 in $proj/.claude/settings.json"; retention 180
mkdir -p "$HOME/.claude-openrouter"; days_in "$HOME/.claude-openrouter/settings.json" 30
has "a low project and a low launcher's home both get their repair" "$(in_proj)" "180 in $proj/.claude/settings.json, or remove it there; seed that home again"
rm -rf "${HOME:?}/.claude-openrouter"
has "outside that project the check is OK" "$(period)" "OK   C156-history-retention"
days_in "$proj/.claude/settings.local.json" 3650
has "a project's local number stands over its shared one" "$(in_proj)" "OK   C156-history-retention"
retention 30; has "the user's 30 still deletes when Claude Code starts outside a project with 3650" "$(in_proj)" "$CLAUDE_CONFIG_DIR (30 days, in sessions started outside this project)"; retention 180
m="$HIMMEL_DOCTOR_MANAGED_DIR"
days_in "$m/managed-settings.json" 20
out="$(in_proj)"
has "a managed number stands over the project's" "$out" "managed settings decide, $m/managed-settings.json"
has "the managed number is named" "$out" "(20 days)"
days_in "$m/managed-settings.d/10.json" 20; days_in "$m/managed-settings.d/20.json" 200
has "the last managed drop-in counts" "$(in_proj)" "OK   C156-history-retention"
retention 30
has "a managed 200 stands over the user's 30: OK" "$(period)" "OK   C156-history-retention: managed settings keep session history for 200 days"
printf '{"model": "x"}\n' > "$CLAUDE_CONFIG_DIR/remote-settings.json"
has "a server policy without the key hides the managed files, so the user's 30 counts" "$(period)" "$CLAUDE_CONFIG_DIR (30 days)"
printf '{"managedSourcesBehavior": "merge", "model": "x"}\n' > "$CLAUDE_CONFIG_DIR/remote-settings.json"
has "with merge the managed files count too" "$(period)" "for 200 days"
printf '{"managedSourcesBehavior": "merge", "cleanupPeriodDays": 200}\n' > "$m/managed-settings.json"; rm -f "$m/managed-settings.d"/*.json
printf '{"model": "x"}\n' > "$CLAUDE_CONFIG_DIR/remote-settings.json"
has "a lower source cannot switch merging on" "$(period)" "$CLAUDE_CONFIG_DIR (30 days)"
printf '{"model": null}\n' > "$CLAUDE_CONFIG_DIR/remote-settings.json"
has "a server policy with empty keys alone hides nothing" "$(period)" "for 200 days"
printf '{"policyHelper": {"path": "/opt/policy"}}\n' > "$m/managed-settings.json"; retention 180
has "a computed policy is said to be unknown" "$(period)" "INFO C156-history-retention: a helper program computes the managed settings"
printf '{"managedSourcesBehavior": "merge", "model": "x"}\n' > "$CLAUDE_CONFIG_DIR/remote-settings.json"; retention 30
has "a helper of a lower source is not used, so the user's 30 counts" "$(period)" "before 180 days in: $CLAUDE_CONFIG_DIR (30 days)"
printf '{"policyHelper": {"path": "/opt/policy"}}\n' > "$CLAUDE_CONFIG_DIR/remote-settings.json"
has "a helper named by the server is not used" "$(period)" "before 180 days in: $CLAUDE_CONFIG_DIR (30 days)"
days_in "$m/managed-settings.json" 200
printf '{"managedSourcesBehavior": "first-wins"}\n' > "$CLAUDE_CONFIG_DIR/remote-settings.json"
has "a server policy of control keys alone hides nothing" "$(period)" "for 200 days"
days_in "$CLAUDE_CONFIG_DIR/remote-settings.json" 15
has "the server's number comes first" "$(period)" "$CLAUDE_CONFIG_DIR/remote-settings.json (15 days)"
rm -f "$CLAUDE_CONFIG_DIR/remote-settings.json"
mkdir -p "$WORK/plutil-shim"; cat > "$WORK/plutil-shim/plutil" <<'STUB'
#!/bin/sh
cat "$5"
STUB
chmod +x "$WORK/plutil-shim/plutil"
days_in "$WORK/mdm.plist" 25
has "an MDM number comes before the managed files" "$(PATH="$WORK/plutil-shim:$PATH" HIMMEL_DOCTOR_MDM_PLIST="$WORK/mdm.plist" period)" "$WORK/mdm.plist (25 days)"
retention 180
rm -rf "$HIMMEL_DOCTOR_MANAGED_DIR"
days_in "$CLAUDE_CONFIG_DIR/remote-settings.json" 30; mkdir -p "$HOME/.claude-deepseek"; days_in "$HOME/.claude-deepseek/settings.json" 20
has "a low managed number and a low launcher's home both get their repair" "$(period)" "does not count against it. For the rest: seed that home again"
rm -rf "${HOME:?}/.claude-deepseek"
days_in "$CLAUDE_CONFIG_DIR/remote-settings.json" 3650
for extra in .claude-deepseek .claude-openrouter; do
    mkdir -p "$HOME/$extra"; days_in "$HOME/$extra/settings.json" 30; days_in "$HOME/$extra/remote-settings.json" 3650
    has "a server policy does not count in a launcher's home: $extra" "$(period)" "before 180 days in: $HOME/$extra (30 days)"
    has "its repair is to seed it again: $extra" "$(period)" "seed that home again"
    retention 30
    has "with 30 in the main settings file, that number is raised first: $extra" "$(period)" "180 in $CLAUDE_CONFIG_DIR/settings.json; the extra homes take it over when they are seeded again"
    retention 180
    days_in "$HOME/$extra/settings.json" 180; days_in "$HOME/$extra/remote-settings.json" 30
    has "and does not blame it either: $extra" "$(period)" "OK   C156-history-retention: managed settings keep session history for 3650 days"
    rm -rf "${HOME:?}/$extra"
done
rm -f "$CLAUDE_CONFIG_DIR/remote-settings.json"
mkdir -p "$HOME/.claude" "$HOME/.claude-openrouter"
printf '{"cleanupPeriodDays": 30}\n' > "$HOME/.claude/settings.json"
printf '{"cleanupPeriodDays": 180}\n' > "$HOME/.claude-openrouter/settings.json"
has "asked from a launcher's session, the main home is looked at" "$(CLAUDE_CONFIG_DIR="$HOME/.claude-openrouter" period)" "$HOME/.claude (30 days)"
rm -rf "${HOME:?}/.claude-openrouter" "$HOME/.claude/settings.json"
rm -f "$CLAUDE_CONFIG_DIR/settings.json"

echo "== a copy counts only for the schedule of the same store and folder"
FIXED_NOW="$NOW"; NOW="$(date +%s)"; export HIMMEL_DOCTOR_NOW="$NOW"
OTHER="$WORK/claude-other"; mkdir -p "$OTHER/projects/p"; cp -p "$SRC/proj-a/old1.jsonl" "$OTHER/projects/p/"
by_hand() {
    rm -f "$HIMMEL_STATE_DIR/history-archive/"*; armed_since 20; config 20; status_file "$(days_ago 1)" "$(days_ago 15)" 0 ok
    out="$(CLAUDE_CONFIG_DIR="$1" run --older-than 5 "${@:2}")" || fail "setup: the copy by hand failed: $out"
    cp "$HIMMEL_JOBS_DIR/history-archive.json" "$WORK/by-hand.json"
    out="$(doctor)"
}
by_hand "$OTHER" --dest "$DEST-b"
has "a good copy of another account's store does not quiet the doctor" "$out" "WARN C149-history-copy-schedule"
has "that WARN still counts from the last copy of the schedule" "$out" "15 days ago"
by_hand "$OTHER" --dest "$DEST"
has "a good copy of another store into the same folder does not quiet the doctor" "$out" "WARN C149-history-copy-schedule"
by_hand "$OTHER" --dest "$DEST-b" --source "$SRC"
has "a good copy into another folder does not quiet the doctor" "$out" "WARN C149-history-copy-schedule"
ln -s "$SRC" "$WORK/store-link"
by_hand "$OTHER" --dest "$DEST/." --source "$WORK/store-link"
has "a copy by hand of the schedule's own store and folder counts, also under another spelling" "$out" "OK   C149-history-copy-schedule"
NOW="$FIXED_NOW"; export HIMMEL_DOCTOR_NOW="$NOW"
config 20; KEEP="$DEST"; DEST="$WORK/new-folder"; armed_since 1; DEST="$KEEP"; status_file "$(days_ago 2)" "$(days_ago 2)" 0 ok
has "after a re-arm to another folder the old copy does not count: first run still to come" "$(doctor)" "its first run is still to come"
KEEP="$DEST"; DEST="$WORK/new-folder"; armed_since 3; DEST="$KEEP"
has "three days later without a copy there it is WARN" "$(doctor)" "WARN C149-history-copy-schedule"
printf '{"cleanupPeriodDays": 21}\n' > "$OTHER/settings.json"
armed_since 5 20 "$OTHER"; config 20; status_file "$(days_ago 2)" "$(days_ago 2)" 0 ok
has "the retention comes from the settings of the schedule's own account" "$(doctor)" "retention 21"
armed_since 5 25 "$OTHER"; config 25
has "its advice to re-arm names that account" "$(doctor)" "CLAUDE_CONFIG_DIR=$OTHER bash"

echo "== freshness comes from the one record of the last good copy"
NOW="$(date +%s)"; export HIMMEL_DOCTOR_NOW="$NOW"
rm -f "$HIMMEL_STATE_DIR/history-archive/"*; armed_since 20; config 20; status_file "$(days_ago 15)" "$(days_ago 15)" 0 ok
job_file "$(days_ago 1)" "$(days_ago 1)" 0 ok
has "a success in the status file alone, as another state folder's copy leaves it, does not count" "$(doctor)" "15 days ago"
mkdir -p "$WORK/shim-mv"
printf '#!/usr/bin/env bash\ncase "$*" in */history-archive/config) exit 1 ;; esac\nexec %q "$@"\n' "$(command -v mv)" > "$WORK/shim-mv/mv"; chmod +x "$WORK/shim-mv/mv"
out="$(PATH="$WORK/shim-mv:$PATH" run --source "$SRC" --dest "$DEST" --older-than 20)"
has "setup: the record of this copy could not be written" "$out" "could not record this copy"
has "a success that could not be recorded does not make the copy look fresher" "$(doctor)" "15 days ago"
out="$(run --source "$SRC" --dest "$DEST" --older-than 20)"
has "a recorded success makes the copy fresh" "$(doctor)" "0 days ago"
NOW="$FIXED_NOW"; export HIMMEL_DOCTOR_NOW="$NOW"
config 20

echo "== switched off on purpose"
printf 'disarmed_ts=1799000000\n' > "$HIMMEL_STATE_DIR/history-archive/disarmed"
rm -f "$HIMMEL_STATE_DIR/history-archive/armed"
status_file 1797000000 1797000000 0 ok
out="$(doctor)"
has "a schedule that was switched off is INFO with both dates" "$out" "INFO C149-history-copy-schedule: the scheduled history copy was switched off on 2027-01-03, last copy 2026-12-11"
lacks "a schedule that was switched off is not a WARN" "$out" "WARN C149"
rm -f "$HIMMEL_JOBS_DIR/history-archive.json" "$HIMMEL_STATE_DIR/history-archive/config"
has "switched off before any copy says that there is none" "$(doctor)" "last copy none"
bash "$CAD" arm --dest "$DEST" >/dev/null 2>&1
[ ! -e "$HIMMEL_STATE_DIR/history-archive/disarmed" ] && pass "arm forgets that the schedule was switched off" || fail "arm kept the record of the switch-off"
rm -f "$HIMMEL_STATE_DIR/history-archive/disarmed"
bash "$CAD" disarm >/dev/null 2>&1
grep -qE '^disarmed_ts=[0-9]+$' "$HIMMEL_STATE_DIR/history-archive/disarmed" && pass "disarm records when the schedule was switched off" || fail "disarm recorded no switch-off"
rm -rf "${HIMMEL_STATE_DIR:?}/history-archive"

printf '{"job": "history-archive", "last_run_ts": %s, "last_success_ts": null, "exit_code": 2, "status": "failed", "error_code": "rc-2"}\n' "$(days_ago 1)" > "$HIMMEL_JOBS_DIR/history-archive.json"
out="$(doctor)"
has "a job that never succeeded is WARN" "$out" "WARN C149-history-copy-schedule"
has "a never-succeeded WARN says no copy is on record" "$out" "no successful copy"
retention 30
settings_sum="$(cksum < "$CLAUDE_CONFIG_DIR/settings.json")"
doctor >/dev/null
[ "$(cksum < "$CLAUDE_CONFIG_DIR/settings.json")" = "$settings_sum" ] && pass "the doctor never writes the harness settings" || fail "settings changed"

echo "== what the schedule writes is for its owner only"
UM="$WORK/umask"
(
    umask 022
    CLAUDE_CONFIG_DIR="$UM/claude" HIMMEL_STATE_DIR="$UM/state" HIMMEL_JOBS_DIR="$UM/jobs" HISTORY_ARCHIVE_RUNNER_DIR="$UM/runner" bash "$CAD" arm --force --dest "$UM/dest" >/dev/null 2>&1
    "$(sed -n 's/^[^"]*"\([^"]*\)" # HIMMEL-HistoryArchive$/\1/p' "$WORK/tab")" >/dev/null 2>&1
)
owner_only() { [ -n "$(find "$1" -maxdepth 0 -perm 600 2>/dev/null)" ]; }
owner_only "$UM/state/history-archive/armed" && pass "the record of the schedule is owner only" || fail "the record of the schedule is missing or open to others"
owner_only "$UM/runner/transcript-archive-cadence.log" && pass "the runner's log is owner only" || fail "the runner's log is missing or open to others"

echo
[ "$failures" -eq 0 ] && { echo "transcript-archive-cadence: all passed"; exit 0; }
echo "transcript-archive-cadence: $failures failed"
exit 1
