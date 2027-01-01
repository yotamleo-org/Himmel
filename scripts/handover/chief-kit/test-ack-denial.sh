#!/usr/bin/env bash
# test-ack-denial.sh — Exercises ack-denial.sh (the operator's ack
# of a paged classifier denial) and denial-ack-lib.sh (the shared record
# helpers).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ACK="${ACK_DENIAL:-$HERE/ack-denial.sh}"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/ack-denial-test.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT
export HIMMEL_DENIAL_ACK_DIR="$WORK/acks"

mkpage() {
    [ -d "$HIMMEL_DENIAL_ACK_DIR" ] || { ( umask 077; mkdir -p "$HIMMEL_DENIAL_ACK_DIR" ); }
    printf 'leg=%s\ncount=%s\nclass=%s\nts=%s\n' "$1" "$2" "$3" "$4" > "$HIMMEL_DENIAL_ACK_DIR/$1.page"
}
field() { sed -n "s/^$2=//p" "$1" | head -n 1; }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1" 2>/dev/null; }  # gnu-ok: Linux-only kit, BSD fallback

out="$(bash "$ACK" 2>&1)"; rc=$?
check "(a) no args exits 2" "2" "$rc"
check "(a) usage names the script" "yes" "$(printf '%s' "$out" | grep -q 'usage: ack-denial.sh' && echo yes)"

now=$(date +%s)
mkpage feat+worker-a 2 SHIP-STEP "$((now - 60))"
out="$(bash "$ACK" feat+worker-a 2>&1)"; rc=$?
check "(b) ack of a paged worker exits 0" "0" "$rc"
af="$HIMMEL_DENIAL_ACK_DIR/feat+worker-a.ack"
check "(b) the ack file exists" "yes" "$([ -f "$af" ] && echo yes)"
check "(b) it records the worker" "feat+worker-a" "$(field "$af" leg)"
check "(b) it records the paged class" "SHIP-STEP" "$(field "$af" class)"
check "(b) it records the paged count" "2" "$(field "$af" count)"
ats="$(field "$af" ts)"
check "(b) it carries a timestamp at or after the page" "yes" "$([ "${ats:-0}" -ge "$((now - 60))" ] 2>/dev/null && echo yes)"
check "(b) the ack file is 0600" "600" "$(mode "$af")"
check "(b) the ack dir is 0700" "700" "$(mode "$HIMMEL_DENIAL_ACK_DIR")"

sleep 1
cp "$af" "$WORK/first.ack"
out="$(bash "$ACK" feat+worker-a 2>&1)"; rc=$?
check "(c) a repeat ack exits 0" "0" "$rc"
check "(c) a repeat ack leaves the ack file byte-identical" "same" "$(cmp -s "$af" "$WORK/first.ack" && echo same)"
check "(c) and says it is already acked" "yes" "$(printf '%s' "$out" | grep -qi 'already acked' && echo yes)"

mkpage feat+worker-a 1 PAUSE-RISK "$(( $(date +%s) + 5 ))"
out="$(bash "$ACK" feat+worker-a 2>&1)"; rc=$?
check "(d) a page newer than the ack is acked again" "0" "$rc"
check "(d) the ack now records the newer class" "PAUSE-RISK" "$(field "$af" class)"

out="$(bash "$ACK" feat+never-paged 2>&1)"; rc=$?
check "(e) a worker with no page on record exits 0" "0" "$rc"
check "(e) and writes no ack file" "no" "$([ -e "$HIMMEL_DENIAL_ACK_DIR/feat+never-paged.ack" ] && echo yes || echo no)"
check "(e) and says there is nothing to ack" "yes" "$(printf '%s' "$out" | grep -qi 'nothing to ack' && echo yes)"

DOC="$WORK/worker-doc.md"
printf -- '---\nresume_cwd: /x/y/.claude/worktrees/feat+worker-doc\ntemplate_version: 3\n---\n\n# body\n' > "$DOC"
mkpage feat+worker-doc 3 PAUSE-RISK "$(( $(date +%s) - 5 ))"
out="$(bash "$ACK" "$DOC" 2>&1)"; rc=$?
check "(f) a doc arg exits 0" "0" "$rc"
check "(f) the ack lands under the doc's worktree slug" "yes" "$([ -f "$HIMMEL_DENIAL_ACK_DIR/feat+worker-doc.ack" ] && echo yes)"
NODOC="$WORK/no-cwd.md"
printf -- '---\ntemplate_version: 3\n---\n' > "$NODOC"
out="$(bash "$ACK" "$NODOC" 2>&1)"; rc=$?
check "(f) a doc with no resume_cwd exits 2" "2" "$rc"

out="$(bash "$ACK" '../../etc/x' 2>&1)"; rc=$?
check "(g) a path-shaped label exits 0 or 2, never writes outside" "yes" "$([ "$rc" = 0 ] || [ "$rc" = 2 ] && echo yes)"
check "(g) nothing appears above the ack dir" "no" "$([ -e "$WORK/etc" ] && echo yes || echo no)"

