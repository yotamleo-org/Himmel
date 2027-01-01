#!/usr/bin/env bash
# shellcheck disable=SC2015  # `check && ok || bad`: ok() always returns 0, so bad() never runs after a pass
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
. "$HERE/../../lib/flock.sh" || exit 1
. "$HERE/../../lib/portable-timeout.sh" || exit 1
. "$HERE/../../lib/prim.sh" || exit 1
T="$(mktemp -d -t chief-target-test.XXXXXX)" || exit 1
HOLDERS=""
cleanup() { for p in $HOLDERS; do kill "$p" 2>/dev/null; done; rm -rf "$T"; }
trap cleanup EXIT
mkdir -p "$T/repo/scripts/handover" && git init -q "$T/repo" || exit 1
cp -R "$HERE" "$T/repo/scripts/handover/chief-kit" && cp -R "$HERE/../../lib" "$T/repo/scripts/lib" || exit 1
cp "$HERE/../chief-target.sh" "$HERE/../row.sh" "$HERE/../branch-owners.py" "$T/repo/scripts/handover/" || exit 1
CT="$T/repo/scripts/handover/chief-target.sh"
PASS=0; FAIL=0; SKIP=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }
export CP_STATE_DIR="$T/cp" HOME="$T/home" HIMMEL_STATE_DIR="$T/state" HANDOVER_DIR="$T/handovers"
mkdir -p "$HOME" "$HANDOVER_DIR"
F="$CP_STATE_DIR/chief-target.json"
unset HIMMEL_CP_TOKEN_FILE CHIEF_CTL_ROLE_OK
export CHIEF_TARGET_NOW=1000000
printf '#!/bin/sh\ncat "%s/threads.json"\n' "$T" > "$T/tl.sh"
export CHIEF_TARGET_THREAD_LIST="sh $T/tl.sh"
threads() { printf '{"threads":%s,"owned":[]}\n' "$1" > "$T/threads.json"; }
threads '[{"threadId":"thr-a","state":"running"},{"threadId":"thr-b","state":"waiting"},{"threadId":"thr-dead","state":"settled"}]'

run() { if [ "${1:-}" = env ]; then "$@"; else bash "$CT" "$@"; fi >"$T/out" 2>"$T/err"; echo $?; }
expect() { local want="$1" label="$2"; shift 2; local got; got="$(run "$@")"; if [ "$got" = "$want" ]; then ok "$label"; else bad "$label (want $want, got $got: $(cat "$T/err"))"; fi; }
field() { jq -r "$1" "$F" 2>/dev/null; }
hold_lock() { ( exec 9>>"$1.wait.lock"; himmel_flock -n 9 || exit 1; exec sleep 60 ) & HOLD_PID=$!; HOLDERS="$HOLDERS $HOLD_PID"; sleep 0.3; }
release_lock() { kill "$HOLD_PID" 2>/dev/null; wait "$HOLD_PID" 2>/dev/null; sleep 0.1; }
sha() { sha256sum "$1" | cut -d' ' -f1; }

INB1="$T/consoles/c1.md"; INB2="$T/consoles/c2.md"
mkdir -p "$T/consoles"; : > "$INB1"; : > "$INB2"

OLDKIT="$T/repo/scripts/handover/chief-kit"; n=0
for via in "$CT" "$OLDKIT/chief-target.sh"; do
    n=$((n+1)); out="$(CP_STATE_DIR="$T/cp-via$n" bash "$via" register --chief via --nwo acme/app --mode t3 --thread thr-a 2>&1)"; rc=$?
    if [ "$rc" = 0 ] && [ "$(jq -r '.chiefs.via.state' "$T/cp-via$n/chief-target.json" 2>/dev/null)" = active ]; then ok "register through ${via#"$T/repo/"}"; else bad "register through ${via#"$T/repo/"} (rc=$rc: $out)"; fi
done
for via in "$T/repo/scripts/handover/row.sh" "$OLDKIT/row.sh"; do
    n=$((n+1)); out="$(HOME="$T/via-home$n" bash "$via" chief "thr-via$n" 2>&1)"; rc=$?
    if [ "$rc" = 0 ] && [ "$(cat "$T/via-home$n/.himmel/state/line/chief-thread" 2>/dev/null)" = "thr-via$n" ]; then ok "row.sh chief through ${via#"$T/repo/"}"; else bad "row.sh chief through ${via#"$T/repo/"} (rc=$rc: $out)"; fi
done
FWD="$T/fwd/scripts/handover"; mkdir -p "$FWD/chief-kit" && cp "$HERE/chief-target.sh" "$HERE/row.sh" "$FWD/chief-kit/" || exit 1
for name in chief-target row; do
    printf 'printf "reached %s"; printf " [%%s]" "$@"\n' "$name" > "$FWD/$name.sh"
    out="$(cd "$T" && bash "fwd/scripts/handover/chief-kit/$name.sh" pass-on 'a b' 2>&1)"
    [ "$out" = "reached $name [pass-on] [a b]" ] && ok "the old chief-kit/$name.sh hands its words unchanged to scripts/handover/$name.sh" || bad "chief-kit/$name.sh does not forward to scripts/handover/$name.sh: $out"
done

expect 2 "no verb -> 2"
expect 2 "unknown verb -> 2" frob
expect 2 "register without --chief -> 2" register --nwo acme/app --mode t3 --thread thr-a
expect 2 "register mode t3 with --inbox -> 2" register --chief x --nwo acme/app --mode t3 --thread thr-a --inbox "$INB1"
expect 2 "register native with a relative inbox -> 2" register --chief x --nwo acme/app --mode native-waiter --inbox rel.md
expect 2 "bad chief id -> 2" register --chief 'a b' --nwo acme/app --mode t3 --thread thr-a

expect 1 "t3 register for a missing thread refuses" register --chief t1 --nwo acme/app --mode t3 --thread thr-none
[ ! -e "$F" ] && ok "a refused register writes no file" || bad "file written on refusal"
expect 1 "t3 register for a settled thread refuses" register --chief t1 --nwo acme/app --mode t3 --thread thr-dead
printf 'garbage' > "$T/threads.json"
expect 1 "t3 register with an unreadable thread list refuses" register --chief t1 --nwo acme/app --mode t3 --thread thr-a
threads '[{"threadId":"thr-a","state":"running"},{"threadId":"thr-b","state":"waiting"},{"threadId":"thr-dead","state":"settled"}]'

expect 0 "t3 register ok" register --chief t1 --nwo acme/app --mode t3 --thread thr-a --doc /d/t1.md --manifest /d/t1.fleet.json --primary
[ "$(field '.chiefs.t1.state')" = active ] && [ "$(field '.chiefs.t1.epoch')" = 1 ] && [ "$(field '.chiefs.t1.threadId')" = thr-a ] && ok "t3 entry active, epoch 1, threadId stored" || bad "t3 entry shape"
[ "$(field '.chiefs.t1.press')" = chief ] && ok "press=chief while merge-runner.enabled is absent" || bad "press stamp (absent)"
[ "$(field '.chiefs.t1.primary')" = true ] && [ "$(field '.chiefs.t1.manifest')" = /d/t1.fleet.json ] && ok "primary and manifest stored" || bad "primary/manifest"
grep -q 'registered t1 epoch=1 mode=t3 state=active press=chief' "$T/out" && ok "register prints the registered line" || bad "registered line: $(cat "$T/out")"

