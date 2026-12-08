#!/usr/bin/env bash
# test-wizard-gaps.sh: hermetic tests for `himmelctl gaps`, which diffs this setup's saved install profile against a reference profile.

set -euo pipefail

repo_root=$(git rev-parse --show-toplevel)
# shellcheck disable=SC1091
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
wizard="$repo_root/scripts/himmelctl/bin.js"
[ -f "$wizard" ] || { echo "FAIL: $wizard not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

node_bin=$(command -v node)

work=$(mktemp -d "${TMPDIR:-/tmp}/wizard-gaps.XXXXXX") || fail "mktemp -d failed"
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

write_cache_off() {
  mkdir -p "$1"
  cat > "$1/install-profile.json" <<'JSON'
{
  "schemaVersion": 2,
  "profile": "starter",
  "devOverlay": false,
  "scope": "project",
  "vault": { "mode": "none", "path": "" },
  "handover": { "mode": "inline", "path": "" },
  "pluginSet": "lean",
  "lanes": [],
  "lanesMeaningful": true,
  "alwaysOn": false
}
JSON
}

write_cache_match() {
  mkdir -p "$1"
  cp "$repo_root/docs/setup/profiles/operator.install-profile.json" "$1/install-profile.json"
}

write_cache_missing_alwaysOn() {
  mkdir -p "$1"
  cat > "$1/install-profile.json" <<'JSON'
{
  "schemaVersion": 2,
  "profile": "starter",
  "devOverlay": false,
  "scope": "project",
  "vault": { "mode": "none", "path": "" },
  "handover": { "mode": "inline", "path": "" },
  "pluginSet": "lean",
  "lanes": [],
  "lanesMeaningful": true
}
JSON
}

write_cache_missing_cadence() {
  mkdir -p "$1"
  cat > "$1/install-profile.json" <<'JSON'
{
  "schemaVersion": 2,
  "profile": "starter",
  "devOverlay": false,
  "scope": "project",
  "vault": { "mode": "none", "path": "" },
  "handover": { "mode": "inline", "path": "" },
  "pluginSet": "lean",
  "lanes": [],
  "lanesMeaningful": true,
  "alwaysOn": false,
  "cadences": { "qmd": "off" }
}
JSON
}

write_cache_legacy_contributor() {
  mkdir -p "$1"
  cat > "$1/install-profile.json" <<'JSON'
{
  "role": "contributor",
  "scope": "project",
  "pluginSet": "lean",
  "vault": { "mode": "none", "path": "" },
  "handover": { "mode": "inline", "path": "" },
  "lanes": []
}
JSON
}

home="$work/home"; mkdir -p "$home"
homeWin=$(winpath "$home")

run_gaps() {
  local _cache="$1"; shift
  HIMMELCTL_CACHE_DIR="$(winpath "$_cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$_cache/luna-config.json")" HOME="$home" USERPROFILE="$homeWin" \
    "$node_bin" "$wizard" gaps "$@"
}

cacheAB="$work/cache-ab"; write_cache_off "$cacheAB"
set +e
outAB=$(run_gaps "$cacheAB" 2>&1); rcAB=$?
set -e
[ "$rcAB" -eq 0 ] || fail "case a/b: gaps should exit 0 even with gaps present (got rc=$rcAB): $outAB"
grepq "$outAB" -i 'not a gap' || fail "case a: expected group (a) to label an off answer as a choice, not a gap (got: $outAB)"
grepq "$outAB" -i 'always-on' || fail "case a: expected the always-on field to appear as an off-by-choice gap (got: $outAB)"
grepq "$outAB" -F 'Armed cadences beyond the pipeline family (graphmap, qmd, drift-fix, ggs) (covered by the wizard)' || fail "case b: expected a reference-only item to be listed by its label (got: $outAB)"
grepq "$outAB" -E 'HIMMEL-[0-9]' && fail "case b: the text report must not print internal ticket keys (got: $outAB)"
echo "ok: case a/b — an all-off profile surfaces group (a) as a labelled choice and group (b) by label, no ticket key; exit 0"

outJSON=$(run_gaps "$cacheAB" --json)
node -e '
  const data = JSON.parse(require("fs").readFileSync(0, "utf8"));
  if (!Array.isArray(data.choices) || data.choices.length === 0) throw new Error("choices should be a non-empty array");
  if (!Array.isArray(data.referenceOnly) || data.referenceOnly.length === 0) throw new Error("referenceOnly should be a non-empty array");
  if (!Array.isArray(data.unverified)) throw new Error("unverified should be an array");
  const states = ["covered by the wizard", "planned", "not planned"];
  const bad = data.referenceOnly.find((r) => !states.includes(r.state));
  if (bad) throw new Error("every referenceOnly row must carry a state from " + JSON.stringify(states) + ", got: " + JSON.stringify(bad));
  if (/HIMMEL-\d/.test(JSON.stringify(data.referenceOnly))) throw new Error("referenceOnly must carry no ticket key");
' <<< "$outJSON" || fail "case c: --json output failed shape assertions (got: $outJSON)"
echo "ok: case c/d — --json is parseable, has the expected {choices,referenceOnly,unverified} shape, every referenceOnly row carries a state and no ticket key"

cacheEmpty="$work/cache-empty"; mkdir -p "$cacheEmpty"
set +e
errE=$(run_gaps "$cacheEmpty" 2>&1); rcE=$?
set -e
[ "$rcE" -ne 0 ] || fail "case e: a missing install profile should exit non-zero (got rc=$rcE): $errE"
grepq "$errE" -F 'no himmelctl install profile found' || fail "case e: expected the standard missing-profile message (got: $errE)"
grepq "$errE" -F 'run himmelctl install first' || fail "case e: expected the standard missing-profile message (got: $errE)"
echo "ok: case e — a missing install profile exits non-zero with the standard message"

cacheMatch="$work/cache-match"; write_cache_match "$cacheMatch"
outMatch=$(run_gaps "$cacheMatch" --json)
node -e '
  const data = JSON.parse(require("fs").readFileSync(0, "utf8"));
  if (data.choices.length !== 0) throw new Error("an identical profile should have zero off-by-choice gaps, got: " + JSON.stringify(data.choices));
  if (data.unverified.length === 0) throw new Error("an identical profile should have unverified (present-but-unconfirmed) entries");
' <<< "$outMatch" || fail "case g: identical-profile assertions failed (got: $outMatch)"
echo "ok: case g — an identical-to-reference profile has zero choices and non-empty unverified entries"

standaloneProfile="$work/standalone.json"
cp "$repo_root/docs/setup/profiles/operator.install-profile.json" "$standaloneProfile"
cacheUnused="$work/cache-unused"; mkdir -p "$cacheUnused"
set +e
outH=$(HIMMELCTL_CACHE_DIR="$(winpath "$cacheUnused")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheUnused/luna-config.json")" HOME="$home" USERPROFILE="$homeWin" \
  "$node_bin" "$wizard" gaps --from-profile "$(winpath "$standaloneProfile")" 2>&1); rcH=$?
set -e
[ "$rcH" -eq 0 ] || fail "case h: --from-profile should let gaps run without a cache profile (got rc=$rcH): $outH"
echo "ok: case h — --from-profile points gaps at a profile outside the cache dir"

set +e
errI=$(run_gaps "$cacheAB" --preset '../evil' 2>&1); rcI=$?
set -e
[ "$rcI" -ne 0 ] || fail "case i: --preset '../evil' should be rejected (got rc=$rcI): $errI"
grepq "$errI" -i 'preset' || fail "case i: expected an error naming --preset (got: $errI)"
echo "ok: case i — --preset rejects a path-traversal name"

outHelp=$(HIMMELCTL_CACHE_DIR="$(winpath "$work/help-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$work/help-cache/luna-config.json")" HOME="$home" USERPROFILE="$homeWin" \
  "$node_bin" "$wizard" --help)
grepq "$outHelp" 'gaps' || fail "case j: bare --help should list the gaps subcommand (got: $outHelp)"
echo "ok: case j — gaps is listed in the USAGE banner"

cacheK="$work/cache-k"; write_cache_missing_alwaysOn "$cacheK"
outKjson=$(run_gaps "$cacheK" --json)
node -e '
  const data = JSON.parse(require("fs").readFileSync(0, "utf8"));
  if (!Array.isArray(data.notRecorded)) throw new Error("notRecorded should be an array");
  const bad = data.choices.find((c) => c.field === "alwaysOn");
  if (bad) throw new Error("a MISSING field must never be reported as a choice, got: " + JSON.stringify(bad));
  const nr = data.notRecorded.find((n) => n.field === "alwaysOn");
  if (!nr) throw new Error("a MISSING field should be reported as notRecorded, got: " + JSON.stringify(data.notRecorded));
' <<< "$outKjson" || fail "case k: --json missing-field assertions failed (got: $outKjson)"
outKtext=$(run_gaps "$cacheK")
grepq "$outKtext" -i 'not recorded' || fail "case k: expected a not-recorded section in console output (got: $outKtext)"
echo "ok: case k — a profile missing a field entirely is reported as not recorded, never as a choice"

repoStubL="$work/repo-stub-l"
mkdir -p "$repoStubL/docs/setup/profiles"
cp "$repo_root/docs/setup/profiles/operator.install-profile.json" "$repoStubL/docs/setup/profiles/custom.install-profile.json"
cacheL="$work/cache-l"; write_cache_off "$cacheL"
outLjson=$(HIMMELCTL_CACHE_DIR="$(winpath "$cacheL")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheL/luna-config.json")" HOME="$home" USERPROFILE="$homeWin" \
  HIMMELCTL_REPO_ROOT="$(winpath "$repoStubL")" "$node_bin" "$wizard" gaps --preset custom --json)
node -e '
  const data = JSON.parse(require("fs").readFileSync(0, "utf8"));
  if (!Array.isArray(data.referenceOnly) || data.referenceOnly.length !== 0) throw new Error("a non-operator preset must omit group (b), got: " + JSON.stringify(data.referenceOnly));
  if (data.referenceOnlyOmitted !== true) throw new Error("expected referenceOnlyOmitted:true for a non-operator preset");
' <<< "$outLjson" || fail "case l: --json non-operator-preset assertions failed (got: $outLjson)"
outLtext=$(HIMMELCTL_CACHE_DIR="$(winpath "$cacheL")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheL/luna-config.json")" HOME="$home" USERPROFILE="$homeWin" \
  HIMMELCTL_REPO_ROOT="$(winpath "$repoStubL")" "$node_bin" "$wizard" gaps --preset custom)
grepq "$outLtext" 'Armed cadences beyond the pipeline family' && fail "case l: a non-operator preset must not present the operator TBD rows as its own (got: $outLtext)"
grepq "$outLtext" -i 'omitted' || fail "case l: expected an omission note explaining why group (b) is empty (got: $outLtext)"
echo "ok: case l — a non-operator --preset omits the operator-machine TBD rows instead of presenting them as its own"

cacheM="$work/cache-m"; write_cache_missing_cadence "$cacheM"
outMjson=$(run_gaps "$cacheM" --json)
node -e '
  const data = JSON.parse(require("fs").readFileSync(0, "utf8"));
  const badChoice = data.choices.find((c) => c.field === "cadences.pipeline");
  if (badChoice) throw new Error("a MISSING cadence must never be reported as a choice, got: " + JSON.stringify(badChoice));
  const nr = data.notRecorded.find((n) => n.field === "cadences.pipeline");
  if (!nr) throw new Error("a MISSING cadence should be reported as notRecorded, got: " + JSON.stringify(data.notRecorded));
  // qmd was explicitly answered "off" (present, not absent) -> still a real choice.
  const qmdChoice = data.choices.find((c) => c.field === "cadences.qmd");
  if (!qmdChoice) throw new Error("an explicitly off cadence should still be reported as a choice, got: " + JSON.stringify(data.choices));
' <<< "$outMjson" || fail "case m: --json missing-cadence assertions failed (got: $outMjson)"
echo "ok: case m — a cadence armed in the reference but absent from this profile is reported as not recorded, never as a choice"

cacheN="$work/cache-n"; write_cache_legacy_contributor "$cacheN"
outNjson=$(run_gaps "$cacheN" --json)
node -e '
  const data = JSON.parse(require("fs").readFileSync(0, "utf8"));
  const badChoice = data.choices.find((c) => c.field === "lanes.codex");
  if (badChoice) throw new Error("a never-asked lanes profile must never report a lane as a choice, got: " + JSON.stringify(badChoice));
  const nr = data.notRecorded.find((n) => n.field === "lanes.codex");
  if (!nr) throw new Error("a never-asked lanes profile should report the reference lane as notRecorded, got: " + JSON.stringify(data.notRecorded));
' <<< "$outNjson" || fail "case n: --json never-asked-lanes assertions failed (got: $outNjson)"
echo "ok: case n — a legacy contributor profile that never answered lanes reports reference lanes as not recorded, never as a choice"

outOjson=$(run_gaps "$cacheAB" --json)
node -e '
  const data = JSON.parse(require("fs").readFileSync(0, "utf8"));
  const nr = data.notRecorded.find((n) => n.field === "lanes.codex");
  if (nr) throw new Error("an EXPLICIT empty lane selection must never be reported as notRecorded, got: " + JSON.stringify(nr));
  const c = data.choices.find((c) => c.field === "lanes.codex");
  if (!c) throw new Error("an EXPLICIT empty lane selection should still be reported as a choice, got: " + JSON.stringify(data.choices));
' <<< "$outOjson" || fail "case o: --json explicit-empty-lanes assertions failed (got: $outOjson)"
echo "ok: case o — an explicit empty lane selection (lanesMeaningful:true) still reports reference lanes as a choice, never as not recorded"

echo "PASS"
