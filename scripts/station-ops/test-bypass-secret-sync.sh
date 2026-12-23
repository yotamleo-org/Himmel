#!/usr/bin/env bash
set -uo pipefail
unset HIMMEL_WORKER_SESSION_TABS HIMMEL_SECRETS_KEYRING CREDENTIALS_DIRECTORY KSTUB_DROP_STORE

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OPERATOR=4242
PASS=0
FAIL=0
pass() { printf '  PASS  %s\n' "$1"; PASS=$((PASS+1)); }
fail() { printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        got: %s\n' "$2"; FAIL=$((FAIL+1)); }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "$3"; fi; }
assert_contains() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1" "$3" ;; esac; }

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

TMP="$(mktemp -d -t bypass-secret-sync-test.XXXXXX)" || { echo "FAIL: mktemp"; exit 1; }
TMP="$(CDPATH='' cd -- "$TMP" && pwd -P)"
tmp=$TMP
RUNS="$(env -u TMPDIR -u TEMP -u TMP python3 -I -c 'import tempfile; print(tempfile.mkdtemp(prefix="bypass-secret-sync-run."))')" || { echo "FAIL: mktemp"; rm -rf "$TMP"; exit 1; }
DPID=""
cleanup() { [ -n "$DPID" ] && kill "$DPID" 2>/dev/null; rm -rf "$TMP" "$RUNS"; }
trap cleanup EXIT

NAME=FIXTURE_SYNC_KEY
STALE=fixture_stale_val
ROTATED=fixture_rotated_val
FHOME="$TMP/home"
mkdir -p "$FHOME"

if [ "$(uname -s)" = Darwin ]; then
    KBIN="$TMP/kbin"; mkdir -p "$KBIN" "$FHOME/Library/Keychains"
    : > "$FHOME/Library/Keychains/login.keychain-db"
    export KSTUB_STORE="$TMP/keyring.tsv" KSTUB_LOG="$TMP/keyring.log"
    : > "$KSTUB_STORE"; : > "$KSTUB_LOG"
    cat > "$KBIN/security" <<'STUB'
#!/usr/bin/env bash
printf 'security %s\n' "$*" >> "$KSTUB_LOG"
verb=${1:-}
case $verb in
    show-keychain-info) exit 0 ;;
    find-generic-password)
        svc="" acct="" want=""
        shift
        while [ $# -gt 0 ]; do
            case $1 in -s) svc=$2; shift ;; -a) acct=$2; shift ;; -w) want=1 ;; esac
            shift
        done
        while IFS=$'\t' read -r s a v; do
            [ "$s" = "$svc" ] && [ "$a" = "$acct" ] || continue
            [ -z "$want" ] || printf '%s\n' "$v"
            exit 0
        done < "$KSTUB_STORE"
        exit 44 ;;
    -i)
        IFS= read -r line
        [ -z "${KSTUB_DROP_STORE:-}" ] || exit 0
        svc=$(printf '%s' "$line" | sed -n 's/.* -s "\([^"]*\)".*/\1/p')
        acct=$(printf '%s' "$line" | sed -n 's/.* -a "\([^"]*\)".*/\1/p')
        hex=$(printf '%s' "$line" | sed -n 's/.* -X \([0-9a-f]*\) .*/\1/p')
        val=$(printf '%b' "$(printf '%s' "$hex" | sed 's/../\\x&/g')")
        grep -v "^$svc	$acct	" "$KSTUB_STORE" > "$KSTUB_STORE.new" || true
        printf '%s\t%s\t%s\n' "$svc" "$acct" "$val" >> "$KSTUB_STORE.new"
        mv "$KSTUB_STORE.new" "$KSTUB_STORE"
        exit 0 ;;
esac
exit 1
STUB
    chmod +x "$KBIN/security"
    export PATH="$KBIN:$PATH"
else
    # shellcheck source=scripts/lib/fixtures/keyring-stub.sh
    . "$REPO_ROOT/scripts/lib/fixtures/keyring-stub.sh"
fi

cat > "$tmp/send" <<'STUB'
#!/usr/bin/env bash
printf '%s|%s\n' "$2" "${1%%$'\n'*}" >> "$BYPASSD_TEST_DIR/kinds"
printf '%s\n' "$1" >> "$BYPASSD_TEST_DIR/sent"
STUB
chmod +x "$tmp/send"
UNTIL="$(date -u -d '+3 days' +%F 2>/dev/null || date -u -v+3d +%F)"

g() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@"; }
DAEMON_REL=scripts/station-ops/bypass-launchd.sh
FIX="$TMP/fixture"
mkdir -p "$FIX/scripts/station-ops" "$FIX/scripts/himmelctl/lib" "$FIX/scripts/lanes"
cp "$REPO_ROOT/scripts/lanes/routing-table.json" "$FIX/scripts/lanes/routing-table.json"
cp -R "$REPO_ROOT/scripts/lib" "$FIX/scripts/lib"
ln -s "$REPO_ROOT/scripts/handover" "$FIX/scripts/handover"
cp "$REPO_ROOT/$DAEMON_REL" "$FIX/$DAEMON_REL"
cp "$REPO_ROOT/scripts/himmelctl/lib/bypass-flags.json" "$FIX/scripts/himmelctl/lib/bypass-flags.json"
cp "$REPO_ROOT/scripts/station-ops/bypass-flag-tiers.tsv" "$FIX/scripts/station-ops/bypass-flag-tiers.tsv"
g -C "$FIX" init -q && g -C "$FIX" add -A && g -C "$FIX" commit -q -m seed
SUT="$FIX/$DAEMON_REL"

setup() {
    D="$TMP/$1"; B="$D/bucket"; Q="$B/bypass-queue"
    mkdir -p "$Q" "$D/bridge" "$RUNS/$1"
    ln -s "$RUNS/$1" "$D/run"
    printf '{"allowFrom": ["%s"]}\n' "$OPERATOR" > "$D/access.json"
    : > "$D/bridge/inbound.jsonl"
    printf '%s=%s\nOTHER_FIXTURE_KEY=fixture_other_val\n' "$NAME" "$ROTATED" > "$FIX/.env"
}
TRACE=() TRACE_FLAG=()
start() {
    env -u CLAUDECODE ${TRACE[@]+"${TRACE[@]}"} BYPASSD_TEST_DIR="$D" BYPASSD_SEND="$tmp/send" BYPASSD_POLL=0.1 BYPASSD_SETTLE=0.5 \
        HOME="$FHOME" BRIDGE_ROOT="$D/bridge" TELEGRAM_ACCESS_PATH="$D/access.json" XDG_RUNTIME_DIR="$D/run" \
        bash ${TRACE_FLAG[@]+"${TRACE_FLAG[@]}"} "$SUT" --bucket "$B" --until "$UNTIL" > "$D/daemon.out" 2>&1 &
    DPID=$!
}
stop() { touch "$Q/stop"; wait "$DPID" 2>/dev/null; DPID=""; }
wait_for() { local _; for _ in $(seq 100); do grep -qF -- "$2" "$1" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
reply() { printf '{"from": %s, "chat_id": %s, "text": "%s", "forwarded": false}\n' "$1" "$2" "$3" >> "$D/bridge/inbound.jsonl"; }
HS() { env -u CLAUDECODE HOME="$FHOME" "$REPO_ROOT/scripts/lib/himmel-secrets" "$@"; }
kr_seed() { printf '%s' "$2" | HS put --stdin "$1" >/dev/null 2>&1; }
kr_is() { printf '%s\n' "$2" | HS same-value "$1" >/dev/null 2>&1; echo $?; }
layer() { HS status --root "$FIX" "$1" 2>/dev/null | sed -n "s/^$1: //p"; }
ask_code() { sed -n 's/^go \([A-Z2-9]\{6\}\) → sync .*$/\1/p' "$D/sent" 2>/dev/null | tail -n 1; }
req() { printf 'kind=secret-sync\nname=%s\nchief=HIMMEL-nextleg-chief\nrecommend=go\n' "$1" > "$Q/$2.req"; }
leaks() {
    local f hits=0
    for f in "$D/daemon.out" "$Q/daemon.log" "$D/sent" "$D/kinds" "$KSTUB_LOG"; do
        [ "$f" != "$D/kinds" ] || [ -f "$f" ] || continue
        grep -qF -e "$ROTATED" -e "$STALE" "$f"
        [ $? -eq 1 ] || hits=$((hits + 1))
    done
    echo "$hits"
}

echo "== secret-sync with a go code"
setup go
kr_seed "$NAME" "$STALE"
assert_eq "G0 before: the stale keyring copy serves the key" "keyring" "$(layer "$NAME")"
assert_eq "G0 before: the keyring does not match the rotated .env" "1" "$(kr_is "$NAME" "$ROTATED")"
start
req "$NAME" s1
wait_for "$D/sent" " → sync " || fail "G1 the ask was sent" "$(cat "$D/sent" 2>/dev/null)"
code=$(ask_code)
assert_eq "G1 the ask names the key and no value" "go $code → sync $NAME from .env into the keyring · no $code → refuse" "$(head -n 1 "$D/sent")"
assert_eq "G1 nothing is stored before the go" "1" "$(kr_is "$NAME" "$ROTATED")"
reply "$OPERATOR" "$OPERATOR" "go $code"
wait_for "$D/sent" "stored $NAME" || fail "G2 the reply says stored" "$(cat "$D/sent" 2>/dev/null)"
stop
assert_contains "G2 the reply is names only" "bypass secret-sync s1: stored $NAME" "$(cat "$D/sent")"
assert_eq "G2 after: the keyring matches the rotated .env" "0" "$(kr_is "$NAME" "$ROTATED")"
assert_eq "G2 after: the keyring still serves the key" "keyring" "$(layer "$NAME")"
assert_eq "G2 the request is done" "yes" "$([ -f "$Q/s1.req.done" ] && echo yes || echo no)"
assert_eq "G3 no stdout, stderr, log, message or argv holds a value" "0" "$(leaks)"
assert_eq "G3 the other .env key was not stored" "1" "$(kr_is OTHER_FIXTURE_KEY fixture_other_val)"

echo "== no go code"
setup nogo
kr_seed "$NAME" "$STALE"
start
req "$NAME" s2
wait_for "$D/sent" " → sync " || fail "N1 the ask was sent" "$(cat "$D/sent" 2>/dev/null)"
code=$(ask_code)
reply "$OPERATOR" "$OPERATOR" "go AAAAAA"
reply 999 999 "go $code"
sleep 1
assert_eq "N1 a wrong code or a stranger's go stores nothing" "0" "$(kr_is "$NAME" "$STALE")"
reply "$OPERATOR" "$OPERATOR" "no $code"
wait_for "$Q/daemon.log" "no s2" || fail "N2 the refusal is logged" "$(cat "$Q/daemon.log" 2>/dev/null)"
stop
assert_eq "N2 refused: the keyring keeps the stale copy" "0" "$(kr_is "$NAME" "$STALE")"
assert_contains "N2 the reply says held" "held $NAME" "$(cat "$D/sent")"
assert_eq "N2 no value in any output" "0" "$(leaks)"

echo "== a write that cannot be verified"
setup unverified
kr_seed "$NAME" "$STALE"
export KSTUB_DROP_STORE=1
start
unset KSTUB_DROP_STORE
req "$NAME" s3
wait_for "$D/sent" " → sync " || fail "V1 the ask was sent" "$(cat "$D/sent" 2>/dev/null)"
code=$(ask_code)
reply "$OPERATOR" "$OPERATOR" "go $code"
wait_for "$D/sent" "held $NAME" || fail "V2 the reply says held" "$(cat "$D/sent" 2>/dev/null)"
stop
assert_contains "V2 the reply claims neither stored nor not stored" "bypass secret-sync s3: held $NAME (storage not confirmed, rc 6); check himmel-secrets status $NAME from your shell." "$(cat "$D/sent")"
assert_eq "V2 no value in any output" "0" "$(leaks)"

echo "== the key leaves the .env between the ask and the go"
setup gone
kr_seed "$NAME" "$STALE"
start
req "$NAME" s4
wait_for "$D/sent" " → sync " || fail "R1 the ask was sent" "$(cat "$D/sent" 2>/dev/null)"
code=$(ask_code)
: > "$FIX/.env"
reply "$OPERATOR" "$OPERATOR" "go $code"
wait_for "$D/sent" "held $NAME" || fail "R2 the reply says held" "$(cat "$D/sent" 2>/dev/null)"
stop
assert_contains "R2 the reply names the real reason" "secret-sync: $NAME has no value in the .env" "$(cat "$D/sent")"
assert_eq "R2 the keyring is unchanged" "0" "$(kr_is "$NAME" "$STALE")"
assert_eq "R2 no value in any output" "0" "$(leaks)"

echo "== a .env the daemon does not serve"
for kind in symlink tracked; do
    setup "$kind"
    kr_seed "$NAME" "$STALE"
    if [ "$kind" = symlink ]; then
        mv "$FIX/.env" "$D/real.env"; ln -s "$D/real.env" "$FIX/.env"
        assert_eq "S symlink: the fixture .env is a link" "yes" "$([ -L "$FIX/.env" ] && [ -f "$FIX/.env" ] && echo yes || echo no)"
    else
        g -C "$FIX" add -f .env && g -C "$FIX" commit -q -m tracked
    fi
    start
    req "$NAME" s5
    for _ in $(seq 100); do [ -f "$Q/s5.req.refused" ] && break; sleep 0.1; done
    stop
    assert_eq "S $kind: refused" "yes" "$([ -f "$Q/s5.req.refused" ] && echo yes || echo no)"
    assert_eq "S $kind: no ask was sent" "0" "$(grep -c ' → sync ' "$D/sent" 2>/dev/null || true)"
    assert_eq "S $kind: the keyring is unchanged" "0" "$(kr_is "$NAME" "$STALE")"
    [ "$kind" = symlink ] || g -C "$FIX" rm -q --cached .env
    rm -f "$FIX/.env"
done

echo "== a git that cannot say whether the .env is tracked"
setup gitfail
kr_seed "$NAME" "$STALE"
mkdir -p "$D/shim"
printf '#!/bin/sh\ncase " $* " in *" ls-files --error-unmatch "*) exit 128 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" > "$D/shim/git"
chmod +x "$D/shim/git"
TRACE=("PATH=$D/shim:$PATH")
start
req "$NAME" g1
for _ in $(seq 100); do [ -f "$Q/g1.req.refused" ] && break; grep -q ' → sync ' "$D/sent" 2>/dev/null && break; sleep 0.1; done
stop
TRACE=()
assert_eq "G refused" "yes" "$([ -f "$Q/g1.req.refused" ] && echo yes || echo no)"
assert_eq "G no ask was sent" "0" "$(grep -c ' → sync ' "$D/sent" 2>/dev/null || true)"
assert_eq "G the keyring is unchanged" "0" "$(kr_is "$NAME" "$STALE")"

echo "== a .env swapped between its check and its read"
for kind in link file; do
    setup "swap-$kind"
    kr_seed "$NAME" "$STALE"
    mkdir -p "$D/shim"
    printf '%s=%s\n' "$NAME" fixture_swapped_val > "$D/other"
    if [ "$kind" = link ]; then swap="ln -sfn '$D/other' '$FIX/.env'"; else swap="mv -f '$D/other' '$FIX/.env'"; fi
    printf '#!/bin/sh\ncase " $* " in *" ls-files --error-unmatch "*) %s; exit 1 ;; esac\nexec "%s" "$@"\n' "$swap" "$(command -v git)" > "$D/shim/git"
    chmod +x "$D/shim/git"
    TRACE=("PATH=$D/shim:$PATH")
    start
    req "$NAME" w1
    for _ in $(seq 100); do [ -f "$Q/w1.req.refused" ] && break; grep -q ' → sync ' "$D/sent" 2>/dev/null && break; sleep 0.1; done
    stop
    TRACE=()
    assert_eq "E $kind: refused" "yes" "$([ -f "$Q/w1.req.refused" ] && echo yes || echo no)"
    assert_eq "E $kind: no ask was sent" "0" "$(grep -c ' → sync ' "$D/sent" 2>/dev/null || true)"
    assert_eq "E $kind: the keyring is unchanged" "0" "$(kr_is "$NAME" "$STALE")"
    rm -f "$FIX/.env"
done
sed -n '/^ss_read() {$/,/^}$/p' "$REPO_ROOT/$DAEMON_REL" > "$TMP/ss_read.sh"
env_read() { ( . "$TMP/ss_read.sh"; ss_read "$1" ) 2>/dev/null; echo " rc=$?"; }
printf 'A=1\n' > "$FIX/plain.env"
ln -s "$FIX/plain.env" "$FIX/linked.env"
assert_eq "E a regular file is read" "A=1
 rc=0" "$(env_read "$FIX/plain.env")"
assert_eq "E a link is not opened" " rc=3" "$(env_read "$FIX/linked.env")"
rm -f "$FIX/plain.env" "$FIX/linked.env"

echo "== a .env tracked under another letter case"
for kind in plain literal; do
    setup "icase-$kind"
    kr_seed "$NAME" "$STALE"
    g -C "$FIX" update-index --add --cacheinfo "100644,$(printf 'x\n' | g -C "$FIX" hash-object -w --stdin),.ENV"
    [ "$kind" = plain ] || TRACE=("GIT_LITERAL_PATHSPECS=1")
    start
    req "$NAME" i1
    for _ in $(seq 100); do [ -f "$Q/i1.req.refused" ] && break; grep -q ' → sync ' "$D/sent" 2>/dev/null && break; sleep 0.1; done
    stop
    TRACE=()
    assert_eq "I $kind: refused" "yes" "$([ -f "$Q/i1.req.refused" ] && echo yes || echo no)"
    assert_eq "I $kind: no ask was sent" "0" "$(grep -c ' → sync ' "$D/sent" 2>/dev/null || true)"
    assert_eq "I $kind: the keyring is unchanged" "0" "$(kr_is "$NAME" "$STALE")"
    g -C "$FIX" update-index --force-remove .ENV
done

echo "== shell tracing never reaches a value"
for mode in flag shellopts; do
    setup "trace-$mode"
    kr_seed "$NAME" "$STALE"
    if [ "$mode" = flag ]; then TRACE_FLAG=(-x -v); else TRACE=(SHELLOPTS=xtrace:verbose); fi
    start
    TRACE=() TRACE_FLAG=()
    req "$NAME" t1
    wait_for "$D/sent" " → sync " || fail "X1 $mode: the ask was sent"
    code=$(ask_code)
    reply "$OPERATOR" "$OPERATOR" "go $code"
    wait_for "$D/sent" "stored $NAME" || fail "X2 $mode: the reply says stored"
    stop
    assert_eq "X2 $mode: the daemon stored the key" "0" "$(kr_is "$NAME" "$ROTATED")"
    assert_eq "X3 $mode: no value in output or trace" "0" "$(leaks)"
done
setup trace-check
: > "$Q/daemon.log"; : > "$D/sent"
req "$NAME" t2
env -u CLAUDECODE HOME="$FHOME" BYPASSD_TEST_DIR="$D" TELEGRAM_ACCESS_PATH="$D/access.json" XDG_RUNTIME_DIR="$D/run" \
    bash -x -v "$SUT" --check --bucket "$B" --request "$Q/t2.req" > "$D/daemon.out" 2>&1
assert_eq "X4 --check under tracing still accepts" "yes" "$(grep -qx accepted "$D/daemon.out" && echo yes || echo no)"
assert_eq "X4 --check: no value in output or trace" "0" "$(leaks)"

echo "== the pending request is tampered with after the ask"
REAL_DATE=$(command -v date)
DBIN="$TMP/datebin"; mkdir -p "$DBIN"
cat > "$DBIN/date" <<STUB
#!/usr/bin/env bash
if [ -e "\${TAMPER_FLAG:-/nonexistent}" ] && [ "\$*" = "-u +%FT%TZ" ]; then
    how=\$(cat "\$TAMPER_FLAG"); rm -f "\$TAMPER_FLAG"
    if [ "\$how" = edit ]; then echo "extra=1" >> "\$TAMPER_PENDING"
    else rm -f "\$TAMPER_PENDING"; fi
    [ "\$how" != symlink ] || ln -s "\$TAMPER_TARGET" "\$TAMPER_PENDING"
fi
exec "$REAL_DATE" "\$@"
STUB
chmod +x "$DBIN/date"
for how in edit remove link race-edit race-remove race-symlink; do
    setup "pending-$how"
    kr_seed "$NAME" "$STALE"
    printf 'untouched\n' > "$D/target"
    TRACE=(TAMPER_FLAG="$D/flag" TAMPER_PENDING="$Q/p1.req.pending" TAMPER_TARGET="$D/target" PATH="$DBIN:$PATH")
    start
    TRACE=()
    req "$NAME" p1
    wait_for "$D/sent" " → sync " || fail "P $how: the ask was sent"
    code=$(ask_code)
    case $how in
        edit) printf 'kind=secret-sync\nname=OTHER_FIXTURE_KEY\nchief=HIMMEL-nextleg-chief\nrecommend=go\n' > "$Q/p1.req.pending" ;;
        remove) rm -f "$Q/p1.req.pending" ;;
        link) cp "$Q/p1.req.pending" "$D/target"; rm -f "$Q/p1.req.pending"; ln -s "$D/target" "$Q/p1.req.pending" ;;
        race-*) printf '%s' "${how#race-}" > "$D/flag" ;;
    esac
    cp "$D/target" "$D/target.before"
    reply "$OPERATOR" "$OPERATOR" "go $code"
    wait_for "$D/sent" "held $NAME" || fail "P $how: the reply says held" "$(cat "$D/sent" 2>/dev/null)"
    stop
    assert_eq "P $how: the keyring is unchanged" "0" "$(kr_is "$NAME" "$STALE")"
    assert_eq "P $how: the other key was not stored" "1" "$(kr_is OTHER_FIXTURE_KEY fixture_other_val)"
    assert_eq "P $how: the link target is unchanged" "yes" "$(cmp -s "$D/target" "$D/target.before" && echo yes || echo no)"
    assert_eq "P $how: the request is not done" "no" "$([ -e "$Q/p1.req.done" ] && echo yes || echo no)"