cp "$F" "$T/before.json"
expect 1 "a new chief with an existing id never rotates it" register --chief t1 --nwo acme/app --mode t3 --thread thr-b
cmp -s "$F" "$T/before.json" && ok "file byte-unchanged after the refused rotation" || bad "file changed"
expect 1 "a second chief on an already-registered thread refuses" register --chief t9 --nwo acme/app --mode t3 --thread thr-a
expect 1 "--primary does not displace another active primary" register --chief t2 --nwo acme/app --mode t3 --thread thr-b --primary
cmp -s "$F" "$T/before.json" && ok "file byte-unchanged after the refused displacement" || bad "file changed (primary)"
: > "$CP_STATE_DIR/merge-runner.enabled"
expect 0 "operator bypass displaces the primary" env CHIEF_CTL_ROLE_OK=1 bash "$CT" register --chief t2 --nwo acme/app --mode t3 --thread thr-b --primary
[ "$(field '.chiefs.t2.press')" = runner ] && ok "press=runner once merge-runner.enabled exists" || bad "press stamp (present): $(field '.chiefs.t2.press')"
[ "$(field '.chiefs.t1.primary')" = false ] && [ "$(field '.chiefs.t2.primary')" = true ] && ok "displaced primary flag moves" || bad "primary move"
rm -f "$CP_STATE_DIR/merge-runner.enabled"

expect 0 "native register ok (no waiter running)" register --chief n1 --nwo acme/app --mode native-waiter --inbox "$INB1" --doc /d/n1.md --manifest /d/n1.fleet.json
TOK1="$(sed -n 's/^token_file=//p' "$T/out")"
[ "$(field '.chiefs.n1.state')" = pending ] && [ "$(field '.chiefs.n1.manifest')" = /d/n1.fleet.json ] && ok "native entry is pending with its manifest" || bad "native entry shape"
[ -f "$TOK1" ] && [ "$(stat -c %a "$TOK1" 2>/dev/null || stat -f %Lp "$TOK1")" = 600 ] && ok "token file minted mode 0600" || bad "token file: $TOK1"
[ "$(field '.chiefs.n1.token_sha256')" = "$(sha "$TOK1")" ] && ok "only the token's sha256 is stored" || bad "token hash"
grep -q "$(cat "$TOK1")" "$F" && bad "the raw token leaked into chief-target.json" || ok "the raw token is not in chief-target.json"
expect 1 "a second chief on the same inbox refuses" register --chief n9 --nwo acme/app --mode native-waiter --inbox "$INB1"

expect 1 "confirm with no token env refuses" confirm --inbox "$INB1"
hold_lock "$INB1"
expect 1 "confirm with no token env refuses even with the lock held" confirm --inbox "$INB1"
printf 'wrong' > "$T/wrong.token"
expect 1 "confirm with a wrong token refuses" env HIMMEL_CP_TOKEN_FILE="$T/wrong.token" bash "$CT" confirm --inbox "$INB1"
[ "$(field '.chiefs.n1.state')" = pending ] && ok "wrong token leaves the entry pending" || bad "state after wrong token"
release_lock
expect 1 "confirm with the right token but an unheld lock refuses" env HIMMEL_CP_TOKEN_FILE="$TOK1" bash "$CT" confirm --inbox "$INB1"
[ "$(field '.chiefs.n1.state')" = pending ] && ok "unheld lock leaves the entry pending" || bad "state after unheld lock"
expect 1 "confirm for an inbox with no entry refuses" env HIMMEL_CP_TOKEN_FILE="$TOK1" bash "$CT" confirm --inbox "$INB2"
hold_lock "$INB1"
expect 0 "confirm with the right token and a held lock activates" env HIMMEL_CP_TOKEN_FILE="$TOK1" bash "$CT" confirm --inbox "$INB1"
[ "$(field '.chiefs.n1.state')" = active ] && ok "entry is active" || bad "state after confirm"
expect 0 "a re-armed waiter's confirm is idempotent" env HIMMEL_CP_TOKEN_FILE="$TOK1" bash "$CT" confirm --inbox "$INB1"
release_lock

: > "$INB2"
expect 0 "register a second native chief" register --chief n2 --nwo acme/app --mode native-waiter --inbox "$INB2" --doc /d/n2.md
TOK2="$(sed -n 's/^token_file=//p' "$T/out")"
cp "$F" "$T/before.json"
expect 1 "succession with the wrong chief's token refuses" register --chief n1b --nwo acme/app --mode native-waiter --inbox "$INB1" --succeed-doc /d/n2.md --succeed-token-file "$TOK1"
expect 1 "succession with no token refuses" register --chief n1b --nwo acme/app --mode native-waiter --inbox "$INB1" --succeed-doc /d/n2.md
expect 1 "succession of an unregistered doc refuses" register --chief n1b --nwo acme/app --mode native-waiter --inbox "$INB1" --succeed-doc /d/none.md --succeed-token-file "$TOK1"
expect 1 "succession of a mode=t3 entry refuses" register --chief n1b --nwo acme/app --mode native-waiter --inbox "$INB1" --succeed-doc /d/t1.md --succeed-token-file "$TOK1"
expect 1 "a valid-token succession refused later (inbox taken) refuses" register --chief n2x --nwo acme/app --mode native-waiter --inbox "$INB1" --succeed-doc /d/n2.md --succeed-token-file "$TOK2"
[ -f "$TOK2" ] && ok "that refusal keeps the predecessor's token file" || bad "predecessor token deleted by a refused succession"
cmp -s "$F" "$T/before.json" && ok "every refused succession leaves the file byte-unchanged" || bad "file changed after refused succession"

expect 0 "succession with the predecessor's own token (argument form)" register --chief n2 --nwo acme/app --mode native-waiter --inbox "$INB2" --doc /d/n2.md --succeed-doc /d/n2.md --succeed-token-file "$TOK2"
TOK2B="$(sed -n 's/^token_file=//p' "$T/out")"
[ "$(field '.chiefs.n2.epoch')" = 2 ] && [ "$(field '.chiefs.n2.state')" = pending ] && ok "rotated to epoch 2, pending again" || bad "rotation shape"
[ "$TOK2B" != "$TOK2" ] && [ ! -e "$TOK2" ] && [ -f "$TOK2B" ] && ok "predecessor token file gone, a new one minted" || bad "token rotation"
[ "$(field '.chiefs.n1.epoch')" = 1 ] && ok "chief n1's entry is untouched by n2's rotation" || bad "n1 touched"
expect 0 "succession through HIMMEL_CP_TOKEN_FILE (the printed-launch form)" env HIMMEL_CP_TOKEN_FILE="$TOK2B" bash "$CT" register --chief n2 --nwo acme/app --mode native-waiter --inbox "$INB2" --doc /d/n2.md --succeed-doc /d/n2.md
[ "$(field '.chiefs.n2.epoch')" = 3 ] && ok "second rotation reaches epoch 3" || bad "epoch 3"
expect 1 "the stale epoch-2 token no longer succeeds" register --chief n2 --nwo acme/app --mode native-waiter --inbox "$INB2" --doc /d/n2.md --succeed-doc /d/n2.md --succeed-token-file "$TOK2B"
expect 0 "operator bypass succeeds without a token" env CHIEF_CTL_ROLE_OK=1 bash "$CT" register --chief n2 --nwo acme/app --mode native-waiter --inbox "$INB2" --doc /d/n2.md --succeed-doc /d/n2.md
[ "$(field '.chiefs.n2.epoch')" = 4 ] && ok "bypass rotation reaches epoch 4" || bad "epoch 4"

