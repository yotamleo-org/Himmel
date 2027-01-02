#!/usr/bin/env bash
# evidence: CI compares the lane guide with the lane list: it passes on the tree and fails when the guide's models, default model, quota pool or status for a lane is changed.
# verify: feature
# mutate: scripts/lanes/lane-guide-parity.mjs::if (got[i] !== want[i])
# not-shown: a live CI run of the step, which is read from the workflow file here (https://docs.github.com/en/actions)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
lanes=scripts/lanes
check="$lanes/lane-guide-parity.mjs"
guide=docs/internals/lane-calibration.md

echo "the workflow step"
grep -Fq "node $check" .github/workflows/ci.yml || fail "CI runs no lane guide check"
echo "CI runs the check"

echo "the tree"
node "$check" || fail "the guide and the list disagree on the tree"

work="$(mktemp -d "${TMPDIR:?}/ev-11568.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
mkdir -p "$work/scripts/lanes" "$work/scripts/handover" "$work/docs/internals" || fail "no scratch tree"
for f in scripts/lanes/lanes.json scripts/handover/critics.json scripts/claude-openrouter; do
    cp "$f" "$work/$f" || fail "cannot copy $f"
done

seeded() {
    local field="$1" lane="$2" column="$3" out rc
    # shellcheck disable=SC2016
    node -e '
const fs = require("fs");
const [from, to, lane, column] = process.argv.slice(1);
const out = fs.readFileSync(from, "utf8").split("\n");
const start = out.indexOf("<!-- lane-facts:start -->");
const i = out.findIndex((l, n) => n > start && l.startsWith(`| \`${lane}\` |`));
if (start < 0 || i < 0) process.exit(1);
const cells = out[i].split("|");
cells[Number(column)] = " `seeded-mismatch` ";
out[i] = cells.join("|");
fs.writeFileSync(to, out.join("\n"));
' "$guide" "$work/$guide" "$lane" "$column" || fail "no facts row for $lane"
    echo "seeded mismatch: $lane $field"
    out="$(node "$check" --root "$work" 2>&1)"
    rc=$?
    printf '%s\n' "$out"
    [ "$rc" -eq 1 ] || fail "a changed $field passed (exit $rc)"
    [[ "$out" == *"$lane $field:"* ]] || fail "the failure does not name $lane $field"
}

seeded models haiku 2
seeded "default model" codex-t3 3
seeded "quota pool" antigravity-t3 4
seeded status openrouter-claude 5

echo "the dropped-terms scan outside the facts table"
terms=scripts/docs/test-docs-dropped-terms.sh
# shellcheck source=/dev/null
. scripts/lib/current-models.sh || fail "cannot load the model check"
eval "$(sed -n '/^model_hits() {$/,/^}$/p' "$terms")"
declare -F model_hits >/dev/null || fail "the scan has no lane facts exemption"
selectable_ids="$(node -e '
const result = require("./scripts/lib/supported-models.cjs").list();
if (!result.ok) process.exit(1);
for (const model of result.models) if (model.status === "selectable") console.log(model.id);
')" || fail "cannot read the selectable models"
example="$(grep -Ex "$(current_models_family_regex)" <<< "$selectable_ids" | head -n 1)"
[ -n "$example" ] || fail "no selectable model in a scanned family"
# shellcheck disable=SC2034
tmp="$work"
printf '%s\n' '<!-- lane-facts:start -->' "$example" '<!-- lane-facts:end -->' > "$work/$guide" || fail "cannot write the fixture"
[ -z "$(model_hits "$work" "$guide")" ] || fail "a selectable id in the facts table is refused"
echo "$example inside the markers: allowed"
printf '%s\n' "$example" >> "$work/$guide"
[[ "$(model_hits "$work" "$guide")" == *"$example"* ]] || fail "a selectable id outside the facts table passes"
echo "$example outside the markers: refused"

lint="$PWD/scripts/lint/exit-parity.sh"
cd "$work" || fail "cannot enter the scratch tree"
git init -q || fail "cannot set up the exit check"
printf '%s\n' '#!/usr/bin/env bash' '# Exit: 0 ok' 'exit "96"' > sample.sh || fail "cannot write the sample"
git add sample.sh || fail "cannot stage the sample"
out="$(bash "$lint" --staged 2>&1)"
rc=$?
[[ "$rc" == 1 && "$out" == *"does not list 96"* ]] || fail "expected an undocumented exit 96, got $out"
echo "$out"

echo "EVIDENCE-CLAIM holds"
exit 0
