#!/usr/bin/env bash
# test-wizard-profile-lint.sh: CI staleness/validation check for CHECKED-IN
# install-profile fixtures (part B item 4; mirrors the
# secrets-manifest CI-staleness precedent, and the
# test-wizard-manifest-v2.sh sibling-suite pattern in this same directory).
#
# docs/setup/profiles/*.install-profile.json is the agreed canonical location
# for hand-authored install-profile fixtures an operator can point
# --from-profile at. This
# suite proves every file that ends up there actually validates against the
# REAL v2 schema bin.js's own loadProfile() enforces, never a hand-rolled
# duplicate of that schema that could silently drift from it.
#
# How the real validator is invoked: bin.js exports nothing (main() runs
# unconditionally on load, so `require`-ing it as a module would execute the
# CLI against this test's own argv) and there is no separate profile-lint
# entrypoint. `loadProfile()` already runs as literally the FIRST thing
# `install --from-profile <path>` does (bin.js's own cmdInstall step 0, before
# any side effect. See its comment: "load + validate the FULL schema BEFORE
# any side effect"), so `node bin.js install --dry-run --from-profile <path>`
# invokes the real validator with zero code changes to bin.js: rc=2 + a
# per-field message means the profile is rejected, rc=0 means it validated
# AND the rest of the (side-effect-free, --dry-run) preview completed. This
# can never drift from the real validator because it *is* the real validator.
#
# Covers:
#   a. POSITIVE CONTROL (mandatory): a hand-built valid v2
#      profile fixture -> rc=0.
#   b. POSITIVE CONTROL: a hand-built v2 profile with one bad enum field
#      -> rc=2, message naming the bad field. Cases a+b together prove the
#      harness's invocation actually runs a real, discriminating validator:
#      a suite that only ever saw rc=0 would pass just as "green" if the
#      invocation were silently a no-op.
#   c. every real docs/setup/profiles/*.install-profile.json in this checkout
#      (today: operator.install-profile.json) lints
#      clean via the SAME invocation as cases a/b. The empty-glob vacuous-pass
#      path stays in the harness BY DESIGN: case a/b already prove the
#      invocation isn't vacuous in general, and an empty directory should
#      never fail this suite. It just isn't exercised while a real fixture
#      is checked in.

set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

repo_root=$(git rev-parse --show-toplevel)
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
wizard="$repo_root/scripts/himmelctl/bin.js"
[ -f "$wizard" ] || { echo "FAIL: $wizard not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }

node_bin=$(command -v node)

export HIMMELCTL_BASH=bash

# shellcheck source=lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/hermetic-path.sh"

work=$(mktemp -d "${TMPDIR:-/tmp}/profile-lint.XXXXXX")
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

HIMMELCTL_BIN_DIR="$(winpath "$work/isolated-bin")"
export HIMMELCTL_BIN_DIR

build_path() {
  local _stub="$1"; shift
  local _present=() _absent=() _stage=0 _t
  for _t in "$@"; do
    if [ "$_t" = "--" ]; then _stage=1; continue; fi
    if [ "$_stage" -eq 0 ]; then _present+=("$_t"); else _absent+=("$_t"); fi
  done
  for _t in "${_present[@]}"; do
    link_hermetic_tool "$_t" "$_stub"
  done
  local _scrubbed="$PATH"
  if [ "${#_absent[@]}" -gt 0 ]; then
    _scrubbed=$(scrub_path "$PATH" "${_absent[@]}")
  fi
  printf '%s:%s' "$_stub" "$_scrubbed"
}

make_git_stub() {
  local _d="$1" _url="$2"
  cat > "$_d/git" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "remote" ] && [ "\$2" = "get-url" ] && [ "\$3" = "origin" ]; then
  printf '%s\n' "$_url"
  exit 0
fi
exit 0
STUB
  chmod +x "$_d/git"
}

make_fixture() {
  local _d="$1"
  mkdir -p "$_d/scripts/lanes"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$_d/scripts/adopt.sh"
  chmod +x "$_d/scripts/adopt.sh"
  cp "$repo_root/scripts/lanes/lanes.json" "$_d/scripts/lanes/lanes.json"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$_d/scripts/setup.sh"
  chmod +x "$_d/scripts/setup.sh"
}

