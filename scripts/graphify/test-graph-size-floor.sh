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

WS="$(mktemp -d "${TMPDIR:?}/test-graph-size-floor.XXXXXX")" || exit 1; trap 'rm -rf "$WS"' EXIT
export TMPDIR="$WS/tmp"; mkdir -p "$TMPDIR"
export HOME="$WS/home"; mkdir -p "$HOME/.himmel" "$HOME/.claude"
printf '{"graphify":{"semantic_api_ok":true}}\n' > "$HOME/.himmel/config.json"
export GRAPHIFY_LEDGER="$WS/egress.jsonl" CADENCE_ALERT_SEND_CMD=true CADENCE_ALERT_FILE="$WS/alerts.log" \
  CADENCE_ALERT_DEDUPE_DIR="$WS/dedupe" CADENCE_ALERT_SEND_FAILED_MARK="$WS/alert-failed"
unset HIMMEL_CONFIG_DIR HIMMEL_CONFIG_AUDIT_DIR HIMMEL_LUNA_CONFIG_PATH GRAPHIFY_OUT GRAPHIFY_PROMOTE_MIN_RETAIN_PCT STUB_EMPTY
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
    if os.environ.get("STUB_EMPTY"):
        nodes = []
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
corpus_from_older_graphify "$WS/single" 1
out=$(STUB_EMPTY=1 refresh single "$WS/single"); rc=$?
{ [ "$rc" -ne 0 ] && grep -q 'REFUSING to promote.*nodes 1 -> 0' <<< "$out" && [ "$(count "$WS/single/graphify-out/graph.json")" = 1 ]; } \
  && pass "P5 an empty graph does not replace a graph of 1 node" \
  || fail "P5 rc=$rc nodes=$(count "$WS/single/graphify-out/graph.json"): $out"
out=$(STUB_EMPTY=1 GRAPHIFY_PROMOTE_MIN_RETAIN_PCT=0 refresh single "$WS/single"); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(count "$WS/single/graphify-out/graph.json")" = 0 ]; } \
  && pass "P6 a retain setting of 0 promotes an empty graph" \
  || fail "P6 rc=$rc nodes=$(count "$WS/single/graphify-out/graph.json"): $out"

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
chk=$(bash "$CHECK" --out "$S" 2>&1); crc=$?
{ [ -n "$accept" ] && [ "$rc" -eq 0 ] && [ "$crc" -eq 0 ] && ! grep -q SHRUNK <<< "$chk"; } \
  && pass "L3 after it the promote goes through and the warning is gone" || fail "L3 rc=$rc check rc=$crc: $out $chk"
corpus_from_older_graphify "$WS/wiped" 1
rm -f "$WS/wiped/graphify-out/graph.json"
printf '{"nodes": 30, "at": "2026-01-01T00:00:00Z"}\n' > "$WS/wiped/graphify-out/.graphify_size.json"
out=$(refresh wiped "$WS/wiped"); rc=$?
{ [ "$rc" -ne 0 ] && grep -q 'there is no readable live graph' <<< "$out" && [ ! -e "$WS/wiped/graphify-out/graph.json" ] && [ "$(last_good "$WS/wiped/graphify-out")" = 30 ]; } \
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

corpus_from_older_graphify "$WS/bad" 1
S="$WS/bad/graphify-out"
printf 'not json\n' > "$S/.graphify_size.json"
out=$(refresh bad "$WS/bad"); rc=$?
{ [ "$rc" -ne 0 ] && grep -q 'REFUSING to promote.*size record' <<< "$out" && [ "$(cat "$S/.graphify_size.json")" = 'not json' ]; } \
  && pass "L7 an unreadable size record refuses the promote" || fail "L7 rc=$rc: $out"
corpus_from_older_graphify "$WS/badgone" 1
S="$WS/badgone/graphify-out"
rm -f "$S/graph.json"; printf 'not json\n' > "$S/.graphify_size.json"
out=$(refresh badgone "$WS/badgone"); rc=$?
{ [ "$rc" -ne 0 ] && grep -q 'REFUSING to promote.*remove .*/badgone/graphify-out/\.graphify_size\.json' <<< "$out"; } \
  && pass "L8 with no graph to accept, the refusal says to remove the record" || fail "L8 rc=$rc: $out"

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

