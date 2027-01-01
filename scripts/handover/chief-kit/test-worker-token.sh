#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in the pass/fail reporting lines
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
SUT="${WORKER_TOKEN:-$HERE/worker-token.sh}"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
eq() { [ "$2" = "$3" ] && pass "$1" || fail "$1 (got '$2', want '$3')"; }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3' in: $2)" ;; esac; }
matches() { printf '%s\n' "$2" | grep -qxE "$3" && pass "$1" || fail "$1 (got '$2', want /$3/)"; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/worker-token-test.XXXXXX")" || exit 1
WORK="$(CDPATH='' cd -- "$WORK" && pwd -P)" || exit 1
trap 'chmod -R u+rw "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
export HOME="$WORK/home"
export HANDOVER_DIR="$WORK/root"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY
export HIMMEL_BUS_NAME="HIMMEL-test-chief"
mkdir -p "$HOME/.config/himmel" "$HANDOVER_DIR"

KEYF="$HOME/.config/himmel/go-hmac.key"
K1=$(printf 'a%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16)
K1="$K1$K1$K1$K1"
K2=$(printf 'b%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16)
K2="$K2$K2$K2$K2"
setkey() { printf '%s\n' "$1" > "$KEYF"; }
setkey "$K1"

wt() { bash "$SUT" "$@" 2>"$WORK/err"; }
err() { cat "$WORK/err" 2>/dev/null; }

n=0
bucket() {
    n=$((n + 1))
    B="$HANDOVER_DIR/u/b$n"; mkdir -p "$B"
    D="$B/ACME-1-N1-demo-2026-01-01.md"
    REC="$B/worker-tokens.jsonl"
}
mkdoc() { printf '# worker\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE — started\n' > "$1"; }
bullet() { printf -- '- 10:00 SUCCESSION accepted: %s replaces X\n' "$2" >> "$1"; }
sent() { wt sent "$1" --to "$2" >/dev/null; }
events() {
    jq -Rsc '[split("\n")[] | fromjson?] as $rows | $rows[] | . as $row
        | select((.event == "confirm" and .gen == 1 and .v == 1
            and any($rows[]; .stem == $row.stem and .event == "mint" and .v == 2)) | not)' "$REC"
}
rows() { [ -f "$REC" ] && events | wc -l | tr -d ' ' || echo 0; }
nev() { [ -f "$REC" ] && events | jq -c --arg e "$1" 'select(.event == $e)' | wc -l | tr -d ' ' || echo 0; }

bucket
t1="$(wt mint "$D" Y-N1)"; rc=$?
eq "WT1b: mint succeeds before the doc exists (rc 0)" "$rc" 0
matches "WT1b: the token is the dispatch prefix plus 8 hex" "$t1" 'Y-N1-[0-9a-f]{8}'
eq "WT1b: dispatch writes two raw rows" "$(wc -l < "$REC" | tr -d ' ')" 2
t1b="$(wt mint "$D" Y-N1)"; rc=$?
eq "WT1b: a second mint with no doc is rc 0" "$rc" 0
eq "WT1b: and prints the same token" "$t1b" "$t1"
eq "WT1b: and writes one row only" "$(rows)" 1
eq "WT1b: repeat keeps two raw rows" "$(wc -l < "$REC" | tr -d ' ')" 2
eq "WT1b: fence precedes the v2 dispatch" "$(jq -r '[.v,.event,.gen,(.kind // "-")] | @tsv' "$REC")" "$(printf '1\tconfirm\t1\t-\n2\tmint\t1\tdispatch')"
mkdoc "$D"
wt mint "$D" Y-N1 >/dev/null; rc=$?
eq "WT1d: mint once the doc exists is refused (rc 4)" "$rc" 4
eq "WT1d: and writes nothing" "$(rows)" 1

S=HIMMEL-S-chief
t2="$(wt rotate "$D" --to "$S")"; rc=$?
eq "WT1: rotate is rc 0" "$rc" 0
matches "WT1: the rotation keeps the dispatch prefix" "$t2" 'Y-N1-[0-9a-f]{8}'
[ "$t2" != "$t1" ] && pass "WT1: the rotation is a different token" || fail "WT1: the rotation reused gen 1's token"
eq "WT1: current still prints gen 1" "$(wt current "$D")" "$t1"
eq "WT1: and no confirm row is written" "$(nev confirm)" 0
eq "WT5c: gen prints pending to S and never a token" "$(wt gen "$D")" "current=1 pending=2:$S state=ok"
wt mint "$D" Y-N1 >/dev/null; rc=$?
eq "WT1c: mint on a stem with a rotation is refused (rc 4)" "$rc" 4
sent "$D" "$S"
bullet "$D" HIMMEL-other-chief
eq "WT2c: a bullet naming another chief leaves gen 1 current" "$(wt current "$D")" "$t1"
bullet "$D" "$S"
eq "WT2: the bullet naming S makes gen 2 current" "$(wt current "$D")" "$t2"
eq "WT2: with exactly one confirm row" "$(nev confirm)" 1
wt current "$D" >/dev/null
eq "WT2: a second read appends no second confirm row" "$(nev confirm)" 1

bucket; t1="$(wt mint "$D" Y-N1)"; mkdoc "$D"; t2="$(wt rotate "$D" --to "$S")"; sent "$D" "$S"
# shellcheck disable=SC2016
printf '\n## Chief Rulings (newest at the bottom)\n- 10:01 LIVE — SUCCESSION accepted: `%s` replaces `X`\n- 10:05 SUCCESSION accepted: T replaces %s\n' "$S" "$S" >> "$D"
eq "WT2b: a claudex bullet under Chief Rulings confirms gen 2" "$(wt current "$D")" "$t2"

S1=HIMMEL-S1-chief; S2=HIMMEL-S2-chief
bucket; t1="$(wt mint "$D" Y-N1)"; mkdoc "$D"; t2="$(wt rotate "$D" --to "$S")"
bullet "$D" "$S"
eq "WT30: a rotation never sent stays pending after a bullet naming the successor" "$(wt gen "$D")" "current=1 pending=2:$S state=ok"
eq "WT30: and current prints the token the worker holds" "$(wt current "$D")" "$t1"
eq "WT30: and no confirm row is written" "$(nev confirm)" 0
wt sent "$D" --to "$S"; rc=$?
eq "WT30b: sent is rc 0" "$rc" 0
eq "WT30b: the sent rotation is confirmed by the bullet already in the doc" "$(wt current "$D")" "$t2"
eq "WT30b: with exactly one confirm row" "$(nev confirm)" 1
bucket; wt mint "$D" Y-N1 >/dev/null; mkdoc "$D"; wt rotate "$D" --to "$S" >/dev/null
wt sent "$D" --to "$S"; wt sent "$D" --to "$S"; rc=$?
eq "WT30c: a repeated sent is rc 0" "$rc" 0
eq "WT30c: and writes one sent row" "$(nev sent)" 1
wt sent "$D" --to HIMMEL-other-chief; rc=$?
eq "WT30d: sent for a chief with no pending rotation is refused (rc 4)" "$rc" 4
bucket; wt mint "$D" Y-N1 >/dev/null; mkdoc "$D"
wt sent "$D" --to "$S"; rc=$?
eq "WT30d: sent with no rotation at all is refused (rc 4)" "$rc" 4
eq "WT30d: and writes nothing" "$(nev sent)" 0
wt rotate "$D" --to "$S1" >/dev/null; sent "$D" "$S1"; wt rotate "$D" --to "$S2" >/dev/null
bullet "$D" "$S2"
eq "WT30e: a sent row of a superseded rotation does not prove the next one" "$(wt gen "$D")" "current=1 pending=3:$S2 state=ok"
wt sent "$D" --to "$S1" >/dev/null; rc=$?
eq "WT30e: sent for the superseded chief is refused (rc 4)" "$rc" 4

bucket; t1="$(wt mint "$D" Y-N1)"; mkdoc "$D"; t2="$(wt rotate "$D" --to "$S")"
bullet "$D" "$S"
wt rotate "$D" --to "$S" >/dev/null; rc=$?
eq "WT31: with a bullet naming S, rotate --to S is refused (rc 4)" "$rc" 4
has "WT31: a pending unsent rotation: the refusal names sent" "$(err)" "worker-token.sh sent <doc> --to $S"
has "WT31: and names reissue" "$(err)" "worker-token.sh reissue <doc>"
t3="$(wt reissue "$D")"; rc=$?
eq "WT31: reissue is rc 0" "$rc" 0
matches "WT31: and prints a token of the dispatch prefix" "$t3" 'Y-N1-[0-9a-f]{8}'
eq "WT31: the token is neither the held one nor the refused rotation's" "$([ "$t3" != "$t1" ] && [ "$t3" != "$t2" ] && echo new)" new
eq "WT31: it is a recorded generation 3 pending to nobody" "$(wt gen "$D")" "current=1 pending=3:- state=ok"
eq "WT31: and tokens lists it" "$(wt tokens "$D" | sed -n 3p)" "3 $t3"
eq "WT31: before the worker's answer current is still the held token" "$(wt current "$D")" "$t1"
wt sent "$D" --to - >/dev/null; rc=$?
eq "WT31b: sent cannot mark a reissued generation (rc 2)" "$rc" 2
bullet "$D" "$S"
eq "WT31b: a second bullet does not confirm it either" "$(wt current "$D")" "$t1"
eq "WT31b: and no confirm row is written" "$(nev confirm)" 0
before="$(cksum "$REC")"
eq "WT31c: a repeated reissue prints the same token" "$(wt reissue "$D")" "$t3"
eq "WT31c: and writes nothing" "$(cksum "$REC")" "$before"
wt set "$D" 3 >/dev/null; rc=$?
eq "WT31d: set after the worker's answer is rc 0" "$rc" 0
eq "WT31d: current prints the reissued token" "$(wt current "$D")" "$t3"
eq "WT31d: and nothing is pending" "$(wt gen "$D")" "current=3 pending=-:- state=ok"
t4="$(wt reissue "$D")"
eq "WT31e: a reissue after the set is the next generation" "$(wt gen "$D")" "current=3 pending=4:- state=ok"
eq "WT31e: with its own token" "$([ "$t4" != "$t3" ] && echo new)" new

bucket; wt mint "$D" Y-N1 >/dev/null; mkdoc "$D"; wt rotate "$D" --to "$S" >/dev/null; sent "$D" "$S"; bullet "$D" "$S"
wt rotate "$D" --to "$S" >/dev/null; rc=$?
eq "WT31f: a rotation already confirmed: rotate --to S is refused (rc 4)" "$rc" 4
has "WT31f: the hint names reissue" "$(err)" "worker-token.sh reissue <doc>"
bucket; wt mint "$D" Y-N1 >/dev/null; mkdoc "$D"; bullet "$D" "$S"
wt rotate "$D" --to "$S" >/dev/null
has "WT31f: with no rotation pending the hint names reissue" "$(err)" "worker-token.sh reissue <doc>"
case "$(err)" in *"sent <doc>"*) fail "WT31f: with no rotation pending the hint must not name sent" ;; *) pass "WT31f: with no rotation pending the hint does not name sent" ;; esac

bucket; mkdoc "$D"
wt reissue "$D" >/dev/null; rc=$?
eq "WT31g: reissue with no record is refused (rc 4)" "$rc" 4
bucket; wt mint "$D" Y-N1 >/dev/null; mkdoc "$D"; setkey "$K2"
wt reissue "$D" >/dev/null; rc=$?
eq "WT31g: reissue under another key is refused (rc 4)" "$rc" 4
setkey "$K1"
eq "WT31g: and wrote nothing" "$(wt gen "$D")" "current=1 pending=-:- state=ok"
wt reissue "$D" extra >/dev/null; rc=$?
eq "WT31g: reissue with an extra argument is a usage error (rc 2)" "$rc" 2

bucket; t1="$(wt mint "$D" Y-N1)"
printf '# worker\n\n- 10:00 SUCCESSION accepted: %s replaces X\n\n## Results (newest at the bottom)\n\n- 09:00 LIVE — started\n' "$S" > "$D"
wt rotate "$D" --to "$S" >/dev/null; sent "$D" "$S"
eq "WT2d: a bullet above ## Results leaves gen 1 current" "$(wt current "$D")" "$t1"

bucket; t1="$(wt mint "$D" Y-N1)"; mkdoc "$D"; t2="$(wt rotate "$D" --to "$S")"; sent "$D" "$S"; bullet "$D" "$S"
bash "$SUT" current "$D" >/dev/null 2>&1 & p1=$!
bash "$SUT" current "$D" >/dev/null 2>&1 & p2=$!
wait "$p1"; wait "$p2"
eq "WT7: two concurrent current calls append exactly one confirm row" "$(nev confirm)" 1

bucket; t1="$(wt mint "$D" Y-N1)"; mkdoc "$D"; t2="$(wt rotate "$D" --to "$S")"; sent "$D" "$S"; bullet "$D" "$S"
rm -f "$WORK/held" "$WORK/release"
( exec 7>>"$REC.lock"; flock 7; : > "$WORK/held"; while [ ! -e "$WORK/release" ]; do sleep 0.1; done ) & holder=$!  # prim-ok: the row proves worker-token.sh waits on this lock
i=0; while [ ! -e "$WORK/held" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
bash "$SUT" current "$D" > "$WORK/wt7b.out" 2>/dev/null & p1=$!
sleep 1
eq "WT7b: no confirm row while the lock is held elsewhere" "$(nev confirm)" 0
: > "$WORK/release"; wait "$holder"; wait "$p1"
eq "WT7b: exactly one confirm row once released" "$(nev confirm)" 1
eq "WT7b: and the waiting reader printed gen 2" "$(cat "$WORK/wt7b.out")" "$t2"

bucket; t1="$(wt mint "$D" Y-N1)"; mkdoc "$D"
bash "$SUT" rotate "$D" --to "$S" > "$WORK/r1" 2>/dev/null & p1=$!
bash "$SUT" rotate "$D" --to "$S" > "$WORK/r2" 2>/dev/null & p2=$!
wait "$p1"; wait "$p2"
eq "WT7c: two concurrent rotate --to S append one rotation row" "$(rows)" 2
eq "WT7c: and both print the same token" "$(cat "$WORK/r1")" "$(cat "$WORK/r2")"

S1=HIMMEL-S1-chief; S2=HIMMEL-S2-chief
bucket; wt mint "$D" Y-N1 >/dev/null; mkdoc "$D"; wt rotate "$D" --to "$S1" >/dev/null
t3="$(wt rotate "$D" --to "$S2")"; rc=$?; sent "$D" "$S2"
eq "WT10: rotate to another chief supersedes the pending one (rc 0)" "$rc" 0
eq "WT10: gen 3 is pending to S2" "$(wt gen "$D")" "current=1 pending=3:$S2 state=ok"
bullet "$D" "$S2"
eq "WT10: a bullet naming S2 confirms gen 3" "$(wt current "$D")" "$t3"
wt rotate "$D" --to "$S2" >/dev/null; rc=$?
eq "WT10c: a bullet already naming S: rotate --to S is refused (rc 4)" "$rc" 4

bucket; wt mint "$D" Y-N1 >/dev/null; mkdoc "$D"; t2="$(wt rotate "$D" --to "$S1")"; sent "$D" "$S1"; bullet "$D" "$S1"
wt rotate "$D" --to "$S2" >/dev/null
eq "WT10b: the unread S1 bullet is confirmed before the next rotation" "$(nev confirm)" 1
eq "WT10b: gen 2 is current" "$(wt current "$D")" "$t2"
eq "WT10d: and gen 3 is pending to S2" "$(wt gen "$D")" "current=2 pending=3:$S2 state=ok"

bucket; wt mint "$D" Y-N1 >/dev/null; mkdoc "$D"; t2="$(wt rotate "$D" --to "$S1")"; sent "$D" "$S1"
wt rotate "$D" --to "$S2" >/dev/null; bullet "$D" "$S1"
eq "WT10e: a late S1 bullet makes the superseded gen 2 current" "$(wt current "$D")" "$t2"
eq "WT10e: gen 3 stays pending to S2" "$(wt gen "$D")" "current=2 pending=3:$S2 state=ok"

bucket; t1="$(wt mint "$D" Y-N1)"; mkdoc "$D"; t2="$(wt rotate "$D" --to "$S")"; sent "$D" "$S"; bullet "$D" "$S"
eq "WT12 setup: the forged bullet confirmed gen 2" "$(wt current "$D")" "$t2"
wt set "$D" 1 >/dev/null; rc=$?
eq "WT12: set 1 is rc 0" "$rc" 0
eq "WT12: current prints gen 1 with the bullet still in the doc" "$(wt current "$D")" "$t1"
eq "WT12: gen reads gen 1 current and nothing pending" "$(wt gen "$D")" "current=1 pending=-:- state=ok"
eq "WT12: no new confirm row" "$(nev confirm)" 1
eq "WT12: tokens lists gens 1 and 2" "$(wt tokens "$D")" "1 $t1
2 $t2"
eq "WT12: the set row names the chief session" "$(jq -r 'select(.event == "set") | .by' "$REC")" "HIMMEL-test-chief"
wt set "$D" 9 >/dev/null; rc=$?
eq "WT12c: set of a never-minted generation is refused (rc 4)" "$rc" 4
t3="$(wt rotate "$D" --to T)"; sent "$D" T
eq "WT12b: a rotation after set is gen 3 pending to T" "$(wt gen "$D")" "current=1 pending=3:T state=ok"
eq "WT12b: current is still gen 1" "$(wt current "$D")" "$t1"
bullet "$D" T
eq "WT12d: a bullet naming T confirms gen 3" "$(wt current "$D")" "$t3"

bucket; t1="$(wt mint "$D" Y-N1)"; mkdoc "$D"; wt rotate "$D" --to "$S" >/dev/null; sent "$D" "$S"; wt set "$D" 1 >/dev/null
bullet "$D" "$S"
eq "WT12b: a rotation retired by set never becomes current" "$(wt current "$D")" "$t1"

_as_claude() { (exec -a claude bash -c '"$@"; exit $?' _ "$@"); }
for var in HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY; do
    bucket; printf '{}\n' > "$REC"; chmod 000 "$REC"; mkdoc "$D"; rm -f "$KEYF"
    for sub in mint current gen rotate sent reissue tokens set; do
        (export "$var=1"; _as_claude bash "$SUT" "$sub" "$D" Y-N1) >/dev/null 2>&1; rc=$?
        eq "WT3: $sub under $var is refused (rc 3)" "$rc" 3
    done
    [ ! -e "$KEYF" ] && pass "WT3: no key was minted under $var" || fail "WT3: a key was minted under $var"
    [ ! -e "$REC.lock" ] && pass "WT3: the record was not opened under $var" || fail "WT3: the lock was opened under $var"
    chmod 600 "$REC"; setkey "$K1"
done
for var in HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY; do
    bucket; wt mint "$D" Y-N1 >/dev/null; mkdoc "$D"; wt rotate "$D" --to "$S" >/dev/null; sent "$D" "$S"; bullet "$D" "$S"
    before="$(cksum "$REC")"
    (export "$var=1"; _as_claude bash "$SUT" reissue "$D") >/dev/null 2>&1; rc=$?
    eq "WT31h: reissue under $var on a live record is refused (rc 3)" "$rc" 3
    eq "WT31h: and writes nothing under $var" "$(cksum "$REC")" "$before"
done
bucket; wt mint "$D" Y-N1 >/dev/null; rc=$?
eq "WT3c: with neither variable set mint is rc 0" "$rc" 0

bucket; t1="$(wt mint "$D" Y-N1)"; mkdoc "$D"
eq "WT8c: the same key reads rc 0" "$(wt current "$D" >/dev/null; echo $?)" 0
setkey "$K2"
out="$(wt current "$D")"; rc=$?
eq "WT8: a replaced key: current exits 1" "$rc" 1
eq "WT8: and prints no token" "$out" ""
has "WT8: gen reads keymismatch" "$(wt gen "$D")" "state=keymismatch"
rm -f "$KEYF"
wt current "$D" >/dev/null; rc=$?
eq "WT8: with no key current exits 1" "$rc" 1
[ ! -e "$KEYF" ] && pass "WT8: current mints no key" || fail "WT8: current minted a key"
setkey "$K1"
mkdir -p "$WORK/broken-bin"; printf '#!/bin/sh\nexit 1\n' > "$WORK/broken-bin/openssl"; chmod +x "$WORK/broken-bin/openssl"
PATH="$WORK/broken-bin:$PATH" wt current "$D" >/dev/null; rc=$?
eq "WT8b: a present key that cannot be used is bad (rc 6), not a fallback" "$rc" 6
bucket; mkdoc "$D"; chmod 000 "$B"
wt current "$D" >/dev/null; rc=$?
eq "WT9d: a record directory that cannot be entered is bad (rc 6), not a fallback" "$rc" 6
chmod 700 "$B"
bucket; mkdir -p "$B/deeper"; chmod 000 "$B"
wt current "$B/deeper/ACME-1-N1-demo-2026-01-01.md" >/dev/null; rc=$?
eq "WT9d: a directory under one that denies traversal is bad (rc 6), not absent" "$rc" 6
chmod 700 "$B"
wt current "$B/never-made/ACME-1-N1-demo-2026-01-01.md" >/dev/null; rc=$?
eq "WT9d: a directory that does not exist is still no record (rc 1)" "$rc" 1
bucket; mkdir -p "$B/No such file or directory/deeper"; chmod 000 "$B/No such file or directory"
wt current "$B/No such file or directory/deeper/ACME-1-N1-demo-2026-01-01.md" >/dev/null; rc=$?
eq "WT9d: a denied path that itself holds the absence words is still bad (rc 6)" "$rc" 6
chmod 700 "$B/No such file or directory"
bucket; wt mint "$D" Y-N1 >/dev/null; mkdir -p "$D"
wt current "$D" >/dev/null; rc=$?
eq "WT9e: a directory given as the worker doc is bad (rc 6)" "$rc" 6
bucket; wt mint "$D" Y-N1 >/dev/null; mkdoc "$D"; chmod 000 "$KEYF"
wt current "$D" >/dev/null; rc=$?
eq "WT8b: an unreadable key is bad (rc 6), not a keymismatch" "$rc" 6
chmod 600 "$KEYF"
chmod 000 "$D"
wt current "$D" >/dev/null; rc=$?
eq "WT9e: an unreadable worker doc is bad (rc 6), never read as no quote-back" "$rc" 6
chmod 600 "$D"
bucket; mkdoc "$D"
out="$(wt gen "$D")"; rc=$?
eq "a stem with no rows reads none" "$out" "current=- pending=-:- state=none"
eq "and exits 1" "$rc" 1

bucket; t1="$(wt mint "$D" Y-N1)"; mkdoc "$D"
wt current "$D" >/dev/null
eq "WT9c: a clean record prints no note" "$(err)" ""
printf '{"v":1,"stem":"ACME-1-N2-torn' >> "$REC"
eq "WT9: a torn last line is skipped and the other stems read" "$(wt current "$D")" "$t1"
has "WT9: with a note naming its line" "$(err)" "line 3"
D2="$B/ACME-2-N2-other-2026-01-01.md"
u1="$(wt mint "$D2" Y-N2)"; rc=$?
eq "WT9b: mint after a torn line is rc 0" "$rc" 0
has "WT9b: and its row parses and gen reports it" "$(wt gen "$D2")" "current=1 pending=-:- state=ok"
eq "WT9b: and current prints the same token" "$(wt current "$D2")" "$u1"
chmod 000 "$REC"
wt current "$D" >/dev/null; rc=$?
eq "WT9: an unreadable record exits 6" "$rc" 6
has "WT9: gen reads bad" "$(wt gen "$D")" "state=bad"
chmod 600 "$REC"

bucket; a="$(wt mint "$D" Y-N1)"; bucket; b="$(wt mint "$D" Y-N1)"
[ -n "$a" ] && [ "$a" != "$b" ] && pass "WT13: one stem in two buckets gets two different tokens" || fail "WT13: got '$a' and '$b'"
OUT="$WORK/outside"; mkdir -p "$OUT"; OD="$OUT/ACME-3-N3-out-2026-01-01.md"
a="$(wt mint "$OD" Y-N3)"; mkdoc "$OD"
eq "WT13c: a bucket outside the root: mint and a later current agree" "$(wt current "$OD")" "$a"
mkdir -p "$WORK/root2"
eq "WT13c: and the token is keyed on the bucket's absolute path, not the root" "$(HANDOVER_DIR="$WORK/root2" wt current "$OD")" "$a"

bucket; t1="$(wt mint "$D" Y-N1)"; mkdoc "$D"; t2="$(wt rotate "$D" --to "$S")"; sent "$D" "$S"; bullet "$D" "$S"
wt current "$D" >/dev/null; wt set "$D" 1 >/dev/null
eq "WT5b: the history holds all four row kinds" \
    "$(jq -r '.event + ":" + (.kind // "")' "$REC" 2>/dev/null | tr '\n' ' ')" "confirm: mint:dispatch mint:rotate sent: confirm: set: "
bad_keys="$(jq -r '
    (if .event == "mint" then ["at","event","gen","keyid","kind","prefix","stem","to","v"]
     elif .event == "confirm" and .gen == 1 and .v == 1 then ["at","event","gen","keyid","prefix","stem","v"]
     elif .event == "confirm" then ["at","event","gen","keyid","stem","v"]
     elif .event == "sent" then ["at","event","gen","keyid","stem","to","v"]
     else ["at","by","event","gen","keyid","stem","v"] end) as $want
    | select((keys | sort) != $want) | .event' "$REC" 2>&1)"
eq "WT5: every row has exactly its event's keys" "$bad_keys" ""
leak=""
for tok in "$t1" "$t2"; do
    [ -n "$tok" ] || { leak="empty-token"; break; }
    sha="$(printf '%s' "$tok" | sha256sum | awk '{print $1}')"
    hex="${tok##*-}"
    for needle in "$tok" "$sha" "$hex"; do
        grep -qF -- "$needle" "$REC" 2>/dev/null && leak="$leak $needle"
    done
done
[ -f "$REC" ] && eq "WT5: no row holds a token or its sha256" "$leak" "" || fail "WT5: no record to check"

hook() { jq -cn --arg p "$1" '{tool_name:"Read", tool_input:{file_path:$p}}' | bash "$REPO/scripts/hooks/block-read-secrets.sh" >/dev/null 2>&1; }
hook "$KEYF"; rc=$?
eq "WT6: block-read-secrets.sh denies a Read of the GO key" "$rc" 2
hook "$B/worker-tokens.jsonl"; rc=$?
eq "WT6c: a Read of the record is allowed" "$rc" 0

OLDER_FIXTURE="scripts/handover/chief-kit/fixtures/red-control/worker-token.pre-v2.sh"
writers() {
    (cd "$1" && git grep "$2" -l -F 'worker-tokens.jsonl' -- scripts ":(exclude,literal)$OLDER_FIXTURE") 2>/dev/null | sort
}
eq "WT4: only worker-token.sh and its suite name the record" "$(writers "$REPO" --untracked)" \
    "scripts/handover/chief-kit/test-worker-token.sh
scripts/handover/chief-kit/worker-token.sh"
TREE="$WORK/tree"; mkdir -p "$TREE/scripts"
printf 'echo x >> worker-tokens.jsonl\n' > "$TREE/scripts/second-writer.sh"
eq "WT4c: the same check names a second writer" "$(writers "$TREE" --no-index)" "scripts/second-writer.sh"

bucket; mkdoc "$D"; wt mint "$D" Y-N1 >/dev/null; rm -f "$REC"; ln -s "$B/gone.jsonl" "$REC"
wt current "$D" >/dev/null; eq "WT14: a record that is a dangling symlink is unreadable, not absent (rc 6)" "$?" 6
eq "WT14c: and gen reports state=bad" "$(wt gen "$D")" "current=- pending=-:- state=bad"
rm -f "$REC"

SHIM="$WORK/shim"; mkdir -p "$SHIM"
printf '#!/usr/bin/env bash\ncase "$*" in *SUCCESSION*) exit 2 ;; esac\nexec %q "$@"\n' "$(command -v awk)" > "$SHIM/awk"
chmod +x "$SHIM/awk"
bucket; mkdoc "$D"; wt mint "$D" Y-N1 >/dev/null; wt rotate "$D" --to "$S" >/dev/null; sent "$D" "$S"; bullet "$D" "$S"
o="$(PATH="$SHIM:$PATH" wt current "$D")"; rc=$?
eq "WT15: a failed handshake read is rc 6, never read as no handshake" "$rc" 6
eq "WT15: and no token is printed" "$o" ""
bucket; mkdoc "$D"; wt mint "$D" Y-N1 >/dev/null
PATH="$SHIM:$PATH" wt rotate "$D" --to "$S" >/dev/null; eq "WT15c: rotate with a failed handshake read is rc 6" "$?" 6
eq "WT15c: and writes nothing" "$(rows)" 1

bucket; ln -s "$WORK/planted-lock" "$REC.lock"
wt mint "$D" Y-N1 >/dev/null; eq "WT16: a symlinked lock is refused (rc 6)" "$?" 6
[ ! -e "$WORK/planted-lock" ] && pass "WT16: and its target is never created" || fail "WT16: the dangling lock target was created"

bucket; mkdoc "$D"; wt mint "$D" Y-N1 >/dev/null; mv "$REC" "$WORK/planted-rec"; ln -s "$WORK/planted-rec" "$REC"
before="$(cat "$WORK/planted-rec")"
wt rotate "$D" --to "$S" >/dev/null; eq "WT17: a record that is a symlink to a regular file is refused (rc 6)" "$?" 6
eq "WT17: and nothing is written through it" "$(cat "$WORK/planted-rec")" "$before"

LSHIM="$WORK/lshim"; mkdir -p "$LSHIM"; mkfifo "$WORK/atlock"
printf '#!/usr/bin/env bash\necho at > %q\nexec %q "$@"\n' "$WORK/atlock" "$(command -v flock)" > "$LSHIM/flock"
chmod +x "$LSHIM/flock"
bucket; mkdoc "$D"; wt mint "$D" Y-N1 >/dev/null
exec 8>>"$REC.lock"; flock 8
PATH="$LSHIM:$PATH" bash "$SUT" rotate "$D" --to "$S" >/dev/null 2>&1 8>&- &
waiter=$!
eq "WT18: the run reached the lock wait" "$(timeout 30 cat "$WORK/atlock")" at
mv "$REC" "$WORK/swapped-rec"; ln -s "$WORK/swapped-rec" "$REC"
before="$(cat "$WORK/swapped-rec")"
exec 8>&-
wait "$waiter"; eq "WT18: a record swapped for a symlink during the lock wait is refused (rc 6)" "$?" 6
eq "WT18: and nothing is written through it" "$(cat "$WORK/swapped-rec")" "$before"

bucket; mkdoc "$D"; wt mint "$D" Y-N1 >/dev/null; mv "$REC" "$WORK/linked-rec"; ln "$WORK/linked-rec" "$REC"
before="$(cat "$WORK/linked-rec")"
wt rotate "$D" --to "$S" >/dev/null; eq "WT19: a record hard-linked to another name is refused (rc 6)" "$?" 6
eq "WT19: and nothing is written through it" "$(cat "$WORK/linked-rec")" "$before"

wt >/dev/null; eq "no arguments is a usage error (rc 2)" "$?" 2
wt frob "$D" >/dev/null; eq "an unknown subcommand is a usage error (rc 2)" "$?" 2
wt rotate "$D" >/dev/null; eq "rotate without --to is a usage error (rc 2)" "$?" 2
wt rotate "$D" --to 'a b' >/dev/null; eq "a chief name with a space is a usage error (rc 2)" "$?" 2
wt mint "$D" 'x"y' >/dev/null; eq "a prefix with a quote is a usage error (rc 2)" "$?" 2
wt set "$D" 01 >/dev/null; eq "a malformed generation is a usage error (rc 2)" "$?" 2

fixture_mac() {
    bash -c '. "$1"; go_msg_mac "$2" "$3"' _ "$REPO/scripts/lib/go-gate.sh" "$@"
}
mac8() { local h; h="$(fixture_mac himmel-retask-v1 "$1")" || return 1; printf '%s' "${h:0:8}"; }
kid_of() { local h; h="$(fixture_mac himmel-retask-keyid-v1 -)" || return 1; printf '%s' "${h:0:8}"; }
v1row() {
    jq -cn --arg s "${D##*/}" --arg k "$(kid_of)" --argjson g "$1" --arg kind "$2" --arg to "$3" \
        '{v:1,stem:($s|rtrimstr(".md")),gen:$g,event:"mint",kind:$kind,prefix:"Y-N1",to:$to,keyid:$k}'
}
fence() {
    jq -cn --arg s "${D##*/}" --arg k "$1" --arg p "$2" \
        '{v:1,stem:($s|rtrimstr(".md")),gen:1,event:"confirm",prefix:$p,keyid:$k}'
}
ROOT20="$HANDOVER_DIR"
mkdir -p "$WORK/inline/handovers" "$WORK/unrelated" "$WORK/nowhere"
git init -q "$WORK/inline" || exit 1
ln -s "$ROOT20" "$WORK/root-link"
forms=(unset "$ROOT20" "$ROOT20/u" bucket "$WORK/unrelated" "$WORK/root-link")
form() (
    local root="$1"; shift
    cd "$WORK/inline" || exit 1
    case "$root" in
        unset) env -u HANDOVER_DIR bash "$SUT" "$@" 2>"$WORK/err" ;;
        bucket) HANDOVER_DIR="$B" wt "$@" ;;
        *) HANDOVER_DIR="$root" wt "$@" ;;
    esac
)
legacy() {
    local root="$1" key="$B" stem="${D##*/}"
    case "$root" in
        bucket) key=. ;;
        "$ROOT20"|"$WORK/root-link") key="${B#"$ROOT20"/}" ;;
        "$ROOT20/u") key="${B#"$ROOT20/u"/}" ;;
    esac
    printf 'Y-N1-%s' "$(mac8 "$key/${stem%.md}|$2")"
}
physical() { local stem="${D##*/}"; printf 'Y-N1-%s' "$(mac8 "$B/${stem%.md}|$1")"; }