mkpage feat+worker-h 1 SHIP-STEP "$(( $(date +%s) - 5 ))"
chmod 500 "$HIMMEL_DENIAL_ACK_DIR"
if [ "$(id -u)" != 0 ]; then
    out="$(bash "$ACK" feat+worker-h 2>&1)"; rc=$?
    check "(h) an unwritable ack dir exits 1" "1" "$rc"
else
    pass "(h) skipped as root (chmod does not bind)"
fi
chmod 700 "$HIMMEL_DENIAL_ACK_DIR"

mkpage feat+worker-i 1 SHIP-STEP "$(( $(date +%s) - 5 ))"
: > "$HIMMEL_DENIAL_ACK_DIR/feat+worker-i.$(( $(date +%s) - 5 )).stuck"
printf '%s\n' "$(date +%s)" > "$HIMMEL_DENIAL_ACK_DIR/.stuck-cutover"
out="$(bash "$ACK" feat+worker-i 2>&1)"; rc=$?
check "(i) an ack next to a stuck claim and a cutover file exits 0" "0" "$rc"
check "(i) and writes its ack file" "yes" "$([ -f "$HIMMEL_DENIAL_ACK_DIR/feat+worker-i.ack" ] && echo yes)"
check "(i) the claim and cutover files are left as they were" "yes" "$(set -- "$HIMMEL_DENIAL_ACK_DIR"/feat+worker-i.*.stuck; [ -e "$1" ] && [ -s "$HIMMEL_DENIAL_ACK_DIR/.stuck-cutover" ] && echo yes)"
check "(i) the unacked reader names no denial once acked" "none" "$(. "$HERE/denial-ack-lib.sh"; denial_unacked feat+worker-i || echo none)"

mkpage feat+worker-j 3 PAUSE-RISK 1795000000
rc="$(. "$HERE/denial-ack-lib.sh"; denial_waiter_ack feat+worker-j 1794999999; echo $?)"
JW="$HIMMEL_DENIAL_ACK_DIR/feat+worker-j.1795000000.wack"
check "(j) a waiter ack checked against an older page ts is refused" "1:no" "$rc:$(set -- "$HIMMEL_DENIAL_ACK_DIR"/feat+worker-j.*.wack; [ -e "$1" ] && echo yes || echo no)"
rc="$(. "$HERE/denial-ack-lib.sh"; denial_waiter_ack feat+worker-j 1795000000; echo $?)"
check "(j) a waiter ack is its own record, keyed by the page ts it checked, with by=waiter-progress" "0:waiter-progress:PAUSE-RISK:1795000000" "$rc:$(field "$JW" by):$(field "$JW" class):$(field "$JW" ts)"
check "(j) and the unacked reader counts it" "none" "$(. "$HERE/denial-ack-lib.sh"; denial_unacked feat+worker-j || echo none)"
mkpage feat+worker-j 3 PAUSE-RISK 1795000100
check "(j) a newer page stays un-acked" "PAUSE-RISK 3" "$(. "$HERE/denial-ack-lib.sh"; denial_unacked feat+worker-j)"
rc="$(. "$HERE/denial-ack-lib.sh"; denial_waiter_ack feat+worker-j 1795000100; echo $?)"
check "(j) acking the newer page leaves the older page's waiter ack as it was" "0:1795000000:1795000100" "$rc:$(field "$JW" ts):$(field "$HIMMEL_DENIAL_ACK_DIR/feat+worker-j.1795000100.wack" ts)"
mkpage feat+worker-k 3 PAUSE-RISK 1795000000
printf 'leg=feat+worker-k\ncount=3\nclass=PAUSE-RISK\nts=1794990000\n' > "$HIMMEL_DENIAL_ACK_DIR/feat+worker-k.ack"
cp "$HIMMEL_DENIAL_ACK_DIR/feat+worker-k.ack" "$WORK/k.ack.before"
rc="$(. "$HERE/denial-ack-lib.sh"; denial_waiter_ack feat+worker-k 1795000000; echo $?)"
check "(k) a waiter ack never writes the operator's ack file, even an older one" "0:same:1795000000" "$rc:$(cmp -s "$WORK/k.ack.before" "$HIMMEL_DENIAL_ACK_DIR/feat+worker-k.ack" && echo same):$(field "$HIMMEL_DENIAL_ACK_DIR/feat+worker-k.1795000000.wack" ts)"
cp "$HIMMEL_DENIAL_ACK_DIR/feat+worker-k.1795000000.wack" "$WORK/k.wack.before"
rc="$(. "$HERE/denial-ack-lib.sh"; denial_waiter_ack feat+worker-k 1795000000; echo $?)"
check "(k) a second waiter ack of the same page leaves its record as it was" "0:same" "$rc:$(cmp -s "$WORK/k.wack.before" "$HIMMEL_DENIAL_ACK_DIR/feat+worker-k.1795000000.wack" && echo same)"
mkpage feat+worker-m 3 PAUSE-RISK 1795000000
: > "$HIMMEL_DENIAL_ACK_DIR/feat+worker-m.1795000000.wack"
check "(m) an empty waiter-ack record is no ack" "PAUSE-RISK 3" "$(. "$HERE/denial-ack-lib.sh"; denial_unacked feat+worker-m)"
rc="$(. "$HERE/denial-ack-lib.sh"; denial_waiter_ack feat+worker-m 1795000000; echo $?)"
check "(m) and the waiter repairs it" "0:1795000000:waiter-progress" "$rc:$(field "$HIMMEL_DENIAL_ACK_DIR/feat+worker-m.1795000000.wack" ts):$(field "$HIMMEL_DENIAL_ACK_DIR/feat+worker-m.1795000000.wack" by)"
mkpage feat+worker-n 3 PAUSE-RISK 1795000000
printf 'leg=feat+worker-n\ncount=3\nclass=PAUSE-RISK\nts=1795000001\nby=waiter-progress\n' > "$HIMMEL_DENIAL_ACK_DIR/feat+worker-n.1795000000.wack"
check "(n) a waiter-ack record whose stored ts names another page is no ack" "PAUSE-RISK 3" "$(. "$HERE/denial-ack-lib.sh"; denial_unacked feat+worker-n)"
(. "$HERE/denial-ack-lib.sh"; denial_page_write feat+worker-l 3 PAUSE-RISK win=45)
check "(l) a page record carries the denial window it was classed in" "45:PAUSE-RISK" "$(field "$HIMMEL_DENIAL_ACK_DIR/feat+worker-l.page" win):$(field "$HIMMEL_DENIAL_ACK_DIR/feat+worker-l.page" class)"
mkpage feat+worker-p 3 PAUSE-RISK 1795000000
rc="$(. "$HERE/denial-ack-lib.sh"; denial_waiter_ack feat+worker-p 1795000000 waiter-no-session; echo $?)"
check "(p) a waiter ack given a reason writes it as by=, and the page is acked" "0:waiter-no-session:" "$rc:$(field "$HIMMEL_DENIAL_ACK_DIR/feat+worker-p.1795000000.wack" by):$(. "$HERE/denial-ack-lib.sh"; denial_unacked feat+worker-p)"

