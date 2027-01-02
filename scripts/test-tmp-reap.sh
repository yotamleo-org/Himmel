#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2086,SC2010,SC2016  # stub scripts expand their own $1; A && B || C reporters; positional split of /proc stat; ls /proc/<pid>/fd probe
# test-tmp-reap.sh: every root is a scratch dir (TMP_REAP_* variables); the real /tmp, ~/.himmel
# and ~/.claude are never touched. Platform guard: POSIX bash 3.2+.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TMP_REAP_SCOPE_REAPER="${TMP_REAP_SCOPE_REAPER:-/bin/true}"
export TMP_REAP_SCOPE_REAPER
# shellcheck source=/dev/null
. "$HERE/lib/portable-timeout.sh"
# shellcheck source=lib/portable-time.sh
. "$HERE/lib/portable-time.sh" || exit 1
SCRIPT="$HERE/tmp-reap.sh"

T="$(mktemp -d "${TMPDIR:-/tmp}/tmp-reap-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
HOLD_PID=""
cleanup() { [ -n "$HOLD_PID" ] && kill "$HOLD_PID" 2>/dev/null; for p in $D_PIDS; do pkill -P "$p" 2>/dev/null; kill "$p" 2>/dev/null; done; rm -rf "$T"; }
trap cleanup EXIT
REAL="$(cd "$T" && pwd -P)" || exit 1
T="$REAL"
export HIMMEL_TMP_ROOT="$T/disk"
export TMP_REAP_GO_FILE="$T/tmp-reap.go" TMP_REAP_MACHINE_ID=test-machine
bash "$HERE/tmp-reap.sh" --allow </dev/null > /dev/null 2>&1 && { echo "FAIL: --allow without a terminal allowed the clean-up" >&2; exit 1; }
echo test-machine > "$TMP_REAP_GO_FILE"
echo 10 > "${TMP_REAP_GO_FILE%.go}.passes"
export TMP_REAP_STATUS_FILE="$T/state/tmp-reap-last.json" TMP_REAP_T3_BIN="$T/no-such-t3" TMP_REAP_REPO="$T/no-such-repo"
D_PIDS=""
fails=0
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)) ;; esac; }
exists()   { [ -e "$2" ] && echo "ok - $1" || { echo "FAIL - $1: $2 missing"; fails=$((fails+1)); }; }
absent()   { [ ! -e "$2" ] && echo "ok - $1" || { echo "FAIL - $1: $2 still exists"; fails=$((fails+1)); }; }

OLD=200001010000
ROOT="$T/tmp"; ARCH="$T/archive"; SESS="$T/sessions"
CL="$ROOT/claude-$(id -u)/-proj"
LIVE=11111111-1111-1111-1111-111111111111
STALE=22222222-2222-2222-2222-222222222222
HELD=33333333-3333-3333-3333-333333333333
DEAD=44444444-4444-4444-4444-444444444444

mkd() { mkdir -p "$1/scratchpad"; printf '{"a":1}\n' > "$1/scratchpad/corpus-x.jsonl"; printf 'junk\n' > "$1/scratchpad/notes.md"; mkdir -p "$1/scratchpad/head"; printf 'checkout\n' > "$1/scratchpad/head/corpus-y.jsonl"; }
old() { touch -t "$OLD" "$@"; }

pstart() { local s; s="$(cat "/proc/$1/stat")"; s="${s##*) }"; set -f; set -- $s; set +f; shift 19; echo "$1"; }

build_tree() {
    rm -rf "$ROOT" "$SESS"; mkdir -p "$CL" "$SESS"
    mkd "$CL/$LIVE"; mkd "$CL/$STALE"; mkd "$CL/$HELD"; mkd "$CL/$DEAD"
    printf '{"pid":%s,"sessionId":"%s","procStart":"%s"}\n' "$$" "$LIVE" "$(pstart $$)" > "$SESS/$$.json"
    printf '{"pid":%s,"sessionId":"%s","procStart":"9000"}\n' "$$" "$STALE" > "$SESS/stale.json"
    mkdir -p "$ROOT/claude-$(id -u)/j9001" "$ROOT/claude-$(id -u)/j9002"
    printf 'r\n' > "$ROOT/claude-$(id -u)/j9001/corpus-a.jsonl"
    printf 'r\n' > "$ROOT/claude-$(id -u)/j9002/corpus-b.jsonl"
    mkdir -p "$ROOT/mog-run.old" "$ROOT/mog-run.new" "$ROOT/unrelated-dir"
    printf 'x\n' > "$ROOT/mog-run.old/f"; printf 'x\n' > "$ROOT/mog-run.new/f"
    old "$CL/$LIVE/scratchpad/corpus-x.jsonl" "$CL/$LIVE/scratchpad" "$CL/$LIVE"
    old "$CL/$STALE/scratchpad/corpus-x.jsonl" "$CL/$STALE/scratchpad" "$CL/$STALE"
    old "$CL/$HELD/scratchpad/corpus-x.jsonl" "$CL/$HELD/scratchpad" "$CL/$HELD"
    old "$CL/$DEAD/scratchpad/corpus-x.jsonl" "$CL/$DEAD/scratchpad" "$CL/$DEAD"
    old "$ROOT/claude-$(id -u)/j9002/corpus-b.jsonl" "$ROOT/claude-$(id -u)/j9002"
    old "$ROOT/mog-run.old/f" "$ROOT/mog-run.old" "$ROOT/unrelated-dir"
}
tree() { local p; echo "$1"; for p in $(pgrep -P "$1"); do tree "$p"; done; }
view() { local p; rm -rf "$T/view"; mkdir -p "$T/view"; for p in $(tree $$); do [ "$p" != "${BASHPID:-}" ] && [ -d "/proc/$p" ] && ln -s "/proc/$p" "$T/view/$p"; done; echo "$T/view"; }
reap() { TMP_REAP_PROC="${TMP_REAP_PROC:-$(view)}" TMP_REAP_TMP_ROOT="$ROOT" TMP_REAP_ARCHIVE_ROOT="$ARCH" TMP_REAP_SESSIONS_DIR="$SESS" TMP_REAP_UID="${TMP_REAP_UID:-99998}" bash "$SCRIPT" "$@" 2>&1; }

echo "== 0. a session record with no session id (made-up process table, any host) =="
BR="$T/broken"; BCL="$BR/tmp/claude-$(id -u)/-proj"; BS="$BR/sessions"
mkdir -p "$BR/bin" "$BR/home"
unset BROKEN_REWRITE FIND_REWRITE PRESERVE_REWRITE NEW_RECORD STUB_ETIME STUB_CWD
printf '#!/bin/sh\ncase "$*" in *etime=*) echo "${STUB_ETIME:-20000-00:00:00}" ;; *) echo "sleep 120 HOME=/x" ;; esac\n' > "$BR/bin/ps"
printf '#!/bin/sh\ncase "$*" in *"-d cwd"*) printf "p1\\nn%%s\\n" "$STUB_CWD"; exit 0 ;; esac\n[ -z "$BROKEN_REWRITE" ] || touch "$BROKEN_REWRITE"\necho p1\necho n/usr/lib/x\n' > "$BR/bin/lsof"
cat > "$BR/bin/find" <<'STUB'
#!/bin/sh
if [ "$2" = -newer ] && [ -n "$FIND_REWRITE" ]; then
    touch "$FIND_REWRITE" || exit 1
elif [ "$2" = '(' ] && [ -n "$PRESERVE_REWRITE" ]; then
    touch "$PRESERVE_REWRITE" || exit 1
fi
[ "$2" != '(' ] || [ -z "$NEW_RECORD" ] || printf '{' > "$NEW_RECORD" || exit 1
exec "$REAL_FIND" "$@"
STUB
chmod +x "$BR/bin/ps" "$BR/bin/lsof" "$BR/bin/find"
REAL_FIND="$(command -v find)"
bsid() { printf '%08d-0000-0000-0000-000000000000' "$1"; }
BRUN="$(bsid 100)"; BNAMED="$(bsid 101)"; BNEWER="$(bsid 200)"
OWN="$BR/tmp/claude-$(id -u)/-own-proj/$(bsid 300)"
broken_tree() {
    local n
    rm -rf "$BR/tmp" "$BS" "$BR/archive"; mkdir -p "$BCL" "$BS"
    for n in 0 1 2 3 4 5 6 7 8 9 100 101 200; do mkd "$BCL/$(bsid "$n")"; done
    mkd "$OWN"
    find "$BR/tmp" -exec touch -t "$OLD" {} +
    printf '{"pid":%s,"sessionId":"%s","procStart":"Thu Dec 24 02:24:00 2026"}\n' "$$" "$BRUN" > "$BS/$$.json"
    printf '{"sessionId":"%s"}\n' "$BNAMED" > "$BS/named.json"
}
broken_rec() { printf '{' > "$BS/$1.json"; [ -z "${2:-}" ] || touch -t "$2" "$BS/$1.json"; }
finished_left() { local n c=0; for n in 0 1 2 3 4 5 6 7 8 9; do [ ! -d "$BCL/$(bsid "$n")" ] || c=$((c+1)); done; echo "$c"; }
breap() {
    HOME="$BR/home" HIMMEL_TMP_ROOT="$BR/disk" TMP_REAP_HOME="$BR/home" TMP_REAP_CRONTAB="$BR/none" TMP_REAP_ATQ="$BR/none" TMP_REAP_AT="$BR/none" \
    TMP_REAP_PLATFORM=darwin TMP_REAP_PROC="$BR/no-proc" TMP_REAP_UID=99998 TMP_REAP_STATUS_FILE="$BR/state/last.json" \
    TMP_REAP_TMP_ROOT="$BR/tmp" TMP_REAP_ARCHIVE_ROOT="$BR/archive" TMP_REAP_SESSIONS_DIR="$BS" REAL_FIND="$REAL_FIND" PATH="$BR/bin:$PATH" bash "$SCRIPT" --apply 2>&1
}
broken_keeps_listed() {
    exists "$1: a running session stays" "$BCL/$BRUN"
    exists "$1: a session whose unreadable record names its id stays" "$BCL/$BNAMED"
}
sleep 3600 & BP=$!; D_PIDS="$D_PIDS $BP"

broken_tree; broken_rec "$BP"
out="$(breap)"; rc=$?
check "0a. control: fresh record of a living process, rc 0" "$rc" 0
check "0a. control: ... every finished folder is kept" "$(finished_left)" 10
broken_keeps_listed "0a. control"
contains "0a. control: ... the record is named" "$out" "session record $BS/$BP.json cannot be read"

broken_tree; broken_rec "$BP" 200006010000
out="$(STUB_CWD=/own/proj breap)"; rc=$?
check "0b. old record of a living process, rc 0" "$rc" 0
exists "0b. the idle folder of another project stays" "$OWN"
check "0b. ... every finished folder stays" "$(finished_left)" 10
broken_keeps_listed "0b. control"
contains "0b. ... and its row gives the reason" "$out" "$OWN (session record cannot be read)"
contains "0b. the old record is named with what it keeps" "$out" "session record $BS/$BP.json cannot be read and its process runs"

broken_tree; broken_rec "$BP" 200006010000
out="$(STUB_CWD=/own/proj STUB_ETIME=00:05 breap)"; rc=$?
check "0n. a process started after the record was written, rc 0" "$rc" 0
check "0n. control: ... ten finished sessions are removed" "$(finished_left)" 0
absent "0n. ... and the record holds no folder" "$OWN"

