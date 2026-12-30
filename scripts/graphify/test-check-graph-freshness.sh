#!/usr/bin/env bash
# Hermetic test for check-graph-freshness.sh — temp dirs only, never touches a
# real graphify-out. Run: bash scripts/graphify/test-check-graph-freshness.sh
# shellcheck disable=SC2015  # A && pass || fail is the intentional test-assert idiom (pass/fail echo, always rc 0)
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/check-graph-freshness.sh"
FAILS=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1"; FAILS=$((FAILS+1)); }

WS="$(mktemp -d)"; trap 'rm -rf "$WS"' EXIT
mkdir "$WS/home"; export HOME="$WS/home"; unset CLAUDE_GLM_CONFIG_DIR

build_out() {
  mkdir -p "$1" "$2/notes"
  printf '{"real.md": {"mtime": 0, "ast_hash": "x"}, "notes/sub.md": {"mtime": 0}}\n' > "$1/manifest.json"
  printf '{"nodes":[],"edges":[]}\n' > "$1/graph.json"
  printf '# real\n' > "$2/real.md"
  printf '# sub\n' > "$2/notes/sub.md"
}

backdate_days() {
  python3 -c 'import os,sys,time
f=sys.argv[1]; d=float(sys.argv[2])*86400; now=time.time(); os.utime(f,(now-d,now-d))' "$1" "$2"
}

OUT="$WS/t1/graphify-out"; CORPUS="$WS/t1/corpus"; build_out "$OUT" "$CORPUS"
printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>/dev/null ); rc=$?
[ "$rc" -eq 0 ] && pass "T1 fresh + verified corpus exits 0" || fail "T1 exit 0 (got $rc): $out"
printf '%s\n' "$out" | grep -Eq '^graph-freshness: OK \([0-9]+d old, corpus verified\)$' \
  && pass "T1 OK line shape" || fail "T1 OK line shape: $out"

OUT="$WS/t2/graphify-out"; CORPUS="$WS/t2/corpus"; build_out "$OUT" "$CORPUS"
printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
backdate_days "$OUT/graph.json" 10
bash "$SCRIPT" --out "$OUT" --max-age-days 7 >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && pass "T2 stale graph -> rc=1 (warn)" || fail "T2 rc=1 (got $rc)"

OUT="$WS/t2b/graphify-out"; CORPUS="$WS/t2b/corpus"; build_out "$OUT" "$CORPUS"
printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
backdate_days "$OUT/graph.json" 3
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>/dev/null ); rc=$?
[ "$rc" -eq 0 ] && pass "T2b 3d-old graph under --max-age-days 7 -> rc=0" || fail "T2b rc=0 (got $rc): $out"

OUT="$WS/t3/graphify-out"; CORPUS="$WS/t3/corpus"; build_out "$OUT" "$CORPUS"
rm -f "$OUT/manifest.json"
bash "$SCRIPT" --out "$OUT" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && pass "T3 missing manifest -> rc=2" || fail "T3 rc=2 (got $rc)"

OUT="$WS/t3b/graphify-out"; CORPUS="$WS/t3b/corpus"; build_out "$OUT" "$CORPUS"
printf '{not json' > "$OUT/manifest.json"
bash "$SCRIPT" --out "$OUT" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && pass "T3b unparseable manifest -> rc=2" || fail "T3b rc=2 (got $rc)"

OUT="$WS/t4/graphify-out"; CORPUS="$WS/t4/corpus"; build_out "$OUT" "$CORPUS"
bash "$SCRIPT" --out "$OUT" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && pass "T4 orphaned (no marker, no --corpus-root) -> rc=2" || fail "T4 rc=2 (got $rc)"

OUT="$WS/t4b/graphify-out"; CORPUS="$WS/t4b/corpus"; build_out "$OUT" "$CORPUS"
EMPTYCORPUS="$WS/t4b/empty"; mkdir -p "$EMPTYCORPUS"
printf '%s\n' "$EMPTYCORPUS" > "$OUT/.graphify_root"
bash "$SCRIPT" --out "$OUT" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && pass "T4b orphaned (marker -> empty corpus) -> rc=2" || fail "T4b rc=2 (got $rc)"

