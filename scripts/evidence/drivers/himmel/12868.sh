#!/usr/bin/env bash
# evidence: weekly-memory-audit.sh with a stubbed model on a synthetic store makes one call, writes one proposed row (the row whose evidence path is missing is dropped), and leaves every note and the index byte-identical
# verify: fix
# mutate: scripts/memory/weekly-memory-audit.py:234
# not-shown: a real claude call (https://code.claude.com/docs/en/cli-reference) or a real memory store, which a worker never touches; rotation, privacy skips, preflight refusal and unusable output are covered by scripts/memory/test-weekly-memory-audit.sh
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
audit="$src/scripts/memory/weekly-memory-audit.sh"
[ -f "$audit" ] || fail "scripts/memory/weekly-memory-audit.sh does not exist"
# shellcheck disable=SC1091
. "$src/scripts/lib/prim.sh" || fail "setup: prim.sh"
w="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT
export HOME="$w/home"
mkdir -p "$HOME" "$w/mem" "$w/repo/docs" "$w/stub"
printf 'x\n' > "$w/repo/docs/real.md"

printf -- '---\nname: old\nverified: 2026-01-01\n---\n\nclaim about docs/real.md and docs/ghost.md\n' > "$w/mem/old.md"
printf -- '---\nname: newer\nverified: 2026-06-01\n---\n\nanother claim\n' > "$w/mem/newer.md"
printf '# Memory index\n- [old](old.md)\n' > "$w/mem/MEMORY.md"

cat > "$w/stub/claude" <<'EOS'
#!/usr/bin/env bash
n=$(cat "$STUB_DIR/count" 2>/dev/null || echo 0); echo $((n + 1)) > "$STUB_DIR/count"
cat > /dev/null
cat "$STUB_DIR/envelope.json"
EOS
chmod +x "$w/stub/claude"
printf '#!/usr/bin/env bash\necho PROCEED\n' > "$w/stub/pf"; chmod +x "$w/stub/pf"
export STUB_DIR="$w/stub"
python3 -I -c '
import json
rows = [
  {"note": "old.md", "line": 6, "verdict": "outdated", "evidence": "docs/real.md", "proposed_new_line": "fixed line"},
  {"note": "old.md", "line": 6, "verdict": "wrong", "evidence": "docs/ghost.md", "proposed_new_line": "invented evidence"},
]
print(json.dumps({"is_error": False, "result": json.dumps({"rows": rows}),
                  "usage": {"input_tokens": 100, "output_tokens": 20}, "total_cost_usd": 0.01}))
' > "$w/stub/envelope.json"

snap() { (cd "$w/mem" && find . -type f | LC_ALL=C sort | while read -r f; do printf '%s ' "$f"; cksum < "$f"; done); }
before="$(snap)"

out="$(WMA_CLAUDE="$w/stub/claude" WMA_PREFLIGHT_CMD="$w/stub/pf" bash "$audit" --billed --memdir "$w/mem" --repo "$w/repo" \
  --corrections-dir "$w/corr" --state-file "$w/state/s.json" --usage-log "$w/state/u.jsonl" --date 2026-12-17 --slice-size 2 2>&1)" \
  || { echo "$out"; fail "the audit did not run"; }
echo "$out" | tr -d '\n' | grep -o "notes=[0-9]* proposed=[0-9]* ok=[0-9]* dropped_no_evidence=[0-9]*"
tsv="$w/corr/2026-12-17.tsv"
[ -f "$tsv" ] || fail "no corrections report was written"
rows="$(grep -c 'proposed$' "$tsv")"
cat "$tsv"
echo "proposed rows: $rows"
[ "$rows" = 1 ] || fail "expected one proposed row, found $rows"
grep -q 'docs/real.md' "$tsv" || fail "the row with real evidence is missing"
grep -q 'ghost' "$tsv" && fail "a row with a missing evidence path was kept"
[ "$(cat "$w/stub/count")" = 1 ] || fail "expected one model call"
[ "$(wc -l < "$w/state/u.jsonl" | tr -d ' ')" = 1 ] || fail "expected one usage record"
[ "$before" = "$(snap)" ] || fail "a note or the index changed"
echo "EVIDENCE-CLAIM holds"