broken_tree; broken_rec 999999999
out="$(breap)"; rc=$?
check "0c. control: record of a dead process, rc 0" "$rc" 0
check "0c. control: ... ten finished sessions are removed" "$(finished_left)" 0
broken_keeps_listed "0c. control"

broken_tree; broken_rec broken
out="$(breap)"; rc=$?
check "0d. control: fresh record whose name is no number, rc 0" "$rc" 0
check "0d. control: ... every finished folder is kept" "$(finished_left)" 10
broken_keeps_listed "0d. control"
contains "0d. control: ... the record is named" "$out" "session record $BS/broken.json cannot be read"

broken_tree; broken_rec broken 200006010000
touch -t 200012010000 "$BCL/$BNEWER/scratchpad/notes.md"
out="$(breap)"; rc=$?
check "0e. old record whose name is no number, rc 0" "$rc" 0
check "0e. ... does not hold the ten finished sessions for good" "$(finished_left)" 0
broken_keeps_listed "0e. control"
exists "0e. control: a folder changed since the record was written stays" "$BCL/$BNEWER"
contains "0e. control: ... and its row gives the reason" "$out" "$BCL/$BNEWER (session record cannot be read)"
contains "0e. ... and is named with what it still keeps" "$out" "session record $BS/broken.json cannot be read and is over 24h old, only session folders changed since it was written are kept"

broken_tree; broken_rec broken 200006010000; broken_rec second 200106010000
touch -t 200012010000 "$BCL/$BNEWER/scratchpad/notes.md"
out="$(breap)"; rc=$?
check "0f. control: two old records, rc 0" "$rc" 0
exists "0f. control: of two old records, the older one decides what was changed since" "$BCL/$BNEWER"
broken_keeps_listed "0f. control"

broken_tree; broken_rec broken 200006010000; broken_rec "$BP"
out="$(breap)"; rc=$?
check "0g. control: a fresh record beside an old one, rc 0" "$rc" 0
check "0g. control: a fresh record beside an old one keeps every folder" "$(finished_left)" 10
broken_keeps_listed "0g. control"

broken_tree; broken_rec broken 200006010000
touch -t 200106010000 "$BR/mark"
out="$(BROKEN_REWRITE="$BS/broken.json" breap)"; rc=$?
check "0h. an old record written again during the run, rc 0" "$rc" 0
check "0h. the record advanced" "$([ "$BS/broken.json" -nt "$BR/mark" ] && echo yes)" yes
check "0h. ... keeps every finished folder" "$(finished_left)" 10

broken_tree; broken_rec broken 200006010000
touch -t 200012010000 "$BCL/$(bsid 0)/scratchpad/notes.md"
out="$(FIND_REWRITE="$BS/broken.json" breap)"; rc=$?
check "0i. rewrite as find opens the reference, rc 0" "$rc" 0
check "0i. find advanced the record" "$([ "$BS/broken.json" -nt "$BR/mark" ] && echo yes)" yes
exists "0i. the active folder stays" "$BCL/$(bsid 0)"
check "0i. every finished folder stays" "$(finished_left)" 10

broken_tree; broken_rec broken 200006010000; broken_rec second 200106010000
out="$(BROKEN_REWRITE="$BS/second.json" breap)"; rc=$?
check "0j. rewrite of the newer of two old records, rc 0" "$rc" 0
check "0j. the newer record advanced" "$([ "$BS/second.json" -nt "$BR/mark" ] && echo yes)" yes
check "0j. every finished folder stays" "$(finished_left)" 10

broken_tree; broken_rec broken 200006010000
out="$(PRESERVE_REWRITE="$BS/broken.json" breap)"; rc=$?
check "0k. rewrite during archival, rc 0" "$rc" 0
check "0k. archival advanced the record" "$([ "$BS/broken.json" -nt "$BR/mark" ] && echo yes)" yes
check "0k. every finished folder stays" "$(finished_left)" 10

broken_tree
out="$(NEW_RECORD="$BS/late.json" breap)"; rc=$?
check "0m. a new unreadable record during archival, rc 0" "$rc" 0
check "0m. the record was written" "$([ -f "$BS/late.json" ] && echo yes)" yes
check "0m. every finished folder stays" "$(finished_left)" 10
kill "$BP" 2>/dev/null

[ -r /proc/self/stat ] || { echo "SKIP - no /proc on this host: the rows below read liveness from /proc ($fails failure(s) above)"; [ "$fails" -eq 0 ]; exit; }

build_tree
( exec 3< "$CL/$HELD/scratchpad/notes.md"; exec sleep 3600 ) &
HOLD_PID=$!; D_PIDS="$D_PIDS $HOLD_PID"
i=0; while [ "$i" -lt 50 ] && ! grep -q notes.md <<<"$(ls -l "/proc/$HOLD_PID/fd" 2>/dev/null)"; do sleep 0.1; i=$((i+1)); done

echo "== 1. dry-run changes nothing =="
before="$(find "$ROOT" | sort)"
out="$(TMP_REAP_PROC=/proc reap)"; rc=$?
after="$(find "$ROOT" | sort)"
check "dry-run rc 0" "$rc" 0
check "dry-run leaves the tree identical" "$before" "$after"
absent "dry-run writes no archive" "$ARCH"
contains "dry-run lists a REAP row" "$out" "REAP"
contains "dry-run lists a KEEP row" "$out" "KEEP"

echo "== 8. failed preserve -> no reap =="
: > "$T/not-a-dir"
out="$(TMP_REAP_PROC="$(view)" TMP_REAP_UID=99998 TMP_REAP_ARCHIVE_ROOT="$T/not-a-dir/archive" TMP_REAP_TMP_ROOT="$ROOT" TMP_REAP_SESSIONS_DIR="$SESS" bash "$SCRIPT" --apply 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && echo "ok - failed preserve exits non-zero" || { echo "FAIL - failed preserve rc=$rc"; fails=$((fails+1)); }
exists "dead session dir survives a failed preserve" "$CL/$DEAD"
exists "old judge dir survives a failed preserve" "$ROOT/claude-$(id -u)/j9002"
contains "failed preserve is reported" "$out" "preserve failed"

echo "== --apply =="
out="$(reap --apply)"; rc=$?
check "apply rc 0" "$rc" 0
exists "2. live session dir kept" "$CL/$LIVE"
exists "2. live session file kept" "$CL/$LIVE/scratchpad/corpus-x.jsonl"
absent "3. pid-reuse json does not protect a dead dir" "$CL/$STALE"
exists "4. open-fd dir kept" "$CL/$HELD"
absent "5. dead session dir reaped" "$CL/$DEAD"
exists "6. young judge dir kept" "$ROOT/claude-$(id -u)/j9001"
absent "6. old judge dir reaped" "$ROOT/claude-$(id -u)/j9002"
absent "7. old fixture reaped" "$ROOT/mog-run.old"
exists "7. young fixture kept" "$ROOT/mog-run.new"
exists "unrelated dir never touched" "$ROOT/unrelated-dir"

echo "== manifest =="
M="$ARCH/$(date +%Y-%m)/../MANIFEST.jsonl"
[ -f "$M" ] || M="$ARCH/MANIFEST.jsonl"
exists "manifest written" "$M"
row="$(jq -c --arg id "$DEAD" 'select(.id==$id and .kind=="judge-corpus")' "$M" 2>/dev/null)"
[ -n "$row" ] && echo "ok - dead-dir manifest row present" || { echo "FAIL - no manifest row for $DEAD"; fails=$((fails+1)); }
dest="$(printf '%s' "$row" | jq -r .dest)"
exists "archived copy exists at dest" "$dest"
check "manifest sha256 matches the copy" "$(printf '%s' "$row" | jq -r .sha256)" "$(sha256sum "$dest" | cut -d' ' -f1)"
check "manifest bytes matches" "$(printf '%s' "$row" | jq -r .bytes)" "$(wc -c < "$dest" | tr -d ' ')"
check "manifest row has all keys" "$(printf '%s' "$row" | jq -r '[.src,.dest,.sha256,.bytes,.id,.kind,.archived_at]|map(select(.==null))|length')" 0
check "checkout dir (head/) not archived" "$(jq -r --arg id "$DEAD" 'select(.id==$id)|.src' "$M" | grep -c '/head/')" 0
check "non-whitelisted notes.md not archived" "$(jq -r --arg id "$DEAD" 'select(.id==$id)|.src' "$M" | grep -c 'notes.md')" 0
check "live dir has no manifest row" "$(jq -r --arg id "$LIVE" 'select(.id==$id)|.id' "$M" | wc -l | tr -d ' ')" 0
check "young judge dir has no manifest row" "$(jq -r 'select(.id=="j9001")|.id' "$M" | wc -l | tr -d ' ')" 0

echo "== 9. an archive target that already exists with DIFFERENT content: dir kept, earlier copy untouched =="
build_tree; rm -rf "$ARCH"
pre="$ARCH/$(date +%Y-%m)/judge-corpus/j9002/corpus-b.jsonl"
mkdir -p "${pre%/*}"; printf 'earlier archive, different bytes\n' > "$pre"
want="$(sha256sum "$pre" | cut -d' ' -f1)"
out="$(reap --apply)"; rc=$?
[ "$rc" -ne 0 ] && echo "ok - collision exits non-zero" || { echo "FAIL - collision rc=$rc"; fails=$((fails+1)); }
exists "colliding judge dir is kept" "$ROOT/claude-$(id -u)/j9002"
exists "its source file is kept" "$ROOT/claude-$(id -u)/j9002/corpus-b.jsonl"
check "earlier archive copy is byte-identical" "$(sha256sum "$pre" | cut -d' ' -f1)" "$want"
contains "collision is reported as a failed preserve" "$out" "preserve failed"

echo "== 10. unreadable /proc entries: same-uid refuses --apply, other-uid warns =="
FP="$T/proc"; rm -rf "$FP"; mkdir -p "$FP/100" "$FP/200"; ln -s "$T" "$FP/100/cwd"
build_tree; rm -rf "$ARCH"
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "same-uid unreadable entry: --apply rc 2" "$rc" 2
contains "same-uid refusal is reported" "$out" "1 same-uid /proc entr(ies) unreadable: a live dir could be held by one; refusing --apply"
exists "refusal reaps no fixture" "$ROOT/mog-run.old"
exists "refusal reaps no dead session dir" "$CL/$DEAD"
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap)"; rc=$?
check "same-uid unreadable entry: dry-run rc 0" "$rc" 0
contains "dry-run warns that --apply would refuse" "$out" "--apply would refuse"
out="$(TMP_REAP_PROC="$FP" TMP_REAP_UID=99999 reap --apply)"; rc=$?
check "other-uid unreadable entry: --apply rc 0" "$rc" 0
contains "other-uid entry only warns" "$out" "WARN tmp-reap: 1 other-uid /proc entries unreadable (expected on a multi-user host; not checked)"
absent "other-uid entry: fixture reaped" "$ROOT/mog-run.old"
absent "other-uid entry: dead session dir reaped" "$CL/$DEAD"
rm -rf "$FP/200"; build_tree
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "readable fake proc: --apply rc 0" "$rc" 0
case "$out" in *WARN*) echo "FAIL - readable fake proc printed a WARN"; fails=$((fails+1)) ;; *) echo "ok - readable fake proc prints no WARN" ;; esac
absent "readable fake proc: fixture reaped" "$ROOT/mog-run.old"