OUT="$WS/t4c/graphify-out"; CORPUS="$WS/t4c/corpus"; build_out "$OUT" "$CORPUS"
EMPTYCORPUS="$WS/t4c/empty"; mkdir -p "$EMPTYCORPUS"
printf '# outside\n' > "$WS/t4c/outside.md"
printf '{"%s": {"mtime": 0}, "../outside.md": {"mtime": 0}}\n' "$WS/t4c/outside.md" > "$OUT/manifest.json"
printf '%s\n' "$EMPTYCORPUS" > "$OUT/.graphify_root"
bash "$SCRIPT" --out "$OUT" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && pass "T4c absolute/traversal manifest keys skipped -> rc=2" || fail "T4c rc=2 (got $rc)"

OUT="$WS/t4d/graphify-out"; CORPUS="$WS/t4d/corpus"
mkdir -p "$OUT" "$CORPUS/notes"
printf '{"a.md":{"mtime":0},"b.md":{"mtime":0},"notes/c.md":{"mtime":0},"missing.md":{"mtime":0}}\n' > "$OUT/manifest.json"
printf '{"nodes":[],"edges":[]}\n' > "$OUT/graph.json"
printf '# a\n' > "$CORPUS/a.md"; printf '# b\n' > "$CORPUS/b.md"; printf '# c\n' > "$CORPUS/notes/c.md"
printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 >/dev/null ); rc=$?
[ "$rc" -eq 0 ] && pass "T4d 3/4 manifest paths exist (75%) -> corpus verified, rc=0" || fail "T4d rc=0 (got $rc): $out"
printf '%s\n' "$out" | grep -q '3/4 manifest paths exist' \
  && pass "T4d prints the measured ratio" || fail "T4d ratio not printed: $out"

OUT="$WS/t4e/graphify-out"; CORPUS="$WS/t4e/corpus"
mkdir -p "$OUT" "$CORPUS"
printf '{"only-real.md":{"mtime":0},"gone1.md":{"mtime":0},"gone2.md":{"mtime":0},"gone3.md":{"mtime":0}}\n' > "$OUT/manifest.json"
printf '{"nodes":[],"edges":[]}\n' > "$OUT/graph.json"
printf '# real\n' > "$CORPUS/only-real.md"
printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 >/dev/null ); rc=$?
[ "$rc" -eq 2 ] && pass "T4e 1/4 manifest paths exist (25%) -> orphaned, rc=2" || fail "T4e rc=2 (got $rc): $out"

OUT="$WS/t4f/graphify-out"; CORPUS="$WS/t4f/corpus"
mkdir -p "$OUT" "$CORPUS"
printf '{"real1.md":{"mtime":0},"real2.md":{"mtime":0},"gone1.md":{"mtime":0},"gone2.md":{"mtime":0}}\n' > "$OUT/manifest.json"
printf '{"nodes":[],"edges":[]}\n' > "$OUT/graph.json"
printf '# 1\n' > "$CORPUS/real1.md"; printf '# 2\n' > "$CORPUS/real2.md"
printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 >/dev/null ); rc=$?
[ "$rc" -eq 0 ] && pass "T4f exactly 2/4 (50%) exist -> corpus verified, rc=0" || fail "T4f rc=0 (got $rc): $out"

OUT="$WS/t5/graphify-out"; CORPUS="$WS/t5/corpus"; build_out "$OUT" "$CORPUS"
bash "$SCRIPT" --out "$OUT" --corpus-root "$WS/nope" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && pass "T5 missing --corpus-root -> rc=2" || fail "T5 rc=2 (got $rc)"

OUT="$WS/t6/graphify-out"; CORPUS="$WS/t6/corpus"; build_out "$OUT" "$CORPUS"
out=$( bash "$SCRIPT" --out "$OUT" --corpus-root "$CORPUS" --max-age-days 7 2>/dev/null ); rc=$?
[ "$rc" -eq 0 ] && pass "T6 explicit --corpus-root exits 0 (no marker)" || fail "T6 exit 0 (got $rc): $out"

bash "$SCRIPT" --out "$WS/no-such-dir" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && pass "T7 missing out dir -> rc=2" || fail "T7 rc=2 (got $rc)"

bash "$SCRIPT" --max-age-days 7 >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && pass "T8 missing --out -> usage rc=1" || fail "T8 usage rc=1 (got $rc)"