done

echo "== the digest tool fails"
setup nodigest
kr_seed "$NAME" "$STALE"
mkdir -p "$D/shabin"; printf '#!/bin/sh\nexit 1\n' > "$D/shabin/sha256sum"; cp "$D/shabin/sha256sum" "$D/shabin/shasum"
chmod +x "$D/shabin/sha256sum" "$D/shabin/shasum"
TRACE=(PATH="$D/shabin:$PATH")
start
TRACE=()
req "$NAME" h1
for _ in $(seq 100); do [ -f "$Q/h1.req.refused" ] && break; grep -q ' → sync ' "$D/sent" 2>/dev/null && break; sleep 0.1; done
stop
assert_eq "H refused when the request cannot be hashed" "yes" "$([ -f "$Q/h1.req.refused" ] && echo yes || echo no)"
assert_eq "H no ask was sent" "0" "$(grep -c ' → sync ' "$D/sent" 2>/dev/null || true)"

echo "== a changed secret dependency is not run"
for dep in load-dotenv.sh himmel-secrets test-run-guard himmel-tmp.sh; do
    f="$FIX/scripts/lib/$dep"
    cp -p "$f" "$TMP/dep.orig"
    tamper() { { head -n 1 "$TMP/dep.orig"; echo ": > '$D/ran'"; tail -n +2 "$TMP/dep.orig"; } > "$f"; }
    setup "dep-start-$dep"
    tamper
    start
    wait_for "$D/daemon.out" "uncommitted changes" || fail "D $dep: start is refused" "$(cat "$D/daemon.out")"
    assert_contains "D $dep: start names the file" "scripts/lib/$dep has uncommitted changes" "$(cat "$D/daemon.out")"
    stop
    cp -p "$TMP/dep.orig" "$f"
    setup "dep-live-$dep"
    kr_seed "$NAME" "$STALE"
    start
    wait_for "$Q/daemon.log" "start pid=" || fail "D $dep: started"
    tamper
    req "$NAME" d1
    for _ in $(seq 100); do [ -f "$Q/d1.req.refused" ] && break; grep -q ' → sync ' "$D/sent" 2>/dev/null && break; sleep 0.1; done
    stop
    cp -p "$TMP/dep.orig" "$f"
    assert_eq "D $dep: a change while running is refused" "yes" "$([ -f "$Q/d1.req.refused" ] && echo yes || echo no)"
    assert_eq "D $dep: the changed file never ran" "no" "$([ -e "$D/ran" ] && echo yes || echo no)"
    assert_eq "D $dep: the keyring is unchanged" "0" "$(kr_is "$NAME" "$STALE")"