build_tree
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$T/no-such-proc" reap --apply)"; rc=$?
check "missing census root: --apply rc 2" "$rc" 2
exists "missing census root reaps nothing" "$ROOT/mog-run.old"
mkdir -p "$T/empty-proc"; build_tree
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$T/empty-proc" reap --apply)"; rc=$?
check "census root listing no process: --apply rc 2" "$rc" 2
contains "empty census root is reported" "$out" "lists no process"
exists "empty census root reaps nothing" "$ROOT/mog-run.old"
mkdir -p "$T/bin2"; printf '#!/bin/sh\nexit 1\n' > "$T/bin2/stat"; chmod +x "$T/bin2/stat"
rm -rf "$FP/200"; mkdir -p "$FP/200"
out="$(PATH="$T/bin2:$PATH" TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "unknown owner of an unreadable entry: --apply rc 2" "$rc" 2
exists "unknown owner reaps nothing" "$ROOT/mog-run.old"
printf '#!/bin/sh\necho "File: junk"\nexit 0\n' > "$T/bin2/stat"
out="$(PATH="$T/bin2:$PATH" TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "non-numeric owner output: --apply rc 2" "$rc" 2
exists "non-numeric owner reaps nothing" "$ROOT/mog-run.old"
printf '#!/bin/sh\nrmdir "%s/200"\nexit 1\n' "$FP" > "$T/bin2/stat"
out="$(PATH="$T/bin2:$PATH" TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "pid dir vanished before the owner read is skipped: --apply rc 0" "$rc" 0
mkdir -p "$FP/200"
FPX="$T/procx"; mkdir -p "$FPX"; chmod 000 "$FPX"
build_tree
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FPX" reap --apply)"; rc=$?
chmod 755 "$FPX"
check "existing but unreadable census root: --apply rc 2" "$rc" 2
exists "unreadable census root reaps nothing" "$ROOT/mog-run.old"

rm -rf "$FP/200"; mkdir -p "$FP/300"; printf '300 (x) Z b) S 999 2 3\n' > "$FP/300/stat"
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "comm containing ') Z ' is not a zombie: --apply rc 2" "$rc" 2
exists "spoofed zombie comm reaps nothing" "$ROOT/mog-run.old"
printf '300 (x y) Z 1 2 3\n' > "$FP/300/stat"
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "a real zombie is skipped: --apply rc 0" "$rc" 0
printf '300 (x y) R 999 1 1 0 -1 4194308 0\n' > "$FP/300/stat"
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "a process that is just ending is skipped: --apply rc 0" "$rc" 0
printf '300 (x y) R 999 1 1 0 -1 4194304 0\n' > "$FP/300/stat"
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "the same process while it runs: --apply rc 2" "$rc" 2

rm -rf "$FP/300"; mkdir -p "$FP/1" "$FP/400" "$FP/401" "$FP/402" "$FP/403"
fst() { printf '%s (%s) S %s 1 1 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 %s\n' "$1" "$2" "$3" "$4"; }
fst 1 systemd 0 1 > "$FP/1/stat"
fst 400 kwin 1 4000 > "$FP/400/stat"
build_tree
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "detached non-dumpable daemon: only the unreadable fake 100 refuses (still rc 2)" "$rc" 2
rm -rf "$FP/100"; mkdir -p "$FP/100"; fst 100 d 1 4000 > "$FP/100/stat"
rm -rf "$FP/401" "$FP/402" "$FP/403"
build_tree
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "detached unreadable same-uid entries: --apply rc 0" "$rc" 0
contains "detached entries only warn" "$out" "detached from every live session"
absent "detached entries: dead session dir reaped" "$CL/$DEAD"
mkdir -p "$FP/401" "$FP/402"
printf '401 (child) S %s 1 1\n' "$$" > "$FP/401/stat"
printf '402 (grandchild) S 401 1 1\n' > "$FP/402/stat"
build_tree
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "unreadable child of a live session: --apply rc 2" "$rc" 2
exists "live-session child reaps nothing" "$ROOT/mog-run.old"
rm -rf "$FP/401"
build_tree
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "unreadable grandchild with a broken chain: --apply rc 2" "$rc" 2
rm -rf "$FP/401" "$FP/402"

rm -rf "$FP/403"; mkdir -p "$FP/500"
build_tree; printf '{"pid":999999,"sessionId":"%s","procStart":"5000"}\n' "$DEAD" > "$SESS/dead.json"
fst 500 orphan 1 6000 > "$FP/500/stat"
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "orphan started after a dead session began: --apply rc 2" "$rc" 2
exists "orphan reaps no dead session dir" "$CL/$DEAD"
fst 500 orphan 1 5000 > "$FP/500/stat"
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "orphan started exactly at a dead session's start: --apply rc 2" "$rc" 2
fst 500 orphan 1 4500 > "$FP/500/stat"
build_tree; printf '{"pid":999999,"sessionId":"%s","procStart":"5000"}\n' "$DEAD" > "$SESS/dead.json"
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "daemon started before every dead session: --apply rc 0" "$rc" 0
absent "pre-session daemon: dead session dir reaped" "$CL/$DEAD"
printf '500 (orphan) S 1 1 1\n' > "$FP/500/stat"
build_tree; printf '{"pid":999999,"sessionId":"%s","procStart":"5000"}\n' "$DEAD" > "$SESS/dead.json"
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "orphan with unknown start time: --apply rc 2" "$rc" 2
rm -rf "$FP/500" "$SESS/dead.json"

echo "== 10b. non-dumpable child of a dumpable pre-session helper (1Password-BrowserSupport under chrome) =="
rm -rf "$FP"; mkdir -p "$FP/1" "$FP/10" "$FP/20" "$FP/30"
fst 1 systemd 0 1 > "$FP/1/stat"
fst 10 systemd 1 100 > "$FP/10/stat"
fst 20 chrome 10 500 > "$FP/20/stat"; ln -s "$T" "$FP/20/cwd"; printf 'Name:\tchrome\n' > "$FP/20/status"
fst 30 1Password-BrowserSupport 20 3000 > "$FP/30/stat"
b12587() { build_tree; printf '{"pid":999999,"sessionId":"%s","procStart":"2000"}\n' "$DEAD" > "$SESS/dead.json"; }
b12587
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "non-dumpable child of a dumpable pre-session: --apply rc 0" "$rc" 0
contains "that child is counted detached" "$out" "same-uid non-dumpable"
absent "that child: dead session dir reaped" "$CL/$DEAD"
rm -rf "$FP/20"; fst 30 orphan 10 3000 > "$FP/30/stat"; b12587
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "post-session orphan of non-dumpable systemd: --apply rc 2" "$rc" 2
exists "systemd orphan reaps nothing" "$ROOT/mog-run.old"
mkdir -p "$FP/20"; ln -s "$T" "$FP/20/cwd"; printf 'Name:\tsup\n' > "$FP/20/status"
fst 20 sup "$$" 500 > "$FP/20/stat"; fst 30 orphan 20 3000 > "$FP/30/stat"; b12587
out="$(TMP_REAP_UID="$(id -u)" TMP_REAP_PROC="$FP" reap --apply)"; rc=$?
check "dumpable pre-session ancestor under a live session: --apply rc 2" "$rc" 2
rm -rf "$FP" "$SESS/dead.json"

echo "== 11. FAMILIES does not glob against the caller's cwd =="
build_tree; CWD="$T/cwd"; mkdir -p "$CWD"; : > "$CWD/mog-run.zzz"; : > "$CWD/himmel-fixture.zzz"
out="$(cd "$CWD" && reap --apply)"; rc=$?
check "apply from a cwd with family-named files rc 0" "$rc" 0
absent "11. old fixture reaped despite cwd files" "$ROOT/mog-run.old"

echo "== 16. cache-break archive: manifest row only when sha succeeded =="
build_tree; printf '{"k":1}\n' > "$ROOT/claude-$(id -u)/cache-break-state-aaaa.json"
mkdir -p "$T/nosha"
for t in sha256sum shasum; do printf '#!/bin/sh\nexit 1\n' > "$T/nosha/$t"; chmod +x "$T/nosha/$t"; done
out="$(PATH="$T/nosha:$PATH" reap --apply)"; rc=$?
contains "16. sha failure is reported as a skipped cache-break" "$out" "SKIP cache-break"
check "16. sha failure: --apply exits non-zero" "$([ "$rc" -ne 0 ] && echo nonzero || echo zero)" nonzero
check "16. no cache-break manifest row with an empty sha" "$(jq -r 'select(.kind=="cache-break")|.id' "$ARCH/MANIFEST.jsonl" 2>/dev/null | wc -l | tr -d ' ')" 0
absent "16. the unrecorded copy is removed so a later run retries it" "$ARCH/$(date +%Y-%m)/cache-break/aaaa/cache-break-state-aaaa.json"
out="$(reap --apply)"
check "16. a working sha archives it with a non-empty sha256" "$(jq -r 'select(.kind=="cache-break")|.sha256' "$ARCH/MANIFEST.jsonl" | grep -c '^[0-9a-f]\{64\}$')" 1

echo "== 17. fixture du sums every xargs batch =="
build_tree
for n in a b c; do mkdir -p "$ROOT/mog-run.$n"; head -c 65536 /dev/zero > "$ROOT/mog-run.$n/f"; old "$ROOT/mog-run.$n/f" "$ROOT/mog-run.$n"; done
mkdir -p "$T/onebatch"
printf '#!/bin/sh\nexec %s -n 1 "$@"\n' "$(command -v xargs)" > "$T/onebatch/xargs"; chmod +x "$T/onebatch/xargs"
want=0; for n in old a b c; do want=$((want + $(du -sk "$ROOT/mog-run.$n" | cut -f1))); done
out="$(PATH="$T/onebatch:$PATH" reap)"
contains "17. reported fixture size is the sum of all batches" "$out" "REAP fixture  mog-run.*: 4 entr(ies), ${want}K;"

echo "== 12. scoped to one worker: --judge / --session =="
build_tree
touch -t 200001010000 "$ROOT/claude-$(id -u)/j9001"
out="$(reap --apply --judge 9001)"; rc=$?
check "scoped --judge rc 0" "$rc" 0
absent "12. the named PR's idle judge dir is reaped" "$ROOT/claude-$(id -u)/j9001"
mkdir -p "$ROOT/claude-$(id -u)/j9003"; : > "$ROOT/claude-$(id -u)/j9003/f"
out="$(reap --apply --judge 9003)"; rc=$?
exists "12. a just-touched judge dir (maybe still running) is kept even when named" "$ROOT/claude-$(id -u)/j9003"
mkdir -p "$ROOT/claude-$(id -u)/j9004"; : > "$ROOT/claude-$(id -u)/j9004/f"; portable_touch_ago 120 "$ROOT/claude-$(id -u)/j9004"
out="$(reap --apply --judge 9004)"; rc=$?
exists "12. a judge dir under the 6 h floor is kept in scoped mode too" "$ROOT/claude-$(id -u)/j9004"
exists "12. another worker's old judge dir untouched" "$ROOT/claude-$(id -u)/j9002"
exists "12. fixture untouched by a scoped run" "$ROOT/mog-run.old"
exists "12. dead session untouched by a judge-only scope" "$CL/$DEAD"
build_tree
out="$(reap --apply --session "$DEAD")"; rc=$?
check "scoped --session rc 0" "$rc" 0
absent "12. the named dead session is reaped" "$CL/$DEAD"
exists "12. another session untouched" "$CL/$STALE"
exists "12. judge dir untouched by a session-only scope" "$ROOT/claude-$(id -u)/j9002"
out="$(reap --judge 9a)"; rc=$?
check "non-numeric --judge rc 2" "$rc" 2
out="$(reap --session nope)"; rc=$?
check "malformed --session rc 2" "$rc" 2

