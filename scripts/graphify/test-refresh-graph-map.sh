#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# suite-sandbox: git-overlay
# Hermetic test for refresh-graph-map.sh — stubs graphify (GRAPHIFY_MAP_BIN), no
# network, no real vault. Run: bash scripts/graphify/test-refresh-graph-map.sh
# shellcheck disable=SC2015  # A && pass || fail is the intentional test-assert idiom (pass/fail echo, always rc 0)
# shellcheck disable=SC2016  # the heredoc report fixture is literal on purpose (no expansion wanted)
set -u
export HIMMEL_BILLED_OK=1
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
. "$HERE/../lib/portable-timeout.sh"
SCRIPT="$HERE/refresh-graph-map.sh"
FAILS=0
SKIPS=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1"; FAILS=$((FAILS+1)); }
skip() { echo "  SKIP: $1"; SKIPS=$((SKIPS+1)); }

WS="$(mktemp -d "${TMPDIR:-/tmp}/test-refresh-graph-map.XXXXXX")" || exit 1; trap '[ ! -d "$WS/walk-wt" ] || git -C "$HERE" worktree remove --force "$WS/walk-wt" >/dev/null 2>&1; rm -rf "$WS"' EXIT
export TMPDIR="$WS/tmp"; mkdir -p "$TMPDIR"
export GRAPHIFY_LEDGER="$WS/graphify-egress.jsonl"
export HIMMEL_ROUTE_LEDGER="$WS/route-ledger.jsonl" ROUTE_ASK_LOG="$WS/route-asks"
unset ANTHROPIC_BASE_URL
unset OLLAMA_HOST OLLAMA_BASE_URL OLLAMA_MODEL
HERMETIC_HOME="$WS/hermetic-home"; mkdir -p "$HERMETIC_HOME/.claude"
printf 'test-subscription-auth\n' > "$HERMETIC_HOME/.claude/.credentials.json"
printf '{}\n' > "$HERMETIC_HOME/.claude/settings.json"
export HOME="$HERMETIC_HOME"
pub_home() { mkdir -p "$1/.himmel"; printf '{"graphify":{"semantic_api_ok":true}}\n' > "$1/.himmel/config.json"; }
pub_home "$HERMETIC_HOME"
unset HIMMEL_CONFIG_DIR HIMMEL_CONFIG_AUDIT_DIR HIMMEL_LUNA_CONFIG_PATH
unset "${!ANTHROPIC_@}" "${!anthropic_@}" "${!CLAUDE_CODE_USE_@}" "${!claude_code_use_@}" "${!LQ_API_@}"
ALERT_SENT="$WS/alert-sent.log"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> "%s"\n' "$ALERT_SENT" > "$WS/alert-send"; chmod +x "$WS/alert-send"
export CADENCE_ALERT_SEND_CMD="$WS/alert-send" CADENCE_ALERT_FILE="$WS/cadence-alerts.log" \
  CADENCE_ALERT_DEDUPE_DIR="$WS/alert-dedupe" CADENCE_ALERT_SEND_FAILED_MARK="$WS/alert-send-failed"
touch_ago() { local s="$1"; shift; touch "$@" && python3 -c 'import os,sys,time; t=time.time()-int(sys.argv[1]); [os.utime(f,(t,t)) for f in sys.argv[2:]]' "$s" "$@"; }
alert_reset() { rm -rf "$CADENCE_ALERT_DEDUPE_DIR" "$CADENCE_ALERT_FILE" "$ALERT_SENT"; }
alert_lines() { if [ -f "$CADENCE_ALERT_FILE" ]; then grep -c 'graph-subscription-' "$CADENCE_ALERT_FILE"; else echo 0; fi; }
alert_sends() { if [ -f "$ALERT_SENT" ]; then grep -c 'graph-subscription-' "$ALERT_SENT"; else echo 0; fi; }
export CADENCE_USAGE_SKIP_REFRESH=1
export CADENCE_USAGE_CACHE="$WS/no-bank-cache.json"
unset CLAUDE_USAGE_CACHE CLAUDE_ACCOUNT_CONFIG
export GIT_AUTHOR_NAME="himmel test" GIT_AUTHOR_EMAIL="test@himmel.invalid"
export GIT_COMMITTER_NAME="himmel test" GIT_COMMITTER_EMAIL="test@himmel.invalid"
CORPUS="$WS/vault"; mkdir -p "$CORPUS/notes"; printf '# n\ncontent\n' > "$CORPUS/notes/a.md"
MAPS="$WS/vault/60-Maps"; mkdir -p "$MAPS"

REPORT_FIXTURE='# Graph Report - X

## Summary
- 42 nodes · 30 edges · 5 communities (5 shown)

## God Nodes (most connected - your core abstractions)
1. `Core` - 9 edges

## Surprising Connections (you probably didn'"'"'t know these)
- `A` --references--> `B`  [INFERRED]

## Communities (5 total)

### Community 0 - "Alpha"
Cohesion: 0.06
Nodes (20): a, b (+18 more)
'

BIN="$WS/bin"; mkdir -p "$BIN"
cat > "$BIN/graphify" <<STUB
#!/usr/bin/env bash
# args: either "<path> --update ..." or "cluster-only <path> ..."
# When GRAPHIFY_CALL_LOG is set, append the full arg line of every invocation
# (one per line) so a test can assert what flags reached graphify (T21 uses this
# to verify GRAPHIFY_MAX_CONCURRENCY is wired to --max-concurrency, and that an
# invalid value fails BEFORE any extraction call).
[ -n "\$GRAPHIFY_CALL_LOG" ] && printf '%s\n' "\$*" >> "\$GRAPHIFY_CALL_LOG"
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$BIN/graphify"
export PATH="$BIN:$PATH"
export GRAPHIFY_MAP_BIN="$BIN/graphify"

SCRATCH_PARENT="$WS/scratch"; mkdir -p "$SCRATCH_PARENT"
printf 'KEEP' > "$SCRATCH_PARENT/unrelated.txt"
out=$( bash "$SCRIPT" --name luna --corpus-root "$CORPUS" --backend claude-cli \
  --maps-dir "$MAPS" --title "Graphify Luna Map" --slug graphify-luna-map --corpus-tag luna \
  --scratch "$SCRATCH_PARENT" 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || { fail "full run exit 0 (got $rc): $out"; }
[ -f "$MAPS/graphify-luna-map.md" ] || fail "MOC published to maps-dir"
[ -f "$CORPUS/graphify-out/graph.json" ] || fail "graph.json promoted to repo-local graphify-out"
grep -q "type: moc" "$MAPS/graphify-luna-map.md" 2>/dev/null && pass "T1 published MOC has moc frontmatter" || fail "T1 MOC frontmatter"
grep -q "graph_nodes: 42" "$MAPS/graphify-luna-map.md" 2>/dev/null && pass "T1 MOC carries parsed stats" || fail "T1 stats"
grep -q "Alpha" "$MAPS/graphify-luna-map.md" 2>/dev/null && pass "T1 MOC carries community" || fail "T1 community"
ls "$SCRATCH_PARENT"/graphify-refresh-* >/dev/null 2>&1 && fail "owned scratch subdir left behind" || pass "T1 owned scratch subdir cleaned"
[ -f "$SCRATCH_PARENT/unrelated.txt" ] && pass "T1 scratch-parent unrelated data preserved" || fail "T1 clobbered unrelated data in scratch parent"

LOGBIN="$WS/logbin"; mkdir -p "$LOGBIN"
BACKEND_LOG="$WS/backend.log"; : > "$BACKEND_LOG"
cat > "$LOGBIN/graphify" <<STUB
#!/usr/bin/env bash
# Log argv ONE-PER-LINE (CodeRabbit): preserves argument boundaries so the
# assertion can check the exact token after --backend (a joined-string grep
# would let --backend claude-cli satisfy a "--backend claude" substring match).
printf '%s\n' "\$@" >> "$BACKEND_LOG"
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$LOGBIN/graphify"
DCORPUS="$WS/dvault"; mkdir -p "$DCORPUS/notes"; printf '# n\ncontent\n' > "$DCORPUS/notes/a.md"
DMAPS="$WS/dmaps"; mkdir -p "$DMAPS"
out=$( GRAPHIFY_MAP_BIN="$LOGBIN/graphify" bash "$SCRIPT" --name dtest --corpus-root "$DCORPUS" \
  --maps-dir "$DMAPS" --title "D" --slug d-map --corpus-tag dtest --backend claude-cli 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T1b explicit claude-cli run exit 0 (got $rc): $out"
got_backend=$(awk 'prev=="--backend"{print; exit} {prev=$0}' "$BACKEND_LOG")
[ "$got_backend" = "claude-cli" ] && pass "T1b an explicit claude-cli reaches graphify as exactly claude-cli" || fail "T1b explicit claude-cli not exactly claude-cli (got: '$got_backend')"
[ "$got_backend" != "deepseek" ] && pass "T1b default no longer deepseek" || fail "T1b default still uses deepseek"

T1C_BIN="$WS/bin-t1c"; mkdir -p "$T1C_BIN"
cat > "$T1C_BIN/graphify" <<STUB
#!/usr/bin/env bash
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
if [ "\$1" = "cluster-only" ]; then
  echo "CLUSTER-ONLY-RAN" >&2
else
  echo "UPDATE-RAN" >&2
  cat > "\$target/graphify-out/graph.json" <<'GJSON'
{"nodes":[{"id":"doc_x","label":"foo.mjs router","source_file":"docs/x.md","file_type":"concept"},{"id":"scripts_foo","label":"foo.mjs","source_file":"scripts/foo.mjs","file_type":"code","source_location":"L1"}],"links":[]}
GJSON
fi
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$T1C_BIN/graphify"
T1C_CORPUS="$WS/t1c-vault"; mkdir -p "$T1C_CORPUS/notes"; printf '# n\ncontent\n' > "$T1C_CORPUS/notes/a.md"
T1C_MAPS="$WS/t1c-maps"; mkdir -p "$T1C_MAPS"

echo "T1c: harden-graph runs between --update and cluster-only"
out=$( GRAPHIFY_MAP_BIN="$T1C_BIN/graphify" bash "$SCRIPT" --name t1c --corpus-root "$T1C_CORPUS" --backend claude-cli \
  --maps-dir "$T1C_MAPS" --title T1C --slug t1c-map --corpus-tag t1c 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T1c harden-wiring run exit 0 (got $rc): $out"
upd_line=$(grep -n "^UPDATE-RAN$" <<<"$out" | head -1 | cut -d: -f1)
harden_line=$(grep -n "^harden-graph:" <<<"$out" | head -1 | cut -d: -f1)
cluster_line=$(grep -n "^CLUSTER-ONLY-RAN$" <<<"$out" | head -1 | cut -d: -f1)
if [ -n "$upd_line" ] && [ -n "$harden_line" ] && [ -n "$cluster_line" ] \
   && [ "$upd_line" -lt "$harden_line" ] && [ "$harden_line" -lt "$cluster_line" ]; then
  pass "T1c harden-graph runs between --update and cluster-only"
else
  fail "T1c ordering wrong (update=$upd_line harden=$harden_line cluster=$cluster_line): $out"
fi
grep -q '"hardened": "doc-label-names-code-file"' "$T1C_CORPUS/graphify-out/graph.json" 2>/dev/null \
  && pass "T1c promoted graph.json carries the harden bridge edge (survived cluster-only)" \
  || fail "T1c bridge edge missing from promoted graph.json"

echo "T1d: --no-update skips harden-graph entirely"
rm -f "$T1C_MAPS/t1c-map.md"
out=$( GRAPHIFY_MAP_BIN="$T1C_BIN/graphify" bash "$SCRIPT" --name t1c --corpus-root "$T1C_CORPUS" \
  --maps-dir "$T1C_MAPS" --title T1C --slug t1c-map --no-update 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T1d no-update run exit 0 (got $rc): $out"
grep -q "^harden-graph:" <<<"$out" && fail "T1d --no-update must not invoke harden-graph.py" || pass "T1d --no-update skips harden-graph.py"

printf 'SENTINEL-EXISTING' > "$CORPUS/graphify-out/graph.json"
printf '# t2 added\nadded between T1 stamp and no-update\n' > "$CORPUS/notes/t2-added.md"
rm -f "$MAPS/graphify-luna-map.md"
out=$( bash "$SCRIPT" --name luna --corpus-root "$CORPUS" --maps-dir "$MAPS" \
  --title "Graphify Luna Map" --slug graphify-luna-map --no-update 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "no-update exit 0 (got $rc): $out"
[ -f "$MAPS/graphify-luna-map.md" ] && pass "T2 no-update republishes MOC" || fail "T2 no-update MOC"
grep -q "SENTINEL-EXISTING" "$CORPUS/graphify-out/graph.json" 2>/dev/null && pass "T2 no-update leaves graph.json untouched" || fail "T2 graph.json clobbered under --no-update"
if grep -q "t2-added.md" "$CORPUS/graphify-out/manifest.json" 2>/dev/null; then
  fail "T2/F4 --no-update re-stamped manifest (gained t2-added.md)"
else
  pass "T2/F4 --no-update did not re-stamp manifest"
fi

rm -f "$MAPS/graphify-luna-map.md"
NODE_DIR="$(dirname "$(command -v node)")"
out=$( env -u GRAPHIFY_MAP_BIN PATH="$NODE_DIR:/usr/bin:/bin" bash "$SCRIPT" --name luna --corpus-root "$CORPUS" \
  --maps-dir "$MAPS" --title "Graphify Luna Map" --slug graphify-luna-map --no-update 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && [ -f "$MAPS/graphify-luna-map.md" ] && pass "T2c no-update publishes without graphify on PATH" || fail "T2c no-update needs graphify (rc=$rc): $out"

rm -f "$CORPUS/graphify-out/GRAPH_REPORT.md"
bash "$SCRIPT" --name luna --corpus-root "$CORPUS" --maps-dir "$MAPS" \
  --title T --slug graphify-luna-map --no-update >/dev/null 2>&1
[ "$?" -eq 1 ] && pass "T3 missing report under --no-update exits 1" || fail "T3 missing report exit code"

bash "$SCRIPT" --name luna >/dev/null 2>&1
[ "$?" -eq 1 ] && pass "T4 missing flags exits 1" || fail "T4 usage exit code"

T4B_BIN="$WS/t4b-bin"; mkdir -p "$T4B_BIN"
printf '#!/usr/bin/env bash\necho called >> "%s/t4b-calls"\nexit 0\n' "$WS" > "$T4B_BIN/graphify"; chmod +x "$T4B_BIN/graphify"
rm -f "$WS/t4b-calls"
out=$( env -u HIMMEL_API_LANE -u HIMMEL_API_ACCOUNT GRAPHIFY_MAP_BIN="$T4B_BIN/graphify" bash "$SCRIPT" --name luna --corpus-root "$CORPUS" \
  --maps-dir "$MAPS" --title T --slug graphify-luna-map 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && [[ "$out" == *"ERR refresh-graph-map: --backend claude-api needs HIMMEL_API_LANE=on"* ]] && [ ! -e "$WS/t4b-calls" ] \
  && pass "T4b default backend with the lane off refuses rc 2, graphify never called" || fail "T4b default backend with the lane off (rc=$rc): $out"

T4C="$WS/t4c"; mkdir -p "$T4C/bin" "$T4C/sub"
cat > "$T4C/bin/graphify" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$T4C/graphify-args"
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"
  printf 'PROMPT-T4C' | claude -p --output-format json --no-session-persistence --model sonnet >> "$T4C/graphify-got" || exit 7
fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
cat > "$T4C/lane" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" > "$T4C/lane-args"
printf 'kind=%s tools=%s tools_set=%s fallback=%s\n' "\$HIMMEL_API_KIND" "\$HIMMEL_API_TOOLS" "\${HIMMEL_API_TOOLS+yes}" "\${HIMMEL_API_FALLBACK:-on}" > "$T4C/lane-env"
pwd > "$T4C/lane-cwd"
cat > "$T4C/lane-stdin"
printf '{"type":"result","is_error":false,"result":"LANE-ANSWER"}\n'
STUB
printf '#!/usr/bin/env bash\necho called >> "%s/sub/calls"\n' "$T4C" > "$T4C/sub/claude"
chmod +x "$T4C/bin/graphify" "$T4C/lane" "$T4C/sub/claude"
out=$( HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A HIMMEL_API_CREDIT_CONFIG="$T4C/no-config.json" GRAPHIFY_MAP_LANE_BIN="$T4C/lane" GRAPHIFY_MAP_BIN="$T4C/bin/graphify" \
  PATH="$T4C/sub:$PATH" bash "$SCRIPT" --name luna --corpus-root "$CORPUS" --backend claude-api \
  --maps-dir "$MAPS" --title "Graphify Luna Map" --slug graphify-luna-map --scratch "$T4C/scratch" 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && grep -q -- '--update --backend claude-cli' "$T4C/graphify-args" 2>/dev/null \
  && grep -q -- 'cluster-only .* --backend claude-cli' "$T4C/graphify-args" \
  && pass "T4c lane on: rc 0, graphify ran its claude-cli path for --update and cluster-only" || fail "T4c lane on (rc=$rc): $out / $(cat "$T4C/graphify-args" 2>&1)"
[ "$(cat "$T4C/lane-args" 2>/dev/null)" = "-p --model sonnet --permission-mode default --max-budget-usd 1.00 --effort high" ] \
  && [ "$(cat "$T4C/lane-env" 2>/dev/null)" = "kind=graphify tools= tools_set=yes fallback=off" ] && [ "$(cat "$T4C/lane-stdin" 2>/dev/null)" = "PROMPT-T4C" ] \
  && grep -q LANE-ANSWER "$T4C/graphify-got" 2>/dev/null && [ ! -e "$T4C/sub/calls" ] \
  && pass "T4c the chunk went through the lane (flags, kind graphify, tool-free, no subscription fallback, prompt on stdin), the subscription claude never ran" \
  || fail "T4c lane call: args '$(cat "$T4C/lane-args" 2>&1)' env '$(cat "$T4C/lane-env" 2>&1)' stdin '$(cat "$T4C/lane-stdin" 2>&1)' got '$(cat "$T4C/graphify-got" 2>&1)' sub '$(cat "$T4C/sub/calls" 2>&1)'"
t4c_shim="$(cat "$T4C/lane-cwd" 2>/dev/null)"
[ -n "$t4c_shim" ] && [ ! -e "$t4c_shim" ] && pass "T4c the shim dir is removed after the run" || fail "T4c the shim dir was left behind: '$t4c_shim'"

rm -f "$WS/t4b-calls"
out=$( HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=auto GRAPHIFY_MAP_LANE_BIN="$T4C/lane" GRAPHIFY_MAP_BIN="$T4B_BIN/graphify" bash "$SCRIPT" --name luna \
  --corpus-root "$CORPUS" --backend claude-api --maps-dir "$MAPS" --title T --slug graphify-luna-map 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && [[ "$out" == *"auto routing is for the himmel graph only"* ]] && [ ! -e "$WS/t4b-calls" ] \
  && pass "T4d auto outside the himmel checkout refuses rc 2, graphify never called" || fail "T4d auto outside himmel (rc=$rc): $out"

printf 'GOOD-MAP-KEEP' > "$MAPS/graphify-luna-map.md"
printf 'garbage text, no recognizable headers at all\n' > "$CORPUS/graphify-out/GRAPH_REPORT.md"
bash "$SCRIPT" --name luna --corpus-root "$CORPUS" --maps-dir "$MAPS" \
  --title T --slug graphify-luna-map --no-update >/dev/null 2>&1
rc=$?
[ "$rc" -ne 0 ] && pass "T5 garbage report → non-zero exit (publish refused)" || fail "T5 garbage report exit code (got $rc)"
grep -q "GOOD-MAP-KEEP" "$MAPS/graphify-luna-map.md" 2>/dev/null && pass "T5 last-good MOC not clobbered by garbage report" || fail "T5 garbage report clobbered the good MOC"

FRESH="$WS/fresh"; FCORPUS="$FRESH/corpus"; FMAPS="$FRESH/maps"
mkdir -p "$FCORPUS/notes" "$FMAPS"
printf '# a\nalpha content\n' > "$FCORPUS/a.md"
printf '# b\nbeta content\n' > "$FCORPUS/notes/b.md"
out=$( bash "$SCRIPT" --name fresh --corpus-root "$FCORPUS" --backend claude-cli \
  --maps-dir "$FMAPS" --title "Fresh Map" --slug fresh-map --corpus-tag fresh 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || { fail "T6 refresh exit 0 (got $rc): $out"; }
FOUT="$FCORPUS/graphify-out"
[ -f "$FOUT/manifest.json" ] && pass "T6 manifest.json written at out root" || fail "T6 manifest.json missing at out root"
[ -f "$FOUT/.graphify_root" ] && pass "T6 .graphify_root marker written" || fail "T6 .graphify_root marker missing"
out=$( bash "$HERE/check-graph-freshness.sh" --out "$FOUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && pass "T6 guard PASSES on refreshed dir (corpus verified)" || fail "T6 guard should PASS on refreshed dir (got rc=$rc): $out"

python3 - "$FOUT/manifest.json" <<'PY' 2>/dev/null && pass "T6b manifest.json is a non-empty object keyed by corpus md paths" || fail "T6b manifest.json shape"
import json, sys
d = json.load(open(sys.argv[1]))
assert isinstance(d, dict) and d, "manifest is not a non-empty object"
assert "a.md" in d and "notes/b.md" in d, "expected corpus md keys missing"
# F5: the derived out dir must be pruned from the manifest walk —
# GRAPH_REPORT.md sits in graphify-out/ at walk time and must not leak into keys.
assert not any(k.startswith("graphify-out/") for k in d), "graphify-out leaked into manifest keys"
PY

FAILBIN="$WS/failbin"; mkdir -p "$FAILBIN"
cat > "$FAILBIN/graphify" <<'STUB'
#!/usr/bin/env bash
echo "simulated graphify failure" >&2
exit 2
STUB
chmod +x "$FAILBIN/graphify"
FCORPUS2="$WS/failcorpus"; FMAPS2="$WS/failmaps"
mkdir -p "$FCORPUS2/notes" "$FMAPS2"
printf '# x\n' > "$FCORPUS2/x.md"
out=$( env GRAPHIFY_MAP_BIN="$FAILBIN/graphify" PATH="$FAILBIN:$PATH" \
  bash "$SCRIPT" --name fail --corpus-root "$FCORPUS2" --backend claude-cli \
  --maps-dir "$FMAPS2" --title "Fail Map" --slug fail-map --corpus-tag fail 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && pass "T6c failed refresh exits 2" || fail "T6c failed refresh should exit 2 (got $rc): $out"
FOUT2="$FCORPUS2/graphify-out"
if [ -e "$FOUT2/manifest.json" ] || [ -e "$FOUT2/.graphify_root" ]; then
  fail "T6c failed refresh stamped freshness artifacts (must never stamp a failed run as fresh)"
else
  pass "T6c failed refresh stamped nothing"
fi

CAUSEBIN="$WS/causebin"; mkdir -p "$CAUSEBIN"
cat > "$CAUSEBIN/graphify" <<'STUB'
#!/usr/bin/env bash
[ "$1" != "--version" ] || { echo "graphify 0.9.93"; exit 0; }
printf '%s\n' "$1" >> "$STUB_CALLS"
if [ "$(wc -l < "$STUB_CALLS")" -eq 1 ]; then
  case "$STUB_MODE" in
    auth) printf 'rotated-login\n' > "$STUB_SRC_CRED" ;;
    seedfail) rm -f "$STUB_SRC_CRED" ;;
  esac
fi
if cmp -s "$STUB_SRC_CRED" "$CLAUDE_CONFIG_DIR/.credentials.json"; then echo same >> "$STUB_STATE"; else echo differs >> "$STUB_STATE"; fi
[ "$STUB_MODE" != capauth ] || echo "[graphify extract] chunk 1/1 done"
if [ "$STUB_MODE" = other ]; then
  echo "[graphify] chunk 1/1 failed: claude -p exited 1: boom"
else
  echo "[graphify] chunk 1/1 failed: claude -p exited 1: Warning: this workspace has not been trusted"
fi
echo "[graphify] all semantic chunks failed for backend 'claude-cli'"
exit 1
STUB
cat > "$CAUSEBIN/claude" <<'STUB'
#!/usr/bin/env bash
case "$STUB_MODE" in
  auth|authstale|seedfail|capauth)
    echo '{"type":"result","is_error":true,"result":"Failed to authenticate: OAuth session expired and could not be refreshed"}'; exit 1 ;;
  ratelimit)
    echo '{"type":"result","is_error":true,"result":"API Error: rate limited, try again later"}'; exit 1 ;;
  *) echo '{"type":"result","is_error":false,"result":"ok"}' ;;
esac
STUB
chmod +x "$CAUSEBIN/graphify" "$CAUSEBIN/claude"
for mode in auth authstale seedfail capauth ratelimit trust other; do
  want_rc=2; cap=""; [ "$mode" != capauth ] || { want_rc=4; cap=1; }
  printf 'test-subscription-auth\n' > "$HERMETIC_HOME/.claude/.credentials.json"
  : > "$WS/state-$mode"
  CC="$WS/causecorpus-$mode"; CM="$WS/causemaps-$mode"; mkdir -p "$CC" "$CM"; printf '# x\n' > "$CC/x.md"
  : > "$WS/calls-$mode"
  out=$( env GRAPHIFY_MAP_BIN="$CAUSEBIN/graphify" PATH="$CAUSEBIN:$PATH" STUB_MODE="$mode" STUB_CALLS="$WS/calls-$mode" \
    GRAPHIFY_MAX_CHUNKS_PER_RUN="$cap" STUB_STATE="$WS/state-$mode" STUB_SRC_CRED="$HERMETIC_HOME/.claude/.credentials.json" \
    GRAPHIFY_CLAUDE_CONFIG_DIR="$WS/cause-cfg-$mode" \
    bash "$SCRIPT" --name "cause$mode" --corpus-root "$CC" --backend claude-cli \
    --maps-dir "$CM" --title "Cause Map" --slug cause-map --corpus-tag "cause$mode" 2>&1 ); rc=$?
  [ "$rc" -eq "$want_rc" ] && pass "T6c-$mode exits $want_rc" || fail "T6c-$mode should exit $want_rc (got $rc): $out"
  case "$mode" in
    ratelimit)
      printf '%s\n' "$out" | grep -q "auth probe reports, cause: API Error: rate limited" && pass "T6c-ratelimit names the probe error" || fail "T6c-ratelimit must name the probe error: $out"
      printf '%s\n' "$out" | grep -q "re-login" && fail "T6c-ratelimit advised a re-login for a non-auth error: $out" || pass "T6c-ratelimit gives no re-login advice"
      [ "$(wc -l < "$WS/calls-$mode")" -eq 1 ] && pass "T6c-ratelimit does not retry" || fail "T6c-ratelimit must not retry" ;;
    capauth)
      [ "$(wc -l < "$WS/calls-$mode")" -eq 1 ] && pass "T6c-capauth does not retry past the chunk cap" || fail "T6c-capauth must stop at the cap, not retry: $(cat "$WS/calls-$mode")" ;;
    auth)
      printf '%s\n' "$out" | grep -q "auth probe reports, cause: .*OAuth session expired" && pass "T6c-auth names the probe's auth error" || fail "T6c-auth must name the auth cause: $out"
      printf '%s\n' "$out" | grep -q "cause: .*not been trusted" && fail "T6c-auth named the trust warning as the cause: $out" || pass "T6c-auth does not blame the trust warning"
      [ "$(wc -l < "$WS/calls-$mode")" -eq 1 ] && pass "T6c-auth does not retry: the config dir already follows the rotated login" || fail "T6c-auth should run graphify once: $(cat "$WS/calls-$mode")"
      [ "$(tr '\n' ' ' < "$WS/state-$mode")" = "same " ] && pass "T6c-auth the login copy matched the rotated login when graphify ran" || fail "T6c-auth copy states: $(cat "$WS/state-$mode")"
      cmp -s "$HERMETIC_HOME/.claude/.credentials.json" "$WS/cause-cfg-$mode/.credentials.json" && pass "T6c-auth the copy matches the rotated login afterwards" || fail "T6c-auth the copy does not match the source" ;;
    authstale)
      printf '%s\n' "$out" | grep -q "left the login copy unchanged" && pass "T6c-authstale does not retry when the reseed changed nothing" || fail "T6c-authstale must say the copy is unchanged: $out"
      [ "$(wc -l < "$WS/calls-$mode")" -eq 1 ] && pass "T6c-authstale ran graphify once" || fail "T6c-authstale should run graphify once" ;;
    seedfail)
      printf '%s\n' "$out" | grep -q "reseed failed or left the login copy unchanged" && pass "T6c-seedfail says the reseed failed" || fail "T6c-seedfail must say the reseed failed: $out"
      [ "$(wc -l < "$WS/calls-$mode")" -eq 1 ] && pass "T6c-seedfail ran graphify once" || fail "T6c-seedfail should run graphify once" ;;
    trust)
      printf '%s\n' "$out" | grep -q "workspace not trusted, cause: .*not been trusted" && pass "T6c-trust names the trust line" || fail "T6c-trust must name the trust cause: $out"
      [ "$(wc -l < "$WS/calls-$mode")" -eq 1 ] && pass "T6c-trust does not retry" || fail "T6c-trust must not retry" ;;
    other)
      printf '%s\n' "$out" | grep -q "last line seen: .*all semantic chunks failed" && pass "T6c-other names the line it saw" || fail "T6c-other must name the last line: $out" ;;
  esac
done

printf '# t6d added\nadded between T6 and the idempotent re-run\n' > "$FCORPUS/notes/t6d-added.md"
out=$( bash "$SCRIPT" --name fresh --corpus-root "$FCORPUS" --backend claude-cli \
  --maps-dir "$FMAPS" --title "Fresh Map" --slug fresh-map --corpus-tag fresh 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T6d idempotent re-run exit 0 (got $rc): $out"
[ -f "$FOUT/manifest.json" ] && [ -f "$FOUT/.graphify_root" ] && pass "T6d artifacts present after re-run" || fail "T6d artifacts missing after re-run"
grep -q "t6d-added.md" "$FOUT/manifest.json" 2>/dev/null && pass "T6d/F6 re-run manifest gained the new key (real refresh)" || fail "T6d/F6 re-run manifest missing the new key (stale, not a real rewrite)"
out=$( bash "$HERE/check-graph-freshness.sh" --out "$FOUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && pass "T6d guard PASSES after idempotent re-run" || fail "T6d guard should PASS after re-run (got rc=$rc): $out"

ECORPUS="$WS/ecorpus"; EMAPS="$WS/emaps"; mkdir -p "$ECORPUS/notes" "$EMAPS"
printf '# e\nexisting\n' > "$ECORPUS/notes/e.md"
EBIN="$WS/ebin"; mkdir -p "$EBIN"
cat > "$EBIN/graphify" <<STUB
#!/usr/bin/env bash
# args: either "<path> --update ..." or "cluster-only <path> ..."
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
# mid-extraction mutation of the LIVE corpus — the graph (run on the scratch
# copy) never sees this file, so the manifest must not attest it.
if [ "\$1" != "cluster-only" ] && [ -n "\$MUTATE_TARGET" ]; then
  printf '# mutated\nmutated during extraction\n' > "\$MUTATE_TARGET/MUTATED-DURING-EXTRACTION.md"
fi
exit 0
STUB
chmod +x "$EBIN/graphify"
out=$( MUTATE_TARGET="$ECORPUS" GRAPHIFY_MAP_BIN="$EBIN/graphify" PATH="$EBIN:$PATH" \
  bash "$SCRIPT" --name emut --corpus-root "$ECORPUS" --backend claude-cli \
  --maps-dir "$EMAPS" --title "E Map" --slug e-map --corpus-tag e 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || { fail "T6e mutate-stub refresh exit 0 (got $rc): $out"; }
if grep -q "MUTATED-DURING-EXTRACTION.md" "$ECORPUS/graphify-out/manifest.json" 2>/dev/null; then
  fail "T6e manifest attests a file mutated mid-extraction (must walk scratch, not live corpus)"
else
  pass "T6e manifest excludes mid-extraction corpus mutation (walks scratch copy)"
fi

# shellcheck source=../lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$HERE/../lib/hermetic-path.sh"
. "$HERE/../lib/timeout-bin.sh"
HBIN="$WS/hbin"; mkdir -p "$HBIN"
for _tool in bash env find cp mkdir rm mv dirname date cat node grep tr mktemp; do
  link_hermetic_tool "$_tool" "$HBIN"
done
PYFREE="$(scrub_path "$PATH" python3)"
HPATH="$HBIN:$PYFREE"
if PATH="$PYFREE" bash -c 'dirname /x >/dev/null' 2>/dev/null; then HPATH="$PYFREE"; fi
if ( hash -r; PATH="$HPATH" command -v python3 ) >/dev/null 2>&1; then
  fail "T6f hermetic PATH still resolves python3 — scrub did not isolate it"
fi
PBIN="$WS/pbin"; mkdir -p "$PBIN"
cat > "$PBIN/graphify" <<STUB
#!/usr/bin/env bash
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$PBIN/graphify"
PCORPUS="$WS/pcorpus"; PMAPS="$WS/pmaps"; mkdir -p "$PCORPUS/graphify-out" "$PMAPS"
printf '# c\ncontent\n' > "$PCORPUS/c.md"
printf 'SENTINEL-PRE-PYTHON' > "$PCORPUS/graphify-out/graph.json"
out=$( PATH="$HPATH" GRAPHIFY_MAP_BIN="$PBIN/graphify" \
  bash "$SCRIPT" --name hpy --corpus-root "$PCORPUS" --backend claude-cli \
  --maps-dir "$PMAPS" --title "H Map" --slug h-map --corpus-tag h 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && pass "T6f python3-less box exits 2" || fail "T6f python3-less box should exit 2 (got $rc): $out"
grep -q "python3" <<<"$out" && pass "T6f stderr mentions python3" || fail "T6f stderr should mention python3: $out"
grep -q "SENTINEL-PRE-PYTHON" "$PCORPUS/graphify-out/graph.json" 2>/dev/null \
  && pass "T6f sentinel graph.json unchanged (no promotion before python3 check)" \
  || fail "T6f sentinel graph.json clobbered (promoted before the python3 check)"

GBIN="$WS/gbin"; mkdir -p "$GBIN"
cat > "$GBIN/graphify" <<STUB
#!/usr/bin/env bash
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
printf '# Graph Report - X\ntotally unparseable garbage body - no recognizable sections at all\n' > "\$target/graphify-out/GRAPH_REPORT.md"
exit 0
STUB
chmod +x "$GBIN/graphify"
GCORPUS="$WS/gcorpus"; GMAPS="$WS/gmaps"; mkdir -p "$GCORPUS/notes" "$GMAPS"
printf '# g\ncontent\n' > "$GCORPUS/notes/g.md"
out=$( GRAPHIFY_MAP_BIN="$GBIN/graphify" PATH="$GBIN:$PATH" \
  bash "$SCRIPT" --name gbg --corpus-root "$GCORPUS" --backend claude-cli \
  --maps-dir "$GMAPS" --title "G Map" --slug g-map --corpus-tag g 2>&1 ); rc=$?
[ "$rc" -ne 0 ] && pass "T6g garbage report → non-zero exit at publish" || fail "T6g garbage report should exit non-zero (got $rc): $out"
GOUT="$GCORPUS/graphify-out"
if [ -f "$GOUT/manifest.json" ] && [ -f "$GOUT/.graphify_root" ]; then
  pass "T6g freshness stamps present despite publish failure (graph is fresh)"
else
  fail "T6g freshness stamps missing after publish failure (F2 stamp-before-publish broke)"
fi

git_corpus() {
  mkdir -p "$1"
  git -C "$1" init -q 2>/dev/null
  git -C "$1" config user.email t@t.invalid
  git -C "$1" config user.name  T
  git -C "$1" config commit.gpgsign false
  printf '# tracked\ncontent\n' > "$1/tracked.md"
  git -C "$1" add -A >/dev/null 2>&1
  git -C "$1" -c core.hooksPath=/dev/null commit -qm init >/dev/null 2>&1
}
install_pre_commit() {
  local hook="$1/.git/hooks/pre-commit"
  mkdir -p "$1/.git/hooks" && cat > "$hook" && chmod +x "$hook" && [ -x "$hook" ] \
    || { fail "could not install pre-commit hook at $hook (fixture setup, not the code under test)"; return 1; }
}
UCORPUS="$WS/ucorpus"; UMAPS="$WS/umaps"; mkdir -p "$UMAPS"
git_corpus "$UCORPUS"
git -C "$UCORPUS" config status.showUntrackedFiles no
printf '# WIP\nuncommitted untracked work\n' > "$UCORPUS/wip.md"
out=$( bash "$SCRIPT" --name upd --corpus-root "$UCORPUS" --backend claude-cli \
  --maps-dir "$UMAPS" --title "U Map" --slug u-map --corpus-tag u 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T7 run exit 0 (got $rc): $out"
grep -q "not a clean git toplevel" <<<"$out" \
  && pass "T7 untracked work seen despite showUntrackedFiles=no (pull skipped)" \
  || fail "T7 probe was fooled by showUntrackedFiles=no (would pull over untracked work): $out"
grep -q "uncommitted untracked work" "$UCORPUS/wip.md" 2>/dev/null \
  && pass "T7 untracked work survived" || fail "T7 untracked work lost"

CCORPUS="$WS/ccorpus"; CMAPS="$WS/cmaps"; mkdir -p "$CMAPS"
git_corpus "$CCORPUS"
out=$( bash "$SCRIPT" --name cln --corpus-root "$CCORPUS" --backend claude-cli \
  --maps-dir "$CMAPS" --title "C Map" --slug c-map --corpus-tag c 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T7b run exit 0 (got $rc): $out"
grep -q "not a clean git toplevel" <<<"$out" \
  && fail "T7b a clean repo was judged unpullable (probe over-tightened): $out" \
  || pass "T7b clean repo still judged pullable"

FAKEBIN="$WS/fakebin"; mkdir -p "$FAKEBIN"
GIT_LOG="$WS/git-calls.log"; : > "$GIT_LOG"
REAL_GIT="$(command -v git)"
DCORPUS_G="$WS/gitrace"; DMAPS_G="$WS/gitracemaps"; mkdir -p "$DMAPS_G"
git_corpus "$DCORPUS_G"
cat > "$FAKEBIN/git" <<STUB
#!/usr/bin/env bash
# Log the subcommand (first non-flag, non -C/-c value token) and forward.
sub=""; skip=0
for a in "\$@"; do
  if [ "\$skip" = 1 ]; then skip=0; continue; fi
  case "\$a" in
    -C|-c) skip=1 ;;
    -*)    : ;;
    *)     sub="\$a"; break ;;
  esac
done
printf '%s\n' "\$sub" >> "$GIT_LOG"
if [ "\$sub" = fetch ]; then
  # THE RACE: the operator starts editing while the fetch is in flight.
  printf '# racing\nwork started during the fetch\n' > "$DCORPUS_G/raced.md"
  exit 0   # a "successful" fetch, so the script proceeds to the merge decision
fi
exec "$REAL_GIT" "\$@"
STUB
chmod +x "$FAKEBIN/git"
cat > "$FAKEBIN/timeout" <<'STUB'
#!/usr/bin/env bash
[ "$1" = "-k" ] && shift 2
shift   # duration
exec "$@"
STUB
chmod +x "$FAKEBIN/timeout"
out=$( PATH="$FAKEBIN:$PATH" bash "$SCRIPT" --name race --corpus-root "$DCORPUS_G" \
  --backend claude-cli --maps-dir "$DMAPS_G" --title "R Map" --slug r-map --corpus-tag r 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T8 run exit 0 (got $rc): $out"
grep -qx "fetch" "$GIT_LOG" 2>/dev/null \
  && pass "T8 harness reached the fetch (bounded branch taken)" \
  || fail "T8 harness never reached the fetch — the pin is vacuous: $(cat "$GIT_LOG")"
if grep -qx "merge" "$GIT_LOG" 2>/dev/null; then
  fail "T8 merged on a STALE clean-tree verdict (tree went dirty during the fetch)"
else
  pass "T8 re-probe caught the mid-fetch dirty tree (merge skipped)"
fi
grep -q "work started during the fetch" "$DCORPUS_G/raced.md" 2>/dev/null \
  && pass "T8 racing work survived" || fail "T8 racing work lost"

RCORPUS="$WS/rcorpus"; RMAPS="$WS/rmaps"; mkdir -p "$RCORPUS/notes" "$RMAPS"
printf '# r\ncontent\n' > "$RCORPUS/notes/r.md"
RBIN="$WS/rbin"; mkdir -p "$RBIN"
REROUTE_LOG="$WS/reroute-env.log"; : > "$REROUTE_LOG"
cat > "$RBIN/graphify" <<STUB
#!/usr/bin/env bash
# Record every reroute selector still visible at dispatch time.
for v in CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY \\
         CLAUDE_CODE_USE_GATEWAY CLAUDE_CODE_USE_MANTLE CLAUDE_CODE_USE_ANTHROPIC_AWS; do
  eval "val=\\\${\$v:-}"
  [ -n "\$val" ] && printf '%s=%s\n' "\$v" "\$val" >> "$REROUTE_LOG"
done
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$RBIN/graphify"
out=$( env CLAUDE_CODE_USE_BEDROCK=1 CLAUDE_CODE_USE_VERTEX=1 CLAUDE_CODE_USE_FOUNDRY=1 \
  CLAUDE_CODE_USE_GATEWAY=1 CLAUDE_CODE_USE_MANTLE=1 CLAUDE_CODE_USE_ANTHROPIC_AWS=1 \
  GRAPHIFY_MAP_BIN="$RBIN/graphify" PATH="$RBIN:$PATH" \
  bash "$SCRIPT" --name reroute --corpus-root "$RCORPUS" --backend claude-cli \
  --maps-dir "$RMAPS" --title "R2 Map" --slug r2-map --corpus-tag r2 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T9 run exit 0 (got $rc): $out"
[ -s "$REROUTE_LOG" ] \
  && fail "T9 reroute selectors survived into the graphify dispatch (scheduled path can egress to another cloud): $(cat "$REROUTE_LOG")" \
  || pass "T9 reroute selectors cleared before the graphify dispatch"

LEAKBIN="$WS/leakbin"; mkdir -p "$LEAKBIN"
cat > "$LEAKBIN/graphify" <<STUB
#!/usr/bin/env bash
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
winpath="C:/Users/testop/AppData/Local/Temp/\$(basename "\$target")"
{
  printf '# Graph Report - %s  (2026-07-17)\n\n' "\$winpath"
  printf '## Summary\n- 42 nodes . 30 edges . 5 communities (5 shown)\n\n'
  printf '## God Nodes (most connected - your core abstractions)\n1. \`Core\` - 9 edges\n\n'
  printf '## Communities (5 total)\n\n### Community 0 - "Alpha"\nCohesion: 0.06\nNodes (20): a, b (+18 more)\n'
} > "\$target/graphify-out/GRAPH_REPORT.md"
exit 0
STUB
chmod +x "$LEAKBIN/graphify"
LEAKCORPUS="$WS/leakcorpus"; LEAKMAPS="$WS/leakmaps"; mkdir -p "$LEAKCORPUS/notes" "$LEAKMAPS"
printf '# n\ncontent\n' > "$LEAKCORPUS/notes/n.md"
out=$( GRAPHIFY_MAP_BIN="$LEAKBIN/graphify" PATH="$LEAKBIN:$PATH" \
  bash "$SCRIPT" --name himmel --corpus-root "$LEAKCORPUS" --backend claude-cli \
  --maps-dir "$LEAKMAPS" --title "Leak Map" --slug leak-map --corpus-tag leak 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T10 leak-repro run exit 0 (got $rc): $out"
LEAKOUT="$LEAKCORPUS/graphify-out"
leak_line1="$(head -n 1 "$LEAKOUT/GRAPH_REPORT.md" 2>/dev/null)"
case "$leak_line1" in
  "# Graph Report - himmel"*) pass "T10 promoted header carries corpus NAME (himmel), not the scratch path" ;;
  *) fail "T10 promoted header does not carry corpus NAME (got: $leak_line1)" ;;
esac
grep -qiE '\\Users\\|/Users/|AppData' "$LEAKOUT/GRAPH_REPORT.md" 2>/dev/null \
  && fail "T10 promoted GRAPH_REPORT.md still contains a host-path shape" \
  || pass "T10 promoted GRAPH_REPORT.md contains no host-path shape"

GUARDBIN="$WS/guardbin"; mkdir -p "$GUARDBIN"
cat > "$GUARDBIN/graphify" <<STUB
#!/usr/bin/env bash
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
{
  printf '# Graph Report - X  (2026-07-17)\n\n'
  printf '## Summary\n- 42 nodes . 30 edges . 5 communities (5 shown)\n\n'
  printf '## God Nodes (most connected - your core abstractions)\n'
  printf '1. \`C:/Users/shouldnotleak/AppData/Local/Temp/case\` - 9 edges\n\n'
  printf '## Communities (5 total)\n\n### Community 0 - "Alpha"\nCohesion: 0.06\nNodes (20): a, b (+18 more)\n'
} > "\$target/graphify-out/GRAPH_REPORT.md"
exit 0
STUB
chmod +x "$GUARDBIN/graphify"
GUARDCORPUS="$WS/guardcorpus"; GUARDMAPS="$WS/guardmaps"; mkdir -p "$GUARDCORPUS/notes" "$GUARDMAPS"
printf '# n\ncontent\n' > "$GUARDCORPUS/notes/n.md"
out=$( GRAPHIFY_MAP_BIN="$GUARDBIN/graphify" PATH="$GUARDBIN:$PATH" \
  bash "$SCRIPT" --name guardtest --corpus-root "$GUARDCORPUS" --backend claude-cli \
  --maps-dir "$GUARDMAPS" --title "Guard Map" --slug guard-map --corpus-tag guard 2>&1 ); rc=$?
[ "$rc" -ne 0 ] && pass "T11 host-path-on-body-line refresh fails loudly (rc=$rc)" || fail "T11 leaking refresh should fail loudly (got rc=$rc): $out"
grep -q "GRAPH_REPORT.md" <<<"$out" \
  && pass "T11 error names the offending file" || fail "T11 error should name the offending file: $out"
grep -q "shouldnotleak" <<<"$out" \
  && fail "T11 error output exposes the rejected host path: $out" \
  || pass "T11 error output redacts the rejected host path"
GUARDOUT="$GUARDCORPUS/graphify-out"
if [ -e "$GUARDOUT/manifest.json" ] || [ -e "$GUARDOUT/.graphify_root" ]; then
  fail "T11 leaking refresh stamped freshness artifacts (must never stamp a refused promote as fresh)"
else
  pass "T11 leaking refresh stamped nothing (fails closed before the stamp step)"
fi

MULTIBIN="$WS/multibin"; mkdir -p "$MULTIBIN"
cat > "$MULTIBIN/graphify" <<'STUB'
#!/usr/bin/env bash
target=""
if [ "$1" = "cluster-only" ]; then target="$2"; else target="$1"; fi
mkdir -p "$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "$target/graphify-out/graph.json"
{
  printf '# Graph Report - X  (2026-07-17)\n'
  i=1
  while [ "$i" -le 5000 ]; do
    printf 'Node%d references C:/Users/leaker/AppData/Local/Temp/thing%d\n' "$i" "$i"
    i=$((i + 1))
  done
} > "$target/graphify-out/GRAPH_REPORT.md"
exit 0
STUB
chmod +x "$MULTIBIN/graphify"
MULTICORPUS="$WS/multicorpus"; MULTIMAPS="$WS/multimaps"; mkdir -p "$MULTICORPUS/notes" "$MULTIMAPS"
printf '# n\ncontent\n' > "$MULTICORPUS/notes/n.md"
out=$( GRAPHIFY_MAP_BIN="$MULTIBIN/graphify" PATH="$MULTIBIN:$PATH" \
  bash "$SCRIPT" --name multi --corpus-root "$MULTICORPUS" --backend claude-cli \
  --maps-dir "$MULTIMAPS" --title "Multi Map" --slug multi-map --corpus-tag multi 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && pass "T12 multi-match leak (thousands of matches from line 2 on) still fails loudly (rc=2)" \
  || fail "T12 multi-match leak should fail loudly with rc=2 (got $rc) -- guard failed OPEN on SIGPIPE-under-pipefail: $out"

JSONBIN="$WS/jsonbin"; mkdir -p "$JSONBIN"
cat > "$JSONBIN/graphify" <<'STUB'
#!/usr/bin/env bash
target=""
if [ "$1" = "cluster-only" ]; then target="$2"; else target="$1"; fi
mkdir -p "$target/graphify-out"
printf '{"nodes":[{"id":"n1","source_file":"C:\\\\Users\\\\leaker\\\\AppData\\\\Local\\\\Temp\\\\case"}],"links":[]}' \
  > "$target/graphify-out/graph.json"
printf '# Graph Report - X  (2026-07-17)\n\n## Summary\n- 1 nodes . 0 edges . 1 communities (1 shown)\n' \
  > "$target/graphify-out/GRAPH_REPORT.md"
exit 0
STUB
chmod +x "$JSONBIN/graphify"
JSONCORPUS="$WS/jsoncorpus"; JSONMAPS="$WS/jsonmaps"; mkdir -p "$JSONCORPUS/notes" "$JSONMAPS"
printf '# n\ncontent\n' > "$JSONCORPUS/notes/n.md"
out=$( GRAPHIFY_MAP_BIN="$JSONBIN/graphify" PATH="$JSONBIN:$PATH" \
  bash "$SCRIPT" --name jsontest --corpus-root "$JSONCORPUS" --backend claude-cli \
  --maps-dir "$JSONMAPS" --title "Json Map" --slug json-map --corpus-tag jsontest 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && pass "T13 JSON-escaped host path in graph.json fails loudly (rc=2)" \
  || fail "T13 JSON-escaped host path in graph.json should fail loudly with rc=2 (got $rc): $out"
grep -q "graph.json" <<<"$out" \
  && pass "T13 error names graph.json as the offending artifact" || fail "T13 error should name graph.json: $out"

FP_REPORT_FIXTURE='# Graph Report - X

## Summary
- 42 nodes . 30 edges . 5 communities (5 shown)

## God Nodes (most connected - your core abstractions)
1. `MyAppDataStore` - 9 edges

## Surprising Connections (you probably didn'"'"'t know these)
- `A` --references--> `B`  [INFERRED]
- Note: AppData sync integration keeps local caches warm

## Communities (5 total)

### Community 0 - "Alpha"
Cohesion: 0.06
Nodes (20): a, b (+18 more)
'
FPBIN="$WS/fpbin"; mkdir -p "$FPBIN"
cat > "$FPBIN/graphify" <<STUB
#!/usr/bin/env bash
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$FP_REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$FPBIN/graphify"
FPCORPUS="$WS/fpcorpus"; FPMAPS="$WS/fpmaps"; mkdir -p "$FPCORPUS/notes" "$FPMAPS"
printf '# n\ncontent\n' > "$FPCORPUS/notes/n.md"
out=$( GRAPHIFY_MAP_BIN="$FPBIN/graphify" PATH="$FPBIN:$PATH" \
  bash "$SCRIPT" --name fptest --corpus-root "$FPCORPUS" --backend claude-cli \
  --maps-dir "$FPMAPS" --title "FP Map" --slug fp-map --corpus-tag fp 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && pass "T14a non-path AppData mention (node name / prose) does not false-positive the guard" \
  || fail "T14a legit AppData mention should NOT trip the guard (got rc=$rc): $out"
[ -f "$FPMAPS/fp-map.md" ] && pass "T14a MOC published despite the non-path AppData mention" \
  || fail "T14a MOC not published: $out"

TP_REPORT_FIXTURE='# Graph Report - X

## Summary
- 42 nodes . 30 edges . 5 communities (5 shown)

## God Nodes (most connected - your core abstractions)
1. `Core` - 9 edges

## Surprising Connections (you probably didn'"'"'t know these)
- Leaked path: workspace/AppData/Local/Temp/thing

## Communities (5 total)

### Community 0 - "Alpha"
Cohesion: 0.06
Nodes (20): a, b (+18 more)
'
TPBIN="$WS/tpbin"; mkdir -p "$TPBIN"
cat > "$TPBIN/graphify" <<STUB
#!/usr/bin/env bash
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$TP_REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$TPBIN/graphify"
TPCORPUS="$WS/tpcorpus"; TPMAPS="$WS/tpmaps"; mkdir -p "$TPCORPUS/notes" "$TPMAPS"
printf '# n\ncontent\n' > "$TPCORPUS/notes/n.md"
out=$( GRAPHIFY_MAP_BIN="$TPBIN/graphify" PATH="$TPBIN:$PATH" \
  bash "$SCRIPT" --name tptest --corpus-root "$TPCORPUS" --backend claude-cli \
  --maps-dir "$TPMAPS" --title "TP Map" --slug tp-map --corpus-tag tp 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && pass "T14b delimited AppData path (no /Users/ in the leak) still trips the guard (rc=2)" \
  || fail "T14b delimited AppData path leak should still trip the guard with rc=2 (got $rc): $out"

REALGREP="$(command -v grep)"
SCANFAILBIN="$WS/scanfailbin"; mkdir -p "$SCANFAILBIN"
cat > "$SCANFAILBIN/grep" <<STUB
#!/usr/bin/env bash
# Matches the guard's exact invocation shape (-a/--binary-files=text is the
# first flag: "-a -m1 -inE ...").
case "\$*" in
  "-a -m1 -inE "*) exit 2 ;;
esac
exec "$REALGREP" "\$@"
STUB
chmod +x "$SCANFAILBIN/grep"
SCANBIN="$WS/scanbin"; mkdir -p "$SCANBIN"
cat > "$SCANBIN/graphify" <<STUB
#!/usr/bin/env bash
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$SCANBIN/graphify"
SCANCORPUS="$WS/scancorpus"; SCANMAPS="$WS/scanmaps"; mkdir -p "$SCANCORPUS/notes" "$SCANMAPS"
printf '# n\ncontent\n' > "$SCANCORPUS/notes/n.md"
out=$( GRAPHIFY_MAP_BIN="$SCANBIN/graphify" PATH="$SCANFAILBIN:$PATH" \
  bash "$SCRIPT" --name scanfail --corpus-root "$SCANCORPUS" --backend claude-cli \
  --maps-dir "$SCANMAPS" --title "Scan Map" --slug scan-map --corpus-tag scan 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && pass "T15 grep scan error fails CLOSED (rc=2), not silently clean" \
  || fail "T15 a grep scan error should fail closed with rc=2 (got $rc) -- guard failed OPEN on scan error: $out"
grep -q "SCAN FAILED" <<<"$out" \
  && pass "T15 error names the scan failure explicitly" || fail "T15 error should mention SCAN FAILED: $out"

AWKFAILBIN="$WS/awkfailbin"; mkdir -p "$AWKFAILBIN"
cat > "$AWKFAILBIN/awk" <<'STUB'
#!/usr/bin/env bash
echo "simulated awk failure" >&2
exit 1
STUB
chmod +x "$AWKFAILBIN/awk"
AWKBIN="$WS/awkbin"; mkdir -p "$AWKBIN"
cat > "$AWKBIN/graphify" <<STUB
#!/usr/bin/env bash
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$AWKBIN/graphify"
AWKCORPUS="$WS/awkcorpus"; AWKMAPS="$WS/awkmaps"; mkdir -p "$AWKCORPUS/notes" "$AWKMAPS"
printf '# n\ncontent\n' > "$AWKCORPUS/notes/n.md"
out=$( GRAPHIFY_MAP_BIN="$AWKBIN/graphify" PATH="$AWKFAILBIN:$PATH" \
  bash "$SCRIPT" --name awkfail --corpus-root "$AWKCORPUS" --backend claude-cli \
  --maps-dir "$AWKMAPS" --title "Awk Map" --slug awk-map --corpus-tag awk 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && pass "T16 awk sanitize failure fails loudly (rc=2), not silently" \
  || fail "T16 an awk failure during sanitize should fail loudly with rc=2 (got $rc): $out"
grep -q "sanitize report header" <<<"$out" \
  && pass "T16 error names the sanitize failure explicitly" || fail "T16 error should mention the sanitize failure: $out"
[ -e "$AWKCORPUS/graphify-out/GRAPH_REPORT.md.tmp" ] \
  && fail "T16 stale GRAPH_REPORT.md.tmp left behind after awk failure" \
  || pass "T16 no stale GRAPH_REPORT.md.tmp left behind"

PRIORCORPUS="$WS/priorcorpus"; PRIORMAPS="$WS/priormaps"
mkdir -p "$PRIORCORPUS/notes" "$PRIORMAPS" "$PRIORCORPUS/graphify-out"
printf '# n\ncontent\n' > "$PRIORCORPUS/notes/n.md"
printf 'PRIOR-GOOD-GRAPH-JSON' > "$PRIORCORPUS/graphify-out/graph.json"
printf 'PRIOR-GOOD-REPORT' > "$PRIORCORPUS/graphify-out/GRAPH_REPORT.md"
printf 'PRIOR-GOOD-MANIFEST' > "$PRIORCORPUS/graphify-out/manifest.json"
printf 'PRIOR-GOOD-ROOT' > "$PRIORCORPUS/graphify-out/.graphify_root"
PRIOR_SNAPSHOT="$WS/prior-snapshot"; mkdir -p "$PRIOR_SNAPSHOT"
cp "$PRIORCORPUS/graphify-out/graph.json" "$PRIOR_SNAPSHOT/graph.json"
cp "$PRIORCORPUS/graphify-out/GRAPH_REPORT.md" "$PRIOR_SNAPSHOT/GRAPH_REPORT.md"
cp "$PRIORCORPUS/graphify-out/manifest.json" "$PRIOR_SNAPSHOT/manifest.json"
cp "$PRIORCORPUS/graphify-out/.graphify_root" "$PRIOR_SNAPSHOT/.graphify_root"
PRIORBIN="$WS/priorbin"; mkdir -p "$PRIORBIN"
cat > "$PRIORBIN/graphify" <<STUB
#!/usr/bin/env bash
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
{
  printf '# Graph Report - X  (2026-07-17)\n\n'
  printf '## Summary\n- 42 nodes . 30 edges . 5 communities (5 shown)\n\n'
  printf '## God Nodes (most connected - your core abstractions)\n'
  printf '1. \`C:/Users/priorleak/AppData/Local/Temp/case\` - 9 edges\n\n'
  printf '## Communities (5 total)\n\n### Community 0 - "Alpha"\nCohesion: 0.06\nNodes (20): a, b (+18 more)\n'
} > "\$target/graphify-out/GRAPH_REPORT.md"
exit 0
STUB
chmod +x "$PRIORBIN/graphify"
out=$( GRAPHIFY_MAP_BIN="$PRIORBIN/graphify" PATH="$PRIORBIN:$PATH" \
  bash "$SCRIPT" --name priortest --corpus-root "$PRIORCORPUS" --backend claude-cli \
  --maps-dir "$PRIORMAPS" --title "Prior Map" --slug prior-map --corpus-tag prior 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && pass "T17 leaking refresh over a seeded corpus still fails loudly (rc=2)" \
  || fail "T17 leaking refresh should fail loudly with rc=2 (got $rc): $out"
cmp -s "$PRIOR_SNAPSHOT/graph.json" "$PRIORCORPUS/graphify-out/graph.json" \
  && pass "T17 prior graph.json byte-identical after rejection" \
  || fail "T17 prior graph.json was mutated by a rejected refresh"
cmp -s "$PRIOR_SNAPSHOT/GRAPH_REPORT.md" "$PRIORCORPUS/graphify-out/GRAPH_REPORT.md" \
  && pass "T17 prior GRAPH_REPORT.md byte-identical after rejection" \
  || fail "T17 prior GRAPH_REPORT.md was mutated by a rejected refresh"
cmp -s "$PRIOR_SNAPSHOT/manifest.json" "$PRIORCORPUS/graphify-out/manifest.json" \
  && pass "T17 prior manifest.json byte-identical (stamps NOT invalidated) after rejection" \
  || fail "T17 prior manifest.json was invalidated/mutated by a rejected refresh"
cmp -s "$PRIOR_SNAPSHOT/.graphify_root" "$PRIORCORPUS/graphify-out/.graphify_root" \
  && pass "T17 prior .graphify_root byte-identical after rejection" \
  || fail "T17 prior .graphify_root was invalidated/mutated by a rejected refresh"
[ -e "$PRIORCORPUS/graphify-out/.manifest.tmp" ] \
  && fail "T17 stray .manifest.tmp left behind after rejection" \
  || pass "T17 no stray .manifest.tmp left behind after rejection"

MISSBIN="$WS/missbin"; mkdir -p "$MISSBIN"
cat > "$MISSBIN/graphify" <<'STUB'
#!/usr/bin/env bash
target=""
if [ "$1" = "cluster-only" ]; then target="$2"; else target="$1"; fi
mkdir -p "$target/graphify-out"
# The runner now seeds prior graphify-out before --update, so
# remove the seeded graph and deliberately OMIT its replacement to simulate a
# partial extraction whose final staging area genuinely lacks graph.json.
rm -f "$target/graphify-out/graph.json"
printf '# Graph Report - X\n' > "$target/graphify-out/GRAPH_REPORT.md"
exit 0
STUB
chmod +x "$MISSBIN/graphify"
MISSCORPUS="$WS/misscorpus"; MISSMAPS="$WS/missmaps"
mkdir -p "$MISSCORPUS/notes" "$MISSMAPS" "$MISSCORPUS/graphify-out"
printf '# n\ncontent\n' > "$MISSCORPUS/notes/n.md"
printf 'PRIOR-GOOD-GRAPH-JSON' > "$MISSCORPUS/graphify-out/graph.json"
printf 'PRIOR-GOOD-REPORT' > "$MISSCORPUS/graphify-out/GRAPH_REPORT.md"
printf 'PRIOR-GOOD-MANIFEST' > "$MISSCORPUS/graphify-out/manifest.json"
printf 'PRIOR-GOOD-ROOT' > "$MISSCORPUS/graphify-out/.graphify_root"
MISS_SNAPSHOT="$WS/miss-snapshot"; mkdir -p "$MISS_SNAPSHOT"
cp "$MISSCORPUS/graphify-out/graph.json" "$MISS_SNAPSHOT/graph.json"
cp "$MISSCORPUS/graphify-out/GRAPH_REPORT.md" "$MISS_SNAPSHOT/GRAPH_REPORT.md"
cp "$MISSCORPUS/graphify-out/manifest.json" "$MISS_SNAPSHOT/manifest.json"
cp "$MISSCORPUS/graphify-out/.graphify_root" "$MISS_SNAPSHOT/.graphify_root"
out=$( GRAPHIFY_MAP_BIN="$MISSBIN/graphify" PATH="$MISSBIN:$PATH" \
  bash "$SCRIPT" --name misstest --corpus-root "$MISSCORPUS" --backend claude-cli \
  --maps-dir "$MISSMAPS" --title "Miss Map" --slug miss-map --corpus-tag miss 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && pass "T18 missing scratch graph.json fails loudly (rc=2)" \
  || fail "T18 missing scratch graph.json should fail loudly with rc=2 (got $rc): $out"
grep -q "harden-graph failed -- graphify-out left unpromoted" <<<"$out" \
  && pass "T18 error names the harden-graph failure (graph.json unreadable pre-cluster-only)" \
  || fail "T18 error should mention harden-graph failed: $out"
cmp -s "$MISS_SNAPSHOT/graph.json" "$MISSCORPUS/graphify-out/graph.json" \
  && pass "T18 prior graph.json byte-identical after rejection" \
  || fail "T18 prior graph.json was mutated by a rejected refresh"
cmp -s "$MISS_SNAPSHOT/GRAPH_REPORT.md" "$MISSCORPUS/graphify-out/GRAPH_REPORT.md" \
  && pass "T18 prior GRAPH_REPORT.md byte-identical after rejection" \
  || fail "T18 prior GRAPH_REPORT.md was mutated by a rejected refresh"
cmp -s "$MISS_SNAPSHOT/manifest.json" "$MISSCORPUS/graphify-out/manifest.json" \
  && pass "T18 prior manifest.json byte-identical (stamps NOT invalidated) after rejection" \
  || fail "T18 prior manifest.json was invalidated/mutated by a rejected refresh"
cmp -s "$MISS_SNAPSHOT/.graphify_root" "$MISSCORPUS/graphify-out/.graphify_root" \
  && pass "T18 prior .graphify_root byte-identical after rejection" \
  || fail "T18 prior .graphify_root was invalidated/mutated by a rejected refresh"

BADHDRBIN="$WS/badhdrbin"; mkdir -p "$BADHDRBIN"
cat > "$BADHDRBIN/graphify" <<'STUB'
#!/usr/bin/env bash
target=""
if [ "$1" = "cluster-only" ]; then target="$2"; else target="$1"; fi
mkdir -p "$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "$target/graphify-out/graph.json"
printf 'Totally Different Header Format\nnot a graphify report at all\n' > "$target/graphify-out/GRAPH_REPORT.md"
exit 0
STUB
chmod +x "$BADHDRBIN/graphify"
BADHDRCORPUS="$WS/badhdrcorpus"; BADHDRMAPS="$WS/badhdrmaps"
mkdir -p "$BADHDRCORPUS/notes" "$BADHDRMAPS" "$BADHDRCORPUS/graphify-out"
printf '# n\ncontent\n' > "$BADHDRCORPUS/notes/n.md"
printf 'PRIOR-GOOD-GRAPH-JSON' > "$BADHDRCORPUS/graphify-out/graph.json"
printf 'PRIOR-GOOD-REPORT' > "$BADHDRCORPUS/graphify-out/GRAPH_REPORT.md"
printf 'PRIOR-GOOD-MANIFEST' > "$BADHDRCORPUS/graphify-out/manifest.json"
printf 'PRIOR-GOOD-ROOT' > "$BADHDRCORPUS/graphify-out/.graphify_root"
BADHDR_SNAPSHOT="$WS/badhdr-snapshot"; mkdir -p "$BADHDR_SNAPSHOT"
cp "$BADHDRCORPUS/graphify-out/graph.json" "$BADHDR_SNAPSHOT/graph.json"
cp "$BADHDRCORPUS/graphify-out/GRAPH_REPORT.md" "$BADHDR_SNAPSHOT/GRAPH_REPORT.md"
cp "$BADHDRCORPUS/graphify-out/manifest.json" "$BADHDR_SNAPSHOT/manifest.json"
cp "$BADHDRCORPUS/graphify-out/.graphify_root" "$BADHDR_SNAPSHOT/.graphify_root"
out=$( GRAPHIFY_MAP_BIN="$BADHDRBIN/graphify" PATH="$BADHDRBIN:$PATH" \
  bash "$SCRIPT" --name badhdrtest --corpus-root "$BADHDRCORPUS" --backend claude-cli \
  --maps-dir "$BADHDRMAPS" --title "BadHdr Map" --slug badhdr-map --corpus-tag badhdr 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && pass "T19 unexpected header format fails loudly (rc=2)" \
  || fail "T19 unexpected header format should fail loudly with rc=2 (got $rc): $out"
grep -q "unexpected format" <<<"$out" \
  && pass "T19 error names the unexpected-format failure" || fail "T19 error should mention unexpected format: $out"
cmp -s "$BADHDR_SNAPSHOT/graph.json" "$BADHDRCORPUS/graphify-out/graph.json" \
  && pass "T19 prior graph.json byte-identical after rejection" \
  || fail "T19 prior graph.json was mutated by a rejected refresh"
cmp -s "$BADHDR_SNAPSHOT/GRAPH_REPORT.md" "$BADHDRCORPUS/graphify-out/GRAPH_REPORT.md" \
  && pass "T19 prior GRAPH_REPORT.md byte-identical after rejection" \
  || fail "T19 prior GRAPH_REPORT.md was mutated by a rejected refresh"
cmp -s "$BADHDR_SNAPSHOT/manifest.json" "$BADHDRCORPUS/graphify-out/manifest.json" \
  && pass "T19 prior manifest.json byte-identical (stamps NOT invalidated) after rejection" \
  || fail "T19 prior manifest.json was invalidated/mutated by a rejected refresh"
cmp -s "$BADHDR_SNAPSHOT/.graphify_root" "$BADHDRCORPUS/graphify-out/.graphify_root" \
  && pass "T19 prior .graphify_root byte-identical after rejection" \
  || fail "T19 prior .graphify_root was invalidated/mutated by a rejected refresh"

NULBIN="$WS/nulbin"; mkdir -p "$NULBIN"
cat > "$NULBIN/graphify" <<'STUB'
#!/usr/bin/env bash
target=""
if [ "$1" = "cluster-only" ]; then target="$2"; else target="$1"; fi
mkdir -p "$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "$target/graphify-out/graph.json"
{
  printf '# Graph Report - X\n\nsome text'
  printf '\0'
  printf 'more text with C:/Users/nulleak/AppData/Local/Temp/x\n'
} > "$target/graphify-out/GRAPH_REPORT.md"
exit 0
STUB
chmod +x "$NULBIN/graphify"
NULCORPUS="$WS/nulcorpus"; NULMAPS="$WS/nulmaps"; mkdir -p "$NULCORPUS/notes" "$NULMAPS"
printf '# n\ncontent\n' > "$NULCORPUS/notes/n.md"
out=$( GRAPHIFY_MAP_BIN="$NULBIN/graphify" PATH="$NULBIN:$PATH" \
  bash "$SCRIPT" --name nultest --corpus-root "$NULCORPUS" --backend claude-cli \
  --maps-dir "$NULMAPS" --title "Nul Map" --slug nul-map --corpus-tag nul 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && pass "T20 NUL-byte report still trips the guard (rc=2)" \
  || fail "T20 NUL-byte report should still trip the guard with rc=2 (got $rc): $out"
grep -q "Binary file" <<<"$out" \
  && fail "T20 guard message leaked 'Binary file <path> matches' (grep fell into binary mode)" \
  || pass "T20 guard stayed in text mode (-a) -- no 'Binary file' leak in the message"
grep -q "nulleak" <<<"$out" \
  && fail "T20 error output exposes the rejected host path: $out" \
  || pass "T20 error output redacts the rejected host path"

t21log="$WS/t21-calls.log"; : > "$t21log"
out=$( GRAPHIFY_CALL_LOG="$t21log" GRAPHIFY_MAX_CONCURRENCY=abc bash "$SCRIPT" --name luna --corpus-root "$CORPUS" --backend claude-cli \
  --maps-dir "$MAPS" --title "T" --slug graphify-luna-map --corpus-tag luna 2>&1 ); rc=$?
[ "$rc" -eq 1 ] && pass "T21a non-numeric GRAPHIFY_MAX_CONCURRENCY rejected (rc=1)" \
  || fail "T21a non-numeric GRAPHIFY_MAX_CONCURRENCY should fail rc=1 (got $rc): $out"
grep -q "GRAPHIFY_MAX_CONCURRENCY must be a positive integer" <<<"$out" \
  && pass "T21a error names the invalid knob" \
  || fail "T21a error should name GRAPHIFY_MAX_CONCURRENCY: $out"
[ ! -s "$t21log" ] && pass "T21a invalid value fails before any extraction call" \
  || fail "T21a extraction ran on an invalid value: $(cat "$t21log")"
: > "$t21log"
out=$( GRAPHIFY_CALL_LOG="$t21log" GRAPHIFY_MAX_CONCURRENCY=0 bash "$SCRIPT" --name luna --corpus-root "$CORPUS" --backend claude-cli \
  --maps-dir "$MAPS" --title "T" --slug graphify-luna-map --corpus-tag luna 2>&1 ); rc=$?
{ [ "$rc" -eq 1 ] && grep -q "GRAPHIFY_MAX_CONCURRENCY must be" <<<"$out"; } \
  && pass "T21b zero GRAPHIFY_MAX_CONCURRENCY rejected (rc=1 + validation msg)" \
  || fail "T21b zero GRAPHIFY_MAX_CONCURRENCY should fail rc=1 with the validation msg (got $rc): $out"
[ ! -s "$t21log" ] && pass "T21b zero value fails before any extraction call" \
  || fail "T21b extraction ran on a zero value: $(cat "$t21log")"
: > "$t21log"
out=$( GRAPHIFY_CALL_LOG="$t21log" GRAPHIFY_MAX_CONCURRENCY='' bash "$SCRIPT" --name luna --corpus-root "$CORPUS" --backend claude-cli \
  --maps-dir "$MAPS" --title "T" --slug graphify-luna-map --corpus-tag luna 2>&1 ); rc=$?
{ [ "$rc" -eq 1 ] && grep -q "GRAPHIFY_MAX_CONCURRENCY must be" <<<"$out"; } \
  && pass "T21b2 explicitly-empty GRAPHIFY_MAX_CONCURRENCY rejected (rc=1 + validation msg)" \
  || fail "T21b2 empty GRAPHIFY_MAX_CONCURRENCY should fail rc=1 with the validation msg (got $rc): $out"
[ ! -s "$t21log" ] && pass "T21b2 empty value fails before any extraction call" \
  || fail "T21b2 extraction ran on an empty value: $(cat "$t21log")"
: > "$t21log"
out=$( GRAPHIFY_CALL_LOG="$t21log" GRAPHIFY_MAX_CONCURRENCY=-1 bash "$SCRIPT" --name luna --corpus-root "$CORPUS" --backend claude-cli \
  --maps-dir "$MAPS" --title "T" --slug graphify-luna-map --corpus-tag luna 2>&1 ); rc=$?
{ [ "$rc" -eq 1 ] && grep -q "GRAPHIFY_MAX_CONCURRENCY must be" <<<"$out"; } \
  && pass "T21b3 negative GRAPHIFY_MAX_CONCURRENCY rejected (rc=1 + validation msg)" \
  || fail "T21b3 negative GRAPHIFY_MAX_CONCURRENCY should fail rc=1 with the validation msg (got $rc): $out"
[ ! -s "$t21log" ] && pass "T21b3 negative value fails before any extraction call" \
  || fail "T21b3 extraction ran on a negative value: $(cat "$t21log")"
T21MAPS="$WS/t21maps"; mkdir -p "$T21MAPS"; : > "$t21log"
out=$( GRAPHIFY_CALL_LOG="$t21log" GRAPHIFY_MAX_CONCURRENCY=3 bash "$SCRIPT" --name luna --corpus-root "$CORPUS" --backend claude-cli \
  --maps-dir "$T21MAPS" --title "T" --slug graphify-luna-map --corpus-tag luna 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && [ -f "$T21MAPS/graphify-luna-map.md" ] \
  && pass "T21c valid non-default GRAPHIFY_MAX_CONCURRENCY still publishes (rc=0)" \
  || fail "T21c valid GRAPHIFY_MAX_CONCURRENCY=3 should publish (rc=$rc): $out"
awk '
  /--update/ && /cluster-only/ { combined=1 }
  /--update/ && /--max-concurrency 3( |$)/ { update=1 }
  /cluster-only/ && /--max-concurrency 3( |$)/ { cluster=1 }
  END { exit !((update && cluster) && !combined) }
' "$t21log" \
  && pass "T21c both graphify subprocesses received --max-concurrency 3 (distinct records)" \
  || fail "T21c concurrency propagation not verified on two distinct records: $(cat "$t21log")"
out=$( GRAPHIFY_MAX_CONCURRENCY=abc bash "$SCRIPT" --name luna --corpus-root "$CORPUS" --backend claude-cli \
  --maps-dir "$MAPS" --title "T" --slug graphify-luna-map --corpus-tag luna --no-update 2>&1 ); rc=$?
grep -q "GRAPHIFY_MAX_CONCURRENCY must be" <<<"$out" \
  && fail "T21d --no-update wrongly validated the irrelevant throttle value: $out" \
  || pass "T21d --no-update skips throttle validation (invalid value tolerated on publish-only path)"

T23BIN="$WS/t23bin"; mkdir -p "$T23BIN"
cat > "$T23BIN/graphify" <<STUB
#!/usr/bin/env bash
# Capture the GRAPHIFY_API_TIMEOUT env var visible to the graphify subprocess
# (one record per invocation: --update then cluster-only) and the full argv
# (one token per line, so the --api-timeout value is assertable arg-boundary-robust).
[ -n "\$GRAPHIFY_T23_ENVLOG" ] && printf 'GRAPHIFY_API_TIMEOUT=%s\n' "\${GRAPHIFY_API_TIMEOUT:-}" >> "\$GRAPHIFY_T23_ENVLOG"
[ -n "\$GRAPHIFY_CALL_LOG" ] && printf '%s\n' "\$@" >> "\$GRAPHIFY_CALL_LOG"
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$T23BIN/graphify"
T23CORPUS="$WS/t23corpus"; mkdir -p "$T23CORPUS/notes"
printf '# t23\ncontent\n' > "$T23CORPUS/notes/a.md"
T23MAPS="$WS/t23maps"; mkdir -p "$T23MAPS"

t23env="$WS/t23-env.log"; t23calls="$WS/t23-calls.log"
: > "$t23env"; : > "$t23calls"
out=$( env -u GRAPHIFY_API_TIMEOUT \
  GRAPHIFY_T23_ENVLOG="$t23env" GRAPHIFY_CALL_LOG="$t23calls" \
  GRAPHIFY_MAP_BIN="$T23BIN/graphify" PATH="$T23BIN:$PATH" \
  bash "$SCRIPT" --backend claude-cli --name t23a --corpus-root "$T23CORPUS" \
  --maps-dir "$T23MAPS" --title "T23" --slug t23a-map --corpus-tag t23a 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T23a unset-timeout run exit 0 (got $rc): $out"
got_env=$(sed -n 's/^GRAPHIFY_API_TIMEOUT=//p' "$t23env" | head -n 1)
[ "$got_env" = "900" ] && pass "T23a unset -> worker-exported GRAPHIFY_API_TIMEOUT=900 visible to graphify env" \
  || fail "T23a unset should export GRAPHIFY_API_TIMEOUT=900 to the graphify env (got: '$got_env')"
got_flag=$(awk 'prev=="--api-timeout"{print; exit} {prev=$0}' "$t23calls")
[ "$got_flag" = "900" ] && pass "T23a --api-timeout flag wired to 900" \
  || fail "T23a --api-timeout should be 900 (got: '$got_flag')"

: > "$t23env"; : > "$t23calls"
out=$( GRAPHIFY_API_TIMEOUT=600 \
  GRAPHIFY_T23_ENVLOG="$t23env" GRAPHIFY_CALL_LOG="$t23calls" \
  GRAPHIFY_MAP_BIN="$T23BIN/graphify" PATH="$T23BIN:$PATH" \
  bash "$SCRIPT" --backend claude-cli --name t23b --corpus-root "$T23CORPUS" \
  --maps-dir "$T23MAPS" --title "T23" --slug t23b-map --corpus-tag t23b 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T23b caller-set timeout run exit 0 (got $rc): $out"
got_env=$(sed -n 's/^GRAPHIFY_API_TIMEOUT=//p' "$t23env" | head -n 1)
[ "$got_env" = "600" ] && pass "T23b caller-set GRAPHIFY_API_TIMEOUT=600 preserved in graphify env" \
  || fail "T23b caller-set 600 should be preserved (got: '$got_env')"
got_flag=$(awk 'prev=="--api-timeout"{print; exit} {prev=$0}' "$t23calls")
[ "$got_flag" = "600" ] && pass "T23b --api-timeout flag wired to the caller's 600" \
  || fail "T23b --api-timeout should be 600 (got: '$got_flag')"

: > "$t23env"; : > "$t23calls"
out=$( GRAPHIFY_API_TIMEOUT=abc \
  GRAPHIFY_T23_ENVLOG="$t23env" GRAPHIFY_CALL_LOG="$t23calls" \
  GRAPHIFY_MAP_BIN="$T23BIN/graphify" PATH="$T23BIN:$PATH" \
  bash "$SCRIPT" --backend claude-cli --name t23c --corpus-root "$T23CORPUS" \
  --maps-dir "$T23MAPS" --title "T23" --slug t23c-map --corpus-tag t23c 2>&1 ); rc=$?
[ "$rc" -eq 1 ] && pass "T23c non-numeric GRAPHIFY_API_TIMEOUT rejected (rc=1)" \
  || fail "T23c non-numeric GRAPHIFY_API_TIMEOUT should fail rc=1 (got $rc): $out"
grep -q "GRAPHIFY_API_TIMEOUT must be a positive integer" <<<"$out" \
  && pass "T23c error names the invalid knob" \
  || fail "T23c error should name GRAPHIFY_API_TIMEOUT: $out"
[ ! -s "$t23calls" ] && pass "T23c invalid value fails before any extraction call" \
  || fail "T23c extraction ran on an invalid value: $(cat "$t23calls")"
: > "$t23calls"
out=$( GRAPHIFY_API_TIMEOUT=0 \
  GRAPHIFY_CALL_LOG="$t23calls" GRAPHIFY_MAP_BIN="$T23BIN/graphify" PATH="$T23BIN:$PATH" \
  bash "$SCRIPT" --backend claude-cli --name t23c0 --corpus-root "$T23CORPUS" \
  --maps-dir "$T23MAPS" --title "T23" --slug t23c0-map --corpus-tag t23c0 2>&1 ); rc=$?
{ [ "$rc" -eq 1 ] && grep -q "GRAPHIFY_API_TIMEOUT must be" <<<"$out"; } \
  && pass "T23c2 zero GRAPHIFY_API_TIMEOUT rejected (rc=1 + validation msg)" \
  || fail "T23c2 zero GRAPHIFY_API_TIMEOUT should fail rc=1 with the validation msg (got $rc): $out"
: > "$t23calls"
out=$( env GRAPHIFY_API_TIMEOUT='' \
  GRAPHIFY_CALL_LOG="$t23calls" GRAPHIFY_MAP_BIN="$T23BIN/graphify" PATH="$T23BIN:$PATH" \
  bash "$SCRIPT" --backend claude-cli --name t23c3 --corpus-root "$T23CORPUS" \
  --maps-dir "$T23MAPS" --title "T23" --slug t23c3-map --corpus-tag t23c3 2>&1 ); rc=$?
{ [ "$rc" -eq 1 ] && grep -q "GRAPHIFY_API_TIMEOUT must be" <<<"$out"; } \
  && pass "T23c3 explicitly-empty GRAPHIFY_API_TIMEOUT rejected (rc=1 + validation msg, not silently defaulted)" \
  || fail "T23c3 explicitly-empty GRAPHIFY_API_TIMEOUT should fail rc=1 with the validation msg (got $rc): $out"
out=$( GRAPHIFY_API_TIMEOUT=abc \
  GRAPHIFY_MAP_BIN="$T23BIN/graphify" PATH="$T23BIN:$PATH" \
  bash "$SCRIPT" --name t23d --corpus-root "$T23CORPUS" \
  --maps-dir "$T23MAPS" --title "T23" --slug t23d-map --corpus-tag t23d --no-update 2>&1 ); rc=$?
grep -q "GRAPHIFY_API_TIMEOUT must be" <<<"$out" \
  && fail "T23d --no-update wrongly validated the irrelevant timeout value: $out" \
  || pass "T23d --no-update skips timeout validation (invalid value tolerated on publish-only path)"

: > "$t23env"; : > "$t23calls"
out=$( env -u GRAPHIFY_API_TIMEOUT \
  GRAPHIFY_T23_ENVLOG="$t23env" GRAPHIFY_CALL_LOG="$t23calls" \
  GRAPHIFY_MAP_BIN="$T23BIN/graphify" PATH="$T23BIN:$PATH" \
  bash "$SCRIPT" --name t23e --corpus-root "$T23CORPUS" \
  --maps-dir "$T23MAPS" --title "T23" --slug t23e-map --corpus-tag t23e --backend claude 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T23e --backend claude run exit 0 (got $rc): $out"
got_env=$(sed -n 's/^GRAPHIFY_API_TIMEOUT=//p' "$t23env" | head -n 1)
[ "$got_env" = "" ] && pass "T23e --backend claude does NOT export a raised timeout (env unset = graphify's own 300 default)" \
  || fail "T23e --backend claude should NOT export GRAPHIFY_API_TIMEOUT (got: '$got_env')"
got_flag=$(awk 'prev=="--api-timeout"{print; exit} {prev=$0}' "$t23calls")
[ "$got_flag" = "300" ] && pass "T23e --backend claude --api-timeout flag wired to 300 (graphify's own default)" \
  || fail "T23e --backend claude --api-timeout should be 300 (got: '$got_flag')"

: > "$t23env"; : > "$t23calls"
out=$( env -u GRAPHIFY_API_TIMEOUT ANTHROPIC_API_KEY=dummy-test-key ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic \
  GRAPHIFY_T23_ENVLOG="$t23env" GRAPHIFY_CALL_LOG="$t23calls" \
  GRAPHIFY_MAP_BIN="$T23BIN/graphify" PATH="$T23BIN:$PATH" \
  bash "$SCRIPT" --name t23f --corpus-root "$T23CORPUS" \
  --maps-dir "$T23MAPS" --title "T23" --slug t23f-map --corpus-tag t23f --backend glm 2>&1 ); rc=$?
{ [ "$rc" -eq 2 ] && [ ! -s "$t23calls" ] \
  && ! grep -qF 'claude backend @' <<< "$out" && ! grep -qF 'ZAI_API_KEY' <<< "$out"; } \
  && pass "T23f --backend glm is refused before graphify (no remap to claude, no ZAI_API_KEY read)" \
  || fail "T23f --backend glm should be refused rc=2 before graphify with no remap output (rc=$rc): $out calls=$(cat "$t23calls")"

CACHECORPUS="$WS/cachecorpus"; CACHEMAPS="$WS/cachemaps"; CACHEBIN="$WS/cachebin"
mkdir -p "$CACHECORPUS/notes" "$CACHEMAPS" "$CACHEBIN" "$CACHECORPUS/graphify-out/cache"
printf '# cache\ncontent\n' > "$CACHECORPUS/notes/cache.md"
printf 'PRIOR-CACHE' > "$CACHECORPUS/graphify-out/cache/prior.cache"
printf 'PRIOR-MARKER' > "$CACHECORPUS/graphify-out/.graphify_semantic_marker"
printf '{"state":"prior"}' > "$CACHECORPUS/graphify-out/.graphify_analysis.json"
printf 'PRIOR-REPORT' > "$CACHECORPUS/graphify-out/GRAPH_REPORT.md"
printf 'PRIOR-HTML' > "$CACHECORPUS/graphify-out/graph.html"
printf '{"nodes":["prior"]}' > "$CACHECORPUS/graphify-out/graph.json"
printf '{"prior_native":true}' > "$CACHECORPUS/graphify-out/manifest.json"
printf '.' > "$CACHECORPUS/graphify-out/.graphify_root"
CACHE_LOG="$WS/cache-seed.log"; : > "$CACHE_LOG"
cat > "$CACHEBIN/graphify" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then printf 'graphify 0.0.0\n'; exit 0; fi
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
if [ "\$1" != "cluster-only" ]; then
  if [ "\$2" = "--update" ] \
     && [ -f "\$target/graphify-out/cache/prior.cache" ] \
     && grep -q 'PRIOR-MARKER' "\$target/graphify-out/.graphify_semantic_marker" \
     && grep -q '"state":"prior"' "\$target/graphify-out/.graphify_analysis.json" \
     && [ ! -e "\$target/graphify-out/GRAPH_REPORT.md" ] \
     && [ ! -e "\$target/graphify-out/graph.html" ] \
     && [ ! -e "\$target/graphify-out/graph.json" ] \
     && [ ! -e "\$target/graphify-out/manifest.json" ] \
     && [ ! -e "\$target/graphify-out/.graphify_root" ]; then
    printf 'seeded\n' > "$CACHE_LOG"
  else
    printf 'missing-or-derived\n' > "$CACHE_LOG"
  fi
  mkdir -p "\$target/graphify-out/cache"
  printf 'FRESH-CACHE' > "\$target/graphify-out/cache/fresh.cache"
  printf 'FRESH-MARKER' > "\$target/graphify-out/.graphify_semantic_marker"
  printf '{"state":"fresh"}' > "\$target/graphify-out/.graphify_analysis.json"
  printf '{"graphify_native":true}' > "\$target/graphify-out/manifest.json"
else
  rm -f "\$target/graphify-out/.graphify_analysis.json"
fi
printf '{"nodes":[{"id":"fresh","source_file":"notes/a.md"}],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$CACHEBIN/graphify"
out=$( GRAPHIFY_MAP_BIN="$CACHEBIN/graphify" PATH="$CACHEBIN:$PATH" \
  bash "$SCRIPT" --name cachetest --corpus-root "$CACHECORPUS" --backend claude-cli \
  --maps-dir "$CACHEMAPS" --title "Cache Map" --slug cache-map --corpus-tag cache 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T22 cache refresh exit 0 (got $rc): $out"
grep -qx 'seeded' "$CACHE_LOG" 2>/dev/null \
  && pass "T22a only semantic cache artifacts seeded into scratch before --update" \
  || fail "T22a cache seed missing, derived output copied, or --update evidence absent"
CACHEOUT="$CACHECORPUS/graphify-out"
[ -f "$CACHEOUT/cache/prior.cache" ] && [ -f "$CACHEOUT/cache/fresh.cache" ] \
  && pass "T22b refreshed cache directory persisted back to OUT_DIR" \
  || fail "T22b cache directory did not persist back to OUT_DIR"
grep -q 'FRESH-MARKER' "$CACHEOUT/.graphify_semantic_marker" 2>/dev/null \
  && pass "T22b semantic marker persisted back to OUT_DIR" \
  || fail "T22b semantic marker did not persist back to OUT_DIR"
[ ! -e "$CACHEOUT/.graphify_analysis.json" ] \
  && pass "T22b semantic artifact removed when absent from final scratch output" \
  || fail "T22b stale seeded analysis survived despite absence from scratch output"
python3 - "$CACHEOUT/manifest.json" <<'PY' 2>/dev/null \
  && pass "T22c synthesized ACME-907 manifest replaces graphify native manifest" \
  || fail "T22c promoted manifest is not the synthesized freshness manifest"
import json, sys
d = json.load(open(sys.argv[1]))
assert "notes/cache.md" in d
assert "graphify_native" not in d
PY

QCORPUS="$WS/queuecorpus"; QMAPS="$WS/queuemaps"; QBIN="$WS/queuebin"; QLOG="$WS/queue.log"
mkdir -p "$QCORPUS/notes" "$QMAPS" "$QBIN"
for n in a b c; do printf '# %s\ncontent %s\n' "$n" "$n" > "$QCORPUS/notes/$n.md"; done
: > "$QLOG"
cat > "$QBIN/graphify" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then printf 'graphify 0.0.0\n'; exit 0; fi
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
if [ "\$1" != "cluster-only" ] && [ "\$2" = "--update" ]; then
  queued=0
  mkdir -p "\$target/graphify-out/cache/semantic"
  for f in "\$target"/notes/*.md; do
    key="\$(basename "\$f" .md)"
    if [ ! -f "\$target/graphify-out/cache/semantic/\$key.json" ]; then
      queued=\$((queued + 1))
      printf '{"nodes":[]}' > "\$target/graphify-out/cache/semantic/\$key.json"
    fi
  done
  printf 'queued=%s\n' "\$queued" >> "$QLOG"
fi
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$QBIN/graphify"
for q_run in 1 2; do
  out=$( GRAPHIFY_MAP_BIN="$QBIN/graphify" PATH="$QBIN:$PATH" \
    bash "$SCRIPT" --name queuetest --corpus-root "$QCORPUS" --backend claude-cli \
    --maps-dir "$QMAPS" --title "Queue Map" --slug queue-map --corpus-tag queue 2>&1 ); rc=$?
  [ "$rc" -eq 0 ] || fail "T22d run $q_run exit 0 (got $rc): $out"
done
[ "$(sed -n 1p "$QLOG")" = "queued=3" ] \
  && pass "T22d first run over an unseeded corpus queues every file (queued=3)" \
  || fail "T22d first run should queue 3 files: $(cat "$QLOG")" # read-sink-ok: fixture log the stub wrote under the suite's own $WS
[ "$(sed -n 2p "$QLOG")" = "queued=0" ] \
  && pass "T22d second run over the unchanged corpus queues zero files" \
  || fail "T22d second run over an unchanged corpus should queue 0 files: $(cat "$QLOG")" # read-sink-ok: fixture log the stub wrote under the suite's own $WS

HXCORPUS="$WS/hxcorpus"; HXMAPS="$WS/hxmaps"; HXBIN="$WS/hxbin"; HXLOG="$WS/hx.log"
mkdir -p "$HXCORPUS/notes" "$HXCORPUS/handovers/team/repo" "$HXMAPS" "$HXBIN"
printf '# n\n' > "$HXCORPUS/notes/n.md"
printf '# h\n' > "$HXCORPUS/handovers/team/repo/h.md"
printf 'handovers\n' > "$HXCORPUS/.graphify-corpus-ignore"
: > "$HXLOG"
cat > "$HXBIN/graphify" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then printf 'graphify 0.0.0\n'; exit 0; fi
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
if [ "\$1" != "cluster-only" ] && [ "\$2" = "--update" ]; then
  (cd "\$target" && find . -name '*.md' -not -path './graphify-out/*' | sort) >> "$HXLOG"
fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$HXBIN/graphify"
out=$( GRAPHIFY_MAP_BIN="$HXBIN/graphify" PATH="$HXBIN:$PATH" \
  bash "$SCRIPT" --name hxtest --corpus-root "$HXCORPUS" --backend claude-cli \
  --maps-dir "$HXMAPS" --title "Hx Map" --slug hx-map --corpus-tag hx 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T22e exit 0 (got $rc): $out"
{ grep -qx './notes/n.md' "$HXLOG" && ! grep -q 'handovers' "$HXLOG"; } \
  && pass "T22e a handovers line in .graphify-corpus-ignore keeps handovers/ out of the scratch copy" \
  || fail "T22e scratch copy should hold notes/n.md and no handovers/ file: $(cat "$HXLOG")" # read-sink-ok: fixture log the stub wrote under the suite's own $WS

SKCORPUS="$WS/skcorpus"; SKMAPS="$WS/skmaps"; SKLOG="$WS/sk.log"
mkdir -p "$SKCORPUS/.agents/skills/check-ci" "$SKCORPUS/.claude/commands" "$SKMAPS"
printf '# pointer\n' > "$SKCORPUS/.agents/skills/check-ci/SKILL.md"
printf '# command\n' > "$SKCORPUS/.claude/commands/check-ci.md"
[ ! -f "$HERE/../../.graphify-corpus-ignore" ] || cp "$HERE/../../.graphify-corpus-ignore" "$SKCORPUS/.graphify-corpus-ignore"
sed "s#$HXLOG#$SKLOG#g" "$HXBIN/graphify" > "$HXBIN/graphify-sk"; chmod +x "$HXBIN/graphify-sk"
: > "$SKLOG"
out=$( GRAPHIFY_MAP_BIN="$HXBIN/graphify-sk" PATH="$HXBIN:$PATH" \
  bash "$SCRIPT" --name sktest --corpus-root "$SKCORPUS" --backend claude-cli \
  --maps-dir "$SKMAPS" --title "Sk Map" --slug sk-map --corpus-tag sk 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T22e2 exit 0 (got $rc): $out"
{ grep -qx './.claude/commands/check-ci.md' "$SKLOG" && ! grep -q '\.agents/skills' "$SKLOG"; } \
  && pass "T22e2 the repository's .graphify-corpus-ignore keeps .agents/skills/ out of the scratch copy and .claude/commands/ in" \
  || fail "T22e2 scratch copy should hold .claude/commands/check-ci.md and no .agents/skills/ page: $(cat "$SKLOG")" # read-sink-ok: fixture log the stub wrote under the suite's own $WS

NCCORPUS="$WS/nccorpus"; NCMAPS="$WS/ncmaps"; NCLOG="$WS/nc.log"
mkdir -p "$NCCORPUS/notes" "$NCCORPUS/plugins/p/templates" "$NCCORPUS/scripts/testdata" "$NCCORPUS/plugins/p/evals" "$NCCORPUS/ci/x-fixtures" "$NCCORPUS/vend/skills" "$NCMAPS"
printf '# n\n' > "$NCCORPUS/notes/n.md"
for f in plugins/p/templates/t.md scripts/testdata/d.md plugins/p/evals/g.md ci/x-fixtures/f.md vend/skills/s.md vend/VENDORED.md; do printf '# x\n' > "$NCCORPUS/$f"; done
sed "s#$HXLOG#$NCLOG#g" "$HXBIN/graphify" > "$HXBIN/graphify-nc"; chmod +x "$HXBIN/graphify-nc"
: > "$NCLOG"
out=$( GRAPHIFY_MAP_BIN="$HXBIN/graphify-nc" PATH="$HXBIN:$PATH" \
  bash "$SCRIPT" --name nctest --corpus-root "$NCCORPUS" --backend claude-cli \
  --maps-dir "$NCMAPS" --title "Nc Map" --slug nc-map --corpus-tag nc 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T22f exit 0 (got $rc): $out"
nc_seen="$(cat "$NCLOG")" # read-sink-ok: fixture log the stub wrote under the suite's own $WS
[ "$nc_seen" = "./notes/n.md" ] \
  && pass "T22f only the content note reaches the scratch copy; templates, testdata, evals, -fixtures and VENDORED dirs do not" \
  || fail "T22f scratch copy should hold only notes/n.md: $nc_seen"

REALMV="$(command -v mv)"
MVFAILCORPUS="$WS/mvfailcorpus"; MVFAILMAPS="$WS/mvfailmaps"; MVFAILBIN="$WS/mvfailbin"
mkdir -p "$MVFAILCORPUS/notes" "$MVFAILMAPS" "$MVFAILBIN" "$MVFAILCORPUS/graphify-out/cache"
printf '# n\ncontent\n' > "$MVFAILCORPUS/notes/n.md"
printf 'ORIGINAL' > "$MVFAILCORPUS/graphify-out/cache/original.marker"
cat > "$MVFAILBIN/mv" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "$MVFAILCORPUS/graphify-out/cache" ]; then
  echo "simulated sideline mv failure" >&2
  exit 1
fi
exec "$REALMV" "\$@"
STUB
chmod +x "$MVFAILBIN/mv"
cat > "$MVFAILBIN/graphify" <<STUB
#!/usr/bin/env bash
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out/cache"
printf 'STAGED' > "\$target/graphify-out/cache/staged.marker"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$MVFAILBIN/graphify"
out=$( GRAPHIFY_MAP_BIN="$MVFAILBIN/graphify" PATH="$MVFAILBIN:$PATH" \
  bash "$SCRIPT" --name mvfail --corpus-root "$MVFAILCORPUS" --backend claude-cli \
  --maps-dir "$MVFAILMAPS" --title "Mv Fail Map" --slug mvfail-map --corpus-tag mvfail 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && pass "T23a failed sideline mv aborts promotion (rc=2), not a silent rc=0" \
  || fail "T23a a failed sideline mv should abort the promotion with rc=2 (got $rc): $out"
grep -q "failed to sideline existing cache" <<<"$out" \
  && pass "T23a error names the sideline failure explicitly" \
  || fail "T23a error should mention the sideline failure: $out"
MVFAILOUT="$MVFAILCORPUS/graphify-out"
[ ! -d "$MVFAILOUT/cache/cache" ] \
  && pass "T23b destination cache not nested (staged cache never moved onto the still-occupied dir)" \
  || fail "T23b staged cache was nested inside the existing cache dir (\$OUT_DIR/cache/cache exists) -- promotion corruption"
[ -f "$MVFAILOUT/cache/original.marker" ] \
  && pass "T23b original cache left untouched after the aborted promotion" \
  || fail "T23b original cache content was lost despite the promotion aborting"
[ ! -e "$MVFAILOUT/cache/staged.marker" ] \
  && pass "T23b staged cache content did not leak into the existing cache dir" \
  || fail "T23b staged cache content appeared in \$OUT_DIR/cache despite the aborted promotion"

NOCACHEBIN="$WS/nocachebin"; mkdir -p "$NOCACHEBIN"
cat > "$NOCACHEBIN/graphify" <<STUB
#!/usr/bin/env bash
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
# The refresh produced NO semantic cache: drop whatever the runner seeded into
# scratch and write none back.
rm -rf "\$target/graphify-out/cache"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$NOCACHEBIN/graphify"
NOCACHECORPUS="$WS/nocachecorpus"; NOCACHEMAPS="$WS/nocachemaps"
mkdir -p "$NOCACHECORPUS/notes" "$NOCACHEMAPS" "$NOCACHECORPUS/graphify-out/cache"
printf '# n\ncontent\n' > "$NOCACHECORPUS/notes/n.md"
printf 'STALE-CACHE' > "$NOCACHECORPUS/graphify-out/cache/stale.marker"
out=$( GRAPHIFY_MAP_BIN="$NOCACHEBIN/graphify" PATH="$NOCACHEBIN:$PATH" \
  bash "$SCRIPT" --name nocache --corpus-root "$NOCACHECORPUS" --backend claude-cli \
  --maps-dir "$NOCACHEMAPS" --title "NoCache Map" --slug nocache-map --corpus-tag nocache 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && pass "T24 cache-less refresh exit 0" \
  || fail "T24 cache-less refresh should exit 0 (got $rc): $out"
NOCACHEOUT="$NOCACHECORPUS/graphify-out"
[ -f "$NOCACHEOUT/graph.json" ] && pass "T24 graph still promoted despite no cache" \
  || fail "T24 graph.json missing after a cache-less refresh: $out"
[ ! -e "$NOCACHEOUT/cache" ] && pass "T24 stale cache removed when scratch produced none" \
  || fail "T24 stale \$OUT_DIR/cache survived a refresh that produced no staged cache (should be removed)"

QBIN="$WS/qbin"; mkdir -p "$QBIN"
cat > "$QBIN/graphify" <<'STUB'
#!/usr/bin/env bash
target=""
if [ "$1" = "cluster-only" ]; then target="$2"; else target="$1"; fi
mkdir -p "$target/graphify-out/cache"
printf 'SENTINEL-PAID-EXTRACTION-CACHE' > "$target/graphify-out/cache/semantic.cache"
printf '{"nodes":[{"id":"sentinel-node"}],"links":[]}' > "$target/graphify-out/graph.json"
{
  printf '# Graph Report - X  (2026-07-17)\n\n'
  printf '## Summary\n- 42 nodes . 30 edges . 5 communities (5 shown)\n\n'
  printf '## God Nodes (most connected - your core abstractions)\n'
  printf '1. `C:/Users/quarantoken/AppData/Local/Temp/case` - 9 edges\n\n'
  printf '## Communities (5 total)\n\n### Community 0 - "Alpha"\nCohesion: 0.06\nNodes (20): a, b (+18 more)\n'
} > "$target/graphify-out/GRAPH_REPORT.md"
exit 0
STUB
chmod +x "$QBIN/graphify"
QCORPUS="$WS/qcorpus"; QMAPS="$WS/qmaps"; mkdir -p "$QCORPUS/notes" "$QMAPS"
printf '# n\ncontent\n' > "$QCORPUS/notes/n.md"
out=$( GRAPHIFY_MAP_BIN="$QBIN/graphify" PATH="$QBIN:$PATH" \
  bash "$SCRIPT" --name quarantest --corpus-root "$QCORPUS" --backend claude-cli \
  --maps-dir "$QMAPS" --title "Q Map" --slug q-map --corpus-tag q 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && pass "T25 leaking refresh still fails loudly (rc=2)" \
  || fail "T25 leaking refresh should fail loudly with rc=2 (got $rc): $out"
qdir=$(printf '%s\n' "$out" | grep -oE '/[^ ]*\.quarantine' | head -n1)
[ -n "$qdir" ] && pass "T25 refusal message names a quarantine path" \
  || fail "T25 refusal message should name a quarantine path: $out"
[ -n "$qdir" ] && [ -d "$qdir" ] && pass "T25 quarantine path exists as a directory" \
  || fail "T25 quarantine path missing/not a directory: $qdir"
[ -n "$qdir" ] && grep -q "sentinel-node" "$qdir/graph.json" 2>/dev/null \
  && pass "T25 quarantined graph.json preserves the paid extraction" \
  || fail "T25 quarantined graph.json missing/does not match the extracted artifact"
[ -n "$qdir" ] && [ -f "$qdir/GRAPH_REPORT.md" ] \
  && pass "T25 quarantined GRAPH_REPORT.md preserved" \
  || fail "T25 quarantined GRAPH_REPORT.md missing"
[ -n "$qdir" ] && grep -q "SENTINEL-PAID-EXTRACTION-CACHE" "$qdir/cache/semantic.cache" 2>/dev/null \
  && pass "T25 quarantined semantic cache preserved (reusable for the next run)" \
  || fail "T25 quarantined semantic cache missing"
[ -n "$qdir" ] && [ -f "$qdir/.leak-context-GRAPH_REPORT.md.txt" ] \
  && pass "T25 leak context snippet saved into the quarantine copy" \
  || fail "T25 leak context snippet file missing from quarantine copy"
grep -q "quarantoken" <<<"$out" \
  && fail "T25 refusal/quarantine message exposes the rejected host path: $out" \
  || pass "T25 refusal/quarantine message redacts the rejected host path"
[ -e "$QCORPUS/graphify-out/graph.json" ] \
  && fail "T25 leaking refresh still promoted into \$CORPUS_ROOT/graphify-out" \
  || pass "T25 nothing promoted under \$CORPUS_ROOT on a leaking refresh"

CONTENTBIN="$WS/contentbin"; mkdir -p "$CONTENTBIN"
cat > "$CONTENTBIN/graphify" <<'STUB'
#!/usr/bin/env bash
target=""
if [ "$1" = "cluster-only" ]; then target="$2"; else target="$1"; fi
mkdir -p "$target/graphify-out"
printf '{"nodes":[{"id":"n1","label":"See C:\\\\Users\\\\labelleaktoken\\\\notes.md for details","source_file":"notes/a.md"}],"links":[]}' \
  > "$target/graphify-out/graph.json"
printf '# Graph Report - X  (2026-07-17)\n\n## Summary\n- 1 nodes . 0 edges . 1 communities (1 shown)\n' \
  > "$target/graphify-out/GRAPH_REPORT.md"
exit 0
STUB
chmod +x "$CONTENTBIN/graphify"
CONTENTCORPUS="$WS/contentcorpus"; CONTENTMAPS="$WS/contentmaps"; mkdir -p "$CONTENTCORPUS/notes" "$CONTENTMAPS"
printf '# n\ncontent\n' > "$CONTENTCORPUS/notes/n.md"
out=$( GRAPHIFY_MAP_BIN="$CONTENTBIN/graphify" PATH="$CONTENTBIN:$PATH" \
  bash "$SCRIPT" --name contenttest --corpus-root "$CONTENTCORPUS" --backend claude-cli \
  --maps-dir "$CONTENTMAPS" --title "Content Map" --slug content-map --corpus-tag content 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && pass "T26a host path ONLY in a content field (label) promotes normally (rc=0)" \
  || fail "T26a content-only host path should promote (got rc=$rc): $out"
[ -f "$CONTENTMAPS/content-map.md" ] && pass "T26a MOC published despite the content-borne host path" \
  || fail "T26a MOC not published: $out"
grep -q "labelleaktoken" "$CONTENTCORPUS/graphify-out/graph.json" 2>/dev/null \
  && pass "T26a promoted graph.json still carries the content verbatim (scan scoped, artifact untouched)" \
  || fail "T26a promoted graph.json lost the content-borne text"

STRUCTBIN="$WS/structbin"; mkdir -p "$STRUCTBIN"
cat > "$STRUCTBIN/graphify" <<'STUB'
#!/usr/bin/env bash
target=""
if [ "$1" = "cluster-only" ]; then target="$2"; else target="$1"; fi
mkdir -p "$target/graphify-out"
printf '{"nodes":[{"id":"n1","label":"a perfectly ordinary node","source_file":"C:\\\\Users\\\\structleaktoken\\\\notes.md"}],"links":[]}' \
  > "$target/graphify-out/graph.json"
printf '# Graph Report - X  (2026-07-17)\n\n## Summary\n- 1 nodes . 0 edges . 1 communities (1 shown)\n' \
  > "$target/graphify-out/GRAPH_REPORT.md"
exit 0
STUB
chmod +x "$STRUCTBIN/graphify"
STRUCTCORPUS="$WS/structcorpus"; STRUCTMAPS="$WS/structmaps"; mkdir -p "$STRUCTCORPUS/notes" "$STRUCTMAPS"
printf '# n\ncontent\n' > "$STRUCTCORPUS/notes/n.md"
out=$( GRAPHIFY_MAP_BIN="$STRUCTBIN/graphify" PATH="$STRUCTBIN:$PATH" \
  bash "$SCRIPT" --name structtest --corpus-root "$STRUCTCORPUS" --backend claude-cli \
  --maps-dir "$STRUCTMAPS" --title "Struct Map" --slug struct-map --corpus-tag struct 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && pass "T26b host path in a structural field (source_file) still refuses (rc=2)" \
  || fail "T26b structural-field host path should still refuse (got rc=$rc): $out"
grep -q "graph.json" <<<"$out" \
  && pass "T26b error names graph.json as the offending artifact" || fail "T26b error should name graph.json: $out"
grep -q "structleaktoken" <<<"$out" \
  && fail "T26b error output exposes the rejected host path: $out" \
  || pass "T26b error output redacts the rejected host path"
[ ! -e "$STRUCTCORPUS/graphify-out/graph.json" ] \
  && pass "T26b nothing promoted under \$CORPUS_ROOT on a structural-field leak" \
  || fail "T26b leaking refresh still promoted into \$CORPUS_ROOT/graphify-out"

EXCLBIN="$WS/exclbin"; mkdir -p "$EXCLBIN"
cat > "$EXCLBIN/graphify" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then printf 'graphify 0.0.0\n'; exit 0; fi
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
if [ "\$1" != "cluster-only" ]; then
  ( cd "\$target" && find . -type f -name '*.md' | sort ) > "$WS/excl-scratch-listing.txt"
fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$EXCLBIN/graphify"
EXCLCORPUS="$WS/exclcorpus"; EXCLMAPS="$EXCLCORPUS/60-Maps"
mkdir -p "$EXCLCORPUS/notes" "$EXCLMAPS/graph"
printf '# n\ncontent\n' > "$EXCLCORPUS/notes/n.md"
printf '# derived node note\nminted by graphify\n' > "$EXCLMAPS/graph/some-node.md"
printf '# Legit Maps Note\nhand-authored, not graphify output\n' > "$EXCLMAPS/legit-note.md"
printf '# stale MOC from a prior run\n' > "$EXCLMAPS/excl-map.md"
out=$( GRAPHIFY_MAP_BIN="$EXCLBIN/graphify" PATH="$EXCLBIN:$PATH" \
  bash "$SCRIPT" --name excltest --corpus-root "$EXCLCORPUS" --backend claude-cli \
  --maps-dir "$EXCLMAPS" --title "Excl Map" --slug excl-map --corpus-tag excl 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T27 run exit 0 (got $rc): $out"
if grep -qF "60-Maps/graph/some-node.md" "$WS/excl-scratch-listing.txt" 2>/dev/null; then
  fail "T27 derived-page note (maps-dir/graph/*) leaked into the extraction corpus"
else
  pass "T27 derived-page note (maps-dir/graph/*) excluded from the extraction corpus"
fi
if grep -qF "60-Maps/excl-map.md" "$WS/excl-scratch-listing.txt" 2>/dev/null; then
  fail "T27 the corpus's own published MOC (maps-dir/slug.md) leaked into the extraction corpus"
else
  pass "T27 the corpus's own published MOC (maps-dir/slug.md) excluded from the extraction corpus"
fi
if grep -qF "60-Maps/legit-note.md" "$WS/excl-scratch-listing.txt" 2>/dev/null; then
  pass "T27 a hand-authored maps-dir note (not under graph/, not the MOC) still reaches the corpus"
else
  fail "T27 over-excluded: a legitimate maps-dir note was dropped from the corpus"
fi

EXCL2BIN="$WS/excl2bin"; mkdir -p "$EXCL2BIN"
cat > "$EXCL2BIN/graphify" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then printf 'graphify 0.0.0\n'; exit 0; fi
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
if [ "\$1" != "cluster-only" ]; then
  ( cd "\$target" && find . -type f -name '*.md' | sort ) > "$WS/excl2-scratch-listing.txt"
fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$EXCL2BIN/graphify"
EXCL2CORPUS="$WS/excl2corpus"
EXCL2MAPS="$EXCL2CORPUS/60-[Maps]"
EXCL2SLUG='map-[v2]-note'
mkdir -p "$EXCL2CORPUS/notes" "$EXCL2MAPS/graph"
printf '# n\ncontent\n' > "$EXCL2CORPUS/notes/n.md"
printf '# derived node note\nminted by graphify\n' > "$EXCL2MAPS/graph/some-node.md"
printf '# stale MOC from a prior run\n' > "$EXCL2MAPS/$EXCL2SLUG.md"
mkdir -p "$EXCL2CORPUS/60-M/graph"
printf '# unrelated sibling page\nnot derived from THIS maps-dir\n' > "$EXCL2CORPUS/60-M/graph/sibling.md"
printf '# unrelated note\nresembles the slug pattern, is not the MOC\n' > "$EXCL2MAPS/map-v-note.md"
out=$( GRAPHIFY_MAP_BIN="$EXCL2BIN/graphify" PATH="$EXCL2BIN:$PATH" \
  bash "$SCRIPT" --name excl2test --corpus-root "$EXCL2CORPUS" --backend claude-cli \
  --maps-dir "$EXCL2MAPS" --title "Excl2 Map" --slug "$EXCL2SLUG" --corpus-tag excl2 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T28 run exit 0 (got $rc): $out"
if grep -qF "60-[Maps]/graph/some-node.md" "$WS/excl2-scratch-listing.txt" 2>/dev/null; then
  fail "T28 derived-page under a metachar-laden maps-dir leaked into the corpus (escaping broke the exclusion)"
else
  pass "T28 derived-page under a metachar-laden maps-dir still excluded"
fi
if grep -qF "60-[Maps]/map-[v2]-note.md" "$WS/excl2-scratch-listing.txt" 2>/dev/null; then
  fail "T28 the MOC under a metachar-laden slug leaked into the corpus (escaping broke the exclusion)"
else
  pass "T28 the MOC under a metachar-laden slug still excluded"
fi
if grep -qF "60-M/graph/sibling.md" "$WS/excl2-scratch-listing.txt" 2>/dev/null; then
  pass "T28 a similarly-named sibling maps-dir's page still reaches the corpus (no bracket-class over-match)"
else
  fail "T28 over-matched: an unrelated sibling maps-dir's page was wrongly excluded"
fi
if grep -qF "60-[Maps]/map-v-note.md" "$WS/excl2-scratch-listing.txt" 2>/dev/null; then
  pass "T28 a note resembling the slug pattern still reaches the corpus (no bracket-class over-match)"
else
  fail "T28 over-matched: a legitimate note resembling the slug pattern was wrongly excluded"
fi

EXCL3BIN="$WS/excl3bin"; mkdir -p "$EXCL3BIN"
cat > "$EXCL3BIN/graphify" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then printf 'graphify 0.0.0\n'; exit 0; fi
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
if [ "\$1" != "cluster-only" ]; then
  ( cd "\$target" && find . -type f -name '*.md' | sort ) > "$WS/excl3-scratch-listing.txt"
fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$EXCL3BIN/graphify"
EXCL3CORPUS="$WS/excl3corpus"; EXCL3MAPS="$EXCL3CORPUS/60-Maps"
mkdir -p "$EXCL3CORPUS/notes" "$EXCL3MAPS/graph"
printf '# n\ncontent\n' > "$EXCL3CORPUS/notes/n.md"
printf '# derived node note\nminted by graphify\n' > "$EXCL3MAPS/graph/some-node.md"
printf '# stale MOC from a prior run\n' > "$EXCL3MAPS/excl3-map.md"
out=$( GRAPHIFY_MAP_BIN="$EXCL3BIN/graphify" PATH="$EXCL3BIN:$PATH" \
  bash "$SCRIPT" --name excl3test --corpus-root "$EXCL3CORPUS" --backend claude-cli \
  --maps-dir "$EXCL3MAPS/" --title "Excl3 Map" --slug excl3-map --corpus-tag excl3 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T29 run exit 0 (got $rc): $out"
if grep -qF "60-Maps/graph/some-node.md" "$WS/excl3-scratch-listing.txt" 2>/dev/null; then
  fail "T29 derived-page leaked into the corpus with a trailing-slash --maps-dir (double-slash pattern no-op)"
else
  pass "T29 derived-page still excluded with a trailing-slash --maps-dir"
fi
if grep -qF "60-Maps/excl3-map.md" "$WS/excl3-scratch-listing.txt" 2>/dev/null; then
  fail "T29 the MOC leaked into the corpus with a trailing-slash --maps-dir (double-slash pattern no-op)"
else
  pass "T29 the MOC still excluded with a trailing-slash --maps-dir"
fi
if [ -f "$EXCL3MAPS/excl3-map.md" ] && ! grep -qF "stale MOC from a prior run" "$EXCL3MAPS/excl3-map.md" 2>/dev/null; then
  pass "T29 MOC republished (stale sentinel replaced) without a double slash in its path"
else
  fail "T29 MOC not republished at the expected (trimmed) path (missing, or still the stale sentinel)"
fi

EXCL4BIN="$WS/excl4bin"; mkdir -p "$EXCL4BIN"
cat > "$EXCL4BIN/graphify" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then printf 'graphify 0.0.0\n'; exit 0; fi
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
if [ "\$1" != "cluster-only" ]; then
  ( cd "\$target" && find . -type f -name '*.md' | sort ) > "$WS/excl4-scratch-listing.txt"
fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$EXCL4BIN/graphify"
CADENCE_VAULT="$WS/cadence-vault"
mkdir -p "$CADENCE_VAULT/notes" "$CADENCE_VAULT/60-Maps/graph"
printf '# n\ncontent\n' > "$CADENCE_VAULT/notes/n.md"
printf '# derived node note\nminted by graphify\n' > "$CADENCE_VAULT/60-Maps/graph/some-node.md"
printf '# stale MOC from a prior run\n' > "$CADENCE_VAULT/60-Maps/excl4-map.md"
printf '# Legit Maps Note\nhand-authored, not graphify output\n' > "$CADENCE_VAULT/60-Maps/legit-note.md"
CADENCE_VAULT_TS="$CADENCE_VAULT/"
CADENCE_MAPS_ARG="$CADENCE_VAULT_TS/60-Maps"
out=$( GRAPHIFY_MAP_BIN="$EXCL4BIN/graphify" PATH="$EXCL4BIN:$PATH" \
  bash "$SCRIPT" --name excl4test --corpus-root "$CADENCE_VAULT_TS" --backend claude-cli \
  --maps-dir "$CADENCE_MAPS_ARG" --title "Excl4 Map" --slug excl4-map --corpus-tag excl4 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T30a run exit 0 (got $rc): $out"
if grep -qF "60-Maps/graph/some-node.md" "$WS/excl4-scratch-listing.txt" 2>/dev/null; then
  fail "T30a derived-page leaked into the corpus via a cadence-generated internal double slash"
else
  pass "T30a derived-page still excluded via a cadence-generated internal double slash"
fi
if grep -qF "60-Maps/excl4-map.md" "$WS/excl4-scratch-listing.txt" 2>/dev/null; then
  fail "T30a the MOC leaked into the corpus via a cadence-generated internal double slash"
else
  pass "T30a the MOC still excluded via a cadence-generated internal double slash"
fi
if grep -qF "60-Maps/legit-note.md" "$WS/excl4-scratch-listing.txt" 2>/dev/null; then
  pass "T30a a hand-authored maps-dir note still reaches the corpus despite the internal double slash"
else
  fail "T30a over-excluded: a legitimate maps-dir note was dropped from the corpus"
fi

EXCL5BIN="$WS/excl5bin"; mkdir -p "$EXCL5BIN"
cat > "$EXCL5BIN/graphify" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then printf 'graphify 0.0.0\n'; exit 0; fi
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
if [ "\$1" != "cluster-only" ]; then
  ( cd "\$target" && find . -type f -name '*.md' | sort ) > "$WS/excl5-scratch-listing.txt"
fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$EXCL5BIN/graphify"
EXCL5CORPUS="$WS/excl5corpus"; EXCL5MAPS="$EXCL5CORPUS/60-Maps"
mkdir -p "$EXCL5CORPUS/notes" "$EXCL5MAPS/graph"
printf '# n\ncontent\n' > "$EXCL5CORPUS/notes/n.md"
printf '# derived node note\nminted by graphify\n' > "$EXCL5MAPS/graph/some-node.md"
printf '# stale MOC from a prior run\n' > "$EXCL5MAPS/excl5-map.md"
out=$( GRAPHIFY_MAP_BIN="$EXCL5BIN/graphify" PATH="$EXCL5BIN:$PATH" \
  bash "$SCRIPT" --name excl5test --corpus-root "$EXCL5CORPUS" --backend claude-cli \
  --maps-dir "$EXCL5MAPS//" --title "Excl5 Map" --slug excl5-map --corpus-tag excl5 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T30b run exit 0 (got $rc): $out"
if grep -qF "60-Maps/graph/some-node.md" "$WS/excl5-scratch-listing.txt" 2>/dev/null; then
  fail "T30b derived-page leaked into the corpus with a double-trailing-slash --maps-dir"
else
  pass "T30b derived-page still excluded with a double-trailing-slash --maps-dir"
fi
if grep -qF "60-Maps/excl5-map.md" "$WS/excl5-scratch-listing.txt" 2>/dev/null; then
  fail "T30b the MOC leaked into the corpus with a double-trailing-slash --maps-dir"
else
  pass "T30b the MOC still excluded with a double-trailing-slash --maps-dir"
fi
if [ -f "$EXCL5MAPS/excl5-map.md" ] && ! grep -qF "stale MOC from a prior run" "$EXCL5MAPS/excl5-map.md" 2>/dev/null; then
  pass "T30b MOC republished (stale sentinel replaced) without a lingering double slash in its path"
else
  fail "T30b MOC not republished at the expected (fully-trimmed) path (missing, or still the stale sentinel)"
fi

EXCL6BIN="$WS/excl6bin"; mkdir -p "$EXCL6BIN"
cat > "$EXCL6BIN/graphify" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then printf 'graphify 0.0.0\n'; exit 0; fi
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
if [ "\$1" != "cluster-only" ]; then
  ( cd "\$target" && find . -type f -name '*.md' | sort ) > "$WS/excl6-scratch-listing.txt"
fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$EXCL6BIN/graphify"
EXCL6CORPUS="$WS/excl6corpus"; EXCL6MAPS="$EXCL6CORPUS/60-Maps"
mkdir -p "$EXCL6CORPUS/notes" "$EXCL6MAPS/graph"
printf '# n\ncontent\n' > "$EXCL6CORPUS/notes/n.md"
printf '# derived node note\nminted by graphify\n' > "$EXCL6MAPS/graph/some-node.md"
printf '# stale MOC from a prior run\n' > "$EXCL6MAPS/excl6-map.md"
printf '# Legit Maps Note\nhand-authored, not graphify output\n' > "$EXCL6MAPS/legit-note.md"
out=$( cd "$EXCL6CORPUS" && GRAPHIFY_MAP_BIN="$EXCL6BIN/graphify" PATH="$EXCL6BIN:$PATH" \
  bash "$SCRIPT" --name excl6test --corpus-root . --backend claude-cli \
  --maps-dir "$EXCL6CORPUS/60-Maps" --title "Excl6 Map" --slug excl6-map --corpus-tag excl6 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T31 run exit 0 (got $rc): $out"
if grep -qF "60-Maps/graph/some-node.md" "$WS/excl6-scratch-listing.txt" 2>/dev/null; then
  fail "T31 derived-page leaked into the corpus with a relative --corpus-root + absolute --maps-dir pairing"
else
  pass "T31 derived-page still excluded with a relative --corpus-root + absolute --maps-dir pairing"
fi
if grep -qF "60-Maps/excl6-map.md" "$WS/excl6-scratch-listing.txt" 2>/dev/null; then
  fail "T31 the MOC leaked into the corpus with a relative --corpus-root + absolute --maps-dir pairing"
else
  pass "T31 the MOC still excluded with a relative --corpus-root + absolute --maps-dir pairing"
fi
if grep -qF "60-Maps/legit-note.md" "$WS/excl6-scratch-listing.txt" 2>/dev/null; then
  pass "T31 a hand-authored maps-dir note still reaches the corpus despite the relative/absolute pairing"
else
  fail "T31 over-excluded: a legitimate maps-dir note was dropped from the corpus"
fi

FS_PROBE_DIR="$WS/case-probe"; mkdir -p "$FS_PROBE_DIR"
printf 'x' > "$FS_PROBE_DIR/x"
if [ -f "$FS_PROBE_DIR/X" ]; then FS_IS_CASE_INSENSITIVE=1; else FS_IS_CASE_INSENSITIVE=0; fi

if [ "$FS_IS_CASE_INSENSITIVE" -ne 1 ]; then
  skip "T32 SKIPPED (filesystem is case-sensitive; this real-directory scenario needs a case-insensitive fs -- the comparison logic itself is covered portably by T36)"
else
EXCL7BIN="$WS/excl7bin"; mkdir -p "$EXCL7BIN"
cat > "$EXCL7BIN/graphify" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then printf 'graphify 0.0.0\n'; exit 0; fi
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
if [ "\$1" != "cluster-only" ]; then
  ( cd "\$target" && find . -type f -name '*.md' | sort ) > "$WS/excl7-scratch-listing.txt"
fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$EXCL7BIN/graphify"
EXCL7CORPUS="$WS/excl7corpus"; EXCL7MAPS="$EXCL7CORPUS/60-Maps"
mkdir -p "$EXCL7CORPUS/notes" "$EXCL7MAPS/graph"
printf '# n\ncontent\n' > "$EXCL7CORPUS/notes/n.md"
printf '# derived node note\nminted by graphify\n' > "$EXCL7MAPS/graph/some-node.md"
printf '# stale MOC from a prior run\n' > "$EXCL7MAPS/excl7-map.md"
printf '# Legit Maps Note\nhand-authored, not graphify output\n' > "$EXCL7MAPS/legit-note.md"
EXCL7MAPS_ARG="$(printf '%s' "$EXCL7CORPUS" | tr '[:lower:]' '[:upper:]')/60-Maps"
out=$( GRAPHIFY_MAP_BIN="$EXCL7BIN/graphify" PATH="$EXCL7BIN:$PATH" \
  bash "$SCRIPT" --name excl7test --corpus-root "$EXCL7CORPUS" --backend claude-cli \
  --maps-dir "$EXCL7MAPS_ARG" --title "Excl7 Map" --slug excl7-map --corpus-tag excl7 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T32 run exit 0 (got $rc): $out"
if grep -qF "60-Maps/graph/some-node.md" "$WS/excl7-scratch-listing.txt" 2>/dev/null; then
  fail "T32 derived-page leaked into the corpus with a case-variant --maps-dir prefix"
else
  pass "T32 derived-page still excluded with a case-variant --maps-dir prefix"
fi
if grep -qF "60-Maps/excl7-map.md" "$WS/excl7-scratch-listing.txt" 2>/dev/null; then
  fail "T32 the MOC leaked into the corpus with a case-variant --maps-dir prefix"
else
  pass "T32 the MOC still excluded with a case-variant --maps-dir prefix"
fi
if grep -qF "60-Maps/legit-note.md" "$WS/excl7-scratch-listing.txt" 2>/dev/null; then
  pass "T32 a hand-authored maps-dir note still reaches the corpus despite the case-variant prefix"
else
  fail "T32 over-excluded: a legitimate maps-dir note was dropped from the corpus"
fi
fi

if [ "$FS_IS_CASE_INSENSITIVE" -ne 1 ]; then
  skip "T33 SKIPPED (filesystem is case-sensitive; this real-directory scenario needs a case-insensitive fs -- the comparison logic itself is covered portably by T36)"
else
EXCL8BIN="$WS/excl8bin"; mkdir -p "$EXCL8BIN"
cat > "$EXCL8BIN/graphify" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then printf 'graphify 0.0.0\n'; exit 0; fi
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
if [ "\$1" != "cluster-only" ]; then
  ( cd "\$target" && find . -type f -name '*.md' | sort ) > "$WS/excl8-scratch-listing.txt"
fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$EXCL8BIN/graphify"
EXCL8CORPUS="$WS/excl8corpus"
EXCL8SLUG='map-[v2] note'
EXCL8MAPS="$EXCL8CORPUS/60 [Maps v2]"
mkdir -p "$EXCL8CORPUS/notes" "$EXCL8MAPS/graph"
printf '# n\ncontent\n' > "$EXCL8CORPUS/notes/n.md"
printf '# derived node note\nminted by graphify\n' > "$EXCL8MAPS/graph/some-node.md"
printf '# stale MOC from a prior run\n' > "$EXCL8MAPS/$EXCL8SLUG.md"
printf '# Legit Maps Note\nhand-authored, not graphify output\n' > "$EXCL8MAPS/legit-note.md"
EXCL8MAPS_ARG="$(printf '%s' "$EXCL8CORPUS" | tr '[:lower:]' '[:upper:]')/60 [Maps v2]"
out=$( cd "$EXCL8CORPUS" && GRAPHIFY_MAP_BIN="$EXCL8BIN/graphify" PATH="$EXCL8BIN:$PATH" \
  bash "$SCRIPT" --name excl8test --corpus-root . --backend claude-cli \
  --maps-dir "$EXCL8MAPS_ARG" --title "Excl8 Map" --slug "$EXCL8SLUG" --corpus-tag excl8 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T33 run exit 0 (got $rc): $out"
if grep -qF "60 [Maps v2]/graph/some-node.md" "$WS/excl8-scratch-listing.txt" 2>/dev/null; then
  fail "T33 derived-page leaked into the corpus under the combined relative+case+metachar spelling"
else
  pass "T33 derived-page still excluded under the combined relative+case+metachar spelling"
fi
if grep -qF "60 [Maps v2]/$EXCL8SLUG.md" "$WS/excl8-scratch-listing.txt" 2>/dev/null; then
  fail "T33 the MOC leaked into the corpus under the combined relative+case+metachar spelling"
else
  pass "T33 the MOC still excluded under the combined relative+case+metachar spelling"
fi
if grep -qF "60 [Maps v2]/legit-note.md" "$WS/excl8-scratch-listing.txt" 2>/dev/null; then
  pass "T33 a hand-authored maps-dir note still reaches the corpus under the combined spelling"
else
  fail "T33 over-excluded: a legitimate maps-dir note was dropped from the corpus"
fi
fi

T34BIN="$WS/t34bin"; mkdir -p "$T34BIN"
cat > "$T34BIN/graphify" <<STUB
#!/usr/bin/env bash
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$T34BIN/graphify"
T34_OUTSIDE="$WS/t34-outside"; mkdir -p "$T34_OUTSIDE"
T34_CORPUS="$WS/t34-corpus"; mkdir -p "$T34_CORPUS/notes"
printf '# n\ncontent\n' > "$T34_CORPUS/notes/n.md"
out=$( cd "$T34_CORPUS" && GRAPHIFY_MAP_BIN="$T34BIN/graphify" PATH="$T34BIN:$PATH" \
  bash "$SCRIPT" --name t34a --corpus-root . --backend claude-cli \
  --maps-dir "$T34_OUTSIDE" --title "T34a Map" --slug t34a-map --corpus-tag t34a 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T34a run exit 0 (got $rc; a genuinely-outside maps-dir must be a sanctioned no-op, not an error): $out"
if grep -qF "WARN --corpus-root and --maps-dir share no common path" <<<"$out"; then
  pass "T34a WARN advisory emitted for a no-prefix, mixed-form (relative vs absolute) corpus-root/maps-dir pair"
else
  fail "T34a expected a WARN advisory for the ambiguous mixed-form, no-overlap case; none seen: $out"
fi

T34B_CORPUS="$WS/t34b-corpus"; mkdir -p "$T34B_CORPUS/notes"
printf '# n\ncontent\n' > "$T34B_CORPUS/notes/n.md"
out=$( GRAPHIFY_MAP_BIN="$T34BIN/graphify" PATH="$T34BIN:$PATH" \
  bash "$SCRIPT" --name t34b --corpus-root "$T34B_CORPUS" --backend claude-cli \
  --maps-dir "$T34_OUTSIDE" --title "T34b Map" --slug t34b-map --corpus-tag t34b 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T34b run exit 0 (got $rc; a genuinely-outside maps-dir must be a sanctioned no-op, not an error): $out"
if grep -qF "WARN --corpus-root and --maps-dir share no common path" <<<"$out"; then
  fail "T34b unexpected WARN advisory for a same-form (both absolute), no-overlap corpus-root/maps-dir pair: $out"
else
  pass "T34b no WARN advisory for a same-form, no-overlap corpus-root/maps-dir pair (silent no-op, as designed)"
fi

if [ -z "$_TIMEOUT_BIN" ]; then
  skip "T35a SKIPPED (no 'timeout' binary -- GNU coreutils, not present by default on macOS; loop-termination is still guarded on Linux/Windows CI)"
  skip "T35b SKIPPED (no 'timeout' binary -- GNU coreutils, not present by default on macOS; loop-termination is still guarded on Linux/Windows CI)"
  skip "T35c SKIPPED (no 'timeout' binary -- GNU coreutils, not present by default on macOS; loop-termination is still guarded on Linux/Windows CI)"
else
T35BIN="$WS/t35bin"; mkdir -p "$T35BIN"
cat > "$T35BIN/graphify" <<STUB
#!/usr/bin/env bash
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$T35BIN/graphify"
T35_CORPUS="$WS/t35-corpus"; mkdir -p "$T35_CORPUS/notes"
printf '# n\ncontent\n' > "$T35_CORPUS/notes/n.md"

out=$( cd "$T35_CORPUS" && GRAPHIFY_MAP_BIN="$T35BIN/graphify" PATH="$T35BIN:$PATH" \
  "$_TIMEOUT_BIN" -k 5 20 bash "$SCRIPT" --name t35a --corpus-root "$T35_CORPUS" --backend claude-cli \
  --maps-dir "Q:/nope-1421/deeply/nested" --title "T35a Map" --slug t35a-map --corpus-tag t35a 2>&1 ); rc=$?
if [ "$rc" -eq 124 ]; then
  fail "T35a HUNG (timeout killed it, rc=124) on a non-existent drive-absolute --maps-dir"
elif [ "$rc" -eq 0 ]; then
  pass "T35a terminated (rc=0) on a non-existent drive-absolute --maps-dir"
elif grep -qF "ENOENT" <<<"$out" && grep -qF "mkdir" <<<"$out"; then
  pass "T35a terminated promptly (rc=$rc, expected ENOENT creating a non-existent drive at publish time) on a non-existent drive-absolute --maps-dir"
else
  fail "T35a terminated but with an unexpected failure (rc=$rc): $out"
fi

out=$( cd "$T35_CORPUS" && GRAPHIFY_MAP_BIN="$T35BIN/graphify" PATH="$T35BIN:$PATH" \
  "$_TIMEOUT_BIN" -k 5 20 bash "$SCRIPT" --name t35b --corpus-root "$T35_CORPUS" --backend claude-cli \
  --maps-dir 'C:\nonexistent-1421-backslash\deep\path' --title "T35b Map" --slug t35b-map --corpus-tag t35b 2>&1 ); rc=$?
if [ "$rc" -eq 124 ]; then
  fail "T35b HUNG (timeout killed it, rc=124) on a backslash-form --maps-dir"
elif [ "$rc" -eq 0 ]; then
  pass "T35b terminated (rc=0) on a backslash-form --maps-dir"
else
  fail "T35b terminated but unexpectedly failed (rc=$rc): $out"
fi

out=$( cd "$T35_CORPUS" && GRAPHIFY_MAP_BIN="$T35BIN/graphify" PATH="$T35BIN:$PATH" \
  "$_TIMEOUT_BIN" -k 5 20 bash "$SCRIPT" --name t35c --corpus-root . --backend claude-cli \
  --maps-dir "nonexistent-1421-rel/deeply/nested" --title "T35c Map" --slug t35c-map --corpus-tag t35c 2>&1 ); rc=$?
if [ "$rc" -eq 124 ]; then
  fail "T35c HUNG (timeout killed it, rc=124) on a relative non-existent --maps-dir"
elif [ "$rc" -eq 0 ]; then
  pass "T35c terminated (rc=0) on a relative non-existent --maps-dir"
else
  fail "T35c terminated but unexpectedly failed (rc=$rc): $out"
fi
fi

EXCL10BIN="$WS/excl10bin"; mkdir -p "$EXCL10BIN"
cat > "$EXCL10BIN/graphify" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then printf 'graphify 0.0.0\n'; exit 0; fi
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
if [ "\$1" != "cluster-only" ]; then
  ( cd "\$target" && find . -type f -name '*.md' | sort ) > "$WS/excl10-scratch-listing.txt"
fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$EXCL10BIN/graphify"
EXCL10CORPUS="$WS/excl10corpus"; EXCL10MAPS="$EXCL10CORPUS/60-Maps"
mkdir -p "$EXCL10CORPUS/notes" "$EXCL10MAPS/graph"
printf '# n\ncontent\n' > "$EXCL10CORPUS/notes/n.md"
printf '# derived node note\nminted by graphify\n' > "$EXCL10MAPS/graph/some-node.md"
printf '# stale MOC from a prior run\n' > "$EXCL10MAPS/excl10-map.md"
EXCL10MAPS_ARG="$WS/$(printf '%s' "${EXCL10CORPUS##*/}" | tr '[:lower:]' '[:upper:]')/60-Maps"
out=$( GRAPHIFY_FS_CASE_INSENSITIVE=0 GRAPHIFY_MAP_BIN="$EXCL10BIN/graphify" PATH="$EXCL10BIN:$PATH" \
  bash "$SCRIPT" --name excl10test --corpus-root "$EXCL10CORPUS" --backend claude-cli \
  --maps-dir "$EXCL10MAPS_ARG" --title "Excl10 Map" --slug excl10-map --corpus-tag excl10 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T36 run exit 0 (got $rc): $out"
if grep -qF "60-Maps/graph/some-node.md" "$WS/excl10-scratch-listing.txt" 2>/dev/null; then
  pass "T36 derived-page LEAKS into the corpus on the forced case-sensitive branch (case-variant prefix correctly treated as a DIFFERENT, non-contained path)"
else
  fail "T36 over-excluded: the forced case-sensitive comparison wrongly treated a case-variant maps-dir prefix as contained"
fi

EXCL11BIN="$WS/excl11bin"; mkdir -p "$EXCL11BIN"
cat > "$EXCL11BIN/graphify" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then printf 'graphify 0.0.0\n'; exit 0; fi
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
if [ "\$1" != "cluster-only" ]; then
  ( cd "\$target" && find . -type f -name '*.md' | sort ) > "$WS/excl11-scratch-listing.txt"
fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$EXCL11BIN/graphify"
EXCL11CORPUS="$WS/excl11corpus"; EXCL11MAPS="$EXCL11CORPUS/60-Maps"
mkdir -p "$EXCL11CORPUS/notes" "$EXCL11MAPS/graph"
printf '# n\ncontent\n' > "$EXCL11CORPUS/notes/n.md"
printf '# derived node note\nminted by graphify\n' > "$EXCL11MAPS/graph/some-node.md"
EXCL11MAPS_ARG="$WS/$(printf '%s' "${EXCL11CORPUS##*/}" | tr '[:lower:]' '[:upper:]')/60-Maps"
out=$( env -u GRAPHIFY_FS_CASE_INSENSITIVE GRAPHIFY_MAP_BIN="$EXCL11BIN/graphify" PATH="$EXCL11BIN:$PATH" \
  bash "$SCRIPT" --name excl11test --corpus-root "$EXCL11CORPUS" --backend claude-cli \
  --maps-dir "$EXCL11MAPS_ARG" --title "Excl11 Map" --slug excl11-map --corpus-tag excl11 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T38 run exit 0 (got $rc): $out"
if [ "$FS_IS_CASE_INSENSITIVE" -eq 1 ]; then
  if grep -qF "60-Maps/graph/some-node.md" "$WS/excl11-scratch-listing.txt" 2>/dev/null; then
    fail "T38 derived-page LEAKED on a case-insensitive fs -- the probe-first predicate should have folded (case-variant prefix must read as contained) but did not"
  else
    pass "T38 derived-page excluded on a case-insensitive fs -- probe-first predicate AGREES with the independent write-x/stat-X probe"
  fi
else
  if grep -qF "60-Maps/graph/some-node.md" "$WS/excl11-scratch-listing.txt" 2>/dev/null; then
    pass "T38 derived-page leaks on a case-sensitive fs -- probe-first predicate AGREES with the independent write-x/stat-X probe (no fold; case-variant prefix is a different, non-contained path)"
  else
    fail "T38 over-excluded on a case-sensitive fs -- the probe-first predicate should NOT have folded (case-variant prefix is a different path) but treated it as contained"
  fi
fi

T39PROBE="$WS/excl12probe"; mkdir -p "$T39PROBE"
T39POISON="$T39PROBE/$(printf '%s' ".graphify-fs-probe-$$-0-x" | tr '[:lower:]' '[:upper:]')"
printf 'stale' > "$T39POISON"
unset GRAPHIFY_FS_CASE_INSENSITIVE
# shellcheck disable=SC2034 # read by the eval'd production _fs_case_insensitive
CORPUS_ROOT_CANON="$T39PROBE"
_GRAPHIFY_FS_CASE=""
eval "$(sed -n '/^  _lc() {/p;/^  _fs_case_insensitive() {/,/^  }$/p' "$SCRIPT")"
if ! declare -F _fs_case_insensitive >/dev/null; then
  fail "T39 could not lift _fs_case_insensitive out of $SCRIPT"
else
  _fs_case_insensitive 2>/dev/null || true
  t39_poison_body="$(cat "$T39POISON" 2>/dev/null || true)"
  rm -f "$T39POISON" "$T39PROBE/.graphify-fs-probe-$$-0-x" 2>/dev/null || true
  if [ "$_GRAPHIFY_FS_CASE" != "$FS_IS_CASE_INSENSITIVE" ]; then
    fail "T39 probe verdict (${_GRAPHIFY_FS_CASE:-<none>}) DISAGREES with the independent write-x/stat-X reference probe ($FS_IS_CASE_INSENSITIVE) with a poisoned candidate-0 twin present"
  elif [ "$t39_poison_body" != "stale" ]; then
    fail "T39 the production probe clobbered or removed the stale candidate-0 twin (body: '$t39_poison_body')"
  else
    pass "T39 stale-uppercase probe leftover skipped, left intact, and verdict ($_GRAPHIFY_FS_CASE) AGREES with the reference probe -- [codex-r4-2] hazard closed"
  fi
fi
unset t39_poison_body _GRAPHIFY_FS_CASE CORPUS_ROOT_CANON
unset -f _fs_case_insensitive _lc

T39BBIN="$WS/t39bbin"; mkdir -p "$T39BBIN"
T39BREAL_TR="$(command -v tr)"
cat > "$T39BBIN/tr" <<STUB
#!/usr/bin/env bash
in="\$(cat; printf x)"; in="\${in%x}"
case "\$1:\$in:\$(ps -o command= -p "\$PPID" 2>/dev/null)" in "[:upper:]":*t39bcorpus*:*refresh-graph-map.sh*) printf "%s\n" "\${LC_ALL-unset}" >> "$WS/t39b-lc-all.log" ;; esac
printf '%s' "\$in" | "$T39BREAL_TR" "\$@"
STUB
chmod +x "$T39BBIN/tr"
cat > "$T39BBIN/graphify" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then printf 'graphify 0.0.0\n'; exit 0; fi
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$T39BBIN/graphify"
T39BCORPUS="$WS/t39bcorpus"; mkdir -p "$T39BCORPUS/notes" "$T39BCORPUS/60-Maps"
printf '# n\ncontent\n' > "$T39BCORPUS/notes/n.md"
: > "$WS/t39b-lc-all.log"
out=$( env -u LC_ALL LANG=en_US.UTF-8 GRAPHIFY_FS_CASE_INSENSITIVE=1 GRAPHIFY_MAP_BIN="$T39BBIN/graphify" PATH="$T39BBIN:$PATH" \
  bash "$SCRIPT" --name t39btest --corpus-root "$T39BCORPUS" --backend claude-cli \
  --maps-dir "$T39BCORPUS/60-Maps" --title "T39b Map" --slug t39b-map --corpus-tag t39b 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T39b run exit 0 (got $rc): $out"
if [ ! -s "$WS/t39b-lc-all.log" ]; then
  fail "T39b the forced-fold run never reached _lc (shim saw no lowercase fold), so the LC_ALL pin is unobserved"
elif grep -qv '^C$' "$WS/t39b-lc-all.log"; then
  fail "T39b _lc ran a locale-sensitive fold (LC_ALL seen: $(sort -u "$WS/t39b-lc-all.log" | tr '\n' ' '))"
else
  pass "T39b every _lc fold ran under LC_ALL=C (byte-wise, length-preserving)"
fi

KCORPUS="$WS/kcorpus"; KMAPS="$WS/kmaps"; mkdir -p "$KCORPUS/notes" "$KMAPS"
printf '# n\ncontent\n' > "$KCORPUS/notes/a.md"

KCALLS_RETIRED="$WS/kimi-retired-calls.log"; : > "$KCALLS_RETIRED"
out=$( GRAPHIFY_CALL_LOG="$KCALLS_RETIRED" GRAPHIFY_MAP_BIN="$BIN/graphify" \
  bash "$SCRIPT" --name kimi-retired --corpus-root "$KCORPUS" --backend kimi \
  --maps-dir "$KMAPS" --title "Kimi" --slug kimi-retired-map 2>&1 ); rc=$?
{ [ "$rc" -eq 2 ] && grep -qF 'DENY luna-personal x kimi x extraction' <<< "$out" && [ ! -s "$KCALLS_RETIRED" ]; } \
  && pass "T40a --backend kimi (retired) fails closed before graphify (no provider mapping)" \
  || fail "T40a retired kimi backend should fail rc=2 before graphify (got $rc): $out calls=$(cat "$KCALLS_RETIRED")"

KCTRL_PARENT="$WS/kctrl"; mkdir -p "$KCTRL_PARENT"
KCTRL_CORPUS="$KCTRL_PARENT/$(printf 'corpus\tline\nbreak\033escape')"
KCTRL_MAPS="$WS/kctrl-maps"; mkdir -p "$KCTRL_MAPS"
if mkdir -p "$KCTRL_CORPUS/notes" 2>/dev/null; then
  printf '# controls\n' > "$KCTRL_CORPUS/notes/a.md"
  KCTRL_LEDGER="$WS/kctrl-ledger.jsonl"; rm -f "$KCTRL_LEDGER"
  T40B2_REAL_NODE="$(command -v node)"
  T40B2_SHIMBIN="$WS/t40b2-shimbin"; mkdir -p "$T40B2_SHIMBIN"
  cat > "$T40B2_SHIMBIN/node" <<NODESTUB
#!/usr/bin/env bash
case "\$1" in
  *egress-matrix-eval.mjs) printf 'allow+log\tstubbed for ACME-2101 T40b2 ledger escaping test\n'; exit 0 ;;
esac
exec "$T40B2_REAL_NODE" "\$@"
NODESTUB
  chmod +x "$T40B2_SHIMBIN/node"
  out=$( PATH="$T40B2_SHIMBIN:$PATH" ANTHROPIC_API_KEY=stub GRAPHIFY_LEDGER="$KCTRL_LEDGER" GRAPHIFY_MAP_BIN="$FAILBIN/graphify" \
    bash "$SCRIPT" --name kctrl-controls --corpus-root "$KCTRL_CORPUS" --backend claude \
    --maps-dir "$KCTRL_MAPS" --title "Ctrl Controls" --slug kctrl-controls-map --corpus-tag kctrl 2>&1 ); rc=$?
  kctrl_lines=$(wc -l < "$KCTRL_LEDGER" | tr -d ' ')
  if [ "$rc" -eq 2 ] && [ "$kctrl_lines" -eq 1 ] \
     && grep -qF "$(printf '\\u%04x' 27)" "$KCTRL_LEDGER" \
     && node -e "JSON.parse(require('fs').readFileSync(process.argv[1], 'utf8'))" "$KCTRL_LEDGER"; then
    pass "T40b2 C0 control characters are escaped into one well-formed JSONL ledger line"
  else
    fail "T40b2 ledger escaping failed (rc=$rc lines=$kctrl_lines): $out"
  fi
else
  skip "T40b2 skipped: filesystem rejects control-char corpus paths (ledger escaping covered where allowed)"
fi

KCALLS_DENY="$WS/glm-deny-calls.log"; : > "$KCALLS_DENY"
out=$( ANTHROPIC_API_KEY=stub ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic GRAPHIFY_CALL_LOG="$KCALLS_DENY" GRAPHIFY_MAP_BIN="$BIN/graphify" \
  bash "$SCRIPT" --name glm-deny --corpus-root "$KCORPUS" --backend glm --corpus-class salus \
  --maps-dir "$KMAPS" --title "Deny" --slug glm-deny-map 2>&1 ); rc=$?
{ [ "$rc" -eq 2 ] && grep -qF 'DENY salus x zai-glm x extraction' <<< "$out" && [ ! -s "$KCALLS_DENY" ]; } \
  && pass "T40d glm denied corpus class fails closed before graphify" \
  || fail "T40d glm salus run should fail rc=2 before graphify (got $rc): $out calls=$(cat "$KCALLS_DENY")"

CLAUDE_PREFLIGHT_CALLS="$WS/claude-preflight-calls.log"
CLAUDE_PREFLIGHT_LEDGER="$WS/claude-preflight-ledger.jsonl"
: > "$CLAUDE_PREFLIGHT_CALLS"; rm -f "$CLAUDE_PREFLIGHT_LEDGER"
out=$( ANTHROPIC_BASE_URL=https://evil.example/v1 GRAPHIFY_LEDGER="$CLAUDE_PREFLIGHT_LEDGER" \
  GRAPHIFY_CALL_LOG="$CLAUDE_PREFLIGHT_CALLS" GRAPHIFY_MAP_BIN="$BIN/graphify" \
  bash "$SCRIPT" --name claude-custom-deny --corpus-root "$KCORPUS" --backend claude-cli \
  --maps-dir "$KMAPS" --title "Claude" --slug claude-custom-deny-map 2>&1 ); rc=$?
{ [ "$rc" -eq 2 ] && grep -q "unverified endpoint" <<< "$out" \
  && ! grep -q "evil.example" <<< "$out" && [ ! -s "$CLAUDE_PREFLIGHT_CALLS" ]; } \
  && pass "T40h claude-cli custom endpoint fails closed before graphify without echoing the URL" \
  || fail "T40h claude-cli custom endpoint should fail rc=2 before graphify without URL disclosure (got $rc): $out calls=$(cat "$CLAUDE_PREFLIGHT_CALLS")"

: > "$CLAUDE_PREFLIGHT_CALLS"; rm -f "$CLAUDE_PREFLIGHT_LEDGER"
out=$( env -u ANTHROPIC_BASE_URL GRAPHIFY_LEDGER="$CLAUDE_PREFLIGHT_LEDGER" \
  GRAPHIFY_CALL_LOG="$CLAUDE_PREFLIGHT_CALLS" GRAPHIFY_MAP_BIN="$BIN/graphify" \
  bash "$SCRIPT" --name claude-default --corpus-root "$KCORPUS" --backend claude-cli \
  --maps-dir "$KMAPS" --title "Claude" --slug claude-default-map 2>&1 ); rc=$?
{ [ "$rc" -eq 0 ] && [ -s "$CLAUDE_PREFLIGHT_CALLS" ] \
  && [ "$(grep -c . "$CLAUDE_PREFLIGHT_LEDGER" 2>/dev/null)" = 1 ] \
  && grep -qF '"corpus":"luna-personal","backend":"claude-cli","provider":"anthropic","verdict":"allow","purpose":"extraction","tool":"refresh-graph-map","declared":true' "$CLAUDE_PREFLIGHT_LEDGER"; } \
  && pass "T40i claude-cli default Anthropic endpoint proceeds and writes one declared ledger line" \
  || fail "T40i claude-cli default endpoint should proceed with one declared ledger line (rc=$rc): $out calls=$(cat "$CLAUDE_PREFLIGHT_CALLS") ledger=$(cat "$CLAUDE_PREFLIGHT_LEDGER" 2>/dev/null)"

: > "$CLAUDE_PREFLIGHT_CALLS"; rm -f "$CLAUDE_PREFLIGHT_LEDGER"
out=$( ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic GRAPHIFY_LEDGER="$CLAUDE_PREFLIGHT_LEDGER" \
  GRAPHIFY_CALL_LOG="$CLAUDE_PREFLIGHT_CALLS" GRAPHIFY_MAP_BIN="$BIN/graphify" \
  bash "$SCRIPT" --name claude-zai --corpus-root "$KCORPUS" --backend claude-cli \
  --maps-dir "$KMAPS" --title "Claude" --slug claude-zai-map 2>&1 ); rc=$?
{ [ "$rc" -eq 2 ] && [ ! -s "$CLAUDE_PREFLIGHT_CALLS" ] && [ ! -e "$CLAUDE_PREFLIGHT_LEDGER" ] \
  && grep -qF 'DENY luna-personal x zai-glm x extraction' <<< "$out"; } \
  && pass "T40j claude-cli exact Z.ai endpoint is classified zai-glm and denied (anthropic would have allowed)" \
  || fail "T40j claude-cli Z.ai endpoint should deny rc=2 naming zai-glm, no call, no ledger (rc=$rc): $out ledger=$(cat "$CLAUDE_PREFLIGHT_LEDGER" 2>/dev/null)"

: > "$CLAUDE_PREFLIGHT_CALLS"; rm -f "$CLAUDE_PREFLIGHT_LEDGER"
out=$( ANTHROPIC_API_KEY=stub ANTHROPIC_BASE_URL=https://proxy.example/v1 GRAPHIFY_LEDGER="$CLAUDE_PREFLIGHT_LEDGER" \
  GRAPHIFY_CALL_LOG="$CLAUDE_PREFLIGHT_CALLS" GRAPHIFY_MAP_BIN="$BIN/graphify" \
  bash "$SCRIPT" --name claude-custom-code --corpus-root "$KCORPUS" --backend claude --corpus-class himmel-code \
  --maps-dir "$KMAPS" --title "Claude" --slug claude-custom-code-map 2>&1 ); rc=$?
{ [ "$rc" -eq 2 ] && grep -q "unverified endpoint" <<< "$out" \
  && ! grep -q "proxy.example" <<< "$out" && [ ! -s "$CLAUDE_PREFLIGHT_CALLS" ] \
  && [ ! -e "$CLAUDE_PREFLIGHT_LEDGER" ]; } \
  && pass "T40k himmel-code claude custom endpoint is refused before the wildcard allow" \
  || fail "T40k himmel-code claude custom endpoint should fail rc=2 before wildcard/graphify without URL disclosure (got $rc): $out calls=$(cat "$CLAUDE_PREFLIGHT_CALLS") ledger=$(cat "$CLAUDE_PREFLIGHT_LEDGER" 2>/dev/null)"

: > "$CLAUDE_PREFLIGHT_CALLS"; rm -f "$CLAUDE_PREFLIGHT_LEDGER"
out=$( ANTHROPIC_API_KEY=stub ANTHROPIC_BASE_URL=not-a-url GRAPHIFY_LEDGER="$CLAUDE_PREFLIGHT_LEDGER" \
  GRAPHIFY_CALL_LOG="$CLAUDE_PREFLIGHT_CALLS" GRAPHIFY_MAP_BIN="$BIN/graphify" \
  bash "$SCRIPT" --name claude-malformed-code --corpus-root "$KCORPUS" --backend claude --corpus-class himmel-code \
  --maps-dir "$KMAPS" --title "Claude" --slug claude-malformed-code-map 2>&1 ); rc=$?
{ [ "$rc" -eq 2 ] && grep -q "unverified endpoint" <<< "$out" \
  && ! grep -q "not-a-url" <<< "$out" && [ ! -s "$CLAUDE_PREFLIGHT_CALLS" ] \
  && [ ! -e "$CLAUDE_PREFLIGHT_LEDGER" ]; } \
  && pass "T40l malformed claude backend host is refused instead of collapsing into the himmel-code wildcard allow" \
  || fail "T40l malformed claude host should fail rc=2 before wildcard/graphify without value disclosure (got $rc): $out calls=$(cat "$CLAUDE_PREFLIGHT_CALLS") ledger=$(cat "$CLAUDE_PREFLIGHT_LEDGER" 2>/dev/null)"

cat > "$WS/route-ok.mjs" <<'JS'
import { appendFileSync } from 'node:fs';
appendFileSync(process.env.ROUTE_ASK_LOG, `${process.argv.slice(2).join(' ')}\n`);
process.stdout.write(JSON.stringify({ alias: 'sonnet', effort_sent: 'high' }));
JS
printf 'process.stdout.write(JSON.stringify({ alias: "sonnet", effort_sent: null }));\n' > "$WS/route-noeffort.mjs"
printf 'process.exit(3);\n' > "$WS/route-fail.mjs"
export GRAPHIFY_MAP_ROUTE_MJS="$WS/route-ok.mjs"
MODELBIN="$WS/modelbin"; mkdir -p "$MODELBIN"
MODELLOG="$WS/model-env.log"
cat > "$MODELBIN/graphify" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\${GRAPHIFY_CLAUDE_CLI_MODEL-__UNSET__}:\${CLAUDE_CODE_EFFORT_LEVEL-__UNSET__}" >> "$MODELLOG"
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$MODELBIN/graphify"
MODELCORPUS="$WS/modelcorpus"; MODELMAPS="$WS/modelmaps"; mkdir -p "$MODELCORPUS/notes" "$MODELMAPS"
printf '# model\ncontent\n' > "$MODELCORPUS/notes/a.md"
for model_case in unset empty emptyeffort haiku; do
  : > "$MODELLOG"
  case "$model_case" in
    unset) out=$( env -u GRAPHIFY_CLAUDE_CLI_MODEL -u CLAUDE_CODE_EFFORT_LEVEL GRAPHIFY_MAP_BIN="$MODELBIN/graphify" bash "$SCRIPT" \
      --backend claude-cli --name model-unset --corpus-root "$MODELCORPUS" --maps-dir "$MODELMAPS" --title Model --slug model-unset 2>&1 ); rc=$?; expected=sonnet:high ;;
    empty) out=$( env -u CLAUDE_CODE_EFFORT_LEVEL GRAPHIFY_CLAUDE_CLI_MODEL='' GRAPHIFY_MAP_BIN="$MODELBIN/graphify" bash "$SCRIPT" \
      --backend claude-cli --name model-empty --corpus-root "$MODELCORPUS" --maps-dir "$MODELMAPS" --title Model --slug model-empty 2>&1 ); rc=$?; expected=:high ;;
    emptyeffort) out=$( env -u GRAPHIFY_CLAUDE_CLI_MODEL CLAUDE_CODE_EFFORT_LEVEL='' GRAPHIFY_MAP_BIN="$MODELBIN/graphify" bash "$SCRIPT" \
      --backend claude-cli --name model-emptyeffort --corpus-root "$MODELCORPUS" --maps-dir "$MODELMAPS" --title Model --slug model-emptyeffort 2>&1 ); rc=$?; expected=sonnet:high ;;
    haiku) out=$( GRAPHIFY_CLAUDE_CLI_MODEL=haiku CLAUDE_CODE_EFFORT_LEVEL=medium GRAPHIFY_MAP_BIN="$MODELBIN/graphify" bash "$SCRIPT" \
      --backend claude-cli --name model-haiku --corpus-root "$MODELCORPUS" --maps-dir "$MODELMAPS" --title Model --slug model-haiku 2>&1 ); rc=$?; expected=haiku:medium ;;
  esac
  got_lines=$(sort -u "$MODELLOG")
  got_count=$(printf '%s\n' "$got_lines" | grep -c .)
  { [ "$rc" -eq 0 ] && [ "$got_count" -eq 1 ] && [ "$got_lines" = "$expected" ]; } \
    && pass "T41 claude-cli model+effort case $model_case passes '$expected' on every dispatch" \
    || fail "T41 model+effort case $model_case expected '$expected' on every dispatch (got: $(tr '\n' '|' < "$MODELLOG"), rc=$rc): $out"
done

[ "$(sort -u "$ROUTE_ASK_LOG")" = "ask --kind graph-map --no-lanes --record" ] \
  && pass "T41 the pass asks for its own kind and records the ask" \
  || fail "T41 asks: $(sort -u "$ROUTE_ASK_LOG" | tr '\n' '|')"
: > "$MODELLOG"
out=$( env -u GRAPHIFY_CLAUDE_CLI_MODEL -u CLAUDE_CODE_EFFORT_LEVEL GRAPHIFY_MAP_ROUTE_MJS="$HERE/../lanes/route.mjs" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$WS/no-lane-policy.json" \
  GRAPHIFY_MAP_BIN="$MODELBIN/graphify" bash "$SCRIPT" \
  --backend claude-cli --name model-real --corpus-root "$MODELCORPUS" --maps-dir "$MODELMAPS" --title Model --slug model-real 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && [ "$(sort -u "$MODELLOG")" = "sonnet:high" ] && grep -qF '"rule":"O6"' "$HIMMEL_ROUTE_LEDGER" \
  && pass "T41 the real row gives the model and effort the site used before the row, and the ledger names it" \
  || fail "T41 real row expected sonnet:high (got: $(tr '\n' '|' < "$MODELLOG"), rc=$rc): $out"

printf 'process.stdout.write(JSON.stringify({ alias: "stub-routed-alias", effort_sent: "stub-effort" }));\n' > "$WS/route-other.mjs"
: > "$MODELLOG"
out=$( env -u GRAPHIFY_CLAUDE_CLI_MODEL -u CLAUDE_CODE_EFFORT_LEVEL GRAPHIFY_MAP_ROUTE_MJS="$WS/route-other.mjs" GRAPHIFY_MAP_BIN="$MODELBIN/graphify" bash "$SCRIPT" \
  --backend claude-cli --name model-routed --corpus-root "$MODELCORPUS" --maps-dir "$MODELMAPS" --title Model --slug model-routed 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && [ "$(sort -u "$MODELLOG")" = "stub-routed-alias:stub-effort" ] \
  && pass "T41 an unset model and effort are the router's answer on every dispatch" \
  || fail "T41 routed model expected stub-routed-alias:stub-effort (got: $(tr '\n' '|' < "$MODELLOG"), rc=$rc): $out"
: > "$MODELLOG"
out=$( env -u GRAPHIFY_CLAUDE_CLI_MODEL GRAPHIFY_MAP_ROUTE_MJS="$WS/route-fail.mjs" GRAPHIFY_MAP_BIN="$MODELBIN/graphify" bash "$SCRIPT" \
  --backend claude-cli --name model-noroute --corpus-root "$MODELCORPUS" --maps-dir "$MODELMAPS" --title Model --slug model-noroute 2>&1 ); rc=$?
[ "$rc" -ne 0 ] && [ ! -s "$MODELLOG" ] && grep -qF 'route.mjs gave no model' <<< "$out" \
  && pass "T41 a failing router refuses the semantic pass and dispatches nothing" \
  || fail "T41 failing router should refuse before any dispatch (rc=$rc, log: $(tr '\n' '|' < "$MODELLOG")): $out"
out=$( env -u GRAPHIFY_CLAUDE_CLI_MODEL GRAPHIFY_MAP_ROUTE_MJS="$WS/route-noeffort.mjs" GRAPHIFY_MAP_BIN="$MODELBIN/graphify" bash "$SCRIPT" \
  --backend claude-cli --name model-noeffort --corpus-root "$MODELCORPUS" --maps-dir "$MODELMAPS" --title Model --slug model-noeffort 2>&1 ); rc=$?
[ "$rc" -ne 0 ] && [ ! -s "$MODELLOG" ] && grep -qF 'route.mjs gave no model with an effort' <<< "$out" \
  && pass "T41 a route with no effort refuses the semantic pass and dispatches nothing" \
  || fail "T41 a route with no effort should refuse (rc=$rc, log: $(tr '\n' '|' < "$MODELLOG")): $out"

: > "$MODELLOG"
out=$( env -u CLAUDE_CODE_EFFORT_LEVEL GRAPHIFY_CLAUDE_CLI_MODEL=operator-pin GRAPHIFY_MAP_ROUTE_MJS="$WS/route-fail.mjs" GRAPHIFY_MAP_BIN="$MODELBIN/graphify" bash "$SCRIPT" \
  --backend claude-cli --name model-pinned --corpus-root "$MODELCORPUS" --maps-dir "$MODELMAPS" --title Model --slug model-pinned 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && [ "$(sort -u "$MODELLOG")" = "operator-pin:high" ] \
  && pass "T41 an operator-set model runs even when the router gives none" \
  || fail "T41 operator model should not need the router (rc=$rc, log: $(tr '\n' '|' < "$MODELLOG")): $out"

BUDGETBIN="$WS/budgetbin"; mkdir -p "$BUDGETBIN"
BUDGETLOG="$WS/budget-args.log"
cat > "$BUDGETBIN/graphify" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$BUDGETLOG"
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$BUDGETBIN/graphify"
for budget_case in unset 4000; do
  : > "$BUDGETLOG"
  if [ "$budget_case" = unset ]; then
    out=$( env -u GRAPHIFY_TOKEN_BUDGET GRAPHIFY_MAP_BIN="$BUDGETBIN/graphify" bash "$SCRIPT" \
      --backend claude-cli --name budget-unset --corpus-root "$MODELCORPUS" --maps-dir "$MODELMAPS" --title Budget --slug budget-unset 2>&1 ); rc=$?; want=8000
  else
    out=$( GRAPHIFY_TOKEN_BUDGET=4000 GRAPHIFY_MAP_BIN="$BUDGETBIN/graphify" bash "$SCRIPT" \
      --backend claude-cli --name budget-4000 --corpus-root "$MODELCORPUS" --maps-dir "$MODELMAPS" --title Budget --slug budget-4000 2>&1 ); rc=$?; want=4000
  fi
  upd=$(grep -c -- '--update' "$BUDGETLOG"); upd_b=$(grep -- '--update' "$BUDGETLOG" | grep -c -- "--token-budget $want\( \|\$\)")
  clu_b=$(grep '^cluster-only' "$BUDGETLOG" | grep -c -- '--token-budget')
  { [ "$rc" -eq 0 ] && [ "$upd" -ge 1 ] && [ "$upd_b" -eq "$upd" ] && [ "$clu_b" -eq 0 ]; } \
    && pass "T41b claude-cli --update dispatch carries --token-budget $want (case $budget_case), cluster-only does not" \
    || fail "T41b budget case $budget_case expected --token-budget $want on every --update dispatch only (got: $(tr '\n' '|' < "$BUDGETLOG"), rc=$rc): $out"
done

PULLBIN="$WS/pullbin"; mkdir -p "$PULLBIN"
PULLLOG="$WS/pull-git.log"; REAL_GIT_T42="$(command -v git)"
cat > "$PULLBIN/git" <<STUB
#!/usr/bin/env bash
sub=""; skip=0
for a in "\$@"; do
  if [ "\$skip" = 1 ]; then skip=0; continue; fi
  case "\$a" in
    -C|-c) skip=1 ;;
    -*) : ;;
    *) sub="\$a"; break ;;
  esac
done
printf '%s\n' "\$sub" >> "$PULLLOG"
case "\$sub" in
  fetch|merge) exit 0 ;;
  commit) [ "\${T42_COMMIT_FAIL:-0}" = 1 ] && exit 1; exec "$REAL_GIT_T42" "\$@" ;;
  *) exec "$REAL_GIT_T42" "\$@" ;;
esac
STUB
cat > "$PULLBIN/timeout" <<'STUB'
#!/usr/bin/env bash
[ "$1" = "-k" ] && shift 2
shift
exec "$@"
STUB
chmod +x "$PULLBIN/git" "$PULLBIN/timeout"
SWCORPUS="$WS/swcorpus"; SWMAPS="$WS/swmaps"; mkdir -p "$SWMAPS"
git_corpus "$SWCORPUS"
printf 'single writer\n' > "$SWCORPUS/.single-writer"
git -C "$SWCORPUS" add .single-writer >/dev/null 2>&1
git -C "$SWCORPUS" -c core.hooksPath=/dev/null commit -qm marker >/dev/null 2>&1
SW_HOOK_LOG="$WS/sw-hook.log"; : > "$SW_HOOK_LOG"
install_pre_commit "$SWCORPUS" <<STUB
#!/usr/bin/env bash
printf 'ran\n' >> "$SW_HOOK_LOG"
exit 0
STUB
printf '# dirty\n' > "$SWCORPUS/dirty.md"
: > "$PULLLOG"
out=$( PATH="$PULLBIN:$PATH" bash "$SCRIPT" --name sw --corpus-root "$SWCORPUS" --backend claude-cli \
  --maps-dir "$SWMAPS" --title SW --slug sw-map 2>&1 ); rc=$?
if [ "$rc" -eq 0 ] && grep -q "single-writer corpus was dirty" <<< "$out" \
   && grep -q "fast-forwarded" <<< "$out" && grep -qx commit "$PULLLOG" \
   && grep -qx fetch "$PULLLOG" && grep -qx merge "$PULLLOG" \
   && [ -s "$SW_HOOK_LOG" ] \
   && git -C "$SWCORPUS" ls-files --error-unmatch dirty.md >/dev/null 2>&1; then
  pass "T42a dirty .single-writer corpus auto-committed through hooks and freshness path fast-forwarded"
else
  fail "T42a single-writer pull path failed (rc=$rc): $out calls=$(cat "$PULLLOG") status=$(git -C "$SWCORPUS" status --porcelain)"
fi

NSWCORPUS="$WS/nswcorpus"; NSWMaps="$WS/nswmaps"; mkdir -p "$NSWMaps"
git_corpus "$NSWCORPUS"
printf '# dirty ordinary repo\n' > "$NSWCORPUS/dirty.md"
: > "$PULLLOG"
out=$( PATH="$PULLBIN:$PATH" bash "$SCRIPT" --name nsw --corpus-root "$NSWCORPUS" --backend claude-cli \
  --maps-dir "$NSWMaps" --title NSW --slug nsw-map 2>&1 ); rc=$?
if [ "$rc" -eq 0 ] && grep -q "not a clean git toplevel" <<< "$out" \
   && ! grep -qx add "$PULLLOG" && ! grep -qx commit "$PULLLOG" \
   && ! grep -qx fetch "$PULLLOG" && [ -f "$NSWCORPUS/dirty.md" ]; then
  pass "T42b dirty corpus without .single-writer still skips pull and preserves work"
else
  fail "T42b ordinary dirty corpus behavior changed (rc=$rc): $out calls=$(cat "$PULLLOG")"
fi

PSTCORPUS="$WS/pstcorpus"; PSTMAPS="$WS/pstmaps"; mkdir -p "$PSTMAPS"
git_corpus "$PSTCORPUS"
printf 'single writer\n' > "$PSTCORPUS/.single-writer"
git -C "$PSTCORPUS" add .single-writer >/dev/null 2>&1
git -C "$PSTCORPUS" -c core.hooksPath=/dev/null commit -qm marker >/dev/null 2>&1
printf '# staged\n' > "$PSTCORPUS/staged.md"
git -C "$PSTCORPUS" add staged.md >/dev/null 2>&1
printf '# dirty separate\n' > "$PSTCORPUS/dirty.md"
: > "$PULLLOG"
out=$( PATH="$PULLBIN:$PATH" bash "$SCRIPT" --name pst --corpus-root "$PSTCORPUS" --backend claude-cli \
  --maps-dir "$PSTMAPS" --title PST --slug pst-map 2>&1 ); rc=$?
if [ "$rc" -eq 0 ] && grep -q "index already has staged work" <<< "$out" \
   && ! grep -qx commit "$PULLLOG" && ! grep -qx fetch "$PULLLOG" \
   && git -C "$PSTCORPUS" diff --cached --name-only | grep -qx staged.md \
   && ! git -C "$PSTCORPUS" diff --cached --name-only | grep -qx dirty.md; then
  pass "T42c pre-staged single-writer index is preserved; auto-commit and pull are skipped"
else
  fail "T42c pre-staged work was mixed into auto-commit or pull path (rc=$rc): $out calls=$(cat "$PULLLOG")"
fi

CFCORPUS="$WS/cfcorpus"; CFMAPS="$WS/cfmaps"; mkdir -p "$CFMAPS"
git_corpus "$CFCORPUS"
printf 'single writer\n' > "$CFCORPUS/.single-writer"
git -C "$CFCORPUS" add .single-writer >/dev/null 2>&1
git -C "$CFCORPUS" -c core.hooksPath=/dev/null commit -qm marker >/dev/null 2>&1
printf '# commit failure\n' > "$CFCORPUS/dirty.md"
: > "$PULLLOG"
out=$( T42_COMMIT_FAIL=1 PATH="$PULLBIN:$PATH" bash "$SCRIPT" --name cf --corpus-root "$CFCORPUS" --backend claude-cli \
  --maps-dir "$CFMAPS" --title CF --slug cf-map 2>&1 ); rc=$?
if [ "$rc" -eq 0 ] && grep -q "restored the clean index" <<< "$out" \
   && grep -qx commit "$PULLLOG" && grep -qx reset "$PULLLOG" \
   && git -C "$CFCORPUS" diff --cached --quiet; then
  pass "T42d failed pre-pull commit restores the index before skipping freshness pull"
else
  fail "T42d failed commit left staging residue (rc=$rc): $out calls=$(cat "$PULLLOG") status=$(git -C "$CFCORPUS" status --porcelain)"
fi

HKCORPUS="$WS/hkcorpus"; HKMAPS="$WS/hkmaps"; mkdir -p "$HKMAPS"
git_corpus "$HKCORPUS"
printf 'single writer\n' > "$HKCORPUS/.single-writer"
git -C "$HKCORPUS" add .single-writer >/dev/null 2>&1
git -C "$HKCORPUS" -c core.hooksPath=/dev/null commit -qm marker >/dev/null 2>&1
install_pre_commit "$HKCORPUS" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB
printf '# rejected secret stand-in\n' > "$HKCORPUS/dirty.md"
hk_head_before=$(git -C "$HKCORPUS" rev-parse HEAD)
: > "$PULLLOG"
out=$( PATH="$PULLBIN:$PATH" bash "$SCRIPT" --name hk --corpus-root "$HKCORPUS" --backend claude-cli \
  --maps-dir "$HKMAPS" --title HK --slug hk-map 2>&1 ); rc=$?
hk_head_after=$(git -C "$HKCORPUS" rev-parse HEAD)
if [ "$rc" -eq 0 ] && [ "$hk_head_after" = "$hk_head_before" ] \
   && grep -q "restored the clean index" <<< "$out" \
   && grep -qx commit "$PULLLOG" && grep -qx reset "$PULLLOG" \
   && ! grep -qx fetch "$PULLLOG" && git -C "$HKCORPUS" diff --cached --quiet; then
  pass "T42e rejecting vault pre-commit hook blocks auto-commit, restores index, and skips pull"
else
  fail "T42e auto-commit bypassed or mishandled the rejecting hook (rc=$rc head=$hk_head_before->$hk_head_after): $out calls=$(cat "$PULLLOG") status=$(git -C "$HKCORPUS" status --porcelain)"
fi

BRCORPUS="$WS/brcorpus"; BRMAPS="$WS/brmaps"; mkdir -p "$BRMAPS"
git_corpus "$BRCORPUS"
printf 'single writer\n' > "$BRCORPUS/.single-writer"
git -C "$BRCORPUS" add .single-writer >/dev/null 2>&1
git -C "$BRCORPUS" -c core.hooksPath=/dev/null commit -qm marker >/dev/null 2>&1
git -C "$BRCORPUS" checkout -qb pr-lane-work >/dev/null 2>&1
printf 'wip\n' > "$BRCORPUS/dirty.md"
br_head_before=$(git -C "$BRCORPUS" rev-parse HEAD)
: > "$PULLLOG"
out=$( PATH="$PULLBIN:$PATH" bash "$SCRIPT" --name br --corpus-root "$BRCORPUS" --backend claude-cli \
  --maps-dir "$BRMAPS" --title BR --slug br-map 2>&1 ); rc=$?
br_head_after=$(git -C "$BRCORPUS" rev-parse HEAD)
if [ "$rc" -eq 0 ] && [ "$br_head_after" = "$br_head_before" ] \
   && grep -q "not its default" <<< "$out" \
   && ! grep -qx commit "$PULLLOG"; then
  pass "T42f feature-branch single-writer corpus is not swept"
else
  fail "T42f sweep ran off the default branch (rc=$rc head=$br_head_before->$br_head_after): $out calls=$(cat "$PULLLOG")"
fi

NTCORPUS="$WS/ntcorpus"; NTMAPS="$WS/ntmaps"; mkdir -p "$NTMAPS"
git_corpus "$NTCORPUS"
printf 'single writer\n' > "$NTCORPUS/.single-writer"
git -C "$NTCORPUS" add .single-writer >/dev/null 2>&1
git -C "$NTCORPUS" -c core.hooksPath=/dev/null commit -qm marker >/dev/null 2>&1
printf 'dirty\n' > "$NTCORPUS/dirty.md"
nt_head_before=$(git -C "$NTCORPUS" rev-parse HEAD)
NOBIN="$WS/nobin"; mkdir -p "$NOBIN"
printf '#!/usr/bin/env bash\nexit 1\n' > "$NOBIN/timeout"
printf '#!/usr/bin/env bash\nexit 1\n' > "$NOBIN/gtimeout"
chmod +x "$NOBIN/timeout" "$NOBIN/gtimeout"
: > "$PULLLOG"
out=$( PATH="$NOBIN:$PULLBIN:$PATH" bash "$SCRIPT" --name nt --corpus-root "$NTCORPUS" --backend claude-cli \
  --maps-dir "$NTMAPS" --title NT --slug nt-map 2>&1 ); rc=$?
nt_head_after=$(git -C "$NTCORPUS" rev-parse HEAD)
if [ "$rc" -eq 0 ] && [ "$nt_head_after" = "$nt_head_before" ] \
   && grep -q "no 'timeout'/'gtimeout'" <<< "$out" \
   && ! grep -qx commit "$PULLLOG" && ! grep -qx fetch "$PULLLOG"; then
  pass "T42g missing-timeout gate skips the single-writer sweep and prints the no-timeout message"
else
  fail "T42g missing-timeout gate should skip sweep + print message (rc=$rc head=$nt_head_before->$nt_head_after): $out calls=$(cat "$PULLLOG")"
fi

NT2CORPUS="$WS/nt2corpus"; NT2MAPS="$WS/nt2maps"; mkdir -p "$NT2CORPUS/notes" "$NT2MAPS"
printf '# n\ncontent\n' > "$NT2CORPUS/notes/a.md"
out=$( PATH="$NOBIN:$PATH" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_CACHE="$WS/no-bank-cache.json" \
  bash "$SCRIPT" --name nt2 --corpus-root "$NT2CORPUS" --backend claude-cli \
  --maps-dir "$NT2MAPS" --title NT2 --slug nt2-map 2>&1 ); rc=$?
if [ "$rc" -eq 0 ] && grep -q "run deadline DISABLED" <<< "$out" \
   && grep -q "brew install coreutils" <<< "$out" && grep -q "gtimeout" <<< "$out"; then
  pass "T42g2 no-timeout run-deadline message names the coreutils/gtimeout remedy"
else
  fail "T42g2 DISABLED message should name 'brew install coreutils' + gtimeout (rc=$rc): $out"
fi

NHCORPUS="$WS/nhcorpus"; NHMAPS="$WS/nhmaps"; mkdir -p "$NHMAPS"
git_corpus "$NHCORPUS"
printf 'single writer\n' > "$NHCORPUS/.single-writer"
git -C "$NHCORPUS" add .single-writer >/dev/null 2>&1
git -C "$NHCORPUS" -c core.hooksPath=/dev/null commit -qm marker >/dev/null 2>&1
mv "$NHCORPUS/.git/hooks" "$NHCORPUS/.git/hooks-absent" 2>/dev/null
NH_HOOK_LOG="$WS/nh-hook.log"; : > "$NH_HOOK_LOG"
install_pre_commit "$NHCORPUS" <<STUB
#!/usr/bin/env bash
printf 'ran\n' >> "$NH_HOOK_LOG"
exit 0
STUB
printf '# dirty\n' > "$NHCORPUS/dirty.md"
: > "$PULLLOG"
out=$( PATH="$PULLBIN:$PATH" bash "$SCRIPT" --name nh --corpus-root "$NHCORPUS" --backend claude-cli \
  --maps-dir "$NHMAPS" --title NH --slug nh-map 2>&1 ); rc=$?
if [ "$rc" -eq 0 ] && [ -s "$NH_HOOK_LOG" ] \
   && git -C "$NHCORPUS" ls-files --error-unmatch dirty.md >/dev/null 2>&1; then
  pass "T42h fixture hook is installed even when git init left no .git/hooks"
else
  fail "T42h missing .git/hooks silently skipped the fixture hook (rc=$rc hooklog-bytes=$(wc -c < "$NH_HOOK_LOG")): $out calls=$(cat "$PULLLOG")"
fi

SALCORPUS="$WS/salcorpus"; SALMAPS="$WS/salmaps"; mkdir -p "$SALCORPUS" "$SALMAPS"
printf 'phi note\n' > "$SALCORPUS/note.md"
: > "$SALCORPUS/.salus"
SALHOME="$WS/salhome"; mkdir -p "$SALHOME"; pub_home "$SALHOME"
SALBIN="$WS/salbin"; mkdir -p "$SALBIN"; SALLOG="$WS/sal-calls.log"; : > "$SALLOG"
cat > "$SALBIN/graphify" <<STUB
#!/usr/bin/env bash
echo "\$@" >> "$SALLOG"
exit 0
STUB
chmod +x "$SALBIN/graphify"
out=$( HOME="$SALHOME" GRAPHIFY_MAP_BIN="$SALBIN/graphify" bash "$SCRIPT" \
  --name sal --corpus-root "$SALCORPUS" --backend claude \
  --maps-dir "$SALMAPS" --title SAL --slug sal-map 2>&1 ); rc=$?
if [ "$rc" -eq 2 ] && grep -q "SALUS by path" <<< "$out" && [ ! -s "$SALLOG" ]; then
  pass "T43 salus-by-path corpus refused before any egress despite asserted class"
else
  fail "T43 salus path guard failed (rc=$rc): $out calls=$(cat "$SALLOG")"
fi

PHICORPUS="$WS/phicorpus"; PHIMAPS="$WS/phimaps"; mkdir -p "$PHICORPUS" "$PHIMAPS"
printf 'phi note\n' > "$PHICORPUS/note.md"
PHIHOME="$WS/phihome"; mkdir -p "$PHIHOME/.config/claude-glm"; pub_home "$PHIHOME"
phi_canon="$(cd "$PHICORPUS" && pwd -P)"
printf '%s\n' "${phi_canon%/*}\\${phi_canon##*/}" > "$PHIHOME/.config/claude-glm/phi-roots"
PHIBIN="$WS/phibin"; mkdir -p "$PHIBIN"; PHILOG="$WS/phi-calls.log"; : > "$PHILOG"
cat > "$PHIBIN/graphify" <<STUB
#!/usr/bin/env bash
echo "\$@" >> "$PHILOG"
exit 0
STUB
chmod +x "$PHIBIN/graphify"
out=$( HOME="$PHIHOME" GRAPHIFY_MAP_BIN="$PHIBIN/graphify" bash "$SCRIPT" \
  --name phi --corpus-root "$PHICORPUS" --backend claude \
  --maps-dir "$PHIMAPS" --title PHI --slug phi-map 2>&1 ); rc=$?
if [ "$rc" -eq 2 ] && grep -q "SALUS by path" <<< "$out" && [ ! -s "$PHILOG" ]; then
  pass "T43b phi-roots prefix-match (with backslash normalization) classifies a corpus SALUS before any egress"
else
  fail "T43b phi-roots path guard failed (rc=$rc): $out calls=$(cat "$PHILOG")"
fi

SALANCESTOR="$WS/sal-ancestor"; SALNEST="$SALANCESTOR/nested/corpus"; SALNESTMAPS="$WS/sal-nested-maps"
mkdir -p "$SALNEST" "$SALNESTMAPS"
printf 'phi note\n' > "$SALNEST/note.md"
: > "$SALANCESTOR/.salus"
: > "$SALLOG"
out=$( HOME="$SALHOME" GRAPHIFY_MAP_BIN="$SALBIN/graphify" bash "$SCRIPT" \
  --name sal-nested --corpus-root "$SALNEST" --backend claude \
  --maps-dir "$SALNESTMAPS" --title SAL --slug sal-nested-map 2>&1 ); rc=$?
if [ "$rc" -eq 2 ] && grep -q "SALUS by path" <<< "$out" && [ ! -s "$SALLOG" ]; then
  pass "T43c corpus nested below a .salus-marked ancestor is refused before graphify"
else
  fail "T43c ancestor .salus guard failed (rc=$rc): $out calls=$(cat "$SALLOG")"
fi

CLEANCORPUS="$WS/clean-corpus"; CLEANMAPS="$WS/clean-maps"; mkdir -p "$CLEANCORPUS" "$CLEANMAPS"
printf 'ordinary note\n' > "$CLEANCORPUS/note.md"
out=$( HOME="$SALHOME" GRAPHIFY_MAP_BIN="$BIN/graphify" bash "$SCRIPT" \
  --name clean --corpus-root "$CLEANCORPUS" --backend claude \
  --maps-dir "$CLEANMAPS" --title Clean --slug clean-map 2>&1 ); rc=$?
[ "$rc" -eq 0 ] \
  && pass "T43d corpus with no salus signal still proceeds" \
  || fail "T43d clean corpus was falsely classified as salus (rc=$rc): $out"

LEFTCORPUS="$WS/left-corpus"; LEFTMAPS="$WS/left-maps"; LEFTBIN="$WS/left-bin"; LEFTLOG="$WS/left-files.log"
mkdir -p "$LEFTCORPUS/inner" "$LEFTMAPS" "$LEFTBIN"
printf 'ordinary note\n' > "$LEFTCORPUS/note.md"; printf 'other note\n' > "$LEFTCORPUS/inner/other.md"; : > "$LEFTCORPUS/inner/.salus"
cat > "$LEFTBIN/graphify" <<STUB
#!/usr/bin/env bash
for a in "\$@"; do [ ! -d "\$a" ] || (cd "\$a" && find . -name note.md -o -name other.md) >> "$LEFTLOG"; done
exec "$BIN/graphify" "\$@"
STUB
chmod +x "$LEFTBIN/graphify"
out=$( HOME="$SALHOME" GRAPHIFY_MAP_BIN="$LEFTBIN/graphify" bash "$SCRIPT" \
  --name left --corpus-root "$LEFTCORPUS" --backend claude \
  --maps-dir "$LEFTMAPS" --title Left --slug left-map 2>&1 ); rc=$?
if [ "$rc" -eq 0 ] && [ "$(sort -u "$LEFTLOG")" = ./note.md ] && grep -q 'left out 1 file(s)' <<< "$out"; then
  pass "14275 a marked folder below the corpus is not copied, and one line says so"
else
  fail "14275 (rc=$rc): $out files=$(sort -u "$LEFTLOG" 2>&1)"
fi

UNREADABLEHOME="$WS/unreadable-phi-home"; mkdir -p "$UNREADABLEHOME/.config/claude-glm/phi-roots"; pub_home "$UNREADABLEHOME"
UNREADABLECALLS="$WS/unreadable-phi-calls.log"; : > "$UNREADABLECALLS"
out=$( HOME="$UNREADABLEHOME" GRAPHIFY_CALL_LOG="$UNREADABLECALLS" \
  GRAPHIFY_MAP_BIN="$BIN/graphify" bash "$SCRIPT" \
  --name unreadable-phi --corpus-root "$CLEANCORPUS" --backend claude \
  --maps-dir "$CLEANMAPS" --title Clean --slug unreadable-phi-map 2>&1 ); rc=$?
if [ "$rc" -eq 2 ] && grep -q "PHI root list.*not readable" <<< "$out" \
   && [ ! -s "$UNREADABLECALLS" ]; then
  pass "T43e existing unreadable phi-roots policy fails closed before graphify"
else
  fail "T43e unreadable phi-roots policy should fail rc=2 before graphify (rc=$rc): $out calls=$(cat "$UNREADABLECALLS")"
fi

CRLFHOME="$WS/crlf-phi-home"; mkdir -p "$CRLFHOME/.config/claude-glm"; pub_home "$CRLFHOME"
CRLFPARENT="$WS/crlf-phi"; CRLFCORPUS="$CRLFPARENT/corpus"; CRLFMAPS="$WS/crlf-phi-maps"
mkdir -p "$CRLFCORPUS" "$CRLFMAPS"; printf 'phi note\n' > "$CRLFCORPUS/note.md"
crlf_canon="$(cd "$CRLFPARENT" && pwd -P)"
printf '# managed roots\r\n\r\n%s\r\n' "$crlf_canon" > "$CRLFHOME/.config/claude-glm/phi-roots"
CRLFBIN="$WS/crlf-phi-bin"; mkdir -p "$CRLFBIN"; CRLFLOG="$WS/crlf-phi-calls.log"; : > "$CRLFLOG"
cat > "$CRLFBIN/graphify" <<STUB
#!/usr/bin/env bash
echo "\$@" >> "$CRLFLOG"
exit 0
STUB
chmod +x "$CRLFBIN/graphify"
out=$( HOME="$CRLFHOME" GRAPHIFY_MAP_BIN="$CRLFBIN/graphify" bash "$SCRIPT" \
  --name crlf-phi --corpus-root "$CRLFCORPUS" --backend claude \
  --maps-dir "$CRLFMAPS" --title PHI --slug crlf-phi-map 2>&1 ); rc=$?
if [ "$rc" -eq 2 ] && grep -q "SALUS by path" <<< "$out" && [ ! -s "$CRLFLOG" ]; then
  pass "T43f phi-roots saved with CRLF endings (ancestor entry + trailing \\r) classifies a corpus SALUS before any egress"
else
  fail "T43f CRLF phi-roots guard failed (rc=$rc): $out calls=$(cat "$CRLFLOG")"
fi

SPCHOME="$WS/space-phi-home"; mkdir -p "$SPCHOME/.config/claude-glm"; pub_home "$SPCHOME"
SPCPARENT="$WS/space-phi"; SPCCORPUS="$SPCPARENT/corpus"; SPCMAPS="$WS/space-phi-maps"
mkdir -p "$SPCCORPUS" "$SPCMAPS"; printf 'phi note\n' > "$SPCCORPUS/note.md"
spc_canon="$(cd "$SPCPARENT" && pwd -P)"
printf '   %s   \n' "$spc_canon" > "$SPCHOME/.config/claude-glm/phi-roots"
SPCBIN="$WS/space-phi-bin"; mkdir -p "$SPCBIN"; SPCLOG="$WS/space-phi-calls.log"; : > "$SPCLOG"
cat > "$SPCBIN/graphify" <<STUB
#!/usr/bin/env bash
echo "\$@" >> "$SPCLOG"
exit 0
STUB
chmod +x "$SPCBIN/graphify"
out=$( HOME="$SPCHOME" GRAPHIFY_MAP_BIN="$SPCBIN/graphify" bash "$SCRIPT" \
  --name space-phi --corpus-root "$SPCCORPUS" --backend claude \
  --maps-dir "$SPCMAPS" --title PHI --slug space-phi-map 2>&1 ); rc=$?
if [ "$rc" -eq 2 ] && grep -q "SALUS by path" <<< "$out" && [ ! -s "$SPCLOG" ]; then
  pass "T43g phi-roots entry with leading/trailing spaces classifies a corpus SALUS before any egress"
else
  fail "T43g space-padded phi-roots guard failed (rc=$rc): $out calls=$(cat "$SPCLOG")"
fi

BLANKHOME="$WS/blank-phi-home"; mkdir -p "$BLANKHOME/.config/claude-glm"; pub_home "$BLANKHOME"
printf '\r\n   \r\n\t\n' > "$BLANKHOME/.config/claude-glm/phi-roots"
BLANKCORPUS="$WS/blank-phi-corpus"; BLANKMAPS="$WS/blank-phi-maps"
mkdir -p "$BLANKCORPUS" "$BLANKMAPS"; printf 'ordinary note\n' > "$BLANKCORPUS/note.md"
out=$( HOME="$BLANKHOME" GRAPHIFY_MAP_BIN="$BIN/graphify" bash "$SCRIPT" \
  --name blank-phi --corpus-root "$BLANKCORPUS" --backend claude \
  --maps-dir "$BLANKMAPS" --title Blank --slug blank-phi-map 2>&1 ); rc=$?
[ "$rc" -eq 0 ] \
  && pass "T43h whitespace-only phi-roots lines are skipped, not treated as a match-everything prefix" \
  || fail "T43h blank phi-roots lines must not classify an unrelated corpus SALUS (rc=$rc): $out"

UNKNOWNCORPUS="$WS/unknown-corpus"; UNKNOWNMAPS="$WS/unknown-maps"
mkdir -p "$UNKNOWNCORPUS" "$UNKNOWNMAPS"
printf 'ordinary note\n' > "$UNKNOWNCORPUS/note.md"
UNKNOWNCALLS="$WS/unknown-calls.log"; : > "$UNKNOWNCALLS"
out=$( HOME="$SALHOME" GRAPHIFY_CALL_LOG="$UNKNOWNCALLS" GRAPHIFY_MAP_BIN="$BIN/graphify" bash "$SCRIPT" \
  --name unknown --corpus-root "$UNKNOWNCORPUS" --backend unmapped-test \
  --maps-dir "$UNKNOWNMAPS" --title Unknown --slug unknown-map 2>&1 ); rc=$?
if [ "$rc" -eq 2 ] && grep -qF 'DENY luna-personal x unmapped-test x extraction' <<< "$out" \
   && [ ! -s "$UNKNOWNCALLS" ]; then
  pass "T44a unknown backend extraction fails closed before graphify and names the backend"
else
  fail "T44a unknown backend should fail rc=2 before graphify and name itself (rc=$rc): $out calls=$(cat "$UNKNOWNCALLS")"
fi

UNKNOWNNOUPDATE="$WS/unknown-no-update"; UNKNOWNNOUPDATEMAPS="$WS/unknown-no-update-maps"
mkdir -p "$UNKNOWNNOUPDATE/graphify-out" "$UNKNOWNNOUPDATEMAPS"
printf '%s\n' "$REPORT_FIXTURE" > "$UNKNOWNNOUPDATE/graphify-out/GRAPH_REPORT.md"
out=$( HOME="$SALHOME" GRAPHIFY_MAP_BIN="$BIN/graphify" bash "$SCRIPT" \
  --name unknown-no-update --corpus-root "$UNKNOWNNOUPDATE" --backend unmapped-test \
  --maps-dir "$UNKNOWNNOUPDATEMAPS" --title Unknown --slug unknown-no-update-map --no-update 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && [ -f "$UNKNOWNNOUPDATEMAPS/unknown-no-update-map.md" ] \
  && pass "T44b unknown backend is unaffected on --no-update publish-only path" \
  || fail "T44b unknown backend --no-update should publish normally (rc=$rc): $out"

OLCORPUS="$WS/ollama-corpus"; mkdir -p "$OLCORPUS"; printf 'ordinary note\n' > "$OLCORPUS/note.md"
OLHOME="$WS/ollama-home"; mkdir -p "$OLHOME/.himmel"
printf '{"graphify":{"salus_ollama_cloud_ok":true,"semantic_api_ok":true}}\n' > "$OLHOME/.himmel/config.json"
_ol_run() {
  local tag="$1"; shift
  mkdir -p "$WS/ol-$tag-maps"; : > "$WS/ol-$tag.calls"; : > "$WS/ol-$tag.ledger"
  out=$( env HOME="$OLHOME" GRAPHIFY_LEDGER="$WS/ol-$tag.ledger" GRAPHIFY_CALL_LOG="$WS/ol-$tag.calls" \
    GRAPHIFY_MAP_BIN="$BIN/graphify" "$@" bash "$SCRIPT" \
    --name "ol-$tag" --corpus-root "${OL_ROOT:-$OLCORPUS}" --corpus-class "${OL_CLASS:-luna-personal}" --backend ollama \
    --maps-dir "$WS/ol-$tag-maps" --title Ollama --slug "ol-$tag-map" 2>&1 ); rc=$?
}
_ol_run local OLLAMA_MODEL=qwen3.6:27b
if [ "$rc" -eq 0 ] && [ -s "$WS/ol-local.calls" ] && grep -qF '"provider":"local-ollama"' "$WS/ol-local.ledger"; then
  pass "T44c local ollama (default loopback endpoint, plain model) passes the scheduled preflight as local-ollama"
else
  fail "T44c local ollama should run as local-ollama (rc=$rc): $out ledger=$(cat "$WS/ol-local.ledger")"
fi
_ol_run lan OLLAMA_HOST=http://192.0.2.5:11434
if [ "$rc" -eq 2 ] && grep -qF 'egress preflight refused' <<< "$out" && [ ! -s "$WS/ol-lan.calls" ]; then
  pass "T44d remote OLLAMA_HOST fails closed before graphify"
else
  fail "T44d remote OLLAMA_HOST must be refused rc=2 before graphify (rc=$rc): $out calls=$(cat "$WS/ol-lan.calls")"
fi
_ol_run base OLLAMA_BASE_URL=http://198.51.100.7:11434/v1 OLLAMA_HOST=127.0.0.1
if [ "$rc" -eq 2 ] && grep -qF 'egress preflight refused' <<< "$out" && [ ! -s "$WS/ol-base.calls" ]; then
  pass "T44e remote OLLAMA_BASE_URL is not local even with a loopback OLLAMA_HOST"
else
  fail "T44e remote OLLAMA_BASE_URL must be refused rc=2 (rc=$rc): $out calls=$(cat "$WS/ol-base.calls")"
fi
if [ "$(grep -c -- '--max-concurrency 1\( \|$\)' "$WS/ol-local.calls")" -ge 2 ] \
   && ! grep -q -- '--max-concurrency 6' "$WS/ol-local.calls"; then
  pass "T44c2 local ollama defaults both graphify calls to --max-concurrency 1"
else
  fail "T44c2 local ollama should default to --max-concurrency 1: $(cat "$WS/ol-local.calls")"
fi
_ol_run localknob OLLAMA_MODEL=qwen3.6:27b GRAPHIFY_MAX_CONCURRENCY=2
if grep -q -- '--max-concurrency 2' "$WS/ol-localknob.calls" && ! grep -q -- '--max-concurrency 1' "$WS/ol-localknob.calls"; then
  pass "T44c3 an explicit GRAPHIFY_MAX_CONCURRENCY still wins on the local ollama path"
else
  fail "T44c3 explicit knob should win: $(cat "$WS/ol-localknob.calls")"
fi
_ol_run cloud OLLAMA_MODEL=qwen3-coder:480b-cloud
if [ "$rc" -eq 0 ] && grep -qF '"provider":"ollama-cloud"' "$WS/ol-cloud.ledger" \
   && ! grep -qF '"provider":"local-ollama"' "$WS/ol-cloud.ledger"; then
  pass "T44f a -cloud model is classified ollama-cloud (not local-ollama) on the scheduled path"
else
  fail "T44f -cloud model must ledger as ollama-cloud (rc=$rc): $out ledger=$(cat "$WS/ol-cloud.ledger")"
fi
if grep -q -- '--max-concurrency 6' "$WS/ol-cloud.calls"; then
  pass "T44f2 ollama-cloud keeps the default --max-concurrency 6"
else
  fail "T44f2 ollama-cloud should keep concurrency 6: $(cat "$WS/ol-cloud.calls")"
fi
OL_ROOT="$SALCORPUS" _ol_run salus OLLAMA_MODEL=qwen3.6:27b
if [ "$rc" -eq 2 ] && grep -q "SALUS by path" <<< "$out" && [ ! -s "$WS/ol-salus.calls" ]; then
  pass "T44g salus corpus refused for --backend ollama on the scheduled path (opt-in file present)"
else
  fail "T44g salus x ollama must stay refused on the scheduled path (rc=$rc): $out"
fi
OL_CLASS=salus _ol_run salclass OLLAMA_MODEL=qwen3-coder:480b-cloud HOME="$SALHOME"
if [ "$rc" -eq 2 ] && grep -qF 'salus_ollama_cloud_ok' <<< "$out" && [ ! -s "$WS/ol-salclass.calls" ]; then
  pass "T44h asserted --corpus-class salus x ollama-cloud without the persisted opt-in is refused before graphify"
else
  fail "T44h salus x ollama-cloud without opt-in must be refused rc=2 (rc=$rc): $out"
fi

ARTHOME="$WS/artifact-home"; ARTCORPUS="$WS/artifact-corpus"; ARTMAPS="$WS/artifact-maps"
ARTBIN="$WS/artifact-bin"; ARTLOG="$WS/graphify-chunk.log"
mkdir -p "$ARTHOME/.claude" "$ARTCORPUS" "$ARTMAPS" "$ARTBIN"; pub_home "$ARTHOME"
printf 'artifact-subscription-auth\n' > "$ARTHOME/.claude/.credentials.json"
cat > "$ARTHOME/.claude/settings.json" <<'JSON'
{
  "hooks": {
    "SessionEnd": [{"hooks": [{"type": "command", "command": "simulated-cancelled-hook"}]}]
  },
  "enabledPlugins": {"himmel-ops@himmel": true}
}
JSON
printf '# one file\nartifact fixture\n' > "$ARTCORPUS/only.md"
cat > "$ARTBIN/claude" <<'STUB'
#!/usr/bin/env bash
printf 'config=%s\n' "$CLAUDE_CONFIG_DIR"
node - "$CLAUDE_CONFIG_DIR" <<'NODE'
const fs = require('fs');
const dir = process.argv[2];
let settings = {};
try { settings = JSON.parse(fs.readFileSync(dir + '/settings.json', 'utf8')); } catch (_) {}
console.log('auth=' + (fs.existsSync(dir + '/.credentials.json') ? 'present' : 'missing'));
console.log('disableAllHooks=' + String(settings.disableAllHooks));
const floor = ['handover@himmel', 'himmel-ops@himmel', 'qmd@himmel'];
const plugins = settings.enabledPlugins || {};
const floorOnly = floor.every((id) => plugins[id] === true)
  && Object.entries(plugins).every(([id, enabled]) => floor.includes(id) ? enabled === true : enabled === false);
console.log('plugins=' + (floorOnly ? 'bare-floor' : 'unexpected'));
if (settings.disableAllHooks !== true || Object.hasOwn(settings, 'hooks')) {
  console.log('SessionEnd hook simulated-cancelled-hook exited 1: cancelled');
}
NODE
STUB
chmod +x "$ARTBIN/claude"
cat > "$ARTBIN/graphify" <<STUB
#!/usr/bin/env bash
target=""
if [ "\$1" = "cluster-only" ]; then
  target="\$2"
else
  target="\$1"
  # hermetic PATH stub proves the graphify child config without an API call
  claude -p fixture > "$ARTLOG" 2>&1 || exit \$?
fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$ARTBIN/graphify"
out=$( HOME="$ARTHOME" PATH="$ARTBIN:$PATH" GRAPHIFY_MAP_BIN="$ARTBIN/graphify" \
  GRAPHIFY_CLAUDE_CONFIG_DIR="$ARTHOME/.claude-graphify" CADENCE_USAGE_SKIP_REFRESH=1 \
  CADENCE_USAGE_CACHE="$WS/no-bank-cache.json" GRAPHIFY_RUN_DEADLINE_SECONDS=0 \
  bash "$SCRIPT" --name artifact --corpus-root "$ARTCORPUS" --backend claude-cli \
  --maps-dir "$ARTMAPS" --title Artifact --slug artifact-map 2>&1 ); rc=$?
if [ "$rc" -eq 0 ] && [ -f "$ARTLOG" ] \
   && grep -q "config=$ARTHOME/.claude-graphify" "$ARTLOG" \
   && grep -q '^auth=present$' "$ARTLOG" \
   && grep -q '^disableAllHooks=true$' "$ARTLOG" \
   && grep -q '^plugins=bare-floor$' "$ARTLOG" \
   && ! grep -q 'SessionEnd' "$ARTLOG"; then
  pass "T45 graphify chunk artifact has native auth + bare plugins and zero SessionEnd hook lines"
else
  fail "T45 hook-free chunk artifact failed (rc=$rc): $out chunk-log=$(cat "$ARTLOG" 2>/dev/null)"
fi

if grep -nE '\$\{[A-Za-z_][A-Za-z0-9_]*(,,|\^\^)' "$SCRIPT" | grep -vE '^[0-9]+:[[:space:]]*#' | grep -q .; then
  fail "T37 refresh-graph-map.sh uses a Bash 4+-only \${var,,}/\${var^^} case-conversion expansion (breaks on Bash 3.2 / macOS system bash)"
else
  pass "T37 refresh-graph-map.sh contains no Bash 4+-only \${var,,}/\${var^^} case-conversion expansions"
fi


GOBIN="$WS/go-bin"; mkdir -p "$GOBIN"
cat > "$GOBIN/graphify" <<STUB
#!/usr/bin/env bash
[ -n "\$GRAPHIFY_CALL_LOG" ] && printf '%s\n' "\$*" >> "\$GRAPHIFY_CALL_LOG"
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
# Model graphify/paths.py: out dir name comes from GRAPHIFY_OUT, joined under
# the target (a relative name; absolute is not exercised -- the script refuses
# it before graphify is ever called).
out="\$target/\${GRAPHIFY_OUT:-graphify-out}"
mkdir -p "\$out"
printf '{"nodes":[],"links":[]}' > "\$out/graph.json"
cat > "\$out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
chmod +x "$GOBIN/graphify"

GOCORPUS="$WS/gout-corpus"; GOMAPS="$WS/gout-maps"; mkdir -p "$GOCORPUS" "$GOMAPS"
printf '# note\ngraphify-out fixture\n' > "$GOCORPUS/note.md"
GOCALLS="$WS/gout-calls.log"; : > "$GOCALLS"
out=$( GRAPHIFY_OUT="$WS/somewhere-absolute" GRAPHIFY_CALL_LOG="$GOCALLS" \
  GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name gout-abs --corpus-root "$GOCORPUS" --backend claude-cli \
  --maps-dir "$GOMAPS" --title GOut --slug gout-abs-map 2>&1 ); rc=$?
if [ "$rc" -eq 2 ] && grep -q "GRAPHIFY_OUT is an absolute path" <<< "$out" && [ ! -s "$GOCALLS" ]; then
  pass "T46a absolute GRAPHIFY_OUT is refused (rc=2) before graphify is called"
else
  fail "T46a absolute GRAPHIFY_OUT should fail rc=2 before graphify (rc=$rc): $out calls=$(cat "$GOCALLS")"
fi

GOCORPUS2="$WS/gout-corpus2"; GOMAPS2="$WS/gout-maps2"; mkdir -p "$GOCORPUS2" "$GOMAPS2"
printf '# note\ngraphify-out fixture two\n' > "$GOCORPUS2/note.md"
out=$( GRAPHIFY_OUT="graphify-out-alt" GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name gout-rel --corpus-root "$GOCORPUS2" --backend claude-cli \
  --maps-dir "$GOMAPS2" --title GOut --slug gout-rel-map 2>&1 ); rc=$?
if [ "$rc" -eq 0 ] && [ -f "$GOCORPUS2/graphify-out-alt/graph.json" ] \
   && [ ! -e "$GOCORPUS2/graphify-out" ]; then
  pass "T46b [upstream canary] our promote lands under the configured out-dir name and never creates the default"
else
  fail "T46b relative GRAPHIFY_OUT (rc=$rc) alt=$( [ -f "$GOCORPUS2/graphify-out-alt/graph.json" ] && echo yes || echo no ) default-created=$( [ -e "$GOCORPUS2/graphify-out" ] && echo yes || echo no ): $out"
fi

out=$( GRAPHIFY_OUT=".." GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name gout-dots --corpus-root "$GOCORPUS" --backend claude-cli \
  --maps-dir "$GOMAPS" --title GOut --slug gout-dots-map 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && grep -q "must be a single relative directory name" <<< "$out" \
  && pass "T46c a non-name GRAPHIFY_OUT ('..') is refused rc=2" \
  || fail "T46c '..' should be refused rc=2 (rc=$rc): $out"

GUARDCORPUS="$WS/guard-corpus"; GUARDMAPS="$WS/guard-maps"
mkdir -p "$GUARDCORPUS/docs" "$GUARDMAPS"
printf '# note\nguard fixture\n' > "$GUARDCORPUS/note.md"
printf 'real source content\n' > "$GUARDCORPUS/docs/handbook.md"
GUARDCALLS="$WS/guard-calls.log"; : > "$GUARDCALLS"
out=$( GRAPHIFY_OUT="docs" GRAPHIFY_CALL_LOG="$GUARDCALLS" GRAPHIFY_MAP_BIN="$GOBIN/graphify" \
  bash "$SCRIPT" --name guard --corpus-root "$GUARDCORPUS" --backend claude-cli \
  --maps-dir "$GUARDMAPS" --title Guard --slug guard-map 2>&1 ); rc=$?
if [ "$rc" -eq 2 ] && grep -q "REFUSING to use" <<< "$out" && [ ! -s "$GUARDCALLS" ]; then
  pass "T47a a non-empty source dir is refused as the out dir, before graphify runs"
else
  fail "T47a should refuse rc=2 before graphify (rc=$rc): $out calls=$(cat "$GUARDCALLS")"
fi
[ -f "$GUARDCORPUS/docs/handbook.md" ] \
  && pass "T47b the refused directory's contents are untouched" \
  || fail "T47b the guard must not modify the directory it refuses"

GENERICCORPUS="$WS/guard-generic"; GENERICMAPS="$WS/guard-generic-maps"
mkdir -p "$GENERICCORPUS/docs/cache" "$GENERICMAPS"
printf '# note\ngeneric fixture\n' > "$GENERICCORPUS/note.md"
printf 'source cache entry\n' > "$GENERICCORPUS/docs/cache/entry.txt"
printf '{}\n' > "$GENERICCORPUS/docs/manifest.json"
GENERICCALLS="$WS/guard-generic-calls.log"; : > "$GENERICCALLS"
out=$( GRAPHIFY_OUT="docs" GRAPHIFY_CALL_LOG="$GENERICCALLS" GRAPHIFY_MAP_BIN="$GOBIN/graphify" \
  bash "$SCRIPT" --name guard-generic --corpus-root "$GENERICCORPUS" --backend claude-cli \
  --maps-dir "$GENERICMAPS" --title Guard --slug guard-generic-map 2>&1 ); rc=$?
if [ "$rc" -eq 2 ] && [ -f "$GENERICCORPUS/docs/cache/entry.txt" ] && [ ! -s "$GENERICCALLS" ]; then
  pass "T47b2 generic names (cache/, manifest.json) are not proof of graphify ownership"
else
  fail "T47b2 a source dir with generic names must still be refused (rc=$rc, cache survived=$( [ -f "$GENERICCORPUS/docs/cache/entry.txt" ] && echo yes || echo NO )): $out"
fi

SYMPROBE2="$WS/symprobe2"; mkdir -p "$SYMPROBE2/target"
if ln -s "$SYMPROBE2/target" "$SYMPROBE2/link" 2>/dev/null && [ -L "$SYMPROBE2/link" ]; then
  SYMCORPUS="$WS/guard-symlink"; SYMMAPS="$WS/guard-symlink-maps"; SYMEXT="$WS/guard-symlink-external"
  mkdir -p "$SYMCORPUS" "$SYMMAPS" "$SYMEXT"
  printf '# note\nsymlink fixture\n' > "$SYMCORPUS/note.md"
  printf 'external content\n' > "$SYMEXT/keep.txt"
  ln -s "$SYMEXT" "$SYMCORPUS/outlink"
  SYMCALLS="$WS/guard-symlink-calls.log"; : > "$SYMCALLS"
  out=$( GRAPHIFY_OUT="outlink" GRAPHIFY_CALL_LOG="$SYMCALLS" GRAPHIFY_MAP_BIN="$GOBIN/graphify" \
    bash "$SCRIPT" --name guard-sym --corpus-root "$SYMCORPUS" --backend claude-cli \
    --maps-dir "$SYMMAPS" --title Guard --slug guard-sym-map 2>&1 ); rc=$?
  if [ "$rc" -eq 2 ] && [ -f "$SYMEXT/keep.txt" ] && [ ! -s "$SYMCALLS" ]; then
    pass "T47h a symlinked override is refused before graphify, external content untouched"
  else
    fail "T47h a symlinked override must be refused rc=2 (rc=$rc, external survived=$( [ -f "$SYMEXT/keep.txt" ] && echo yes || echo NO )): $out"
  fi
else
  skip "T47h SKIPPED (this environment cannot create symlinks -- unprivileged Windows without Developer Mode; guarded on POSIX CI)"
fi

LEAKCORPUS="$WS/guard-leak"; LEAKMAPS="$WS/guard-leak-maps"
mkdir -p "$LEAKCORPUS/graphify-out" "$LEAKMAPS"
printf '# note\nleak fixture\n' > "$LEAKCORPUS/note.md"
printf '%s\n' "$REPORT_FIXTURE" > "$LEAKCORPUS/graphify-out/GRAPH_REPORT.md"
printf 'stale root\n' > "$LEAKCORPUS/graphify-out/.graphify_root"
out=$( GRAPHIFY_OUT="graphify-out-alt" GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name guard-leak --corpus-root "$LEAKCORPUS" --backend claude-cli \
  --maps-dir "$LEAKMAPS" --title Guard --slug guard-leak-map 2>&1 ); rc=$?
if [ "$rc" -eq 0 ] && [ -f "$LEAKCORPUS/graphify-out-alt/manifest.json" ]; then
  python3 - "$LEAKCORPUS/graphify-out-alt/manifest.json" <<'PY' 2>/dev/null \
    && pass "T47g a leftover default graphify-out/ is excluded under an override" \
    || fail "T47g the default out dir leaked into the corpus scan under an override"
import json, sys
d = json.load(open(sys.argv[1]))
assert not any(k.startswith("graphify-out/") for k in d), "default graphify-out leaked into manifest keys"
assert not any(k.startswith("graphify-out-alt/") for k in d), "overridden out dir leaked into manifest keys"
PY
else
  fail "T47g run should succeed and write a manifest (rc=$rc): $out"
fi

IGNCORPUS="$WS/guard-ignorefile"; IGNMAPS="$WS/guard-ignorefile-maps"
mkdir -p "$IGNCORPUS/docs/cache" "$IGNMAPS"
printf '# note\nignore-file fixture\n' > "$IGNCORPUS/note.md"
printf 'sessions/\n' > "$IGNCORPUS/docs/.graphify-corpus-ignore"
printf 'source cache entry\n' > "$IGNCORPUS/docs/cache/entry.txt"
IGNCALLS="$WS/guard-ignorefile-calls.log"; : > "$IGNCALLS"
out=$( GRAPHIFY_OUT="docs" GRAPHIFY_CALL_LOG="$IGNCALLS" GRAPHIFY_MAP_BIN="$GOBIN/graphify" \
  bash "$SCRIPT" --name guard-ign --corpus-root "$IGNCORPUS" --backend claude-cli \
  --maps-dir "$IGNMAPS" --title Guard --slug guard-ign-map 2>&1 ); rc=$?
if [ "$rc" -eq 2 ] && [ -f "$IGNCORPUS/docs/cache/entry.txt" ] && [ ! -s "$IGNCALLS" ]; then
  pass "T47b3 .graphify-corpus-ignore is not proof of out-dir ownership"
else
  fail "T47b3 a source dir with .graphify-corpus-ignore must be refused (rc=$rc, cache survived=$( [ -f "$IGNCORPUS/docs/cache/entry.txt" ] && echo yes || echo NO )): $out"
fi

EMPTYCORPUS="$WS/guard-empty"; EMPTYMAPS="$WS/guard-empty-maps"
mkdir -p "$EMPTYCORPUS/graphify-out-alt" "$EMPTYMAPS"
printf '# note\nempty-outdir fixture\n' > "$EMPTYCORPUS/note.md"
out=$( GRAPHIFY_OUT="graphify-out-alt" GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name guard-empty --corpus-root "$EMPTYCORPUS" --backend claude-cli \
  --maps-dir "$EMPTYMAPS" --title Guard --slug guard-empty-map 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && [ -f "$EMPTYCORPUS/graphify-out-alt/graph.json" ] \
  && pass "T47c an empty out dir is adopted normally (the guard does not over-fire)" \
  || fail "T47c an empty out dir should be usable (rc=$rc): $out"

EXPCORPUS="$WS/guard-explicit"; EXPMAPS="$WS/guard-explicit-maps"
mkdir -p "$EXPCORPUS/graphify-out/cache" "$EXPMAPS"
printf '# note\nexplicit-default fixture\n' > "$EXPCORPUS/note.md"
printf '{}\n' > "$EXPCORPUS/graphify-out/manifest.json"
out=$( GRAPHIFY_OUT="graphify-out" GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name guard-explicit --corpus-root "$EXPCORPUS" --backend claude-cli \
  --maps-dir "$EXPMAPS" --title Guard --slug guard-explicit-map 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && [ -f "$EXPCORPUS/graphify-out/graph.json" ] \
  && pass "T47f an explicit GRAPHIFY_OUT=graphify-out behaves like unset" \
  || fail "T47f the explicit default must not be gated (rc=$rc): $out"

LEFTCORPUS="$WS/guard-leftover"; LEFTMAPS="$WS/guard-leftover-maps"
mkdir -p "$LEFTCORPUS/graphify-out-left/.promote-stage.999.1" "$LEFTMAPS"
printf '# note\nleftover fixture\n' > "$LEFTCORPUS/note.md"
out=$( GRAPHIFY_OUT="graphify-out-left" GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name guard-leftover --corpus-root "$LEFTCORPUS" --backend claude-cli \
  --maps-dir "$LEFTMAPS" --title Guard --slug guard-leftover-map 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && [ -f "$LEFTCORPUS/graphify-out-left/graph.json" ] \
  && pass "T47d an out dir holding only interrupted-run leftovers is still adopted" \
  || fail "T47d leftovers must not make the guard refuse (rc=$rc): $out"

DEFCORPUS="$WS/guard-default"; DEFMAPS="$WS/guard-default-maps"
mkdir -p "$DEFCORPUS/graphify-out/cache" "$DEFMAPS"
printf '# note\ndefault-name fixture\n' > "$DEFCORPUS/note.md"
printf '{}\n' > "$DEFCORPUS/graphify-out/manifest.json"
out=$( GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name guard-default --corpus-root "$DEFCORPUS" --backend claude-cli \
  --maps-dir "$DEFMAPS" --title Guard --slug guard-default-map 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && [ -f "$DEFCORPUS/graphify-out/graph.json" ] \
  && pass "T47e the default out-dir name is not content-gated" \
  || fail "T47e the default name must never be refused (rc=$rc): $out"

grep -q '^_fs_id()' "$SCRIPT" && grep -q '^_verify_fs_id()' "$SCRIPT" \
  && pass "T48a _fs_id/_verify_fs_id are defined in source" \
  || fail "T48a _fs_id/_verify_fs_id definition missing"
grep -Fq '_verify_fs_id "corpus-root" "." "$CORPUS_ID"' "$SCRIPT" \
  && pass "T48b the corpus-root copy re-verifies identity after cd, before find/tar" \
  || fail "T48b copy site does not call _verify_fs_id (TOCTOU reopened)"
grep -Fq '_verify_fs_id "maps-dir" "." "$MAPS_ID"' "$SCRIPT" \
  && pass "T48c the maps-dir publish re-verifies identity before the write" \
  || fail "T48c publish site does not call _verify_fs_id (TOCTOU reopened)"
grep -Fq 'cd "$MAPS_DIR" && _verify_fs_id "maps-dir" "."' "$SCRIPT" \
  && pass "T48d the maps-dir check is bound to a cd'd cwd, not a re-stat of the pathname" \
  || fail "T48d publish identity check is not cwd-bound"

TOCTOU_PARENT="$WS/toctou-parent"; mkdir -p "$TOCTOU_PARENT"
TOCTOU_REAL_A="$WS/toctou-real-a"; mkdir -p "$TOCTOU_REAL_A"
printf '# n\nbenign\n' > "$TOCTOU_REAL_A/note.md"
if ln -s "$TOCTOU_REAL_A" "$TOCTOU_PARENT/vault" 2>/dev/null && [ -L "$TOCTOU_PARENT/vault" ]; then
  TOCTOU_MAPS="$WS/toctou-maps"; mkdir -p "$TOCTOU_MAPS"
  TOCTOU_ID=$(stat -L -c '%d:%i' "$TOCTOU_PARENT/vault" 2>/dev/null || stat -L -f '%d:%i' "$TOCTOU_PARENT/vault" 2>/dev/null)

  out=$( GRAPHIFY_MAP_BIN="$BIN/graphify" bash "$SCRIPT" --name toctou-ok \
    --corpus-root "$TOCTOU_PARENT/vault" --corpus-id "$TOCTOU_ID" \
    --backend claude-cli --maps-dir "$TOCTOU_MAPS" --title Guard --slug toctou-ok-map 2>&1 ); rc=$?
  [ "$rc" -eq 0 ] && pass "T49a a correctly-pinned identity is not a blanket refusal" \
    || fail "T49a an unswapped corpus-root with the right --corpus-id must still succeed (rc=$rc): $out"

  TOCTOU_REAL_B="$WS/toctou-real-b"; mkdir -p "$TOCTOU_REAL_B"
  printf 'attacker content\n' > "$TOCTOU_REAL_B/secret.md"
  rm "$TOCTOU_PARENT/vault"
  ln -s "$TOCTOU_REAL_B" "$TOCTOU_PARENT/vault"
  TOCTOU_CALLS="$WS/toctou-calls.log"; : > "$TOCTOU_CALLS"
  out=$( GRAPHIFY_CALL_LOG="$TOCTOU_CALLS" GRAPHIFY_MAP_BIN="$BIN/graphify" bash "$SCRIPT" --name toctou \
    --corpus-root "$TOCTOU_PARENT/vault" --corpus-id "$TOCTOU_ID" \
    --backend claude-cli --maps-dir "$TOCTOU_MAPS" --title Guard --slug toctou-map 2>&1 ); rc=$?
  if [ "$rc" -eq 1 ] && grep -q "TOCTOU guard" <<< "$out" && [ ! -s "$TOCTOU_CALLS" ]; then
    pass "T49b a corpus-root swapped after preflight is refused before any copy (TOCTOU closed)"
  else
    fail "T49b the TOCTOU guard must refuse before graphify runs (rc=$rc, graphify called=$( [ -s "$TOCTOU_CALLS" ] && echo yes || echo NO )): $out"
  fi
else
  skip "T49 SKIPPED (this environment cannot create symlinks -- unprivileged Windows without Developer Mode; guarded on POSIX CI)"
fi

grep -q -- '--maps-parent-id' "$SCRIPT" \
  && pass "T50a --maps-parent-id flag is accepted" \
  || fail "T50a --maps-parent-id flag missing"
grep -Fq 'cd "$VAULT_DIR" && _verify_fs_id "maps-dir parent" "." "$MAPS_PARENT_ID"' "$SCRIPT" \
  && pass "T50b first-publish path re-verifies the vault parent identity before mkdir" \
  || fail "T50b first-publish parent-identity check missing"
grep -Fq '&& mkdir "$MAPS_LEAF"' "$SCRIPT" \
  && pass "T50c first-publish creates 60-Maps via a TOCTOU-safe mkdir, not node's mkdirSync" \
  || fail "T50c mkdir-based safe-create missing"

T51_PLAIN_VAULT="$WS/t51-plain-vault"; mkdir -p "$T51_PLAIN_VAULT"
T51_PLAIN_ID=$(stat -c '%d:%i' "$T51_PLAIN_VAULT" 2>/dev/null || stat -f '%d:%i' "$T51_PLAIN_VAULT" 2>/dev/null)
T51_PLAIN_CORPUS="$WS/t51-plain-corpus"; mkdir -p "$T51_PLAIN_CORPUS/graphify-out"
printf '%s\n' "$REPORT_FIXTURE" > "$T51_PLAIN_CORPUS/graphify-out/GRAPH_REPORT.md"
out=$( bash "$SCRIPT" --name t51a --corpus-root "$T51_PLAIN_CORPUS" --backend claude-cli \
  --maps-dir "$T51_PLAIN_VAULT/60-Maps" --maps-parent-id "$T51_PLAIN_ID" \
  --title Guard --slug t51a-map --no-update 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && [ -f "$T51_PLAIN_VAULT/60-Maps/t51a-map.md" ] \
  && pass "T51a first-ever publish with a correctly-pinned vault parent succeeds (mkdir+cd+empty-check+node path exercised)" \
  || fail "T51a first-publish should succeed (rc=$rc): $out"
line=$(grep '^source_graph:' "$T51_PLAIN_VAULT/60-Maps/t51a-map.md")
[ "$line" = "source_graph: graphify-out/graph.json" ] \
  && pass "T51c --maps-parent-id publish writes the relative graph path" \
  || fail "T51c --maps-parent-id publish wrote: $line"

T51_ID_MAPS="$WS/t51-id-maps"; mkdir -p "$T51_ID_MAPS"
T51_MAPS_ID=$(stat -c '%d:%i' "$T51_ID_MAPS" 2>/dev/null || stat -f '%d:%i' "$T51_ID_MAPS" 2>/dev/null)
out=$( bash "$SCRIPT" --name t51d --corpus-root "$T51_PLAIN_CORPUS" --backend claude-cli \
  --maps-dir "$T51_ID_MAPS" --maps-id "$T51_MAPS_ID" \
  --title Guard --slug t51d-map --no-update 2>&1 ); rc=$?
line=$(grep '^source_graph:' "$T51_ID_MAPS/t51d-map.md" 2>/dev/null)
[ "$rc" -eq 0 ] && [ "$line" = "source_graph: graphify-out/graph.json" ] \
  && pass "T51d --maps-id publish writes the relative graph path" \
  || fail "T51d --maps-id publish wrote (rc=$rc): $line $out"

T51_OUTER="$WS/t51-outer"; mkdir -p "$T51_OUTER"
T51_REAL_A="$WS/t51-real-a"; mkdir -p "$T51_REAL_A"
if ln -s "$T51_REAL_A" "$T51_OUTER/vault" 2>/dev/null && [ -L "$T51_OUTER/vault" ]; then
  T51_PARENT_ID=$(stat -L -c '%d:%i' "$T51_OUTER/vault" 2>/dev/null || stat -L -f '%d:%i' "$T51_OUTER/vault" 2>/dev/null)
  T51_CORPUS="$WS/t51-corpus"; mkdir -p "$T51_CORPUS/graphify-out"
  printf '%s\n' "$REPORT_FIXTURE" > "$T51_CORPUS/graphify-out/GRAPH_REPORT.md"

  T51_REAL_B="$WS/t51-real-b"; mkdir -p "$T51_REAL_B"
  printf 'attacker content\n' > "$T51_REAL_B/secret.txt"
  rm "$T51_OUTER/vault"
  ln -s "$T51_REAL_B" "$T51_OUTER/vault"
  out=$( bash "$SCRIPT" --name t51-race --corpus-root "$T51_CORPUS" --backend claude-cli \
    --maps-dir "$T51_OUTER/vault/60-Maps" --maps-parent-id "$T51_PARENT_ID" \
    --title Guard --slug t51-race-map --no-update 2>&1 ); rc=$?
  if [ "$rc" -eq 1 ] && grep -q "TOCTOU guard" <<< "$out" && [ ! -e "$T51_OUTER/vault/60-Maps" ]; then
    pass "T51b a vault swapped after pinning is refused before mkdir, no 60-Maps created (TOCTOU closed)"
  else
    fail "T51b the parent-identity guard must refuse before mkdir (rc=$rc, 60-Maps exists=$( [ -e "$T51_OUTER/vault/60-Maps" ] && echo yes || echo NO )): $out"
  fi
else
  skip "T51b SKIPPED (this environment cannot create symlinks -- unprivileged Windows without Developer Mode; guarded on POSIX CI)"
fi

T52_PARENT="$WS/t52-scratch"; mkdir -p "$T52_PARENT"
T52_MAPS="$WS/t52-maps"; mkdir -p "$T52_MAPS"
T52_LOG="$WS/t52-graphify.log"; : > "$T52_LOG"
t52_corpus() {
  mkdir -p "$1/notes"; printf '# n\ncontent\n' > "$1/notes/a.md"
}
t52_workdir() {
  local d="$1" real
  real="$(cd "$2" && pwd -P)"
  mkdir -p "$d/graphify-out" "$d/notes"
  printf '# n\ncontent\n' > "$d/notes/a.md"
  printf '{"nodes":[{"id":"n1","label":"Alpha","source_file":"notes/a.md"},{"id":"n2","label":"Beta","source_file":"notes/a.md"}],"links":[{"source":"n1","target":"n2"}]}' > "$d/graphify-out/graph.json"
  printf '%s\n' "$REPORT_FIXTURE" > "$d/graphify-out/GRAPH_REPORT.md"
  printf '%s\n' "luna-personal" > "$d/.graphify-corpus"
  printf '%s\n' "$real" > "$d/.graphify-source-root"
}
t52_run() {
  local c="$1" wd="$2"; shift 2
  out=$( GRAPHIFY_CALL_LOG="$T52_LOG" GRAPHIFY_MAP_BIN="$BIN/graphify" bash "$SCRIPT" --name t52 \
    --corpus-root "$c" --maps-dir "$T52_MAPS" --title "T52" --slug t52-map \
    --promote-only "$wd" "$@" 2>&1 ); rc=$?
}
t52_refuse() {
  local label="$1" c="$2" wd="$3" existed=0; shift 3
  [ -e "$wd" ] && existed=1
  t52_run "$c" "$wd" "$@"
  [ "$rc" -eq 2 ] && pass "T52 $label refused with rc=2" || fail "T52 $label should refuse with rc=2 (got $rc): $out"
  [ ! -e "$c/graphify-out" ] && pass "T52 $label left the out dir untouched" || fail "T52 $label touched $c/graphify-out"
  if [ "$existed" -eq 1 ]; then
    [ -d "$wd" ] && pass "T52 $label kept the workdir" || fail "T52 $label removed the workdir"
  fi
}

T52_C="$WS/t52-corpus"; t52_corpus "$T52_C"

t52_refuse "1a missing dir" "$T52_C" "$T52_PARENT/graphify-refresh-t52-nope"
t52_workdir "$T52_PARENT/arbitrary-dir" "$T52_C"
t52_refuse "1b arbitrary basename" "$T52_C" "$T52_PARENT/arbitrary-dir"
t52_workdir "$T52_PARENT/graphify-refresh-other-aaaaaa" "$T52_C"
t52_refuse "1c another --name's workdir" "$T52_C" "$T52_PARENT/graphify-refresh-other-aaaaaa"
t52_workdir "$T52_PARENT/graphify-refresh-t52-nograph" "$T52_C"
rm -rf "$T52_PARENT/graphify-refresh-t52-nograph/graphify-out"
t52_refuse "1e workdir without graphify-out/" "$T52_C" "$T52_PARENT/graphify-refresh-t52-nograph"

W="$T52_PARENT/graphify-refresh-t52-bad2a"; t52_workdir "$W" "$T52_C"
printf '{"nodes": [' > "$W/graphify-out/graph.json"
t52_refuse "2a unparseable graph.json" "$T52_C" "$W"
W="$T52_PARENT/graphify-refresh-t52-bad2b"; t52_workdir "$W" "$T52_C"
printf '{"nodes":[],"links":[]}' > "$W/graphify-out/graph.json"
t52_refuse "2b empty nodes" "$T52_C" "$W"

W="$T52_PARENT/graphify-refresh-t52-bad3a"; t52_workdir "$W" "$T52_C"
rm -f "$W/graphify-out/GRAPH_REPORT.md"
t52_refuse "3a missing GRAPH_REPORT.md" "$T52_C" "$W"
W="$T52_PARENT/graphify-refresh-t52-bad3b"; t52_workdir "$W" "$T52_C"
printf 'not a graph report\n' > "$W/graphify-out/GRAPH_REPORT.md"
t52_refuse "3b unparseable report header" "$T52_C" "$W"

W="$T52_PARENT/graphify-refresh-t52-bad4a"; t52_workdir "$W" "$T52_C"
printf '%s\n' "himmel-code" > "$W/.graphify-corpus"
t52_refuse "4a wrong corpus class" "$T52_C" "$W"
W="$T52_PARENT/graphify-refresh-t52-bad4b"; t52_workdir "$W" "$T52_C"
printf '%s\n' "$WS/some-other-corpus" > "$W/.graphify-source-root"
t52_refuse "4b wrong source root" "$T52_C" "$W"
t52_refuse "4b wrong source root even with --allow-unverified-corpus" "$T52_C" "$W" --allow-unverified-corpus
W="$T52_PARENT/graphify-refresh-t52-bad4c"; t52_workdir "$W" "$T52_C"
rm -f "$W/.graphify-source-root"
t52_refuse "4c missing source-root marker" "$T52_C" "$W"
grep -q -- '--allow-unverified-corpus' <<< "$out" && pass "T52 4c refusal names the --allow-unverified-corpus escape hatch" || fail "T52 4c refusal should name --allow-unverified-corpus: $out"

W="$T52_PARENT/graphify-refresh-t52-flags"; t52_workdir "$W" "$T52_C"
t52_refuse "--promote-only with --no-update" "$T52_C" "$W" --no-update
for f in --publish --force --allow-unverified-corpus; do
  out=$( bash "$SCRIPT" --name t52 --corpus-root "$T52_C" --maps-dir "$T52_MAPS" --title T --slug s "$f" 2>&1 ); rc=$?
  [ "$rc" -eq 2 ] && pass "T52 $f without --promote-only refused with rc=2" || fail "T52 $f without --promote-only should refuse rc=2 (got $rc): $out"
done
out=$( bash "$SCRIPT" 2>&1 ); rc=$?
grep -q -- '--promote-only' <<< "$out" && pass "T52 usage text documents --promote-only" || fail "T52 usage text missing --promote-only: $out"

T52_S="$WS/t52-stale-corpus"; t52_corpus "$T52_S"
W="$T52_PARENT/graphify-refresh-t52-stale"; t52_workdir "$W" "$T52_S"
touch -d '2 days ago' "$W/graphify-out/graph.json" 2>/dev/null || touch -t 200001010000 "$W/graphify-out/graph.json"
mkdir -p "$T52_S/graphify-out"; printf '{"notes/a.md":{"mtime":1}}\n' > "$T52_S/graphify-out/manifest.json"
t52_run "$T52_S" "$W"
[ "$rc" -eq 2 ] && grep -qi 'newer' <<< "$out" && pass "T52 5 stale workdir refused with rc=2" || fail "T52 5 stale workdir should refuse rc=2 naming the newer manifest (got $rc): $out"
[ ! -f "$T52_S/graphify-out/graph.json" ] && pass "T52 5 refusal left the promoted graph untouched" || fail "T52 5 refusal wrote graph.json"
[ -f "$W/graphify-out/graph.json" ] && ! ls "$T52_PARENT"/graphify-refresh-t52-stale*.quarantine >/dev/null 2>&1 \
  && pass "T52 5 refusal after the locks did not delete or quarantine the workdir" || fail "T52 5 workdir deleted/quarantined on refusal"
[ ! -e "$T52_S/graphify-out/.extraction.lock" ] && [ ! -e "$T52_S/graphify-out/.promote.lock" ] \
  && pass "T52 5 refusal released both locks" || fail "T52 5 refusal leaked a lock"
t52_run "$T52_S" "$W" --force
[ "$rc" -eq 0 ] && [ -f "$T52_S/graphify-out/graph.json" ] && pass "T52 5 --force promotes a stale workdir" || fail "T52 5 --force should promote (rc=$rc): $out"

T52_L="$WS/t52-lock-corpus"; t52_corpus "$T52_L"
W="$T52_PARENT/graphify-refresh-t52-locked"; t52_workdir "$W" "$T52_L"
mkdir -p "$T52_L/graphify-out/.extraction.lock"
printf 'other-holder\n' > "$T52_L/graphify-out/.extraction.lock/owner"
date -u +%s > "$T52_L/graphify-out/.extraction.lock/acquired"
export GRAPHIFY_EXTRACTION_LOCK_TIMEOUT_SECONDS=1
t52_run "$T52_L" "$W"
unset GRAPHIFY_EXTRACTION_LOCK_TIMEOUT_SECONDS
[ "$rc" -eq 2 ] && grep -q 'extraction lock' <<< "$out" && pass "T52 6 live extraction lock -> fail fast rc=2" || fail "T52 6 should fail fast on a held extraction lock (rc=$rc): $out"
[ ! -f "$T52_L/graphify-out/graph.json" ] && [ -d "$W" ] && pass "T52 6 held-lock refusal promoted nothing and kept the workdir" || fail "T52 6 promoted or removed the workdir under a held lock"

W="$T52_PARENT/graphify-refresh-t52-happy"; t52_workdir "$W" "$T52_C"
: > "$T52_LOG"
t52_run "$T52_C" "$W"
[ "$rc" -eq 0 ] && pass "T52 happy path promotes (rc=0)" || fail "T52 happy path rc=$rc: $out"
grep -q '"id": *"n1"' "$T52_C/graphify-out/graph.json" 2>/dev/null && pass "T52 workdir graph promoted into the out dir" || fail "T52 promoted graph.json missing the workdir's nodes"
[ -f "$T52_C/graphify-out/GRAPH_REPORT.md" ] && pass "T52 GRAPH_REPORT.md promoted" || fail "T52 GRAPH_REPORT.md not promoted"
if python3 - "$T52_C/graphify-out/manifest.json" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1]))
assert "notes/a.md" in d, d
assert not any(k.startswith("graphify-out/") or k.startswith(".graphify") for k in d), d
PYEOF
then pass "T52 manifest stamped from the workdir's corpus copy"; else fail "T52 manifest not stamped from the workdir copy"; fi
[ "$(head -n1 "$T52_C/graphify-out/.graphify_root" 2>/dev/null)" = "." ] && pass "T52 .graphify_root stamped" || fail "T52 .graphify_root missing/wrong"
[ ! -s "$T52_LOG" ] && pass "T52 promote-only never invoked graphify (no extraction)" || fail "T52 graphify was invoked: $(cat "$T52_LOG")"
[ -f "$W/graphify-out/graph.json" ] && [ -f "$W/.graphify-corpus" ] && pass "T52 workdir NEVER deleted on success" || fail "T52 workdir deleted or altered on success"
grep -qF "promoted; safe to remove $W" <<< "$out" && pass "T52 success names the workdir as safe to remove" || fail "T52 missing 'promoted; safe to remove' line: $out"
[ ! -e "$T52_MAPS/t52-map.md" ] && pass "T52 MOC NOT published without --publish" || fail "T52 published the MOC without --publish"
grep -qF "MOC not published" <<< "$out" && grep -F "MOC not published" <<< "$out" | grep -qF -- "--no-update" && pass "T52 unpublished notice points at --no-update (a re-run is refused as stale)" || fail "T52 unpublished notice does not name --no-update: $out"
[ ! -e "$T52_C/graphify-out/.promote.lock" ] && [ ! -e "$T52_C/graphify-out/.extraction.lock" ] && pass "T52 both locks released" || fail "T52 a lock was left behind"

T52_P="$WS/t52-publish-corpus"; t52_corpus "$T52_P"
W="$T52_PARENT/graphify-refresh-t52-pub"; t52_workdir "$W" "$T52_P"
t52_run "$T52_P" "$W" --publish
[ "$rc" -eq 0 ] && [ -f "$T52_MAPS/t52-map.md" ] && grep -q 'graph_nodes: 42' "$T52_MAPS/t52-map.md" \
  && pass "T52 --publish publishes the MOC from the promoted report" || fail "T52 --publish should publish (rc=$rc): $out"
[ -f "$W/graphify-out/graph.json" ] && pass "T52 workdir kept after --publish" || fail "T52 workdir removed after --publish"

T52_U="$WS/t52-unverified-corpus"; t52_corpus "$T52_U"
W="$T52_PARENT/graphify-refresh-t52-old"; t52_workdir "$W" "$T52_U"
rm -f "$W/.graphify-source-root"
t52_run "$T52_U" "$W" --allow-unverified-corpus
[ "$rc" -eq 0 ] && [ -f "$T52_U/graphify-out/graph.json" ] && pass "T52 4d --allow-unverified-corpus promotes a marker-less orphan" || fail "T52 4d should promote (rc=$rc): $out"

T52_Q="$WS/t52-quarantine-corpus"; t52_corpus "$T52_Q"
QD="$T52_PARENT/graphify-refresh-t52-qq.quarantine"; mkdir -p "$QD"
printf '{"nodes":[{"id":"n1","label":"Alpha","source_file":"notes/a.md"}],"links":[]}' > "$QD/graph.json"
printf '%s\n' "$REPORT_FIXTURE" > "$QD/GRAPH_REPORT.md"
t52_refuse "1d quarantine without markers" "$T52_Q" "$QD"
t52_run "$T52_Q" "$QD" --allow-unverified-corpus
[ "$rc" -eq 0 ] && [ -f "$T52_Q/graphify-out/graph.json" ] && [ -f "$QD/graph.json" ] \
  && pass "T52 quarantine dir promoted with --allow-unverified-corpus and kept" || fail "T52 quarantine promote (rc=$rc): $out"
if python3 - "$T52_Q/graphify-out/manifest.json" <<'PYEOF'
import json, sys
assert "notes/a.md" in json.load(open(sys.argv[1]))
PYEOF
then pass "T52 quarantine manifest keyed from the live corpus (no corpus copy inside)"; else fail "T52 quarantine manifest wrong"; fi

T52_N="$WS/t52-normal-corpus"; t52_corpus "$T52_N"
T52_MARKER_LOG="$WS/t52-marker.log"; : > "$T52_MARKER_LOG"
T52_MBIN="$WS/t52-mbin"; mkdir -p "$T52_MBIN"
cat > "$T52_MBIN/graphify" <<STUB
#!/usr/bin/env bash
target=""; if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"; fi
[ -f "\$target/.graphify-source-root" ] && cat "\$target/.graphify-source-root" > "$T52_MARKER_LOG"
exec "$BIN/graphify" "\$@"
STUB
chmod +x "$T52_MBIN/graphify"
out=$( GRAPHIFY_MAP_BIN="$T52_MBIN/graphify" bash "$SCRIPT" --backend claude-cli --name t52n --corpus-root "$T52_N" \
  --maps-dir "$T52_MAPS" --title N --slug t52n-map --scratch "$T52_PARENT" 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T52 normal run rc=$rc: $out"
[ "$(cat "$T52_MARKER_LOG")" = "$(cd "$T52_N" && pwd -P)" ] \
  && pass "T52 normal extraction writes .graphify-source-root = canonical corpus root before extracting" \
  || fail "T52 .graphify-source-root marker missing/wrong at extraction time: '$(cat "$T52_MARKER_LOG")'"

T52_L="$WS/t52-leak-corpus"; t52_corpus "$T52_L"
W="$T52_PARENT/graphify-refresh-t52-leak"; t52_workdir "$W" "$T52_L"
printf '{"nodes":[{"id":"n1","label":"Alpha","source_file":"/home/someone/notes/a.md"}],"links":[]}' > "$W/graphify-out/graph.json"  # leak-allow: home-path fixture -- a host path the promote-time leak scan must refuse
t52_run "$T52_L" "$W"
[ "$rc" -ne 0 ] && pass "T52 leak: workdir with a host path is refused (rc=$rc)" || fail "T52 leak: promoted a host-path graph"
[ ! -e "$T52_L/graphify-out/graph.json" ] && pass "T52 leak: nothing promoted" || fail "T52 leak: graph.json promoted"
t52_tmp_left=0; for f in "$W"/.graph-structural-fields.*; do [ -e "$f" ] && t52_tmp_left=1; done
[ "$t52_tmp_left" -eq 0 ] && pass "T52 leak: no scan temp left in the workdir" || fail "T52 leak: scan temp left in the workdir"
[ -d "$W/graphify-out" ] && pass "T52 leak: workdir kept" || fail "T52 leak: workdir removed"

T53CORPUS="$WS/t53-corpus"; T53MAPS="$WS/t53-maps"; mkdir -p "$T53CORPUS" "$T53MAPS"
printf '# note\nt53 fixture\n' > "$T53CORPUS/note.md"

T53ROOT="$WS/t53-out-root"
out=$( GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name t53a --corpus-root "$T53CORPUS" --backend claude-cli \
  --maps-dir "$T53MAPS" --title T53a --slug t53a-map --out-root "$T53ROOT" 2>&1 ); rc=$?
if [ "$rc" -eq 0 ] && [ -f "$T53ROOT/graphify-out/graph.json" ] && [ ! -e "$T53CORPUS/graphify-out" ]; then
  pass "T53a --out-root promotes under <out-root>/graphify-out and never creates the in-corpus default"
else
  fail "T53a --out-root promote (rc=$rc) at=$( [ -f "$T53ROOT/graphify-out/graph.json" ] && echo yes || echo no ) in-corpus=$( [ -e "$T53CORPUS/graphify-out" ] && echo yes || echo no ): $out"
fi

T53CORPUS2="$WS/t53-corpus-env"; mkdir -p "$T53CORPUS2"
printf '# note\nt53 env fixture\n' > "$T53CORPUS2/note.md"
T53ROOT2="$WS/t53-out-root-env"
out=$( GRAPHIFY_OUT_ROOT="$T53ROOT2" GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name t53a2 --corpus-root "$T53CORPUS2" --backend claude-cli \
  --maps-dir "$T53MAPS" --title T53a2 --slug t53a2-map 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && [ -f "$T53ROOT2/graphify-out/graph.json" ] \
  && pass "T53a2 GRAPHIFY_OUT_ROOT env var is honoured the same as --out-root" \
  || fail "T53a2 GRAPHIFY_OUT_ROOT env (rc=$rc): $out"

out=$( GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name t53b --corpus-root "$T53CORPUS" --backend claude-cli \
  --maps-dir "$T53MAPS" --title T53b --slug t53b-map --out-root "relative/path" 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && grep -q "must be an absolute path" <<< "$out" \
  && pass "T53b a relative --out-root is refused rc=2" \
  || fail "T53b relative --out-root should be refused rc=2 (rc=$rc): $out"

out=$( GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name t53c --corpus-root "$T53CORPUS" --backend claude-cli \
  --maps-dir "$T53MAPS" --title T53c --slug t53c-map --out-root "/" 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && grep -q "REFUSING --out-root=/" <<< "$out" \
  && pass "T53c --out-root=/ is refused rc=2" \
  || fail "T53c --out-root=/ should be refused rc=2 (rc=$rc): $out"

T53HOME="$WS/t53-home"; mkdir -p "$T53HOME"; pub_home "$T53HOME"
out=$( HOME="$T53HOME" GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name t53d --corpus-root "$T53CORPUS" --backend claude-cli \
  --maps-dir "$T53MAPS" --title T53d --slug t53d-map --out-root "$T53HOME" 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && grep -q 'REFUSING --out-root=\$HOME' <<< "$out" \
  && pass "T53d --out-root=\$HOME is refused rc=2" \
  || fail "T53d --out-root=\$HOME should be refused rc=2 (rc=$rc): $out"

out=$( GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name t53e --corpus-root "$T53CORPUS" --backend claude-cli \
  --maps-dir "$T53MAPS" --title T53e --slug t53e-map --out-root "$T53CORPUS" 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && grep -q "REFUSING --out-root=<corpus root>" <<< "$out" \
  && pass "T53e --out-root=<corpus root> is refused rc=2" \
  || fail "T53e --out-root=<corpus root> should be refused rc=2 (rc=$rc): $out"

T53SUB="$T53CORPUS/dedicated-out"; mkdir -p "$T53SUB"
out=$( GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name t53e2 --corpus-root "$T53CORPUS" --backend claude-cli \
  --maps-dir "$T53MAPS" --title T53e2 --slug t53e2-map --out-root "$T53SUB" 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && grep -q "REFUSING --out-root inside the corpus" <<< "$out" \
  && pass "T53e2 --out-root=<subdir of corpus> is refused rc=2" \
  || fail "T53e2 --out-root=<subdir of corpus> should be refused rc=2 (rc=$rc): $out"

T53SYMROOT="$WS/t53sym"; mkdir -p "$T53SYMROOT/a/b/corpus" "$T53SYMROOT/deep/x/y/z/w"
printf '# note\nt53e3 fixture\n' > "$T53SYMROOT/a/b/corpus/note.md"
ln -s "$T53SYMROOT/deep/x/y/z/w" "$T53SYMROOT/a/b/corpus/link"
T53E3VALIDATED="$T53SYMROOT/a/safe-out"
T53E3RAWRESOLVED="$T53SYMROOT/deep/x/safe-out"
out=$( GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name t53e3 --corpus-root "$T53SYMROOT/a/b/corpus" --backend claude-cli \
  --maps-dir "$T53MAPS" --title T53e3 --slug t53e3-map \
  --out-root "$T53SYMROOT/a/b/corpus/link/../../../safe-out" 2>&1 ); rc=$?
if [ "$rc" -eq 0 ] && [ -f "$T53E3VALIDATED/graphify-out/graph.json" ] && [ ! -e "$T53E3RAWRESOLVED/graphify-out" ]; then
  pass "T53e3 symlink+.. out-root promotes at the validated path, not the raw-resolved one"
else
  fail "T53e3 symlink+.. divergence (rc=$rc) validated=$( [ -f "$T53E3VALIDATED/graphify-out/graph.json" ] && echo yes || echo no ) raw-resolved=$( [ -e "$T53E3RAWRESOLVED/graphify-out" ] && echo yes || echo no ): $out"
fi

T53E4ROOT="$WS/t53e4"; T53E4CORPUS="$T53E4ROOT/corpus"; mkdir -p "$T53E4CORPUS"
printf '# note\n' > "$T53E4CORPUS/note.md"
ln -s "$T53E4CORPUS" "$T53E4ROOT/link-to-corpus"
T53E4LEAF="$T53E4ROOT/link-to-corpus/not-yet-existing-leaf"
out=$( GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name t53e4 --corpus-root "$T53E4CORPUS" --backend claude-cli \
  --maps-dir "$T53MAPS" --title T53e4 --slug t53e4-map \
  --out-root "$T53E4LEAF" 2>&1 ); rc=$?
if [ "$rc" -eq 2 ] && [ ! -e "$T53E4CORPUS/not-yet-existing-leaf" ]; then
  pass "T53e4 --out-root with a not-yet-existing ancestor-symlink into the corpus is refused"
else
  fail "T53e4 ancestor-symlink divergence (rc=$rc) leaked=$( [ -e "$T53E4CORPUS/not-yet-existing-leaf" ] && echo yes || echo no ): $out"
fi

T53FROOT="$WS/t53f-out-root"; mkdir -p "$T53FROOT/graphify-out"
printf 'unrelated content\n' > "$T53FROOT/graphify-out/keep.txt"
T53FCALLS="$WS/t53f-calls.log"; : > "$T53FCALLS"
out=$( GRAPHIFY_CALL_LOG="$T53FCALLS" GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name t53f --corpus-root "$T53CORPUS" --backend claude-cli \
  --maps-dir "$T53MAPS" --title T53f --slug t53f-map --out-root "$T53FROOT" 2>&1 ); rc=$?
if [ "$rc" -eq 2 ] && grep -q "REFUSING to use" <<< "$out" && [ -f "$T53FROOT/graphify-out/keep.txt" ] && [ ! -s "$T53FCALLS" ]; then
  pass "T53f --out-root refuses a non-graphify dir at the DEFAULT leaf name, before graphify runs"
else
  fail "T53f --out-root non-graphify guard (rc=$rc, kept=$( [ -f "$T53FROOT/graphify-out/keep.txt" ] && echo yes || echo NO )): $out calls=$(cat "$T53FCALLS")"
fi

if ln -s "$SYMPROBE2/target" "$SYMPROBE2/link2" 2>/dev/null && [ -L "$SYMPROBE2/link2" ]; then
  T53GEXT="$WS/t53g-external"; mkdir -p "$T53GEXT"
  printf 'external content\n' > "$T53GEXT/keep.txt"
  T53GROOT="$WS/t53g-out-root"; mkdir -p "$T53GROOT"
  ln -s "$T53GEXT" "$T53GROOT/graphify-out"
  T53GCALLS="$WS/t53g-calls.log"; : > "$T53GCALLS"
  out=$( GRAPHIFY_CALL_LOG="$T53GCALLS" GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
    --name t53g --corpus-root "$T53CORPUS" --backend claude-cli \
    --maps-dir "$T53MAPS" --title T53g --slug t53g-map --out-root "$T53GROOT" 2>&1 ); rc=$?
  if [ "$rc" -eq 2 ] && [ -f "$T53GEXT/keep.txt" ] && [ ! -s "$T53GCALLS" ]; then
    pass "T53g --out-root refuses a symlinked promote destination, external content untouched"
  else
    fail "T53g --out-root symlink guard (rc=$rc, external survived=$( [ -f "$T53GEXT/keep.txt" ] && echo yes || echo NO )): $out"
  fi
else
  skip "T53g SKIPPED (this environment cannot create symlinks)"
fi

T53HNONEXIST="$T53CORPUS/does-not-exist-t53h"
out=$( GRAPHIFY_MAP_BIN="$GOBIN/graphify" bash "$SCRIPT" \
  --name t53h --corpus-root "$T53CORPUS" --backend claude-cli \
  --maps-dir "$T53MAPS" --title T53h --slug t53h-map --out-root "$T53HNONEXIST/.." 2>&1 ); rc=$?
[ "$rc" -eq 2 ] && grep -q "REFUSING --out-root=<corpus root>" <<< "$out" \
  && pass "T53h a not-yet-existing --out-root that collapses via .. to the corpus root is refused rc=2" \
  || fail "T53h .. traversal into the corpus root should be refused rc=2 (rc=$rc): $out"

mkdir -p "$WS/bank85"
bank_cfg="$WS/bank85/claude.json"
printf '{"oauthAccount":{"accountUuid":"uuid-graphmap-bank-test"}}\n' > "$bank_cfg"
bank_acct=$( . "$HERE/../lib/usage-cache-identity.sh"; current_account_hash "$bank_cfg" )
if [ -z "$bank_acct" ]; then
  skip "T-bank-skip no account hash derivable (jq/sha tool missing)"
else
  bank_write_cache() {
    printf '{"five_hour":{"utilization":10},"seven_day":{"utilization":%s},"primaries_refreshed_at":%s,"account":"%s"}\n' \
      "$1" "$(date +%s)" "$bank_acct" > "$WS/bank85/cache.json"
  }
  bank_run() {
    CLAUDE_ACCOUNT_CONFIG="$bank_cfg" CADENCE_USAGE_CACHE="$WS/bank85/cache.json" CADENCE_USAGE_SKIP_REFRESH=1 \
      CADENCE_USAGE_MAX_PCT=85 CADENCE_USAGE_MAX_AGE=600 GRAPHIFY_MAP_BIN="$BIN/graphify" bash "$SCRIPT" --name "$1" --corpus-root "$2" \
      --backend claude-cli --maps-dir "$3" --title "Bank $1" --slug "$1-map" 2>&1
  }
  BSCORPUS="$WS/bank85-corpus"; BSMAPS="$WS/bank85-maps"; mkdir -p "$BSCORPUS/notes" "$BSMAPS"
  printf '# n\ncontent\n' > "$BSCORPUS/notes/a.md"
  bank_write_cache 85
  out=$( bank_run bankskip "$BSCORPUS" "$BSMAPS" ); rc=$?
  if [ "$rc" -eq 3 ] && grep -q "bank at/over threshold" <<< "$out" \
     && [ ! -e "$BSCORPUS/graphify-out/graph.json" ]; then
    pass "T-bank-skip a fixture bank cache at 85 % weekly skips extraction rc=3, no graph promoted"
  else
    fail "T-bank-skip 85 % fixture should skip rc=3 with no graph.json (rc=$rc): $out"
  fi
  BCCORPUS="$WS/bank10-corpus"; BCMAPS="$WS/bank10-maps"; mkdir -p "$BCCORPUS/notes" "$BCMAPS"
  printf '# n\ncontent\n' > "$BCCORPUS/notes/a.md"
  bank_write_cache 10
  out=$( bank_run bankctl "$BCCORPUS" "$BCMAPS" ); rc=$?
  if [ "$rc" -eq 0 ] && [ -f "$BCCORPUS/graphify-out/graph.json" ]; then
    pass "T-bank-skip control: the same fixture at 10 % runs and promotes graph.json (the 85 % causes the skip)"
  else
    fail "T-bank-skip control 10 % fixture should run rc=0 and promote graph.json (rc=$rc): $out"
  fi
fi

GLBIN="$WS/gl-bin"; mkdir -p "$GLBIN"
cat > "$GLBIN/graphify" <<'STUB'
#!/usr/bin/env bash
target=""
if [ "$1" = "cluster-only" ]; then target="$2"; else target="$1"; fi
if [ "$2" = "--update" ]; then
  ( cd "$target" && find . -type f -name '*.md' | sort ) > "$GL_LISTING"
fi
mkdir -p "$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "$target/graphify-out/graph.json"
cp "$GL_REPORT" "$target/graphify-out/GRAPH_REPORT.md"
exit 0
STUB
chmod +x "$GLBIN/graphify"
export GL_REPORT="$WS/gl-report.md"; printf '%s\n' "$REPORT_FIXTURE" > "$GL_REPORT"
GLCORPUS="$WS/glcorpus"; GLMAPS="$WS/glmaps"; mkdir -p "$GLMAPS"
git_corpus "$GLCORPUS"
mkdir -p "$GLCORPUS/docs"
printf '# two\n' > "$GLCORPUS/docs/two.md"
printf 'ignored/\n' > "$GLCORPUS/.gitignore"
git -C "$GLCORPUS" add -A >/dev/null 2>&1
git -C "$GLCORPUS" commit -qm two >/dev/null 2>&1
printf '# untracked\n' > "$GLCORPUS/untracked.md"
mkdir -p "$GLCORPUS/ignored"; printf '# ignored\n' > "$GLCORPUS/ignored/ig.md"
export GL_LISTING="$WS/gl-listing.txt"
out=$( GRAPHIFY_MAP_BIN="$GLBIN/graphify" PATH="$GLBIN:$PATH" \
  bash "$SCRIPT" --name glt --corpus-root "$GLCORPUS" --backend claude-cli \
  --maps-dir "$GLMAPS" --title "GL Map" --slug gl-map --corpus-tag gl 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T-gitcorpus run exit 0 (got $rc): $out"
want=$(printf './docs/two.md\n./tracked.md\n')
got=$(cat "$GL_LISTING" 2>/dev/null)
[ "$got" = "$want" ] && pass "T-gitcorpus git corpus copies only tracked markdown" \
  || fail "T-gitcorpus expected only tracked files, got: $got"
GNCORPUS="$WS/gncorpus"; GNMAPS="$WS/gnmaps"; mkdir -p "$GNCORPUS/sub" "$GNMAPS"
printf '# a\n' > "$GNCORPUS/a.md"; printf '# b\n' > "$GNCORPUS/sub/b.md"
out=$( GRAPHIFY_MAP_BIN="$GLBIN/graphify" PATH="$GLBIN:$PATH" \
  bash "$SCRIPT" --name gnt --corpus-root "$GNCORPUS" --backend claude-cli \
  --maps-dir "$GNMAPS" --title "GN Map" --slug gn-map --corpus-tag gn 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T-gitcorpus non-git run exit 0 (got $rc): $out"
want=$(printf './a.md\n./sub/b.md\n')
got=$(cat "$GL_LISTING" 2>/dev/null)
[ "$got" = "$want" ] && pass "T-gitcorpus non-git corpus still copies its markdown" \
  || fail "T-gitcorpus non-git expected a.md and sub/b.md, got: $got"
BSDAWK_BIN="$WS/bsdawk-bin"; mkdir -p "$BSDAWK_BIN"
printf '%s\n' '#!/usr/bin/env bash' \
  'args=(); for a in "$@"; do case "$a" in RS=\\0|ORS=\\0) a="${a%%=*}=" ;; esac; args+=("$a"); done' \
  "exec \"$(command -v awk)\" \"\${args[@]}\"" > "$BSDAWK_BIN/awk"
chmod +x "$BSDAWK_BIN/awk"
: > "$GL_LISTING"
out=$( GRAPHIFY_MAP_BIN="$GLBIN/graphify" PATH="$BSDAWK_BIN:$GLBIN:$PATH" \
  bash "$SCRIPT" --name glb --corpus-root "$GLCORPUS" --backend claude-cli \
  --maps-dir "$GLMAPS" --title "GL Map" --slug gl-map --corpus-tag gl 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T-gitcorpus-bsdawk run exit 0 (got $rc): $out"
want=$(printf './docs/two.md\n./tracked.md\n')
got=$(cat "$GL_LISTING" 2>/dev/null)
[ "$got" = "$want" ] && pass "T-gitcorpus-bsdawk a BSD-awk host still copies only tracked markdown" \
  || fail "T-gitcorpus-bsdawk expected only tracked files, got: $got"
GSCORPUS="$WS/gscorpus"; GSMAPS="$WS/gsmaps"; mkdir -p "$GSMAPS"
git_corpus "$GSCORPUS"
SOHNAME="$(printf 'x\001y.md')"
printf '# soh\n' > "$GSCORPUS/$SOHNAME"
git -C "$GSCORPUS" add -A >/dev/null 2>&1
git -C "$GSCORPUS" commit -qm soh >/dev/null 2>&1
printf '# untracked tail\n' > "$GSCORPUS/y.md"
: > "$GL_LISTING"
out=$( GRAPHIFY_MAP_BIN="$GLBIN/graphify" PATH="$GLBIN:$PATH" \
  bash "$SCRIPT" --name gst --corpus-root "$GSCORPUS" --backend claude-cli \
  --maps-dir "$GSMAPS" --title "GS Map" --slug gs-map --corpus-tag gs 2>&1 ); rc=$?
[ "$rc" -eq 0 ] || fail "T-gitcorpus-soh run exit 0 (got $rc): $out"
want=$(printf './tracked.md\n./%s\n' "$SOHNAME")
got=$(cat "$GL_LISTING" 2>/dev/null)
[ "$got" = "$want" ] && pass "T-gitcorpus-soh a tracked name with byte 0x01 does not admit an untracked tail" \
  || fail "T-gitcorpus-soh expected tracked.md and the 0x01 name only, got: $(printf '%s' "$got" | od -c | head -5)"

MGBIN="$WS/mg-bin"; mkdir -p "$MGBIN"
cat > "$MGBIN/graphify" <<'STUB'
#!/usr/bin/env bash
case "$1" in --version) echo "0.9.0"; exit 0 ;; esac
target=""
if [ "$1" = "cluster-only" ]; then target="$2"; else target="$1"; fi
mkdir -p "$target/graphify-out"
python3 - "$target" <<'PY'
import json, os, sys
root = sys.argv[1]
nodes = []
for d, ds, fs in os.walk(root):
    ds[:] = [x for x in ds if x != "graphify-out"]
    for f in sorted(fs):
        if f.endswith(".md"):
            rel = os.path.relpath(os.path.join(d, f), root).replace(os.sep, "/")
            cached = os.path.join(root, "graphify-out", "cache", "semantic", rel + ".json")
            if os.path.isfile(cached):
                nodes.extend(json.load(open(cached))["nodes"])
                continue
            nodes.append({"id": "sem-%s" % rel, "label": "sem %s" % rel, "source_file": rel})
json.dump({"nodes": nodes, "links": []}, open(os.path.join(root, "graphify-out", "graph.json"), "w"))
PY
cp "$GL_REPORT" "$target/graphify-out/GRAPH_REPORT.md"
exit 0
STUB
chmod +x "$MGBIN/graphify"
mg_corpus() {
  git_corpus "$1"
  printf 'x = 1\n' > "$1/code.py"; git -C "$1" add code.py >/dev/null 2>&1
  git -C "$1" -c core.hooksPath=/dev/null commit -qm code >/dev/null 2>&1
  mkdir -p "$1/graphify-out"
  python3 - "$1/graphify-out/graph.json" "$2" "$3" <<'PY'
import json, sys
na, ns = int(sys.argv[2]), int(sys.argv[3])
nodes = [{"id": "ast-%d" % i, "label": "fn%d" % i, "source_file": "code.py", "_origin": "ast"} for i in range(na)]
nodes += [{"id": "old-sem-%d" % i, "label": "old %d" % i, "source_file": "tracked.md", "_origin": "semantic"} for i in range(ns)]
json.dump({"nodes": nodes, "links": []}, open(sys.argv[1], "w"))
PY
}
mg_count() { python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["nodes"]))' "$1" 2>/dev/null; }
mg_has() { python3 -c 'import json,sys; print(int(sys.argv[2] in {n["id"] for n in json.load(open(sys.argv[1]))["nodes"]}))' "$1" "$2" 2>/dev/null; }
mg_run() {
  local name="$1" corpus="$2"; shift 2
  GRAPHIFY_MAP_BIN="$MGBIN/graphify" PATH="$MGBIN:$PATH" \
    bash "$SCRIPT" --name "$name" --corpus-root "$corpus" --backend claude-cli "$@" \
    --maps-dir "$MGMAPS" --title "$name Map" --slug "$name-map" --corpus-tag "$name" 2>&1
}
MGMAPS="$WS/mg-maps"; mkdir -p "$MGMAPS"
MGC="$WS/mg-corpus"; mg_corpus "$MGC" 30 2
printf '# two\n' > "$MGC/two.md"; git -C "$MGC" add two.md >/dev/null 2>&1
git -C "$MGC" -c core.hooksPath=/dev/null commit -qm two >/dev/null 2>&1
out=$(mg_run mgt "$MGC" --merge-into-live); rc=$?
n=$(mg_count "$MGC/graphify-out/graph.json")
{ [ "$rc" -eq 0 ] && [ "${n:-0}" -ge 32 ]; } \
  && pass "T-merge himmel shape merges into the live graph (rc 0, nodes 32 -> $n)" \
  || fail "T-merge expected rc 0 and nodes >= 32 (rc=$rc nodes=${n:-?}): $out"
[ "$(mg_has "$MGC/graphify-out/graph.json" ast-0)" = 1 ] && pass "T-merge AST nodes survive" || fail "T-merge AST node ast-0 lost"
[ "$(mg_has "$MGC/graphify-out/graph.json" sem-two.md)" = 1 ] && pass "T-merge new semantic node for two.md is present" || fail "T-merge sem-two.md missing"
[ "$(mg_has "$MGC/graphify-out/graph.json" old-sem-0)" = 0 ] && pass "T-merge re-extracted file's stale semantic node is replaced" || fail "T-merge old-sem-0 still present"
[ -f "$MGC/graphify-out/semantic-manifest.json" ] && pass "T-merge semantic manifest stamped" || fail "T-merge semantic-manifest.json missing"

MGE="$WS/mg-evict"; mg_corpus "$MGE" 30 3
printf '# two\n' > "$MGE/two.md"; git -C "$MGE" add two.md
git -C "$MGE" -c core.hooksPath=/dev/null commit -qm two
MGCACHE="$MGE/graphify-out/cache"; mkdir -p "$MGCACHE/semantic" "$MGCACHE/semantic-r1"
printf '%s\n' '{"nodes":[{"id":"cached-one","label":"one","source_file":"tracked.md"}]}' > "$MGCACHE/semantic/tracked.md.json"
printf '%s\n' '{"nodes":[{"id":"cached-two","label":"two","source_file":"two.md"}]}' > "$MGCACHE/semantic/two.md.json"
cp "$MGCACHE/semantic/tracked.md.json" "$MGCACHE/semantic-r1/tracked.md.json"
chmod 700 "$MGCACHE"
out=$(mg_run mge "$MGE" --merge-into-live); rc=$?
[ -n "$(find "$MGCACHE" -maxdepth 0 -perm 700)" ] \
  && pass "T-merge a private cache folder stays private" \
  || fail "T-merge the cache folder lost its mode (rc=$rc)"
{ [ "$rc" -eq 0 ] && grep -qF 'REFUSED tracked.md' <<<"$out" && [ ! -e "$MGCACHE/semantic/tracked.md.json" ] \
  && [ -s "$MGCACHE/semantic/two.md.json" ] && [ -s "$MGCACHE/semantic-r1/tracked.md.json" ] \
  && [ "$(mg_has "$MGE/graphify-out/graph.json" old-sem-0)" = 1 ]; } \
  && pass "T-merge evicts only the refused reading and keeps the old nodes" \
  || fail "T-merge expected only tracked.md evicted (rc=$rc): $out"
out=$(mg_run mge "$MGE" --merge-into-live); rc=$?
{ [ "$rc" -eq 0 ] && grep -qF 'ACCEPTED tracked.md' <<<"$out" \
  && [ "$(mg_has "$MGE/graphify-out/graph.json" sem-tracked.md)" = 1 ] \
  && [ "$(mg_has "$MGE/graphify-out/graph.json" cached-two)" = 1 ]; } \
  && pass "T-merge accepts a fresh shorter reading and reuses the accepted cache entry" \
  || fail "T-merge expected a fresh reading of tracked.md only (rc=$rc): $out"

mkdir -p "$MGC/fixtures"; printf '# fx\n' > "$MGC/fixtures/x.md"; git -C "$MGC" add fixtures/x.md >/dev/null 2>&1
git -C "$MGC" -c core.hooksPath=/dev/null commit -qm fixtures >/dev/null 2>&1
out=$(mg_run mgt "$MGC" --merge-into-live); rc=$?
out2=$(mg_run mgt "$MGC" --merge-into-live); rc2=$?
{ [ "$rc" -eq 0 ] && [ "$rc2" -eq 0 ] && [ "$(mg_has "$MGC/graphify-out/graph.json" sem-fixtures/x.md)" = 0 ]; } \
  && pass "T-merge a skip-dir file's node does not enter the live graph (two runs)" \
  || fail "T-merge fixtures node landed in the live graph (rc=$rc/$rc2): $out $out2"

MGV="$WS/mg-vault"; mkdir -p "$MGV/notes"; printf '# n\n' > "$MGV/notes/a.md"
out=$(mg_run mgv "$MGV"); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(mg_count "$MGV/graphify-out/graph.json")" = 1 ] && [ ! -f "$MGV/graphify-out/semantic-manifest.json" ]; } \
  && pass "T-merge control: vault shape still plain-promotes (1 node, no semantic manifest)" \
  || fail "T-merge control vault promote (rc=$rc): $out"
mkdir -p "$MGV/graphify-out/cache"; chmod 700 "$MGV/graphify-out/cache"
out=$(mg_run mgv "$MGV"); rc=$?
{ [ "$rc" -eq 0 ] && [ -n "$(find "$MGV/graphify-out/cache" -maxdepth 0 -perm 700)" ]; } \
  && pass "T-merge a plain refresh keeps a private cache folder private" \
  || fail "T-merge a plain refresh lost the cache folder mode (rc=$rc): $out"

MGR="$WS/mg-refused"; mg_corpus "$MGR" 30 2
out=$(mg_run mgr "$MGR"); rc=$?
{ [ "$rc" -ne 0 ] && grep -q "staged graph is below" <<<"$out" && [ "$(mg_count "$MGR/graphify-out/graph.json")" = 32 ]; } \
  && pass "T-merge without the flag the shrink guard refuses an md-only graph and keeps the live one" \
  || fail "T-merge no-flag expected the shrink-guard refusal (rc=$rc): $out"

MGS="$WS/mg-shrunk"; mg_corpus "$MGS" 5 3
MGS_CACHE="$MGS/graphify-out/cache/semantic"
mkdir -p "$MGS_CACHE"
printf '%s\n' '{"nodes":[{"id":"cached-one","label":"one","source_file":"tracked.md"}]}' > "$WS/mgs-original.json"
cp "$WS/mgs-original.json" "$MGS_CACHE/tracked.md.json"
python3 - "$MGS/graphify-out" <<'PY2'
import json, os, sys
d = sys.argv[1]; p = os.path.join(d, "graph.json"); g = json.load(open(p))
g["nodes"] += [{"id": "gone-%d" % i, "label": "g", "source_file": "gone-notes", "_origin": "semantic"} for i in range(60)]
json.dump(g, open(p, "w"))
json.dump({"version": 1, "files": {"gone-notes": "x"}}, open(os.path.join(d, "semantic-manifest.json"), "w"))
PY2
out=$(mg_run mgs "$MGS" --merge-into-live); rc=$?
{ [ "$rc" -ne 0 ] && grep -q "staged graph is below" <<<"$out" && [ "$(mg_count "$MGS/graphify-out/graph.json")" = 68 ]; } \
  && pass "T-merge a genuinely shrunken merge result still trips the shrink guard" \
  || fail "T-merge shrunk expected the shrink-guard refusal with the live graph kept (rc=$rc nodes=$(mg_count "$MGS/graphify-out/graph.json")): $out"

{ [ "$rc" -eq 2 ] && grep -qF 'REFUSED tracked.md' <<<"$out" && grep -qF 'staged graph is below' <<<"$out" \
  && cmp -s "$WS/mgs-original.json" "$MGS_CACHE/tracked.md.json"; } \
  && pass "T-merge a refused promotion keeps the live cache entry for the refused file" \
  || fail "T-merge expected the live cache unchanged after promotion refusal (rc=$rc): $out"

PAC="$WS/pa-corpus"; mg_corpus "$PAC" 30 2
cp "$PAC/graphify-out/graph.json" "$PAC/graphify-out/.graph.pre-ast.json"
cp "$PAC/graphify-out/graph.json" "$WS/pa.orig"
out=$(mg_run pat "$PAC" --merge-into-live); rc=$?
{ [ "$rc" -eq 2 ] && cmp -s "$WS/pa.orig" "$PAC/graphify-out/graph.json" && [ ! -e "$PAC/graphify-out/.promote.lock" ]; } \
  && pass "T-pre-ast a leftover snapshot refuses the merge, graph.json byte-identical" \
  || fail "T-pre-ast expected rc 2 and an unchanged graph (rc=$rc nodes=$(mg_count "$PAC/graphify-out/graph.json")): $out"
{ grep -qF "graphify-out/.graph.pre-ast.json" <<<"$out" && grep -qF "ast-update.sh" <<<"$out"; } \
  && pass "T-pre-ast names the snapshot and the recovery command" || fail "T-pre-ast message: $out"
out=$(mg_run pat "$PAC"); rc=$?
{ [ "$rc" -eq 2 ] && grep -qF ".graph.pre-ast.json" <<<"$out" && cmp -s "$WS/pa.orig" "$PAC/graphify-out/graph.json"; } \
  && pass "T-pre-ast a plain promote is refused too" || fail "T-pre-ast plain promote (rc=$rc): $out"
rm -f "$PAC/graphify-out/.graph.pre-ast.json"
out=$(mg_run pat "$PAC" --merge-into-live); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(mg_has "$PAC/graphify-out/graph.json" ast-0)" = 1 ] && [ "$(mg_has "$PAC/graphify-out/graph.json" sem-tracked.md)" = 1 ]; } \
  && pass "T-pre-ast negative control: with no snapshot the same refresh merges as before" \
  || fail "T-pre-ast control (rc=$rc): $out"

sc_stamp() { python3 -c 'import hashlib,sys; print(hashlib.sha256("\n".join(sorted(set(sys.argv[1:]))).encode("utf-8")).hexdigest())' "$@"; }
sc_corpus() {
  local d="$1" nf="$2" pn="$3" i
  mkdir -p "$d/notes" "$d/sessions" "$d/graphify-out"
  for i in $(seq 1 "$nf"); do printf '# n%s\n' "$i" > "$d/notes/n$i.md"; done
  for i in 1 2 3 4; do printf '# s%s\n' "$i" > "$d/sessions/s$i.md"; done
  printf 'sessions\n' > "$d/.graphify-corpus-ignore"
  python3 - "$d/graphify-out/graph.json" "$pn" <<'PY'
import json, sys
pn = int(sys.argv[2])
nodes = [{"id": "n%d" % i, "label": "n%d" % i, "source_file": "notes/n%d.md" % i} for i in range(1, pn + 1)]
nodes += [{"id": "s%d" % i, "label": "s%d" % i, "source_file": "sessions/s%d.md" % i} for i in range(1, 5)]
json.dump({"nodes": nodes, "links": []}, open(sys.argv[1], "w"))
PY
}
SCP="$WS/sc-pos"; sc_corpus "$SCP" 6 6
out=$(mg_run scp "$SCP"); rc=$?
{ [ "$rc" -eq 0 ] && [ "$(mg_count "$SCP/graphify-out/graph.json")" = 6 ]; } \
  && pass "T-scope a deliberate ignore addition that drops 40 percent promotes (10 -> 6 nodes)" \
  || fail "T-scope positive expected rc 0 and 6 nodes (rc=$rc nodes=$(mg_count "$SCP/graphify-out/graph.json")): $out"
grep -q "area sessions: nodes 4 -> 0" <<<"$out" \
  && pass "T-scope the per-area drop is logged" || fail "T-scope per-area drop line missing: $out"
[ "$(cat "$SCP/graphify-out/.graphify_scope_hash" 2>/dev/null)" = "$(sc_stamp sessions)" ] \
  && pass "T-scope the promote stamps the hash of the effective ignore rules" || fail "T-scope scope hash stamp missing or wrong"

sc_corpus "$SCP" 6 12; sc_stamp sessions > "$SCP/graphify-out/.graphify_scope_hash"
out=$(mg_run scp "$SCP"); rc=$?
{ [ "$rc" -ne 0 ] && grep -q "staged graph is below" <<<"$out" && [ "$(mg_count "$SCP/graphify-out/graph.json")" = 16 ]; } \
  && pass "T-scope the in-scope relief is once: with the stamp current a 12 -> 6 loss is refused" \
  || fail "T-scope once expected the shrink-guard refusal (rc=$rc): $out"

SCN="$WS/sc-neg"; sc_corpus "$SCN" 6 6; sc_stamp sessions > "$SCN/graphify-out/.graphify_scope_hash"
out=$(mg_run scn "$SCN"); rc=$?
{ [ "$rc" -ne 0 ] && grep -q "staged graph is below" <<<"$out" && [ "$(mg_count "$SCN/graphify-out/graph.json")" = 10 ]; } \
  && pass "T-scope control: the same drop with no rule change is refused and the live graph kept" \
  || fail "T-scope control expected the shrink-guard refusal (rc=$rc): $out"

SCL="$WS/sc-loss"; sc_corpus "$SCL" 3 6
out=$(mg_run scl "$SCL"); rc=$?
{ [ "$rc" -ne 0 ] && grep -q "staged graph is below" <<<"$out" && [ "$(mg_count "$SCL/graphify-out/graph.json")" = 10 ]; } \
  && pass "T-scope control: a rule change still refuses a loss among the in-scope sources" \
  || fail "T-scope in-scope loss expected the shrink-guard refusal (rc=$rc): $out"

RBIN="$WS/rbin"; mkdir -p "$RBIN"
cat > "$RBIN/graphify" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = "--version" ]; then echo "graphify 0.0.0"; exit 0; fi
if [ "$1" = "cluster-only" ]; then
  mkdir -p "$2/graphify-out"
  printf '%s\n' "$STUB_REPORT" > "$2/graphify-out/GRAPH_REPORT.md"
  exit 0
fi
target="$1"
mkdir -p "$target/graphify-out/cache"
todo=()
while IFS= read -r p; do
  [ -e "$target/graphify-out/cache/${p//\//__}.json" ] || todo+=("$p")
done < <( cd "$target" && find . -type f -name '*.md' -not -path './graphify-out/*' | sed 's|^\./||' | LC_ALL=C sort )
echo "target-notes ${#todo[@]}" >> "$STUB_PASSES"
m=${#todo[@]}; k=0
for p in "${todo[@]}"; do
  sleep 0.3
  echo "$p" >> "$STUB_CALLS"
  printf '{}' > "$target/graphify-out/cache/${p//\//__}.json"
  k=$((k+1))
  case "$target" in *graphify-recent-*) [ -z "${STUB_CKPT_FAIL:-}" ] || echo "[graphify] incremental cache checkpoint failed: stub" >&2 ;; esac
  echo "[graphify extract] chunk $k/$m done" >&2
done
printf '{"nodes":[],"links":[]}' > "$target/graphify-out/graph.json"
exit 0
STUB
chmod +x "$RBIN/graphify"
export STUB_REPORT="$REPORT_FIXTURE" STUB_CALLS="$WS/recent-calls.log" STUB_PASSES="$WS/recent-passes.log"
RCORPUS="$WS/recentvault"; RMAPS="$RCORPUS/60-Maps"; RSP="$WS/recent-scratch"
recent_corpus() {
  rm -rf "$RCORPUS" "$RSP"; mkdir -p "$RCORPUS/notes" "$RMAPS" "$RSP"; rm -f "$STUB_CALLS" "$STUB_PASSES"
  local n
  for n in a b c; do printf '# %s\nbacklog\n' "$n" > "$RCORPUS/notes/$n.md"; touch_ago 2592000 "$RCORPUS/notes/$n.md"; done
  for n in $1; do printf '# %s\nchanged\n' "$n" > "$RCORPUS/notes/$n.md"; done
}
recent_run() {
  env -u GRAPHIFY_SECONDS_PER_CHUNK GRAPHIFY_MAX_CHUNKS_PER_RUN="$1" GRAPHIFY_MAP_BIN="$RBIN/graphify" PATH="$RBIN:$PATH" \
    bash "$SCRIPT" --name recent --corpus-root "$RCORPUS" --backend claude --maps-dir "$RMAPS" \
    --title "Recent Map" --slug recent-map --corpus-tag recent --scratch "$RSP" 2>&1
}
recent_calls() { tr '\n' ' ' < "$STUB_CALLS" 2>/dev/null; }
recent_cached() { ( cd "$RCORPUS/graphify-out/cache" 2>/dev/null && printf '%s ' *.json ); }

echo "T-recent: a backlog plus one note changed this week, cap 1 -> the changed note is the first chunk"
recent_corpus "z"
out=$(recent_run 1); rc=$?
[ "$(recent_calls)" = "notes/z.md " ] \
  && pass "T-recent the only chunk of the capped run is the changed note, not the alphabetically first backlog note" \
  || fail "T-recent the first chunk should be notes/z.md alone, extracted: $(recent_calls)"
[ "$rc" -eq 4 ] && pass "T-recent the run stops at its cap (exit 4)" || fail "T-recent should exit 4 (got $rc): $out"
[ "$(recent_cached)" = "notes__z.md.json " ] \
  && pass "T-recent only the changed note is cached" || fail "T-recent cache should hold only notes__z.md.json: $(recent_cached)"
[ ! -e "$RCORPUS/graphify-out/graph.json" ] && pass "T-recent nothing partial was promoted" || fail "T-recent a partial graph.json was promoted"
[ -z "$(ls -d "$RSP"/graphify-recent-* 2>/dev/null)" ] && pass "T-recent the pre-pass scratch corpus is removed" || fail "T-recent a pre-pass scratch corpus was left behind"

echo "T-recent control: no note changed this week -> the order is unchanged and there is no pre-pass"
recent_corpus ""
out=$(recent_run 1); rc=$?
[ "$(recent_calls)" = "notes/a.md " ] \
  && pass "T-recent control the first chunk is the alphabetically first backlog note" || fail "T-recent control expected notes/a.md alone, got: $(recent_calls)"
[ "$(wc -l < "$STUB_PASSES")" -eq 1 ] && pass "T-recent control graphify ran once (no pre-pass)" || fail "T-recent control expected one graphify pass: $(tr '\n' ';' < "$STUB_PASSES")"

echo "T-recent control: every note changed this week -> there is no recent subset, so no pre-pass"
recent_corpus "z"
touch "$RCORPUS/notes/a.md" "$RCORPUS/notes/b.md" "$RCORPUS/notes/c.md"
out=$(recent_run 1); rc=$?
[ "$(recent_calls)" = "notes/a.md " ] && [ "$(wc -l < "$STUB_PASSES")" -eq 1 ] \
  && pass "T-recent control all-recent corpus runs once in the sorted order" || fail "T-recent control all-recent expected one pass starting at notes/a.md, got: $(recent_calls) passes: $(tr '\n' ';' < "$STUB_PASSES")"

echo "T-recent control: the changed note already has a cache entry -> the order is unchanged"
recent_corpus "z"
mkdir -p "$RCORPUS/graphify-out/cache"; printf '{}' > "$RCORPUS/graphify-out/cache/notes__z.md.json"
out=$(recent_run 1); rc=$?
[ "$(recent_calls)" = "notes/a.md " ] \
  && pass "T-recent control a cached changed note is not served again; the backlog goes on" || fail "T-recent control expected notes/a.md alone, got: $(recent_calls)"

echo "T-recent ckpt: a failed checkpoint in the pre-pass keeps the later cap stop from reading as resumable"
recent_corpus "z"
out=$(STUB_CKPT_FAIL=1 recent_run 2); rc=$?
[ "$rc" -eq 2 ] && grep -q 'NOT resumable' <<<"$out" \
  && pass "T-recent ckpt the cap stop fails (exit 2) instead of claiming the pre-pass chunks were kept" || fail "T-recent ckpt expected exit 2 with NOT resumable (got $rc): $out"

echo "T-recent cap: both passes count against the one cap"
recent_corpus "y z"
out=$(recent_run 3); rc=$?
[ "$(recent_calls)" = "notes/y.md notes/z.md notes/a.md " ] \
  && pass "T-recent cap 3 = two changed notes then one backlog note" || fail "T-recent cap 3 expected y z a, got: $(recent_calls)"
[ "$rc" -eq 4 ] && pass "T-recent cap 3 stops at exit 4" || fail "T-recent cap 3 should exit 4 (got $rc): $out"
grep -q 'chunk cap 3 reached' <<<"$out" && pass "T-recent the stop reports the total across both passes" || fail "T-recent expected 'chunk cap 3 reached': $out"
recent_corpus "y z"
out=$(recent_run 2); rc=$?
[ "$(recent_calls)" = "notes/y.md notes/z.md " ] && [ "$rc" -eq 4 ] \
  && pass "T-recent cap 2 spent entirely by the changed notes: no full-run chunk starts (exit 4)" || fail "T-recent cap 2 expected y z and exit 4, got: $(recent_calls) rc=$rc"
recent_corpus "x y z"
out=$(recent_run 2); rc=$?
[ "$(recent_calls)" = "notes/x.md notes/y.md " ] && [ "$rc" -eq 4 ] \
  && pass "T-recent cap 2 with three changed notes stops inside the pre-pass (exit 4)" || fail "T-recent cap 2 with x y z expected x y and exit 4, got: $(recent_calls) rc=$rc"

echo "T-adopter-skip: the install marker no longer decides; the graph role does"
ADCORPUS="$WS/adopter-corpus"; ADMAPS="$WS/adopter-maps"; mkdir -p "$ADMAPS"
git_corpus "$ADCORPUS"
AD_BUILD=$(git -C "$ADCORPUS" rev-parse HEAD)
for ad_i in 1 2 3; do
  printf '# c%s\n' "$ad_i" > "$ADCORPUS/c$ad_i.md"
  git -C "$ADCORPUS" add -A >/dev/null 2>&1
  git -C "$ADCORPUS" -c core.hooksPath=/dev/null commit -qm "c$ad_i" >/dev/null 2>&1
done
mkdir -p "$ADCORPUS/graphify-out"
ad_run() {
  printf '%s\n' "$1" > "$ADCORPUS/graphify-out/.graphify_published"
  printf '{}\n' > "$ADCORPUS/graphify-out/manifest.json"
  : > "$WS/adopter-calls.log"
  GRAPHIFY_CALL_LOG="$WS/adopter-calls.log" GRAPHIFY_MAP_BIN="$BIN/graphify" bash "$SCRIPT" --name adopter \
    --corpus-root "$ADCORPUS" --backend claude-cli --maps-dir "$ADMAPS" --title "Adopter" --slug adopter-map 2>&1
}
AD_CFG="$HERMETIC_HOME/.himmel/config.json"
AD_UNKNOWN="refresh-graph-map: no graph choice, and the subscription usage check answered BANK-UNKNOWN; semantic pass skipped (graphify-out left untouched)"
ad_refused() {
  if [ "$rc" -eq 3 ] && [ ! -s "$WS/adopter-calls.log" ] && grep -qF "$AD_UNKNOWN" <<< "$out" \
     && [ "$(alert_lines)" -eq 1 ] && [ "$(alert_sends)" -eq 1 ]; then
    pass "T-adopter-skip $1"
  else
    fail "T-adopter-skip $1 expected rc=3, no call, the BANK-UNKNOWN line, one alert (rc=$rc, alerts=$(alert_lines)/$(alert_sends)): $out"
  fi
}
ad_cause() {
  if [ "$rc" -eq 3 ] && [ ! -s "$WS/adopter-calls.log" ] && grep -qF "graph config unreadable (cause=$2)" <<< "$out" \
     && ! grep -q 'usage check' <<< "$out" && [ "$(alert_lines)" -eq 0 ]; then
    pass "T-adopter-skip $1"
  else
    fail "T-adopter-skip $1 expected rc=3, no call and only the cause=$2 line (rc=$rc): $out"
  fi
}
ad_cfg_run() { alert_reset; out=$( PATH="${1:-$PATH}" ad_run "$AD_BUILD" ); rc=$?; }
rm -f "$AD_CFG"; ad_cfg_run
ad_refused "(a) a fresh installed graph on an adopter with no graph choice: the usage check refuses, rc=3, no call, one alert"
pub_home "$HERMETIC_HOME"; ad_cfg_run
if [ "$rc" -eq 0 ] && [ -s "$WS/adopter-calls.log" ] && ! grep -q "installed published graph" <<< "$out"; then
  pass "T-adopter-skip (b) the publisher (graphify.semantic_api_ok true) keeps its semantic row with a fresh marker"
else
  fail "T-adopter-skip (b) expected rc=0 and a graphify call (rc=$rc): $out"
fi
printf '{"graphify":{"semantic_api_ok":false}}\n' > "$AD_CFG"; ad_cfg_run
ad_refused "(d5) a valid config that is not the publisher"
printf '{}\n' > "$AD_CFG"; ad_cfg_run
ad_refused "(d11) an empty JSON object"
printf '{"graphify":{"semantic_api_ok":false}}\n' > "$AD_CFG"
NOJQ_BIN="$WS/nojq-bin"; mkdir -p "$NOJQ_BIN"
for ad_dir in $(printf '%s' "$PATH" | tr ':' ' '); do
  for ad_tool in "$ad_dir"/*; do
    [ -x "$ad_tool" ] && [ "${ad_tool##*/}" != jq ] && ln -sf "$ad_tool" "$NOJQ_BIN/${ad_tool##*/}" 2>/dev/null
  done
done
ad_cfg_run "$NOJQ_BIN"
ad_refused "(d3) a non-publisher config on a host with no jq reads adopter (the role runs on node)"
rm -f "$AD_CFG"; printf '{"graphify":{"semantic_api_ok":true}}\n' > "$WS/adopter-real-config.json"
ln -s "$WS/adopter-real-config.json" "$AD_CFG"; ad_cfg_run
ad_cause "(d1) a symlinked config is unreadable" symlink
rm -f "$AD_CFG"; printf 'this is not json\n' > "$AD_CFG"; ad_cfg_run
ad_cause "(d2) a non-JSON config is unreadable" not-json
: > "$AD_CFG"; ad_cfg_run
ad_cause "(d8) an empty config is unreadable" empty
printf '[]\n' > "$AD_CFG"; ad_cfg_run
ad_cause "(d9) a config that is JSON but not an object is unreadable" not-json
printf '{"graphify":"x"}\n' > "$AD_CFG"; ad_cfg_run
ad_cause "(d10) a config whose graphify key is not an object is unreadable" graphify-shape
SLOWNODE_BIN="$WS/slownode-bin"; mkdir -p "$SLOWNODE_BIN"
cat > "$SLOWNODE_BIN/node" <<SLOWNODE
#!/usr/bin/env bash
if [ "\$2" = check ]; then
  "$(command -v node)" "\$@" | while IFS= read -r sn_line; do
    printf '%s\n' "\$sn_line" || exit 1
    case "\$sn_line" in 'graph config unreadable'*) sleep 0.4 ;; esac
  done
else exec "$(command -v node)" "\$@"; fi
SLOWNODE
chmod +x "$SLOWNODE_BIN/node"
ad_cfg_run "$SLOWNODE_BIN:$PATH"
ad_cause "(d15) the cause line survives a check that is still writing when the reader has its line" graphify-shape
printf '{"graphify":{"semantic_api_ok":true}}\n' > "$AD_CFG"; chmod 000 "$AD_CFG"
if [ -r "$AD_CFG" ]; then
  skip "T-adopter-skip (d4) an unreadable config (this user reads a mode-000 file)"
else
  ad_cfg_run; ad_cause "(d4) an unreadable config" mode
fi
chmod 600 "$AD_CFG" 2>/dev/null; rm -f "$AD_CFG"; pub_home "$HERMETIC_HOME"

echo "T-adopter-skip (d13, d14): an unreadable config alerts under its own worker, a readable run clears it"
export HIMMEL_CONFIG_DIR="$HERMETIC_HOME/.himmel" HIMMEL_CONFIG_AUDIT_DIR="$HERMETIC_HOME/.himmel/state/config-audit"
GCJS="$HERE/../himmelctl/lib/graph-choices.js"
gcu_lines() { if [ -f "$CADENCE_ALERT_FILE" ]; then grep -c ' graph-config-unreadable ' "$CADENCE_ALERT_FILE" || true; else echo 0; fi; }
printf 'sk-ant-api03-d13-planted-key {\n' > "$AD_CFG"; ad_cfg_run
d13_cause="$(node "$GCJS" alert-lines not-json | sed -n 1p)"; d13_fix="$(node "$GCJS" alert-lines not-json | sed -n 2p)"
if [ "$rc" -eq 3 ] && [ ! -s "$WS/adopter-calls.log" ] && [ "$(gcu_lines)" -eq 1 ] && grep -q ' graph-config-unreadable not-json ' "$CADENCE_ALERT_FILE" \
   && [ -n "$d13_cause" ] && grep -qF -- "$d13_cause" "$ALERT_SENT" && grep -qF -- "$d13_fix" "$ALERT_SENT"; then
  pass "T-adopter-skip (d13) a not-json config: rc=3, no graphify call, one alert line, the sender holds the fixed cause and fix lines"
else
  fail "T-adopter-skip (d13) expected rc=3, no call, one graph-config-unreadable not-json line and the fixed lines in the sender argument (rc=$rc, lines=$(gcu_lines)): $out"
fi
if grep -q 'sk-ant' <<< "$out$(cat "$CADENCE_ALERT_FILE" "$ALERT_SENT" 2>/dev/null)"; then fail "T-adopter-skip (d13) a key-shaped byte of the config reached the output or an alert"; else pass "T-adopter-skip (d13) no key-shaped byte reaches the output or an alert"; fi
pub_home "$HERMETIC_HOME"; mkdir -p "$CADENCE_ALERT_DEDUPE_DIR"; : > "$CADENCE_ALERT_DEDUPE_DIR/graph-config-unreadable.planted-sentinel"
out=$(ad_run "$AD_BUILD"); rc=$?
if [ "$rc" -eq 0 ] && [ ! -e "$CADENCE_ALERT_DEDUPE_DIR/graph-config-unreadable.planted-sentinel" ]; then pass "T-adopter-skip (d13) a readable run clears the graph-config-unreadable sentinel"; else fail "T-adopter-skip (d13) the sentinel survived a readable run (rc=$rc): $out"; fi
printf 'ANTHROPIC_API_KEY=sk-ant-api03-d14-fixture\n' > "$WS/d14-fixture.env"
pub_home "$HERMETIC_HOME"
HIMMEL_CONFIG_AUDIT_ENV_FILE="$WS/d14-fixture.env" HIMMEL_CONFIG_ALERT_CMD="$WS/alert-send" HIMMEL_TEST_FIXTURE=1 bash "$HERE/../lib/config-audit.sh" watch >/dev/null 2>&1
rm -f "$AD_CFG"; ad_cfg_run
if [ "$rc" -eq 3 ] && [ ! -s "$WS/adopter-calls.log" ] && [ "$(gcu_lines)" -eq 1 ] && grep -q ' graph-config-unreadable missing ' "$CADENCE_ALERT_FILE" && grep -qF 'cause=missing' "$ALERT_SENT"; then
  pass "T-adopter-skip (d14) a missing config with footprint (b) and no poller: rc=3, no call, one missing alert line, the sender names missing"
else
  fail "T-adopter-skip (d14) expected rc=3, no call and one graph-config-unreadable missing line (rc=$rc, lines=$(gcu_lines)): $out"
fi
unset HIMMEL_CONFIG_DIR HIMMEL_CONFIG_AUDIT_DIR; rm -rf "$HERMETIC_HOME/.himmel/state"; pub_home "$HERMETIC_HOME"

echo "T-nochoice: no graph choice runs the semantic pass only on the subscription (F1-F17)"
NC="$WS/nc"; mkdir -p "$NC/bin" "$NC/maps" "$NC/corpus/notes"
NC_CORPUS="$NC/corpus"; printf '# n\ncontent\n' > "$NC_CORPUS/notes/a.md"
NC_REPO="$(cd "$HERE/../.." && pwd)"
nc_acct_cfg="$NC/claude.json"
printf '{"oauthAccount":{"accountUuid":"uuid-graphmap-nochoice"}}\n' > "$nc_acct_cfg"
nc_acct=$( . "$HERE/../lib/usage-cache-identity.sh"; current_account_hash "$nc_acct_cfg" )
cat > "$NC/bin/claude" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$NC/claude-calls.log"
if [ -n "\${NC_CLAUDE_ANSWER_FILE:-}" ]; then cat "\$NC_CLAUDE_ANSWER_FILE"; else printf '{"is_error":false,"result":"ok"}\n'; fi
STUB
chmod +x "$NC/bin/claude"
cat > "$NC/fake-claude" <<'STUB'
#!/usr/bin/env bash
exec -a claude bash -c '"$@"; exit $?' _ "$@"
STUB
chmod +x "$NC/fake-claude"
cat > "$NC/claudex-funded" <<'STUB'
#!/usr/bin/env bash
echo "claudex funded 5h10/wk10"
STUB
chmod +x "$NC/claudex-funded"
NC_REAL_TIMEOUT="$(command -v timeout || true)"
NC_REAL_NODE="$(command -v node)"
FALLBACK_LINE="refresh-graph-map: no graph choice: semantic pass on this machine's Claude subscription (usage checked: PROCEED)"
nc_preflight_line() { printf 'refresh-graph-map: no graph choice, and the subscription usage check answered %s; semantic pass skipped (graphify-out left untouched)' "$1"; }
CREDENTIAL_LINE="refresh-graph-map: no graph choice, and an Anthropic API credential or provider switch is set (ANTHROPIC_*, CLAUDE_CODE_USE_* or LQ_API_*); the subscription fallback refuses (graphify-out left untouched)"
HELPER_LINE="refresh-graph-map: no graph choice, and the Claude settings the run copies set apiKeyHelper; the subscription fallback refuses (graphify-out left untouched)"
HIMMEL_PULL_LINE="refresh-graph-map: the himmel graph on this station comes from us with each update; no semantic pass runs on it here (graphify-out left untouched)"
BACKEND_LINE="refresh-graph-map: no API account is chosen on this station; with no graph choice the semantic pass runs only on the subscription (--backend claude-cli)"
STATE_UNREAD_LINE="refresh-graph-map: the graph choice state could not be read; no semantic call (graphify-out left untouched)"
NONE_SENTENCE="With the graph choice none, graphify builds only the code structure from a local parse, with no model calls and no cost."
SET_SENTENCE="This station's graph choice runs through bash scripts/graphify/graph-choices-pass.sh on the repos it lists; this run makes no semantic call."
INVALID_SENTENCE="The graph choice in ~/.himmel/config.json is not valid, so no semantic call runs; node scripts/himmelctl/lib/graph-choices.js check names the problem."
NC_NONE='{"graphify":{"choices":{"version":1,"corpora":[],"primary":"none"}}}'
nc_cache() {
  printf '{"five_hour":{"utilization":10},"seven_day":{"utilization":%s},"primaries_refreshed_at":%s,"account":"%s"}\n' \
    "$1" "$(( $(date +%s) - ${2:-0} ))" "$nc_acct" > "$NC/cache.json"
  NC_CACHE="$NC/cache.json"
}
nc_home() {
  NC_HOME="$NC/home-$1"; rm -rf "$NC_HOME"; mkdir -p "$NC_HOME/.claude"
  printf 'nc-subscription-auth\n' > "$NC_HOME/.claude/.credentials.json"
  printf '{}\n' > "$NC_HOME/.claude/settings.json"
  if [ -n "${2:-}" ]; then mkdir -p "$NC_HOME/.himmel"; printf '%s\n' "$2" > "$NC_HOME/.himmel/config.json"; fi
  alert_reset; rm -rf "$NC/scratch"; mkdir -p "$NC/scratch"; : > "$NC/ledger.jsonl"
}
NC_ENV=()
NC_ANC=
nc_run() {
  : > "$NC/graphify-calls.log"; : > "$NC/claude-calls.log"
  out=$( ${NC_BOUND:+"$NC_REAL_TIMEOUT" -k 5 "$NC_BOUND"} env ${NC_ENV[@]+"${NC_ENV[@]}"} HOME="$NC_HOME" PATH="${NC_PATH_PREFIX:+$NC_PATH_PREFIX:}$NC/bin:$PATH" \
    CLAUDE_ACCOUNT_CONFIG="$nc_acct_cfg" CADENCE_USAGE_CACHE="${NC_CACHE:-$NC/no-cache.json}" CADENCE_USAGE_SKIP_REFRESH=1 \
    CADENCE_USAGE_MAX_PCT=85 CADENCE_USAGE_MAX_AGE=600 CADENCE_USAGE_LEDGER="$NC/ledger.jsonl" \
    GRAPHIFY_CALL_LOG="$NC/graphify-calls.log" GRAPHIFY_MAP_BIN="${NC_GRAPHIFY:-$BIN/graphify}" \
    ${NC_ANC:+"$NC_ANC"} bash "$SCRIPT" --name "${NC_NAME:-nc}" --corpus-root "${NC_ROOT:-$NC_CORPUS}" --backend "${NC_BACKEND:-claude-cli}" \
    --maps-dir "$NC/maps" --title "No choice" --slug nc-map --scratch "$NC/scratch" 2>&1 ); rc=$?
}
nc_calls() { grep -cE -- '--update|cluster-only' "$NC/graphify-calls.log" 2>/dev/null || true; }
nc_claude_calls() { if [ -s "$NC/claude-calls.log" ]; then wc -l < "$NC/claude-calls.log" | tr -d ' '; else echo 0; fi; }
nc_refused() {
  if [ "$rc" -eq 3 ] && [ "$(nc_calls)" -eq 0 ] && [ "$(nc_claude_calls)" -eq 0 ] && grep -qF -- "$2" <<< "$out"; then
    pass "$1"
  else
    fail "$1 (rc=$rc graphify=$(nc_calls) claude=$(nc_claude_calls)): $out"
  fi
}
nc_one_alert() {
  if [ "$(alert_lines)" -eq 1 ] && [ "$(alert_sends)" -eq 1 ]; then pass "$1"; else fail "$1 (log lines=$(alert_lines) sends=$(alert_sends))"; fi
}

if [ -z "$nc_acct" ]; then
  skip "T-nochoice F1-F17 no account hash derivable (jq/sha tool missing)"
else
  nc_home f1 '{}'; nc_cache 10; nc_run
  if [ "$rc" -eq 0 ] && [ "$(nc_calls)" -ge 1 ] && grep -qF "$FALLBACK_LINE" <<< "$out"; then
    pass "F1 no graph choice on claude-cli with PROCEED runs on the subscription and says so"
  else
    fail "F1 expected rc=0, a graphify call and the fallback line (rc=$rc calls=$(nc_calls)): $out"
  fi

  nc_home f2 '{}'; NC_CACHE=""; nc_run
  nc_refused "F2 no usage cache (BANK-UNKNOWN) refuses before any call" "$(nc_preflight_line BANK-UNKNOWN)"
  nc_one_alert "F2 one alert log line and one send"

  nc_home f2b '{}'; NC_CACHE=""; mkdir -p "$CADENCE_ALERT_DEDUPE_DIR"
  : > "$CADENCE_ALERT_DEDUPE_DIR/graph-subscription-nc.0000000000000000"
  nc_run; nc_run
  if [ "$rc" -eq 3 ] && [ "$(alert_lines)" -eq 2 ] && [ "$(alert_sends)" -eq 1 ] \
     && [ -e "$CADENCE_ALERT_DEDUPE_DIR/graph-subscription-nc.0000000000000000" ]; then
    pass "F2b two refused fires: two log lines, one send, the other reason's sentinel kept (no clear)"
  else
    fail "F2b expected two log lines, one send and the planted sentinel (rc=$rc lines=$(alert_lines) sends=$(alert_sends)): $out"
  fi

  if [ -z "$NC_REAL_TIMEOUT" ]; then
    skip "F2c no timeout(1) on this host"
  else
    mkdir -p "$NC/tbin"
    printf '#!/usr/bin/env bash\ncase "$*" in *usage-preflight.sh*) exit 124 ;; esac\nexec %q "$@"\n' "$NC_REAL_TIMEOUT" > "$NC/tbin/timeout"
    chmod +x "$NC/tbin/timeout"
    nc_home f2c '{}'; nc_cache 10; NC_PATH_PREFIX="$NC/tbin" nc_run
    nc_refused "F2c a preflight that prints nothing (timed out) refuses as none" "$(nc_preflight_line none)"
    nc_one_alert "F2c the empty verdict raises the alert"
  fi

  nc_home f3 '{}'; nc_cache 10 100000; nc_run
  nc_refused "F3 a stale cache (BANK-STALE) refuses" "$(nc_preflight_line BANK-STALE)"
  nc_one_alert "F3 one alert"

  nc_home f4 '{}'; nc_cache 85; nc_run
  nc_refused "F4 an 85 % cache keeps main's bank line" "bank at/over threshold"
  [ "$(alert_lines)" -eq 0 ] && pass "F4 SKIPPED-BANK raises no alert" || fail "F4 SKIPPED-BANK alerted ($(alert_lines))"

  for f5 in ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN anthropic_api_key ANTHROPIC_BASE_URL CLAUDE_CODE_USE_BEDROCK LQ_API_KEY; do
    nc_home "f5-$f5" '{}'; nc_cache 10
    case "$f5" in
      ANTHROPIC_BASE_URL) NC_ENV=("$f5=https://sk-ant-planted-f5.example/v1") ;;
      CLAUDE_CODE_USE_BEDROCK) NC_ENV=("$f5=sk-ant-planted-f5") ;;
      *) NC_ENV=("$f5=sk-ant-planted-f5") ;;
    esac
    nc_run; NC_ENV=()
    nc_refused "F5 $f5 set refuses the fallback" "$CREDENTIAL_LINE"
    nc_one_alert "F5 $f5 raises one alert"
    if grep -q 'sk-ant-planted-f5' <<< "$out$(cat "$CADENCE_ALERT_FILE" "$ALERT_SENT" 2>/dev/null)"; then
      fail "F5 $f5 the planted value leaked into the output or the alert"
    else
      pass "F5 $f5 the planted value is in no output, log line or alert"
    fi
  done
  nc_home f5-oauth '{}'; nc_cache 10; NC_ENV=("CLAUDE_CODE_OAUTH_TOKEN=nc-oauth-token"); NC_ANC="$NC/fake-claude" nc_run; NC_ENV=()
  if [ "$rc" -eq 0 ] && [ "$(nc_calls)" -ge 1 ]; then pass "F5 the subscription's own CLAUDE_CODE_OAUTH_TOKEN passes"; else fail "F5 CLAUDE_CODE_OAUTH_TOKEN alone should run (rc=$rc): $out"; fi

  nc_home f6 "$NC_NONE"; nc_cache 10; nc_run
  nc_refused "F6 the choice none keeps the structure only" "$NONE_SENTENCE"

  nc_home f7 '{}'; nc_cache 10; NC_NAME=himmel nc_run
  nc_refused "F7 --name himmel on an adopter takes no fallback (decision 913)" "$HIMMEL_PULL_LINE"
  ls "$NC/scratch"/graphify-refresh-* >/dev/null 2>&1 && fail "F7 a scratch copy was made" || pass "F7 the gate exits before the scratch copy"
  if git -C "$NC_REPO/docs" rev-parse --git-common-dir >/dev/null 2>&1; then
    nc_home f7b '{}'; nc_cache 10; NC_NAME=other NC_ROOT="$NC_REPO/docs" nc_run
    nc_refused "F7 a corpus sharing the himmel checkout's git common dir takes no fallback" "$HIMMEL_PULL_LINE"
  else
    skip "F7 sub-row: this checkout has no git dir"
  fi

  nc_home f8 '{}'; nc_cache 10; NC_ENV=(HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A); NC_BACKEND=claude-api nc_run; NC_ENV=()
  nc_refused "F8 --backend claude-api with no graph choice refuses with the backend line" "$BACKEND_LINE"

  nc_home f9 '{}'; nc_cache 10; mkdir -p "$CADENCE_ALERT_DEDUPE_DIR"; : > "$CADENCE_ALERT_DEDUPE_DIR/graph-subscription-nc.x"
  nc_run
  if [ "$rc" -eq 0 ] && [ ! -e "$CADENCE_ALERT_DEDUPE_DIR/graph-subscription-nc.x" ]; then
    pass "F9 a clean fallback run clears the graph-subscription alert"
  else
    fail "F9 expected rc=0 and the sentinel gone (rc=$rc): $out"
  fi

  nc_home f10 '{"graphify":{"semantic_api_ok":true}}'; NC_CACHE=""; nc_run
  if [ "$rc" -eq 0 ] && [ "$(nc_calls)" -ge 1 ] && ! grep -q 'no graph choice' <<< "$out" && [ "$(alert_lines)" -eq 0 ]; then
    pass "F10 the publisher with no cache runs as on main, no new line, no alert"
  else
    fail "F10 the publisher should run as main (rc=$rc alerts=$(alert_lines)): $out"
  fi
  nc_home f10b '{"graphify":{"semantic_api_ok":true}}'; NC_CACHE=""
  NC_ENV=(CADENCE_USAGE_LANE=claudex "CADENCE_USAGE_STATUS_CMD=$NC/claudex-funded"); nc_run; NC_ENV=()
  if [ "$rc" -eq 0 ] && [ "$(nc_calls)" -ge 1 ] && grep -q 'claudex lane funded' <<< "$out"; then
    pass "F10 the publisher's preflight reads the caller's lane, as on main"
  else
    fail "F10 the publisher's preflight should read the claudex lane (rc=$rc): $out"
  fi

  nc_home f11 '{"graphify":{"choices":{"version":1,"corpora":[],"primary":"subscription"}}}'; nc_cache 10; nc_run
  nc_refused "F11 a stored route spends only through its daily job" "$SET_SENTENCE"

  nc_home f12 '{}'; NC_CACHE=""
  f12_verdict=$( env HOME="$NC_HOME" CADENCE_USAGE_LANE=claudex WORKER_SESSION_LANE=claudex CADENCE_USAGE_STATUS_CMD="$NC/claudex-funded" \
    CADENCE_USAGE_CACHE="$NC/no-cache.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER="$NC/f12-ledger.jsonl" \
    bash "$HERE/../lib/usage-preflight.sh" 2>/dev/null | tail -n 1 )
  if [ "$f12_verdict" != PROCEED ]; then
    fail "F12 control: the unpinned preflight on the claudex fixture should answer PROCEED (got '$f12_verdict')"
  else
    pass "F12 control: the unpinned preflight on the claudex fixture answers PROCEED"
    NC_ENV=(CADENCE_USAGE_LANE=claudex WORKER_SESSION_LANE=claudex "CADENCE_USAGE_STATUS_CMD=$NC/claudex-funded"); nc_run; NC_ENV=()
    nc_refused "F12 the fallback's preflight is pinned to the native bank" "$(nc_preflight_line BANK-UNKNOWN)"
  fi

  nc_home f13 '{"graphify":{"choices":{"version":1,"corpora":[],"primary":"auto"}}}'; nc_cache 10; nc_run
  nc_refused "F13 an invalid store (primary auto) makes no semantic call" "$INVALID_SENTENCE"

  mkdir -p "$NC/nbin-fail" "$NC/nbin-default"
  printf '#!/usr/bin/env bash\ncase "$*" in *graph-choices.js\\ route\\ --state*) exit 1 ;; esac\nexec %q "$@"\n' "$NC_REAL_NODE" > "$NC/nbin-fail/node"
  printf '#!/usr/bin/env bash\ncase "$*" in *graph-choices.js\\ route\\ --state*) echo default; exit 0 ;; esac\nexec %q "$@"\n' "$NC_REAL_NODE" > "$NC/nbin-default/node"
  chmod +x "$NC/nbin-fail/node" "$NC/nbin-default/node"
  nc_home f14 '{}'; nc_cache 10; NC_PATH_PREFIX="$NC/nbin-fail" nc_run
  nc_refused "F14 a route --state that fails reads as no state, no call" "$STATE_UNREAD_LINE"
  nc_home f14b "$NC_NONE"; nc_cache 10; NC_PATH_PREFIX="$NC/nbin-default" nc_run
  if [ "$rc" -eq 0 ] && grep -qF "$FALLBACK_LINE" <<< "$out"; then
    pass "F14 the script follows route --state's word and reads no primary itself (I15)"
  else
    fail "F14 a stubbed default word over a none store should take the fallback (rc=$rc): $out"
  fi

  for f15 in exit bracket none; do
    case "$f15" in
      exit) nc_home f15-exit '{}'; NC_ENV=("BASH_FUNC_exit%%=() { return 0; }") ;;
      bracket) nc_home f15-bracket '{}'; NC_ENV=("BASH_FUNC_[%%=() { return 0; }") ;;
      none) nc_home f15-none "$NC_NONE"; NC_ENV=("BASH_FUNC_exit%%=() { return 0; }") ;;
    esac
    nc_cache 10; NC_ENV+=("ANTHROPIC_API_KEY=sk-ant-planted-f15")
    if [ "$f15" = bracket ] && [ -n "$NC_REAL_TIMEOUT" ]; then NC_BOUND=30 nc_run; else nc_run; fi
    NC_ENV=()
    if [ "$(nc_calls)" -eq 0 ] && [ "$(nc_claude_calls)" -eq 0 ] \
       && { grep -qE 'refuses|refused|no semantic|structure only|from us' <<< "$out" || { [ "$f15" = bracket ] && [ "$rc" -eq 124 ]; }; }; then
      pass "F15 ($f15) a shadowed builtin reaches no graphify and no claude launch (rc=$rc)"
    else
      fail "F15 ($f15) expected zero launches and a refusal line (rc=$rc graphify=$(nc_calls) claude=$(nc_claude_calls)): $out"
    fi
  done

  nc_home f16 '{}'; nc_cache 10; mkdir -p "$NC/f16-src"
  printf 'nc-subscription-auth\n' > "$NC/f16-src/.credentials.json"
  printf '{"apiKeyHelper":"/bin/echo sk-ant-planted-f16"}\n' > "$NC/f16-src/settings.json"
  NC_ENV=("GRAPHIFY_CLAUDE_SOURCE_CONFIG_DIR=$NC/f16-src"); nc_run; NC_ENV=()
  nc_refused "F16 an apiKeyHelper in the copied Claude settings refuses" "$HELPER_LINE"
  nc_one_alert "F16 one alert"
  grep -q 'sk-ant-planted-f16' <<< "$out" && fail "F16 the helper's text leaked into the output" || pass "F16 the planted string is in no output"

  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\nexit 1\n' "$NC/graphify-calls.log" > "$NC/bin/graphify-fails"; chmod +x "$NC/bin/graphify-fails"
  printf '{"is_error":true,"result":"OAuth token expired"}\n' > "$NC/oauth-expired.json"
  nc_home f17 '{}'; nc_cache 10
  NC_ENV=(CADENCE_USAGE_LANE=claudex "CADENCE_USAGE_STATUS_CMD=$NC/claudex-funded" "NC_CLAUDE_ANSWER_FILE=$NC/oauth-expired.json")
  NC_GRAPHIFY="$NC/bin/graphify-fails" nc_run; NC_ENV=()
  f17_rows=$(grep -c . "$NC/ledger.jsonl" 2>/dev/null || true)
  if [ "$rc" -eq 2 ] && [ "$(nc_claude_calls)" -eq 0 ] && [ "${f17_rows:-0}" -eq 1 ] && ! grep -q 'reseeding' <<< "$out"; then
    pass "F17 an auth-shaped failure on the fallback: no probe, one pinned preflight row, no reseed, main's failure exit"
  else
    fail "F17 expected rc=2, no claude call, one ledger row and no reseed (rc=$rc claude=$(nc_claude_calls) rows=$f17_rows): $out"
  fi
fi

WALK="$WS/walk"; mkdir -p "$WALK/bin"
if git -C "$HERE" worktree add -q --no-checkout --detach "$WS/walk-wt" HEAD >/dev/null 2>&1; then
  mkdir -p "$WS/walk-wt/notes"; printf '# w\nwalk\n' > "$WS/walk-wt/notes/w.md"
  printf '{"version":1,"ledger_path":"%s","accounts":{"A":{"organization_id":"org-a","cycle_id":"cycle-a","cap_usd":"50.00"},"B":{"organization_id":"org-b","cycle_id":"cycle-b","cap_usd":"50.00"},"C":{"organization_id":"org-c","cycle_id":"cycle-c","cap_usd":"50.00"}}}' \
    "$WALK/ledger.json" > "$WALK/config.json"
  cat > "$WALK/bin/graphify" <<STUB
#!/usr/bin/env bash
echo "graphify \$*" >> "$WALK/graphify-calls"
target=""
if [ "\$1" = "cluster-only" ]; then target="\$2"; else target="\$1"
  for i in 1 2 3; do printf 'PROMPT-%s' "\$i" | claude -p --output-format json --no-session-persistence --model sonnet >/dev/null 2>&1 || true; done
fi
mkdir -p "\$target/graphify-out"
printf '{"nodes":[],"links":[]}' > "\$target/graphify-out/graph.json"
cat > "\$target/graphify-out/GRAPH_REPORT.md" <<'RPT'
$REPORT_FIXTURE
RPT
exit 0
STUB
  printf '#!/usr/bin/env bash\ncat >/dev/null\necho called >> "%s/lane-calls"\nprintf %s\nexit 6\n' "$WALK" "'{\"type\":\"result\",\"is_error\":true,\"result\":\"Invalid API key\"}'" > "$WALK/lane"
  chmod +x "$WALK/bin/graphify" "$WALK/lane"
  walk_run() { rm -f "$WALK/graphify-calls" "$WALK/lane-calls"
    HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=auto HIMMEL_API_CREDIT_CONFIG="$WALK/config.json" GRAPHIFY_MAP_LANE_BIN="$WALK/lane" \
      GRAPHIFY_MAP_BIN="$WALK/bin/graphify" bash "$SCRIPT" --name walk --corpus-root "$WS/walk-wt" --backend claude-api \
      --maps-dir "$WALK/maps" --title Walk --slug walk-map --scratch "$WALK/scratch" 2>&1; }
  echo "d15: a broken role map on auto refuses the semantic pass once, before any graphify call"
  printf '{not json' > "$WALK/roles.json"
  out=$(walk_run); rc=$?
  if [ "$rc" -eq 2 ] && [ ! -e "$WALK/graphify-calls" ] && [ ! -e "$WALK/lane-calls" ] \
     && [ "$(grep -cxF 'refresh-graph-map: refusing the semantic pass: graph role map broken (invalid-role-map:not-json); fix or remove roles.json' <<< "$out")" -eq 1 ]; then
    pass "d15 rc 2, one refusal line, no graphify call"
  else
    fail "d15 expected rc 2, one refusal line and no graphify call (rc=$rc graphify=$(cat "$WALK/graphify-calls" 2>/dev/null | wc -l)): $out"
  fi
  echo "d16: the shim counts the walk's configured letters: graphify mapped to C, A B C configured, one rejected chunk stops it"
  printf '{"version":1,"roles":{"graphify":["C"]}}' > "$WALK/roles.json"
  out=$(walk_run); rc=$?
  [ "$(cat "$WALK/lane-calls" 2>/dev/null | wc -l)" -eq 1 ] \
    && pass "d16 one lane call, not three" || fail "d16 expected one lane call (got $(cat "$WALK/lane-calls" 2>/dev/null | wc -l), rc=$rc): $out"
  echo "d17: a walk holding D is read: graphify mapped to C and D, A to D configured, each walked account gets one call"
  printf '{"version":1,"ledger_path":"%s","accounts":{"A":{"organization_id":"org-a","cycle_id":"cycle-a","cap_usd":"50.00"},"B":{"organization_id":"org-b","cycle_id":"cycle-b","cap_usd":"50.00"},"C":{"organization_id":"org-c","cycle_id":"cycle-c","cap_usd":"50.00"},"D":{"organization_id":"org-d","cycle_id":"cycle-d","cap_usd":"50.00"}}}' \
    "$WALK/ledger.json" > "$WALK/config.json"
  printf '{"version":1,"roles":{"graphify":["C","D"]}}' > "$WALK/roles.json"
  out=$(walk_run); rc=$?
  [ "$(cat "$WALK/lane-calls" 2>/dev/null | wc -l)" -eq 2 ] && ! grep -q 'cannot be read' <<< "$out" \
    && pass "d17 two lane calls, one per walked account" || fail "d17 expected two lane calls (got $(cat "$WALK/lane-calls" 2>/dev/null | wc -l), rc=$rc): $out"
  git -C "$HERE" worktree remove --force "$WS/walk-wt" >/dev/null 2>&1
else
  skip "d15 and d16 need a git worktree of this checkout"
fi

if [ "$FAILS" -ne 0 ]; then echo "$FAILS FAILURES"; exit 1; fi
if [ "$SKIPS" -ne 0 ]; then echo "ALL PASS ($SKIPS skipped)"; else echo "ALL PASS"; fi
