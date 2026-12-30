#!/usr/bin/env bash
# shellcheck disable=SC2015
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MERGE="$HERE/semantic-merge.py"
FAILS=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1"; FAILS=$((FAILS+1)); }

WS="$(mktemp -d "${TMPDIR:-.}/semantic-merge.XXXXXX")" || exit 1; trap 'rm -rf "$WS"' EXIT
WS="$(cd "$WS" && pwd)"; export HOME="$WS/home"; mkdir "$HOME"; unset CLAUDE_GLM_CONFIG_DIR GRAPHIFY_SALUS_LOCAL_OK

FIXTURE="$WS/fixture.py"
cat > "$FIXTURE" <<'PY'
import json, sys

doc = "docs/migration/renamed-identifiers.md"
tsv = "scripts/lib/rename-aliases.tsv"
out, variant, extracted = sys.argv[1], sys.argv[2], sys.argv[3]


def node(i, label, sf, loc, **extra):
    n = {"id": i, "label": label, "source_file": sf, "source_location": loc, "_origin": "semantic"}
    n.update(extra)
    return n


anchor = node("doc", "doc", "docs/anchor.md", "L1")
ghost = node("ghost", tsv, doc, None)
twin = node("twin", tsv, doc, "N13")
nodes = [anchor, ghost, twin]
if variant == "evidence":
    ghost["rationale"] = "explains the alias table"
elif variant == "alone":
    nodes = [anchor, ghost]
elif variant == "otherfile":
    ghost["source_file"] = "docs/other.md"
elif variant == "restoredtwin":
    twin["_restored"] = True
elif variant == "stub":
    ghost["metadata"] = {"graphify_reference_stub": True}


def edge(s, t, rel):
    return {"source": s, "target": t, "relation": rel, "source_file": doc, "_origin": "semantic"}


if extracted == "-":
    edges = [edge("doc", "ghost", "references"), edge("doc", "twin", "references"), edge("doc", "ghost", "mentions")]
    hyper = [{"id": "h1", "nodes": ["doc", "ghost", "twin"], "_origin": "semantic", "source_file": doc}]
    json.dump({"nodes": nodes, "edges": edges, "hyperedges": hyper}, open(out, "w"))
else:
    kept = [n for n in nodes if n["source_file"] != doc]
    fresh = [n for n in nodes if n["source_file"] == doc]
    json.dump({"nodes": kept, "edges": [], "hyperedges": []}, open(out, "w"))
    edges = [edge("doc", n["id"], "references") for n in fresh] + [edge("doc", "ghost", "mentions")] * (len(fresh) > 1)
    hyper = [{"id": "h1", "nodes": ["doc"] + [n["id"] for n in fresh], "source_file": doc}]
    json.dump({"nodes": fresh, "edges": edges, "hyperedges": hyper}, open(extracted, "w"))
PY

REPORT="$WS/report.py"
cat > "$REPORT" <<'PY'
import json, sys

g = json.load(open(sys.argv[1]))
print(",".join(sorted(n["id"] for n in g["nodes"])),
      "|", ",".join(sorted("%s>%s:%s" % (e["source"], e["target"], e["relation"]) for e in g["edges"])),
      "|", ";".join(",".join(h["nodes"]) for h in g.get("hyperedges", [])))
PY

ids() { python3 "$REPORT" "$1" | cut -d'|' -f1; }

unrestore_case() {
  local d="$WS/u$1"; mkdir -p "$d"
  python3 "$FIXTURE" "$d/graph.json" "$2" -
  python3 "$MERGE" unrestore --out "$d" 2>/dev/null || fail "unrestore $1 exited non-zero"
  UROOT="$d"
}

echo "T1: unrestore sets aside an evidence-free unlocated ghost that has a located twin"
unrestore_case 1 base
got="$(python3 "$REPORT" "$UROOT/graph.json")"
[ "$got" = "doc,twin | doc>twin:mentions,doc>twin:references | doc,twin" ] && pass "T1 ghost folded into its twin, no relationship lost" || fail "T1 got: $got"