echo "== 13. judge holder: .holder = '<pid> <starttime>' =="
JD="$ROOT/claude-$(id -u)"
holder() { printf '%s\n' "$2" > "$1/.holder"; }
sleep 3600 & HOLD_PID=$!; D_PIDS="$D_PIDS $HOLD_PID"
build_tree
mkdir -p "$JD/j9101" "$JD/j9102" "$JD/j9103" "$JD/j9104" "$JD/j9105" "$JD/j9106"
: > "$JD/j9101/f"; holder "$JD/j9101" "$$ $(pstart $$)"; old "$JD/j9101"
: > "$JD/j9102/f"; holder "$JD/j9102" "999999 5"
: > "$JD/j9103/f"; holder "$JD/j9103" "$$ 1"
: > "$JD/j9104/f"; holder "$JD/j9104" "$$ -"; old "$JD/j9104"
: > "$JD/j9105/f"; holder "$JD/j9105" "$$ -"
: > "$JD/j9106/f"; holder "$JD/j9106" "$HOLD_PID $(pstart "$HOLD_PID")"; old "$JD/j9106"
out="$(reap --apply --judge 9101)"; check "13. scoped rc 0" "$?" 0
exists "13. live holder keeps an aged judge dir (scoped)" "$JD/j9101"
contains "13. keep reason names the holder" "$out" "live judge holder"
out="$(reap --apply --judge 9102)"
absent "13. dead holder (pid gone), fresh dir, reaped at once in scoped mode" "$JD/j9102"
out="$(reap --apply --judge 9103)"
absent "13. pid-reuse holder (start time differs) reads dead, reaped at once" "$JD/j9103"
out="$(reap --apply --judge 9104)"
absent "13. unreadable start time reads UNKNOWN: aged dir takes the no-holder path (reaped)" "$JD/j9104"
out="$(reap --apply --judge 9105)"
exists "13. unreadable start time is not dead: fresh dir kept by the 6 h floor" "$JD/j9105"
out="$(reap --apply --judge 9106)"
exists "13. holder = long-lived parent (console-judge child case): dir kept" "$JD/j9106"
out="$(reap --apply)"
exists "13. live holder survives an unscoped sweep too" "$JD/j9101"
exists "13. long-lived parent holder survives an unscoped sweep" "$JD/j9106"
absent "13. unscoped sweep reaps the no-holder aged dir (today's path)" "$JD/j9002"
kill "$HOLD_PID" 2>/dev/null; HOLD_PID=""

echo "== 15. a written verdict releases its judge dir =="
build_tree
mkdir -p "$JD/j9401" "$JD/j9402" "$JD/j9403" "$JD/j9404"
for n in 9401 9402 9403 9404; do : > "$JD/j$n/f"; holder "$JD/j$n" "$$ $(pstart $$)"; done
: > "$JD/j9401/.verdict-written"; : > "$ROOT/marker-target"; ln -s "$ROOT/marker-target" "$JD/j9403/.verdict-written"
: > "$JD/j9404/.verdict-written"; ( cd "$JD/j9404" && exec sleep 3600 ) & CWD_PID=$!; D_PIDS="$D_PIDS $CWD_PID"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do [ "$(readlink "/proc/$CWD_PID/cwd" 2>/dev/null)" = "$JD/j9404" ] && break; sleep 0.1; done
out="$(reap --apply --judge 9401)"; check "15. scoped rc 0" "$?" 0
absent "15. live holder + verdict marker: dir reaped (scoped)" "$JD/j9401"
out="$(reap --apply --judge 9402)"
exists "15. control: live holder, no marker: kept" "$JD/j9402"
out="$(reap --apply --judge 9403)"
exists "15. a symlinked marker is not honoured: kept" "$JD/j9403"
out="$(reap --apply --judge 9404)"
exists "15. marker but a process cwd under the dir: kept" "$JD/j9404"
kill "$CWD_PID" 2>/dev/null; wait "$CWD_PID" 2>/dev/null
mkdir -p "$JD/j9405"; : > "$JD/j9405/f"; holder "$JD/j9405" "$$ $(pstart $$)"; : > "$JD/j9405/.verdict-written"
out="$(reap --apply)"
absent "15. unscoped sweep reaps a live-holder dir with a verdict marker" "$JD/j9405"

echo "== 14. judge-dir.sh =="
JDS="$HERE/judge-dir.sh"
jd() { TMP_REAP_TMP_ROOT="$ROOT" TMP_REAP_SESSIONS_DIR="$SESS" bash "$JDS" "$@"; }
build_tree
chmod 700 "$JD"
d="$(jd 9201)"; rc=$?
check "14. creates and prints the dir" "$d" "$JD/j9201"
check "14. rc 0" "$rc" 0
check "14. holder = ancestor session pid + start time" "$(cat "$JD/j9201/.holder")" "$$ $(pstart $$)"
d="$(jd 9201 b)"; check "14. suffix dir" "$d" "$JD/j9201b"
mkdir -p "$JD/j9210"; : > "$JD/j9210/evidence.md"; echo "$$ $(pstart $$)" > "$JD/j9210/.holder"
d="$(jd 9210 2>/dev/null)"; rc=$?
check "14. same live holder, dir with contents: refused" "$rc" 4
check "14. ... and prints no dir" "$d" ""
check "14. ... and the contents are untouched" "$([ -f "$JD/j9210/evidence.md" ] && echo kept)" kept
mkdir -p "$JD/j9211"; echo "$$ $(pstart $$)" > "$JD/j9211/.holder"
d="$(jd 9211 2>/dev/null)"; rc=$?
check "14. same live holder, empty dir (only .holder): reusable" "$rc" 0
: > "$JD/j9201/.verdict-written"; d="$(jd 9201 2>/dev/null)"; rc=$?
check "14. a released dir (verdict marker) is not reused" "$rc" 4
check "14. ... and prints no dir" "$d" ""
check "14. ... and the marker is left in place" "$([ -f "$JD/j9201/.verdict-written" ] && echo kept)" kept
d="$(jd 9a 2>/dev/null)"; rc=$?; check "14. non-numeric PR refused" "$rc" 2; check "14. ... and prints no dir" "$d" ""
d="$(jd 9201 B 2>/dev/null)"; rc=$?; check "14. suffix outside [a-z] refused" "$rc" 2; check "14. ... and prints no dir" "$d" ""
d="$(jd 9201 ab 2>/dev/null)"; rc=$?; check "14. multi-char suffix refused" "$rc" 2
d="$(jd 2>/dev/null)"; rc=$?; check "14. no PR refused" "$rc" 2
rm -rf "$JD"; build_tree; chmod 700 "$JD"
sleep 3600 & OTHER=$!; D_PIDS="$D_PIDS $OTHER"
mkdir -p "$JD/j9301"; echo "$OTHER $(pstart "$OTHER")" > "$JD/j9301/.holder"
d="$(jd 9301 2>/dev/null)"; rc=$?; check "14. a live other holder is not overwritten" "$rc" 4; check "14. ... and prints no dir" "$d" ""
check "14. ... holder file untouched" "$(cat "$JD/j9301/.holder")" "$OTHER $(pstart "$OTHER")"
kill "$OTHER" 2>/dev/null; wait "$OTHER" 2>/dev/null
d="$(jd 9301 2>/dev/null)"; rc=$?; check "14. a dead other holder is taken over" "$rc" 0
check "14. ... holder rewritten" "$(cat "$JD/j9301/.holder")" "$$ $(pstart $$)"
mkdir -p "$JD/j9302"; ln -s "$ROOT/victim" "$JD/j9302/.holder"; : > "$ROOT/victim"
d="$(jd 9302 2>/dev/null)"; rc=$?; check "14. a symlinked .holder is refused" "$rc" 1
check "14. ... and its target is not written" "$(wc -c < "$ROOT/victim" | tr -d ' ')" 0
d="$(TMP_REAP_TMP_ROOT="$ROOT" TMP_REAP_SESSIONS_DIR="$ROOT/no-sessions" bash "$JDS" 9303)"; check "14. no session ancestor: holder is unknown, not the parent shell" "$(cat "$JD/j9303/.holder")" "- -"
out="$(reap --apply --judge 9303)"; exists "14. ... and tmp-reap keeps the fresh dir (unknown holder, 6 h floor)" "$JD/j9303"
conc() {
    rm -rf "$JD" "$ROOT/cc"; build_tree; chmod 700 "$JD"; mkdir -p "$ROOT/cc"
    local w suf pids=""
    for w in A B; do
        [ "$w" = A ] && suf="$3" || suf="$4"
        # shellcheck disable=SC2016  # the worker's own $1..$5 expand in the child
        TMP_REAP_TMP_ROOT="$ROOT" TMP_REAP_SESSIONS_DIR="$SESS" JUDGE_DIR_TEST_SLEEP=1 \
            timeout 20 bash -c 'while [ ! -f "$1/go" ]; do sleep 0.05; done
                [ -z "$6" ] || PATH="$6"
                bash "$2" "$3" "$4" > /dev/null 2>&1; echo $? > "$1/rc$5"
                PATH="$7"
                while [ ! -f "$1/rel" ]; do sleep 0.05; done' _ "$ROOT/cc" "$1" "$2" "$suf" "$w" "${5:-}" "$PATH" &
        printf '{"pid":%s,"sessionId":"cc-%s","procStart":"%s"}\n' "$!" "$w" "$(pstart "$!")" > "$SESS/$!.json"
        pids="$pids $!"
    done
    : > "$ROOT/cc/go"
    for _ in $(seq 1 100); do [ -f "$ROOT/cc/rcA" ] && [ -f "$ROOT/cc/rcB" ] && break; sleep 0.1; done
    : > "$ROOT/cc/rel"; wait $pids 2>/dev/null
}
conc "$JDS" 9601 "" ""
check "14. simultaneous same PR+suffix: exactly one wins" "$(printf '%s\n' "$(cat "$ROOT/cc/rcA" 2>/dev/null)" "$(cat "$ROOT/cc/rcB" 2>/dev/null)" | sort | tr '\n' ' ')" "0 4 "
conc "$JDS" 9602 a b
check "14. simultaneous, different suffixes: both win (negative control)" "$(cat "$ROOT/cc/rcA" 2>/dev/null)$(cat "$ROOT/cc/rcB" 2>/dev/null)" 00
NOFLOCK="$T/noflock-bin"; mkdir -p "$NOFLOCK"
for t in bash cat id mkdir rmdir sleep stat; do ln -sf "$(command -v "$t")" "$NOFLOCK/$t"; done
conc "$JDS" 9603 "" "" "$NOFLOCK"
check "14. no flock, simultaneous same PR+suffix: exactly one wins" "$(printf '%s\n' "$(cat "$ROOT/cc/rcA" 2>/dev/null)" "$(cat "$ROOT/cc/rcB" 2>/dev/null)" | sort | tr '\n' ' ')" "0 4 "
check "14. ... via the mkdir lock (no .lock file), released on exit" "$([ ! -e "$JD/j9603/.lock" ] && [ ! -e "$JD/j9603/.lock.d" ] && echo clean)" clean
conc "$JDS" 9604 a b "$NOFLOCK"
check "14. no flock, different suffixes: both win (negative control)" "$(cat "$ROOT/cc/rcA" 2>/dev/null)$(cat "$ROOT/cc/rcB" 2>/dev/null)" 00
mkdir -p "$JD/j9605/.lock.d"; : > "$JD/j9605/.holder"
d="$(PATH="$NOFLOCK" TMP_REAP_TMP_ROOT="$ROOT" TMP_REAP_SESSIONS_DIR="$SESS" "$NOFLOCK/bash" "$JDS" 9605 2>&1)"; rc=$?
check "14. no flock, stuck lock dir: bounded refusal, never an unlocked write" "$rc" 1
contains "14. ... and the refusal names the lock" "$d" ".lock.d still held"
rm -rf "$JD"; chmod 555 "$ROOT"
if [ -w "$ROOT" ]; then echo "ok - 14. (writable despite chmod, e.g. root: unwritable-root case skipped)"; else
    d="$(jd 9202 2>/dev/null)"; rc=$?; check "14. mkdir failure fails loudly" "$([ "$rc" -ne 0 ] && echo nonzero)" nonzero; check "14. ... and prints no dir" "$d" ""