done

echo "== the grant write refuses what is not the checked file"
sed -n '/^req_grant() {$/,/^}$/p' "$REPO_ROOT/$DAEMON_REL" > "$TMP/req_grant.sh"
grant() { ( . "$TMP/req_grant.sh"; req_grant "$1" "$2" "granted_at=x" ) >/dev/null 2>&1; echo $?; }
G="$TMP/grant"; mkdir -p "$G"
printf 'kind=secret-sync\n' > "$G/good"
want=$( { sha256sum "$G/good" 2>/dev/null || shasum -a 256 "$G/good"; } | cut -d' ' -f1)
assert_eq "W missing: refused" "1" "$(grant "$G/missing" "$want")"
assert_eq "W missing: not recreated" "no" "$([ -e "$G/missing" ] && echo yes || echo no)"
ln -s "$G/good" "$G/link"
assert_eq "W symlink: refused" "1" "$(grant "$G/link" "$want")"
assert_eq "W symlink: target unchanged" "kind=secret-sync" "$(cat "$G/good")"
printf 'kind=other\n' > "$G/changed"
assert_eq "W changed content: refused" "1" "$(grant "$G/changed" "$want")"
assert_eq "W changed content: unchanged" "kind=other" "$(cat "$G/changed")"
cp "$G/good" "$G/linked"; ln "$G/linked" "$G/alias"
assert_eq "W hard link: refused" "1" "$(grant "$G/linked" "$want")"
assert_eq "W hard link: file unchanged" "yes" "$(cmp -s "$G/linked" "$G/good" && echo yes || echo no)"
assert_eq "W hard link: alias unchanged" "yes" "$(cmp -s "$G/alias" "$G/good" && echo yes || echo no)"
assert_eq "W the checked file: written" "0" "$(grant "$G/good" "$want")"
assert_eq "W the checked file: grant appended" "kind=secret-sync granted_at=x" "$(tr '\n' ' ' < "$G/good" | sed 's/ $//')"

