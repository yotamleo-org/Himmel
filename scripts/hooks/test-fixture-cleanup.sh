#!/usr/bin/env bash
# test-fixture-cleanup.sh - a suite's home-dir fixture folder is gone after pass, fail, INT and TERM, and a dead run's folder is swept.
# Promise: a killed or finished suite leaves no fixture folder, and the next run removes only its own dead runs folders.
# selector: tree-scan
# The real suite gets INT again each second: bash can lose one that lands while a $( ) runs.
set -uo pipefail

HOOKS="$(cd "$(dirname "$0")" && pwd)"
LIB="$HOOKS/lib-fixture-cleanup.sh"
E2E="$HOOKS/test-antigravity-adapter-e2e.sh"
[ -f "$LIB" ] || { echo "FAIL: lib not found: $LIB" >&2; exit 1; }

# shellcheck source=lib-fixture-root.sh
# shellcheck disable=SC1091
. "$HOOKS/lib-fixture-root.sh"
_FROOT="$(fixture_root)" || exit 1

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
here() { if [ -e "$1" ] || [ -L "$1" ]; then echo present; else echo gone; fi; }

# prim-ok: the real-suite rows need a non-temp home, the same reason the suite under test sits there
SANDBOX="$(mktemp -d "$_FROOT/.himmel-fixture-cleanup-test-XXXXXX")" || exit 1
trap 'rm -rf -- "$SANDBOX"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

ROOT="$SANDBOX/root"
mkdir -p "$ROOT"
cat > "$SANDBOX/stub-suite.sh" <<'STUB'
#!/usr/bin/env bash
. "$LIB"
fixture_make_dir "$ROOT" .stub stub-suite.sh legacy || exit 9
printf '%s\n' "$FIXTURE_DIR" > "$OUT"
touch "$FIXTURE_DIR/payload"
case "$MODE" in
    pass) exit 0 ;;
    fail) exit 3 ;;
    hang) sleep 90 >/dev/null 2>&1 & wait $! ;;
esac
STUB

run_stub() {
    LIB="$LIB" ROOT="$ROOT" OUT="$SANDBOX/out" MODE="$1" bash "$SANDBOX/stub-suite.sh"
}