for mintform in "${forms[@]}"; do
    bucket
    expected="$(physical 1)"
    eq "WT20: mint under $mintform uses the physical bucket" "$(form "$mintform" mint "$D" Y-N1)" "$expected"
    mkdoc "$D"
    ln -s "$B" "$WORK/bucket-link-$n"
    for readform in "${forms[@]}"; do
        eq "WT20: $mintform -> $readform" "$(form "$readform" current "$D")" "$expected"
        eq "WT20: parent path under $readform" "$(form "$readform" current "$B/../${B##*/}/${D##*/}")" "$expected"
        eq "WT20: symlink path under $readform" "$(form "$readform" current "$WORK/bucket-link-$n/${D##*/}")" "$expected"
    done
done

bucket
ln -s "$B" "$WORK/bucket-link-$n"
eq "WT20: mint through a linked folder uses the physical bucket" "$(wt mint "$WORK/bucket-link-$n/${D##*/}" Y-N1)" "$(physical 1)"
mkdoc "$D"
eq "WT20: and the real path reads that token" "$(wt current "$D")" "$(physical 1)"

bucket; wt mint "$D" Y-N1 >/dev/null; mkdoc "$D"
t1="$(physical 1)"; t2="$(physical 2)"
eq "WT21: rotation uses the physical bucket" "$(wt rotate "$D" --to "$S")" "$t2"
before="$(cksum "$REC")"
for readform in "${forms[@]}"; do
    eq "WT21: repeated rotation under $readform" "$(form "$readform" rotate "$D" --to "$S")" "$t2"
    eq "WT21: repeated rotation writes nothing" "$(cksum "$REC")" "$before"
    eq "WT21: tokens under $readform" "$(form "$readform" tokens "$D")" "1 $t1
2 $t2"
done
sent "$D" "$S"; bullet "$D" "$S"
for readform in "${forms[@]}"; do eq "WT21: confirmed current under $readform" "$(form "$readform" current "$D")" "$t2"; done
eq "WT21: confirm follows mint version" "$(jq -r 'select(.event=="confirm" and .gen==2)|.v' "$REC")" 2
wt set "$D" 1 >/dev/null
eq "WT22c: set follows mint version" "$(jq -r 'select(.event=="set")|.v' "$REC")" 2

bucket; v1row 1 dispatch - > "$REC"; mkdoc "$D"
for readform in "${forms[@]}"; do eq "WT22: legacy current under $readform" "$(form "$readform" current "$D")" "$(legacy "$readform" 1)"; done
v1row 2 rotate "$S" >> "$REC"
before="$(cksum "$REC")"
for readform in "$ROOT20" unset "$WORK/unrelated"; do
    eq "WT21b: legacy pending repeat under $readform" "$(form "$readform" rotate "$D" --to "$S")" "$(legacy "$readform" 2)"
    eq "WT21b: legacy pending repeat writes nothing" "$(cksum "$REC")" "$before"
done
sent "$D" "$S"; bullet "$D" "$S"
for readform in "${forms[@]}"; do eq "WT22b: legacy confirmation under $readform" "$(form "$readform" current "$D")" "$(legacy "$readform" 2)"; done
eq "WT22b: confirm retains v1" "$(jq -r 'select(.event=="confirm")|.v' "$REC")" 1
eq "WT21b: next chief gets physical generation 3" "$(wt rotate "$D" --to T)" "$(physical 3)"
eq "WT21b: next chief has a v2 mint" "$(jq -r 'select(.event=="mint" and .gen==3)|.v' "$REC")" 2

bucket; v1row 1 dispatch - > "$REC"; mkdoc "$D"
eq "WT23: legacy rotation heals" "$(wt rotate "$D" --to "$S")" "$(physical 2)"
eq "WT23: rotation writes v2" "$(jq -r 'select(.event=="mint" and .gen==2)|.v' "$REC")" 2
sent "$D" "$S"; bullet "$D" "$S"
for readform in "${forms[@]}"; do eq "WT23: healed current under $readform" "$(form "$readform" current "$D")" "$(physical 2)"; done
HEALED_D="$D"; HEALED_LEGACY="$(legacy "$ROOT20" 1)"

OLDER="$WORK/older/scripts/handover/chief-kit/worker-token.sh"
mkdir -p "${OLDER%/*}"
ln -s "$REPO/scripts/lib" "$WORK/older/scripts/lib"
cp "$REPO/$OLDER_FIXTURE" "$OLDER" || { fail "WT24: required older script fixture is missing"; exit 1; }
older() { bash "$OLDER" "$@" 2>"$WORK/older.err"; }
bucket; v1row 1 dispatch - > "$REC"; mkdoc "$D"
o="$(older current "$D")"; rc=$?
eq "WT24 control: older v1 reader succeeds" "$rc|$o" "0|$(legacy "$ROOT20" 1)"
o="$(older current "$HEALED_D")"; rc=$?
eq "WT24b: older reader keeps the legacy generation" "$rc|$o" "0|$HEALED_LEGACY"
eq "WT24b: older gen never reads none" "$(older gen "$HEALED_D")" "current=1 pending=-:- state=ok"
bucket; wt mint "$D" Y-N1 >/dev/null
before="$(cksum "$REC")"
cp "$REC" "$WORK/fenced-record"
for sub in current gen tokens set rotate mint; do
    args=(); case "$sub" in set) args=(1) ;; rotate) args=(--to "$S") ;; mint) args=(Y-N1) ;; esac
    o="$(older "$sub" "$D" ${args[@]+"${args[@]}"})"; rc=$?
    eq "WT24: older $sub fails closed" "$rc" 6
    if [ "$sub" = gen ]; then eq "WT24: older gen says bad" "$o" "current=- pending=-:- state=bad"
    else eq "WT24: older $sub prints no token" "$o" ""; fi
    eq "WT24: older $sub writes nothing" "$(cksum "$REC")" "$before"
    cp "$WORK/fenced-record" "$REC"