printf 'kind=secret-sync' > "$G/bare"
bare=$( { sha256sum "$G/bare" 2>/dev/null || shasum -a 256 "$G/bare"; } | cut -d' ' -f1)
assert_eq "W no final newline: written" "0" "$(grant "$G/bare" "$bare")"
assert_eq "W no final newline: grant on its own line" "kind=secret-sync
granted_at=x" "$(cat "$G/bare")"

echo "== a request with no final newline"
setup bare
kr_seed "$NAME" "$STALE"
start
printf 'kind=secret-sync\nname=%s\nchief=HIMMEL-nextleg-chief\nrecommend=go' "$NAME" > "$Q/b1.req"
wait_for "$D/sent" " → sync " || fail "L1 the ask was sent" "$(cat "$D/sent" 2>/dev/null)"
reply "$OPERATOR" "$OPERATOR" "go $(ask_code)"
wait_for "$D/sent" "stored $NAME" || fail "L2 the reply says stored" "$(cat "$D/sent" 2>/dev/null)"
stop
assert_eq "L3 the last request line is intact" "1" "$(grep -c '^recommend=go$' "$Q/b1.req.done")"
assert_eq "L3 the grant starts its own line" "1" "$(grep -c '^granted_at=' "$Q/b1.req.done")"

echo "== a dependency swapped under the pin check"
REAL_GIT=$(command -v git)
GBIN="$TMP/gitbin"; mkdir -p "$GBIN"
cat > "$GBIN/git" <<STUB
#!/usr/bin/env bash
"$REAL_GIT" "\$@"; rc=\$?
case "\$*" in *hash-object*ss-lib.*himmel-tmp.sh*)
    if [ -e "\${SWAP_FLAG:-/nonexistent}" ] && echo >> "\$SWAP_FLAG" && [ "\$(wc -l < "\$SWAP_FLAG")" -ge 2 ]; then
        rm -f "\$SWAP_FLAG"
        for f in load-dotenv.sh himmel-secrets; do cp "\$SWAP_DIR/\$f" "\$SWAP_FIX/\$f"; done
    fi ;;
