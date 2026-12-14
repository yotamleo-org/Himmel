#!/usr/bin/env bash
set -uo pipefail
unset CADENCE_USAGE_LEDGER HIMMEL_LEDGER_REGISTRY

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
COMPUTE="$HERE/usage-compute.sh"
READ="$HERE/usage-read.sh"

. "$HERE/../lib/himmel-tmp.sh" || exit 1
ROOT="$(himmel_tmp_mkdir test-usage-archive)" || exit 1
ROOT="$(cd "$ROOT" && pwd -P)" || exit 1
trap 'rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT/home" "$ROOT/tmp" "$ROOT/projects/slug"
export HOME="$ROOT/home" HIMMEL_TMP_ROOT="$ROOT" TMPDIR="$ROOT/tmp" TZ=UTC
export HIMMELCTL_CACHE_DIR="$ROOT/cache" HIMMEL_ROUTE_LEDGER="$ROOT/route-ledger.jsonl" HIMMEL_AGENTS_DIR="$ROOT/agents"
STORE="$ROOT/store"
export HIMMEL_USAGE_STORE="$STORE"
FAIL=0
check() {
  if [ "$2" != "$3" ]; then echo "FAIL: $1 -- expected [$2] got [$3]" >&2; FAIL=1; else echo "ok: $1"; fi
}

SESSION="aaaaaaaa-0000-0000-0000-000000000001"
{
  echo '{"type":"custom-title","customTitle":"ACME-9001-N1-thing","sessionId":"'$SESSION'"}'
  printf '{"type":"assistant","sessionId":"%s","isSidechain":false,"timestamp":"2026-01-01T00:00:02.000Z","requestId":"r1","message":{"usage":{"input_tokens":10,"cache_read_input_tokens":100,"cache_creation_input_tokens":5,"output_tokens":20}}}\n' "$SESSION"
} > "$ROOT/projects/slug/$SESSION.jsonl"
: > "$ROOT/ledger.jsonl"
compute() { bash "$COMPUTE" --projects "$ROOT/projects" --ledger "$ROOT/ledger.jsonl" --range ACME-9001..ACME-9001 --store "$STORE" >/dev/null 2>"$ROOT/compute.err"; }

mkdir -p "$STORE"
compute; check "the fixture usage-compute fills the store" "0" "$?"
check "the store holds a digest row for the old ticket" "1" "$(jq -c 'select(.ticket == "ACME-9001" and .digest != null)' "$STORE/records.jsonl" | wc -l | tr -d ' ')"
for calls in 1 2; do
  printf '{"v":1,"kind":"phase-cost","day":"2026-01-02","session":"s-old","phase":"build","class":"worker","model":"m","calls":%s,"usd":%s,"mark":"counted"}\n' "$calls" "$calls"
done >> "$STORE/records.jsonl"
printf '%s\n' '{"v":1,"ticket":"ACME-OLD","day":"2026-01-01","totals":{"console":{"input":1},"leg":{},"judge":{}}}' \
  '{"v":1,"ticket":"ACME-OLD","day":"2026-02-01","totals":{"console":{"input":2},"leg":{},"judge":{}}}' >> "$STORE/records.jsonl"
printf '%s\n' '{"schema":1,"repo":"o/r","run_id":8001,"workflow":"CI","created_at":"2026-01-01T10:00:00Z","wall_min":4,"billed_min":7}' > "$STORE/ci-minutes.jsonl"

ROLL="$ROOT/rollup.py"
printf 'import importlib.util, json, sys, pathlib\nspec = importlib.util.spec_from_file_location("wr", sys.argv[1])\nwr = importlib.util.module_from_spec(spec)\nspec.loader.exec_module(wr)\nrecs = wr.load_usage(pathlib.Path(sys.argv[2]) / "records.jsonl")\ncols, why = wr.usage_cols(["ACME-9001", "ACME-OLD"], recs)\nprint(json.dumps([cols, why, sorted(recs)], sort_keys=True))\n' > "$ROLL"
rollup() { python3 "$ROLL" "$REPO/scripts/eval/weekly-rollup.py" "$STORE" 2>&1; }
COST="$ROOT/cost.mjs"
printf 'const { readPhaseCostRows } = await import(process.argv[2]);\nconsole.log(JSON.stringify(readPhaseCostRows({ HIMMEL_USAGE_STORE: process.argv[3], PATH: process.env.PATH, HOME: process.env.HOME })));\n' > "$COST"
cost() { bun "$COST" "$REPO/scripts/config-ui/cost.ts" "$STORE" 2>&1; }

before_rollup="$(rollup)"; check "weekly-rollup.py reads the store before compaction" "0" "$?"
before_cost="$(cost)"; check "the cost read succeeds before compaction" "0" "$?"
before_all="$(bash "$READ" --store "$STORE" --all 2>&1)"; check "usage-read --all reads the store before compaction" "0" "$?"
check "the cost read returns the phase-cost row before compaction" "yes" "$(grep -q '"session":"s-old"' <<< "$before_cost" && echo yes || echo no)"
before_ci="$(cksum < "$STORE/ci-minutes.jsonl")"
before_hot="$(wc -l < "$STORE/records.jsonl" | tr -d ' ')"