echo "T2: unrestore keeps a ghost with independent evidence"
unrestore_case 2 evidence
[ "$(ids "$UROOT/graph.json")" = "doc,ghost,twin " ] && pass "T2 evidence node untouched" || fail "T2 got: $(ids "$UROOT/graph.json")"

echo "T3: unrestore keeps an unlocated node with no located twin"
unrestore_case 3 alone
[ "$(ids "$UROOT/graph.json")" = "doc,ghost " ] && pass "T3 lone unlocated node untouched" || fail "T3 got: $(ids "$UROOT/graph.json")"

echo "T4: unrestore keeps same-label nodes of different source files"
unrestore_case 4 otherfile
[ "$(ids "$UROOT/graph.json")" = "doc,ghost,twin " ] && pass "T4 other-file node untouched" || fail "T4 got: $(ids "$UROOT/graph.json")"

echo "T5: unrestore treats a reference-stub-only metadata node as evidence-free"
unrestore_case 5 stub
[ "$(ids "$UROOT/graph.json")" = "doc,twin " ] && pass "T5 stub-only metadata does not protect the ghost" || fail "T5 got: $(ids "$UROOT/graph.json")"

echo "T10: unrestore never folds a ghost into a twin that restore put back and it sets aside"
unrestore_case 10 restoredtwin
got="$(python3 "$REPORT" "$UROOT/graph.json")"
[ "$got" = "doc,ghost | doc>ghost:mentions,doc>ghost:references | " ] && pass "T10 ghost keeps its relationships" || fail "T10 got: $got"

merge_case() {
  local d="$WS/m$1"
  mkdir -p "$d/out" "$d/scratch/graphify-out" "$d/scratch/docs/migration"
  python3 "$FIXTURE" "$d/out/graph.json" "$2" "$d/scratch/graphify-out/graph.json"
  printf 'doc\n' > "$d/scratch/docs/migration/renamed-identifiers.md"
  printf '{"batch": ["docs/migration/renamed-identifiers.md"], "deleted": [], "changed_total": 1, "backlog": 0}' > "$d/plan.json"
  python3 "$MERGE" merge --name t --out "$d/out" --scratch "$d/scratch" --plan "$d/plan.json" >/dev/null 2>&1 || fail "merge $1 exited non-zero"
  MROOT="$d/out"
}

echo "T6: merge folds the ghost into its located twin and keeps every relationship"
merge_case 6 base
got="$(python3 "$REPORT" "$MROOT/graph.json")"
[ "$got" = "doc,twin | doc>twin:mentions,doc>twin:references | doc,twin" ] && pass "T6 folded, edges redirected and deduplicated" || fail "T6 got: $got"

echo "T7: merge keeps a ghost with independent evidence"
merge_case 7 evidence
[ "$(ids "$MROOT/graph.json")" = "doc,ghost,twin " ] && pass "T7 evidence node kept" || fail "T7 got: $(ids "$MROOT/graph.json")"

echo "T8: merge keeps an unlocated node with no located twin"
merge_case 8 alone
[ "$(ids "$MROOT/graph.json")" = "doc,ghost " ] && pass "T8 lone node kept" || fail "T8 got: $(ids "$MROOT/graph.json")"

echo "T9: merge keeps same-label nodes of different source files"
merge_case 9 otherfile
[ "$(ids "$MROOT/graph.json")" = "doc,ghost,twin " ] && pass "T9 other-file node kept" || fail "T9 got: $(ids "$MROOT/graph.json")"

plan_case() {
  local d="$WS/p$1" rel
  mkdir -p "$d/out" "$d/docs/internals" "$d/docs/gen/x"
  for rel in top.md docs/secrets.md docs/internals/secrets.md docs/internals/other.md docs/gen/a.md docs/gen/x/b.md; do printf 'x\n' > "$d/$rel"; done
  printf '%b' "$2" > "$d/.graphifyignore"
  [ -z "${3:-}" ] || printf '%s' "$3" > "$d/out/semantic-manifest.json"
  python3 "$MERGE" plan --root "$d" --out "$d/out" --max-files 20 --plan "$d/plan.json" >/dev/null || fail "plan $1 exited non-zero"
  PLAN="$(python3 -c 'import json,sys;p=json.load(open(sys.argv[1]));print("|".join(" ".join(p[k]) for k in ("batch","deleted","backed_off")))' "$d/plan.json")"
}