AC2="$WS/ast2"; mkdir -p "$AC2/graphify-out"; printf 'x = 1\n' > "$AC2/code.py"
write_graph "$AC2/graphify-out/graph.json" 40
out=$(STUB_NODES=10 bash "$HERE/ast-update.sh" "$AC2" 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(count "$AC2/graphify-out/graph.json")" = 10 ] && [ "$(last_good "$AC2/graphify-out")" = 40 ]; } \
  && pass "A4 with no record yet, the count before the rebuild is recorded" \
  || fail "A4 rc=$rc nodes=$(count "$AC2/graphify-out/graph.json") last good=$(last_good "$AC2/graphify-out"): $out"
printf 'not json\n' > "$AC2/graphify-out/.graphify_size.json"
out=$(STUB_NODES=10 bash "$HERE/ast-update.sh" "$AC2" 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(cat "$AC2/graphify-out/.graphify_size.json")" = 'not json' ] && grep -q 'size record.*cannot be read' <<< "$out"; } \
  && pass "A5 a run leaves an unreadable size record as it is and says so" || fail "A5 rc=$rc: $out"

AC3="$WS/ast3"; mkdir -p "$AC3/graphify-out" "$WS/nowrite"; printf 'x = 1\n' > "$AC3/code.py"
write_graph "$AC3/graphify-out/graph.json" 40
printf '#!/usr/bin/env bash\ncase "$*" in *"graph-size.py record"*) exit 1 ;; esac\nexec "%s" "$@"\n' \
  "$(command -v python3)" > "$WS/nowrite/python3"
chmod +x "$WS/nowrite/python3"
out=$(PATH="$WS/nowrite:$PATH" STUB_NODES=10 bash "$HERE/ast-update.sh" "$AC3" 2>&1); rc=$?
{ [ "$rc" -eq 5 ] && [ "$(count "$AC3/graphify-out/graph.json")" = 40 ]; } \
  && pass "A6 when the first record cannot be written, nothing is rebuilt" \
  || fail "A6 rc=$rc nodes=$(count "$AC3/graphify-out/graph.json"): $out"
AC4="$WS/ast4"; mkdir -p "$AC4/graphify-out"; printf 'x = 1\n' > "$AC4/code.py"
printf '{"nodes": {}, "links": []}\n' > "$AC4/graphify-out/graph.json"
out=$(STUB_NODES=10 bash "$HERE/ast-update.sh" "$AC4" 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(count "$AC4/graphify-out/graph.json")" = 10 ] && [ "$(last_good "$AC4/graphify-out")" = none ]; } \
  && pass "A7 after a graph whose nodes are not a list, the run records no size" \
  || fail "A7 rc=$rc nodes=$(count "$AC4/graphify-out/graph.json") last good=$(last_good "$AC4/graphify-out"): $out"
AC5="$WS/ast5"; mkdir -p "$AC5/graphify-out" "$WS/nohelper"; printf 'x = 1\n' > "$AC5/code.py"
write_graph "$AC5/graphify-out/graph.json" 40
printf '#!/usr/bin/env bash\ncase "$*" in *"graph-size.py record"*) shift; exec "%s" "%s" "$@" ;; esac\nexec "%s" "$@"\n' \
  "$(command -v python3)" "$WS/absent/graph-size.py" "$(command -v python3)" > "$WS/nohelper/python3"
chmod +x "$WS/nohelper/python3"
out=$(PATH="$WS/nohelper:$PATH" STUB_NODES=10 bash "$HERE/ast-update.sh" "$AC5" 2>&1); rc=$?
{ [ "$rc" -eq 5 ] && [ "$(count "$AC5/graphify-out/graph.json")" = 40 ]; } \
  && pass "A8 with graph-size.py missing, a first rebuild is not started" \
  || fail "A8 rc=$rc nodes=$(count "$AC5/graphify-out/graph.json"): $out"
AC6="$WS/ast6"; mkdir -p "$AC6"; printf 'x = 1\n' > "$AC6/code.py"
STUB_NODES=10 bash "$HERE/ast-update.sh" "$AC6" >/dev/null 2>&1 || fail "A9 setup: the first run failed"
write_graph "$AC6/graphify-out/graph.json" 40
out=$(STUB_NODES=10 bash "$HERE/ast-update.sh" "$AC6" 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(count "$AC6/graphify-out/graph.json")" = 10 ] && [ "$(last_good "$AC6/graphify-out")" = 40 ]; } \
  && pass "A9 growth written by another writer raises the last good count before the rebuild" \
  || fail "A9 rc=$rc nodes=$(count "$AC6/graphify-out/graph.json") last good=$(last_good "$AC6/graphify-out"): $out"
AC7="$WS/ast7"; mkdir -p "$AC7"; printf 'x = 1\n' > "$AC7/code.py"
STUB_NODES=100 bash "$HERE/ast-update.sh" "$AC7" >/dev/null 2>&1 || fail "A10 setup: the first run failed"
write_graph "$AC7/graphify-out/graph.json" 90
out=$(STUB_NODES=81 bash "$HERE/ast-update.sh" "$AC7" 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(count "$AC7/graphify-out/graph.json")" = 81 ] && [ "$(last_good "$AC7/graphify-out")" = 100 ]; } \
  && pass "A10 two drops in one run do not lower the last good count" \
  || fail "A10 rc=$rc nodes=$(count "$AC7/graphify-out/graph.json") last good=$(last_good "$AC7/graphify-out"): $out"

echo "== the record file =="
R="$WS/rec"; mkdir -p "$R"; write_graph "$R/graph.json" 5; printf 'keep\n' > "$WS/victim"
out=$(bash -c 'ln -s "$1" "$2/.graphify_size.json.$$" && exec python3 "$3" record "$2"' _ "$WS/victim" "$R" "$HERE/graph-size.py" 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(cat "$WS/victim")" = keep ] && [ "$(last_good "$R")" = 5 ]; } \
  && pass "R1 a planted link at the old temp name is not written through" || fail "R1 rc=$rc victim=$(cat "$WS/victim"): $out"
R="$WS/mode"; mkdir -p "$R"; write_graph "$R/graph.json" 5
( umask 022; python3 "$HERE/graph-size.py" record "$R" ) >/dev/null 2>&1
mode=$(python3 -c 'import os,stat,sys; print(oct(stat.S_IMODE(os.stat(sys.argv[1]).st_mode)))' "$R/.graphify_size.json")
[ "$mode" = 0o644 ] && pass "R2 the record keeps the mode the umask gives" || fail "R2 mode=$mode"
R="$WS/fail"; mkdir -p "$R/.graphify_size.json"; write_graph "$R/graph.json" 5
out=$(python3 "$HERE/graph-size.py" record "$R" 2>&1); rc=$?
left=$(find "$R" -name '.graphify_size.json.*')
{ [ "$rc" -ne 0 ] && [ -z "$left" ]; } && pass "R3 a failed write leaves no temp file" || fail "R3 rc=$rc left=$left: $out"
R="$WS/pct"; mkdir -p "$R"; write_graph "$R/graph.json" 5
printf '{"nodes": 100, "at": "2026-01-01T00:00:00Z"}\n' > "$R/.graphify_size.json"
out=$(GRAPHIFY_PROMOTE_MIN_RETAIN_PCT=$'\xc2\xb2' python3 "$HERE/graph-size.py" check "$R" 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && grep -q 'floor 90% = 90' <<< "$out"; } \
  && pass "R4 a retain setting that is not ASCII digits falls back to 90" || fail "R4 rc=$rc: $out"
R="$WS/one"; mkdir -p "$R"; printf '{"nodes": 1, "at": "2026-01-01T00:00:00Z"}\n' > "$R/.graphify_size.json"
out=$(python3 "$HERE/graph-size.py" check "$R" 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && grep -q ' 0 nodes.* 1 ' <<< "$out"; } \
  && pass "R5 a record of 1 node and no graph is warned" || fail "R5 rc=$rc: $out"
R="$WS/badrec"; mkdir -p "$R"; write_graph "$R/graph.json" 5; printf 'not json\n' > "$R/.graphify_size.json"
out=$(python3 "$HERE/graph-size.py" check "$R" 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && grep -q 'size record .*/badrec/.graphify_size.json cannot be read.*check-graph-freshness.sh --accept-size' <<< "$out"; } \
  && pass "R6 check names an unreadable size record and the way out" || fail "R6 rc=$rc: $out"
out=$(bash "$CHECK" --out "$R" --accept-size 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(last_good "$R")" = 5 ]; } && pass "R7 --accept-size replaces an unreadable record" || fail "R7 rc=$rc: $out"
record_with() {
  python3 -c 'import os,runpy,sys
def no(*a): raise OSError("chmod by path")
if sys.argv[1] == "no-path-chmod": os.chmod = no
elif hasattr(os, "fchmod"): del os.fchmod
sys.argv = sys.argv[2:]
runpy.run_path(sys.argv[0], run_name="__main__")' "$1" "$HERE/graph-size.py" record "$2" 2>&1
}
R="$WS/fd"; mkdir -p "$R"; write_graph "$R/graph.json" 5
out=$(record_with no-path-chmod "$R"); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(last_good "$R")" = 5 ]; } \
  && pass "R8 the mode is set on the open file, never through the temp path" || fail "R8 rc=$rc: $out"
R="$WS/nofd"; mkdir -p "$R"; write_graph "$R/graph.json" 5
out=$(record_with no-fchmod "$R"); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(last_good "$R")" = 5 ]; } \
  && pass "R9 a Python without fchmod still writes the record" || fail "R9 rc=$rc: $out"
R="$WS/empty"; mkdir -p "$R"; write_graph "$R/graph.json" 0
python3 "$HERE/graph-size.py" record "$R" >/dev/null 2>&1
out=$(python3 "$HERE/graph-size.py" check "$R" 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(last_good "$R")" = 0 ] && [ -z "$out" ]; } \
  && pass "R10 an accepted graph of 0 nodes is not reported as shrunk" || fail "R10 rc=$rc: $out"
R="$WS/badnograph"; mkdir -p "$R"; printf 'not json\n' > "$R/.graphify_size.json"
out=$(python3 "$HERE/graph-size.py" check "$R" 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && grep -q 'no readable graph.*remove ' <<< "$out"; } \
  && pass "R11 with no graph to accept, check says to remove the record" || fail "R11 rc=$rc: $out"
R="$WS/notint"; mkdir -p "$R"; taken=""
for n in true 1.5 -1 '"5"'; do
  printf '{"nodes": %s}\n' "$n" > "$R/.graphify_size.json"
  python3 "$HERE/graph-size.py" last "$R" >/dev/null 2>&1; [ "$?" -eq 2 ] || taken="$taken $n"
done
[ -z "$taken" ] && pass "R12 only a count of 0 or more is a size record" || fail "R12 taken:$taken"
R="$WS/held"; mkdir -p "$R/.promote.lock"; write_graph "$R/graph.json" 5
printf '{"nodes": 100, "at": "2026-01-01T00:00:00Z"}\n' > "$R/.graphify_size.json"
out=$(bash "$CHECK" --out "$R" --accept-size 2>&1); rc=$?
{ [ "$rc" -ne 0 ] && [ "$(last_good "$R")" = 100 ] && [ -d "$R/.promote.lock" ]; } \
  && pass "R13 --accept-size writes nothing while a rebuild holds the lock" || fail "R13 rc=$rc last good=$(last_good "$R"): $out"
rmdir "$R/.promote.lock"
out=$(bash "$CHECK" --out "$R" --accept-size 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(last_good "$R")" = 5 ] && [ ! -e "$R/.promote.lock" ]; } \
  && pass "R14 with the lock free it records and lets the lock go" || fail "R14 rc=$rc: $out"
R="$WS/taken"; mkdir -p "$R" "$WS/takeover"; write_graph "$R/graph.json" 5
printf '#!/usr/bin/env bash\ncase "$*" in *"graph-size.py record"*) cp "%s/.promote.lock/owner" "%s/held-owner"; echo other > "%s/.promote.lock/owner" ;; esac\nexec "%s" "$@"\n' \
  "$R" "$WS" "$R" "$(command -v python3)" > "$WS/takeover/python3"
chmod +x "$WS/takeover/python3"
out=$(PATH="$WS/takeover:$PATH" bash "$CHECK" --out "$R" --accept-size 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && [ -s "$WS/held-owner" ] && [ "$(cat "$R/.promote.lock/owner" 2>/dev/null)" = other ]; } \
  && pass "R15 the lock is held while the size is written, and a lock taken over is left alone" \
  || fail "R15 rc=$rc owner=$(cat "$R/.promote.lock/owner" 2>/dev/null): $out"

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
mkdir -p "$WS/nocheck"
printf '#!/usr/bin/env bash\ncase "$*" in *"graph-size.py check"*) exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v python3)" > "$WS/nocheck/python3"
chmod +x "$WS/nocheck/python3"
out=$(PATH="$WS/nocheck:$PATH" doctor)
grep -q 'WARN C33-graph-size.*graph-size.py failed' <<< "$out" && pass "D5 doctor warns when the size helper fails" || fail "D5: $out"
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