fi
chmod 755 "$ROOT"

echo "== 16. the disk temp root (HIMMEL_TMP_ROOT) =="
DK="$HIMMEL_TMP_ROOT"; rm -rf "$DK" "$ROOT"; mkdir -p "$ROOT" "$DK"
for d in run.old run.new run.held run.argv other-old session.live session.idle session.cron session.at; do mkdir -p "$DK/$d"; done
printf 'x\n' > "$DK/run.old/f"; printf 'x\n' > "$DK/run.new/f"; printf 'x\n' > "$DK/run.held/f"; printf 'x\n' > "$DK/run.argv/f"
printf 'x\n' > "$DK/other-old/f"; printf 'log\n' > "$DK/quiet-run-suite-1.log"
mkdir -p "$DK/locks/himmel-shell-suite-x.lock" "$DK/locks/himmel-shell-suite-x.lock.q"; printf '4242\n' > "$DK/locks/himmel-shell-suite-x.lock/owner"
mkdir -p "$DK/session.live/fix-old" "$DK/session.live/fix-new" "$DK/session.idle/fix"
printf 'x\n' > "$DK/session.live/fix-old/f"; printf 'x\n' > "$DK/session.live/fix-new/f"
find "$DK" -mindepth 1 -exec touch -t "$OLD" {} +
touch "$DK/run.new/f" "$DK/session.live/fix-new/f"
( exec 3< "$DK/run.held/f"; exec sleep 3600 ) & HELD_D=$!; D_PIDS="$D_PIDS $HELD_D"
bash -c 'sleep 3600; :' _ "$DK/run.argv" & ARGV_D=$!; D_PIDS="$D_PIDS $ARGV_D"
i=0; while [ "$i" -lt 50 ]; do case "$(tr '\0' '\n' < "/proc/$ARGV_D/cmdline" 2>/dev/null)" in *"$DK/run.argv"*) break ;; esac; sleep 0.1; i=$((i+1)); done
i=0; while [ "$i" -lt 50 ]; do fds="$(ls -l "/proc/$HELD_D/fd" 2>/dev/null)"; case "$fds" in *"$DK/run.held/f"*) break ;; esac; sleep 0.1; i=$((i+1)); done
DBIN="$T/disk-bin"; mkdir -p "$DBIN"
printf '#!/bin/sh\n[ "$1" = -l ] && echo "0 4 * * * TMPDIR=%s/session.cron runner"\n' "$DK" > "$DBIN/crontab"
printf '#!/bin/sh\nprintf "7\\tSat Nov 28 21:00:00 2026 a me\\n"\n' > "$DBIN/atq"
printf '#!/bin/sh\n[ "$1" = -c ] && [ "$2" = 7 ] && echo "export TMPDIR=%s/session.at"\n' "$DK" > "$DBIN/at"
chmod +x "$DBIN"/*
dreap() { TMP_REAP_CRONTAB="$DBIN/crontab" TMP_REAP_ATQ="$DBIN/atq" TMP_REAP_AT="$DBIN/at" reap "$@"; }
before="$(find "$DK" | sort)"
out="$(dreap)"
check "16. dry-run leaves the disk root identical" "$(find "$DK" | sort)" "$before"
contains "16. dry-run lists an unused old run dir" "$out" "REAP temp-root $DK/run.old ("
contains "16. dry-run lists an unused old quiet-run log" "$out" "REAP temp-root $DK/quiet-run-suite-1.log ("
contains "16. dry-run lists an idle session dir whole" "$out" "REAP temp-root $DK/session.idle ("
contains "16. dry-run keeps a run dir a live process holds open" "$out" "KEEP temp-root $DK/run.held (process"
contains "16. dry-run keeps a run dir a live process names in its argv" "$out" "KEEP temp-root $DK/run.argv (process"
ln -s "$DK" "$T/disklink"
aout="$(HIMMEL_TMP_ROOT="$T/disklink" dreap)"
contains "16. a root given through a symlink still keeps a run dir a live process holds open" "$aout" "KEEP temp-root $DK/run.held (process"
mkdir -p "$DK/run.aliasarg" "$DK/session.aliascron"; old "$DK/run.aliasarg" "$DK/session.aliascron"
bash -c 'sleep 3600; :' _ "$T/disklink/run.aliasarg" & ALIAS_D=$!; D_PIDS="$D_PIDS $ALIAS_D"
printf '#!/bin/sh\n[ "$1" = -l ] && echo "0 4 * * * TMPDIR=%s/session.aliascron runner"\n' "$T/disklink" > "$DBIN/crontab.alias"; chmod +x "$DBIN/crontab.alias"
i=0; while [ "$i" -lt 50 ]; do case "$(tr '\0' '\n' < "/proc/$ALIAS_D/cmdline" 2>/dev/null)" in *"$T/disklink/run.aliasarg"*) break ;; esac; sleep 0.1; i=$((i+1)); done
aout="$(HIMMEL_TMP_ROOT="$T/disklink" TMP_REAP_CRONTAB="$DBIN/crontab.alias" TMP_REAP_ATQ="$DBIN/atq" TMP_REAP_AT="$DBIN/at" reap)"
contains "16. a run dir a live process names through the root alias is kept" "$aout" "KEEP temp-root $DK/run.aliasarg (process"
check "16. a session dir a crontab names through the root alias is not listed whole" "$(printf '%s\n' "$aout" | grep -c "^REAP temp-root $DK/session.aliascron (")" 0
contains "16. ... while with no crontab line the same dir is listed whole (control)" "$(HIMMEL_TMP_ROOT="$T/disklink" TMP_REAP_CRONTAB="$DBIN/no-crontab" TMP_REAP_ATQ="$DBIN/no-atq" reap)" "REAP temp-root $DK/session.aliascron ("
rm -rf "$DK/run.aliasarg" "$DK/session.aliascron"
bad="$(printf '%s\n' "$out" | grep -F -e "REAP temp-root $DK/run.held (" -e "REAP temp-root $DK/run.argv (" -e "REAP temp-root $DK/run.new (" -e "REAP temp-root $DK/other-old (" -e "REAP temp-root $DK/session.live (" -e "REAP temp-root $DK/session.cron (" -e "REAP temp-root $DK/session.at (")"; brc=$?
check "16. dry-run lists no held, argv-named, young or foreign entry" "$brc:$bad" "1:"
check "16. dry-run lists nothing under the suite lock dir, however old" "$(printf '%s\n' "$out" | grep -c "$DK/locks")" 0
out="$(dreap --apply)"; rc=$?
check "16. apply rc 0" "$rc" 0
exists "16. an old suite lock under locks/ survives the reaper" "$DK/locks/himmel-shell-suite-x.lock/owner"
exists "16. its waiter queue dir survives too" "$DK/locks/himmel-shell-suite-x.lock.q"
absent "16. unused old run dir reaped" "$DK/run.old"
absent "16. unused old quiet-run log reaped" "$DK/quiet-run-suite-1.log"
absent "16. idle session dir reaped whole" "$DK/session.idle"
absent "16. a live session's stale entry reaped" "$DK/session.live/fix-old"
exists "16. a live session's young entry kept" "$DK/session.live/fix-new"
exists "16. a run dir a live process holds open kept" "$DK/run.held"
exists "16. a run dir a live process names in its argv kept" "$DK/run.argv"
exists "16. a young run dir kept" "$DK/run.new"
exists "16. an entry himmel did not make never touched" "$DK/other-old"
exists "16. a session dir a crontab line names kept" "$DK/session.cron"
exists "16. a session dir a queued at job names kept" "$DK/session.at"
mkdir -p "$DK/session.free"; old "$DK/session.free"
mv "$DBIN/atq" "$DBIN/atq.ok"; printf '#!/bin/sh\nexit 1\n' > "$DBIN/atq"; chmod +x "$DBIN/atq"
out="$(dreap)"
check "16. an unreadable at queue lists no idle session dir whole" "$(printf '%s\n' "$out" | grep -c "^REAP temp-root $DK/session\.[a-z]* (")" 0
mv "$DBIN/atq.ok" "$DBIN/atq"
contains "16. ... while a readable queue lists the unnamed one (control)" "$(dreap)" "REAP temp-root $DK/session.free ("
out="$(TMP_REAP_CRONTAB="$DBIN/crontab" TMP_REAP_ATQ="$DBIN/atq" TMP_REAP_AT="$DBIN/at" TMP_REAP_TMP_ROOT="$ROOT" TMP_REAP_ARCHIVE_ROOT="$ARCH" TMP_REAP_SESSIONS_DIR="$SESS" TMP_REAP_UID=99998 TMP_REAP_PROC="$(view)" bash "$SCRIPT" --session "$LIVE" 2>&1)"
check "16. a scoped run never touches the disk root" "$(printf '%s\n' "$out" | grep -c 'temp-root')" 0
printf '#!/bin/sh\necho "crontab: cannot read the spool" >&2\nexit 1\n' > "$DBIN/crontab"
check "16. an unreadable crontab lists no idle session dir whole" "$(dreap | grep -c "^REAP temp-root $DK/session\.[a-z]* (")" 0
printf '#!/bin/sh\necho "no crontab for me" >&2\nexit 1\n' > "$DBIN/crontab"
contains "16. ... while no crontab at all is no reference (control)" "$(dreap)" "REAP temp-root $DK/session.free ("
mkdir -p "$DK/session.free/locked"; old "$DK/session.free/locked" "$DK/session.free"; chmod 000 "$DK/session.free/locked"
if [ -r "$DK/session.free/locked" ]; then echo "ok - 16. (unreadable dir still readable, e.g. root: walk-failure case skipped)"; else
    contains "16. a session dir whose age walk fails is kept, never reaped whole" "$(dreap)" "KEEP temp-root $DK/session.free/locked"
fi
chmod 755 "$DK/session.free/locked"
DJ="$DK/claude-$(id -u)"; mkdir -p "$DJ/j9701" "$DJ/j9702" "$DJ/j9703"
: > "$DJ/j9701/f"; printf '%s\n' "999999 5" > "$DJ/j9701/.holder"
: > "$DJ/j9702/f"; sleep 3600 & JH_D=$!; D_PIDS="$D_PIDS $JH_D"; [ "$(pstart "$JH_D")" -gt 0 ] 2>/dev/null || { echo "FATAL: the live holder has no start time"; exit 1; }; printf '%s\n' "$JH_D $(pstart "$JH_D")" > "$DJ/j9702/.holder"
: > "$DJ/j9703/f"; printf '%s\n' "999999 5" > "$DJ/j9703/.holder"
old "$DJ/j9701" "$DJ/j9702"
out="$(dreap --apply)"
absent "16. an old judge dir under the disk root whose holder is dead is reaped" "$DJ/j9701"
exists "16. a judge dir under the disk root whose holder is live is kept" "$DJ/j9702"
absent "16. a fresh judge dir under the disk root with a dead holder is reaped at once" "$DJ/j9703"
mkdir -p "$ROOT/claude-$(id -u)/j9704"; : > "$ROOT/claude-$(id -u)/j9704/f"; printf '%s\n' "999999 5" > "$ROOT/claude-$(id -u)/j9704/.holder"
dreap --apply >/dev/null
absent "16. a legacy judge dir under the old /tmp root is still reaped (control)" "$ROOT/claude-$(id -u)/j9704"
mkdir -p "$T/disk2" "$T/linkroot/j9705"; : > "$T/linkroot/j9705/f"; printf '%s\n' "999999 5" > "$T/linkroot/j9705/.holder"
ln -s "$T/linkroot" "$T/disk2/claude-$(id -u)" || { echo "FATAL: cannot link the symlinked root fixture"; exit 1; }
[ -d "$T/disk2/claude-$(id -u)/j9705" ] || { echo "FATAL: the symlinked root fixture does not reach j9705"; exit 1; }
HIMMEL_TMP_ROOT="$T/disk2" dreap --apply >/dev/null; rc=$?
check "16. the run over a symlinked claude-<uid> root exits 0" "$rc" 0
exists "16. a judge dir behind a symlinked claude-<uid> under the disk root is never reaped" "$T/linkroot/j9705"
for p in $D_PIDS; do pkill -P "$p" 2>/dev/null; kill "$p" 2>/dev/null; done; D_PIDS=""

mkdir -p "$DJ/t3-dead-0000000000000001" "$DJ/t3-live-0000000000000002" "$DJ/t3-rel-0000000000000003"
: > "$DJ/t3-dead-0000000000000001/ev.md"; printf '%s\n' "999999 5" > "$DJ/t3-dead-0000000000000001/.holder"
sleep 3600 & T3_LIVE=$!; D_PIDS="$D_PIDS $T3_LIVE"
: > "$DJ/t3-live-0000000000000002/ev.md"; printf '%s\n' "$T3_LIVE $(pstart "$T3_LIVE")" > "$DJ/t3-live-0000000000000002/.holder"
: > "$DJ/t3-rel-0000000000000003/ev.md"; printf '%s\n' "$T3_LIVE $(pstart "$T3_LIVE")" > "$DJ/t3-rel-0000000000000003/.holder"; : > "$DJ/t3-rel-0000000000000003/.verdict-written"
cp -R "$DJ/t3-dead-0000000000000001" "$DJ/b-dead-0000000000000001"
cp -R "$DJ/t3-live-0000000000000002" "$DJ/b-live-0000000000000002"
dreap --apply >/dev/null
absent "17. dead-holder branch judge is reaped" "$DJ/b-dead-0000000000000001"
exists "17. live-holder branch judge is kept" "$DJ/b-live-0000000000000002"
absent "17. dead-holder t3-* judge dir is reaped" "$DJ/t3-dead-0000000000000001"
exists "17. live-holder t3-* judge dir without release marker is kept" "$DJ/t3-live-0000000000000002"
absent "17. live-holder t3-* judge dir with .verdict-written is reaped" "$DJ/t3-rel-0000000000000003"
for p in $D_PIDS; do pkill -P "$p" 2>/dev/null; kill "$p" 2>/dev/null; done; D_PIDS=""

envproc() {
    local want="$1" pid i=0
    shift
    ( cd / && exec env "$@" sleep 3600 ) &
    pid=$!; D_PIDS="$D_PIDS $pid"
    while [ "$i" -lt 50 ]; do
        case "$(tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null)" in *"$want"*) break ;; esac
        sleep 0.1; i=$((i+1))
    done
}
fresh_disk() {
    DK="$HIMMEL_TMP_ROOT"; rm -rf "$DK" "$ROOT" "$TMP_REAP_STATUS_FILE"; mkdir -p "$ROOT" "$DK"
    local d
    for d in "$@"; do mkdir -p "$DK/$d"; printf 'x\n' > "$DK/$d/f"; done
    find "$DK" -mindepth 1 -exec touch -t "$OLD" {} +
}
dreap() { TMP_REAP_CRONTAB="$T/none" TMP_REAP_ATQ="$T/none" TMP_REAP_AT="$T/none" reap "$@"; }

echo "== 18. a live process's TMPDIR= / HIMMEL_*_DIR= keeps the dir it names =="
fresh_disk run.envkeep run.dirkeep run.envlink run.free session.envkeep session.envkeep/child
ln -sfn "$DK" "$T/disklink"
envproc "$DK/run.envkeep/tmp" TMPDIR="$DK/run.envkeep/tmp"
envproc "$DK/run.dirkeep" HIMMEL_FIXTURE_DIR="$DK/run.dirkeep"
envproc "$T/disklink/run.envlink" TMPDIR="$T/disklink/run.envlink"
envproc "$DK/session.envkeep" HIMMEL_STATE_DIR="$DK/session.envkeep"
envproc "TMPDIR=$DK" TMPDIR="$DK"
aout="$(HIMMEL_TMP_ROOT="$T/disklink" dreap)"
contains "18. a dir named by TMPDIR= through the root alias is kept" "$aout" "KEEP temp-root $DK/run.envlink"
out="$(dreap --apply)"; rc=$?
check "18. apply rc 0" "$rc" 0
exists "18. TMPDIR= below a dir keeps it" "$DK/run.envkeep"
exists "18. HIMMEL_*_DIR= keeps its dir" "$DK/run.dirkeep"
exists "18. an idle session dir named by HIMMEL_*_DIR= is kept whole" "$DK/session.envkeep"
exists "18. ... and so is its entry" "$DK/session.envkeep/child"
absent "18. a process with TMPDIR= the root itself does not freeze every dir (control)" "$DK/run.free"
for p in $D_PIDS; do pkill -P "$p" 2>/dev/null; kill "$p" 2>/dev/null; done; D_PIDS=""

echo "== 19. macOS: ps eww + lsof replace /proc =="
fresh_disk run.macenv run.macargv run.maclsof run.macfree
DST="$T/darwin-bin"; mkdir -p "$DST"
printf '#!/bin/sh\necho "sleep 120 TMPDIR=%s/run.macenv HOME=/x"\necho "bash tool %s/run.macargv"\n' "$DK" "$DK" > "$DST/ps"
printf '#!/bin/sh\necho p1\necho n%s/run.maclsof/f\necho n/usr/lib/x\n' "$DK" > "$DST/lsof"
chmod +x "$DST/ps" "$DST/lsof"
out="$(PATH="$DST:$PATH" TMP_REAP_PLATFORM=darwin dreap --apply)"; rc=$?
check "19. darwin apply rc 0" "$rc" 0
exists "19. a dir a process's ps eww env names is kept" "$DK/run.macenv"
exists "19. a dir a process's argv names is kept" "$DK/run.macargv"
exists "19. a dir lsof lists as open is kept" "$DK/run.maclsof"
absent "19. an unreferenced old dir is reaped" "$DK/run.macfree"
fresh_disk run.macglue run.macfree2
printf '#!/bin/sh\necho "tool --dir=%s/run.macglue --label=a b"\n' "$DK" > "$DST/ps"
out="$(PATH="$DST:$PATH" TMP_REAP_PLATFORM=darwin dreap --apply)"
exists "19. a dir named inside a ps argument (glued to a flag, spaces around) is kept" "$DK/run.macglue"
absent "19. ... while an unnamed old dir is reaped (control)" "$DK/run.macfree2"
mkdir -p "$ROOT/mog-run.priv" "$ROOT/mog-run.free"; printf 'x\n' > "$ROOT/mog-run.priv/f"; printf 'x\n' > "$ROOT/mog-run.free/f"; old "$ROOT/mog-run.priv/f" "$ROOT/mog-run.priv"; old "$ROOT/mog-run.free/f" "$ROOT/mog-run.free"
printf '#!/bin/sh\necho p1\necho n/private%s/mog-run.priv/f\n' "$ROOT" > "$DST/lsof"
out="$(PATH="$DST:$PATH" TMP_REAP_PLATFORM=darwin dreap --apply)"; rc=$?
check "19. the /private-path apply exits 0" "$rc" 0
exists "19. an lsof path through /private (macOS /tmp -> /private/tmp) keeps the dir" "$ROOT/mog-run.priv"
absent "19. ... while an unreferenced old dir is reaped (control)" "$ROOT/mog-run.free"
printf '#!/bin/sh\necho "sleep 120 HOME=/x"\nexit 1\n' > "$DST/ps"
fresh_disk run.macfree
out="$(PATH="$DST:$PATH" TMP_REAP_PLATFORM=darwin dreap --apply)"; rc=$?
check "19. a failing ps with partial output refuses --apply (rc 2)" "$rc" 2
exists "19. ... and reaps nothing" "$DK/run.macfree"
printf '#!/bin/sh\nexit 0\n' > "$DST/ps"
fresh_disk run.macfree
out="$(PATH="$DST:$PATH" TMP_REAP_PLATFORM=darwin dreap --apply)"; rc=$?
check "19. ps reading nothing refuses --apply (rc 2)" "$rc" 2
exists "19. ... and reaps nothing" "$DK/run.macfree"
out="$(PATH="$DST:$PATH" TMP_REAP_PLATFORM=darwin dreap)"; rc=$?
check "19. the same dry-run exits 0" "$rc" 0

echo "== 19b. a session record with a macOS start time, and one that cannot be read =="
printf '#!/bin/sh\necho "sleep 120 HOME=/x"\n' > "$DST/ps"
printf '#!/bin/sh\necho p1\necho n/usr/lib/x\n' > "$DST/lsof"
mac_records() {
    rm -f "$SESS"/*.json
    printf '{"pid":%s,"sessionId":"%s","procStart":"Thu Dec 24 02:24:00 2026"}\n' "$$" "$LIVE" > "$SESS/$$.json"
    printf '{"pid":999999999,"sessionId":"%s","procStart":"Thu Dec 24 02:25:00 2026"}\n' "$DEAD" > "$SESS/999999999.json"
}
build_tree; mac_records
out="$(PATH="$DST:$PATH" TMP_REAP_PLATFORM=darwin reap --apply)"; rc=$?
check "19b. darwin apply rc 0" "$rc" 0
exists "19b. darwin: a live session whose start time is a date is kept" "$CL/$LIVE"
contains "19b. ... as a live session" "$out" "$CL/$LIVE (live session)"
absent "19b. darwin: a dead session whose start time is a date is reaped" "$CL/$DEAD"
build_tree; mac_records
out="$(reap --apply)"; rc=$?
check "19b. linux apply rc 0" "$rc" 0
exists "19b. linux: a live session with an unreadable start time is kept" "$CL/$LIVE"
contains "19b. ... with the reason" "$out" "$CL/$LIVE (session record cannot be read)"
absent "19b. ... while an ended session with such a start time is reaped" "$CL/$DEAD"
build_tree
printf '{' > "$SESS/$$.json"
out="$(reap --apply)"; rc=$?
check "19b. broken record, apply rc 0" "$rc" 0
exists "19b. a broken record of a running process keeps its session" "$CL/$LIVE"
exists "19b. ... and every other session" "$CL/$DEAD"
contains "19b. ... and is named" "$out" "session record $SESS/$$.json cannot be read"
build_tree
printf '{"pid":%s,"sessionId":true,"procStart":"1"}\n' "$$" > "$SESS/$$.json"
out="$(reap --apply)"; rc=$?
check "19b. a session id that is none, apply rc 0" "$rc" 0
exists "19b. a running process's record with a session id that is none keeps its session" "$CL/$LIVE"
exists "19b. ... and every other session" "$CL/$DEAD"
build_tree
printf '{' > "$SESS/999999999.json"
out="$(reap --apply)"; rc=$?
check "19b. broken record of an ended process, apply rc 0" "$rc" 0
exists "19b. a broken record of an ended process keeps a live session" "$CL/$LIVE"
absent "19b. ... and a dead one is still reaped" "$CL/$DEAD"

echo "== 20. a t3-* judge dir is kept while its T3 thread is unsettled =="
t3h() { printf '%s' "$1" | sha256sum | cut -c1-16; }
fresh_disk
DJ="$DK/claude-$(id -u)"; mkdir -p "$DJ"
t3dir() { echo "$DJ/t3-$1-$(t3h "thread-$1")"; }
for n in open gone other rel; do
    d3="$(t3dir "$n")"; mkdir -p "$d3"; : > "$d3/ev.md"; printf '999999 5\n' > "$d3/.holder"
done
: > "$(t3dir rel)/.verdict-written"
F3="$T/fake-t3"; printf '#!/bin/sh\n[ "$1 $2 $3" = "thread list --json" ] || exit 64\ncat <<J\n[{"threadId":"thread-open","settled":false},{"threadId":"thread-rel","settled":false},{"threadId":"thread-gone","settled":true}]\nJ\n' > "$F3"
chmod +x "$F3"
out="$(TMP_REAP_T3_BIN="$F3" dreap --apply)"; rc=$?
check "20. apply rc 0" "$rc" 0
exists "20. dead holder + unsettled thread: kept" "$DJ/t3-open-$(t3h thread-open)"
contains "20. ... with the unsettled-thread reason" "$out" "unsettled T3 thread"
absent "20. dead holder + settled thread: reaped" "$DJ/t3-gone-$(t3h thread-gone)"
absent "20. dead holder + thread not listed: reaped" "$DJ/t3-other-$(t3h thread-other)"
absent "20. a verdict marker releases an unsettled thread's dir" "$DJ/t3-rel-$(t3h thread-rel)"
mkdir -p "$DJ/t3-open-$(t3h thread-open)"; printf '999999 5\n' > "$DJ/t3-open-$(t3h thread-open)/.holder"
printf '#!/bin/sh\nexit 1\n' > "$F3"
out="$(TMP_REAP_T3_BIN="$F3" dreap --apply)"
exists "20. an unreadable thread list keeps every t3-* dir (never guess)" "$DJ/t3-open-$(t3h thread-open)"
printf '#!/bin/sh\necho "[{\\"settled\\":false}]"\n' > "$F3"
out="$(TMP_REAP_T3_BIN="$F3" dreap --apply)"; rc=$?
check "20. the malformed-list apply exits 0" "$rc" 0
exists "20. a thread entry with no string threadId makes the list unreadable (kept)" "$DJ/t3-open-$(t3h thread-open)"
out="$(dreap --apply)"
absent "20. no t3 binary: the holder alone decides (reaped)" "$DJ/t3-open-$(t3h thread-open)"

echo "== 21. extended disk families, git worktrees =="
HM=HIMMEL
WR="$T/wtrepo"; rm -rf "$WR"; mkdir -p "$WR"
git -C "$WR" init -q && git -C "$WR" -c user.email=t@t -c user.name=t commit -q --allow-empty -m x || { echo "FATAL: cannot build the worktree fixture repo"; exit 1; }
git -C "$WR" remote add origin "$WR" || { echo "FATAL: cannot give the fixture repo an origin"; exit 1; }
mkdir -p "$T/gh-bin"; printf '#!/bin/sh\necho "[]"\n' > "$T/gh-bin/gh"; chmod +x "$T/gh-bin/gh"; export PATH="$T/gh-bin:$PATH"
fresh_disk chief-route.a chief-route-b poller.c poller-d codex-shim.e trace-lint.f $HM-9002 $HM-9003 other-keep
mkdir -p "$DK/$HM-9001"
git -C "$WR" worktree add -q "$DK/$HM-9001/wt" 2>/dev/null || { echo "FATAL: cannot add the fixture worktree"; exit 1; }
find "$DK" -mindepth 1 -exec touch -t "$OLD" {} + 2>/dev/null
out="$(TMP_REAP_REPO="$WR" dreap)"
contains "21. dry-run lists an old chief-route.* dir" "$out" "REAP temp-root $DK/chief-route.a ("
contains "21. dry-run keeps a HIMMEL-* dir holding a registered worktree" "$out" "KEEP temp-root $DK/$HM-9001 (registered git worktree"
out="$(TMP_REAP_REPO="$WR" dreap --apply)"; rc=$?
check "21. apply rc 0" "$rc" 0
for n in chief-route.a chief-route-b poller.c poller-d codex-shim.e trace-lint.f $HM-9002 $HM-9003; do absent "21. old $n reaped" "$DK/$n"; done
exists "21. a HIMMEL-* dir holding a registered worktree kept" "$DK/$HM-9001/wt"
exists "21. a family himmel did not make kept" "$DK/other-keep"
fresh_disk $HM-9007
WL="$T/wtlink"; ln -sfn "$DK" "$WL"
for n in 9005 9006; do
    mkdir -p "$DK/$HM-$n"
    git -C "$WR" worktree add -q --detach "$DK/$HM-$n/wt" 2>/dev/null || { echo "FATAL: cannot add the fixture worktree"; exit 1; }
done
printf '%s/%s-9005/wt/.git\n' "$WL" "$HM" > "$(git -C "$DK/$HM-9005/wt" rev-parse --absolute-git-dir)/gitdir"
contains "21. fixture: git lists the worktree through the link" "$(git -C "$WR" worktree list --porcelain)" "worktree $WL/$HM-9005/wt"
find "$DK" -mindepth 1 -exec touch -t "$OLD" {} + 2>/dev/null
out="$(HIMMEL_TMP_ROOT="$WL" TMP_REAP_REPO="$WR" dreap)"
contains "21. linked root: a worktree registered through the link is kept" "$out" "KEEP temp-root $DK/$HM-9005 (registered git worktree"
contains "21. linked root: a worktree registered by the real path is kept" "$out" "KEEP temp-root $DK/$HM-9006 (registered git worktree"
contains "21. linked root control: a dir without a worktree is still listed" "$out" "REAP temp-root $DK/$HM-9007 ("
fresh_disk $HM-9004 chief-route.g
out="$(TMP_REAP_REPO="$T/no-such-repo" dreap --apply)"
exists "21. an unreadable worktree list keeps the extended families" "$DK/$HM-9004"
exists "21. ... chief-route.* included" "$DK/chief-route.g"

echo "== 22. kept rows are not sized =="
build_tree
mkdir -p "$T/du-bin"; printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/du.log"\nexec %s "$@"\n' "$T" "$(command -v du)" > "$T/du-bin/du"; chmod +x "$T/du-bin/du"
: > "$T/du.log"
out="$(PATH="$T/du-bin:$PATH" reap)"
contains "22. the dead session dir is sized" "$(cat "$T/du.log")" "$CL/$DEAD"
case "$(cat "$T/du.log")" in *"$CL/$LIVE"*|*"j9001"*) echo "FAIL - 22. du ran on a kept row"; fails=$((fails+1)) ;; *) echo "ok - 22. du never ran on a live or young row" ;; esac

echo "== 23. --max-reap and the status file =="
fresh_disk run.1 run.2 run.3 run.4 run.5 run.6 run.7 run.8
out="$(dreap --max-reap 3)"
check "23. dry-run lists exactly 3 REAP rows" "$(printf '%s\n' "$out" | grep -c '^REAP temp-root')" 3
absent "23. dry-run writes no status file" "$TMP_REAP_STATUS_FILE"
out="$(dreap --apply --max-reap 3)"; rc=$?
check "23. capped apply rc 0" "$rc" 0
check "23. exactly 3 dirs reaped" "$(ls "$DK" | grep -c '^run\.')" 5
contains "23. the summary says 5 remaining" "$out" "5 remaining"
exists "23. the status file is written" "$TMP_REAP_STATUS_FILE"
check "23. status reaped" "$(jq -r .reaped "$TMP_REAP_STATUS_FILE")" 3
check "23. status remaining" "$(jq -r .remaining "$TMP_REAP_STATUS_FILE")" 5
check "23. status max_reap" "$(jq -r .max_reap "$TMP_REAP_STATUS_FILE")" 3
check "23. status last_run_at is a UTC timestamp" "$(jq -r .last_run_at "$TMP_REAP_STATUS_FILE" | grep -cE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$')" 1
check "23. status last_drained_at is null while work remains" "$(jq -r .last_drained_at "$TMP_REAP_STATUS_FILE")" null
check "23. the status write leaves no temp file" "$(ls -A "${TMP_REAP_STATUS_FILE%/*}" | grep -c prim-write)" 0
out="$(dreap --apply --max-reap 100)"
check "23. an uncapped-enough run drains" "$(ls "$DK" | grep -c '^run\.')" 0
check "23. status remaining 0" "$(jq -r .remaining "$TMP_REAP_STATUS_FILE")" 0
check "23. status last_drained_at set once drained" "$(jq -r '.last_drained_at | type' "$TMP_REAP_STATUS_FILE")" string
fresh_disk run.1; rm -rf "$T/state"
out="$(dreap --apply --max-reap 0)"; rc=$?
check "23. --max-reap 0 reaps nothing, rc 0" "$rc:$(ls "$DK" | grep -c '^run\.')" "0:1"
check "23. --max-reap 0 counts it remaining" "$(jq -r .remaining "$TMP_REAP_STATUS_FILE")" 1
rm -f "$TMP_REAP_STATUS_FILE"
out="$(reap --apply --session "$DEAD")"
absent "23. a scoped apply does not write the status file" "$TMP_REAP_STATUS_FILE"
out="$(reap --max-reap x)"; rc=$?
check "23. non-numeric --max-reap rc 2" "$rc" 2
out="$(reap --max-reap 99999999999999999999)"; rc=$?
check "23. an oversized --max-reap rc 2" "$rc" 2
out="$(reap --max-reap 08)"; rc=$?
check "23. a zero-led --max-reap is decimal, not octal (rc 0)" "$rc" 0

echo "== 24. /tmp tool families: dirs and loose files, the 2 h rule, holders =="
fresh_disk
FAMS_D="arm-resume-cache.a himmel-inject-initiative-a cgroup-gate-a cgroup-check-1b-a cgroup-print-a cgroup-precheck-a reply-chat-a warden-a bridge-persist-a prim.a t4-recheck-a"
for n in $FAMS_D; do mkdir -p "$ROOT/$n"; printf 'x\n' > "$ROOT/$n/f"; old "$ROOT/$n/f" "$ROOT/$n"; done
for n in gh-read.old gh-read.held gh-read.glued gh-read.env gh-read.90m tmp.keep; do printf 'x\n' > "$ROOT/$n"; old "$ROOT/$n"; done
printf 'x\n' > "$ROOT/gh-read.new"; portable_touch_ago 90 "$ROOT/gh-read.90m"
mkdir -p "$ROOT/warden-busy"; printf 'x\n' > "$ROOT/warden-busy/f"; old "$ROOT/warden-busy"
mkdir -p "$ROOT/warden-cwd"; old "$ROOT/warden-cwd"
printf 'x\n' > "$T/outside"; ln -s "$T/outside" "$ROOT/gh-read.link"; touch -h -t "$OLD" "$ROOT/gh-read.link"
( exec 3< "$ROOT/gh-read.held"; exec sleep 3600 ) & H1=$!
bash -c 'sleep 3600; :' _ "--out=$ROOT/gh-read.glued" & H2=$!
( cd "$ROOT/warden-cwd" && exec sleep 3600 ) & H3=$!
D_PIDS="$D_PIDS $H1 $H2 $H3"
i=0; while [ "$i" -lt 50 ]; do
    case "$(ls -l "/proc/$H1/fd" 2>/dev/null)|$(tr '\0' ' ' < "/proc/$H2/cmdline" 2>/dev/null)|$(readlink "/proc/$H3/cwd" 2>/dev/null)" in *gh-read.held*"|"*"--out=$ROOT/gh-read.glued"*"|$ROOT/warden-cwd") break ;; esac
    sleep 0.1; i=$((i+1))
done
envproc "$ROOT/gh-read.env" TMPDIR="$ROOT/gh-read.env"
before="$(find "$ROOT" | sort)"
out="$(dreap)"
check "24. dry-run leaves /tmp identical" "$(find "$ROOT" | sort)" "$before"
contains "24. dry-run counts only the unused loose file" "$out" "REAP fixture  gh-read.*: 1 entr(ies),"
contains "24. ... and keeps the held, young and under-2 h ones" "$out" "5 kept (dry-run)"
out="$(dreap --apply)"; rc=$?
check "24. apply rc 0" "$rc" 0
for n in $FAMS_D gh-read.old; do absent "24. unused $n reaped" "$ROOT/$n"; done
exists "24. a loose file held open is kept" "$ROOT/gh-read.held"
exists "24. a loose file named inside a process argument is kept" "$ROOT/gh-read.glued"
exists "24. a loose file a process's TMPDIR= names is kept" "$ROOT/gh-read.env"
exists "24. a loose file used 90 minutes ago is kept" "$ROOT/gh-read.90m"
exists "24. a new loose file is kept" "$ROOT/gh-read.new"
exists "24. an old dir with a fresh file inside is kept" "$ROOT/warden-busy/f"
exists "24. a dir that is a process's cwd is kept" "$ROOT/warden-cwd"
exists "24. tmp.* is not himmel's" "$ROOT/tmp.keep"
exists "24. a symlink is never reaped" "$ROOT/gh-read.link"
for p in $D_PIDS; do pkill -P "$p" 2>/dev/null; kill "$p" 2>/dev/null; done; D_PIDS=""

mkdir -p "$T/cwdv"; printf 'x\n' > "$T/cwdv/victim"; old "$T/cwdv/victim"
printf 'x\n' > "$ROOT/gh-read.sp victim"; old "$ROOT/gh-read.sp victim"
( cd "$T/cwdv" && dreap --apply >/dev/null ); check "24. apply with a spaced name rc 0" "$?" 0
exists "24. a name with a space never reaches into the cwd" "$T/cwdv/victim"
absent "24. ... and the spaced file itself is reaped" "$ROOT/gh-read.sp victim"

fresh_disk; mkdir -p "$DK/session.stuck"; portable_touch_ago 180 "$DK/session.stuck"
mkdir -p "$T/rmdir-bin"; printf '#!/bin/sh\nexit 1\n' > "$T/rmdir-bin/rmdir"; chmod +x "$T/rmdir-bin/rmdir"
out="$(PATH="$T/rmdir-bin:$PATH" dreap --apply)"; rc=$?
check "25. a failed rmdir of an empty session dir exits non-zero" "$rc" 1
contains "25. ... and is reported as a failure" "$out" "SKIP temp-root $DK/session.stuck (rmdir failed)"

echo "== 25. empty session.* after 2 h; session.t3-* stays =="
fresh_disk session.used
mkdir -p "$DK/session.empty" "$DK/session.young" "$DK/session.held" "$DK/session.t3-codex" "$DK/session.t3-claudeAgent/stale"
printf 'x\n' > "$DK/session.t3-claudeAgent/stale/f"
find "$DK" -mindepth 1 -exec touch -t "$OLD" {} +
portable_touch_ago 90 "$DK/session.young"
portable_touch_ago 180 "$DK/session.empty"
envproc "$DK/session.held" TMPDIR="$DK/session.held"
mkdir -p "$DK/session.recent"; printf 'x\n' > "$DK/session.recent/f"; portable_touch_ago 180 "$DK/session.recent/f" "$DK/session.recent"
out="$(dreap)"
contains "25. dry-run lists the unused empty session dir" "$out" "REAP temp-root $DK/session.empty (idle 120 min"
check "25. dry-run lists no t3, young or held session dir" "$(printf '%s\n' "$out" | grep -cE "^REAP temp-root $DK/session\.(t3-[A-Za-z]+|young|held|recent) \(")" 0
TMP_REAP_REPO="$WR" dreap --apply >/dev/null; check "25. apply rc 0" "$?" 0
absent "25. unused empty session dir reaped" "$DK/session.empty"
exists "25. an empty session dir under 2 h is kept" "$DK/session.young"
exists "25. an empty session dir a process's TMPDIR= names is kept" "$DK/session.held"
exists "25. a non-empty session dir is not reaped whole under 14 d" "$DK/session.recent"
exists "25. an empty idle session.t3-* dir is kept" "$DK/session.t3-codex"
exists "25. an old unused entry inside session.t3-* is kept" "$DK/session.t3-claudeAgent/stale/f"
exists "25. ... and the session.t3-* dir stays" "$DK/session.t3-claudeAgent"
old "$DK/session.t3-claudeAgent"; TMP_REAP_REPO="$WR" dreap --apply >/dev/null
exists "25. an emptied, long idle session.t3-* dir stays" "$DK/session.t3-claudeAgent"
for p in $D_PIDS; do pkill -P "$p" 2>/dev/null; kill "$p" 2>/dev/null; done; D_PIDS=""

echo "== 26. JS test and status-drift families: dry-run changes nothing, --apply keeps held and young =="
build_tree
NEW="cgroup-sampler- cgroup-order- cgroup-host- cgroup-reset- telegram-bus- legacy-conf- session-status- ts-d5d. status-drift-state. jira-nudge-payload. telegram-session-end-payload. plugin-profiles-cachebust-"
for n in $NEW; do
    mkdir -p "$ROOT/${n}old" "$ROOT/${n}young"; printf 'x\n' > "$ROOT/${n}old/f"; old "$ROOT/${n}old/f" "$ROOT/${n}old"
done
printf 'x\n' > "$ROOT/status-drift-state.held"; old "$ROOT/status-drift-state.held"
( exec 3< "$ROOT/status-drift-state.held"; exec sleep 3600 ) &
HOLD26=$!; D_PIDS="$D_PIDS $HOLD26"
i=0; while [ "$i" -lt 50 ] && [ "$(readlink "/proc/$HOLD26/fd/3" 2>/dev/null)" != "$ROOT/status-drift-state.held" ]; do sleep 0.1; i=$((i+1)); done
before="$(find "$ROOT" | sort)"
TMP_REAP_PROC=/proc reap >/dev/null
check "26. dry-run leaves the tree identical" "$before" "$(find "$ROOT" | sort)"
out="$(reap --apply)"; rc=$?
check "26. apply rc 0" "$rc" 0
for n in $NEW; do
    absent "26. old ${n}* reaped" "$ROOT/${n}old"
    exists "26. young ${n}* kept" "$ROOT/${n}young"
done
exists "26. an old file a process holds open is kept" "$ROOT/status-drift-state.held"
kill "$HOLD26" 2>/dev/null
MARK=himmel-inject-initiative-0f8b3c1e-5d2a-4c77-9a10-2b6e4d8f1a35
fresh_disk plugin-profiles-cachebust-aB3xYz "$MARK"
chmod 700 "$DK/plugin-profiles-cachebust-aB3xYz"
mkdir "$DK/himmel-inject-initiative-young"
for n in jira-nudge-payload telegram-session-end-payload gh-read; do
    printf 'x\n' > "$DK/$n.aB3xYz"; old "$DK/$n.aB3xYz"; printf 'x\n' > "$DK/$n.young1"
done
TMP_REAP_REPO="$WR" dreap --apply >/dev/null
absent "26. disk root: a left-behind copy of the poller is reaped" "$DK/plugin-profiles-cachebust-aB3xYz"
absent "26. disk root: the marker folder of an old session is reaped" "$DK/$MARK"
exists "26. disk root: the marker folder of a new session is kept" "$DK/himmel-inject-initiative-young"
for n in jira-nudge-payload telegram-session-end-payload gh-read; do
    absent "26. disk root: a left-behind $n file is reaped" "$DK/$n.aB3xYz"
    exists "26. disk root: a young $n file is kept" "$DK/$n.young1"
done

echo "== 27. kept trees of the suite list and the fast step, and copied logs =="
fresh_disk impacted-suites.old impacted-suites.new impacted-suites.held fast-local/aaaa/old fast-local/aaaa/held tree-logs/old tree-logs/new
find "$DK" -mindepth 1 -exec touch -t "$OLD" {} +
portable_touch_ago 180 "$DK/impacted-suites.new/f" "$DK/tree-logs/new/f"
( exec 3< "$DK/impacted-suites.held/f" 4< "$DK/fast-local/aaaa/held/f"; exec sleep 3600 ) &
HOLD27=$!; D_PIDS="$D_PIDS $HOLD27"
i=0; while [ "$i" -lt 50 ] && [ "$(readlink "/proc/$HOLD27/fd/4" 2>/dev/null)" != "$DK/fast-local/aaaa/held/f" ]; do sleep 0.1; i=$((i+1)); done
out="$(TMP_REAP_REPO="$WR" dreap --apply)"; rc=$?
check "27. apply rc 0" "$rc" 0
absent "27. an old unused list tree is reaped" "$DK/impacted-suites.old"
absent "27. an old unused fast step tree is reaped" "$DK/fast-local/aaaa/old"
absent "27. old copied logs are reaped" "$DK/tree-logs/old"
exists "27. a list tree a process holds open is kept" "$DK/impacted-suites.held/f"
exists "27. a fast step tree a process holds open is kept" "$DK/fast-local/aaaa/held/f"
exists "27. a list tree changed within the day is kept" "$DK/impacted-suites.new/f"
exists "27. copied logs changed within the day are kept" "$DK/tree-logs/new/f"
kill "$HOLD27" 2>/dev/null

echo
[ "$fails" -eq 0 ] && { echo "ALL PASS"; exit 0; } || { echo "$fails FAILURE(S)"; exit 1; }