threads '[{"threadId":"thr-a","state":"running"},{"threadId":"thr-b","state":"waiting"},{"threadId":"thr-dead","state":"settled"}]'
expect 1 "retire of a t3 entry with a running thread refuses" retire --chief t1
expect 1 "retire of a t3 entry with a waiting thread refuses" retire --chief t2
threads '[{"threadId":"thr-a","state":"settled"},{"threadId":"thr-b","state":"waiting"}]'
cp "$F" "$T/before.json"
printf 'garbage' > "$T/threads.json"
expect 1 "retire with an unreadable thread list refuses" retire --chief t1
cmp -s "$F" "$T/before.json" && ok "unreadable list leaves the file byte-unchanged" || bad "file changed on unreadable list"
threads '[{"threadId":"thr-a","state":"settled"},{"threadId":"thr-b","state":"waiting"}]'
expect 0 "retire of a settled t3 entry removes it" retire --chief t1
grep -q 'retired t1 epoch=1 press=chief reason=settled' "$T/out" && ok "retire prints its one line" || bad "retire line: $(cat "$T/out")"
[ "$(field '.chiefs | has("t1")')" = false ] && ok "t1 is gone" || bad "t1 still present"
threads '[{"threadId":"thr-b","state":"waiting"}]'
expect 1 "retire of an unknown chief refuses" retire --chief t1

NOW=2000000
export CHIEF_TARGET_NOW=$NOW CHIEF_TARGET_RETIRE_STALE_SEC=1800
hold_lock "$INB1"
expect 1 "retire of a native entry whose lock is held refuses" retire --chief n1
release_lock
printf 'hb=%s pid=1 key=- tick=- state=sampling\n' "$((NOW - 60))" > "$INB1.wait"
expect 1 "retire: lock free but waiter heartbeat fresh refuses (R6-m3)" retire --chief n1
[ "$(field '.chiefs | has("n1")')" = true ] && ok "a live native chief between wakes is not dropped" || bad "n1 dropped mid-turn"
printf 'hb=%s pid=1 key=- tick=- state=sampling\n' "$((NOW - 3600))" > "$INB1.wait"
CHIEF_TARGET_NOW=$((NOW)) bash "$CT" register --chief n3 --nwo acme/other --mode native-waiter --inbox "$T/consoles/c3.md" >/dev/null 2>&1
: > "$T/consoles/c3.md.wait.lock"
expect 1 "retire: lock free, stale heartbeat but fresh registration refuses" retire --chief n3
export CHIEF_TARGET_NOW=$((NOW + 3600))
expect 0 "retire: lock free, stale heartbeat and old registration removes" retire --chief n1
grep -q 'reason=lock-free' "$T/out" && ok "retire reports reason=lock-free" || bad "retire reason"
expect 0 "retire: abandoned pending entry (no heartbeat file at all) removes" retire --chief n3

printf 'garbage' > "$F"
expect 1 "an unparsable chief-target.json refuses register" register --chief z --nwo acme/app --mode t3 --thread thr-b
expect 1 "an unparsable chief-target.json refuses retire" retire --chief z

export CP_STATE_DIR="$T/cp-case"
F="$CP_STATE_DIR/chief-target.json"
threads '[{"threadId":"thr-a","state":"running"},{"threadId":"thr-b","state":"waiting"}]'
expect 0 "a mixed-case repo name registers" register --chief k1 --nwo Acme/App --mode t3 --thread thr-a --primary
[ "$(field '.chiefs.k1.nwo')" = "acme/app" ] && ok "the repo name is stored lower-case" || bad "repo name not normalised: $(field '.chiefs.k1.nwo')"
expect 1 "a second primary for the same repo in another case is refused" register --chief k2 --nwo ACME/APP --mode t3 --thread thr-b --primary
expect 0 "a native chief mints a role token of 64 hex characters" register --chief k3 --nwo other/repo --mode native-waiter --inbox "$INB2"
TOKF="$(sed -n 's/^token_file=//p' "$T/out")"
[ -n "$TOKF" ] && grep -Eqx '[0-9a-f]{64}' "$TOKF" && ok "the minted token is exactly 64 hex characters" || bad "token shape wrong: $TOKF"

export CP_STATE_DIR="$T/cp-epoch"
F="$CP_STATE_DIR/chief-target.json"
export CHIEF_TARGET_NOW=1000000
threads '[{"threadId":"thr-a","state":"running"},{"threadId":"thr-b","state":"waiting"}]'
expect 0 "epoch: register r1 on thr-a" register --chief r1 --nwo acme/app --mode t3 --thread thr-a
threads '[{"threadId":"thr-a","state":"settled"},{"threadId":"thr-b","state":"waiting"}]'
expect 0 "epoch: retire the settled r1" retire --chief r1
expect 0 "epoch: the same id registers again on another thread" register --chief r1 --nwo acme/app --mode t3 --thread thr-b
[ "$(field '.chiefs.r1.epoch')" = 2 ] && ok "a retired chief id never reuses its epoch" || bad "epoch reused: $(field '.chiefs.r1.epoch')"
threads '[{"threadId":"thr-a","state":"running"},{"threadId":"thr-b","state":"settled"}]'
expect 0 "epoch: retire r1 again" retire --chief r1
expect 0 "epoch: third registration" register --chief r1 --nwo acme/app --mode t3 --thread thr-a
[ "$(field '.chiefs.r1.epoch')" = 3 ] && ok "the epoch floor survives a second retirement" || bad "epoch floor lost: $(field '.chiefs.r1.epoch')"
expect 0 "epoch: native register of a retired id continues its epoch" register --chief nr --nwo acme/lib --mode native-waiter --inbox "$T/consoles/e1.md"
: > "$T/consoles/e1.md"
export CHIEF_TARGET_NOW=3000000
expect 0 "epoch: retire the abandoned native entry" retire --chief nr
expect 0 "epoch: native re-register of the same id" register --chief nr --nwo acme/lib --mode native-waiter --inbox "$T/consoles/e2.md"
[ "$(field '.chiefs.nr.epoch')" = 2 ] && ok "a native chief id never reuses its epoch either" || bad "native epoch reused: $(field '.chiefs.nr.epoch')"