fixture="$work/fixture"
make_fixture "$fixture"

lint_profile() {
  local _profile="$1"
  run_install --from-profile "$(winpath "$_profile")"
}

run_install() {
  local _stub="$work/lint-stub-$RANDOM"; mkdir -p "$_stub"
  local _home="$work/lint-home-$RANDOM"; mkdir -p "$_home"
  local _p
  _p=$(build_path "$_stub" bash jq python3 npm --)
  make_git_stub "$_stub" "https://github.com/someone/other-repo.git"
  PATH="$_p" HOME="$_home" USERPROFILE="$(winpath "$_home")" HIMMELCTL_CACHE_DIR="$(winpath "$_home.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$_home.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
    HIMMELCTL_REPO_ROOT="$(winpath "$fixture")" \
    "$node_bin" "$wizard" install --dry-run "$@" \
    </dev/null 2>&1
}

validProfile="$work/valid.install-profile.json"
cat > "$validProfile" <<'JSON'
{
  "schemaVersion": 2,
  "profile": "starter",
  "devOverlay": false,
  "tier": "standard",
  "scope": "project",
  "vault": { "mode": "none", "path": "" },
  "handover": { "mode": "inline", "path": "" },
  "pluginSet": "lean",
  "lanes": [],
  "lanesMeaningful": true,
  "alwaysOn": false
}
JSON
set +e
outA=$(lint_profile "$validProfile"); rcA=$?
set -e
[ "$rcA" -eq 0 ] || fail "case a: a valid v2 profile should lint clean (got rc=$rcA): $outA"
echo "ok: case a — a valid v2 install-profile fixture lints clean (rc=0)"

brokenProfile="$work/broken.install-profile.json"
cat > "$brokenProfile" <<'JSON'
{
  "schemaVersion": 2,
  "profile": "starter",
  "devOverlay": false,
  "tier": "standard",
  "scope": "bogus",
  "vault": { "mode": "none", "path": "" },
  "handover": { "mode": "inline", "path": "" },
  "pluginSet": "lean",
  "lanes": [],
  "lanesMeaningful": true,
  "alwaysOn": false
}
JSON
set +e
outB=$(lint_profile "$brokenProfile"); rcB=$?
set -e
[ "$rcB" -eq 2 ] || fail "case b: a profile with scope:'bogus' should exit 2 (got rc=$rcB): $outB"
grepq "$outB" -i "field 'scope'" \
  || fail "case b: error should name the bad 'scope' field (got: $outB)"
echo "ok: case b — a broken v2 install-profile fixture (bad enum) exits 2 naming the field — proves the validator actually discriminates"