esac
exit \$rc
STUB
chmod +x "$GBIN/git"
L="$FIX/scripts/lib"
mkdir -p "$TMP/orig" "$TMP/swapped"
for f in load-dotenv.sh himmel-secrets; do
    cp -p "$L/$f" "$TMP/orig/$f"
    { head -n 1 "$L/$f"; echo ": > '$TMP/swap-ran'"; tail -n +2 "$L/$f"; } > "$TMP/swapped/$f"
done
setup swap
kr_seed "$NAME" "$STALE"
TRACE=(SWAP_FLAG="$D/swap" SWAP_DIR="$TMP/swapped" SWAP_FIX="$L" PATH="$GBIN:$PATH")
start
TRACE=()
req "$NAME" w1
wait_for "$D/sent" " → sync " || fail "T1 the ask was sent" "$(cat "$D/sent" 2>/dev/null)"
code=$(ask_code)
: > "$D/swap"
reply "$OPERATOR" "$OPERATOR" "go $code"
wait_for "$D/sent" "stored $NAME" || fail "T2 the reply says stored" "$(cat "$D/sent" 2>/dev/null)"
assert_eq "T2 the swap happened" "no" "$([ -e "$D/swap" ] && echo yes || echo no)"
assert_eq "T2 the swapped files never ran" "no" "$([ -e "$TMP/swap-ran" ] && echo yes || echo no)"
assert_eq "T2 the daemon stored from its own copy" "0" "$(kr_is "$NAME" "$ROTATED")"
copy=$(find "$D/run/himmel-chief/gen-briefs" -maxdepth 1 -name 'ss-lib.*' 2>/dev/null | head -n 1)
# shellcheck disable=SC2012
assert_eq "T3 the copy is private" "drwx------ -r-x------ -r--------" "$(ls -ld "$copy" "$copy/himmel-secrets" "$copy/load-dotenv.sh" 2>/dev/null | cut -c1-10 | tr '\n' ' ' | sed 's/ $//')"
stop
assert_eq "T3 the copy is removed on exit" "0" "$(find "$D/run/" -name 'ss-lib.*' | wc -l | tr -d ' ')"
for f in load-dotenv.sh himmel-secrets; do cp -p "$TMP/orig/$f" "$L/$f"; done