export CP_STATE_DIR="$T/cp-prim"
F="$CP_STATE_DIR/chief-target.json"
export CHIEF_TARGET_NOW=1000000
threads '[{"threadId":"thr-a","state":"running"},{"threadId":"thr-b","state":"waiting"}]'
INB3="$T/consoles/p3.md"; : > "$INB3"
expect 0 "primary: t3 chief is the active primary" register --chief pa --nwo acme/app --mode t3 --thread thr-a --primary
expect 0 "primary: a pending native primary is registered by the operator" env CHIEF_CTL_ROLE_OK=1 bash "$CT" register --chief pn --nwo acme/app --mode native-waiter --inbox "$INB3" --primary
TOK3="$(sed -n 's/^token_file=//p' "$T/out")"
[ "$(field '.chiefs.pa.primary')" = true ] && [ "$(field '.chiefs.pn.primary')" = false ] && ok "the active primary keeps the flag while the replacement is pending" || bad "primary moved early"
[ "$(field '.chiefs.pn.primary_wanted')" = true ] && ok "the pending entry remembers it wants the primary" || bad "primary_wanted missing"
export CHIEF_TARGET_NOW=3000000
expect 0 "primary: retiring the never-confirmed replacement" retire --chief pn
[ "$(field '.chiefs.pa.primary')" = true ] && ok "retiring a pending primary leaves the old primary in place" || bad "old primary lost"
export CHIEF_TARGET_NOW=1000000
expect 0 "primary: the replacement registers again" env CHIEF_CTL_ROLE_OK=1 bash "$CT" register --chief pn --nwo acme/app --mode native-waiter --inbox "$INB3" --primary
TOK3="$(sed -n 's/^token_file=//p' "$T/out")"
hold_lock "$INB3"
expect 0 "primary: the waiter confirms" env HIMMEL_CP_TOKEN_FILE="$TOK3" bash "$CT" confirm --inbox "$INB3"
release_lock
[ "$(field '.chiefs.pn.primary')" = true ] && [ "$(field '.chiefs.pa.primary')" = false ] && ok "the primary flag moves in the confirming write" || bad "primary did not move on confirm"
[ "$(field '.chiefs.pn.primary_wanted // "gone"')" = gone ] && ok "the pending marker is cleared on confirm" || bad "primary_wanted left behind"

export CP_STATE_DIR="$T/cp-prim2"
F="$CP_STATE_DIR/chief-target.json"
INB4="$T/consoles/p4.md"; : > "$INB4"
expect 0 "primary: a native primary registers while no primary is active" register --chief qn --nwo acme/app --mode native-waiter --inbox "$INB4" --primary
TOK4="$(sed -n 's/^token_file=//p' "$T/out")"
expect 0 "primary: a t3 chief then becomes the active primary" register --chief qt --nwo acme/app --mode t3 --thread thr-a --primary
hold_lock "$INB4"
expect 0 "primary: the native waiter confirms" env HIMMEL_CP_TOKEN_FILE="$TOK4" bash "$CT" confirm --inbox "$INB4"
release_lock
[ "$(field '.chiefs.qt.primary')" = true ] && [ "$(field '.chiefs.qn.primary')" = false ] && ok "a confirm without the operator bypass never displaces a primary that became active meanwhile" || bad "confirm displaced the primary"
[ "$(field '.chiefs.qn.state')" = active ] && [ "$(field '.chiefs.qn.primary_wanted // "gone"')" = gone ] && ok "the replacement is active and its pending marker is cleared" || bad "confirm state"

export CP_STATE_DIR="$T/cp-succ"
F="$CP_STATE_DIR/chief-target.json"
export CHIEF_TARGET_NOW=1000000
INB5="$T/consoles/s5.md"; INB6="$T/consoles/s6.md"; : > "$INB5"; : > "$INB6"
expect 0 "succession: the predecessor registers as primary" register --chief sa --nwo acme/app --mode native-waiter --inbox "$INB5" --doc /d/sa.md --primary
TOKSA="$(sed -n 's/^token_file=//p' "$T/out")"
hold_lock "$INB5"
expect 0 "succession: the predecessor confirms" env HIMMEL_CP_TOKEN_FILE="$TOKSA" bash "$CT" confirm --inbox "$INB5"
release_lock
[ "$(field '.chiefs.sa.primary')" = true ] && [ "$(field '.chiefs.sa.state')" = active ] && ok "succession: the predecessor is the active primary" || bad "predecessor not primary"
expect 0 "succession: a successor with another id and inbox registers as primary" register --chief sb --nwo acme/app --mode native-waiter --inbox "$INB6" --doc /d/sb.md --succeed-doc /d/sa.md --succeed-token-file "$TOKSA" --primary
TOKSB="$(sed -n 's/^token_file=//p' "$T/out")"
[ "$(field '.chiefs.sa.state')" = active ] && [ "$(field '.chiefs.sa.primary')" = true ] && ok "the predecessor stays active and primary until the successor confirms" || bad "predecessor removed at registration"
[ "$(field '[.chiefs[] | select(.primary == true and .state == "active")] | length')" = 1 ] && ok "exactly one active primary while the successor is pending" || bad "primary lapsed or doubled"
[ "$(field '.chiefs.sb.succeeds.id')" = sa ] && [ -f "$TOKSA" ] && ok "the successor records its predecessor and the predecessor's token file stays" || bad "succeeds record or token: $(field '.chiefs.sb.succeeds')"
export CHIEF_TARGET_NOW=3000000
expect 0 "succession: the never-confirmed successor is retired" retire --chief sb
[ "$(field '.chiefs.sa.state')" = active ] && [ "$(field '.chiefs.sa.primary')" = true ] && [ -f "$TOKSA" ] && ok "retiring the pending successor leaves the predecessor intact" || bad "predecessor lost with the successor"
export CHIEF_TARGET_NOW=1000000
expect 0 "succession: the successor registers again" register --chief sb --nwo acme/app --mode native-waiter --inbox "$INB6" --doc /d/sb.md --succeed-doc /d/sa.md --succeed-token-file "$TOKSA" --primary
TOKSB="$(sed -n 's/^token_file=//p' "$T/out")"
hold_lock "$INB6"
expect 0 "succession: the successor confirms" env HIMMEL_CP_TOKEN_FILE="$TOKSB" bash "$CT" confirm --inbox "$INB6"
release_lock
[ "$(field '.chiefs | has("sa")')" = false ] && [ "$(field '.chiefs.sb.primary')" = true ] && [ "$(field '.chiefs.sb.state')" = active ] && ok "confirm removes the predecessor and moves the primary in one write" || bad "confirm did not complete the succession"
[ "$(field '.chiefs.sb.succeeds // "gone"')" = gone ] && [ "$(field '.epochs.sa')" = 1 ] && [ ! -e "$TOKSA" ] && ok "the succession record is cleared, the predecessor epoch is floored and its token file is removed" || bad "succession cleanup"
INB7="$T/consoles/s7.md"; : > "$INB7"
expect 0 "succession: a native predecessor for a mode=t3 successor" register --chief sc --nwo acme/lib --mode native-waiter --inbox "$INB7" --doc /d/sc.md
TOKSC="$(sed -n 's/^token_file=//p' "$T/out")"
expect 0 "succession: a mode=t3 successor, which never confirms, replaces its predecessor at once" register --chief st --nwo acme/lib --mode t3 --thread thr-b --succeed-doc /d/sc.md --succeed-token-file "$TOKSC"
[ "$(field '.chiefs | has("sc")')" = false ] && [ "$(field '.chiefs.st.state')" = active ] && [ "$(field '.chiefs.st.succeeds // "gone"')" = gone ] && ok "the mode=t3 successor is active and no predecessor is left behind" || bad "t3 succession left the predecessor registered"
threads '[{"threadId":"thr-a","state":"running"},{"threadId":"thr-b","state":"waiting"},{"threadId":"thr-c","state":"running"}]'
INB8="$T/consoles/s8.md"; : > "$INB8"
expect 0 "succession: an active primary native predecessor" register --chief sd --nwo acme/cfg --mode native-waiter --inbox "$INB8" --doc /d/sd.md --primary
TOKSD="$(sed -n 's/^token_file=//p' "$T/out")"
hold_lock "$INB8"
expect 0 "succession: the primary predecessor confirms" env HIMMEL_CP_TOKEN_FILE="$TOKSD" bash "$CT" confirm --inbox "$INB8"
release_lock
expect 0 "succession: a mode=t3 successor replaces the active primary" register --chief se --nwo acme/cfg --mode t3 --thread thr-c --primary --succeed-doc /d/sd.md --succeed-token-file "$TOKSD"
[ "$(field '.chiefs | has("sd")')" = false ] && [ "$(field '.chiefs.se.primary')" = true ] && [ "$(field '.epochs.sd')" = 1 ] && [ ! -e "$TOKSD" ] && ok "the predecessor is gone, its epoch is floored, its token file is removed and the successor is primary" || bad "t3 succession over an active primary"
for bad_epoch in '1; echo x' '010'; do
    jq --arg v "$bad_epoch" '.epochs.zz = $v' "$F" > "$T/corrupt.json" || bad "cannot build the corrupt registry"
    cp "$T/corrupt.json" "$F" || bad "cannot install the corrupt registry"
    cp "$F" "$T/before.json" || bad "cannot snapshot the corrupt registry"
    expect 1 "a stored epoch floor of '$bad_epoch' refuses register" register --chief zz --nwo acme/app --mode t3 --thread thr-a
    cmp -s "$F" "$T/before.json" && ok "the refusal leaves the file byte-unchanged" || bad "file changed on a corrupt floor"