echo "T11: a file path in .graphifyignore is not corpus; only that exact path is dropped"
plan_case 11 '# note\ndocs/internals/secrets.md\n'
[ "$PLAN" = "docs/gen/a.md docs/gen/x/b.md docs/internals/other.md docs/secrets.md top.md||" ] && pass "T11 only the named path left the plan" || fail "T11 got: $PLAN"

echo "T12: a glob file path matches inside one path segment, and a leading slash anchors at the root"
plan_case 12 'docs/gen/*.md\n/top.md\n'
[ "$PLAN" = "docs/gen/x/b.md docs/internals/other.md docs/internals/secrets.md docs/secrets.md||" ] && pass "T12 glob and anchored paths dropped, deeper files kept" || fail "T12 got: $PLAN"

echo "T13: a bare name and a negated .graphifyignore exclude no file"
ALL="docs/gen/a.md docs/gen/x/b.md docs/internals/other.md docs/internals/secrets.md docs/secrets.md top.md||"
plan_case 13a 'secrets.md\n'
[ "$PLAN" = "$ALL" ] && pass "T13 a bare name keeps every file" || fail "T13 bare got: $PLAN"
plan_case 13b 'docs/internals/secrets.md\n!docs/internals/secrets.md\n'
[ "$PLAN" = "$ALL" ] && pass "T13 a negation keeps every file" || fail "T13 negation got: $PLAN"

echo "T14: a backed-off file that becomes ignored is planned as deleted, so the merge clears its stuck record"
STUCK="$(python3 -c 'import hashlib,json;print(json.dumps({"version":1,"files":{},"stuck":{"docs/internals/secrets.md":{"hash":hashlib.sha256(b"x\n").hexdigest(),"attempts":3,"reason":"not extracted: x"}}}))')"
plan_case 14 'docs/internals/secrets.md\n' "$STUCK"
[ "$PLAN" = "docs/gen/a.md docs/gen/x/b.md docs/internals/other.md docs/secrets.md top.md|docs/internals/secrets.md|" ] && pass "T14 deleted, no longer backed off" || fail "T14 got: $PLAN"

echo "T15: the repo's own .graphifyignore drops docs/internals/secrets.md, which graphify never extracts"
plan_case 15 "$(cat "$HERE/../../.graphifyignore")"
[[ "$PLAN" != *docs/internals/secrets.md* && "$PLAN" == *docs/internals/other.md* ]] && pass "T15 secrets.md is not corpus, its neighbour is" || fail "T15 got: $PLAN"

echo "T16: the repo's own .graphifyignore takes .agents/skills pages out of the plan, and the merge removes their nodes without a shrink refusal"
D="$WS/p16"
mkdir -p "$D/root/.agents/skills/check-ci" "$D/root/.agents/skills/drift-fix" "$D/root/.claude/commands" "$D/out" "$D/scratch/.claude/commands" "$D/scratch/graphify-out"
for rel in .agents/skills/check-ci/SKILL.md .agents/skills/drift-fix/SKILL.md .claude/commands/check-ci.md; do printf 'x\n' > "$D/root/$rel"; done
printf 'x\n' > "$D/scratch/.claude/commands/check-ci.md"
cp "$HERE/../../.graphifyignore" "$D/root/.graphifyignore"
python3 - "$D" <<'PY'
import json, sys
d = sys.argv[1]
held, stuck, cmd = ".agents/skills/check-ci/SKILL.md", ".agents/skills/drift-fix/SKILL.md", ".claude/commands/check-ci.md"
def node(i, sf):
    return {"id": i, "label": i, "source_file": sf, "source_location": "L1", "_origin": "semantic"}