cat > "$ROOT/update" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "--versions" ]; then echo "    0 behind, 0 undetermined."; fi
EOF
printf '#!/usr/bin/env bash\n' > "$ROOT/upgrade"
printf '#!/usr/bin/env bash\necho ran >> "%s"\n' "$ROOT/ucalls" > "$ROOT/usage-compute"
chmod +x "$ROOT/update" "$ROOT/upgrade" "$ROOT/usage-compute"
printf 'README.md\n' > "$ROOT/files"
mkdir -p "$ROOT/vault"
sync_station() {
  SS_UPDATE="$ROOT/update" SS_UPGRADE="$ROOT/upgrade" SS_STATE="$ROOT/ss-state" SS_PRIMARY="$ROOT" SS_VAULT="$ROOT/vault" \
    SS_QMD_CLONE="$ROOT/no-such-clone" SS_USAGE_COMPUTE="$ROOT/usage-compute" HIMMEL_STATE_HEALTH_ALLOW_DIR="$ROOT" \
    bash "$REPO/scripts/handover/chief-kit/station-sync.sh" --files "$ROOT/files" 2>&1
}
jq '{ledgers: [.ledgers[] | select(.id == "usage-records") | .rotation_active = true]}' "$REPO/scripts/observability/ledgers.json" > "$ROOT/registry.json"
cat > "$ROOT/compact.mjs" <<'EOF'
import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';
const { compactLedger } = await import(process.argv[2]);
const registry = JSON.parse(readFileSync(process.argv[3], 'utf8'));
const out = process.argv[4];
compactLedger({ registry, id: 'usage-records', writer: registry.ledgers[0].writer, now: Date.parse('2027-01-01T00:00:00Z'),
  onPhase: name => { if (name === 'lock-usage') writeFileSync(out, execFileSync('bash', ['-c', 'sync_station'], { encoding: 'utf8' })); } });
EOF
export -f sync_station; export ROOT REPO
node "$ROOT/compact.mjs" "$REPO/scripts/observability/ledger-archive.mjs" "$ROOT/registry.json" "$ROOT/sync-held"
check "the compaction succeeds" "0" "$?"
check "compaction moved rows out of the hot file" "yes" "$([ "$(wc -l < "$STORE/records.jsonl" | tr -d ' ')" -lt "$before_hot" ] && echo yes || echo no)"
check "station-sync skips usage_compute while the compactor holds the store lock" "yes/no" \
  "$(grep -q 'SKIP usage_compute store-locked' "$ROOT/sync-held" && echo yes || echo no)/$([ -e "$ROOT/ucalls" ] && echo yes || echo no)"
after_sync="$(sync_station)"
check "station-sync runs usage_compute on the next run" "yes" "$(grep -q 'STEP usage_compute rc=0' <<< "$after_sync" && echo yes || echo no)"

check "ci-minutes.jsonl is unchanged by records compaction" "$before_ci" "$(cksum < "$STORE/ci-minutes.jsonl")"
after_all="$(bash "$READ" --store "$STORE" --all 2>&1)"; check "usage-read --all reads the compacted store" "0" "$?"
check "usage-read --all is unchanged" "$before_all" "$after_all"
after_cost="$(cost)"; check "the cost read succeeds on the compacted store" "0" "$?"
check "cost.ts's usage-read path gives equal output" "$before_cost" "$after_cost"
after_rollup="$(rollup)"; check "weekly-rollup.py reads the compacted store" "0" "$?"
check "weekly-rollup.py gives equal output" "$before_rollup" "$after_rollup"

hot="$(cksum < "$STORE/records.jsonl")"
rm -f "$STORE/build-checkpoint.json"
compute; check "usage-compute reruns on the compacted store" "0" "$?"
check "a ticket whose latest digest row is over 30 days old gets zero new rows" "$hot" "$(cksum < "$STORE/records.jsonl")"

set -- "$STORE"/records.jsonl.g*.jsonl.zst
printf 'x' >> "$1"
out="$(bash "$READ" --store "$STORE" --all 2>/dev/null)"; rc=$?
check "a corrupt archive makes usage-read fail rather than print hot rows alone" "yes/" "$([ "$rc" -ne 0 ] && echo yes || echo no)/$out"
cost > "$ROOT/cost.out"; rc=$?
check "a corrupt archive makes cost.ts's usage read fail, not return no rows" "yes/yes" \
  "$([ "$rc" -ne 0 ] && echo yes || echo no)/$(grep -q 'usage store unreadable' "$ROOT/cost.out" && echo yes || echo no)"

if [ "$FAIL" -eq 0 ]; then echo "PASS"; else echo "FAILED" >&2; exit 1; fi