done

mkdir -p "$T/co/scripts/handover" && git init -q "$T/co" && git -C "$T/co" remote add origin https://github.com/Acme/App.git || exit 1
cp -R "$HERE/../../lib" "$T/co/scripts/lib" && cp "$CT" "$T/co/scripts/handover/chief-target.sh" || exit 1
printf 'import time\ntime.sleep(300)\n' > "$T/co/scripts/handover/branch-owners.py"
PCT="$T/co/scripts/handover/chief-target.sh"
cat > "$T/rec.sh" <<READER
#!/bin/sh
sleep "\${RECORD_SLEEP:-0}"
cat "$T/record.json"
exit "\${RECORD_RC:-0}"
READER
export CHIEF_TARGET_THREAD_LIST="sh $T/rec.sh" CP_STATE_DIR="$T/cp-pass" CHIEF_TARGET_NOW=1000000
unset CHIEF_TARGET_RECORD_TIMEOUT RECORD_SLEEP RECORD_RC
F="$CP_STATE_DIR/chief-target.json"
mkdir -p "$CP_STATE_DIR"
DOC="$T/next-chief.md"; : > "$DOC"
entry() { printf '{"nwo":"acme/app","mode":"t3","state":"active","doc":"/d/%s.md","manifest":null,"epoch":%s,"registered_at":"x","registered_epoch":1,"press":"chief","primary":%s,"threadId":"%s"}' "$1" "$2" "$3" "$4"; }
seed() { printf '{"v":1,"chiefs":{"old":%s,"older":%s}}\n' "$(entry old 3 true thr-old)" "$(entry older 1 false thr-older)" > "$F"; }
record() {
    printf '{"threads":[{"threadId":"thr-new","state":"running","launchedFrom":"thr-old","parentThreadId":null,"delegated":false,"settled":false,"turnRan":true,"queued":false}],"owned":[]}' \
        | jq -c "${1:-.}" > "$T/record.json"
}
pass_on() { bash "$PCT" pass-on --chief "${1:-new}" --thread "${2:-thr-new}" --doc "${3:-$DOC}" --from "${4:-old}" >"$T/out" 2>"$T/err"; }
primaries() { field '[.chiefs | to_entries[] | select(.value.primary == true and .value.state == "active") | .key] | join(",")'; }
refused() {
    local reason="$1" rc=0; shift
    cp "$F" "$T/before.json"
    pass_on "$@" || rc=$?
    [ "$rc" -eq 1 ] && grep -qF -- "$reason" "$T/err" && cmp -s "$F" "$T/before.json"
}
why() { printf '     (stderr: %s)\n' "$(cat "$T/err")"; }

seed; record
before="$(primaries)"; rc=0; pass_on || rc=$?
if [ "$rc" = 0 ] && [ "$before" = old ] && [ "$(primaries)" = new ] && [ "$(field '.chiefs | has("old")')" = false ] \
    && [ "$(field '.epochs.old')" = 3 ] && [ "$(field '.chiefs.older.threadId')" = thr-older ] \
    && [ "$(field '.chiefs.new | [.threadId, .doc, .state, .mode, .nwo, .epoch] | join(" ")')" = "thr-new $DOC active t3 acme/app 1" ] \
    && [ "$(grep -c . "$T/out")" = 1 ] && grep -q '^passed on old -> new ' "$T/out"; then
    ok "12592 one primary before and after"
else bad "12592 one primary before and after $(why)"; fi

for row in \
    'launched by somebody else|.threads[0].launchedFrom = "thr-other"|was not launched by the thread of the primary chief' \
    'delegated|.threads[0].parentThreadId = "thr-old" | .threads[0].delegated = true|is a delegated or forked thread' \
    'settled|.threads[0].settled = true | .threads[0].state = "settled"|is settled' \
    'unknown|.threads = []|is unknown to T3' \
    'no turn ran|.threads[0].turnRan = false|no turn of thread thr-new was completed or is running' \
    'only queued|.threads[0].turnRan = false | .threads[0].queued = true|only waits in the queue' \
    'latest turn failed|.threads[0].state = "blocked"|failed, is blocked' \
    'a state T3 adds later|.threads[0].state = "unknown"|a state this script does not know'; do
    label="${row%%|*}"; rest="${row#*|}"; reason="${rest##*|}"; filter="${rest%|*}"
    seed; record "$filter"
    if refused "$reason"; then ok "12592 refused: $label"; else bad "12592 refused: $label $(why)"; fi
done
seed; record
if refused "is the primary chief's own" new thr-old; then ok "12592 refused: the caller's own"; else bad "12592 refused: the caller's own $(why)"; fi
all=1
for field_gone in launchedFrom parentThreadId settled turnRan state; do
    seed; record "del(.threads[0].$field_gone)"
    refused "nothing written" || { all=0; echo "     accepted without $field_gone"; }
done
[ "$all" = 1 ] && ok "12592 refused: a field T3 does not show" || bad "12592 refused: a field T3 does not show"