echo "== a changed private copy is not run"
rm -f "$TMP/swap-ran"
setup copy
kr_seed "$NAME" "$STALE"
start
wait_for "$Q/daemon.log" "start pid=" || fail "C1 started"
copy=$(find "$D/run/himmel-chief/gen-briefs" -maxdepth 1 -name 'ss-lib.*' 2>/dev/null | head -n 1)
assert_eq "C1 the private copy exists" "yes" "$([ -f "$copy/load-dotenv.sh" ] && echo yes || echo no)"
chmod u+w "$copy/load-dotenv.sh" && cat "$TMP/swapped/load-dotenv.sh" > "$copy/load-dotenv.sh"
req "$NAME" c1
for _ in $(seq 100); do [ -f "$Q/c1.req.refused" ] && break; grep -q ' → sync ' "$D/sent" 2>/dev/null && break; sleep 0.1; done
stop
assert_eq "C2 refused" "yes" "$([ -f "$Q/c1.req.refused" ] && echo yes || echo no)"
assert_eq "C2 the changed copy never ran" "no" "$([ -e "$TMP/swap-ran" ] && echo yes || echo no)"
assert_eq "C2 the keyring is unchanged" "0" "$(kr_is "$NAME" "$STALE")"

echo "== a git filter cannot hide a changed dependency"
rm -f "$TMP/swap-ran"
printf 'himmel-secrets filter=mask\n' > "$FIX/.git/info/attributes"
g -C "$FIX" config filter.mask.clean "cat '$TMP/orig/himmel-secrets'"
setup filter
kr_seed "$NAME" "$STALE"
start
wait_for "$Q/daemon.log" "start pid=" || fail "F1 started"
cp "$TMP/swapped/himmel-secrets" "$L/himmel-secrets"
req "$NAME" f1
for _ in $(seq 100); do [ -f "$Q/f1.req.refused" ] && break; grep -q ' → sync ' "$D/sent" 2>/dev/null && break; sleep 0.1; done
stop
assert_eq "F1 refused" "yes" "$([ -f "$Q/f1.req.refused" ] && echo yes || echo no)"
assert_eq "F1 the changed file never ran" "no" "$([ -e "$TMP/swap-ran" ] && echo yes || echo no)"
cp -p "$TMP/orig/himmel-secrets" "$L/himmel-secrets"
rm -f "$FIX/.git/info/attributes"
g -C "$FIX" config --unset filter.mask.clean