def edge(s, t, sf):
    return {"source": s, "target": t, "relation": "references", "source_file": sf, "_origin": "semantic"}
json.dump({"version": 1, "files": {held: "old", cmd: "old"}, "stuck": {stuck: {"hash": "old", "attempts": 1, "reason": "not extracted: x"}}},
          open(d + "/out/semantic-manifest.json", "w"))
json.dump({"nodes": [node("h1", held), node("h2", held), node("h3", held), node("s1", stuck), node("s2", stuck), node("cmd", cmd)],
           "edges": [edge("h1", "h2", held), edge("s1", "s2", stuck), edge("cmd", "h1", cmd)], "hyperedges": []},
          open(d + "/out/graph.json", "w"))
json.dump({"nodes": [node("cmd", cmd)], "edges": [], "hyperedges": []}, open(d + "/scratch/graphify-out/graph.json", "w"))
PY
python3 "$MERGE" plan --root "$D/root" --out "$D/out" --max-files 20 --plan "$D/plan.json" >/dev/null || fail "plan 16 exited non-zero"
PLAN="$(python3 -c 'import json,sys;p=json.load(open(sys.argv[1]));print("|".join(" ".join(p[k]) for k in ("batch","deleted","backed_off")))' "$D/plan.json")"
[ "$PLAN" = ".claude/commands/check-ci.md|.agents/skills/check-ci/SKILL.md .agents/skills/drift-fix/SKILL.md|" ] \
  && pass "T16 control: the changed command page is planned, the skill pages are planned as deleted" || fail "T16 plan got: $PLAN"
python3 "$MERGE" merge --name t --out "$D/out" --scratch "$D/scratch" --plan "$D/plan.json" >/dev/null 2>&1 || fail "merge 16 exited non-zero"
[ "$(python3 "$REPORT" "$D/out/graph.json")" = "cmd |  | " ] && pass "T16 only the command page's node is left" || fail "T16 graph got: $(python3 "$REPORT" "$D/out/graph.json")"
got="$(python3 -c 'import json,sys
r=json.loads(open(sys.argv[1]).readlines()[-1]); m=json.load(open(sys.argv[2]))
print(r["shrink_refused"], r["failed"], r["nodes_removed"], sorted(m["files"]), sorted(m["stuck"]))' "$D/out/semantic-runs.jsonl" "$D/out/semantic-manifest.json")"
[ "$got" = "0 0 6 ['.claude/commands/check-ci.md'] []" ] && pass "T16 no shrink refusal, and the skill records left the manifest" || fail "T16 run got: $got"

plan_rc() {
  local d="$1"; shift
  rm -f "$d/plan.json"
  python3 "$MERGE" plan --root "$d/root" --out "$d/out" --max-files 20 --plan "$d/plan.json" "$@" > "$d/said" 2>&1
}

echo "14275-1: folders with a marker or on a list are left out of the plan, with one line"
D="$WS/p14275"
mkdir -p "$D/root/plain" "$D/root/m1/sub" "$D/root/m2" "$D/root/m3" "$D/root/m4" "$D/root/listed" "$D/root/linked" "$D/out" \
  "$HOME/.config/claude-glm" "$HOME/.config/himmel/phi"
for rel in top.md plain/a.md m1/sub/a.md m2/a.md m3/a.md m4/a.md listed/a.md linked/a.md; do printf 'x\n' > "$D/root/$rel"; done
: > "$D/root/m1/.salus"; : > "$D/root/m2/.salus-profile"
echo salus > "$D/root/m3/.graphify-corpus"; echo himmel-code > "$D/root/m4/.graphify-corpus"
ln -s "$D/root" "$D/other-name"
printf '%s\n' "$D/root/LISTED" > "$HOME/.config/claude-glm/phi-roots"
printf '%s\n' "$D/other-name/linked" > "$HOME/.config/himmel/phi/egress-denylist"
plan_rc "$D"; rc=$?
PLAN="$(python3 -c 'import json,sys;print(" ".join(json.load(open(sys.argv[1]))["batch"]))' "$D/plan.json")"
[ "$rc $PLAN" = "0 m4/a.md plain/a.md top.md" ] && pass "14275-1 only the other files are planned" || fail "14275-1 (rc=$rc) got: $PLAN"
grep -q '^semantic-merge: left out 5 file(s) ' "$D/said" && pass "14275-1 one line says how many" || fail "14275-1 said: $(cat "$D/said")"

