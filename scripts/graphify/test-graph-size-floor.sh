#!/usr/bin/env bash
# Promise: a code graph that lost a large part of its nodes is refused at promote (also after a
# graphify version change) and reported by the freshness check and doctor until it is accepted.
# shellcheck disable=SC2015  # A && pass || fail is the intentional test-assert idiom
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="$HERE/check-graph-freshness.sh"
FAILS=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1"; FAILS=$((FAILS+1)); }

WS="$(mktemp -d "${TMPDIR:-/tmp}/test-graph-size-floor.XXXXXX")" || exit 1; trap 'rm -rf "$WS"' EXIT
export TMPDIR="$WS/tmp"; mkdir -p "$TMPDIR"
export HOME="$WS/home"; mkdir -p "$HOME/.himmel" "$HOME/.claude"
printf '{"graphify":{"semantic_api_ok":true}}\n' > "$HOME/.himmel/config.json"
export GRAPHIFY_LEDGER="$WS/egress.jsonl" CADENCE_ALERT_SEND_CMD=true CADENCE_ALERT_FILE="$WS/alerts.log" \
  CADENCE_ALERT_DEDUPE_DIR="$WS/dedupe" CADENCE_ALERT_SEND_FAILED_MARK="$WS/alert-failed"
unset HIMMEL_CONFIG_DIR HIMMEL_CONFIG_AUDIT_DIR HIMMEL_LUNA_CONFIG_PATH GRAPHIFY_OUT GRAPHIFY_PROMOTE_MIN_RETAIN_PCT
unset OLLAMA_HOST OLLAMA_BASE_URL OLLAMA_MODEL
unset "${!ANTHROPIC_@}" "${!CLAUDE_CODE_USE_@}" "${!LQ_API_@}"

BIN="$WS/bin"; mkdir -p "$BIN"
printf '#!/usr/bin/env bash\necho called >> "%s"\nexit 1\n' "$WS/claude-called" > "$BIN/claude"
cat > "$BIN/graphify" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  --version) echo "graphify 0.9.0"; exit 0 ;;
  update) target="$2"; n="$STUB_NODES" ;;
  cluster-only) target="$2"; n="" ;;
  *) target="$1"; n="" ;;
esac
mkdir -p "$target/graphify-out"
python3 - "$target" "$n" <<'PY'
import json, os, sys
root, n = sys.argv[1], sys.argv[2]
if n:
    nodes = [{"id": "n%d" % i, "label": "fn%d" % i, "source_file": "code.py", "_origin": "ast"} for i in range(int(n))]
else:
    nodes = [{"id": "sem-%s" % f, "label": "sem %s" % f, "source_file": "notes/%s" % f}
             for f in sorted(os.listdir(os.path.join(root, "notes"))) if f.endswith(".md")]
json.dump({"nodes": nodes, "links": []}, open(os.path.join(root, "graphify-out", "graph.json"), "w"))
PY
printf '# Graph Report - X\n\n## Summary\n- 1 nodes\n\n## God Nodes\n1. `Core` - 1 edges\n' > "$target/graphify-out/GRAPH_REPORT.md"
STUB
chmod +x "$BIN/claude" "$BIN/graphify"
export PATH="$BIN:$PATH"

write_graph() {
  python3 -c 'import json,sys
json.dump({"nodes": [{"id": "n%d" % i, "label": "fn%d" % i, "source_file": "notes/a.md", "_origin": "ast"} for i in range(int(sys.argv[2]))], "links": []}, open(sys.argv[1], "w"))' "$1" "$2"
}
count() { python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["nodes"]))' "$1" 2>/dev/null; }
last_good() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["nodes"])' "$1/.graphify_size.json" 2>/dev/null || echo none; }
corpus_from_older_graphify() {
  mkdir -p "$1/notes" "$1/graphify-out"
  printf '# a\ncontent\n' > "$1/notes/a.md"
  write_graph "$1/graphify-out/graph.json" "$2"
  printf '0.0.1\n' > "$1/graphify-out/.graphify_promoted_version"
}
refresh() {
  GRAPHIFY_MAP_BIN="$BIN/graphify" bash "$HERE/refresh-graph-map.sh" --name "$1" --corpus-root "$2" \
    --backend ollama --maps-dir "$WS/maps" --title "$1 Map" --slug "$1-map" --corpus-tag "$1" 2>&1
}
mkdir -p "$WS/maps"