git_commit_days_ago() {
  local repo="$1" days="$2" epoch
  epoch=$(python3 -c 'import time,sys; print(int(time.time()-float(sys.argv[1])*86400))' "$days")
  ( cd "$repo" \
    && git init -q . \
    && git config user.email test@example.com \
    && git config user.name test \
    && git add -A \
    && GIT_AUTHOR_DATE="@$epoch +0000" GIT_COMMITTER_DATE="@$epoch +0000" git commit -q -m init \
    && git rev-parse HEAD )
}

OUT="$WS/t9/graphify-out"; CORPUS="$WS/t9/corpus"; build_out "$OUT" "$CORPUS"
SHA="$(git_commit_days_ago "$CORPUS" 10)"
python3 -c 'import json,sys
json.dump({"built_at_commit": sys.argv[2]}, open(sys.argv[1], "w"))' "$OUT/graph.json" "$SHA"
printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
bash "$SCRIPT" --out "$OUT" --max-age-days 7 >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && pass "T9 fresh mtime + old built_at_commit -> rc=1 (identity wins)" || fail "T9 rc=1 (got $rc)"

OUT="$WS/t9b/graphify-out"; CORPUS="$WS/t9b/corpus"; build_out "$OUT" "$CORPUS"
SHA="$(git_commit_days_ago "$CORPUS" 0)"
python3 -c 'import json,sys
json.dump({"built_at_commit": sys.argv[2]}, open(sys.argv[1], "w"))' "$OUT/graph.json" "$SHA"
printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
backdate_days "$OUT/graph.json" 30
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>/dev/null ); rc=$?
[ "$rc" -eq 0 ] && pass "T9b stale mtime + fresh built_at_commit -> rc=0 (identity wins)" || fail "T9b rc=0 (got $rc): $out"

OUT="$WS/t9c/graphify-out"; CORPUS="$WS/t9c/corpus"; build_out "$OUT" "$CORPUS"
python3 -c 'import json,sys
json.dump({"built_at_commit": "deadbeef"}, open(sys.argv[1], "w"))' "$OUT/graph.json"
printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
backdate_days "$OUT/graph.json" 10
bash "$SCRIPT" --out "$OUT" --max-age-days 7 >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && pass "T9c unresolvable built_at_commit falls back to mtime -> rc=1" || fail "T9c rc=1 (got $rc)"

OUT="$WS/t9d/graphify-out"; CORPUS="$WS/t9d/corpus"; build_out "$OUT" "$CORPUS"
git_commit_days_ago "$CORPUS" 0 >/dev/null
python3 -c 'import json,sys
json.dump({"built_at_commit": "--all"}, open(sys.argv[1], "w"))' "$OUT/graph.json"
printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
backdate_days "$OUT/graph.json" 10
bash "$SCRIPT" --out "$OUT" --max-age-days 7 >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && pass "T9d built_at_commit=--all rejected, falls back to mtime -> rc=1" || fail "T9d rc=1 (got $rc)"

OUT="$WS/t9e/graphify-out"; CORPUS="$WS/t9e/corpus"; build_out "$OUT" "$CORPUS"
git_commit_days_ago "$CORPUS" 0 >/dev/null
python3 -c 'import json,sys
json.dump({"built_at_commit": "HEAD"}, open(sys.argv[1], "w"))' "$OUT/graph.json"
printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
backdate_days "$OUT/graph.json" 10
bash "$SCRIPT" --out "$OUT" --max-age-days 7 >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && pass "T9e built_at_commit=HEAD rejected, falls back to mtime -> rc=1" || fail "T9e rc=1 (got $rc)"

SEM_DAY="$(date -u +%Y-%m-%d)"
semantic_rows() {
  local out="$1"; shift
  python3 - "$out/semantic-runs.jsonl" "$SEM_DAY" "$@" <<'PY'
import json, sys
with open(sys.argv[1], "w") as f:
    for i, spec in enumerate(sys.argv[3:]):
        failed, refused, backed = (s.split(",") if s else [] for s in (spec.split("|") + [""])[:3])
        f.write(json.dumps({"ts": "%sT0%d:00:00Z" % (sys.argv[2], i), "name": "t", "batch": 3, "failed": len(failed),
                            "shrink_refused": len(refused), "failed_files": failed, "refused_files": refused,
                            "backed_off_files": backed}) + "\n")
        f.write(json.dumps({"ts": "2026-10-19T0%d:30:00Z" % i, "name": "ast-update", "ast_restored_nodes": 1}) + "\n")
PY
}