name="12592 an id or a thread already on the list, or no or two primary entries: refused"
all=1; record
seed; refused "is already on the list" older || { all=0; why; }
seed; refused "is already on the list" old || { all=0; why; }
seed; refused "already has an active entry" new thr-older || { all=0; why; }
seed; jq -c '.chiefs.old.primary = false' "$F" > "$T/x.json" && cp "$T/x.json" "$F"; refused "no active primary T3 chief" || { all=0; why; }
seed; jq -c '.chiefs.older.primary = true' "$F" > "$T/x.json" && cp "$T/x.json" "$F"; refused "more than one active primary" || { all=0; why; }
seed; jq -c '.chiefs.older.primary = true | .chiefs.older.mode = "native-waiter"' "$F" > "$T/x.json" && cp "$T/x.json" "$F"; refused "is marked primary beside old" || { all=0; why; }
[ "$all" = 1 ] && ok "$name" || bad "$name"

name="12592 unreadable list, record, lock or document: refused, nothing written"
all=1; record
seed; printf 'garbage' > "$F"; refused "unreadable or unparsable" || { all=0; why; }
seed; RECORD_RC=4 refused "record of thread thr-new cannot be read" || { all=0; why; }
seed; printf 'garbage' > "$T/record.json"; refused "record of thread thr-new cannot be read" || { all=0; why; }
record; seed; rm -f "$CP_STATE_DIR/chief-target.lock"; mkdir "$CP_STATE_DIR/chief-target.lock"
refused "cannot be opened" || { all=0; why; }
rmdir "$CP_STATE_DIR/chief-target.lock"
seed; refused "cannot be read" new thr-new "$T/no-such-doc.md" || { all=0; why; }
seed; CHIEF_TARGET_RECORD_TIMEOUT=1 RECORD_SLEEP=4 refused "T3 did not answer within 1 s" || { all=0; why; }
[ "$all" = 1 ] && ok "$name" || bad "$name"

seed; record; rc=0; RECORD_SLEEP=35 pass_on || rc=$?
if [ "$rc" = 0 ] && [ "$(primaries)" = new ]; then ok "12592 pass-on accepts a record that answers after 35 s"; else bad "12592 pass-on accepts a record that answers after 35 s $(why)"; fi

name="12592 a kill between check and write leaves one primary"
mkdir -p "$T/shim"
cat > "$T/shim/mv" <<'MOVE'
#!/bin/sh
[ "$KILL_AT" = before ] || /bin/mv "$@"
kill -9 0
MOVE
chmod +x "$T/shim/mv"
if command -v setsid >/dev/null 2>&1; then
    all=1
    for at in before after; do
        seed; record
        KILL_AT="$at" PATH="$T/shim:$PATH" setsid -w bash "$PCT" pass-on --chief new --thread thr-new --doc "$DOC" --from old >"$T/out" 2>"$T/err"
        now_primary="$(primaries)"
        case "$at:$now_primary" in before:old|after:new) ;; *) all=0; echo "     killed $at the move: primary is '$now_primary'" ;; esac
    done
    [ "$all" = 1 ] && ok "$name" || bad "$name"
else SKIP=$((SKIP+1)); echo "SKIP $name: this computer has no setsid"; fi

seed; record; rc=0
timeout -k 2 20 bash "$PCT" pass-on --chief new --thread thr-new --doc "$DOC" --from old >"$T/out" 2>"$T/err" || rc=$?
if [ "$rc" = 0 ] && [ "$(grep -c . "$T/out")" = 1 ]; then ok "12592 pass-on ends although the report would hang"; else bad "12592 pass-on ends although the report would hang (rc=$rc) $(why)"; fi

name="14134 the primary chief is replaced while the call waits: refused, nothing written"
seed; record '.threads[0].launchedFrom = "thr-other"'
hold_list() { : > "$T/held"; while [ -e "$T/go" ]; do sleep 0.1; done; }
: > "$T/go"; rc=0
with_lock "$CP_STATE_DIR/chief-target.lock" hold_list & HOLD_PID=$!; HOLDERS="$HOLDERS $HOLD_PID"
while [ ! -e "$T/held" ] && kill -0 "$HOLD_PID" 2>/dev/null; do sleep 0.1; done
pass_on & CALL_PID=$!; HOLDERS="$HOLDERS $CALL_PID"
sleep 2
waiting=1; kill -0 "$CALL_PID" 2>/dev/null || waiting=0
printf '{"v":1,"chiefs":{"other":%s}}\n' "$(entry other 5 true thr-other)" > "$F"; cp "$F" "$T/before.json"
rm -f "$T/go"; wait "$HOLD_PID"; wait "$CALL_PID" || rc=$?
if [ "$waiting" = 1 ] && [ "$rc" = 1 ] && grep -qF "the primary chief is other, not old; nothing written" "$T/err" && cmp -s "$F" "$T/before.json"; then ok "$name"
else bad "$name (waiting=$waiting rc=$rc) $(why)"; fi

record; seed; cp "$F" "$T/before.json"; rc=0
bash "$PCT" pass-on --chief new --thread thr-new --doc "$DOC" >"$T/out" 2>"$T/err" || rc=$?
if [ "$rc" = 2 ] && grep -qF "pass-on needs --from <your own chief id>" "$T/err" && cmp -s "$F" "$T/before.json"; then ok "14134 refused: no --from"; else bad "14134 refused: no --from (rc=$rc) $(why)"; fi
seed
if refused "the primary chief is old, not older; nothing written" new thr-new "$DOC" older; then ok "14134 refused: --from names another chief"; else bad "14134 refused: --from names another chief $(why)"; fi

SPACED="$T/a checkout"
mkdir -p "$SPACED/scripts/handover" "$SPACED/scripts/t3" && git init -q "$SPACED" && git -C "$SPACED" remote add origin https://github.com/acme/app.git || exit 1
cp -R "$T/co/scripts/lib" "$SPACED/scripts/lib" && cp "$PCT" "$SPACED/scripts/handover/" && cp "$T/rec.sh" "$SPACED/scripts/t3/thread-list.sh" || exit 1
spaced() { env -u CHIEF_TARGET_THREAD_LIST bash "$SPACED/scripts/handover/chief-target.sh" "$@" >"$T/out" 2>"$T/err"; }
seed; record; rc=0
spaced pass-on --chief new --thread thr-new --doc "$DOC" --from old || rc=$?
if [ "$rc" = 0 ] && [ "$(primaries)" = new ]; then ok "14134 pass-on from a checkout whose path holds a space"; else bad "14134 pass-on from a checkout whose path holds a space (rc=$rc) $(why)"; fi
seed; rc=0
spaced register --chief lib --nwo acme/lib --mode t3 --thread thr-new || rc=$?
if [ "$rc" = 0 ] && [ "$(field '.chiefs.lib.state')" = active ]; then ok "14134 register from a checkout whose path holds a space"; else bad "14134 register from a checkout whose path holds a space (rc=$rc) $(why)"; fi