echo "== promote after a graphify version change =="
corpus_from_older_graphify "$WS/cut" 30
out=$(refresh cut "$WS/cut"); rc=$?
{ [ "$rc" -ne 0 ] && [ "$(count "$WS/cut/graphify-out/graph.json")" = 30 ]; } \
  && pass "P1 a graph below the floor is refused and the live graph stays" \
  || fail "P1 expected a refusal with 30 live nodes (rc=$rc nodes=$(count "$WS/cut/graphify-out/graph.json")): $out"
{ grep -qF '0.0.1 -> 0.9.0' <<< "$out" && grep -qF 'GRAPHIFY_PROMOTE_MIN_RETAIN_PCT' <<< "$out"; } \
  && pass "P2 the refusal names both versions and the override" || fail "P2 message: $out"
corpus_from_older_graphify "$WS/ok" 1
out=$(refresh ok "$WS/ok"); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(count "$WS/ok/graphify-out/graph.json")" = 1 ]; } \
  && pass "P3 control: a normal graph is promoted across the version change" \
  || fail "P3 expected a promote (rc=$rc): $out"
[ "$(last_good "$WS/ok/graphify-out")" = 1 ] && pass "P4 the promote records the node count" \
  || fail "P4 last good is $(last_good "$WS/ok/graphify-out"), want 1"

echo "== promote over a graph that already shrank =="
corpus_from_older_graphify "$WS/shr" 1
S="$WS/shr/graphify-out"
printf '{"nodes": 30, "at": "2026-01-01T00:00:00Z"}\n' > "$S/.graphify_size.json"
out=$(refresh shr "$WS/shr"); rc=$?
{ [ "$rc" -ne 0 ] && [ "$(last_good "$S")" = 30 ] && grep -q SHRUNK <<< "$(bash "$CHECK" --out "$S" 2>&1)"; } \
  && pass "L1 the promote is refused, the last good size stays and so does the warning" \
  || fail "L1 rc=$rc last good=$(last_good "$S"): $out"
accept="$(sed -n 's/.*run: \(bash .* --accept-size\).*/\1/p' <<< "$out")"
{ [ -n "$accept" ] && eval "$accept" >/dev/null 2>&1 && [ "$(last_good "$S")" = 1 ]; } \
  && pass "L2 the command the refusal names records the new size" || fail "L2 command '$accept' last good=$(last_good "$S")"
out=$(refresh shr "$WS/shr"); rc=$?
{ [ -n "$accept" ] && [ "$rc" -eq 0 ] && ! grep -q SHRUNK <<< "$(bash "$CHECK" --out "$S" 2>&1)"; } \
  && pass "L3 after it the promote goes through and the warning is gone" || fail "L3 rc=$rc: $out"
corpus_from_older_graphify "$WS/wiped" 1
rm -f "$WS/wiped/graphify-out/graph.json"
printf '{"nodes": 30, "at": "2026-01-01T00:00:00Z"}\n' > "$WS/wiped/graphify-out/.graphify_size.json"
out=$(refresh wiped "$WS/wiped"); rc=$?
{ [ "$rc" -ne 0 ] && [ ! -e "$WS/wiped/graphify-out/graph.json" ] && [ "$(last_good "$WS/wiped/graphify-out")" = 30 ]; } \
  && pass "L4 a wiped live graph is not replaced by a small one" || fail "L4 rc=$rc: $out"
corpus_from_older_graphify "$WS/grew" 1
printf '# b\ncontent\n' > "$WS/grew/notes/b.md"
printf '{"nodes": 1, "at": "2026-01-01T00:00:00Z"}\n' > "$WS/grew/graphify-out/.graphify_size.json"
out=$(refresh grew "$WS/grew"); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(last_good "$WS/grew/graphify-out")" = 2 ]; } \
  && pass "L5 control: a graph that grew is promoted and recorded" \
  || fail "L5 rc=$rc last good=$(last_good "$WS/grew/graphify-out"): $out"
corpus_from_older_graphify "$WS/gone" 1
git -C "$WS/gone" init -q; git -C "$WS/gone" add notes
S="$WS/gone/graphify-out"
python3 -c 'import json,sys
g = json.load(open(sys.argv[1]))
g["nodes"] += [{"id": "g%d" % i, "label": "old%d" % i, "source_file": "notes/gone.md", "_origin": "ast"} for i in range(29)]
json.dump(g, open(sys.argv[1], "w"))' "$S/graph.json"
printf '{"nodes": 30, "at": "2026-01-01T00:00:00Z"}\n' > "$S/.graphify_size.json"
out=$(refresh gone "$WS/gone"); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(last_good "$S")" = 1 ]; } \
  && pass "L6 the nodes of a deleted file come off the last good size" || fail "L6 rc=$rc last good=$(last_good "$S"): $out"

