#!/usr/bin/env bash
# evidence: The status line prints the same lines from a fresh cache, after an unrelated append, after an append over the limit and after a failed node, and the slice command answers from its index without a full read of the ledger.
# verify: refactor
# mutate: scripts/where-are-we/statusline-segment.sh::_bytes=10
# mutate: scripts/where-are-we/lib/slice-index.mjs::const needsFullRead
# mutate: scripts/where-are-we/provision.mjs::if (indexed) return indexed.out;
# not-shown: the one hour age limit of a stale copy, set by find -mmin (https://www.gnu.org/software/findutils/manual/html_mono/find.html#Age-Ranges), a thrown error that leads to the full read, and the reason texts of the fallbacks, which no caller reads
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
seg="$root/scripts/where-are-we/statusline-segment.sh"
idx="$root/scripts/where-are-we/lib/slice-index.mjs"
[ -f "$seg" ] && [ -f "$idx" ] || fail "no repo root"

real_node="$(command -v node)" || fail "no node"
w="$(mktemp -d "${TMPDIR:?}/ev-10894.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib (https://github.com/containers/bubblewrap)
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/cache" "$w/handover"
printf '#!/usr/bin/env bash\necho run >> "%s"\n[ ! -e "%s" ] || exit 1\nexec "%s" "$@"\n' "$w/runs" "$w/broken" "$real_node" > "$w/node"
chmod +x "$w/node"

rec() { printf '{"ts":"2026-01-0%sT00:00:00Z","source":"jira","key":"%s","kind":"ticket","status":"%s"}\n' "$1" "$2" "$3" >> "$w/ledger"; }
check() {
    local line runs
    line="$(HIMMEL_WHERE_ARE_WE=1 HANDOVER_DIR="$w/handover" HIMMEL_WHERE_ARE_WE_ROLLUP_DIR="$w/cache" \
        HIMMEL_WHERE_ARE_WE_NODE_BIN="$w/node" HIMMEL_WHERE_ARE_WE_NODE_TIMEOUT=20 \
        bash "$seg" --branch feat/ACME-538-x --ledger "$w/ledger" </dev/null 2>/dev/null)" || fail "$1 exited nonzero"
    runs="$(wc -l < "$w/runs" | tr -d ' ')"
    echo "  $1: $line (node runs: $runs)"
    [ "$line" = "$2" ] || fail "$1 printed the wrong line"
    [ "$runs" = "$3" ] || fail "$1 ran node $runs times, expected $3"
}

rec 1 ACME-538 in-progress
echo "== status line"
check "first render" "⎇ ACME-538 in-progress" 1
check "fresh cache" "⎇ ACME-538 in-progress" 1
rec 2 ACME-999 'done'
check "small unrelated append" "⎇ ACME-538 in-progress" 1
{ printf '{"ts":"2026-01-03T00:00:00Z","source":"jira","key":"ACME-999","kind":"ticket","status":"'
  head -c 1048576 /dev/zero | tr '\0' x
  printf '"}\n'; } >> "$w/ledger"
check "append over the limit" "⎇ ACME-538 in-progress" 2
rec 4 ACME-538 in-review
touch "$w/broken"
check "failed node, stale copy" "⎇ ACME-538 in-progress" 3
echo "== index reader"
mkdir -p "$w/index"
printf '{"ts":"2026-01-01T00:00:00Z","source":"jira","key":"ACME-538","kind":"ticket","status":"in-progress"}\n' > "$w/small"
cat > "$w/read.mjs" <<'JS'
import { pathToFileURL } from 'node:url';
import { join } from 'node:path';
const [root, ledger, dir] = process.argv.slice(2);
const load = (p) => import(pathToFileURL(join(root, 'scripts/where-are-we', p)).href);
const { sliceFromIndex } = await load('lib/slice-index.mjs');
const { main } = await load('provision.mjs');
console.log(`  unopenable ledger: ${sliceFromIndex(join(dir, 'none'), join(dir, 'a.ndjson'), 'ACME-538')}`);
let full = 0;
const line = main(['slice', '--ledger', ledger, '--index', join(dir, 'b.ndjson'), '--for', 'ACME-538'], { readRecords: () => { full += 1; return []; } });
console.log(`  indexed slice: ${line.trim()} (full reads: ${full})`);
JS
read_out="$("$real_node" "$w/read.mjs" "$root" "$w/small" "$w/index" 2>/dev/null)" || fail "the index reader threw"
echo "$read_out"
case "$read_out" in *"unopenable ledger: null"*"ACME-538"*"(full reads: 0)"*) ;; *) fail "the index reader did not answer from its index" ;; esac
echo "EVIDENCE-CLAIM holds"
exit 0