OUT="$WS/t10/graphify-out"; CORPUS="$WS/t10/corpus"; build_out "$OUT" "$CORPUS"
printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
semantic_rows "$OUT" "x.md|" "x.md,real.md|" "x.md|"
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 3 ] && [[ "$out" == *"x.md"* ]] && pass "T10 a file stuck for 3 runs -> rc=3 (not rc=2: the graph itself is verified) naming it" || fail "T10 rc=3 (got $rc): $out"

OUT="$WS/t10b/graphify-out"; CORPUS="$WS/t10b/corpus"; build_out "$OUT" "$CORPUS"
printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
semantic_rows "$OUT" "|y.md" "|y.md" "x.md|y.md"
bash "$SCRIPT" --out "$OUT" --max-age-days 7 >/dev/null 2>&1; rc=$?
[ "$rc" -eq 3 ] && pass "T10b a refused file stuck for 3 runs -> rc=3" || fail "T10b rc=3 (got $rc)"

OUT="$WS/t10e/graphify-out"; CORPUS="$WS/t10e/corpus"; build_out "$OUT" "$CORPUS"
printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
semantic_rows "$OUT" "x.md||" "x.md||" "||x.md"
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 3 ] && [[ "$out" == *"semantic refresh stuck: x.md failed, was refused or stayed backed off in each of the last 3 runs"* ]] \
  && pass "T10e a backed-off file keeps the check non-zero" || fail "T10e rc=3 (got $rc): $out"
[[ "$out" == *"semantic-merge.py unstick --out $OUT"* ]] && pass "T10e the message names the unstick verb to clear a back-off" || fail "T10e no unstick hint: $out"
OUT="$WS/t10e sp/graphify-out"; CORPUS="$WS/t10e sp/corpus"; build_out "$OUT" "$CORPUS"
printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
semantic_rows "$OUT" "x.md||" "x.md||" "||x.md"
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ) || true
[[ "$out" == *"unstick --out $(printf '%q' "$OUT")"* ]] && pass "T10e2 a path with a space is shell-escaped in the unstick command" || fail "T10e2 unescaped unstick path: $out"

OUT="$WS/t10f/graphify-out"; CORPUS="$WS/t10f/corpus"; build_out "$OUT" "$CORPUS"
printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
backdate_days "$OUT/graph.json" 10
semantic_rows "$OUT" "x.md|" "x.md|" "x.md|"
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 1 ] && [[ "$out" == *"semantic refresh stuck: x.md"* ]] && pass "T10f stale + stuck -> rc=1, stuck file still named" || fail "T10f rc=1 (got $rc): $out"

OUT="$WS/t10c/graphify-out"; CORPUS="$WS/t10c/corpus"; build_out "$OUT" "$CORPUS"
printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
semantic_rows "$OUT" "x.md|" "|y.md" "|"
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>/dev/null ); rc=$?
[ "$rc" -eq 0 ] && printf '%s\n' "$out" | grep -Eq "^graph-freshness: semantic last=${SEM_DAY}T02:00:00Z failed=0 refused=0 " \
  && pass "T10c draining failures -> rc=0 with the semantic line" || fail "T10c (rc=$rc): $out"

OUT="$WS/t10d/graphify-out"; CORPUS="$WS/t10d/corpus"; build_out "$OUT" "$CORPUS"
printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
semantic_rows "$OUT" "|"
python3 -c 'import hashlib,json,sys
h=lambda p: hashlib.sha256(open(p,"rb").read()).hexdigest()
json.dump({"version":1,"files":{"real.md":h(sys.argv[2])},"stuck":{"notes/sub.md":{"hash":h(sys.argv[3]),"attempts":3,"reason":"r"}}},open(sys.argv[1],"w"))' \
  "$OUT/semantic-manifest.json" "$CORPUS/real.md" "$CORPUS/notes/sub.md"
backdate_days "$CORPUS/notes/sub.md" 5
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>/dev/null ); rc=$?
printf '%s\n' "$out" | grep -q 'backed_off=1 unstamped=1 oldest_unstamped=5d' \
  && pass "T10d backed_off and oldest unstamped age" || fail "T10d (rc=$rc): $out"