mkdir -p "$HIMMEL_DENIAL_ACK_DIR"
printf 'garbage without fields\n' > "$HIMMEL_DENIAL_ACK_DIR/feat+worker-q.page"
check "(q) a garbled page is not un-acked to the waiter reader" "1:" "$(. "$HERE/denial-ack-lib.sh"; denial_unacked feat+worker-q; echo "$?:")"
check "(q) and the launch probe calls it corrupt" "corrupt:0" "$(. "$HERE/denial-ack-lib.sh"; w="$(denial_record_problem feat+worker-q)"; echo "${w%% *}:$?")"
printf 'leg=feat+worker-r\ncount=1\nclass=SHIP-STEP\nts=abc\n' > "$HIMMEL_DENIAL_ACK_DIR/feat+worker-r.page"
check "(r) a non-numeric ts is not un-acked to the waiter reader" "1:" "$(. "$HERE/denial-ack-lib.sh"; denial_unacked feat+worker-r; echo "$?:")"
check "(r) and the launch probe calls it corrupt" "corrupt" "$(. "$HERE/denial-ack-lib.sh"; w="$(denial_record_problem feat+worker-r)"; echo "${w%% *}")"
mkpage feat+worker-s 3 SHIP-STEP 1795000000
chmod 000 "$HIMMEL_DENIAL_ACK_DIR/feat+worker-s.page"
if [ "$(id -u)" = 0 ]; then echo "skip - (s) chmod 000 page (running as root)"; else
check "(s) an unreadable page is not un-acked to the waiter reader" "1:" "$(. "$HERE/denial-ack-lib.sh"; denial_unacked feat+worker-s; echo "$?:")"
check "(s) and the launch probe calls it unreadable" "unreadable" "$(. "$HERE/denial-ack-lib.sh"; w="$(denial_record_problem feat+worker-s)"; echo "${w%% *}")"
fi
chmod 600 "$HIMMEL_DENIAL_ACK_DIR/feat+worker-s.page"

err="$(env LC_ALL=xx_NONE bash -s -- "$HERE/denial-ack-lib.sh" 2>&1 <<'SH'
. "$1"
said=$(denial_record_problem feat+worker-s); echo "good page: [$said] $?"
denial_record_problem no-such-page || echo "no page: $?"
SH
)"
check "with a missing language a good page has no problem" 1 "$(grep -cxF 'good page: [] 1' <<< "$err")"
check "with a missing language an absent page is absent" 1 "$(grep -cxF 'no page: 1' <<< "$err")"
check "the probe of a page never switches the language of bash itself" 0 "$(grep -c 'denial-ack-lib.sh: .*setlocale' <<< "$err")"

echo "----"
if [ "$fails" -eq 0 ]; then echo "PASS - test-ack-denial.sh"; exit 0; fi
echo "FAIL - test-ack-denial.sh ($fails failure(s))"; exit 1