name="14134 a lookup that hangs ends without a timeout command, and register goes through"
BOUND="$(command -v timeout)"
mkdir "$T/bare" || exit 1
IFS=: read -r -a dirs <<< "$PATH"
for dir in "${dirs[@]}"; do
    case "$dir" in */lib/shims) ;; /*) [ ! -d "$dir" ] || ln -s "$dir"/* "$T/bare/" 2>/dev/null ;; esac
done
rm -f "$T/bare/timeout" "$T/bare/gtimeout"
seed; record; cp "$F" "$T/before.json"; rc=0
CHIEF_TARGET_RECORD_TIMEOUT=2 RECORD_SLEEP=60 "$BOUND" -k 2 30 env PATH="$T/bare" bash "$PCT" pass-on --chief new --thread thr-new --doc "$DOC" --from old >"$T/out" 2>"$T/err" || rc=$?
said="$(cat "$T/err")"; same=0; cmp -s "$F" "$T/before.json" && same=1; reg=0
"$BOUND" -k 2 30 env PATH="$T/bare" bash "$PCT" register --chief lib --nwo acme/lib --mode t3 --thread thr-new >"$T/out" 2>"$T/err" || reg=$?
if [ "$rc" = 1 ] && [ "$same" = 1 ] && [ "$reg" = 0 ] && case "$said" in *"T3 did not answer within 2 s"*) true ;; *) false ;; esac; then ok "$name"
else bad "$name (rc=$rc same=$same register=$reg: $said)"; fi

mkdir -p "$T/co/scripts/t3" && cp "$HERE/../../t3/thread-list.sh" "$T/co/scripts/t3/" || exit 1
for run in cancelled rolled_back; do
    mkdir -p "$T/t3-$run" && python3 -I - "$T/t3-$run/statev2.sqlite" "$run" <<'PY' || exit 1
import json, sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, deleted_at TEXT, archived_at TEXT, payload_json TEXT, project_id TEXT)")
c.execute("CREATE TABLE orchestration_v2_projection_runs (thread_id TEXT, ordinal INTEGER, status TEXT, payload_json TEXT)")
c.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('thr-new', NULL, NULL, ?, 'p1')",
          (json.dumps({"settledOverride": None, "launchedFrom": {"threadId": "thr-old"}, "lineage": {"parentThreadId": None}}),))
c.execute("INSERT INTO orchestration_v2_projection_runs VALUES ('thr-new', 1, ?, ?)", (sys.argv[2], json.dumps({"startedAt": "x"})))
c.commit()
PY
    seed
    if T3_USERDATA="$T/t3-$run" CHIEF_TARGET_THREAD_LIST="" refused "no turn of thread thr-new was completed or is running" && [ "$(primaries)" = old ]; then
        ok "14134 refused: the successor's only turn was $run"
    else bad "14134 refused: the successor's only turn was $run $(why)"; fi
done

export CHIEF_TARGET_THREAD_LIST="sh $T/rec.sh" CP_STATE_DIR="$T/cp-pass"
seed; record '.threads[0] += {launchedFrom: null, createdBy: "user", creationSource: "web", projectId: "p1"} | .threads += [{threadId: "thr-old", projectId: "p2"}]'
if refused "is not shown to be in the project of the primary chief"; then ok "11708 refused: a thread the operator opened in another project"; else bad "11708 refused: a thread the operator opened in another project $(why)"; fi
seed; record '.threads[0] += {launchedFrom: null, createdBy: "user", creationSource: "web", projectId: "p1"} | .threads += [{threadId: "thr-old", projectId: "p1"}]'; rc=0; pass_on || rc=$?
if [ "$rc" = 0 ] && [ "$(primaries)" = new ]; then ok "13299 pass-on to a thread the operator opened"; else bad "13299 pass-on to a thread the operator opened (rc=$rc) $(why)"; fi
for by in '{createdBy: "agent", creationSource: "web"}' '{createdBy: "user", creationSource: "mcp"}' '{}'; do
    seed; record ".threads[0] += ({launchedFrom: null} + $by)"
    if refused "T3 does not show that the operator opened it"; then ok "13299 refused: $by"; else bad "13299 refused: $by $(why)"; fi
done

H="$T/home"; mkdir -p "$H/.himmel/state/cp" "$H/shim" "$H/.t3/userdata"
printf '#!/bin/sh\ncase "$*" in *pw_dir*) echo "%s" ;; *) exec "%s" "$@" ;; esac\n' "$H" "$(command -v python3)" > "$H/shim/python3"
printf '#!/bin/sh\necho "$*" >> "%s/bun.calls"\n' "$H" > "$H/shim/bun"
chmod +x "$H/shim/python3" "$H/shim/bun"
export CP_STATE_DIR="$H/.himmel/state/cp"; F="$CP_STATE_DIR/chief-target.json"
seed; record; cp "$F" "$T/before.json"; rc=0
PATH="$H/shim:$PATH" bash "$PCT" pass-on --chief new --thread thr-new --doc "$DOC" --from old >"$T/out" 2>"$T/err" || rc=$?
if [ "$rc" = 1 ] && cmp -s "$F" "$T/before.json"; then ok "13299 the station's list ignores a stand-in thread list"; else bad "13299 the station's list ignores a stand-in thread list (rc=$rc) $(why)"; fi

cp "$HERE/../row.sh" "$HERE/../thread-doc.sh" "$(dirname "$PCT")/" || exit 1
python3 -I - "$H/.t3/userdata/statev2.sqlite" <<'PY' || exit 1
import json, sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, deleted_at TEXT, archived_at TEXT, payload_json TEXT, project_id TEXT)")
c.execute("CREATE TABLE orchestration_v2_projection_runs (thread_id TEXT, ordinal INTEGER, status TEXT, payload_json TEXT)")
c.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('thr-new', NULL, NULL, ?, 'p1')",
          (json.dumps({"settledOverride": None, "createdBy": "user", "creationSource": "web", "lineage": {"parentThreadId": None}}),))
c.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('thr-old', NULL, NULL, '{}', 'p1')")
c.execute("INSERT INTO orchestration_v2_projection_runs VALUES ('thr-new', 1, 'running', ?)", (json.dumps({"startedAt": "x"}),))
c.commit()
PY
seed; rc=0
PATH="$H/shim:$PATH" HOME="$H" bash "$PCT" pass-on --chief new --thread thr-new --doc "$DOC" --from old >"$T/out" 2>"$T/err" || rc=$?
if [ "$rc" = 0 ] && [ "$(primaries)" = new ] && [ "$(cat "$H/.himmel/state/line/chief-thread" 2>/dev/null)" = thr-new ] \
    && grep -q 't3-register new thr-new$' "$H/bun.calls" && grep -q 't3-register thr-new thr-new$' "$H/bun.calls" \
    && grep -q 'live-chief.ts hand-over thr-new thr-old$' "$H/bun.calls" \
    && grep -q 't3-unregister old$' "$H/bun.calls" && grep -q 't3-unregister thr-old$' "$H/bun.calls"; then
    ok "13299 a pass-on moves the line wake and the Telegram names"
else bad "13299 a pass-on moves the line wake and the Telegram names (rc=$rc) $(why)"; fi
RECORDS="$H/.himmel/state/thread-docs"
if [ "$(cat "$RECORDS/thr-new" 2>/dev/null)" = "$DOC" ]; then ok "13305 a pass-on puts the new chief's document on record"
else bad "13305 a pass-on puts the new chief's document on record $(why)"; fi

reg_home() { rc=0; PATH="$H/shim:$PATH" HOME="$H" CHIEF_TARGET_THREAD_LIST="sh $T/tl.sh" bash "$PCT" register --chief "$1" --nwo acme/other --mode t3 --thread "$2" "${@:3}" >"$T/out" 2>"$T/err" || rc=$?; }
threads '[{"threadId":"thr-r1","state":"running"},{"threadId":"thr-r2","state":"running"},{"threadId":"thr-r3","state":"running"}]'
reg_home r1 thr-r1 --doc "$DOC"
if [ "$rc" = 0 ] && [ "$(cat "$RECORDS/thr-r1" 2>/dev/null)" = "$DOC" ]; then ok "13305 a register puts the chief's document on record"
else bad "13305 a register puts the chief's document on record (rc=$rc) $(why)"; fi
reg_home r2 thr-r2
if [ "$rc" = 0 ] && [ ! -e "$RECORDS/thr-r2" ] && ! grep -q thread-doc "$T/err"; then ok "13305 control: a register without a document records nothing and says nothing"
else bad "13305 control: a register without a document records nothing and says nothing (rc=$rc) $(why)"; fi
reg_home r3 thr-r3 --doc "$T/none.md"
if [ "$rc" = 0 ] && [ "$(field '.chiefs.r3.state')" = active ] && [ ! -e "$RECORDS/thr-r3" ] && grep -q "is told its old document or none; run: bash .*/thread-doc.sh set --thread thr-r3 --doc " "$T/err"; then
    ok "13305 a document that cannot be read: registered, with a warning that names the command"