echo "== ast-update =="
AC="$WS/ast"; mkdir -p "$AC"; printf 'x = 1\n' > "$AC/code.py"
out=$(STUB_NODES=40 bash "$HERE/ast-update.sh" "$AC" 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(last_good "$AC/graphify-out")" = 40 ]; } \
  && pass "A1 a good run records the node count" || fail "A1 rc=$rc last good=$(last_good "$AC/graphify-out"): $out"
out=$(STUB_NODES=10 bash "$HERE/ast-update.sh" "$AC" 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(count "$AC/graphify-out/graph.json")" = 10 ] && [ "$(last_good "$AC/graphify-out")" = 40 ]; } \
  && pass "A2 a run below the floor does not become the last good count" \
  || fail "A2 rc=$rc nodes=$(count "$AC/graphify-out/graph.json") last good=$(last_good "$AC/graphify-out"): $out"
out=$(STUB_NODES=38 bash "$HERE/ast-update.sh" "$AC" 2>&1); rc=$?
[ "$(last_good "$AC/graphify-out")" = 38 ] && pass "A3 a run above the floor moves the last good count" \
  || fail "A3 last good is $(last_good "$AC/graphify-out"), want 38 (rc=$rc): $out"

echo "== freshness check =="
C="$WS/chk"; O="$C/graphify-out"; mkdir -p "$O" "$C/notes"; printf '# a\n' > "$C/notes/a.md"
printf '{"notes/a.md": {"mtime": 0}}\n' > "$O/manifest.json"; printf '%s\n' "$C" > "$O/.graphify_root"
write_graph "$O/graph.json" 100
out=$(bash "$CHECK" --out "$O" 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && ! grep -q SHRUNK <<< "$out"; } && pass "C1 no last size yet is not a finding" || fail "C1 rc=$rc: $out"
out=$(bash "$CHECK" --out "$O" --accept-size 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(last_good "$O")" = 100 ]; } && pass "C2 --accept-size records the present count" || fail "C2 rc=$rc: $out"
write_graph "$O/graph.json" 90
out=$(bash "$CHECK" --out "$O" 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && ! grep -q SHRUNK <<< "$out"; } && pass "C3 a count at the floor gives no finding" || fail "C3 rc=$rc: $out"
write_graph "$O/graph.json" 7
out=$(bash "$CHECK" --out "$O" 2>&1); rc=$?
{ [ "$rc" -eq 1 ] && grep -q 'SHRUNK .* 7 nodes.* 100' <<< "$out" && grep -qF -- '--accept-size' <<< "$out"; } \
  && pass "C4 a graph cut by hand is reported with both numbers and the accept command" || fail "C4 rc=$rc: $out"
out=$(GRAPHIFY_PROMOTE_MIN_RETAIN_PCT=5 bash "$CHECK" --out "$O" 2>&1); rc=$?
[ "$rc" -eq 0 ] && pass "C5 the existing retain setting is the floor" || fail "C5 rc=$rc: $out"

echo "== doctor C33 =="
doctor() {
  HANDOVER_DIR="$WS/handover" CLAUDE_DIR="$HOME/.claude" HIMMEL_DOCTOR_GRAPH_OUT="$O" \
    bash "$HERE/../himmel-doctor.sh" --only C33 --no-color 2>&1
}
mkdir -p "$WS/handover"
out=$(doctor)
{ grep -q 'WARN C33-graph-size' <<< "$out" && grep -q ' 7 nodes.* 100' <<< "$out" && grep -qF -- '--accept-size' <<< "$out"; } \
  && pass "D1 doctor warns with both numbers and what to do" || fail "D1: $out"
rm -f "$O/graph.json"
out=$(doctor)
grep -q 'WARN C33-graph-size.* 0 nodes' <<< "$out" && pass "D2 a wiped graph is warned as 0 nodes" || fail "D2: $out"
out=$(bash "$CHECK" --out "$O" --accept-size 2>&1); rc=$?
{ [ "$rc" -ne 0 ] && [ "$(last_good "$O")" = 100 ]; } && pass "D3 a missing graph cannot be accepted" || fail "D3 rc=$rc: $out"
write_graph "$O/graph.json" 7
bash "$CHECK" --out "$O" --accept-size >/dev/null 2>&1
out=$(doctor)
{ grep -q 'C33-graph-stale' <<< "$out" && ! grep -q 'C33-graph-size' <<< "$out"; } \
  && pass "D4 after the accept command the warning is gone" || fail "D4: $out"

[ ! -e "$WS/claude-called" ] && pass "S1 no claude was started" || fail "S1 the stand-in claude was called"
if [ "$FAILS" -ne 0 ]; then echo "$FAILS FAILURES"; exit 1; fi
echo "ALL PASS"
