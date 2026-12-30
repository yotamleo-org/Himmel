#!/usr/bin/env bash
# evidence: a core-profile project install into an adopter repo plans the starter plugin set and status does not report the rest of the floor as missing, while the himmel clone itself and another profile keep the whole floor.
# not-shown: a real claude plugin install or reconcile (only the planned installer arguments and the status read are shown), and the non-POSIX drive-letter path anchor
# mutate: scripts/himmelctl/lib/probes.js::return !sameProjectPath(real(ctx.targetPath || ctx.repoRoot), real(ctx.repoRoot));
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
command -v node >/dev/null 2>&1 || fail "no node"
w="$(mktemp -d "${TMPDIR:?}/ev-13008.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

export HOME="$w/u"
unset CLAUDE_CONFIG_DIR HIMMEL_PROFILE
mkdir -p "$HOME/.claude/plugins" "$w/adopter" "$w/install"
printf '{"plugins":{"himmel-ops@himmel":[{"scope":"user","installPath":"%s"}]}}\n' "$w/install" > "$HOME/.claude/plugins/installed_plugins.json"

cat > "$w/probe.js" <<'JS'
const path = require('path');
const [repo, adopter] = process.argv.slice(2);
const lib = (n) => require(path.join(repo, 'scripts', 'himmelctl', 'lib', n));
const { planInstall } = lib('install-engine.js');
const { verifyPluginSet } = lib('probes.js');
const ctx = (targetPath, profile) => ({ repoRoot: repo, targetPath, scope: 'project', profile, env: process.env });
const flags = (c) => {
  const args = planInstall([{ id: 'plugins', install: { type: 'plugins' } }], c)[0].args.slice(1);
  return args.join(' ');
};
console.log(`adopter core: ${flags(ctx(adopter, 'core'))}`);
console.log(`himmel clone core: ${flags(ctx(repo, 'core'))}`);
console.log(`adopter operator: ${flags(ctx(adopter, 'operator'))}`);
if (typeof verifyPluginSet === 'function') {
  const r = verifyPluginSet({ 'himmel-ops@himmel': true }, ctx(adopter, 'core'), {});
  console.log(`status missing floor: ${/missing:/.test((r && r.problem) || '') ? 'yes' : 'no'}`);
}
JS

out="$(node "$w/probe.js" "$repo" "$w/adopter" 2>&1)" || fail "the planner did not run"
printf '%s\n' "$out"

grep -qxF 'adopter core: --scope project --strip-user-enable --plugin-set starter' <<<"$out" || fail "the adopter install does not ask for the starter set"
grep -qxF 'himmel clone core: --scope project --strip-user-enable' <<<"$out" || fail "the himmel clone lost the whole floor"
grep -qxF 'adopter operator: --scope project --strip-user-enable' <<<"$out" || fail "the operator profile lost the whole floor"
grep -qxF 'status missing floor: no' <<<"$out" || fail "status reports the rest of the floor as missing"

echo "EVIDENCE-CLAIM holds"
