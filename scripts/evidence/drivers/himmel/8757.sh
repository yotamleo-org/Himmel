#!/usr/bin/env bash
# evidence: a code graph below 90 percent of its size is refused at promote also after a graphify version change, and a graph cut below its last good size is reported by the freshness check until the new size is accepted.
# verify: fix
# mutate: scripts/graphify/check-graph-freshness.sh::[ -z "$SHRUNK_MSG" ] || exit 1
# not-shown: the real graphify extraction and the real graph of this repository, a stand-in writes a small fixture graph; the search index half of the ticket (https://github.com/yotamleo-org/Himmel)
set -u

REFRESH="$PWD/scripts/graphify/refresh-graph-map.sh"
CHECK="$PWD/scripts/graphify/check-graph-freshness.sh"
[ -f "$REFRESH" ] || { echo "setup: refresh-graph-map.sh is absent"; exit 2; }
[ -f "$CHECK" ] || { echo "setup: check-graph-freshness.sh is absent"; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "setup: python3 is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-8757.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" TMPDIR="$w/tmp" GRAPHIFY_LEDGER="$w/egress.jsonl" CADENCE_ALERT_SEND_CMD=true \
  CADENCE_ALERT_FILE="$w/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$w/dedupe" CADENCE_ALERT_SEND_FAILED_MARK="$w/alert-failed"
export HIMMEL_CONFIG_DIR="$w/conf"
unset HIMMEL_CONFIG_AUDIT_DIR HIMMEL_LUNA_CONFIG_PATH GRAPHIFY_OUT GRAPHIFY_PROMOTE_MIN_RETAIN_PCT
unset OLLAMA_HOST OLLAMA_BASE_URL OLLAMA_MODEL
unset "${!ANTHROPIC_@}" "${!CLAUDE_CODE_USE_@}" "${!LQ_API_@}"
mkdir -p "$HOME" "$HIMMEL_CONFIG_DIR" "$TMPDIR" "$w/bin" "$w/maps" "$w/c/notes" "$w/c/graphify-out"
printf '{ "graphify": { "semantic_api_ok": true } }\n' > "$w/conf/config.json"
printf '#!/usr/bin/env bash\nexit 1\n' > "$w/bin/claude"
cat > "$w/bin/graphify" <<'STUB'
#!/usr/bin/env bash
case "$1" in --version) echo "graphify 0.9.0"; exit 0 ;; cluster-only) target="$2" ;; *) target="$1" ;; esac
out="$target/graphify-out"
mkdir -p "$out"
printf '{ "nodes": [ { "id": "sem", "source_file": "%s" } ], "links": [] }\n' notes/a.md > "$out/graph.json"
report="$out/GRAPH_REPORT.md"
printf '# Graph Report - X\n\n' > "$report"
printf '## Summary\n- 1 nodes\n' >> "$report"
STUB
chmod +x "$w/bin/claude" "$w/bin/graphify"
export PATH="$w/bin:$PATH"

write_graph() {
  python3 -c 'import json,sys
json.dump({"nodes": [{"id": "n%d" % i, "label": "fn%d" % i, "source_file": "notes/a.md"} for i in range(int(sys.argv[2]))], "links": []}, open(sys.argv[1], "w"))' "$1" "$2"
}
count() { python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["nodes"]))' "$1" 2>/dev/null; }

c="$w/c"; o="$c/graphify-out"; bad=""
printf '# a\ncontent\n' > "$c/notes/a.md"
write_graph "$o/graph.json" 30
printf '0.0.1\n' > "$o/.graphify_promoted_version"

echo "== promote of a 1 node graph over 30 nodes, graphify 0.0.1 -> 0.9.0 =="
GRAPHIFY_MAP_BIN="$w/bin/graphify" bash "$REFRESH" --name ev --corpus-root "$c" --backend ollama \
  --maps-dir "$w/maps" --title "ev Map" --slug ev-map --corpus-tag ev > "$w/promote.log" 2>&1
rc=$?
echo "exit=$rc live nodes=$(count "$o/graph.json")"
grep -E 'REFUSING|shrink guard|promote graph' "$w/promote.log" | sed "s|$w|<scratch>|g"
[ "$rc" -ne 0 ] && grep -q 'REFUSING to promote' "$w/promote.log" && [ "$(count "$o/graph.json")" = 30 ] || bad="$bad promoted-shrunken"

echo "== check: accept 100 nodes, cut to 7, accept again =="
printf '{"notes/a.md": {"mtime": 0}}\n' > "$o/manifest.json"
printf '%s\n' "$c" > "$o/.graphify_root"
write_graph "$o/graph.json" 100
bash "$CHECK" --out "$o" --accept-size > "$w/accept.log" 2>&1 || bad="$bad no-accept-command"
write_graph "$o/graph.json" 7
bash "$CHECK" --out "$o" > "$w/cut.log" 2>&1
rc=$?
echo "cut: exit=$rc"
sed "s|$w|<scratch>|g" "$w/cut.log" | grep -E 'SHRUNK|accept-size|OK' | sed "s|$PWD|<repo>|g"
[ "$rc" -eq 1 ] && grep -q 'SHRUNK .* 7 nodes.* 100' "$w/cut.log" || bad="$bad cut-not-reported"
bash "$CHECK" --out "$o" --accept-size >/dev/null 2>&1
bash "$CHECK" --out "$o" > "$w/after.log" 2>&1
rc=$?
echo "after accept: exit=$rc"
[ "$rc" -eq 0 ] && ! grep -q SHRUNK "$w/after.log" || bad="$bad still-reported-after-accept"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
