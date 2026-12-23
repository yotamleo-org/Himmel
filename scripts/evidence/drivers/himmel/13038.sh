#!/usr/bin/env bash
# verify: feature
# evidence: log-append.sh appends to a size-capped log and rotates it to a single .1 generation without losing a line; all three writers (shell, node, python) refuse a symlinked, FIFO or directory target with exit 2, keep the old log and its archive when a rotating append fails, and reap a dead owner's lock, under a 262-row parity suite that also swaps a symlink or FIFO in after the checks and races writers over a stale lock; and the ledger registry renders from its four registry.d fragments and fails its drift check once a fragment changes without a re-render.
# mutate: scripts/lib/log_append.py::size = cur.st_size if cur else 0
# not-shown: https://github.com/yotamleo-org/Himmel
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lib/log-append.sh ] || fail "no log-append.sh at this ref"
[ -f scripts/observability/render-ledgers.mjs ] || fail "no render-ledgers.mjs at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-13038.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

log="$w/state/capped.log"
echo "1. twelve appends to a log capped at 60 bytes"
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    bash scripts/lib/log-append.sh --max-bytes 60 "$log" "line-$i" || fail "append $i exited $?"
done
[ -f "$log.1" ] || fail "the log never rotated to .1"
live=$(wc -c < "$log" | tr -d ' ')
old=$(wc -c < "$log.1" | tr -d ' ')
echo "   live $live bytes, rotated $old bytes"
[ "$live" -le 60 ] || fail "the live log passed its cap"
[ "$old" -le 60 ] || fail "the rotated log passed its cap"
[ "$(tail -n 1 "$log")" = "line-12" ] || fail "the newest line is not last"
[ ! -e "$log.lock" ] || fail "the lock was left behind"

echo "1b. the node and python writers leave the same bytes"
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    node scripts/lib/log-append.mjs --max-bytes 60 "$w/node/capped.log" "line-$i" || fail "node append $i exited $?"
    python3 scripts/lib/log_append.py --max-bytes 60 "$w/py/capped.log" "line-$i" || fail "python append $i exited $?"
done
cmp -s "$log" "$w/node/capped.log" || fail "the node log differs from the shell log"
cmp -s "$log.1" "$w/node/capped.log.1" || fail "the node rotated log differs from the shell one"
cmp -s "$log" "$w/py/capped.log" || fail "the python log differs from the shell log"
cmp -s "$log.1" "$w/py/capped.log.1" || fail "the python rotated log differs from the shell one"

writer_cmd() {
    case "$1" in
        sh) cmd=(bash scripts/lib/log-append.sh) ;;
        mjs) cmd=(node scripts/lib/log-append.mjs) ;;
        py) cmd=(python3 scripts/lib/log_append.py) ;;
    esac
}

echo "2. a symlinked, FIFO or directory target is refused by every writer"
for wr in sh mjs py; do
    writer_cmd "$wr"
    r="$w/refuse-$wr"
    mkdir -p "$r"
    printf 'keep\n' > "$r/real"
    ln -s real "$r/link.log"
    "${cmd[@]}" "$r/link.log" "evil" 2>/dev/null
    rc=$?
    echo "   $wr symlink exit $rc"
    [ "$rc" -eq 2 ] || fail "$wr: a symlinked target exited $rc, not 2"
    [ "$(cat "$r/real")" = "keep" ] || fail "$wr: the symlink target was written"
    mkfifo "$r/fifo.log"
    "${cmd[@]}" "$r/fifo.log" "evil" 2>/dev/null
    rc=$?
    [ "$rc" -eq 2 ] || fail "$wr: a FIFO target exited $rc, not 2"
    mkdir "$r/dir.log"
    "${cmd[@]}" "$r/dir.log" "evil" 2>/dev/null
    rc=$?
    [ "$rc" -eq 2 ] || fail "$wr: a directory target exited $rc, not 2"
    printf 'x\n' > "$r/rot.log"
    ln -s real "$r/rot.log.1"
    "${cmd[@]}" --max-bytes 3 "$r/rot.log" "evil" 2>/dev/null
    rc=$?
    [ "$rc" -eq 2 ] || fail "$wr: a symlinked .1 exited $rc, not 2"
    [ "$(cat "$r/real")" = "keep" ] || fail "$wr: the symlinked .1 target was written"
    [ "$(cat "$r/rot.log")" = "x" ] || fail "$wr: the live log changed on a refused rotation"
done

echo "2b. a failed append past the cap keeps the old log and its archive in every writer"
big=$(head -c 3000 /dev/zero | tr '\0' x)
for wr in sh mjs py; do
    writer_cmd "$wr"
    f="$w/rotfail-$wr.log"
    printf 'live-1\nlive-2\n' > "$f"
    printf 'ARCHIVE\n' > "$f.1"
    (ulimit -f 1; "${cmd[@]}" --max-bytes 100 "$f" "$big") 2>/dev/null
    rc=$?
    [ "$rc" -ne 0 ] || fail "$wr: an append the size limit refused exited 0"
    [ "$(cat "$f.1")" = "ARCHIVE" ] || fail "$wr: the failed rotation lost the archive"
    [ "$(cat "$f")" = "$(printf 'live-1\nlive-2')" ] || fail "$wr: the failed rotation lost the live log"
    [ ! -e "$f.lock" ] || fail "$wr: a failed append left the lock behind"
done

echo "2c. a dead owner's lock is reaped and the line lands in every writer"
for wr in sh mjs py; do
    writer_cmd "$wr"
    f="$w/stale-$wr.log"
    mkdir -p "$f.lock"
    : > "$f.lock/p.$(sh -c 'echo $$')"
    "${cmd[@]}" "$f" "after-stale" || fail "$wr: a dead owner's lock was not reaped"
    [ "$(cat "$f")" = "after-stale" ] || fail "$wr: the line did not land after the reap"
    [ ! -e "$f.lock" ] || fail "$wr: the reaped lock was left behind"
done

echo "2d. the parity suite holds all three writers to the same behaviour, swaps and races included"
bash scripts/lib/test-log-append-parity.sh > "$w/parity.out" 2>&1 || { cat "$w/parity.out"; fail "the parity suite failed"; }
grep -q '^PASS test-log-append-parity' "$w/parity.out" || fail "the parity suite did not run to a pass"
grep '^log-append parity:' "$w/parity.out"

echo "3. ledgers.json matches registry.d and a stale render is refused"
node scripts/observability/render-ledgers.mjs --check || fail "ledgers.json drifted from registry.d"
cp -R scripts/observability/registry.d "$w/registry.d"
cp scripts/observability/ledgers.json "$w/ledgers.json"
sed 's/"unbounded"/"max_bytes:5"/' "$w/registry.d/20-audit.json" > "$w/edit" && mv "$w/edit" "$w/registry.d/20-audit.json"
node scripts/observability/render-ledgers.mjs --check --dir "$w/registry.d" --out "$w/ledgers.json" > "$w/drift.out" 2>&1
rc=$?
[ "$rc" -ne 0 ] || fail "a fragment edited without re-rendering passed --check"
grep -q 'has drifted' "$w/drift.out" || fail "--check failed for a reason other than drift: $(cat "$w/drift.out")"
echo "   drift refused"

echo "EVIDENCE-CLAIM holds"