done
jq -c 'select(.event=="mint") | .v=2' "$REC" > "$WORK/no-fence"
cp "$WORK/no-fence" "$REC"
older current "$D" >/dev/null; eq "WT24 control: without fence older reads none" "$?" 1

bucket; v1row 1 dispatch - > "$REC"; v1row 1 dispatch - | jq -c '.v=2' >> "$REC"; mkdoc "$D"
before="$(cksum "$REC")"; o="$(wt current "$D")"; rc=$?
eq "WT25: mixed mint versions fail closed without writes" "$rc|$o|$(cksum "$REC")" "6||$before"
for ver in 1 2; do
    v1row 1 dispatch - | jq -c --argjson v "$ver" '.v=$v' > "$REC"
    expected="$(physical 1)"; [ "$ver" != 1 ] || expected="$(legacy "$ROOT20" 1)"
    eq "WT25 control: mint version $ver alone reads" "$(wt current "$D")" "$expected"
done
fence "$(kid_of)" Y-N1 > "$REC"
before="$(cksum "$REC")"; o="$(wt current "$D")"; rc=$?
eq "WT25: orphan confirm fails closed without writes" "$rc|$o|$(cksum "$REC")" "6||$before"

bucket; wt mint "$D" Y-N1 >/dev/null; mkdoc "$D"
o="$(cd "$WORK/nowhere" && unset HANDOVER_DIR && wt current "$D")"; rc=$?
eq "WT26: v2 current needs no git checkout or root" "$rc|$o" "0|$(physical 1)"
o="$(cd "$WORK/nowhere" && unset HANDOVER_DIR && wt gen "$D")"; rc=$?
eq "WT26: v2 gen needs no git checkout or root" "$rc|$o" "0|current=1 pending=-:- state=ok"
v1row 1 dispatch - > "$REC"
(cd "$WORK/nowhere" && unset HANDOVER_DIR && wt current "$D") >/dev/null
eq "WT26: legacy current still requires a root" "$?" 6