semantic_row_at() {
  python3 - "$1/semantic-runs.jsonl" "$2" "${3:-}" "${4:-}" <<'PY'
import json, sys
failed = [s for s in sys.argv[3].split(",") if s]
refused = [s for s in sys.argv[4].split(",") if s]
row = {"name": "t", "batch": 3, "failed": len(failed), "shrink_refused": len(refused),
       "failed_files": failed, "refused_files": refused, "backed_off_files": []}
if sys.argv[2]:
    row["ts"] = sys.argv[2]
open(sys.argv[1], "w").write(json.dumps(row) + "\n")
PY
}
ts_hours_ago() { python3 -c 'import sys,time; print(time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time()-float(sys.argv[1])*3600)))' "$1"; }
csv_files() { local p="$1" n="$2" i=1 s=""; while [ "$i" -le "$n" ]; do s="$s${s:+,}$p$i.md"; i=$((i+1)); done; printf '%s' "$s"; }
new_sem_fixture() {
  OUT="$WS/$1/graphify-out"; CORPUS="$WS/$1/corpus"; build_out "$OUT" "$CORPUS"
  printf '%s\n' "$CORPUS" > "$OUT/.graphify_root"
}

new_sem_fixture t11a
semantic_row_at "$OUT" "$(ts_hours_ago 72)" "" ""
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 3 ] && [[ "$out" == *"SEMANTIC-STALE"* ]] && [[ "$out" == *"3d ago"* ]] && ! printf '%s\n' "$out" | grep -q '^graph-freshness: OK' \
  && pass "T11a semantic 3 days old on a fresh AST graph -> rc=3 SEMANTIC-STALE naming the age, no OK" || fail "T11a (rc=$rc): $out"
[[ "$out" == *"run the semantic pass"* ]] && pass "T11a the message names the remedy" || fail "T11a no remedy: $out"
[[ "$out" == *"graph-pass-detached.sh start"* ]] && [[ "$out" == *"graph-pass-detached.sh status"* ]] && [[ "$out" != *"graphmap-himmel.sh"* ]] \
  && pass "T11a the remedy names the detached wrapper (start and status), not a by-hand graphmap-himmel.sh run" || fail "T11a remedy does not name the detached wrapper: $out"

new_sem_fixture t11b
semantic_row_at "$OUT" "$(ts_hours_ago 2)" "" ""
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && printf '%s\n' "$out" | grep -q '^graph-freshness: OK' && [[ "$out" != *"SEMANTIC-STALE"* ]] \
  && pass "T11b a fresh semantic layer -> rc=0 OK" || fail "T11b (rc=$rc): $out"

new_sem_fixture t11c
semantic_row_at "$OUT" "$(ts_hours_ago 2)" "$(csv_files docs/page 11)" ""
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 3 ] && [[ "$out" == *"SEMANTIC-STALE"* ]] && [[ "$out" == *"content failed=11"* ]] \
  && pass "T11c content failures above the bound -> rc=3 SEMANTIC-STALE with the count" || fail "T11c (rc=$rc): $out"

new_sem_fixture t11d
mkdir -p "$CORPUS/marketplace/plugins/vend"; printf '# vendored\n' > "$CORPUS/marketplace/plugins/vend/VENDORED.md"
nc="$(csv_files marketplace/plugins/vend/skills/s 3),$(csv_files templates/second-brain/t 2),$(csv_files plugins/p/templates/e 1),$(csv_files scripts/ci/test-x-fixtures/f 2),$(csv_files scripts/hooks/testdata/d 1),$(csv_files plugins/q/evals/case/graders/g 2)"
semantic_row_at "$OUT" "$(ts_hours_ago 2)" "$nc" ""
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && [[ "$out" != *"SEMANTIC-STALE"* ]] && [[ "$out" == *"failed=11 "* ]] && [[ "$out" == *"non_content_failed=11"* ]] \
  && pass "T11d 11 vendored/template/fixture failures -> counted separately, rc=0 OK" || fail "T11d (rc=$rc): $out"

