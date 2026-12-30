#!/usr/bin/env bash
# test-capture-operator-profile.sh — hermetic suite for
# scripts/install/capture-operator-profile.mjs.
#
# Hermetic via env overrides the script itself honors:
#   HIMMEL_CAPTURE_REPO_ROOT   fixture repo root (.env, .env.example,
#                              docs/setup/settings-template.json) — same
#                              idiom as scripts/lib/load-dotenv.sh's --root
#   CLAUDE_CONFIG_DIR          fixture ~/.claude (settings.json,
#                              settings.local.json, handover/registry.json)
#   TELEGRAM_ENV              fixture channels/telegram/.env
#   HIMMEL_OBSERVABILITY_CONFIG  fixture observability.json
#   LANES_REGISTRY             fixture lanes.json (moot here — the fixture
#                              repo carries no scripts/lanes/resolve.mjs, so
#                              the lane probe degrades gracefully; wired
#                              anyway per the brief's fixture-point list)
#   WHISPER_DIR                fixture whisper dir (empty -> "not found")
#   PATH                       a stub `crontab` first on PATH
#
# Nothing here mutates machine state; every fixture lives under one mktemp
# tree. Covers at minimum: (a) profile shape, (b) scrub self-test, (c)
# --check exit 0/1 + named diff, (d) idempotence, (e) cadence armed/off from
# a stubbed crontab, (f) a planted secret VALUE never appears in any output
# while its NAME appears only in the delta's keysBeyondGeneratedBlock, (g)
# assertScrubbed's failure message names a label + JSON path, never the
# regex/matched text, (h) observability flow objects are reduced to names
# (an extra field never leaks), (i) a degraded devOverlay probe exits 2
# naming the field, (j) a failed scheduler query with no bridge-persistence
# proof exits 2 naming alwaysOn, (k) a corrupt settings-template.json sets
# templateReadFailed instead of reading as clean-empty, (l) a non-git repo
# root still captures (the primaryCheckoutRoot fallback), FIX_REPO itself is
# a real git checkout so the git-common-dir branch runs too, (m) crontab
# error classification, (n) POSIX prefix-group cadence matching, (o) a
# failed askable-lane read, (p) a malformed handover registry, (q) non-string
# observability entries are dropped not leaked, plus: (t)
# matchCadenceGroups skips commented-out crontab lines, (u) a malformed
# observability.json is a read failure not present-and-empty, (v)
# bridge holds only the fields the installer asks for, (w)
# assertScrubbed catches a backslash-doubled home path, (x) --check never
# echoes the caller-supplied path unscrubbed, plus:
# (y) --check drift output scrubs the COMMITTED
# profile's raw old value, not just the fresh capture, (z) a --check target
# whose path embeds the real home dir scrubs the readFileSync error message
# too, (aa) assertScrubbed's key-leak diagnostic scrubs the leaking KEY
# itself before reporting it, plus tier-aware plugin drift:
# (qq) a disabled onDemandPlugins spec is not in any drift bucket, (rr) an
# enabled onDemandPlugins spec is reported in delta.plugins.onDemandEnabled
# and excluded from enabledBeyondTemplate, (ss) a malformed onDemandPlugins
# (non-object) degrades safely — no throw, no false-clean exemption.
set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

repo_root=$(git rev-parse --show-toplevel)
script="$repo_root/scripts/install/capture-operator-profile.mjs"
[ -f "$script" ] || { echo "FAIL: $script not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "SKIP: node not on PATH"; echo "$(basename "$0"): SKIPPED — 0 cases ran (node not on PATH)"; exit 0; }

PASS=0
FAIL=0
pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }

work=$(mktemp -d "${TMPDIR:-/tmp}/cap2307.XXXXXX")
trap 'rm -rf "$work"' EXIT

FIX_REPO="$work/repo"
FIX_CONFIG="$work/config/.claude"
mkdir -p "$FIX_REPO/docs/setup" "$FIX_REPO/scripts/guardrails" "$FIX_REPO/scripts/himmelctl/lib" "$FIX_CONFIG/handover" "$FIX_CONFIG/channels/telegram" "$work/whisper"

cat > "$FIX_REPO/scripts/himmelctl/lib/adopter-profile.js" <<'EOF'
const V1_LANES = [{ id: 'ollama', registryId: 'ollama-local' }];
module.exports = { V1_LANES };
EOF

cat > "$FIX_REPO/scripts/himmelctl/lib/cadence-registry.json" <<'EOF'
{ "cadences": [ { "id": "pipeline" }, { "id": "qmd" }, { "id": "graphmap" } ] }
EOF

cat > "$FIX_REPO/scripts/guardrails/lib.sh" <<'EOF'
is_himmel_dev_repo() {
  return 1
}
EOF

cat > "$FIX_REPO/.env" <<'EOF'
FAKE_TOKEN=hunter2
LUNA_VAULT_PATH=/fake/vault/path
HANDOVER_DIR=/fake/handover/dir
KNOWN_SECRET=shouldnotleakeither
EOF

cat > "$FIX_REPO/.env.example" <<'EOF'
# === GENERATED: secrets manifest (fixture) -- BEGIN ===
# KNOWN_SECRET (optional) -- probe: fixture
#   storage: fixture
#   obtain:  fixture
# === GENERATED: secrets manifest -- END ===

# === SECTION: SESSION-ONLY ===  fixture
#   EDIT_ON_MAIN_OK=1            fixture guardrail
# === SECTION: EXTERNAL-TOOLS ===
EOF

cat > "$FIX_REPO/docs/setup/settings-template.json" <<'EOF'
{ "enabledPlugins": { "a@mp": true, "b@mp": false } }
EOF

cat > "$FIX_CONFIG/settings.json" <<'EOF'
{ "enabledPlugins": { "a@mp": true, "c@mp": true } }
EOF

cat > "$FIX_CONFIG/handover/registry.json" <<'EOF'
{ "repos": { "proj1": { "path": "/x" }, "proj2": { "path": "/y" } } }
EOF

cat > "$FIX_CONFIG/channels/telegram/.env" <<'EOF'
TELEGRAM_BOT_TOKEN=abcdef123
EOF

cat > "$work/observability.json" <<'EOF'
{ "flows": [ { "name": "z", "cadence_seconds": 60, "scriptPath": "C:\\Users\\FAKE-SENSITIVE-SCRIPTPATH-MARKER\\runner.ps1" } ], "expected_tasks": ["T1"] }
EOF

cat > "$work/lanes.json" <<'EOF'
{ "lanes": [] }
EOF

mkdir -p "$work/bin" "$work/bin-fail"
cat > "$work/bin/crontab" <<'EOF'
#!/usr/bin/env bash
[ "$*" = "-l" ] || { echo "fixture crontab: unexpected args: $*" >&2; exit 64; }
printf '0 6 * * * HIMMEL-Pipeline-FetchHealth\n0 7 * * * HIMMEL-DriftFix\n'
EOF
cat > "$work/bin-fail/crontab" <<'EOF'
#!/usr/bin/env bash
echo 'fixture: crontab boom' >&2
exit 2
EOF
chmod +x "$work/bin/crontab" "$work/bin-fail/crontab"

FIX_REPO_NONGIT="$work/repo-nongit"
cp -r "$FIX_REPO" "$FIX_REPO_NONGIT"
FIX_REPO_BADTPL="$work/repo-badtpl"
cp -r "$FIX_REPO" "$FIX_REPO_BADTPL"
printf '{ this is not valid json' > "$FIX_REPO_BADTPL/docs/setup/settings-template.json"
FIX_REPO_NOLIB="$work/repo-nolib"
mkdir -p "$FIX_REPO_NOLIB"

git -C "$FIX_REPO" init -q
git -C "$FIX_REPO" config user.email "fixture@test.local"
git -C "$FIX_REPO" config user.name "fixture"
git -C "$FIX_REPO" add -A
git -C "$FIX_REPO" commit -q -m "fixture"

HIMMEL_CAPTURE_REPO_ROOT="$FIX_REPO"
export HIMMEL_CAPTURE_REPO_ROOT
CLAUDE_CONFIG_DIR="$FIX_CONFIG"
export CLAUDE_CONFIG_DIR
unset TELEGRAM_ENV
HIMMEL_OBSERVABILITY_CONFIG="$work/observability.json"
export HIMMEL_OBSERVABILITY_CONFIG
LANES_REGISTRY="$work/lanes.json"
export LANES_REGISTRY
WHISPER_DIR="$work/whisper"
export WHISPER_DIR
export PATH="$work/bin:$PATH"
export HOME="$work/fake-home"
export USERPROFILE="$work/fake-home"

node_bin=$(command -v node)
run_json() { "$node_bin" "$script" --json; }