bucket; fence "$(kid_of)" Y-N1 > "$REC"
eq "WT27: fence-only mint completes" "$(wt mint "$D" Y-N1)" "$(physical 1)"
eq "WT27: completed mint is two rows" "$(wc -l < "$REC" | tr -d ' ')" 2
before="$(cksum "$REC")"
eq "WT27: completed mint repeats" "$(wt mint "$D" Y-N1)" "$(physical 1)"
eq "WT27: repeat writes nothing" "$(cksum "$REC")" "$before"
o="$(wt mint "$D" other)"; rc=$?
eq "WT27: complete mint rejects another prefix without writes" "$rc|$o|$(cksum "$REC")" "4||$before"
setkey "$K2"; o="$(wt mint "$D" Y-N1)"; rc=$?; setkey "$K1"
eq "WT27: complete mint rejects another key without writes" "$rc|$o|$(cksum "$REC")" "4||$before"
for shape in key prefix doc history; do
    bucket; fk="$(kid_of)"; fp=Y-N1
    case "$shape" in key) fk=00000000 ;; prefix) fp=other ;; esac
    fence "$fk" "$fp" > "$REC"
    case "$shape" in doc) mkdoc "$D" ;; history) fence "$fk" "$fp" >> "$REC" ;; esac
    before="$(cksum "$REC")"; o="$(wt mint "$D" Y-N1)"; rc=$?
    eq "WT27: fence $shape refuses without writes" "$rc|$o|$(cksum "$REC")" "4||$before"