new_sem_fixture t11e
semantic_row_at "$OUT" "$(ts_hours_ago 2)" "" "$(csv_files docs/r 11)"
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 3 ] && [[ "$out" == *"refused=11"* ]] && [[ "$out" == *"SEMANTIC-STALE"* ]] \
  && pass "T11e refusals above the bound -> rc=3 SEMANTIC-STALE" || fail "T11e (rc=$rc): $out"

new_sem_fixture t11f
semantic_row_at "$OUT" "$(ts_hours_ago 2)" "" ""
python3 -c 'import hashlib,json,sys
json.dump({"version":1,"files":{"real.md":hashlib.sha256(open(sys.argv[2],"rb").read()).hexdigest()}},open(sys.argv[1],"w"))' \
  "$OUT/semantic-manifest.json" "$CORPUS/real.md"
backdate_days "$CORPUS/notes/sub.md" 8
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 3 ] && [[ "$out" == *"SEMANTIC-STALE"* ]] && [[ "$out" == *"oldest content unstamped 8."* ]] \
  && pass "T11f a content file unstamped past 7 days -> rc=3 SEMANTIC-STALE" || fail "T11f (rc=$rc): $out"
backdate_days "$CORPUS/notes/sub.md" 7.5
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 3 ] && [[ "$out" == *"oldest content unstamped 7.5d (bound 7d)"* ]] \
  && pass "T11f2 a content file unstamped 7.5 days -> rc=3, not floored under the bound" || fail "T11f2 (rc=$rc): $out"

python3 -c 'import hashlib,json,sys
h=lambda p: hashlib.sha256(open(p,"rb").read()).hexdigest()
json.dump({"version":1,"files":{"real.md":h(sys.argv[2])},"stuck":{"notes/sub.md":{"hash":h(sys.argv[3]),"attempts":1,"reason":"shrink guard: new 12 vs old 25 semantic nodes","new_nodes":12,"old_nodes":25}}},open(sys.argv[1],"w"))' \
  "$OUT/semantic-manifest.json" "$CORPUS/real.md" "$CORPUS/notes/sub.md"
backdate_days "$CORPUS/notes/sub.md" 8
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 3 ] && [[ "$out" == *"oldest content unstamped 8."*"d (bound 7d): notes/sub.md"* ]] \
  && [[ "$out" == *"notes/sub.md held by the shrink guard (new 12 vs old 25 semantic nodes)"* ]] \
  && pass "T11f3 SEMANTIC-STALE names the oldest file and its shrink-guard hold with the counts" || fail "T11f3 (rc=$rc): $out"
python3 -c 'import json,sys;p=sys.argv[1];m=json.load(open(p));m["stuck"]["notes/sub.md"]["reason"]="not extracted: x";json.dump(m,open(p,"w"))' "$OUT/semantic-manifest.json"
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 3 ] && [[ "$out" == *": notes/sub.md"* ]] && [[ "$out" != *"held by the shrink guard"* ]] \
  && pass "T11f3 a file stuck for another reason is named but not reported as held" || fail "T11f3 other reason (rc=$rc): $out"

new_sem_fixture t11l
semantic_row_at "$OUT" "$(ts_hours_ago 2)" "" ""
mkdir -p "$CORPUS/docs/internals"; printf '# secrets\n' > "$CORPUS/docs/internals/secrets.md"
python3 -c 'import hashlib,json,sys
h=lambda f: hashlib.sha256(open(sys.argv[2]+"/"+f,"rb").read()).hexdigest()
s="docs/internals/secrets.md"
json.dump({"version":1,"files":{f:h(f) for f in ("real.md","notes/sub.md")},"stuck":{s:{"hash":h(s),"attempts":3,"reason":"not extracted: x"}}},open(sys.argv[1],"w"))' \
  "$OUT/semantic-manifest.json" "$CORPUS"
backdate_days "$CORPUS/docs/internals/secrets.md" 8
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 3 ] && [[ "$out" == *"(bound 7d): docs/internals/secrets.md"* ]] \
  && pass "T11l control: an unstamped secrets.md not in .graphifyignore -> rc=3 naming it" || fail "T11l control (rc=$rc): $out"
cp "$HERE/../../.graphifyignore" "$CORPUS/.graphifyignore"
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && [[ "$out" == *"backed_off=0 unstamped=0 "* ]] && [[ "$out" != *"SEMANTIC-STALE"* ]] \
  && pass "T11l the repo's .graphifyignore takes secrets.md out of the counts -> rc=0 OK" || fail "T11l (rc=$rc): $out"