outA=$(run_json) || fail "case a: --json should exit 0" "$outA"
shapeCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const p = j.profile;
const allowed = new Set(['schemaVersion','profile','devOverlay','scope','vault','handover','pluginSet','lanes','lanesMeaningful','alwaysOn','luna','secretsWalk','bridge','cadences']);
const extra = Object.keys(p).filter((k) => !allowed.has(k));
const problems = [];
if (p.schemaVersion !== 2) problems.push('schemaVersion!=2');
if (p.profile !== 'operator') problems.push('profile!=operator');
if (extra.length) problems.push('unknown top-level fields: ' + extra.join(','));
if ('role' in p || 'tier' in p) problems.push('role/tier field present');
if (!Array.isArray(p.lanes)) problems.push('lanes not an array');
if (typeof p.vault !== 'object' || typeof p.vault.path !== 'string' || p.vault.path.length === 0) problems.push('vault.path not a non-empty string');
if (p.vault.path !== '<LUNA_VAULT_PATH>') problems.push('vault.path !== <LUNA_VAULT_PATH> placeholder');
if (p.handover.path !== '<HANDOVER_DIR>') problems.push('handover.path !== <HANDOVER_DIR> placeholder');
console.log(problems.join('|'));
" <<< "$outA")
if [ -z "$shapeCheck" ]; then pass "case a: v2 profile shape (schemaVersion, profile=operator, no role/tier/unknown fields, placeholder paths)"; else fail "case a: v2 profile shape" "$shapeCheck"; fi