echo "14275-2: the filter takes the same files out"
got="$(printf '%s\0' ./plain/a.md ./m1/sub/a.md ./m2/a.md ./m3/a.md ./m4/a.md ./listed/a.md ./linked/a.md \
  | python3 "$MERGE" noncontent-filter --root "$D/root" 2>"$D/said" | tr '\0' ' ')"
[ "$got" = "./plain/a.md ./m4/a.md " ] && pass "14275-2 same files" || fail "14275-2 got: $got"
grep -q '^semantic-merge: left out 5 file(s) ' "$D/said" && pass "14275-2 one line says how many" || fail "14275-2 said: $(cat "$D/said")"

echo "14275-3: a marked corpus is not planned, except for a model on this computer; the baseline is still stamped"
D="$WS/q14275"
mkdir -p "$D/root" "$D/out"; printf 'x\n' > "$D/root/a.md"; : > "$D/root/.salus"
plan_rc "$D"; rc=$?
[ "$rc" -eq 2 ] && [ ! -e "$D/plan.json" ] && pass "14275-3 exit 2, no plan" || fail "14275-3 (rc=$rc): $(cat "$D/said")"
GRAPHIFY_SALUS_LOCAL_OK=1 plan_rc "$D"; rc=$?
[ "$rc" -eq 2 ] && [ ! -e "$D/plan.json" ] && pass "14275-3 the variable alone changes nothing" || fail "14275-3 variable alone (rc=$rc): $(cat "$D/said")"
GRAPHIFY_SALUS_LOCAL_OK=1 plan_rc "$D" --backend ollama; rc=$?
[ "$rc" -eq 0 ] && [ -e "$D/plan.json" ] && pass "14275-3 variable and local model: planned" || fail "14275-3 local model (rc=$rc): $(cat "$D/said")"
python3 "$MERGE" seed --root "$D/root" --out "$D/out" > "$D/said" 2>&1 && grep -q '"a.md"' "$D/out/semantic-manifest.json" && pass "14275-3 seed stamps the file" || fail "14275-3 seed: $(cat "$D/said")"
plan_rc "$D" --listing; rc=$?
[ "$rc" -eq 0 ] && [ -e "$D/plan.json" ] && pass "14275-3 a listing that sends nothing is planned" || fail "14275-3 listing (rc=$rc): $(cat "$D/said")"

echo "14275-4: a folder or a list that can't be read stops the plan"
D="$WS/r14275"
mkdir -p "$D/root/shut" "$D/out"; printf 'x\n' > "$D/root/a.md"
if [ "$(id -u)" -eq 0 ]; then
  pass "14275-4 folder: not tried as root"
else
  chmod 000 "$D/root/shut"; GIT_CEILING_DIRECTORIES="$WS" plan_rc "$D"; rc=$?; chmod 700 "$D/root/shut"
  [ "$rc" -eq 2 ] && [ ! -e "$D/plan.json" ] && pass "14275-4 folder: exit 2, no plan" || fail "14275-4 folder (rc=$rc): $(cat "$D/said")"
  git init -q "$D/root" || fail "14275-4 git init"; chmod 000 "$D/root/shut"; plan_rc "$D"; rc=$?; chmod 700 "$D/root/shut"; rm -rf "$D/root/.git"
  [ "$rc" -eq 2 ] && [ ! -e "$D/plan.json" ] && pass "14275-4 folder under git: exit 2, no plan" || fail "14275-4 folder under git (rc=$rc): $(cat "$D/said")"
