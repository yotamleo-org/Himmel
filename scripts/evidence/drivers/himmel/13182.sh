#!/usr/bin/env bash
# evidence: when the shard plan job leaves no output, ci.yml on a pull request starts shards 1 to 20 as k/20 and the aggregator expects 20, while nightly and manual runs stay at 8 of 8 and a real plan still wins.
# verify: fix
# mutate: scripts/ci/test-plan-shards.sh::pull_request) echo "$(seq 1 20
# not-shown: a live Actions run whose plan job times out and its 20 shard jobs running their suites (https://docs.github.com/actions); the three expressions are read from ci.yml and evaluated here
set -u

cd "${EVIDENCE_REPO:-.}" || { echo "setup: no checkout"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: node is absent"; exit 2; }
[ -f .github/workflows/ci.yml ] && [ -f scripts/ci/test-plan-shards.sh ] || { echo "setup: ci.yml or the planner suite is absent"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-13182.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HIMMEL_TMP_ROOT="$w"
bad=""

cat > "$w/sites.js" <<'JS'
const [file, event, shards, total] = process.argv.slice(2);
const text = require('fs').readFileSync(file, 'utf8');
const github = { event_name: event };
const needs = { plan: { outputs: { shards, shard_total: total } } };
const at = (site) => {
    const all = [...text.matchAll(site)];
    if (all.length !== 1) { console.log(`setup: ${all.length} matches for ${site}`); process.exit(2); }
    return new Function('github', 'needs', 'fromJSON', `return (${all[0][1]});`)(github, needs, JSON.parse);
};
const list = at(/^ +shard: \$\{\{ (.+) \}\}$/gm);
const run = at(/home-canary\.sh --shard \$\{\{ matrix\.shard \}\}\/\$\{\{ (.+) \}\} \.$/gm);
const agg = at(/^ +SHARD_TOTAL: \$\{\{ (.+) \}\}(?=\n        run: \|\n          bash scripts\/ci\/impacted-selection\.sh)/gm);
console.log(`shards ${list[0]}-${list[list.length - 1]} (${list.length}), run k/${run}, aggregator ${agg}`);
JS
row() {
    local got
    got="$(node "$w/sites.js" .github/workflows/ci.yml "$2" "$3" "$4")" || { echo "$got"; exit 2; }
    echo "$1: $got"
    [ "$got" = "$5" ] || { bad="$bad [$1]"; echo "   expected: $5"; }
}

echo "== 1. the three ci.yml sites, evaluated"
row "pull request, plan left no output" pull_request "" "" "shards 1-20 (20), run k/20, aggregator 20"
row "nightly or main sweep, no plan" schedule "" "" "shards 1-8 (8), run k/8, aggregator 8"
row "manual run, no plan" workflow_dispatch "" "" "shards 1-8 (8), run k/8, aggregator 8"
row "pull request, plan chose 3 shards" pull_request "[1,2,3]" 3 "shards 1-3 (3), run k/3, aggregator 3"

echo
echo "== 2. the committed suite holds the sites together (its PS28 rows)"
bash scripts/ci/test-plan-shards.sh > "$w/suite.out" 2>&1 || bad="$bad [suite exit $?]"
grep -E '^ *(PASS|FAIL) +PS28' "$w/suite.out"
ok="$(grep -cE '^ *PASS +PS28' "$w/suite.out")"
red="$(grep -cE '^ *FAIL +PS28' "$w/suite.out")"
echo "PS28 rows: $ok passed, $red failed"
if [ "$ok" -ne 7 ] || [ "$red" -ne 0 ]; then bad="$bad [suite rows]"; fi

echo
if [ -z "$bad" ]; then echo 'EVIDENCE-CLAIM holds'; else echo "EVIDENCE-CLAIM fails: not as claimed:$bad"; exit 1; fi