# shellcheck disable=SC2016
SPAWN=(perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV')

plant() {
    mkdir -p "$1/.fixture-suite-${2:-stub-suite.sh}"
}

own_folder() {
    local d
    for d in "$1"/.himmel-agy-adapter-e2e-"$2"-*; do
        [ -d "$d" ] && { printf '%s\n' "$d"; return 0; }
    done
    return 1
}

wait_for() {
    local _
    for _ in $(seq 1 200); do
        [ -s "$1" ] && return 0
        sleep 0.1
    done
    return 1
}

echo "1. normal endings"
run_stub pass; rc=$?
check "pass: exit code kept" "$rc" 0
check "pass: folder removed" "$(here "$(cat "$SANDBOX/out")")" gone
run_stub fail; rc=$?
check "fail: exit code kept" "$rc" 3
check "fail: folder removed" "$(here "$(cat "$SANDBOX/out")")" gone

echo "2. signals"
for sig in INT TERM; do
    rm -f "$SANDBOX/out"
    LIB="$LIB" ROOT="$ROOT" OUT="$SANDBOX/out" MODE=hang "${SPAWN[@]}" bash "$SANDBOX/stub-suite.sh" &
    pid=$!
    wait_for "$SANDBOX/out" || bad "$sig: stub never made its folder"
    folder="$(cat "$SANDBOX/out" 2>/dev/null)"
    check "$sig: folder exists while running" "$(here "$folder")" present
    kill -"$sig" "$pid"
    wait "$pid"; rc=$?
    want=130; [ "$sig" = TERM ] && want=143
    check "$sig: exit code" "$rc" "$want"
    check "$sig: folder removed" "$(here "$folder")" gone
done

echo "3. the next run sweeps a dead run's folder and nothing else"
true & dead=$!
wait "$dead"
sleep 90 & other=$!
rm -f "$SANDBOX/out"
LIB="$LIB" ROOT="$ROOT" OUT="$SANDBOX/out" MODE=hang "${SPAWN[@]}" bash "$SANDBOX/stub-suite.sh" &
live=$!
wait_for "$SANDBOX/out" || bad "live stub never made its folder"
live_dir="$(cat "$SANDBOX/out")"

plant "$ROOT/.stub-$dead-abc123"
plant "$ROOT/.stub-$other-abc123"
plant "$ROOT/.stub-$dead-other1" another-suite.sh
mkdir "$ROOT/.stub-oldold" "$ROOT/.stub-oldold/legacy" "$ROOT/.stub-fresh1" "$ROOT/.stub-fresh1/legacy" \
    "$ROOT/.stub-backup" "$ROOT/.stub-$dead-nomark" "$ROOT/.stub-$dead-empty1" "$ROOT/.stub-$dead-abc123-backup" "$ROOT/unrelated" "$ROOT/.stubby-$dead-abc123" "$ROOT/.stub" "$SANDBOX/linktarget"
touch "$ROOT/unrelated/keep" "$SANDBOX/linktarget/keep" "$ROOT/.stub-$dead-file" "$ROOT/.stub-$dead-nomark/payload"
touch -t 202001010000 "$ROOT/.stub-oldold" "$ROOT/.stub-backup"
ln -s "$SANDBOX/linktarget" "$ROOT/.stub-$dead-link"

COLUMNS=40 run_stub pass
check "dead pid's folder swept" "$(here "$ROOT/.stub-$dead-abc123")" gone
check "non-suite pid's folder swept" "$(here "$ROOT/.stub-$other-abc123")" gone
check "idle pid-less folder swept" "$(here "$ROOT/.stub-oldold")" gone
check "old folder without the legacy entry kept" "$(here "$ROOT/.stub-backup")" present
check "pid-named folder without the suite marker kept" "$(here "$ROOT/.stub-$dead-nomark")" present
check "empty pid-named folder of a dead run swept" "$(here "$ROOT/.stub-$dead-empty1")" gone
check "empty folder with a longer name kept" "$(here "$ROOT/.stub-$dead-abc123-backup")" present
check "pid-named folder of another suite kept" "$(here "$ROOT/.stub-$dead-other1")" present
check "fresh pid-less folder kept" "$(here "$ROOT/.stub-fresh1")" present
check "live suite's folder kept" "$(here "$live_dir")" present
check "unrelated folder kept" "$(here "$ROOT/unrelated/keep")" present
check "other prefix kept" "$(here "$ROOT/.stubby-$dead-abc123")" present
check "bare prefix name kept" "$(here "$ROOT/.stub")" present
check "plain file kept" "$(here "$ROOT/.stub-$dead-file")" present
check "symlink kept" "$(here "$ROOT/.stub-$dead-link")" present
check "symlink target untouched" "$(here "$SANDBOX/linktarget/keep")" present

echo "3b. a tool that cannot answer keeps the folder"
mkdir "$SANDBOX/fakebin"
printf '#!/bin/sh\nexit 1\n' > "$SANDBOX/fakebin/ps"
printf '#!/bin/sh\nexit 1\n' > "$SANDBOX/fakebin/find"
chmod +x "$SANDBOX/fakebin/ps" "$SANDBOX/fakebin/find"
plant "$ROOT/.stub-$other-def456"
mkdir "$ROOT/.stub-olded2" "$ROOT/.stub-olded2/legacy"
touch -t 202001010000 "$ROOT/.stub-olded2"
PATH="$SANDBOX/fakebin:$PATH" run_stub pass; rc=$?
check "fake tools: the run itself ended 0" "$rc" 0
check "no ps answer: live-looking pid's folder kept" "$(here "$ROOT/.stub-$other-def456")" present
check "no find answer: old folder kept" "$(here "$ROOT/.stub-olded2")" present
run_stub pass
check "real tools: both swept" "$(here "$ROOT/.stub-$other-def456")$(here "$ROOT/.stub-olded2")" gonegone
kill "$other" 2>/dev/null
kill "$live" 2>/dev/null
wait "$live" 2>/dev/null

echo "4. the real adapter e2e suite"
if ! command -v jq >/dev/null 2>&1; then
    echo "  skip: jq not on PATH"
else
    for sig in TERM INT; do
        home="$SANDBOX/home-$sig"
        mkdir -p "$home"
        stale="$home/.himmel-agy-adapter-e2e-$dead-abc123"
        plant "$stale" test-antigravity-adapter-e2e.sh
        mkdir "$home/.himmel-agy-other-abc123" "$home/unrelated" "$home/.himmel-agy-adapter-e2e-backup" "$home/.himmel-agy-adapter-e2e-oldold" "$home/.himmel-agy-adapter-e2e-oldold/t3home"
        touch -t 202001010000 "$home/.himmel-agy-adapter-e2e-backup" "$home/.himmel-agy-adapter-e2e-oldold"
        HOME="$home" "${SPAWN[@]}" bash "$E2E" >/dev/null 2>&1 &
        pid=$!
        for _ in $(seq 1 100); do
            own="$(own_folder "$home" "$pid")" && break
            sleep 0.1
        done
        check "$sig: e2e made its folder" "$([ -n "$own" ] && echo present || echo gone)" present
        kill -"$sig" "$pid"
        for n in $(seq 1 600); do
            kill -0 "$pid" 2>/dev/null || break  # swallow-ok: a dead pid ends the wait
            if [ "$sig" = INT ] && [ $((n % 10)) -eq 0 ]; then kill -INT "$pid" 2>/dev/null; fi
            sleep 0.1
        done
        kill -0 "$pid" 2>/dev/null && kill -KILL "$pid"  # swallow-ok: a dead pid is the passing case
        wait "$pid"; rc=$?
        want=130; [ "$sig" = TERM ] && want=143
        check "$sig: e2e exit code" "$rc" "$want"
        check "$sig: e2e folder removed" "$(here "$own")" gone
        check "$sig: planted stale e2e folder swept" "$(here "$stale")" gone
        check "$sig: idle old-style e2e folder swept" "$(here "$home/.himmel-agy-adapter-e2e-oldold")" gone
        check "$sig: unrelated folders kept" "$(here "$home/.himmel-agy-other-abc123")$(here "$home/unrelated")$(here "$home/.himmel-agy-adapter-e2e-backup")" presentpresentpresent
    done
fi

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