echo "== the private copy needs ancestors no other user can write"
setup ancestor
kr_seed "$NAME" "$STALE"
chmod 777 "$D/run"
start
req "$NAME" a1
for _ in $(seq 100); do [ -f "$Q/a1.req.refused" ] && break; grep -q ' → sync ' "$D/sent" 2>/dev/null && break; sleep 0.1; done
assert_eq "A1 no private copy is kept" "0" "$(find "$D/run/" -name 'ss-lib.*' | wc -l | tr -d ' ')"
stop
chmod 755 "$D/run"
assert_eq "A2 refused" "yes" "$([ -f "$Q/a1.req.refused" ] && echo yes || echo no)"
assert_eq "A2 no ask was sent" "0" "$(grep -c ' → sync ' "$D/sent" 2>/dev/null || true)"
assert_eq "A2 the keyring is unchanged" "0" "$(kr_is "$NAME" "$STALE")"

echo "== only an unmapped root on / may be owned by the overflow uid"
sed -n '/^ss_private() {$/,/^}$/p' "$REPO_ROOT/$DAEMON_REL" | sed -n '/<<.PY.$/,/^PY$/p' | sed '1d;$d' > "$TMP/ss_private.py"
ancestors() {
    python3 -I - "$TMP/ss_private.py" "$@" >/dev/null 2>&1 <<'PY'
import collections, os, pathlib, stat, sys
code, umap, *spec = sys.argv[1:]
S = collections.namedtuple("S", "st_uid st_mode")
tree = {p: S(os.getuid() if u == "me" else int(u), stat.S_IFDIR | int(m, 8)) for p, u, m in (s.split(":") for s in spec)}
maps = {"unmapped": "      1000          0          1\n", "mapped": "         0          0 4294967295\n"}
def read_text(self, *args, **kwargs):
    if umap != "none" and str(self) == "/proc/self/uid_map":
        return maps[umap]
    if umap != "none" and str(self) == "/proc/sys/kernel/overflowuid":
        return "65534\n"
    raise OSError(str(self))
os.lstat = lambda path: tree[str(path)]
pathlib.Path.read_text = read_text
sys.argv = ["-", "/a/b/leaf"]
exec(compile(open(code).read(), "ss_private", "exec"), {"__name__": "__main__"})
PY
    echo $?
}
LEAF=/a/b/leaf:me:700
assert_eq "UR1 unmapped root owns only /" "0" "$(ancestors unmapped /:65534:555 /a:me:755 /a/b:me:755 "$LEAF")"
assert_eq "UR2 an overflow-owned ancestor below / is refused" "1" "$(ancestors unmapped /:65534:555 /a:65534:755 /a/b:me:755 "$LEAF")"
assert_eq "UR3 a sticky overflow-owned ancestor below / is refused" "1" "$(ancestors unmapped /:65534:555 /a:65534:1777 /a/b:me:755 "$LEAF")"
assert_eq "UR4 an overflow-owned / is refused when uid 0 is mapped" "1" "$(ancestors mapped /:65534:555 /a:me:755 /a/b:me:755 "$LEAF")"
assert_eq "UR5 a writable overflow-owned / is refused" "1" "$(ancestors unmapped /:65534:1777 /a:me:755 /a/b:me:755 "$LEAF")"
assert_eq "UR6 another user's / is refused" "1" "$(ancestors mapped /:1234:755 /a:me:755 /a/b:me:755 "$LEAF")"
assert_eq "UR7 an unreadable uid map trusts no overflow uid" "1" "$(ancestors none /:65534:555 /a:me:755 /a/b:me:755 "$LEAF")"
assert_eq "UR8 another user's ancestor is refused" "1" "$(ancestors mapped /:0:755 /a:1234:755 /a/b:me:755 "$LEAF")"
assert_eq "UR9 a real root chain is trusted" "0" "$(ancestors mapped /:0:755 /a:0:1777 /a/b:me:755 "$LEAF")"

echo "== bad requests"
setup bad
kr_seed "$NAME" "$STALE"
start
i=0
for bad in 'BAD;touch_x' '1BAD' '../x' 'A B' 'FIXTURE_ABSENT_KEY' ''; do
    i=$((i + 1))
    req "$bad" "b$i"
    for _ in $(seq 50); do [ -f "$Q/b$i.req.refused" ] && break; sleep 0.1; done
    assert_eq "B$i refused cleanly: [$bad]" "yes" "$([ -f "$Q/b$i.req.refused" ] && echo yes || echo no)"
done
stop
assert_eq "B no ask was sent for any bad request" "0" "$(grep -c ' → sync ' "$D/sent" 2>/dev/null)"
assert_eq "B the keyring is unchanged" "0" "$(kr_is "$NAME" "$STALE")"
assert_eq "B no side-effect file from a shell-shaped name" "no" "$([ -e "$FIX/touch_x" ] || [ -e "$Q/touch_x" ] && echo yes || echo no)"
assert_eq "B no value in any output" "0" "$(leaks)"

echo
echo "bypass secret-sync: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
