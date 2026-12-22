#!/usr/bin/env bash
# evidence: a line inserted above every target the workflow page cites no longer fails the page drift suite while a reworded target still does, the old suite failed on the same shifted tree, and two merges that are each green alone fail the profile matrix suite once combined, which the push-to-main job runs from the tree-invariant list.
# verify: fix
# mutate: scripts/ci/tree-invariant-suites.txt::profile-matrix\.(mjs|json)|plugin-profiles\.json)
set -u
# not-shown: the Actions run itself (https://docs.github.com/en/actions/managing-workflow-runs-and-deployments/managing-workflow-runs/manually-running-a-workflow), the alert issue workflow-red.yml opens, and the other rows of the tree-invariant list
cd "${EVIDENCE_REPO:-.}" || exit 2

[ -f scripts/docs/test-workflow-page-drift.sh ] || { echo "setup: the page drift suite is absent"; exit 2; }
[ -f .github/workflows/main-tree-checks.yml ] || { echo "setup: the push-to-main workflow is absent"; exit 2; }
command -v git >/dev/null 2>&1 || { echo "setup: git is absent"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: node is absent"; exit 2; }
base_ref="${EV_BASE_REF:-origin/main}"
git cat-file -e "$base_ref:scripts/docs/test-workflow-page-drift.sh" 2>/dev/null || { echo "setup: $base_ref has no page drift suite"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-13158.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HIMMEL_TMP_ROOT="$w"
bad=""

echo "== 1. shifted line: a line above every cited target"
t="$w/tree"
mkdir -p "$t"
git archive HEAD scripts docs marketplace .agents .github 2>/dev/null | tar -x -C "$t"
git show "$base_ref:scripts/docs/test-workflow-page-drift.sh" > "$t/scripts/docs/test-workflow-page-drift-old.sh"
cited="$(node -e 'const m=require(process.argv[1]);const s=new Set();for(const x of [...m.nodes,...m.edges])if(x.source)s.add(x.source.file);console.log([...s].join("\n"))' "$t/docs/guide/dev-graph/graph.json")"
echo "cited files: $(printf '%s\n' "$cited" | wc -l | tr -d ' ')"
for f in $cited; do
    printf '\n' | cat - "$t/$f" > "$t/$f.shift" && mv "$t/$f.shift" "$t/$f"
done
bash "$t/scripts/docs/test-workflow-page-drift.sh" "$t" > "$w/new.out" 2>&1; new_rc=$?
echo "new suite on the shifted tree: exit $new_rc"
[ "$new_rc" -eq 0 ] || { bad="$bad new-shift"; grep -E '^(FAIL|not ok)' "$w/new.out" | head -5; }
bash "$t/scripts/docs/test-workflow-page-drift-old.sh" "$t" > "$w/old.out" 2>&1; old_rc=$?
echo "old suite on the same tree: exit $old_rc"
if [ "$old_rc" -eq 0 ] || ! grep -q 'moved to line' "$w/old.out"; then bad="$bad old-not-red"; echo "the old suite did not go red on the shift"; fi
echo "the old suite names $(grep -c 'moved to line' "$w/old.out") moved lines"

echo
echo "== 2. control: a cited text really gone still fails"
first="$(printf '%s\n' "$cited" | head -1)"
node -e 'const fs=require("fs");const m=require(process.argv[1]);const x=[...m.nodes,...m.edges].find(x=>x.source&&x.source.file===process.argv[2]);const p=process.argv[3];fs.writeFileSync(p,fs.readFileSync(p,"utf8").split(x.source.text).join("REWORDED"))' "$t/docs/guide/dev-graph/graph.json" "$first" "$t/$first"
bash "$t/scripts/docs/test-workflow-page-drift.sh" "$t" > "$w/gone.out" 2>&1; gone_rc=$?
echo "new suite with the text of $first reworded: exit $gone_rc"
if [ "$gone_rc" -eq 0 ] || ! grep -q 'the text is gone' "$w/gone.out"; then bad="$bad gone-not-red"; echo "a reworded target did not fail"; fi
echo "the new suite names $(grep -c 'the text is gone' "$w/gone.out") missing texts"

echo
echo "== 3. two merges, each green alone, red together"
r="$w/repo"
mkdir -p "$r"
git archive HEAD scripts marketplace .agents .codex docs .github 2>/dev/null | tar -x -C "$r"
git -C "$r" init -q -b main
git -C "$r" config user.email ev@example.invalid
git -C "$r" config user.name ev
id="zzdemo@himmel"
node -e 'const fs=require("fs");const p=process.argv[1];const m=JSON.parse(fs.readFileSync(p,"utf8"));m.pluginPortability[process.argv[2]]={portable:[],claudeOnly:[],skills:[],mcp:[],source:"installed 000000000000"};fs.writeFileSync(p,JSON.stringify(m,null,2)+"\n")' "$r/scripts/lanes/profile-matrix.json" "$id"
git -C "$r" add -A >/dev/null && git -C "$r" commit -qm base
suite=scripts/lanes/tests/profile-matrix.test.mjs
run_suite() { ( cd "$1" && node --test "$suite" > "$w/pm.out" 2>&1 ); }
run_suite "$r"; base_rc=$?
echo "base (row present, nothing enables it): exit $base_rc"
[ "$base_rc" -eq 0 ] || { bad="$bad base-red"; grep -m3 -E 'zzdemo|problem' "$w/pm.out"; }
git -C "$r" checkout -q -b a
node -e 'const fs=require("fs");const p=process.argv[1];const m=JSON.parse(fs.readFileSync(p,"utf8"));delete m.pluginPortability[process.argv[2]];fs.writeFileSync(p,JSON.stringify(m,null,2)+"\n")' "$r/scripts/lanes/profile-matrix.json" "$id"
git -C "$r" commit -qam "a: drop the unused row"
run_suite "$r"; a_rc=$?
echo "change A alone (row dropped, nobody enables it): exit $a_rc"
[ "$a_rc" -eq 0 ] || { bad="$bad a-red"; grep -m3 -E 'zzdemo|problem' "$w/pm.out"; }
git -C "$r" checkout -q main
git -C "$r" checkout -q -b b
node -e 'const fs=require("fs");const p=process.argv[1];const m=JSON.parse(fs.readFileSync(p,"utf8"));const roles=m.profiles;const k=Object.keys(roles).find(n=>roles[n]&&Array.isArray(roles[n].enable));roles[k].enable.push(process.argv[2]);fs.writeFileSync(p,JSON.stringify(m,null,2)+"\n")' "$r/scripts/lanes/plugin-profiles.json" "$id"
git -C "$r" commit -qam "b: enable the plugin"
run_suite "$r"; b_rc=$?
echo "change B alone (a role enables it, row present): exit $b_rc"
[ "$b_rc" -eq 0 ] || { bad="$bad b-red"; grep -m3 -E 'zzdemo|problem' "$w/pm.out"; }
git -C "$r" merge -q --no-edit a >/dev/null 2>&1 || { bad="$bad merge-conflict"; echo "merge conflicted"; }
run_suite "$r"; both_rc=$?
echo "A and B merged: exit $both_rc"
[ "$both_rc" -ne 0 ] || { bad="$bad both-green"; echo "the merged tree was green"; }
grep -m1 -o -E 'zzdemo@himmel: no pluginPortability row' "$w/pm.out"
if grep -qF 'scripts/lanes/tests/profile-matrix.test.mjs' scripts/ci/tree-invariant-suites.txt; then echo "the push job runs this suite: it is a row of tree-invariant-suites.txt"; else bad="$bad not-in-list"; echo "the suite is not in the list"; fi

echo
if [ -z "$bad" ]; then echo "RESULT: all checks held"; else echo "RESULT: failed:$bad"; exit 1; fi
