#!/usr/bin/env bash
# evidence: The wizard's graph-refresh cadence line and the installer journey page both say himmel's graph gets an hourly structural and a daily semantic refresh and that the Luna graph is off unless opted in, with no weekly or Luna-graphed wording left.
# not-shown: A live wizard run printing the cadence menu, and the installer page rendered in a browser.
# mutate: scripts/himmelctl/lib/cadence-registry.json::"description": "hourly free structural (AST) refresh + daily semantic refresh of himmel's graphify graph, PLUS an opt-in 6-hourly refresh+publish+auto-merge-PR task for himmel's own graph (arm --with-publish); the luna graph is off unless opted in (arm --luna-only)",
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
command -v node >/dev/null 2>&1 || fail "node is missing"

cli_dir=scripts/himmelctl
registry="$cli_dir/lib/cadence-registry.json"
guide_dir=docs/guide
guide="$guide_dir/installer-journey.html"
bin="$cli_dir/bin.js"
[ -f "$registry" ] && [ -f "$guide" ] && [ -f "$bin" ] || fail "the registry, the guide or bin.js is missing"

desc="$(node -e '
const reg = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
const row = reg.cadences.find((r) => r.id === "graphmap");
if (!row) process.exit(1);
process.stdout.write(row.description);
' "$registry")" || fail "no graphmap row in the registry"
echo "wizard graphmap line: $desc"

case "$desc" in
    *[Ww]eekly*) fail "the wizard graphmap line still says weekly" ;;
    *"luna/himmel"*) fail "the wizard graphmap line still says the luna and himmel graphs are both refreshed" ;;
esac
for want in "hourly free structural (AST)" "daily semantic refresh of himmel" "luna graph is off unless opted in"; do
    case "$desc" in
        *"$want"*) ;;
        *) fail "the wizard graphmap line does not say: $want" ;;
    esac
done

grep -q 'r\.description' "$bin" || fail "bin.js no longer builds the cadence menu from the registry description"

row="$(grep -F -- "id: 'graphmap', req: 'vault', d:" "$guide")" || fail "the installer page has no graphmap row"
echo "installer page row: $row"
case "$row" in
    *[Ww]eekly*) fail "the installer page graphmap row says weekly" ;;
    *"luna/himmel"*) fail "the installer page graphmap row still says the luna and himmel graphs are both refreshed" ;;
esac
for want in "hourly free structural (AST)" "daily semantic refresh" "luna graph is opt-in"; do
    case "$row" in
        *"$want"*) ;;
        *) fail "the installer page graphmap row does not say: $want" ;;
    esac
done

[ -e .git ] || git init -q . >/dev/null 2>&1 || fail "no git root for the cadence registry test"
out="$(bash scripts/himmelctl/test/test-wizard-cadence-registry.sh 2>&1)"
rc=$?
echo "   cadence registry test exit code: $rc, last line: $(printf '%s\n' "$out" | tail -n 1)"
[ "$rc" -eq 0 ] || fail "the cadence registry test does not pass"
case "$out" in
    *"ok: case d"*) ;;
    *) fail "the cadence registry test has no graphmap wording case" ;;
esac

echo "EVIDENCE-CLAIM holds"