done
bucket
bash "$SUT" mint "$D" Y-N1 > "$WORK/mint1" 2>/dev/null & p1=$!
bash "$SUT" mint "$D" Y-N1 > "$WORK/mint2" 2>/dev/null & p2=$!
wait "$p1"; eq "WT27: concurrent mint one succeeds" "$?" 0
wait "$p2"; eq "WT27: concurrent mint two succeeds" "$?" 0
eq "WT27: concurrent mints give one token" "$(cat "$WORK/mint1")|$(cat "$WORK/mint2")" "$(physical 1)|$(physical 1)"
eq "WT27: concurrent mints write one fence and one mint" "$(jq -sr '[length,([.[]|select(.event=="confirm" and .v==1)]|length),([.[]|select(.event=="mint" and .v==2)]|length)]|@tsv' "$REC")" "$(printf '2\t1\t1')"
bucket; v1row 1 dispatch - > "$REC"; before="$(cksum "$REC")"
for readform in "$ROOT20" unset; do
    eq "WT27b: v1 dispatch repeat under $readform" "$(form "$readform" mint "$D" Y-N1)" "$(legacy "$readform" 1)"
    eq "WT27b: v1 repeat writes nothing" "$(cksum "$REC")" "$before"
done

bucket; v1row 1 dispatch - | sed 's/"v":1,/"v":1.0,/' > "$REC"
eq "WT22d: fixture supplies the decimal spelling" "$(grep -cF '"v":1.0,' "$REC")" 1
eq "WT22d: numeric v1 spelling preserves the legacy token" "$(wt current "$D")" "$(legacy "$ROOT20" 1)"
before="$(cksum "$REC")"
eq "WT22d: numeric v1 spelling permits the existing repeat" "$(wt mint "$D" Y-N1)" "$(legacy "$ROOT20" 1)"
eq "WT22d: numeric v1 repeat writes nothing" "$(cksum "$REC")" "$before"
bucket; wt mint "$D" Y-N1 >/dev/null
sed -e 's/"v":1,/"v":1.0,/' -e 's/"v":2,/"v":2.0,/' "$REC" > "$WORK/numeric-versions"
cp "$WORK/numeric-versions" "$REC"; before="$(cksum "$REC")"
eq "WT27c: fixture supplies both decimal spellings" "$(grep -cE '"v":[12]\.0,' "$REC")" 2
eq "WT27c: numeric fence and mint versions repeat" "$(wt mint "$D" Y-N1)" "$(physical 1)"
eq "WT27c: numeric repeat writes nothing" "$(cksum "$REC")" "$before"

bucket
said="$(env LC_ALL=xx_NONE bash "$SUT" mint "$D" Y-N1 2>"$WORK/err")"; rc=$?
case "$rc $said" in "0 Y-N1-"????????) said=yes ;; *) said="no: $rc $said" ;; esac
eq "with a missing language a mint still gives a token" "$said" yes
eq "a mint never switches the language of bash itself" "$(grep -c 'worker-token.sh: .*setlocale' "$WORK/err")" 0

printf '\n%d failure(s)\n' "$fails"
[ "$fails" -eq 0 ]
