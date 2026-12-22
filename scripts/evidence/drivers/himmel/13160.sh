#!/usr/bin/env bash
# evidence: while one live process holds the trust recorder's locks for 1.5 s, 16 writers append 100 rows each and every row lands on disk with no drop recorded.
# verify: fix
# mutate: scripts/trust/shadow-ledger.mjs::const fd = fs.openSync(file, 'wx');
# not-shown: a ledger file above 512 MB (a recording limits each file to 10 MB, see https://github.com/yotamleo-org/himmel-evidence), the report and the hourly clean-up
set -u

rec="$PWD/scripts/trust/shadow-ledger.mjs"
[ -f "$rec" ] || { echo "setup: the recorder is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-13160.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HIMMEL_TRUST_LEDGER_DIR="$w/trust"
mkdir -p "$HIMMEL_TRUST_LEDGER_DIR"
today="$(date -u +%Y-%m-%d)"

cat > "$w/hold.mjs" <<'EOF'
import fs from 'node:fs';
import path from 'node:path';
const dir = process.env['HIMMEL_TRUST_LEDGER_DIR'];
const day = new Date().toISOString().slice(0, 10);
const locks = [path.join(dir, '.ledger.lock'), path.join(dir, 'days', day, 's-A.lock')];
for (const l of locks) {
  fs.mkdirSync(path.dirname(l), { recursive: true });
  fs.writeFileSync(l, `${process.pid} ${Date.now()}`);
}
fs.writeFileSync(process.argv[2], 'ready');
setTimeout(() => {
  for (const l of locks) fs.rmSync(l, { force: true });
}, 1500);
EOF

cat > "$w/write.mjs" <<'EOF'
const { append } = await import(`file://${process.argv[2]}`);
for (let i = 0; i < 100; i++) append({ ts: new Date().toISOString(), kind: 'notification', session_id: process.argv[3], n: i });
EOF

node "$w/hold.mjs" "$w/ready" &
holder=$!
n=0
while [ ! -f "$w/ready" ] && [ "$n" -lt 100 ]; do sleep 0.05; n=$((n + 1)); done
[ -f "$w/ready" ] || { echo "setup: the lock holder did not start"; exit 2; }

pids=""
for i in 1 2 3 4 5 6 7 8; do
    node "$w/write.mjs" "$rec" A & pids="$pids $!"
    node "$w/write.mjs" "$rec" "own$i" & pids="$pids $!"
done
for p in $pids; do wait "$p"; done
wait "$holder"

rows=0
drops=0
while IFS= read -r f; do
    case "$f" in
        */drops.jsonl) drops=$((drops + $(wc -l < "$f"))) ;;
        */index.jsonl) ;;
        *) rows=$((rows + $(wc -l < "$f"))) ;;
    esac
done < <(find "$HIMMEL_TRUST_LEDGER_DIR" -name '*.jsonl' -type f)

echo "day $today: $rows of 1600 rows on disk, $drops dropped"
if [ "$rows" -eq 1600 ] && [ "$drops" -eq 0 ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: $rows of 1600 rows on disk, $drops dropped"
exit 1