printf '# changed\n' > "$CORPUS/notes/sub.md"; backdate_days "$CORPUS/notes/sub.md" 8
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 3 ] && [[ "$out" == *"(bound 7d): notes/sub.md"* ]] \
  && pass "T11l a file .graphifyignore does not name still trips the bound" || fail "T11l other file (rc=$rc): $out"

new_sem_fixture t11m
semantic_row_at "$OUT" "$(ts_hours_ago 2)" "" ""
mkdir -p "$CORPUS/.agents/skills/check-ci" "$CORPUS/.claude/commands"
printf '# stub\n' > "$CORPUS/.agents/skills/check-ci/SKILL.md"; printf '# command\n' > "$CORPUS/.claude/commands/check-ci.md"
python3 -c 'import hashlib,json,sys
h=lambda f: hashlib.sha256(open(sys.argv[2]+"/"+f,"rb").read()).hexdigest()
s=".agents/skills/check-ci/SKILL.md"
json.dump({"version":1,"files":{f:h(f) for f in ("real.md","notes/sub.md",".claude/commands/check-ci.md")},"stuck":{s:{"hash":h(s),"attempts":3,"reason":"not extracted: x"}}},open(sys.argv[1],"w"))' \
  "$OUT/semantic-manifest.json" "$CORPUS"
backdate_days "$CORPUS/.agents/skills/check-ci/SKILL.md" 8
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 3 ] && [[ "$out" == *"(bound 7d): .agents/skills/check-ci/SKILL.md"* ]] \
  && pass "T11m control: an unstamped skill page without .graphifyignore -> rc=3 naming it" || fail "T11m control (rc=$rc): $out"
cp "$HERE/../../.graphifyignore" "$CORPUS/.graphifyignore"
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && [[ "$out" == *"backed_off=0 unstamped=0 "* ]] && [[ "$out" != *"SEMANTIC-STALE"* ]] \
  && pass "T11m the repo's .graphifyignore takes the skill page out of the counts -> rc=0 OK" || fail "T11m (rc=$rc): $out"
printf '# changed\n' > "$CORPUS/.claude/commands/check-ci.md"; backdate_days "$CORPUS/.claude/commands/check-ci.md" 8
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 3 ] && [[ "$out" == *"(bound 7d): .claude/commands/check-ci.md"* ]] \
  && pass "T11m a changed command page still trips the bound" || fail "T11m command page (rc=$rc): $out"

new_sem_fixture t11j
semantic_row_at "$OUT" "$(ts_hours_ago 2)" "" "$(csv_files templates/r 11)"
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && [[ "$out" != *"SEMANTIC-STALE"* ]] \
  && pass "T11j 11 template refusals -> not counted, rc=0 OK" || fail "T11j (rc=$rc): $out"

new_sem_fixture t11k
semantic_row_at "$OUT" "$(ts_hours_ago 2)" "" ""
printf 'not json\n' > "$OUT/semantic-manifest.json"
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 3 ] && [[ "$out" == *"unstamped counts unavailable"* ]] \
  && pass "T11k an unreadable semantic manifest -> rc=3 SEMANTIC-STALE naming it" || fail "T11k (rc=$rc): $out"

new_sem_fixture t11g
semantic_row_at "$OUT" "$(ts_hours_ago 2)" "" ""
mkdir -p "$CORPUS/docs" "$CORPUS/templates"
i=1; while [ "$i" -le 51 ]; do printf '# d%s\n' "$i" > "$CORPUS/docs/d$i.md"; printf '# t%s\n' "$i" > "$CORPUS/templates/t$i.md"; i=$((i+1)); done
printf '{"version":1,"files":{}}\n' > "$OUT/semantic-manifest.json"
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 3 ] && [[ "$out" == *"content unstamped=53"* ]] && [[ "$out" == *" unstamped=53 "* ]] && [[ "$out" == *"non_content_unstamped=0"* ]] \
  && pass "T11g 53 content files unstamped -> rc=3, the 51 template files are not in the corpus at all" || fail "T11g (rc=$rc): $out"
