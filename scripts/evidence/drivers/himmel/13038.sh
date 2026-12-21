#!/usr/bin/env bash
# verify: feature
# evidence: log-append.sh appends to a size-capped log and rotates it to a single .1 generation without losing a line, refuses a symlinked target with exit 2, and the ledger registry renders from its four registry.d fragments and fails its drift check once a fragment changes without a re-render.
# mutate: scripts/lib/log-append.sh::(umask 077; printf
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

echo "2. a symlinked target is refused"
printf 'keep\n' > "$w/real"
ln -s real "$w/link.log"
bash scripts/lib/log-append.sh "$w/link.log" "evil" 2>/dev/null
rc=$?
echo "   exit $rc"
[ "$rc" -eq 2 ] || fail "a symlinked target exited $rc, not 2"
[ "$(cat "$w/real")" = "keep" ] || fail "the symlink target was written"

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