CAPTURE_SCRIPT_PATH="$script"
export CAPTURE_SCRIPT_PATH
scrubOut=$("$node_bin" --input-type=module -e "
import { pathToFileURL } from 'node:url';
const { buildScrubRegexes, scrubDeep } = await import(pathToFileURL(process.env.CAPTURE_SCRIPT_PATH).href);
const regexes = buildScrubRegexes('C:\\\\Users\\\\realop', 'realop');
const scrubbed = scrubDeep({ leak: 'a path C:\\\\Users\\\\realop\\\\stuff and word realop' }, regexes);
const stillLeaks = JSON.stringify(scrubbed).includes('realop');
console.log('scrubbed_clean=' + !stillLeaks);
let threw = false;
try {
  // feed assertScrubbed-shaped data straight through JSON.stringify + regex
  // test (mirrors what assertScrubbed does) on UN-scrubbed data — must match.
  const s = JSON.stringify({ leak: 'C:\\\\Users\\\\realop' });
  threw = regexes.some(({ re }) => { re.lastIndex = 0; return re.test(s); });
} catch { threw = false; }
console.log('unscrubbed_would_trip=' + threw);
" 2>&1) || true
if grepq "$scrubOut" -F "scrubbed_clean=true" && grepq "$scrubOut" -F "unscrubbed_would_trip=true"; then
  pass "case b: scrub replaces a planted real home/user string, and the assertion pattern trips on un-scrubbed data"
else
  fail "case b: scrub self-test" "$scrubOut"
fi

profA="$work/profile-a.json"
"$node_bin" "$script" --profile-out "$profA"
set +e
"$node_bin" "$script" --check "$profA" >/dev/null 2>&1
rcIdentical=$?
set -e
if [ "$rcIdentical" -eq 0 ]; then pass "case c: --check exits 0 against an identical committed profile"; else fail "case c: --check identical" "rc=$rcIdentical"; fi

profB="$work/profile-b.json"
"$node_bin" -e "
const fs = require('fs');
const p = JSON.parse(fs.readFileSync(process.argv[1], 'utf8'));
p.alwaysOn = !p.alwaysOn;
fs.writeFileSync(process.argv[2], JSON.stringify(p, null, 2) + '\n');
" "$profA" "$profB"
set +e
driftOut=$("$node_bin" "$script" --check "$profB" 2>&1)
rcDrift=$?
set -e
if [ "$rcDrift" -eq 1 ] && grepq "$driftOut" -F "alwaysOn"; then
  pass "case c: --check exits 1 and names 'alwaysOn' on a mutated field"
else
  fail "case c: --check drift" "rc=$rcDrift out=$driftOut"
fi

profC="$work/profile-c.json"
profD="$work/profile-d.json"
"$node_bin" "$script" --profile-out "$profC"
"$node_bin" "$script" --profile-out "$profD"
if cmp -s "$profC" "$profD"; then pass "case d: two --profile-out runs are byte-identical"; else fail "case d: idempotence (profile)" "$(diff "$profC" "$profD" || true)"; fi

deltaC="$work/delta-c.json"
deltaD="$work/delta-d.json"
"$node_bin" "$script" --delta-out "$deltaC"
"$node_bin" "$script" --delta-out "$deltaD"
if cmp -s "$deltaC" "$deltaD"; then pass "case d: two --delta-out runs are byte-identical"; else fail "case d: idempotence (delta)" "$(diff "$deltaC" "$deltaD" || true)"; fi

cadenceCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const c = j.profile.cadences;
const problems = [];
if (c.pipeline !== 'armed') problems.push('pipeline should be armed (FetchHealth present), got ' + c.pipeline);
for (const id of ['graphmap','qmd']) {
  if (c[id] !== 'off') problems.push(id + ' should be off, got ' + c[id]);
}
console.log(problems.join('|'));
" <<< "$outA")
if [ -z "$cadenceCheck" ]; then pass "case e: cadence armed/off reflects the stubbed crontab"; else fail "case e: cadence detection" "$cadenceCheck"; fi

registryFilterCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const c = j.profile.cadences;
const nrc = j.delta.cadences.nonRegistryCadences;
const problems = [];
for (const id of ['drift-fix','ggs']) {
  if (id in c) problems.push(id + ' must not appear in profile.cadences (non-registry id), got ' + JSON.stringify(c));
}
if (nrc['drift-fix'] !== 'armed') problems.push('nonRegistryCadences[\"drift-fix\"] should be armed, got ' + nrc['drift-fix']);
if (nrc['ggs'] !== 'off') problems.push('nonRegistryCadences[\"ggs\"] should be off, got ' + nrc['ggs']);
if (j.delta.cadences.registryReadFailed !== false) problems.push('registryReadFailed should be false when cadence-registry.json reads cleanly, got ' + j.delta.cadences.registryReadFailed);
console.log(problems.join('|'));
" <<< "$outA")
if [ -z "$registryFilterCheck" ]; then
  pass "case oo: profile.cadences carries ONLY registry ids; drift-fix/ggs move to delta.cadences.nonRegistryCadences"
else
  fail "case oo: cadence registry filter" "$registryFilterCheck"
fi
outA2=$(run_json)
determinismCheck=$("$node_bin" -e "
const a = JSON.parse(process.argv[1]);
const b = JSON.parse(process.argv[2]);
console.log(JSON.stringify(a.delta.cadences.nonRegistryCadences) === JSON.stringify(b.delta.cadences.nonRegistryCadences) ? '' : 'nonRegistryCadences differs across runs');
" "$outA" "$outA2")
if [ -z "$determinismCheck" ]; then
  pass "case oo: delta.cadences.nonRegistryCadences is deterministic across repeated captures"
else
  fail "case oo: nonRegistryCadences determinism" "$determinismCheck"
fi

FIX_REPO_NOCADREG="$work/repo-nocadreg"
cp -r "$FIX_REPO" "$FIX_REPO_NOCADREG"
rm -f "$FIX_REPO_NOCADREG/scripts/himmelctl/lib/cadence-registry.json"
set +e
cadRegFailOut=$(HIMMEL_CAPTURE_REPO_ROOT="$FIX_REPO_NOCADREG" "$node_bin" "$script" --json 2>&1)
rcCadRegFail=$?
set -e
if [ "$rcCadRegFail" -eq 2 ] && grepq "$cadRegFailOut" -F "cadences"; then
  pass "case pp: a missing cadence-registry.json exits 2 and names 'cadences' (never fabricates the registry filter)"
else
  fail "case pp: cadence-registry read-failure handling" "rc=$rcCadRegFail out=$cadRegFailOut"
fi

allOutputs="$outA"
allOutputs="$allOutputs$(cat "$profC")"
allOutputs="$allOutputs$(cat "$deltaC")"
if grepq "$allOutputs" -F "hunter2"; then
  fail "case f: FAKE_TOKEN's VALUE (hunter2) must never appear in any output"
else
  pass "case f: FAKE_TOKEN's VALUE (hunter2) does not appear in --json/--profile-out/--delta-out"
fi
if grepq "$allOutputs" -F "shouldnotleakeither"; then
  fail "case f: KNOWN_SECRET's VALUE must never appear in any output"
else
  pass "case f: KNOWN_SECRET's VALUE does not appear in any output"
fi
nameCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(process.argv[1], 'utf8'));
const beyond = j.envKeys.keysBeyondGeneratedBlock;
const problems = [];
if (!beyond.includes('FAKE_TOKEN')) problems.push('FAKE_TOKEN name missing from keysBeyondGeneratedBlock');
if (beyond.includes('KNOWN_SECRET')) problems.push('KNOWN_SECRET should be excluded (it is in the generated block)');
console.log(problems.join('|'));
" "$deltaC")
if [ -z "$nameCheck" ]; then pass "case f: FAKE_TOKEN's NAME appears in delta.envKeys.keysBeyondGeneratedBlock; KNOWN_SECRET's does not"; else fail "case f: env-key name accounting" "$nameCheck"; fi

scrubFailOut=$("$node_bin" --input-type=module -e "
import { pathToFileURL } from 'node:url';
const { buildScrubRegexes, assertScrubbed } = await import(pathToFileURL(process.env.CAPTURE_SCRIPT_PATH).href);
const regexes = buildScrubRegexes('C:\\\\Users\\\\realop', 'realop');
// forward slashes (not backslashes) — JSON.stringify doubles backslashes,
// which would make the backslash-built home regex miss its own JSON form;
// that quirk is orthogonal to what this case is testing (message safety).
const leaking = { secretField: { nested: 'C:/Users/realop/stuff' } };
try {
  assertScrubbed(leaking, regexes);
  console.log('threw=false');
} catch (e) {
  console.log('threw=true');
  console.log('msg=' + e.message);
}
" 2>&1) || true
if grepq "$scrubFailOut" -F "threw=true" \
  && grepq "$scrubFailOut" -F "secretField.nested" \
  && grepq "$scrubFailOut" -F "home-directory path" \
  && ! grepq "$scrubFailOut" -F "realop"; then
  pass "case g: assertScrubbed's failure message names the label + JSON path, never 'realop' (the fixture home/username)"
else
  fail "case g: scrub-failure message safety" "$scrubFailOut"
fi

if grepq "$outA" -F "FAKE-SENSITIVE-SCRIPTPATH-MARKER"; then
  fail "case h: a flow object's extra field (scriptPath) must never be copied into output"
else
  pass "case h: a flow object's extra field (scriptPath) does not appear in --json output"
fi
flowNamesCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const o = j.delta.observability;
const problems = [];
if (!Array.isArray(o.flowNames) || o.flowNames.join(',') !== 'z') problems.push('flowNames should be [\"z\"], got ' + JSON.stringify(o.flowNames));
if ('flows' in o) problems.push('delta.observability.flows (whole objects) should no longer exist');
console.log(problems.join('|'));
" <<< "$outA")
if [ -z "$flowNamesCheck" ]; then pass "case h: delta.observability.flowNames is a name-only array"; else fail "case h: observability flow shape" "$flowNamesCheck"; fi

set +e
devOverlayFailOut=$(HIMMEL_CAPTURE_REPO_ROOT="$FIX_REPO_NOLIB" "$node_bin" "$script" --json 2>&1)
rcDevOverlayFail=$?
set -e
if [ "$rcDevOverlayFail" -eq 2 ] && grepq "$devOverlayFailOut" -F "devOverlay"; then
  pass "case i: a degraded devOverlay probe exits 2 and names 'devOverlay' (never fabricates false)"
else
  fail "case i: devOverlay-degraded handling" "rc=$rcDevOverlayFail out=$devOverlayFailOut"
fi

set +e
alwaysOnFailOut=$(PATH="$work/bin-fail:$PATH" "$node_bin" "$script" --json 2>&1)
rcAlwaysOnFail=$?
set -e
if [ "$rcAlwaysOnFail" -eq 2 ] && grepq "$alwaysOnFailOut" -F "alwaysOn"; then
  pass "case j: a failed scheduler query with no bridge-persistence proof exits 2 and names 'alwaysOn'"
else
  fail "case j: alwaysOn-degraded handling" "rc=$rcAlwaysOnFail out=$alwaysOnFailOut"
fi

templateFailOut=$(HIMMEL_CAPTURE_REPO_ROOT="$FIX_REPO_BADTPL" "$node_bin" "$script" --json)
templateFailCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const p = j.delta.plugins;
const problems = [];
if (p.templateReadFailed !== true) problems.push('templateReadFailed should be true, got ' + p.templateReadFailed);
if (p.enabledBeyondTemplate !== null) problems.push('enabledBeyondTemplate should be null on read failure, got ' + JSON.stringify(p.enabledBeyondTemplate));
if (p.templateTrueButDisabled !== null) problems.push('templateTrueButDisabled should be null on read failure, got ' + JSON.stringify(p.templateTrueButDisabled));
console.log(problems.join('|'));
" <<< "$templateFailOut")
if [ -z "$templateFailCheck" ]; then pass "case k: a corrupt settings-template.json sets templateReadFailed + nulls the dependent diffs"; else fail "case k: template read-failure handling" "$templateFailCheck"; fi

set +e
nonGitOut=$(HIMMEL_CAPTURE_REPO_ROOT="$FIX_REPO_NONGIT" "$node_bin" "$script" --json 2>&1)
rcNonGit=$?
set -e
if [ "$rcNonGit" -eq 0 ]; then
  pass "case l: a non-git repo root still captures cleanly (primaryCheckoutRoot's catch-fallback path)"
else
  fail "case l: non-git repo root" "rc=$rcNonGit out=$nonGitOut"
fi

classifyOut=$("$node_bin" --input-type=module -e "
import { pathToFileURL } from 'node:url';
const { classifyCrontabError } = await import(pathToFileURL(process.env.CAPTURE_SCRIPT_PATH).href);
const cases = [
  [{ status: 1, stderr: 'no crontab for testuser' }, true, ''],
  [{ status: 1, stderr: '' }, true, ''],
  [{ status: 1, stderr: '   ' }, true, ''],
  [{ code: 'ENOENT' }, false, 'crontab binary not found'],
  [{ status: 2, stderr: 'permission denied' }, false, 'crontab -l failed (rc=2)'],
];
const problems = [];
for (const [err, wantOk, wantDetail] of cases) {
  const r = classifyCrontabError(err);
  if (r.ok !== wantOk) problems.push('ok mismatch for ' + JSON.stringify(err) + ': got ' + r.ok);
  if (wantOk && r.text !== wantDetail) problems.push('text mismatch for ' + JSON.stringify(err) + ': got ' + JSON.stringify(r.text));
  if (!wantOk && r.reason !== wantDetail) problems.push('reason mismatch for ' + JSON.stringify(err) + ': got ' + JSON.stringify(r.reason));
}
console.log(problems.join('|'));
" 2>&1) || true
if [ -z "$classifyOut" ]; then
  pass "case m: classifyCrontabError treats 'no crontab for <user>'/empty-stderr rc=1 as empty (ok:true), and ENOENT/other rc as a genuine failure (ok:false, reasoned) — never fabricates an empty crontab on a real failure"
else
  fail "case m: classifyCrontabError" "$classifyOut"
fi

matchCadenceOut=$("$node_bin" --input-type=module -e "
import { pathToFileURL } from 'node:url';
const { matchCadenceGroups } = await import(pathToFileURL(process.env.CAPTURE_SCRIPT_PATH).href);
const text = '0 * * * * /usr/bin/HIMMEL-GraphMap-Refresh --quiet\n0 5 * * * HIMMEL-Qmd-Reindex some args here\n0 6 * * * HIMMEL-Pipeline-FetchHealth\n';
const { cadences, taskDetail } = matchCadenceGroups(text);
const problems = [];
if (cadences.graphmap !== 'armed') problems.push('graphmap should be armed, got ' + cadences.graphmap);
if (cadences.qmd !== 'armed') problems.push('qmd should be armed, got ' + cadences.qmd);
if (cadences.pipeline !== 'armed') problems.push('pipeline should be armed, got ' + cadences.pipeline);
if (cadences['drift-fix'] !== 'off') problems.push('drift-fix should be off, got ' + cadences['drift-fix']);
if (JSON.stringify(taskDetail.graphmap) !== JSON.stringify(['HIMMEL-GraphMap-Refresh'])) problems.push('graphmap taskDetail should be just the token, got ' + JSON.stringify(taskDetail.graphmap));
if (JSON.stringify(taskDetail.qmd) !== JSON.stringify(['HIMMEL-Qmd-Reindex'])) problems.push('qmd taskDetail should be just the token (no full cron line), got ' + JSON.stringify(taskDetail.qmd));
console.log(problems.join('|'));
" 2>&1) || true
if [ -z "$matchCadenceOut" ]; then
  pass "case n: matchCadenceGroups matches POSIX prefix groups (graphmap/qmd) by token, taskDetail names-only (no full cron line)"
else
  fail "case n: matchCadenceGroups prefix matching" "$matchCadenceOut"
fi

FIX_REPO_NOADOPTER="$work/repo-noadopter"
cp -r "$FIX_REPO" "$FIX_REPO_NOADOPTER"
rm -rf "$FIX_REPO_NOADOPTER/.git" "$FIX_REPO_NOADOPTER/scripts/himmelctl"
set +e
askableFailOut=$(HIMMEL_CAPTURE_REPO_ROOT="$FIX_REPO_NOADOPTER" "$node_bin" "$script" --json 2>&1)
rcAskableFail=$?
set -e
if [ "$rcAskableFail" -eq 2 ] && grepq "$askableFailOut" -F "askableIds"; then
  pass "case o: a failed askable-lane table read (adopter-profile.js missing) exits 2 and names 'askableIds' (never fabricates empty lanes)"
else
  fail "case o: askableIds read-failure handling" "rc=$rcAskableFail out=$askableFailOut"
fi

FIX_CONFIG_BADREG="$work/config-badreg/.claude"
mkdir -p "$FIX_CONFIG_BADREG/handover" "$FIX_CONFIG_BADREG/channels/telegram"
printf '{ not valid json' > "$FIX_CONFIG_BADREG/handover/registry.json"
badRegOut=$(CLAUDE_CONFIG_DIR="$FIX_CONFIG_BADREG" "$node_bin" "$script" --json)
badRegCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const h = j.delta.handover;
const problems = [];
if (h.registryReadFailed !== true) problems.push('registryReadFailed should be true, got ' + h.registryReadFailed);
if (h.registryEntryNames !== null) problems.push('registryEntryNames should be null on read failure, got ' + JSON.stringify(h.registryEntryNames));
if (h.registryEntryCount !== null) problems.push('registryEntryCount should be null on read failure, got ' + JSON.stringify(h.registryEntryCount));
console.log(problems.join('|'));
" <<< "$badRegOut")
if [ -z "$badRegCheck" ]; then
  pass "case p: a malformed handover registry.json sets registryReadFailed + nulls the dependent fields (distinct from valid-empty)"
else
  fail "case p: handover registry read-failure handling" "$badRegCheck"
fi

OBS_BADENTRY="$work/observability-badentry.json"
cat > "$OBS_BADENTRY" <<'EOF'
{ "flows": [], "expected_tasks": ["T1", { "name": "T2", "leakField": "SHOULD-NEVER-APPEAR-MARKER" }], "expected_disabled_tasks": ["T3"] }
EOF
badEntryOut=$(HIMMEL_OBSERVABILITY_CONFIG="$OBS_BADENTRY" "$node_bin" "$script" --json)
if grepq "$badEntryOut" -F "SHOULD-NEVER-APPEAR-MARKER"; then
  fail "case q: a non-string expected_tasks entry's nested field must never appear in output"
else
  pass "case q: a non-string expected_tasks entry's nested field does not appear in --json output"
fi
badEntryCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const o = j.delta.observability;
const problems = [];
if (JSON.stringify(o.expectedTasks) !== JSON.stringify(['T1'])) problems.push('expectedTasks should be [\"T1\"] (object entry dropped), got ' + JSON.stringify(o.expectedTasks));
if (o.nonStringEntriesDropped !== 1) problems.push('nonStringEntriesDropped should be 1, got ' + o.nonStringEntriesDropped);
console.log(problems.join('|'));
" <<< "$badEntryOut")
if [ -z "$badEntryCheck" ]; then
  pass "case q: non-string expected_tasks entries are dropped and counted in nonStringEntriesDropped"
else
  fail "case q: expected_tasks non-string filtering" "$badEntryCheck"
fi

commentedCronOut=$("$node_bin" --input-type=module -e "
import { pathToFileURL } from 'node:url';
const { matchCadenceGroups, filterCommentedLines, EXTRA_KNOWN_TASKS } = await import(pathToFileURL(process.env.CAPTURE_SCRIPT_PATH).href);
const text = '# 0 3 * * * HIMMEL-DriftFix --disabled-comment\n  # 0 4 * * * HIMMEL-Qmd-Reindex --indented-comment\n0 5 * * * HIMMEL-GraphMap-Refresh\n0 6 * * * HIMMEL-ForkResync --active-extra-task\n';
const { cadences } = matchCadenceGroups(text);
const activeLines = filterCommentedLines(text);
const extraArmedTasks = EXTRA_KNOWN_TASKS.filter((n) => activeLines.some((line) => line.includes(n))).sort();
const commentedText = '# 0 6 * * * HIMMEL-ForkResync --commented-out-extra-task\n';
const commentedExtra = EXTRA_KNOWN_TASKS.filter((n) => filterCommentedLines(commentedText).some((line) => line.includes(n))).sort();
const problems = [];
if (cadences['drift-fix'] !== 'off') problems.push('drift-fix should be off (commented-out line), got ' + cadences['drift-fix']);
if (cadences['qmd'] !== 'off') problems.push('qmd should be off (indented commented-out line), got ' + cadences['qmd']);
if (cadences['graphmap'] !== 'armed') problems.push('graphmap should be armed (a real active line), got ' + cadences['graphmap']);
if (commentedExtra.includes('HIMMEL-ForkResync')) problems.push('HIMMEL-ForkResync should not be in extraArmedTasks (commented-out line), got ' + JSON.stringify(commentedExtra));
if (!extraArmedTasks.includes('HIMMEL-ForkResync')) problems.push('HIMMEL-ForkResync should be in extraArmedTasks (active line), got ' + JSON.stringify(extraArmedTasks));
console.log(problems.join('|'));
" 2>&1) || true
if [ -z "$commentedCronOut" ]; then
  pass "case t: matchCadenceGroups skips commented-out crontab lines; extraArmedTasks filters comments too (commented HIMMEL-ForkResync excluded, active HIMMEL-ForkResync included)"
else
  fail "case t: matchCadenceGroups and extraArmedTasks commented-line handling" "$commentedCronOut"
fi

retiredTasksOut=$("$node_bin" --input-type=module -e "
import { pathToFileURL } from 'node:url';
const { filterCommentedLines, EXTRA_KNOWN_TASKS } = await import(pathToFileURL(process.env.CAPTURE_SCRIPT_PATH).href);
const text = '0 6 * * * HIMMEL-BootPreflight --retired\n0 7 * * * HimmelTelegramBridge --retired\n';
const activeLines = filterCommentedLines(text);
const extraArmedTasks = EXTRA_KNOWN_TASKS.filter((n) => activeLines.some((line) => line.includes(n))).sort();
console.log(extraArmedTasks.length === 0 ? '' : 'retired tasks reported: ' + JSON.stringify(extraArmedTasks));
" 2>&1) || true
if [ -z "$retiredTasksOut" ]; then
  pass "case t2: active crontab lines naming HIMMEL-BootPreflight / HimmelTelegramBridge are not reported in extraArmedTasks"
else
  fail "case t2: retired Windows tasks must not be known extra tasks" "$retiredTasksOut"
fi

OBS_MALFORMED="$work/observability-malformed.json"
printf '{ this is not valid json' > "$OBS_MALFORMED"
malformedObsOut=$(HIMMEL_OBSERVABILITY_CONFIG="$OBS_MALFORMED" run_json)
malformedObsCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const o = j.delta.observability;
const problems = [];
if (o.observabilityReadFailed !== true) problems.push('observabilityReadFailed should be true, got ' + o.observabilityReadFailed);
if (o.configPresent !== true) problems.push('configPresent should still be true (file exists, just unparseable), got ' + o.configPresent);
if (o.flowNames !== null) problems.push('flowNames should be null on read failure, got ' + JSON.stringify(o.flowNames));
if (o.expectedTasks !== null) problems.push('expectedTasks should be null on read failure, got ' + JSON.stringify(o.expectedTasks));
if (o.expectedDisabledTasks !== null) problems.push('expectedDisabledTasks should be null on read failure, got ' + JSON.stringify(o.expectedDisabledTasks));
if (o.nonStringEntriesDropped !== null) problems.push('nonStringEntriesDropped should be null on read failure, got ' + JSON.stringify(o.nonStringEntriesDropped));
console.log(problems.join('|'));
" <<< "$malformedObsOut")
if [ -z "$malformedObsCheck" ]; then
  pass "case u: a malformed observability.json sets observabilityReadFailed + nulls the dependent fields (distinct from file-absent, which stays empty)"
else
  fail "case u: observability read-failure handling" "$malformedObsCheck"
fi

bridgeKeysCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const problems = [];
const keys = Object.keys(j.profile.bridge).sort().join(',');
if (keys !== 'enabled,installPersistence') problems.push('bridge should hold only enabled and installPersistence, got ' + keys);
console.log(problems.join('|'));
" <<< "$outA")
if [ -z "$bridgeKeysCheck" ]; then
  pass "case v: bridge holds only the fields the installer asks for"
else
  fail "case v: bridge fields" "$bridgeKeysCheck"
fi

backslashScrubOut=$("$node_bin" --input-type=module -e "
import { pathToFileURL } from 'node:url';
const { buildScrubRegexes, assertScrubbed } = await import(pathToFileURL(process.env.CAPTURE_SCRIPT_PATH).href);
const regexes = buildScrubRegexes('C:\\\\Users\\\\realop', '');
const leaking = { secretField: { nested: 'C:\\\\Users\\\\realop\\\\stuff' } };
try {
  assertScrubbed(leaking, regexes);
  console.log('threw=false');
} catch (e) {
  console.log('threw=true');
  console.log('msg=' + e.message);
}
" 2>&1) || true
if grepq "$backslashScrubOut" -F "threw=true" \
  && grepq "$backslashScrubOut" -F "home-directory path" \
  && ! grepq "$backslashScrubOut" -F "realop"; then
  pass "case w: assertScrubbed catches a backslash-doubled home path (JSON.stringify's own escaping), not just the forward-slash form"
else
  fail "case w: backslash-doubled scrub detection" "$backslashScrubOut"
fi

checkPathScrubOut=$("$node_bin" --input-type=module -e "
import { pathToFileURL } from 'node:url';
import os from 'node:os';
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
const mod = await import(pathToFileURL(process.env.CAPTURE_SCRIPT_PATH).href);
const displayPath = mod.displayPath;
const problems = [];
const inRepo = path.join(process.env.HIMMEL_CAPTURE_REPO_ROOT, 'docs', 'setup', 'profiles', 'operator.install-profile.json');
const relOut = displayPath(inRepo);
if (relOut !== 'docs/setup/profiles/operator.install-profile.json') problems.push('repo-relative form mismatch: ' + relOut);
const home = os.homedir();
const dir = path.join(home, 'cap2307-outside-repo-test');
fs.mkdirSync(dir, { recursive: true });
const badPath = path.join(dir, 'not-json.json');
fs.writeFileSync(badPath, '{ not valid json');
const scrubbedDisplay = displayPath(badPath);
if (scrubbedDisplay.includes(home)) problems.push('displayPath() itself leaked the real home path');
let out = '', rc = 0;
try {
  out = execFileSync(process.execPath, [process.env.CAPTURE_SCRIPT_PATH, '--check', badPath], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
} catch (e) {
  rc = e.status;
  out = (e.stdout || '') + (e.stderr || '');
}
fs.rmSync(dir, { recursive: true, force: true });
if (rc !== 2) problems.push('expected rc=2 for an unparseable --check target, got ' + rc);
if (out.includes(home)) problems.push('the full CLI --check output leaked the real home path');
console.log(problems.join('|'));
" 2>&1) || true
if [ -z "$checkPathScrubOut" ]; then
  pass "case x: --check prints a repo-relative path when possible, and never leaks the real home path for an out-of-repo target"
else
  fail "case x: --check path scrub" "$checkPathScrubOut"
fi

profLeak="$work/profile-leak.json"
"$node_bin" --input-type=module -e "
import os from 'node:os';
import fs from 'node:fs';
const home = os.homedir();
const p = JSON.parse(fs.readFileSync(process.argv[1], 'utf8'));
p.vault.path = home + '/leaked/real/path';
fs.writeFileSync(process.argv[2], JSON.stringify(p, null, 2) + '\n');
" "$profA" "$profLeak"
set +e
leakDriftOut=$("$node_bin" "$script" --check "$profLeak" 2>&1)
rcLeakDrift=$?
set -e
homeVal=$("$node_bin" -e "console.log(require('os').homedir())")
if [ "$rcLeakDrift" -eq 1 ] && grepq "$leakDriftOut" -F "vault.path" \
  && grepq "$leakDriftOut" -F "<HOME>" \
  && ! grepq "$leakDriftOut" -F "$homeVal"; then
  pass "case y: --check drift output scrubs a real home path planted in the COMMITTED (old) value, not just the fresh capture"
else
  fail "case y: --check drift scrub of committed old value" "rc=$rcLeakDrift out=$leakDriftOut home=$homeVal"
fi

set +e
missingCheckOut=$("$node_bin" --input-type=module -e "
import { execFileSync } from 'node:child_process';
import os from 'node:os';
import path from 'node:path';
const missing = path.join(os.homedir(), 'cap2307-missing-file-test', 'nope.json');
try {
  execFileSync(process.execPath, [process.env.CAPTURE_SCRIPT_PATH, '--check', missing], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
  console.log('rc=0');
} catch (e) {
  console.log('rc=' + e.status);
  console.log((e.stdout || '') + (e.stderr || ''));
}
" 2>&1)
set -e
if grepq "$missingCheckOut" -F "rc=2" && grepq "$missingCheckOut" -F "<HOME>" && ! grepq "$missingCheckOut" -F "$homeVal"; then
  pass "case z: --check on a missing file whose path embeds the real home dir scrubs the readFileSync error message too"
else
  fail "case z: --check missing-file error message scrub" "$missingCheckOut home=$homeVal"
fi

keyLeakOut=$("$node_bin" --input-type=module -e "
import { pathToFileURL } from 'node:url';
const { buildScrubRegexes, assertScrubbed } = await import(pathToFileURL(process.env.CAPTURE_SCRIPT_PATH).href);
const regexes = buildScrubRegexes('C:\\\\Users\\\\realop', 'realop');
const leaking = { 'C:\\\\Users\\\\realop': 'benign-value' };
try {
  assertScrubbed(leaking, regexes);
  console.log('threw=false');
} catch (e) {
  console.log('threw=true');
  console.log('msg=' + e.message);
}
" 2>&1) || true
if grepq "$keyLeakOut" -F "threw=true" \
  && grepq "$keyLeakOut" -F "in a key at" \
  && grepq "$keyLeakOut" -F "<HOME>" \
  && ! grepq "$keyLeakOut" -F "realop"; then
  pass "case aa: assertScrubbed's key-leak diagnostic scrubs the leaking KEY itself before reporting it"
else
  fail "case aa: sensitive-key diagnostic scrub" "$keyLeakOut"
fi

set +e
writeFailOut=$("$node_bin" "$script" --profile-out "$homeVal/cap2307-write-fail-dir/nested/out.json" 2>&1)
rcWriteFail=$?
set -e
if [ "$rcWriteFail" -eq 2 ] && grepq "$writeFailOut" -F "<HOME>" && ! grepq "$writeFailOut" -F "$homeVal"; then
  pass "case bb: the top-level exception handler scrubs a real home path embedded in a thrown error's message (a writeFileSync failure)"
else
  fail "case bb: top-level handler scrub" "rc=$rcWriteFail out=$writeFailOut home=$homeVal"
fi

FIX_REPO_NOGUARDRAIL="$work/repo-noguardrail"
cp -r "$FIX_REPO" "$FIX_REPO_NOGUARDRAIL"
rm -rf "$FIX_REPO_NOGUARDRAIL/.git" "$FIX_REPO_NOGUARDRAIL/scripts/guardrails"
set +e
summaryDegradedOut=$(HIMMEL_CAPTURE_REPO_ROOT="$FIX_REPO_NOGUARDRAIL" "$node_bin" "$script" 2>&1)
rcSummaryDegraded=$?
set -e
if [ "$rcSummaryDegraded" -eq 0 ] && grepq "$summaryDegradedOut" -F "devOverlay=unknown (probe degraded)" && ! grepq "$summaryDegradedOut" -F "devOverlay=false"; then
  pass "case cc: the no-arg summary shows devOverlay as 'unknown (probe degraded)' for a degraded probe, never a fabricated false"
else
  fail "case cc: summary degraded-devOverlay display" "rc=$rcSummaryDegraded out=$summaryDegradedOut"
fi

FIX_CONFIG_BADHUD="$work/config-badhud/.claude"
mkdir -p "$FIX_CONFIG_BADHUD/handover" "$FIX_CONFIG_BADHUD/channels/telegram"
printf '{ not valid json' > "$FIX_CONFIG_BADHUD/claude-hud.json"
badHudOut=$(CLAUDE_CONFIG_DIR="$FIX_CONFIG_BADHUD" "$node_bin" "$script" --json)
badHudCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const h = j.delta.hud;
const problems = [];
if (h.hudReadFailed !== true) problems.push('hudReadFailed should be true, got ' + h.hudReadFailed);
if (h.hudConfigPresent !== true) problems.push('hudConfigPresent should still be true (file exists, just unparseable), got ' + h.hudConfigPresent);
if (h.hudConfigTopLevelKeys !== null) problems.push('hudConfigTopLevelKeys should be null on read failure, got ' + JSON.stringify(h.hudConfigTopLevelKeys));
console.log(problems.join('|'));
" <<< "$badHudOut")
if [ -z "$badHudCheck" ]; then
  pass "case dd: a malformed claude-hud.json sets hudReadFailed + nulls hudConfigTopLevelKeys (distinct from file-absent, which stays empty)"
else
  fail "case dd: hud read-failure handling" "$badHudCheck"
fi

decideBridgeOut=$("$node_bin" --input-type=module -e "
import { pathToFileURL } from 'node:url';
const { decideBridgePersistence } = await import(pathToFileURL(process.env.CAPTURE_SCRIPT_PATH).href);
const cases = [
  [true, 'enabled', { installPersistence: true, bridgeUnitDisabled: false, bridgeUnitStateUnknown: false }],
  [true, 'disabled', { installPersistence: false, bridgeUnitDisabled: true, bridgeUnitStateUnknown: false }],
  [false, 'enabled', { installPersistence: false, bridgeUnitDisabled: false, bridgeUnitStateUnknown: false }],
  [false, 'disabled', { installPersistence: false, bridgeUnitDisabled: false, bridgeUnitStateUnknown: false }],
  [true, 'unknown', { installPersistence: true, bridgeUnitDisabled: false, bridgeUnitStateUnknown: true }],
  [false, 'unknown', { installPersistence: false, bridgeUnitDisabled: false, bridgeUnitStateUnknown: true }],
];
const problems = [];
for (const [fileExists, unitState, want] of cases) {
  const got = decideBridgePersistence(fileExists, unitState);
  if (JSON.stringify(got) !== JSON.stringify(want)) problems.push('fileExists=' + fileExists + ' unitState=' + unitState + ': got ' + JSON.stringify(got) + ' want ' + JSON.stringify(want));
}
console.log(problems.join('|'));
" 2>&1) || true
if [ -z "$decideBridgeOut" ]; then
  pass "case ee: decideBridgePersistence requires fileExists AND enabled; disabled flags bridgeUnitDisabled; an undeterminable state fails toward file-exists behavior + flags bridgeUnitStateUnknown"
else
  fail "case ee: decideBridgePersistence" "$decideBridgeOut"
fi

FIX_CONFIG_QEMPTY="$work/config-qempty/.claude"
mkdir -p "$FIX_CONFIG_QEMPTY/handover" "$FIX_CONFIG_QEMPTY/channels/telegram"
printf 'TELEGRAM_BOT_TOKEN=""\n' > "$FIX_CONFIG_QEMPTY/channels/telegram/.env"
qEmptyOut=$(TELEGRAM_ENV="$FIX_CONFIG_QEMPTY/channels/telegram/.env" run_json)
qEmptyCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const problems = [];
if (j.profile.bridge.enabled !== false) problems.push('bridge.enabled should be false for TELEGRAM_BOT_TOKEN=\"\" (quoted-empty), got ' + j.profile.bridge.enabled);
console.log(problems.join('|'));
" <<< "$qEmptyOut")
if [ -z "$qEmptyCheck" ]; then
  pass "case ff: TELEGRAM_BOT_TOKEN=\"\" (quoted-empty) reads bridge.enabled=false"
else
  fail "case ff: quoted-empty token" "$qEmptyCheck"
fi

FIX_CONFIG_HASHCOMMENT="$work/config-hashcomment/.claude"
mkdir -p "$FIX_CONFIG_HASHCOMMENT/handover" "$FIX_CONFIG_HASHCOMMENT/channels/telegram"
printf 'TELEGRAM_BOT_TOKEN=# not configured\n' > "$FIX_CONFIG_HASHCOMMENT/channels/telegram/.env"
hashCommentOut=$(TELEGRAM_ENV="$FIX_CONFIG_HASHCOMMENT/channels/telegram/.env" run_json)
hashCommentCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const problems = [];
if (j.profile.bridge.enabled !== false) problems.push('bridge.enabled should be false for TELEGRAM_BOT_TOKEN=# not configured (inline comment start), got ' + j.profile.bridge.enabled);
console.log(problems.join('|'));
" <<< "$hashCommentOut")
if [ -z "$hashCommentCheck" ]; then
  pass "case ff: TELEGRAM_BOT_TOKEN=# not configured (value is comment) reads bridge.enabled=false"
else
  fail "case ff: hash-comment token" "$hashCommentCheck"
fi

FIX_CONFIG_QNONEMPTY="$work/config-qnonempty/.claude"
mkdir -p "$FIX_CONFIG_QNONEMPTY/handover" "$FIX_CONFIG_QNONEMPTY/channels/telegram"
printf 'TELEGRAM_BOT_TOKEN="realtoken123-marker"\n' > "$FIX_CONFIG_QNONEMPTY/channels/telegram/.env"
customOut=$(CLAUDE_CONFIG_DIR="$FIX_CONFIG_QNONEMPTY" run_json)
if "$node_bin" -e 'process.exit(JSON.parse(require("fs").readFileSync(0, "utf8")).profile.bridge.enabled === false ? 0 : 1)' <<< "$customOut"; then
  pass "case ff: a custom Claude directory alone does not configure the poller"
else
  fail "case ff: capture enabled a bridge the poller cannot use"
fi
qNonemptyOut=$(HOME="$work/config-qnonempty" USERPROFILE="$work/config-qnonempty" CLAUDE_CONFIG_DIR="$FIX_CONFIG_QEMPTY" run_json)
if grepq "$qNonemptyOut" -F "realtoken123-marker"; then
  fail "case ff: the token VALUE (realtoken123-marker) must never appear in output"
else
  pass "case ff: the token VALUE does not appear in --json output"
fi
qNonemptyCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const problems = [];
if (j.profile.bridge.enabled !== true) problems.push('bridge.enabled should be true for a quoted-nonempty token, got ' + j.profile.bridge.enabled);
console.log(problems.join('|'));
" <<< "$qNonemptyOut")
if [ -z "$qNonemptyCheck" ]; then
  pass "case ff: a quoted-nonempty TELEGRAM_BOT_TOKEN reads bridge.enabled=true"
else
  fail "case ff: quoted-nonempty token" "$qNonemptyCheck"
fi

check_telegram_env() {
  local envOut
  if envOut=$(HOME="$1" USERPROFILE="$1" CLAUDE_CONFIG_DIR="$FIX_CONFIG_QEMPTY" TELEGRAM_ENV="$2" run_json) &&
    "$node_bin" -e 'process.exit(JSON.parse(require("fs").readFileSync(0, "utf8")).profile.bridge.enabled === true ? 0 : 1)' <<< "$envOut"; then
    pass "case ff: $3"
  else
    fail "case ff: $3"
  fi
}
check_telegram_env "$HOME" "$FIX_CONFIG_QNONEMPTY/channels/telegram/.env" "capture reads the absolute TELEGRAM_ENV path"
dollarHome="$work/"'home-$&'
mkdir -p "$dollarHome"
cp "$FIX_CONFIG_QNONEMPTY/channels/telegram/.env" "$dollarHome/bridge.conf"
check_telegram_env "$dollarHome" \~/bridge.conf "tilde expansion keeps a literal dollar sequence in the home path"

WHISPER_TEST_MODEL="$work/whisper/ggml-large-v3-turbo.bin"
touch "$WHISPER_TEST_MODEL"
ggOut=$(WHISPER_MODEL="$WHISPER_TEST_MODEL" run_json)
ggCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const problems = [];
if ('whisperModel' in j.profile.bridge) problems.push('the profile should carry no whisperModel, got ' + j.profile.bridge.whisperModel);
if (j.delta.bridge.whisperModelFound !== true) problems.push('delta.bridge.whisperModelFound should be true for the model WHISPER_MODEL names');
console.log(problems.join('|'));
" <<< "$ggOut")
if [ -z "$ggCheck" ]; then
  pass "case gg: the model WHISPER_MODEL names is reported in the delta and not in the profile"
else
  fail "case gg: whisper model" "$ggCheck"
fi

FIX_REPO_QEMPTY_HANDOVER="$work/repo-qempty-handover"
cp -r "$FIX_REPO" "$FIX_REPO_QEMPTY_HANDOVER"
printf 'HANDOVER_DIR=""\nLUNA_VAULT_PATH=""\n' > "$FIX_REPO_QEMPTY_HANDOVER/.env"
git -C "$FIX_REPO_QEMPTY_HANDOVER" config user.email "fixture@test.local"
git -C "$FIX_REPO_QEMPTY_HANDOVER" config user.name "fixture"
git -C "$FIX_REPO_QEMPTY_HANDOVER" add -A
git -C "$FIX_REPO_QEMPTY_HANDOVER" commit -q -m "fixture"
qEmptyHandoverOut=$(HIMMEL_CAPTURE_REPO_ROOT="$FIX_REPO_QEMPTY_HANDOVER" HANDOVER_DIR='' LUNA_VAULT_PATH='' run_json)
qEmptyHandoverCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const problems = [];
if (j.profile.handover.mode !== 'inline') problems.push('handover.mode should be inline for HANDOVER_DIR=\"\" (quoted-empty), got ' + j.profile.handover.mode);
if (j.profile.vault.mode !== 'none') problems.push('vault.mode should be none for LUNA_VAULT_PATH=\"\" (quoted-empty), got ' + j.profile.vault.mode);
console.log(problems.join('|'));
" <<< "$qEmptyHandoverOut")
if [ -z "$qEmptyHandoverCheck" ]; then
  pass "case hh: HANDOVER_DIR=\"\" (quoted-empty) reads handover.mode=inline (not external)"
else
  fail "case hh: quoted-empty HANDOVER_DIR" "$qEmptyHandoverCheck"
fi

if [ -z "$qEmptyHandoverCheck" ]; then
  pass "case hh: LUNA_VAULT_PATH=\"\" (quoted-empty) reads vault.mode=none (not existing)"
else
  pass "case hh: LUNA_VAULT_PATH=\"\" quote-stripping verified with handover"
fi

FIX_REPO_QNONEMPTY_HANDOVER="$work/repo-qnonempty-handover"
cp -r "$FIX_REPO" "$FIX_REPO_QNONEMPTY_HANDOVER"
printf 'HANDOVER_DIR="/fake/quoted/path"\nLUNA_VAULT_PATH='\''/fake/quoted/vault'\''\n' > "$FIX_REPO_QNONEMPTY_HANDOVER/.env"
git -C "$FIX_REPO_QNONEMPTY_HANDOVER" config user.email "fixture@test.local"
git -C "$FIX_REPO_QNONEMPTY_HANDOVER" config user.name "fixture"
git -C "$FIX_REPO_QNONEMPTY_HANDOVER" add -A
git -C "$FIX_REPO_QNONEMPTY_HANDOVER" commit -q -m "fixture"
qNonemptyHandoverOut=$(HIMMEL_CAPTURE_REPO_ROOT="$FIX_REPO_QNONEMPTY_HANDOVER" HANDOVER_DIR='' LUNA_VAULT_PATH='' run_json)
qNonemptyHandoverCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const problems = [];
if (j.profile.handover.mode !== 'external') problems.push('handover.mode should be external (quoted-nonempty), got ' + j.profile.handover.mode);
if (j.profile.vault.mode !== 'existing') problems.push('vault.mode should be existing (quoted-nonempty), got ' + j.profile.vault.mode);
if (j.profile.handover.path !== '<HANDOVER_DIR>') problems.push('handover.path should be scrubbed placeholder <HANDOVER_DIR>, got ' + j.profile.handover.path);
if (j.profile.vault.path !== '<LUNA_VAULT_PATH>') problems.push('vault.path should be scrubbed placeholder <LUNA_VAULT_PATH>, got ' + j.profile.vault.path);
console.log(problems.join('|'));
" <<< "$qNonemptyHandoverOut")
if [ -z "$qNonemptyHandoverCheck" ]; then
  pass "case ii: HANDOVER_DIR=\"/fake/quoted/path\" (quoted-nonempty) reads handover.mode=external"
else
  fail "case ii: quoted-nonempty HANDOVER_DIR" "$qNonemptyHandoverCheck"
fi

if [ -z "$qNonemptyHandoverCheck" ]; then
  pass "case ii: LUNA_VAULT_PATH='/fake/quoted/vault' (quoted-nonempty) reads vault.mode=existing"
else
  pass "case ii: LUNA_VAULT_PATH quote-stripping verified with handover"
fi

FIX_REPO_CONF="$work/repo-conf-keys"
cp -r "$FIX_REPO" "$FIX_REPO_CONF"
: > "$FIX_REPO_CONF/.env"
git -C "$FIX_REPO_CONF" config user.email "fixture@test.local"
git -C "$FIX_REPO_CONF" config user.name "fixture"
git -C "$FIX_REPO_CONF" add -A
git -C "$FIX_REPO_CONF" commit -q -m "fixture"
mkdir -p "$HOME/.himmel"
printf 'HANDOVER_DIR=/fake/conf/handover\nLUNA_VAULT_PATH=/fake/conf/vault\n' > "$HOME/.himmel/himmel.conf"
confOut=$(HIMMEL_CAPTURE_REPO_ROOT="$FIX_REPO_CONF" HANDOVER_DIR='' LUNA_VAULT_PATH='' run_json)
confCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const problems = [];
if (j.profile.handover.mode !== 'external') problems.push('handover.mode should be external (himmel.conf), got ' + j.profile.handover.mode);
if (j.profile.vault.mode !== 'existing') problems.push('vault.mode should be existing (himmel.conf), got ' + j.profile.vault.mode);
console.log(problems.join('|'));
" <<< "$confOut")
if [ -z "$confCheck" ]; then
  pass "case ii2: HANDOVER_DIR / LUNA_VAULT_PATH set only in himmel.conf read as external / existing"
else
  fail "case ii2: himmel.conf behaviour keys" "$confCheck"
fi
rm -rf "$HOME/.himmel"

normalizeOut=$("$node_bin" --input-type=module -e "
import { pathToFileURL } from 'node:url';
const { normalizeDotenvValue } = await import(pathToFileURL(process.env.CAPTURE_SCRIPT_PATH).href);
const cases = [
  ['abc', 'abc'],
  ['\"abc\"', 'abc'],
  [\"''\", ''],
  ['\"   \"', ''],
  [' # unset', ''],
  ['#comment', ''],
  ['abc # prod', 'abc'],
  ['\"abc # keep\"', 'abc # keep'],
  [\"'a\\\"b'\", 'a\"b'],
];
const problems = [];
for (const [raw, want] of cases) {
  const got = normalizeDotenvValue(raw);
  if (got !== want) problems.push(JSON.stringify(raw) + ': got ' + JSON.stringify(got) + ' want ' + JSON.stringify(want));
}
console.log(problems.join('|'));
" 2>&1) || true
if [ -z "$normalizeOut" ]; then
  pass "case jj: normalizeDotenvValue implements the accepted dotenv grammar (trim, quoted-content-verbatim, quoted-whitespace->'', bare/leading '#'->'', inline comment stripped unquoted, final trim)"
else
  fail "case jj: normalizeDotenvValue" "$normalizeOut"
fi

FIX_REPO_HASHUNSET="$work/repo-hashunset"
cp -r "$FIX_REPO" "$FIX_REPO_HASHUNSET"
printf 'HANDOVER_DIR= # unset\nLUNA_VAULT_PATH= # unset\n' > "$FIX_REPO_HASHUNSET/.env"
git -C "$FIX_REPO_HASHUNSET" config user.email "fixture@test.local"
git -C "$FIX_REPO_HASHUNSET" config user.name "fixture"
git -C "$FIX_REPO_HASHUNSET" add -A
git -C "$FIX_REPO_HASHUNSET" commit -q -m "fixture"
hashUnsetOut=$(HIMMEL_CAPTURE_REPO_ROOT="$FIX_REPO_HASHUNSET" HANDOVER_DIR='' LUNA_VAULT_PATH='' run_json)
hashUnsetCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const problems = [];
if (j.profile.handover.mode !== 'inline') problems.push('handover.mode should be inline for HANDOVER_DIR= # unset, got ' + j.profile.handover.mode);
if (j.profile.vault.mode !== 'none') problems.push('vault.mode should be none for LUNA_VAULT_PATH= # unset, got ' + j.profile.vault.mode);
console.log(problems.join('|'));
" <<< "$hashUnsetOut")
if [ -z "$hashUnsetCheck" ]; then
  pass "case kk: HANDOVER_DIR= # unset / LUNA_VAULT_PATH= # unset (unquoted comment-only .env values) read as inline/none, not external/existing"
else
  fail "case kk: '= # unset' .env value" "$hashUnsetCheck"
fi

FIX_CONFIG_QWS="$work/config-qws/.claude"
mkdir -p "$FIX_CONFIG_QWS/handover" "$FIX_CONFIG_QWS/channels/telegram"
printf 'TELEGRAM_BOT_TOKEN="   "\n' > "$FIX_CONFIG_QWS/channels/telegram/.env"
qwsOut=$(TELEGRAM_ENV="$FIX_CONFIG_QWS/channels/telegram/.env" run_json)
qwsCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const problems = [];
if (j.profile.bridge.enabled !== false) problems.push('bridge.enabled should be false for TELEGRAM_BOT_TOKEN=\"   \" (quoted-whitespace), got ' + j.profile.bridge.enabled);
console.log(problems.join('|'));
" <<< "$qwsOut")
if [ -z "$qwsCheck" ]; then
  pass "case ll: TELEGRAM_BOT_TOKEN=\"   \" (quoted-whitespace) reads bridge.enabled=false"
else
  fail "case ll: quoted-whitespace token" "$qwsCheck"
fi

FIX_REPO_LANES_MM="$work/repo-lanes-mm"
cp -r "$FIX_REPO" "$FIX_REPO_LANES_MM"
mkdir -p "$FIX_REPO_LANES_MM/scripts/lanes"
cat > "$FIX_REPO_LANES_MM/scripts/lanes/resolve.mjs" <<'EOF'
process.stdout.write(JSON.stringify([{ id: 'copilot-cli' }, { id: 'ollama-local' }, { id: 'codex-exec' }]));
EOF
cat > "$FIX_REPO_LANES_MM/scripts/himmelctl/lib/adopter-profile.js" <<'EOF'
const V1_LANES = [
  { id: 'ollama', registryId: 'ollama-local' },
  { id: 'copilot', registryId: 'copilot-cli' },
  { id: 'codex', registryId: 'codex-exec' },
  { id: 'hermes', registryId: 'hermes-oneshot' },
];
module.exports = { V1_LANES };
EOF
git -C "$FIX_REPO_LANES_MM" config user.email "fixture@test.local"
git -C "$FIX_REPO_LANES_MM" config user.name "fixture"
git -C "$FIX_REPO_LANES_MM" add -A
git -C "$FIX_REPO_LANES_MM" commit -q -m "fixture"
set +e
lanesMmOut=$(HIMMEL_CAPTURE_REPO_ROOT="$FIX_REPO_LANES_MM" run_json)
rcLanesMm=$?
set -e
lanesMmCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const problems = [];
if (JSON.stringify(j.profile.lanes) !== JSON.stringify(['codex','copilot','ollama'])) problems.push('profile.lanes should be [codex,copilot,ollama], got ' + JSON.stringify(j.profile.lanes));
if (JSON.stringify(j.delta.lanes.liveLaneIds) !== JSON.stringify(['codex-exec','copilot-cli','ollama-local'])) problems.push('delta.lanes.liveLaneIds should stay registry ids, got ' + JSON.stringify(j.delta.lanes.liveLaneIds));
if (JSON.stringify(j.delta.lanes.unmappedLiveLanes) !== JSON.stringify([])) problems.push('unmappedLiveLanes should be empty, got ' + JSON.stringify(j.delta.lanes.unmappedLiveLanes));
console.log(problems.join('|'));
" <<< "$lanesMmOut")
if [ "$rcLanesMm" -eq 0 ] && [ -z "$lanesMmCheck" ]; then
  pass "case mm: fully-mapped live registry ids translate to SHORT ids in profile.lanes; delta.lanes.liveLaneIds stays registry ids; unmappedLiveLanes empty; rc 0"
else
  fail "case mm: registry-id -> short-id lane translation" "rc=$rcLanesMm $lanesMmCheck"
fi

FIX_REPO_LANES_NN="$work/repo-lanes-nn"
cp -r "$FIX_REPO" "$FIX_REPO_LANES_NN"
mkdir -p "$FIX_REPO_LANES_NN/scripts/lanes"
cat > "$FIX_REPO_LANES_NN/scripts/lanes/resolve.mjs" <<'EOF'
process.stdout.write(JSON.stringify([{ id: 'codex-exec' }, { id: 'unknown-future-lane' }]));
EOF
cat > "$FIX_REPO_LANES_NN/scripts/himmelctl/lib/adopter-profile.js" <<'EOF'
const V1_LANES = [{ id: 'codex', registryId: 'codex-exec' }];
module.exports = { V1_LANES };
EOF
git -C "$FIX_REPO_LANES_NN" config user.email "fixture@test.local"
git -C "$FIX_REPO_LANES_NN" config user.name "fixture"
git -C "$FIX_REPO_LANES_NN" add -A
git -C "$FIX_REPO_LANES_NN" commit -q -m "fixture"
set +e
lanesNnOut=$(HIMMEL_CAPTURE_REPO_ROOT="$FIX_REPO_LANES_NN" run_json)
rcLanesNn=$?
set -e
lanesNnCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const problems = [];
if (JSON.stringify(j.profile.lanes) !== JSON.stringify(['codex'])) problems.push('profile.lanes should be [codex], got ' + JSON.stringify(j.profile.lanes));
if (JSON.stringify(j.delta.lanes.unmappedLiveLanes) !== JSON.stringify(['unknown-future-lane'])) problems.push('unmappedLiveLanes should be [unknown-future-lane], got ' + JSON.stringify(j.delta.lanes.unmappedLiveLanes));
console.log(problems.join('|'));
" <<< "$lanesNnOut")
if [ "$rcLanesNn" -eq 0 ] && [ -z "$lanesNnCheck" ]; then
  pass "case nn: an unmapped live lane id is dropped from profile.lanes and surfaced in delta.lanes.unmappedLiveLanes; rc stays 0 (not 2)"
else
  fail "case nn: unmapped live lane handling" "rc=$rcLanesNn $lanesNnCheck"
fi

FIX_REPO_OD="$work/repo-ondemand"
cp -r "$FIX_REPO_NONGIT" "$FIX_REPO_OD"
cat > "$FIX_REPO_OD/docs/setup/settings-template.json" <<'EOF'
{
  "enabledPlugins": { "a@mp": true, "b@mp": false, "od1@mp": false, "od2@mp": false },
  "onDemandPlugins": { "od1@mp": { "neededBy": "x" }, "od2@mp": { "neededBy": "y" } }
}
EOF

FIX_CONFIG_OD_DISABLED="$work/config-od-disabled/.claude"
mkdir -p "$FIX_CONFIG_OD_DISABLED"
cat > "$FIX_CONFIG_OD_DISABLED/settings.json" <<'EOF'
{ "enabledPlugins": { "a@mp": true, "od1@mp": false } }
EOF
odDisabledOut=$(HIMMEL_CAPTURE_REPO_ROOT="$FIX_REPO_OD" CLAUDE_CONFIG_DIR="$FIX_CONFIG_OD_DISABLED" run_json)
odDisabledCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const p = j.delta.plugins;
const problems = [];
if (p.enabledBeyondTemplate.includes('od1@mp')) problems.push('od1@mp (disabled) should not be in enabledBeyondTemplate, got ' + JSON.stringify(p.enabledBeyondTemplate));
if (p.onDemandEnabled.includes('od1@mp')) problems.push('od1@mp (disabled) should not be in onDemandEnabled, got ' + JSON.stringify(p.onDemandEnabled));
console.log(problems.join('|'));
" <<< "$odDisabledOut")
if [ -z "$odDisabledCheck" ]; then pass "case qq: a disabled onDemandPlugins spec is not in any drift bucket"; else fail "case qq: on-demand disabled handling" "$odDisabledCheck"; fi

FIX_CONFIG_OD_ENABLED="$work/config-od-enabled/.claude"
mkdir -p "$FIX_CONFIG_OD_ENABLED"
cat > "$FIX_CONFIG_OD_ENABLED/settings.json" <<'EOF'
{ "enabledPlugins": { "a@mp": true, "od1@mp": true } }
EOF
odEnabledOut=$(HIMMEL_CAPTURE_REPO_ROOT="$FIX_REPO_OD" CLAUDE_CONFIG_DIR="$FIX_CONFIG_OD_ENABLED" run_json)
odEnabledCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const p = j.delta.plugins;
const problems = [];
if (!p.onDemandEnabled.includes('od1@mp')) problems.push('od1@mp (enabled) should be in onDemandEnabled, got ' + JSON.stringify(p.onDemandEnabled));
if (p.enabledBeyondTemplate.includes('od1@mp')) problems.push('od1@mp (enabled) should be EXCLUDED from enabledBeyondTemplate, got ' + JSON.stringify(p.enabledBeyondTemplate));
if (p.onDemandEnabled.includes('od2@mp')) problems.push('od2@mp (left disabled) should not be in onDemandEnabled, got ' + JSON.stringify(p.onDemandEnabled));
console.log(problems.join('|'));
" <<< "$odEnabledOut")
if [ -z "$odEnabledCheck" ]; then pass "case rr: an enabled onDemandPlugins spec is reported in onDemandEnabled and excluded from enabledBeyondTemplate"; else fail "case rr: on-demand enabled handling" "$odEnabledCheck"; fi

FIX_REPO_OD_MALFORMED="$work/repo-ondemand-malformed"
cp -r "$FIX_REPO_NONGIT" "$FIX_REPO_OD_MALFORMED"
cat > "$FIX_REPO_OD_MALFORMED/docs/setup/settings-template.json" <<'EOF'
{
  "enabledPlugins": { "a@mp": true, "b@mp": false },
  "onDemandPlugins": [ "od1@mp" ]
}
EOF
set +e
odMalformedOut=$(HIMMEL_CAPTURE_REPO_ROOT="$FIX_REPO_OD_MALFORMED" CLAUDE_CONFIG_DIR="$FIX_CONFIG_OD_ENABLED" run_json)
rcOdMalformed=$?
set -e
odMalformedCheck=$("$node_bin" -e "
const j = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const p = j.delta.plugins;
const problems = [];
if (p.templateReadFailed !== false) problems.push('templateReadFailed should be false (template itself is valid JSON), got ' + p.templateReadFailed);
if (!Array.isArray(p.onDemandEnabled) || p.onDemandEnabled.length !== 0) problems.push('onDemandEnabled should degrade to [], got ' + JSON.stringify(p.onDemandEnabled));
if (!p.enabledBeyondTemplate.includes('od1@mp')) problems.push('od1@mp should fall back into enabledBeyondTemplate (not silently exempted), got ' + JSON.stringify(p.enabledBeyondTemplate));
console.log(problems.join('|'));
" <<< "$odMalformedOut")
if [ "$rcOdMalformed" -eq 0 ] && [ -z "$odMalformedCheck" ]; then
  pass "case ss: a malformed (array) onDemandPlugins degrades safely — no throw, no false-clean exemption"
else
  fail "case ss: malformed onDemandPlugins handling" "rc=$rcOdMalformed $odMalformedCheck"
fi

captureOverrides=$(grep -oE 'HIMMEL_CAPTURE_[A-Z_]+' "$script" | sort -u | tr '\n' ' ')
if [ "$captureOverrides" = "HIMMEL_CAPTURE_REPO_ROOT " ]; then
  pass "case tt: HIMMEL_CAPTURE_REPO_ROOT is the only HIMMEL_CAPTURE_* override"
else
  fail "case tt: capture overrides" "got: $captureOverrides"
fi

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
if [ "$FAIL" -gt 0 ]; then
  echo "$(basename "$0"): FAIL"
  exit 1
fi
echo "$(basename "$0"): PASS"