shopt -s nullglob
profileFiles=("$repo_root"/docs/setup/profiles/*.install-profile.json)
shopt -u nullglob
if [ "${#profileFiles[@]}" -eq 0 ]; then
  echo "ok: case c — no checked-in docs/setup/profiles/*.install-profile.json yet (vacuous pass by design; cases a/b prove the validator itself is real)"
else
  for f in "${profileFiles[@]}"; do
    set +e
    outC=$(lint_profile "$f"); rcC=$?
    set -e
    [ "$rcC" -eq 0 ] || fail "case c: checked-in profile $f should lint clean against the real v2 validator (got rc=$rcC): $outC"
  done
  echo "ok: case c — every checked-in docs/setup/profiles/*.install-profile.json lints clean (${#profileFiles[@]} file(s))"
fi

bridgeOffAbsent="$work/bridge-off-absent.install-profile.json"
cat > "$bridgeOffAbsent" <<'JSON'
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
  "bridge": { "enabled": false }
}
JSON
set +e
outD=$(lint_profile "$bridgeOffAbsent"); rcD=$?
set -e
[ "$rcD" -eq 0 ] || fail "case d: bridge.enabled:false with no envPath/etc should lint clean (got rc=$rcD): $outD"
echo "ok: case d — bridge.enabled:false with its dependent fields absent lints clean (honest validation)"

bridgeOffWrongType="$work/bridge-off-wrong-type.install-profile.json"
cat > "$bridgeOffWrongType" <<'JSON'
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
  "bridge": { "enabled": false, "envPath": 12345 }
}
JSON
set +e
outE=$(lint_profile "$bridgeOffWrongType"); rcE=$?
set -e
[ "$rcE" -eq 2 ] || fail "case e: bridge.enabled:false with a wrong-typed envPath present should still be refused (got rc=$rcE): $outE"
grepq "$outE" -i "envPath" \
  || fail "case e: error should name 'envPath' (got: $outE)"
echo "ok: case e — bridge.enabled:false does not exempt a present-but-wrong-typed field (rc=2)"

bridgeOnMissing="$work/bridge-on-missing.install-profile.json"
cat > "$bridgeOnMissing" <<'JSON'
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
  "bridge": { "enabled": true }
}
JSON
set +e
outF=$(lint_profile "$bridgeOnMissing"); rcF=$?
set -e
[ "$rcF" -eq 2 ] || fail "case f (RED control): bridge.enabled:true with no envPath must still be refused (got rc=$rcF): $outF"
grepq "$outF" -i "envPath" \
  || fail "case f: error should name 'envPath' (got: $outF)"
echo "ok: case f — RED control: bridge.enabled:true still requires envPath (rc=2, unchanged behavior)"

lanesBadMeaningful="$work/lanes-bad-meaningful.install-profile.json"
cat > "$lanesBadMeaningful" <<'JSON'
{
  "schemaVersion": 2,
  "profile": "starter",
  "devOverlay": false,
  "scope": "project",
  "vault": { "mode": "none", "path": "" },
  "handover": { "mode": "inline", "path": "" },
  "pluginSet": "lean",
  "lanes": [],
  "lanesMeaningful": false,
  "alwaysOn": false
}
JSON
set +e
outG=$(lint_profile "$lanesBadMeaningful"); rcG=$?
set -e
[ "$rcG" -eq 2 ] || fail "case g: lanesMeaningful:false should be refused (got rc=$rcG): $outG"
grepq "$outG" -F '"lanes": [] with "lanesMeaningful": true' \
  || fail "case g: error should name the accepted spelling verbatim (got: $outG)"
grepq "$outG" -F -- "--lanes none" \
  || fail "case g: error should note '--lanes none' is a CLI flag, not a profile value (got: $outG)"
echo "ok: case g — lanesMeaningful refusal names the accepted spelling verbatim and disambiguates the CLI flag"

lanesLegacyEmpty="$work/lanes-legacy-empty.install-profile.json"
cat > "$lanesLegacyEmpty" <<'JSON'
{
  "schemaVersion": 2,
  "profile": "starter",
  "devOverlay": false,
  "scope": "project",
  "vault": { "mode": "none", "path": "" },
  "handover": { "mode": "inline", "path": "" },
  "pluginSet": "lean",
  "lanes": [],
  "alwaysOn": false
}
JSON
set +e
outH=$(lint_profile "$lanesLegacyEmpty"); rcH=$?
set -e
[ "$rcH" -eq 2 ] || fail "case h: legacy lanes:[] without lanesMeaningful should be refused (got rc=$rcH): $outH"
grepq "$outH" -F '"lanes": [] with "lanesMeaningful": true' \
  || fail "case h: error should name the accepted spelling verbatim (got: $outH)"
echo "ok: case h — legacy lanes:[] refusal names the accepted spelling verbatim"

set +e
outI=$(run_install --scope project); rcI=$?
set -e
[ "$rcI" -eq 0 ] || fail "case i: --scope project should dry-run clean (got rc=$rcI): $outI"
grepq "$outI" -F 'scope=project' \
  || fail "case i: plan should reflect scope=project (got: $outI)"
echo "ok: case i — --scope project loads the shipped adopter-project profile non-interactively (rc=0)"

set +e
outJ=$(run_install --scope user --from-profile "$(winpath "$repo_root/docs/setup/profiles/adopter-project.install-profile.json")"); rcJ=$?
set -e
[ "$rcJ" -eq 0 ] || fail "case j: --scope user --from-profile <project profile> should dry-run clean (got rc=$rcJ): $outJ"
grepq "$outJ" -F 'scope=user' \
  || fail "case j: --scope should override the loaded profile's own scope to user (got: $outJ)"
echo "ok: case j — --scope overrides a --from-profile profile's own scope"

echo "PASS"