else bad "13305 a document that cannot be read: registered, with a warning that names the command (rc=$rc) $(why)"; fi

KITLESS="$T/kitless"
mkdir -p "$KITLESS/scripts/handover" "$T/cp-kitless" "$T/state-kitless" "$T/handovers-kitless" || exit 1
git init -q "$KITLESS" && git -C "$KITLESS" remote add origin https://github.com/acme/app.git \
    && git -C "$KITLESS" -c user.name=t -c user.email=t@e commit -q --allow-empty -m init || exit 1
KITLESS="$(cd "$KITLESS" && pwd -P)"
cp -R "$HERE/../../lib" "$KITLESS/scripts/lib" \
    && cp "$HERE/../chief-target.sh" "$HERE/../row.sh" "$HERE/../branch-owners.py" "$KITLESS/scripts/handover/" || exit 1
python3 -I - "$KITLESS" "$T/state-kitless" <<'PY' || exit 1
import hashlib, json, os, subprocess, sys, time
repo, state = sys.argv[1], sys.argv[2]
common = os.path.realpath(subprocess.check_output(['git', '-C', repo, 'rev-parse', '--path-format=absolute', '--git-common-dir'], text=True).strip())
key = hashlib.sha256(common.encode()).hexdigest()[:12]
path = os.path.join(state, 'branch-list', key + '.json')
os.makedirs(os.path.dirname(path), exist_ok=True)
now = int(time.time())
with open(path, 'w') as f:
    json.dump({'at': now, 'complete': True, 'rows': [['DEMO-1', 'feat/demo-1-unowned', '1111111', now, 'no', False]]}, f)
PY
KDOC="$T/kitless-chief.md"; KDOC2="$T/kitless-chief2.md"; : > "$KDOC"; : > "$KDOC2"
threads '[{"threadId":"thr-kl1","state":"running"},{"threadId":"thr-kl2","state":"running"}]'
rc=0
CP_STATE_DIR="$T/cp-kitless" HIMMEL_STATE_DIR="$T/state-kitless" HANDOVER_DIR="$T/handovers-kitless" \
    CHIEF_TARGET_THREAD_LIST="sh $T/tl.sh" \
    bash "$KITLESS/scripts/handover/chief-target.sh" register --chief kl1 --nwo acme/app --mode t3 --thread thr-kl1 --doc "$KDOC" --primary >"$T/out" 2>"$T/err" || rc=$?
if [ ! -e "$KITLESS/scripts/handover/chief-kit" ] && [ "$rc" = 0 ] \
    && grep -q '^registered kl1 epoch=1 mode=t3 state=active ' "$T/out" \
    && grep -q '^  - feat/demo-1-unowned$' "$T/out" \
    && [ -f "${KDOC%.md}-BRANCHES.tsv" ] && grep -q 'feat/demo-1-unowned' "${KDOC%.md}-BRANCHES.tsv" \
    && [ ! -s "$T/err" ]; then
    ok "14606 register runs sibling branch-owners.py report when chief-kit/ is absent"
else bad "14606 register runs sibling branch-owners.py report when chief-kit/ is absent (rc=$rc out=$(cat "$T/out")) $(why)"; fi

printf '{"threads":[{"threadId":"thr-kl2","state":"running","launchedFrom":"thr-kl1","parentThreadId":null,"delegated":false,"settled":false,"turnRan":true,"queued":false}],"owned":[]}\n' > "$T/record.json"
want_bo="$(printf '%q' "$KITLESS/scripts/handover/branch-owners.py")"
rc=0
CP_STATE_DIR="$T/cp-kitless" HIMMEL_STATE_DIR="$T/state-kitless" HANDOVER_DIR="$T/handovers-kitless" \
    CHIEF_TARGET_THREAD_LIST="sh $T/rec.sh" \
    bash "$KITLESS/scripts/handover/chief-target.sh" pass-on --chief kl2 --thread thr-kl2 --doc "$KDOC2" --from kl1 >"$T/out" 2>"$T/err" || rc=$?
if [ ! -e "$KITLESS/scripts/handover/chief-kit" ] && [ "$rc" = 0 ] \
    && [ "$(jq -r '.chiefs.kl2.primary' "$T/cp-kitless/chief-target.json" 2>/dev/null)" = true ] \
    && grep -qF "python3 $want_bo report " "$T/out" \
    && ! grep -qF "chief-kit" "$T/out" \
    && [ ! -s "$T/err" ]; then
    ok "14606 pass-on prints sibling branch-owners.py command when chief-kit/ is absent"
else bad "14606 pass-on prints sibling branch-owners.py command when chief-kit/ is absent (rc=$rc out=$(cat "$T/out")) $(why)"; fi

rm -f "$KITLESS/scripts/handover/branch-owners.py"
rc=0
CP_STATE_DIR="$T/cp-kitless" HIMMEL_STATE_DIR="$T/state-kitless" HANDOVER_DIR="$T/handovers-kitless" \
    CHIEF_TARGET_THREAD_LIST="sh $T/tl.sh" \
    bash "$KITLESS/scripts/handover/chief-target.sh" register --chief kl3 --nwo acme/app --mode t3 --thread thr-kl1 >"$T/out" 2>"$T/err" || rc=$?
if [ ! -e "$KITLESS/scripts/handover/chief-kit" ] && [ "$rc" = 0 ] \
    && grep -qF "chief-target: warning: the list of local branches could not be made: python3 $KITLESS/scripts/handover/branch-owners.py " "$T/err" \
    && ! grep -qF "chief-kit" "$T/err"; then
    ok "14606 register warning names sibling branch-owners.py when report fails"
else bad "14606 register warning names sibling branch-owners.py when report fails (rc=$rc) $(why)"; fi

echo "pass=$PASS fail=$FAIL skip=$SKIP"
[ "$FAIL" -eq 0 ]
