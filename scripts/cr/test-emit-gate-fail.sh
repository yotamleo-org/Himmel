#!/usr/bin/env bash
# Smoke test for scripts/cr/emit-gate-fail.sh (WS7, spec D6).
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$DIR/emit-gate-fail.sh"
tmp="$(mktemp -d -t test-emit-gate-fail.XXXXXX)" || exit 1; trap 'rm -rf "$tmp"' EXIT
fail=0
check() { [ "$1" = "$2" ] || { echo "FAIL: got '$1' want '$2'"; fail=1; }; }

cat > "$tmp/cr.txt" <<'EOF'
- scripts/foo.sh:42: CRITICAL: unquoted expansion. Quote it.
- docs/readme.md:3: NIT: trailing space. Trim it.
* lib/bar.ts:10: IMPORTANT: missing null check. Guard it.
EOF

bash "$SCRIPT" --session-dir "$tmp" --input "$tmp/cr.txt" --branch codex/spike >/dev/null
n="$(wc -l < "$tmp/gate-report.jsonl" | tr -d ' ')"
check "$n" "2"
grep -q 'CRITICAL' "$tmp/gate-report.jsonl" || { echo "FAIL: CRITICAL missing"; fail=1; }
grep -q 'scripts/foo.sh:42' "$tmp/gate-report.jsonl" || { echo "FAIL: file:line missing"; fail=1; }
grep -q 'NIT' "$tmp/gate-report.jsonl" && { echo "FAIL: NIT should be excluded"; fail=1; }

bash "$SCRIPT" --session-dir "$tmp" --input "$tmp/cr.txt" --branch codex/spike >/dev/null
n2="$(wc -l < "$tmp/gate-report.jsonl" | tr -d ' ')"
check "$n2" "2"

tmp3="$tmp/dash"; mkdir "$tmp3" && cp "$tmp/cr.txt" "$tmp3/--version"
(cd "$tmp3" && bash "$SCRIPT" --session-dir "$tmp3" --input --version --branch codex/spike >/dev/null)
check "$(wc -l < "$tmp3/gate-report.jsonl" | tr -d ' ')" "2"

mkdir -- "$tmp/--sess"
for _ in 1 2; do (cd "$tmp" && bash "$SCRIPT" --session-dir --sess --input cr.txt --branch codex/spike >/dev/null); done
check "$(wc -l < "$tmp/--sess/gate-report.jsonl" | tr -d ' ')" "2"

tmp2="$(mktemp -d -t test-emit-gate-fail.XXXXXX)" || exit 1; printf '{}' > "$tmp2/meta.json"
bash "$SCRIPT" --session-dir "$tmp2" --input "$tmp/cr.txt" --branch feat/x >/dev/null
[ -f "$tmp2/gate-report.jsonl" ] && { echo "FAIL: claude lane should emit nothing"; fail=1; }
rm -rf "$tmp2"
[ "$fail" -eq 0 ] && echo "PASS test-emit-gate-fail" || exit 1