rm -f "$CORPUS"/docs/d*.md
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && [[ "$out" != *"SEMANTIC-STALE"* ]] \
  && pass "T11g2 51 unstamped template files alone -> rc=0 OK" || fail "T11g2 (rc=$rc): $out"

new_sem_fixture t11h
backdate_days "$OUT/graph.json" 10
semantic_row_at "$OUT" "$(ts_hours_ago 72)" "" ""
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 1 ] && [[ "$out" == *"SEMANTIC-STALE"* ]] && pass "T11h stale AST + stale semantic -> rc=1, SEMANTIC-STALE printed" || fail "T11h (rc=$rc): $out"

new_sem_fixture t11i
semantic_row_at "$OUT" "" "" ""
out=$( bash "$SCRIPT" --out "$OUT" --max-age-days 7 2>&1 ); rc=$?
[ "$rc" -eq 3 ] && [[ "$out" == *"SEMANTIC-STALE"* ]] && [[ "$out" == *"age unknown"* ]] \
  && pass "T11i a merge row without a ts -> SEMANTIC-STALE (age unknown), never OK" || fail "T11i (rc=$rc): $out"

OUT="$WS/t12/graphify-out"; mkdir -p "$OUT"
printf '{"nodes":[],"built_at_commit":"5b13e5f169046cf285a51ca21ad47f44064218b5"}\n' > "$OUT/graph.json"
out=$( bash "$SCRIPT" --out "$OUT" --print-built-at 2>/dev/null ); rc=$?
[ "$rc" -eq 0 ] && [ "$out" = "5b13e5f169046cf285a51ca21ad47f44064218b5" ] \
  && pass "T12 --print-built-at prints the commit" || fail "T12 print (rc=$rc): $out"
printf '{"nodes":[],"built_at_commit":"--all"}\n' > "$OUT/graph.json"
out=$( bash "$SCRIPT" --out "$OUT" --print-built-at 2>/dev/null ); rc=$?
[ "$rc" -eq 2 ] && [ -z "$out" ] && pass "T12 a non-SHA built_at_commit prints nothing, rc 2" || fail "T12 invalid (rc=$rc): $out"

mkdir -p "$WS/pubhome/.himmel" "$WS/adopterhome"
printf '{"graphify":{"semantic_api_ok":true}}\n' > "$WS/pubhome/.himmel/config.json"
err=$( HOME="$WS/pubhome" HIMMEL_CONFIG_DIR='' bash "$SCRIPT" --out "$WS/t13/no-such-out" 2>&1 >/dev/null ); rc=$?
want="  Rebuild with: bash $(cd "$HERE" && pwd)/refresh-graph-map.sh --name <N> --corpus-root <path> --maps-dir <vault>/60-Maps --title \"<Title>\" --slug <slug>"
[ "$rc" -eq 2 ] && grep -qxF -- "$want" <<< "$err" \
  && pass "T13 the publisher's REMEDIATION is main's refresh line" || fail "T13 publisher REMEDIATION (rc=$rc): $err"
t13_himmel_out="$(cd "$HERE/../.." && pwd)/graphify-out-t13-no-such-out"
err=$( HOME="$WS/adopterhome" HIMMEL_CONFIG_DIR='' bash "$SCRIPT" --out "$t13_himmel_out" 2>&1 >/dev/null ); rc=$?
case "$err" in
  *refresh-graph-map.sh*) fail "T13 an adopter's REMEDIATION for the himmel graph names refresh-graph-map.sh: $err" ;;
  *"comes from us"*) pass "T13 an adopter's REMEDIATION for the himmel graph says it comes from us" ;;
  *) fail "T13 adopter REMEDIATION (rc=$rc): $err" ;;
esac
err=$( HOME="$WS/adopterhome" HIMMEL_CONFIG_DIR='' bash "$SCRIPT" --out "$WS/t13/no-such-out" 2>&1 >/dev/null ); rc=$?
[ "$rc" -eq 2 ] && grep -qxF -- "$want" <<< "$err" \
  && pass "T13 an adopter's REMEDIATION for another corpus's graph keeps the rebuild line" || fail "T13 adopter other-corpus REMEDIATION (rc=$rc): $err"

if [ "$FAILS" -ne 0 ]; then echo "$FAILS FAILURES"; exit 1; fi
echo "ALL PASS"