fi
rm "$HOME/.config/claude-glm/phi-roots"; mkdir "$HOME/.config/claude-glm/phi-roots"
plan_rc "$D"; rc=$?
[ "$rc" -eq 2 ] && [ ! -e "$D/plan.json" ] && pass "14275-4 list: exit 2, no plan" || fail "14275-4 list (rc=$rc): $(cat "$D/said")"
rmdir "$HOME/.config/claude-glm/phi-roots"; printf '# a word\nnotes/private\n' > "$HOME/.config/claude-glm/phi-roots"
plan_rc "$D"; rc=$?
[ "$rc" -eq 2 ] && [ ! -e "$D/plan.json" ] && pass "14275-4 a line that is not a full path: exit 2, no plan" || fail "14275-4 line (rc=$rc): $(cat "$D/said")"
grep -q "refused: line 2 of $HOME/.config/claude-glm/phi-roots is not a full path" "$D/said" && ! grep -q notes/private "$D/said" && pass "14275-4 the list and the line number are named, not the line" || fail "14275-4 said: $(cat "$D/said")"
rm -rf "$HOME/.config"
plan_rc "$D"; rc=$?
[ "$rc" -eq 0 ] && [ -e "$D/plan.json" ] && pass "14275-4 no list at all: planned" || fail "14275-4 no list (rc=$rc): $(cat "$D/said")"

echo "14275-5: a marker that names no known corpus stops the plan"
D="$WS/s14275"
mkdir -p "$D/root/sub" "$D/out"; printf 'x\n' > "$D/root/sub/a.md"; echo 'salus # note' > "$D/root/sub/.graphify-corpus"
plan_rc "$D"; rc=$?
[ "$rc" -eq 2 ] && [ ! -e "$D/plan.json" ] && pass "14275-5 exit 2, no plan" || fail "14275-5 (rc=$rc): $(cat "$D/said")"

echo "14275-6: with the local model opt-in, a marked folder below an unmarked corpus is still left out"
D="$WS/t14275"
mkdir -p "$D/root/m" "$D/out"; printf 'x\n' > "$D/root/a.md"; printf 'x\n' > "$D/root/m/a.md"; : > "$D/root/m/.salus"
GRAPHIFY_SALUS_LOCAL_OK=1 plan_rc "$D" --backend ollama; rc=$?
PLAN="$(python3 -c 'import json,sys;print(" ".join(json.load(open(sys.argv[1]))["batch"]))' "$D/plan.json")"
[ "$rc $PLAN" = "0 a.md" ] && pass "14275-6 only the other file" || fail "14275-6 (rc=$rc) got: $PLAN"

echo "14275-7: the filter takes out a link to a file in a marked folder"
ln -s "$D/root/m/a.md" "$D/root/link.md"
got="$(printf '%s\0' ./a.md ./link.md | python3 "$MERGE" noncontent-filter --root "$D/root" 2>"$D/said" | tr '\0' ' ')"
[ "$got" = "./a.md " ] && pass "14275-7 the link is left out" || fail "14275-7 got: $got"

echo "14275-8: a list line that differs in case above a link still names the folder"
D="$WS/u14275"
mkdir -p "$D/root/cased" "$D/out" "$HOME/.config/claude-glm"; printf 'x\n' > "$D/root/a.md"; printf 'x\n' > "$D/root/cased/a.md"
ln -s "$D/root" "$D/other-name"
printf '%s\n' "$D/OTHER-NAME/cased" > "$HOME/.config/claude-glm/phi-roots"
plan_rc "$D"; rc=$?
PLAN="$(python3 -c 'import json,sys;print(" ".join(json.load(open(sys.argv[1]))["batch"]))' "$D/plan.json")"
rm -rf "$HOME/.config"
[ "$rc $PLAN" = "0 a.md" ] && pass "14275-8 only the other file" || fail "14275-8 (rc=$rc) got: $PLAN"

echo
[ "$FAILS" -eq 0 ] && echo "all passed" || { echo "$FAILS failed"; exit 1; }
