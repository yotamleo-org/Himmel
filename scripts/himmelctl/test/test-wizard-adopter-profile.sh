#!/usr/bin/env bash
# test-wizard-adopter-profile.sh: hermetic tests for the adopter-user install profile: lane subset selection/probe and the machine-hardening checklist.

set -euo pipefail

repo_root=$(git rev-parse --show-toplevel)
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
wizard="$repo_root/scripts/himmelctl/bin.js"
nodehint() {
  case "$1" in
    *[!A-Za-z0-9_@%+=:,./-]*) printf "node '%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")" ;;
    *) printf 'node %s' "$1" ;;
  esac
}
[ -f "$wizard" ] || { echo "FAIL: $wizard not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }

node_bin=$(command -v node)

export HIMMELCTL_BASH=bash

# shellcheck source=lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/hermetic-path.sh"

work=$(mktemp -d)
cleanup() { rm -rf "$work"; }
trap cleanup EXIT
export HOME="$work" HIMMEL_LANE_POLICY_PATH="$work/no-lane-policy.json"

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
  local _d="$1" _url="$2" _top="${3:-}"
  cat > "$_d/git" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "remote" ] && [ "\$2" = "get-url" ] && [ "\$3" = "origin" ]; then
  printf '%s\n' "$_url"
  exit 0
fi
if [ "\$1" = "rev-parse" ] && [ "\$2" = "--show-toplevel" ]; then
  if [ -n "$_top" ]; then printf '%s\n' "$_top"; exit 0; fi
  exit 1
fi
exit 0
STUB
  chmod +x "$_d/git"
}

make_fixture() {
  local _d="$1" _mode="${2:-}"
  mkdir -p "$_d/scripts/lanes" "$_d/scripts/machine-setup"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$_d/scripts/adopt.sh"
  chmod +x "$_d/scripts/adopt.sh"
  cat > "$_d/scripts/machine-setup/full-plugin-enable.json" <<'PLUGINS'
{ "plugins": [ { "spec": "demo-plugin@demo-market", "marketplaceAdd": "demo-org/demo-market" } ] }
PLUGINS
  if [ "$_mode" != "--no-registry" ]; then
    cp "$repo_root/scripts/lanes/lanes.json" "$_d/scripts/lanes/lanes.json"
  fi
}

LANE_TOOLS=(ollama copilot codex hermes)

plant_cli() {
  local _dir="$1" _name="$2"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$_dir/$_name"
  chmod +x "$_dir/$_name"
}

run_install() {
  local _stub="$1" _home="$2" _fixture="$3"; shift 3
  local _p
  _p=$(build_path "$_stub" bash jq python3 npm -- "${LANE_TOOLS[@]}")
  make_git_stub "$_stub" "https://github.com/someone/other-repo.git"
  PATH="$_p" HOME="$_home" USERPROFILE="$(winpath "$_home")" HIMMELCTL_CACHE_DIR="$(winpath "$_home.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$_home.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
    HIMMELCTL_REPO_ROOT="$(winpath "$_fixture")" \
    "$node_bin" "$wizard" install --dry-run "$@" </dev/null 2>&1
}

capture() {
  set +e
  out=$(run_install "$@")
  rc=$?
  set -e
}

epilogue() { printf '%s' "$1" | sed -n '/delegation lanes/,$p'; }

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

CODEX_INSTALL_HINT='npm install -g @openai/codex'
CODEX_SETUP_STEP='install-himmel-codex.sh'
CODEX_ANY_HINT_RE='winget install OpenAI[.]Codex|npm install -g @openai/codex'

sA="$work/a"; mkdir -p "$sA"; hA="$work/a-home"; mkdir -p "$hA"
fA="$work/a-fix"; make_fixture "$fA"
capture "$sA" "$hA" "$fA" --with-codex
[ "$rc" -eq 0 ] || fail "caseA: dry-run should succeed (got rc=$rc): $out"
grepq "$out" '"lanesMeaningful": true' \
  || fail "caseA: newly-built profiles must mark lane selections as meaningful: $out"
ep=$(epilogue "$out")
grepq "$ep" -E '!! +codex +MISSING' \
  || fail "caseA: codex should probe MISSING on a scrubbed PATH: $ep"
grepq "$ep" 'still manual' \
  || fail "caseA: summary should carry a 'still manual' section: $ep"
grepq "$ep" 'lane codex' \
  || fail "caseA: codex should appear in the manual section: $ep"
grepq "$ep" -iE 'winget install OpenAI.Codex|npm install -g @openai/codex' \
  || fail "caseA: the manual entry must carry an install command: $ep"
grepq "$ep" '+ lane codex' \
  && fail "caseA: an ABSENT lane must not appear under 'installed': $ep"
echo "ok: caseA absent lanes -> MISSING + manual entry carrying the install command"

sB="$work/b"; mkdir -p "$sB"; hB="$work/b-home"; mkdir -p "$hB"
fB="$work/b-fix"; make_fixture "$fB"
plant_cli "$sB" codex
capture "$sB" "$hB" "$fB" --with-codex
[ "$rc" -eq 0 ] || fail "caseB: dry-run should succeed (got rc=$rc): $out"
ep=$(epilogue "$out")
grepq "$ep" -E '~ +codex +binary present' \
  || fail "caseB: a planted codex should probe available: $ep"
grepq "$ep" -- '- lane codex — binary already present' \
  || fail "caseB: a present lane belongs under 'skipped' as already available: $ep"
grepq "$ep" 'nothing to install' \
  || fail "caseB: a present lane should say nothing to install (idempotent): $ep"
grepq "$ep" '+ lane codex' \
  && fail "caseB: a present lane must NOT be claimed as installed work: $ep"
grepq "$ep" 'cannot confirm setup' \
  || fail "caseB: a present lane's unverified setup must stay visible: $ep"
grepq "$ep" 'auth lives in ~/.codex/auth.json' \
  || fail "caseB: the retained setup step should name the auth step: $ep"
grepq "$ep" -E "$CODEX_ANY_HINT_RE" \
  && fail "caseB: a present lane must not be sent back to the package manager: $ep"
echo "ok: caseB present lane -> binary present + setup step retained, never re-installed"

sC="$work/c"; mkdir -p "$sC"; hC="$work/c-home"; mkdir -p "$hC"
fC="$work/c-fix"; make_fixture "$fC"
capture "$sC" "$hC" "$fC"
ep=$(epilogue "$out")
grepq "$ep" 'opt in with --with-codex' \
  || fail "caseC: a default run should show codex as opt-in: $ep"
grepq "$ep" 'opt in with --with-hermes' \
  || fail "caseC: a default run should show hermes as opt-in: $ep"
grepq "$ep" 'cross-model CR floor — NOT satisfied' \
  || fail "caseC: a default run (no codex/hermes opt-in) should disclose the Claude-only CR floor: $ep"
grepq "$ep" 'cross-model CR floor — satisfied' \
  && fail "caseC: a default run must NOT claim the cross-model floor is satisfied: $ep"
sC2="$work/c2"; mkdir -p "$sC2"; hC2="$work/c2-home"; mkdir -p "$hC2"
capture "$sC2" "$hC2" "$fC" --with-codex
[ "$rc" -eq 0 ] || fail "caseC: --with-codex should succeed (got rc=$rc): $out"
ep=$(epilogue "$out")
grepq "$ep" -E '(!!|ok) +codex' \
  || fail "caseC: --with-codex should SELECT codex (probed, not 'not selected'): $ep"
grepq "$ep" 'opt in with --with-hermes' \
  || fail "caseC: --with-codex must not also select hermes: $ep"
grepq "$ep" 'cross-model CR floor — NOT satisfied yet: codex opted in but not available' \
  || fail "caseC: --with-codex with codex ABSENT should disclose 'not satisfied yet', not a bare satisfied claim: $ep"
grepq "$ep" 'cross-model CR floor — satisfied' \
  && fail "caseC: --with-codex with codex ABSENT must not claim the floor satisfied: $ep"

sC3="$work/c3"; mkdir -p "$sC3"; hC3="$work/c3-home"; mkdir -p "$hC3"
plant_cli "$sC3" codex
capture "$sC3" "$hC3" "$fC" --with-codex
[ "$rc" -eq 0 ] || fail "caseC: --with-codex + a present codex binary should succeed (got rc=$rc): $out"
ep=$(epilogue "$out")
grepq "$ep" 'cross-model CR floor — satisfied (codex opted in and present)' \
  || fail "caseC: --with-codex + a present codex binary should disclose the satisfied cross-model CR floor: $ep"
grepq "$ep" 'cross-model CR floor — NOT satisfied' \
  && fail "caseC: --with-codex + a present codex binary must not claim the Claude-only floor still applies: $ep"

sC4="$work/c4"; mkdir -p "$sC4"; hC4="$work/c4-home"; mkdir -p "$hC4"
vC4="$work/c4-venv"; mkdir -p "$vC4/venv/bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$vC4/venv/bin/python"; chmod +x "$vC4/venv/bin/python"
pC4=$(build_path "$sC4" bash jq python3 npm -- "${LANE_TOOLS[@]}")
make_git_stub "$sC4" "https://github.com/someone/other-repo.git"
set +e
out=$(PATH="$pC4" HOME="$hC4" USERPROFILE="$(winpath "$hC4")" HIMMELCTL_CACHE_DIR="$(winpath "$hC4.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hC4.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      HERMES_HOME="$(winpath "$vC4")" \
      HIMMELCTL_REPO_ROOT="$(winpath "$fC")" \
      "$node_bin" "$wizard" install --dry-run --with-codex --with-hermes </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseC: --with-codex --with-hermes + only hermes present should succeed (got rc=$rc): $out"
ep=$(epilogue "$out")
grepq "$ep" 'cross-model CR floor — satisfied (hermes opted in and present)' \
  || fail "caseC: with codex ABSENT and hermes PRESENT (both opted in), the floor must be satisfied via hermes, not report unsatisfied because codex (checked first) is absent: $ep"
grepq "$ep" 'cross-model CR floor — NOT satisfied' \
  && fail "caseC: must not report unsatisfied when hermes (the second opted-in lane) is present: $ep"
echo "ok: caseC opt-in lanes appear only under their own flag; CR-floor disclosure reflects the RESULTING selection (opted-in-but-absent vs opted-in-and-present vs a later opted-in lane satisfying it)"

fD_rc2="$work/d-rc2-fixture"; make_fixture "$fD_rc2"
expect_rc2() {
  local _label="$1"; shift
  set +e
  local _o
  _o=$(cd "$fD_rc2" && HIMMELCTL_INTERACTIVE=0 \
    HIMMELCTL_CACHE_DIR="$(winpath "$work/caseD-expect-rc2.himmelctl-cache")" \
    HIMMEL_LUNA_CONFIG_PATH="$(winpath "$work/caseD-expect-rc2.himmelctl-cache/luna-config.json")" \
    HIMMELCTL_REPO_ROOT="$(winpath "$fD_rc2")" \
    "$node_bin" "$wizard" install --dry-run "$@" </dev/null 2>&1)
  local _rc=$?
  set -e
  [ "$_rc" -eq 2 ] || fail "caseD/$_label: expected rc=2, got $_rc: $_o"
}
expect_rc2 bogus-lane --lanes bogus
expect_rc2 optin-via-lanes --lanes codex
expect_rc2 empty-lanes --lanes ,
expect_rc2 profile-conflict --from-profile "$work/nope.json" --with-codex
expect_rc2 profile-conflict-lanes --from-profile "$work/nope.json" --lanes none

for preset in luna operator; do
  jq --arg preset "$preset" '.profile = $preset' "$repo_root/docs/setup/profiles/adopter-project.install-profile.json" > "$work/$preset.json"
  capture "$sA" "$hA" "$fA" --from-profile "$(winpath "$work/$preset.json")" --without-search
  [[ "$rc" = 2 && "$out" == *'--without-search conflicts'* ]] || fail "$preset option conflict: $out"
  jq '.qmd = false' "$work/$preset.json" > "$work/$preset-disabled.json"
  capture "$sA" "$hA" "$fA" --from-profile "$(winpath "$work/$preset-disabled.json")"
  [[ "$rc" = 2 && "$out" == *'invalid profile '*qmd* ]] || fail "$preset profile conflict: $out"
done
bad_home="$work/invalid-cache-home"
mkdir -p "$bad_home" "$bad_home.himmelctl-cache"
printf '{\n' > "$bad_home.himmelctl-cache/install-profile.json"
capture "$sA" "$bad_home" "$fA" --scope project
[[ "$rc" = 2 && "$out" == *"invalid profile "*install-profile.json* && "$out" != *SyntaxError* ]] || fail "bad prior search record: $out"
echo "ok: required search and malformed prior choices produce installer diagnostics"

for _dormant_pair in 'ollama:OLLAMA_LOCAL_LANE_OK' 'copilot:COPILOT_CLI_LANE_OK'; do
  _dl="${_dormant_pair%%:*}"; _de="${_dormant_pair##*:}"
  expect_rc2 "dormant-$_dl" --lanes "$_dl"
  set +e
  dormant_out=$(cd "$fD_rc2" && HIMMELCTL_INTERACTIVE=0 \
    HIMMELCTL_CACHE_DIR="$(winpath "$work/caseD-dormant-$_dl.himmelctl-cache")" \
    HIMMEL_LUNA_CONFIG_PATH="$(winpath "$work/caseD-dormant-$_dl.himmelctl-cache/luna-config.json")" \
    HIMMELCTL_REPO_ROOT="$(winpath "$fD_rc2")" \
    "$node_bin" "$wizard" install --dry-run --lanes "$_dl" </dev/null 2>&1)
  set -e
  grepq "$dormant_out" "dormant in v1" \
    || fail "caseD: --lanes $_dl should be refused with dormant wording, not a bare unknown-lane message: $dormant_out"
  grepq "$dormant_out" "$_de=1" \
    || fail "caseD: --lanes $_dl's refusal should name its lanes.json opt-in env ($_de): $dormant_out"
done
sDnone="$work/d-none"; mkdir -p "$sDnone"; hDnone="$work/d-none-home"; mkdir -p "$hDnone"
fDnone="$work/d-none-fix"; make_fixture "$fDnone"
capture "$sDnone" "$hDnone" "$fDnone" --lanes none
[ "$rc" -eq 0 ] || fail "caseD: --lanes none should be accepted (got rc=$rc): $out"

set +e
conflict_out=$(cd "$fD_rc2" && HIMMELCTL_INTERACTIVE=0 \
  HIMMELCTL_CACHE_DIR="$(winpath "$work/caseD-conflict.himmelctl-cache")" \
  HIMMEL_LUNA_CONFIG_PATH="$(winpath "$work/caseD-conflict.himmelctl-cache/luna-config.json")" \
  HIMMELCTL_REPO_ROOT="$(winpath "$fD_rc2")" \
  "$node_bin" "$wizard" install --dry-run \
  --from-profile "$work/definitely-not-here.json" --lanes none </dev/null 2>&1)
conflict_rc=$?
set -e
[ "$conflict_rc" -eq 2 ] \
  || fail "caseD: missing profile + --lanes should exit 2 (got $conflict_rc): $conflict_out"
grepq "$conflict_out" 'cannot be combined with --from-profile' \
  || fail "caseD: should report the flag CONFLICT, not a load error: $conflict_out"
grepq "$conflict_out" -iE 'ENOENT|no such file|not valid JSON|invalid profile' \
  && fail "caseD: the profile must not even be OPENED when the flags conflict: $conflict_out"
echo "ok: caseD bad/opt-in/empty --lanes and --from-profile conflicts all exit 2 with the conflict message"

sDscopeC="$work/d-scope-codex"; mkdir -p "$sDscopeC"; hDscopeC="$work/d-scope-codex-home"; mkdir -p "$hDscopeC"
fDscopeC="$work/d-scope-codex-fix"; make_fixture "$fDscopeC"
capture "$sDscopeC" "$hDscopeC" "$fDscopeC" --scope project --with-codex
[ "$rc" -eq 0 ] || fail "caseD: --scope project --with-codex with no terminal should install, not be refused (got rc=$rc): $out"
grepq "$out" 'cannot be combined' && fail "caseD: --scope + --with-codex must not report a flag conflict: $out"
grepq "$out" -F '"codex"' || fail "caseD: --scope project --with-codex should select the codex lane in the derived answers: $out"
grepq "$out" 'lane codex' || fail "caseD: --scope project --with-codex should carry the codex lane into the summary: $out"

sDscopeN="$work/d-scope-none"; mkdir -p "$sDscopeN"; hDscopeN="$work/d-scope-none-home"; mkdir -p "$hDscopeN"
fDscopeN="$work/d-scope-none-fix"; make_fixture "$fDscopeN"
capture "$sDscopeN" "$hDscopeN" "$fDscopeN" --scope project --lanes none
[ "$rc" -eq 0 ] || fail "caseD: --scope project --lanes none should install (got rc=$rc): $out"

sDscope="$work/d-scope"; mkdir -p "$sDscope"; hDscope="$work/d-scope-home"; mkdir -p "$hDscope"
fDscope="$work/d-scope-fix"; make_fixture "$fDscope"
capture "$sDscope" "$hDscope" "$fDscope" --scope project
[ "$rc" -eq 0 ] || fail "caseD: --scope project alone (no lane flags) should still install (got rc=$rc): $out"
grepq "$out" -F '"codex"' && fail "caseD: bare --scope project must not select codex: $out"
echo "ok: caseD --scope accepts --with-codex/--lanes none (lane added to the shipped profile, no flag conflict); --from-profile still refuses them; bare --scope selects no lane"

sD2="$work/d2"; mkdir -p "$sD2"; hD2="$work/d2-home"; mkdir -p "$hD2"
fD2="$work/d2-fix"; make_fixture "$fD2"
profD2="$work/d2-legacy-profile.json"
cat > "$profD2" <<'JSON'
{
  "role": "adopter",
  "tier": "standard",
  "scope": "project",
  "vault": { "mode": "none", "path": "" },
  "handover": { "mode": "inline", "path": "" },
  "pluginSet": "lean",
  "lanes": [],
  "alwaysOn": false
}
JSON
pD2=$(build_path "$sD2" bash jq python3 npm -- "${LANE_TOOLS[@]}")
make_git_stub "$sD2" "https://github.com/someone/other-repo.git"
set +e
out=$(PATH="$pD2" HOME="$hD2" USERPROFILE="$(winpath "$hD2")" HIMMELCTL_CACHE_DIR="$(winpath "$hD2.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hD2.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fD2")" \
      "$node_bin" "$wizard" install --from-profile "$(winpath "$profD2")" \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 2 ] || fail "caseD2: legacy lanes:[] profile must exit 2 (got rc=$rc): $out"
grepq "$out" 'legacy profile has lanes:\[\]' \
  || fail "caseD2: refusal must identify the legacy empty placeholder: $out"
grepq "$out" 'reconfirm lane selection' \
  || fail "caseD2: refusal must tell the operator how to recover: $out"
echo "ok: caseD2 legacy lanes:[] profile fails loud and requires lane-selection reconfirmation"

sD3="$work/d3"; mkdir -p "$sD3"; hD3="$work/d3-home"; mkdir -p "$hD3"
fD3="$work/d3-fix"; make_fixture "$fD3"
pD3=$(build_path "$sD3" bash jq python3 npm -- "${LANE_TOOLS[@]}")
make_git_stub "$sD3" "https://github.com/someone/other-repo.git"

run_d3() {
  PATH="$pD3" HOME="$hD3" USERPROFILE="$(winpath "$hD3")" \
    HIMMELCTL_CACHE_DIR="$(winpath "$hD3.himmelctl-cache")" \
    HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hD3.himmelctl-cache/luna-config.json")" \
    HIMMELCTL_INTERACTIVE=0 HIMMELCTL_REPO_ROOT="$(winpath "$fD3")" \
    "$node_bin" "$wizard" install --from-profile "$(winpath "$1")" --dry-run </dev/null 2>&1
}

profD3="$work/d3-dormant-profile.json"
cat > "$profD3" <<'JSON'
{
  "schemaVersion": 2,
  "profile": "starter",
  "scope": "project",
  "vault": { "mode": "none" },
  "handover": { "mode": "inline" },
  "pluginSet": "lean",
  "lanes": ["codex", "copilot", "hermes", "ollama"],
  "lanesMeaningful": true,
  "alwaysOn": false,
  "devOverlay": false
}
JSON
set +e
out=$(run_d3 "$profD3"); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "case D3a: a profile naming the pre-2352 default lanes must still LOAD (got rc=$rc): $out"
grepq "$out" -F "profile names lane 'ollama', which is dormant in v1" \
  || fail "case D3a: the drop of a dormant lane must be announced, not silent: $out"
grepq "$out" -F 'OLLAMA_LOCAL_LANE_OK=1' \
  || fail "case D3a: the note must name the registry opt-in env, not imply a --with-ollama flag: $out"
grepq "$out" -F "profile names lane 'copilot', which is dormant in v1" \
  || fail "case D3a: copilot must be announced too, not just the first dormant lane: $out"
grepq "$out" -F 'COPILOT_CLI_LANE_OK=1' \
  || fail "case D3a: copilot's note must name its own opt-in env: $out"
grepq "$out" -E 'derived: .*adopt\.sh' \
  || fail "case D3a: the core install must still be derived — dropping a dormant lane is not a refusal: $out"

profD3b="$work/d3-bogus-profile.json"
cat > "$profD3b" <<'JSON'
{
  "schemaVersion": 2,
  "profile": "starter",
  "scope": "project",
  "vault": { "mode": "none" },
  "handover": { "mode": "inline" },
  "pluginSet": "lean",
  "lanes": ["codex", "not-a-real-lane"],
  "lanesMeaningful": true,
  "alwaysOn": false,
  "devOverlay": false
}
JSON
set +e
outB=$(run_d3 "$profD3b"); rcB=$?
set -e
[ "$rcB" -ne 0 ] || fail "case D3b: an unknown lane id must STILL fail loud, not be swallowed by the dormant carve-out (got rc=0): $outB"
grepq "$outB" -F 'contains unknown lane "not-a-real-lane"' \
  || fail "case D3b: the refusal must name the offending id: $outB"
grepq "$outB" -F "dormant in v1" \
  && fail "case D3b: an unknown id must not be described as dormant: $outB"
echo "ok: case D3 — a pre-2352 profile naming ollama/copilot still loads (dropped with a note naming its opt-in env); a genuinely unknown lane still fails loud"

profD3c="$work/d3c-all-dormant-v2.json"
cat > "$profD3c" <<'JSON'
{
  "schemaVersion": 2,
  "profile": "starter",
  "scope": "project",
  "vault": { "mode": "none" },
  "handover": { "mode": "inline" },
  "pluginSet": "lean",
  "lanes": ["ollama", "copilot"],
  "alwaysOn": false,
  "devOverlay": false
}
JSON
set +e
outC=$(run_d3 "$profD3c"); rcC=$?
set -e
[ "$rcC" -eq 0 ] || fail "case D3c: an all-dormant v2 lanes list (no lanesMeaningful) must still LOAD, not be re-bricked by the lanes:[] gate below the dormant carve-out (got rc=$rcC): $outC"
grepq "$outC" -F "profile names lane 'ollama', which is dormant in v1" \
  || fail "case D3c: the drop must still be announced: $outC"

profD3d="$work/d3d-all-dormant-legacy.json"
cat > "$profD3d" <<'JSON'
{
  "role": "adopter",
  "scope": "project",
  "vault": { "mode": "none" },
  "handover": { "mode": "inline" },
  "pluginSet": "lean",
  "lanes": ["ollama", "copilot"],
  "alwaysOn": false,
  "devOverlay": false
}
JSON
set +e
outD=$(run_d3 "$profD3d"); rcD=$?
set -e
[ "$rcD" -eq 0 ] || fail "case D3d: an all-dormant legacy adopter lanes list must still LOAD (got rc=$rcD): $outD"
grepq "$outD" -F "profile names lane 'ollama', which is dormant in v1" \
  || fail "case D3d: the drop must still be announced: $outD"
echo "ok: case D3c/D3d — an all-dormant lanes list (no lanesMeaningful) still loads on both v2 and legacy profiles"

sE="$work/e"; mkdir -p "$sE"; hE="$work/e-home"; mkdir -p "$hE"
fE="$work/e-fix"; make_fixture "$fE"
sentinel="$work/POWERCFG-WAS-EXECUTED"
cat > "$sE/powercfg" <<STUB
#!/usr/bin/env bash
printf 'executed\n' > "$sentinel"
exit 0
STUB
chmod +x "$sE/powercfg"
profE="$work/e-profile.json"
cat > "$profE" <<'JSON'
{
  "role": "adopter",
  "tier": "standard",
  "scope": "project",
  "vault": { "mode": "none", "path": "" },
  "handover": { "mode": "inline", "path": "" },
  "pluginSet": "lean",
  "lanes": [],
  "lanesMeaningful": true,
  "alwaysOn": true
}
JSON
pE=$(build_path "$sE" bash jq python3 npm -- "${LANE_TOOLS[@]}")
make_git_stub "$sE" "https://github.com/someone/other-repo.git"
set +e
out=$(PATH="$pE" HOME="$hE" USERPROFILE="$(winpath "$hE")" HIMMELCTL_CACHE_DIR="$(winpath "$hE.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hE.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fE")" \
      "$node_bin" "$wizard" install --from-profile "$(winpath "$profE")" \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseE: profile install should succeed (got rc=$rc): $out"
grepq "$out" 'himmelctl runs NO OS hardening steps' \
  || fail "caseE: alwaysOn=true must state honestly that himmelctl runs no OS hardening steps: $out"
grepq "$out" 'No OS-level machine-hardening checklist is published for' \
  || fail "caseE: alwaysOn=true must state that no OS hardening checklist is published: $out"
grepq "$out" 'docs/setup/new-machine.md#4c-scheduler-backend[[:space:]]*$' \
  || fail "caseE: alwaysOn=true must link the scheduler backend setup section: $out"
grepq "$out" 'docs/cadences.md' \
  || fail "caseE: alwaysOn=true must link docs/cadences.md: $out"
grepq "$out" 'docs/handover/afk-mode.md' \
  || fail "caseE: alwaysOn=true must link docs/handover/afk-mode.md: $out"
grepq "$out" 'docs/setup/new-machine.md#86-telegram-bridge-onboarding' \
  || fail "caseE: alwaysOn=true must link the Telegram bridge onboarding section: $out"
grepq "$out" 'CHECKLIST ONLY' \
  && fail "caseE: alwaysOn=true must not promise a nonexistent CHECKLIST ONLY block: $out"
grepq "$out" 'run the checklist printed above' \
  && fail "caseE: summary must not tell the user to run a nonexistent checklist: $out"
[ -f "$sentinel" ] \
  && fail "caseE: HARDENING WAS EXECUTED — powercfg stub ran (sentinel $sentinel exists)"
grepq "$out" 'powercfg' \
  && fail "caseE: the host's output must not carry Windows-only powercfg commands: $out"
echo "ok: caseE alwaysOn=true promises no nonexistent checklist, runs no powercfg, and links real unattended-run docs"

sF="$work/f"; mkdir -p "$sF"; hF="$work/f-home"; mkdir -p "$hF"
fF="$work/f-fix"; make_fixture "$fF"
capture "$sF" "$hF" "$fF"
grepq "$out" 'always-on hardening: skipped' \
  || fail "caseF: alwaysOn=false should print the skipped line: $out"
grepq "$out" 'no OS hardening checklist' \
  || fail "caseF: alwaysOn=false should state that no OS hardening checklist is published: $out"
grepq "$out" 'docs/setup/new-machine.md#4c-scheduler-backend)' \
  || fail "caseF: alwaysOn=false should link the scheduler backend setup section: $out"
grepq "$out" 'to print the checklist' \
  && fail "caseF: alwaysOn=false must not promise a nonexistent checklist on re-run: $out"
grepq "$out" 'powercfg' \
  && fail "caseF: alwaysOn=false must not leak powercfg: $out"
grepq "$out" 'Phase 6 hardening steps' \
  && fail "caseF: the pointer must be user-facing copy, not the internal 'Phase 6 hardening steps' label: $out"
for f in "$wizard" "$repo_root/scripts/himmelctl/lib/adopter-profile.js"; do
  grep -q 'Phase 6 hardening steps' "$f" && fail "caseF: the internal 'Phase 6 hardening steps' label is still in $f"
done
grep -q 'print the unattended-run hardening checklist' "$wizard" \
  && fail "caseF: bin.js ALWAYS_ON_HELP must not promise a nonexistent hardening checklist"
not_asked=$("$node_bin" -e 'console.log(require(process.argv[1]).hardeningNotAskedLines().join("\n"))' "$(winpath "$repo_root/scripts/himmelctl/lib/adopter-profile.js")")
grepq "$not_asked" 'to print the checklist' \
  && fail "caseF: hardeningNotAskedLines must not promise a nonexistent checklist: $not_asked"
grepq "$not_asked" 'docs/setup/new-machine.md#4c-scheduler-backend,' \
  || fail "caseF: hardeningNotAskedLines must link the scheduler backend setup section: $not_asked"
grep -q 'Phase-6 steps: power profile' "$repo_root/docs/setup/new-machine.md" \
  && fail "caseF: docs/setup/new-machine.md must not promise the nonexistent Phase-6 power-profile checklist"
grep -q 'chooses the machine-hardening checklist' "$repo_root/docs/setup/new-machine.md" \
  && fail "caseF: docs/setup/new-machine.md must not say Always-on chooses a machine-hardening checklist"
grep -qF "yes: 'print the unattended-run setup note and doc links (himmelctl runs no OS hardening steps; see docs/setup/new-machine.md#4c-scheduler-backend and docs/handover/afk-mode.md)'," "$wizard" \
  || fail "caseF: bin.js ALWAYS_ON_HELP for yes is not the intended text"
grep -qF "no: 'skip the unattended-run note and print a one-line pointer instead'," "$wizard" \
  || fail "caseF: bin.js ALWAYS_ON_HELP for no is not the intended text"
grep -qF 'preset.alwaysOn, ALWAYS_ON_HELP)' "$wizard" \
  || fail "caseF: bin.js no longer passes ALWAYS_ON_HELP to the question"
page="$repo_root/docs/setup/new-machine.md"
grep -qF -- '**Always-on** prints the unattended-run setup note with doc links' "$page" || fail "caseF: docs/setup/new-machine.md lost the Always-on bullet"
para=$(sed -n '/^- \*\*No OS hardening checklist is run or published\.\*\*/,/^$/p' "$page")
for text in '([§4c](#4c-scheduler-backend))' '(../cadences.md)' '(../handover/afk-mode.md)' '(#86-telegram-bridge-onboarding)'; do
  grep -qF -- "$text" <<<"$para" || fail "caseF: the unattended-run paragraph lost: $text"
done
for text in '### 4c. Scheduler backend' '## 8.6. Telegram bridge onboarding'; do
  grep -qxF -- "$text" "$page" || fail "caseF: docs/setup/new-machine.md lost the heading: $text"
done
[ -f "$repo_root/docs/cadences.md" ] && [ -f "$repo_root/docs/handover/afk-mode.md" ] || fail "caseF: a linked page is missing"
echo "ok: caseF alwaysOn=false, not-asked, bin.js help, and new-machine.md promise no nonexistent checklist"

sG="$work/g"; mkdir -p "$sG"; hG="$work/g-home"; mkdir -p "$hG"
fG="$work/g-fix"; make_fixture "$fG"
mkdir -p "$fG/scripts/install"
cp "$repo_root/scripts/install/manifest.json" "$fG/scripts/install/manifest.json"
cp "$repo_root/scripts/install/deps.json" "$fG/scripts/install/deps.json"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fG/scripts/setup.sh"
chmod +x "$fG/scripts/setup.sh"
pG=$(build_path "$sG" bash jq python3 npm -- "${LANE_TOOLS[@]}")
set +e
out=$(PATH="$pG" HOME="$hG" USERPROFILE="$(winpath "$hG")" HIMMELCTL_CACHE_DIR="$(winpath "$hG.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hG.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fG")" \
      "$node_bin" "$wizard" install --dry-run --contribute 2>&1 <<INPUT
starter
project
none
inline
lean
none
no
INPUT
); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseG: --contribute dry-run should succeed (got rc=$rc): $out"
grepq "$out" '"devOverlay": true' \
  || fail "caseG: --contribute should record devOverlay=true (got: $out)"
grepq "$out" 'contributor dev profile' \
  || fail "caseG: --contribute should print its own dev-overlay report (got: $out)"
grepq "$out" 'delegation lanes' \
  || fail "caseG: --contribute must ALSO print the universal adopter lane report, not instead-of it (got: $out)"
grepq "$out" 'install summary' \
  || fail "caseG: --contribute must ALSO print the universal install summary (got: $out)"
echo "ok: caseG --contribute -> the dev-overlay report AND the universal epilogue both print"

sH="$work/h"; mkdir -p "$sH"; hH="$work/h-home"; mkdir -p "$hH"
fH="$work/h-fix"; make_fixture "$fH"
capture "$sH" "$hH" "$fH"; out1="$out"
ep1=$(epilogue "$out1")
sH2="$work/h2"; mkdir -p "$sH2"; hH2="$work/h2-home"; mkdir -p "$hH2"
capture "$sH2" "$hH2" "$fH"; out2="$out"
ep2=$(epilogue "$out2")
[ "$ep1" = "$ep2" ] || fail "caseH: repeated runs should be byte-identical
first:  <$ep1>
second: <$ep2>"
echo "ok: caseH repeated runs produce a byte-identical epilogue (idempotent)"

sI="$work/i"; mkdir -p "$sI"; hI="$work/i-home"; mkdir -p "$hI"
fI="$work/i-fix"; make_fixture "$fI" --no-registry
capture "$sI" "$hI" "$fI" --with-codex
[ "$rc" -eq 0 ] || fail "caseI: a missing registry must not crash the run (got rc=$rc): $out"
ep=$(epilogue "$out")
grepq "$ep" -E '\?\? +codex +UNKNOWN' \
  || fail "caseI: a missing lane registry should degrade to UNKNOWN: $ep"
grepq "$ep" -E '(ok|~) +codex' \
  && fail "caseI: a missing registry must NEVER report a lane as available: $ep"
echo "ok: caseI unreadable lane registry -> UNKNOWN, never a false available"

sJ="$work/j"; mkdir -p "$sJ"; hJ="$work/j-home"; mkdir -p "$hJ"
fJ="$work/j-fix"; make_fixture "$fJ"
capture "$sJ" "$hJ" "$fJ"
[ "$rc" -eq 0 ] || fail "caseJ: dry-run should succeed (got rc=$rc): $out"
grepq "$out" -E '^installed:$' \
  && fail "caseJ: --dry-run must NOT print the 'installed:' heading: $out"
grepq "$out" 'would install' \
  || fail "caseJ: --dry-run should print a 'would install' heading: $out"
grepq "$out" 'NOTHING below was executed' \
  || fail "caseJ: --dry-run heading should say nothing was executed: $out"

# shellcheck disable=SC2016
"$node_bin" -e '
const a = require(process.argv[1]);
const ans = { role:"adopter", scope:"project", vault:{mode:"default-template",path:"/v"},
              handover:{mode:"external",path:"/h"}, pluginSet:"full", lanes:[], alwaysOn:false };
const dry = a.buildSummary(ans, [], { derived:"x", dryRun:true });
const app = a.buildSummary(ans, [], { derived:"x", dryRun:false });
if (dry.installed.length !== 0) { console.error("dry-run populated `installed`"); process.exit(1); }
if (dry.planned.length === 0)   { console.error("dry-run left `planned` empty"); process.exit(1); }
if (app.planned.length !== 0)   { console.error("applied run populated `planned`"); process.exit(1); }
if (app.installed.length === 0) { console.error("applied run left `installed` empty"); process.exit(1); }
if (dry.planned.length !== app.installed.length) { console.error("bucket contents diverge"); process.exit(1); }
' "$(winpath "$repo_root/scripts/himmelctl/lib/adopter-profile.js")" \
  || fail "caseJ: buildSummary model is not dry-run honest"

sJ2="$work/j2"; mkdir -p "$sJ2"; hJ2="$work/j2-home"; mkdir -p "$hJ2"
fJ2="$work/j2-fix"; make_fixture "$fJ2"
profJ="$work/j-profile.json"
cat > "$profJ" <<'JSON'
{
  "role": "adopter",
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
pJ=$(build_path "$sJ2" bash jq python3 npm -- "${LANE_TOOLS[@]}")
make_git_stub "$sJ2" "https://github.com/someone/other-repo.git"
set +e
out=$(PATH="$pJ" HOME="$hJ2" USERPROFILE="$(winpath "$hJ2")" HIMMELCTL_CACHE_DIR="$(winpath "$hJ2.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hJ2.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fJ2")" \
      "$node_bin" "$wizard" install --from-profile "$(winpath "$profJ")" \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseJ: applied run should succeed (got rc=$rc): $out"
grepq "$out" -E '^installed:$' \
  || fail "caseJ: an APPLIED run should print the 'installed:' heading: $out"
grepq "$out" 'would install' \
  && fail "caseJ: an APPLIED run must not print a 'would install' heading: $out"
echo "ok: caseJ --dry-run never claims 'installed'; the applied run still does"

kfix="$work/k-fix"; make_fixture "$kfix"
hermes_probe() {
  local _label="$1" _stub="$2" _home="$3" _py="$4"
  local _p _h="$work/$_label-home"
  mkdir -p "$_h"
  _p=$(build_path "$_stub" bash jq python3 npm -- "${LANE_TOOLS[@]}")
  make_git_stub "$_stub" "https://github.com/someone/other-repo.git"
  set +e
  PATH="$_p" HOME="$_h" USERPROFILE="$(winpath "$_h")" HIMMELCTL_CACHE_DIR="$(winpath "$_h.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$_h.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
    HERMES_HOME="$_home" HERMES_PY="$_py" \
    HIMMELCTL_REPO_ROOT="$(winpath "$kfix")" \
    "$node_bin" "$wizard" install --dry-run --lanes none --with-hermes </dev/null 2>&1
  set -e
}

sK1="$work/k1"; mkdir -p "$sK1"; emptyK="$work/k-empty"; mkdir -p "$emptyK"
plant_cli "$sK1" hermes
out=$(hermes_probe k1 "$sK1" "$(winpath "$emptyK")" "")
grepq "$out" -E '!! +hermes +MISSING' \
  || fail "caseK1: an unrelated hermes on PATH must NOT read as installed: $(epilogue "$out")"

sK2="$work/k2"; mkdir -p "$sK2"
vK="$work/k-venv"; mkdir -p "$vK/venv/bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$vK/venv/bin/python"; chmod +x "$vK/venv/bin/python"
out=$(hermes_probe k2 "$sK2" "$(winpath "$vK")" "")
grepq "$out" -E '~ +hermes +binary present' \
  || fail "caseK2: a venv under HERMES_HOME must read as installed: $(epilogue "$out")"

sK3="$work/k3"; mkdir -p "$sK3"
out=$(hermes_probe k3 "$sK3" "$(winpath "$emptyK")" "$(winpath "$vK/venv/bin/python")")
grepq "$out" -E '~ +hermes +binary present' \
  || fail "caseK3: an explicit HERMES_PY must read as installed: $(epilogue "$out")"
echo "ok: caseK hermes honors HERMES_PY + venv layouts and rejects a bare PATH hit"

sL="$work/l"; mkdir -p "$sL"; hL="$work/l-home"; mkdir -p "$hL"
fL="$work/l-fix"; make_fixture "$fL"
profL="$work/l-profile.json"
cat > "$profL" <<'JSON'
{
  "role": "adopter",
  "tier": "standard",
  "scope": "project",
  "vault": { "mode": "none", "path": "" },
  "handover": { "mode": "inline", "path": "" },
  "pluginSet": "full",
  "lanes": [],
  "lanesMeaningful": true,
  "alwaysOn": false
}
JSON
pL=$(build_path "$sL" bash jq python3 npm -- "${LANE_TOOLS[@]}" claude)
make_git_stub "$sL" "https://github.com/someone/other-repo.git"
set +e
out=$(PATH="$pL" HOME="$hL" USERPROFILE="$(winpath "$hL")" HIMMELCTL_CACHE_DIR="$(winpath "$hL.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hL.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fL")" \
      "$node_bin" "$wizard" install --from-profile "$(winpath "$profL")" \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] \
  || fail "caseL: a legacy pluginSet=full profile has no plugin step left to fail — should exit 0 (got rc=$rc): $out"
grepq "$out" 'full plugin set enabled' \
  && fail "caseL: must NOT claim the full plugin set was enabled — the step no longer runs: $out"
grepq "$out" 'plugin command(s) FAILED' \
  && fail "caseL: must NOT report a plugin-command failure — no plugin command was ever invoked: $out"
grepq "$out" 'was retired' \
  || fail "caseL: the summary should say pluginSet=full was retired: $out"
echo "ok: caseL a legacy pluginSet=full profile -> retired, never reported as enabled or failed"

sL2="$work/l2"; mkdir -p "$sL2"; hL2="$work/l2-home"; mkdir -p "$hL2"
pL2=$(build_path "$sL2" bash jq python3 npm -- "${LANE_TOOLS[@]}" claude)
make_git_stub "$sL2" "https://github.com/someone/other-repo.git"
set +e
out=$(PATH="$pL2" HOME="$hL2" USERPROFILE="$(winpath "$hL2")" HIMMELCTL_CACHE_DIR="$(winpath "$hL2.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hL2.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fL")" \
      "$node_bin" "$wizard" install --dry-run --from-profile "$(winpath "$profL")" \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseL2: dry-run should succeed (got rc=$rc): $out"
grepq "$out" 'full plugin set enabled' \
  && fail "caseL2: --dry-run must not claim the retired enable step ran: $out"
grepq "$out" 'would be enabled' \
  && fail "caseL2: --dry-run must not preview a retired enable step as planned work: $out"
grepq "$out" 'was retired' \
  || fail "caseL2: --dry-run should also say pluginSet=full was retired: $out"
echo "ok: caseL2 --dry-run also reports pluginSet=full as retired, never planned or done"

sM="$work/m"; mkdir -p "$sM"; hM="$work/m-home"; mkdir -p "$hM"
fM="$work/m-fix"; make_fixture "$fM"
cat > "$fM/scripts/lanes/lanes.local.json" <<'OVERLAY'
{ "lanes": [ { "id": "codex-exec", "probe": { "kind": "never" } } ] }
OVERLAY
plant_cli "$sM" codex
capture "$sM" "$hM" "$fM" --with-codex
[ "$rc" -eq 0 ] || fail "caseM: dry-run should succeed (got rc=$rc): $out"
ep=$(epilogue "$out")
grepq "$ep" -E '~ +codex +binary present' \
  && fail "caseM: an overlay-DISABLED lane must NOT read as available: $ep"
grepq "$ep" -E '\-\- +codex +DISABLED' \
  || fail "caseM: an overlay-disabled lane should read DISABLED: $ep"
grepq "$ep" 'config set lanes.codex-exec on' \
  || fail "caseM: the fix for a disabled lane is a config flip, and must be named: $ep"
grepq "$ep" -F "$(nodehint "$(winpath "$wizard")") config set lanes.codex-exec on" \
  || fail "caseM: the re-enable command must name the ABSOLUTE bin.js: $ep"
grepq "$ep" -F 'node scripts/himmelctl/bin.js' \
  && fail "caseM: no clone-relative himmelctl command may be printed: $ep"
grepq "$ep" -E "$CODEX_ANY_HINT_RE" \
  && fail "caseM: a DISABLED-but-installed lane must not be sent back to the package manager: $ep"
fM2="$work/m2-fix"; make_fixture "$fM2"
sM2="$work/m2"; mkdir -p "$sM2"; hM2="$work/m2-home"; mkdir -p "$hM2"
plant_cli "$sM2" codex
capture "$sM2" "$hM2" "$fM2" --with-codex
grepq "$(epilogue "$out")" -E '~ +codex +binary present' \
  || fail "caseM: without the overlay the same stub must read available: $(epilogue "$out")"
echo "ok: caseM overlay-disabled lane reads DISABLED, not ready, and not reinstallable"

for _shape in truncated wrongshape; do
  sN="$work/n-$_shape"; mkdir -p "$sN"; hN="$work/n-$_shape-home"; mkdir -p "$hN"
  fN="$work/n-$_shape-fix"; make_fixture "$fN"
  case "$_shape" in
    truncated)  printf '{"lanes":[{"id":"codex-exec",\n' > "$fN/scripts/lanes/lanes.local.json" ;;
    wrongshape) printf '{"lanes":{}}\n'                    > "$fN/scripts/lanes/lanes.local.json" ;;
  esac
  plant_cli "$sN" codex
  capture "$sN" "$hN" "$fN" --with-codex
  [ "$rc" -eq 0 ] || fail "caseN/$_shape: a corrupt overlay must not crash the run (got rc=$rc): $out"
  ep=$(epilogue "$out")
  grepq "$ep" -E '\?\? +codex +UNKNOWN' \
    || fail "caseN/$_shape: a corrupt overlay should make lanes read UNKNOWN: $ep"
  grepq "$ep" 'lanes.local.json' \
    || fail "caseN/$_shape: the diagnostic must NAME the offending file: $ep"
  grepq "$ep" -E '(ok|~) +codex' \
    && fail "caseN/$_shape: a corrupt overlay must not still report the lane usable: $ep"
done
echo "ok: caseN corrupt lanes.local.json -> UNKNOWN, file named, fails closed like the resolver"

sO="$work/o"; mkdir -p "$sO"; hO="$work/o-home"; mkdir -p "$hO"
fO="$work/o-fix"; make_fixture "$fO"
mkdir -p "$fO/scripts/install"
cat > "$fO/scripts/install/manifest.json" <<'MANIFEST'
{ "schemaVersion": 2, "harness": {}, "items": [
  { "id": "codex-cli", "kind": "dep", "scopes": ["user"], "profiles": ["core","all"],
    "deps": [], "probe": { "type": "dep", "cmd": "codex" } } ] }
MANIFEST
plant_cli "$sO" codex
capture "$sO" "$hO" "$fO" --lanes none --with-codex
[ "$rc" -eq 0 ] || fail "caseO: dry-run should succeed (got rc=$rc): $out"
ep=$(epilogue "$out")
grepq "$ep" -E 'ok +codex +ready' \
  || fail "caseO: a lane whose richer probe passes should read ready: $ep"
grepq "$ep" 'cannot confirm setup' \
  && fail "caseO: a verified-ready lane must not also claim unverified setup: $ep"
echo "ok: caseO richer readiness probe -> 'ready', no redundant verify item"

pM_fix() { make_fixture "$1"; printf '%s\n' "$2" > "$1/scripts/lanes/lanes.local.json"; }
ALWAYS_OVERLAY='{ "lanes": [ { "id": "codex-exec", "probe": { "kind": "always" } } ] }'

sP1="$work/p1"; mkdir -p "$sP1"; hP1="$work/p1-home"; mkdir -p "$hP1"
fP1="$work/p1-fix"; pM_fix "$fP1" "$ALWAYS_OVERLAY"
capture "$sP1" "$hP1" "$fP1" --with-codex
[ "$rc" -eq 0 ] || fail "caseP1: dry-run should succeed (got rc=$rc): $out"
ep=$(epilogue "$out")
grepq "$ep" -E '(ok|~) +codex' \
  && fail "caseP1: an always-overlay must NOT make an uninstalled lane read present: $ep"
grepq "$ep" -E 'XX +codex +MISCONFIGURED' \
  || fail "caseP1: forced-on-but-absent should read MISCONFIGURED: $ep"
grepq "$ep" -F "$CODEX_INSTALL_HINT" \
  || fail "caseP1: the install command must survive a bogus override: $ep"
grepq "$ep" -F "$(nodehint "$(winpath "$wizard")") config set lanes.codex-exec off" \
  || fail "caseP1: the clear-override command must name the ABSOLUTE bin.js: $ep"
grepq "$ep" -F 'node scripts/himmelctl/bin.js' \
  && fail "caseP1: no clone-relative himmelctl command may be printed: $ep"

sP2="$work/p2"; mkdir -p "$sP2"; hP2="$work/p2-home"; mkdir -p "$hP2"
fP2="$work/p2-fix"; pM_fix "$fP2" "$ALWAYS_OVERLAY"
plant_cli "$sP2" codex
capture "$sP2" "$hP2" "$fP2" --with-codex
ep=$(epilogue "$out")
grepq "$ep" -E '~ +codex +binary present' \
  || fail "caseP2: an always-overlay over a real binary should still read present: $ep"
grepq "$ep" 'codex found on PATH' \
  || fail "caseP2: the detail must cite physical presence, not the override: $ep"
grepq "$ep" 'kind=always' \
  && fail "caseP2: the override must never be the stated reason a lane is present: $ep"
echo "ok: caseP always-overlay cannot fake a binary; real presence still reported honestly"

fQ="$work/q-fix"; make_fixture "$fQ"
# shellcheck disable=SC2016
"$node_bin" -e '
const a = require(process.argv[1]);
const repoRoot = process.argv[2];
const ans = { role:"adopter", scope:"project", vault:{mode:"none",path:""},
              handover:{mode:"inline",path:""}, pluginSet:"lean",
              lanes:a.ALL_LANE_IDS, alwaysOn:true };
const render = (plat) => {
  const rows = a.probeSelection(a.ALL_LANE_IDS, { repoRoot, platform: plat, env: {} });
  return [].concat(
    rows.map((r) => [r.id, r.state, r.detail, r.hint, r.note].join(" | ")),
    a.summaryLines(a.buildSummary(ans, rows, { derived: "x", dryRun: true })),
    a.hardeningChecklistLines(plat)
  ).join("\n");
};
const WINDOWS_ONLY = [/%LOCALAPPDATA%/, /venv.Scripts/, /powershell/i, /winget/, /powercfg/];
for (const plat of ["linux", "darwin"]) {
  const text = render(plat);
  for (const re of WINDOWS_ONLY) {
    if (re.test(text)) { console.error(plat + " leaks Windows-only guidance " + re + "\n" + text); process.exit(1); }
  }
  for (const want of [/install-himmel-codex\.sh/, /install-himmel-profile\.sh/, /hermes-runbook\.md/]) {
    if (!want.test(text)) { console.error(plat + " is missing POSIX guidance " + want + "\n" + text); process.exit(1); }
  }
}
' "$(winpath "$repo_root/scripts/himmelctl/lib/adopter-profile.js")" "$(winpath "$fQ")" \
  || fail "caseQ: lane guidance is not platform-correct"
echo "ok: caseQ POSIX platforms get POSIX guidance and no Windows-only text"

rVault_profile() {
  printf '{\n  "role": "adopter",\n  "tier": "standard",\n  "scope": "project",\n  "vault": { "mode": "default-template", "path": "%s" },\n  "handover": { "mode": "inline", "path": "" },\n  "pluginSet": "lean",\n  "lanes": [],\n  "lanesMeaningful": true,\n  "alwaysOn": false\n}\n' "$1"
}
sR="$work/r"; mkdir -p "$sR"; hR="$work/r-home"; mkdir -p "$hR"
fR="$work/r-fix"; make_fixture "$fR"
pR=$(build_path "$sR" bash jq python3 npm -- "${LANE_TOOLS[@]}")
make_git_stub "$sR" "https://github.com/someone/other-repo.git"
adopt_ran="$work/R-ADOPT-RAN"
cat > "$fR/scripts/adopt.sh" <<STUB
#!/usr/bin/env bash
printf 'ran\n' > "$adopt_ran"
printf '%s\n' "\$*" >> "$adopt_ran.argv"
exit 0
STUB
chmod +x "$fR/scripts/adopt.sh"

occR="$work/r-occupied"; mkdir -p "$occR"; printf 'unrelated\n' > "$occR/README.md"
profR="$work/r-profile.json"; rVault_profile "$(winpath "$occR")" > "$profR"
set +e
out=$(PATH="$pR" HOME="$hR" USERPROFILE="$(winpath "$hR")" HIMMELCTL_CACHE_DIR="$(winpath "$hR.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hR.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fR")" \
      "$node_bin" "$wizard" install --from-profile "$(winpath "$profR")" \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "caseR1: an occupied UNSTAMPED vault destination must exit nonzero: $out"
grepq "$out" 'refusing to adopt' \
  || fail "caseR1: the refusal should say so plainly: $out"
grepq "$out" 'no luna-second-brain stamp' \
  || fail "caseR1: the refusal should name the missing stamp: $out"
[ -f "$adopt_ran" ] \
  && fail "caseR1: adopt.sh must NOT run when the destination is refused: $out"
grepq "$out" 'scaffolded' \
  && fail "caseR1: a refused run must never claim scaffolding: $out"

printf '{ "template": "luna-second-brain" }\n' > "$occR/.vault-template.json"
set +e
out=$(PATH="$pR" HOME="$hR" USERPROFILE="$(winpath "$hR")" HIMMELCTL_CACHE_DIR="$(winpath "$hR.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hR.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fR")" \
      "$node_bin" "$wizard" install --from-profile "$(winpath "$profR")" \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseR2: a STAMPED existing vault should succeed (got rc=$rc): $out"
[ -f "$adopt_ran" ] || fail "caseR2: adopt.sh should have run for a stamped vault: $out"
grepq "$out" 'scaffolded' \
  && fail "caseR2: nothing was copied, so nothing may claim it was scaffolded: $out"
grepq "$out" 'no scaffolding ran' \
  || fail "caseR2: the summary should say the existing vault was reused: $out"
rm -f "$adopt_ran"
for _mode in flag interactive; do
  set +e
  if [ "$_mode" = flag ]; then
    out=$(PATH="$pR" HOME="$hR" USERPROFILE="$(winpath "$hR")" HIMMELCTL_CACHE_DIR="$(winpath "$hR.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hR.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
          HIMMELCTL_REPO_ROOT="$(winpath "$fR")" \
          "$node_bin" "$wizard" install --dry-run --from-profile "$(winpath "$profR")" \
          </dev/null 2>&1)
  else
    out=$(printf 'starter\nproject\ndefault-template\n%s\ninline\nlean\nnone\nno\n' "$(winpath "$occR")" \
      | PATH="$pR" HOME="$hR" USERPROFILE="$(winpath "$hR")" HIMMELCTL_INTERACTIVE=1 \
        HIMMELCTL_CACHE_DIR="$(winpath "$work/r3-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$work/r3-cache")-luna-config.json" \
        HIMMELCTL_REPO_ROOT="$(winpath "$fR")" \
        "$node_bin" "$wizard" install --dry-run 2>&1)
  fi
  rc=$?
  set -e
  [ "$rc" -eq 0 ] || fail "caseR3/$_mode: dry-run should succeed (got rc=$rc): $out"
  grepq "$out" 'would scaffold' \
    && fail "caseR3/$_mode: a preview must not claim a scaffold adopt.sh would skip: $out"
  grepq "$out" 'no scaffolding ran' \
    || fail "caseR3/$_mode: the preview should say the stamped vault is reused: $out"
  [ -f "$adopt_ran" ] \
    || fail "caseR3/$_mode: --dry-run should invoke adopt.sh --dry-run: $out"
  grepq "$(cat "$adopt_ran.argv")" -- '--dry-run' \
    || fail "caseR3/$_mode: adopt.sh should have been called with --dry-run (argv: $(cat "$adopt_ran.argv"))"
  rm -f "$adopt_ran" "$adopt_ran.argv"
done
echo "ok: caseR occupied vault destination -> unstamped refused, stamped reused (applied AND both previews)"

cwdHS="$work/hs-cwd"; mkdir -p "$cwdHS"
set +e
out=$(cd "$cwdHS" && PATH="$pR" HOME="$hR" USERPROFILE="$(winpath "$hR")" HIMMELCTL_CACHE_DIR="$(winpath "$hR.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hR.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fR")" \
      "$node_bin" "$wizard" install --from-profile "$(winpath "$profR")" \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseHS: the install with a stub adopt.sh should succeed (got rc=$rc): $out"
[ -f "$adopt_ran" ] || fail "caseHS: the stub adopt.sh should have run: $out"
grepq "$out" 'session end hook NOT set up' \
  || fail "caseHS: adopt.sh wired nothing, so the install summary must say the hook is NOT set up: $out"
grepq "$out" 'session end hook wired' \
  && fail "caseHS: adopt.sh wired nothing, so the install summary must not say wired: $out"
rm -f "$adopt_ran" "$adopt_ran.argv"
echo "ok: caseHS a real himmelctl install reads the hook from disk: a stub adopt.sh that wires nothing -> NOT set up"

# shellcheck disable=SC2016
"$node_bin" -e '
const a = require(process.argv[1]);
const ans = { role:"adopter", scope:"project", vault:{mode:"default-template",path:"/v"},
              handover:{mode:"external",path:"/h"}, pluginSet:"full", lanes:[], alwaysOn:false };
const planned = a.buildSummary(ans, [], { derived:"X", dryRun:true }).planned.join("\n");
for (const past of [/ scaffolded /, / upgraded in place/, /-> \/h \(HANDOVER_DIR\)/, / via X/]) {
  if (past.test(planned)) { console.error("dry-run planned bucket uses past tense " + past + "\n" + planned); process.exit(1); }
}
// pluginSet=full used to contribute a 4th conditional-tense row
// ("full plugin set (would be enabled)"). That branch is retired now (it
// lands in `skipped`, not `planned`, regardless of dryRun), so only the top
// summary line + vault + handover stay conditional here: 3, not 4.
const n = planned.split("\n").filter((l) => /would/.test(l)).length;
if (n !== 3) { console.error("expected all 3 planned rows conditional, got " + n + "\n" + planned); process.exit(1); }
const done = a.buildSummary(ans, [], { derived:"X", dryRun:false, pluginFailures:[], pluginTotal:2 }).installed.join("\n");
if (/would/.test(done)) { console.error("applied bucket leaked conditional tense\n" + done); process.exit(1); }
' "$(winpath "$repo_root/scripts/himmelctl/lib/adopter-profile.js")" \
  || fail "caseS: summary tense is not consistent with the bucket"
echo "ok: caseS planned bucket is conditional throughout; applied bucket is not"

for _probe in 'null' '{}' '{"kind":""}' '{"kind":"future-thing"}'; do
  sT="$work/t-$(printf '%s' "$_probe" | tr -cd '[:lower:]')"; mkdir -p "$sT"
  hT="$sT-home"; mkdir -p "$hT"
  fT="$sT-fix"; make_fixture "$fT"
  printf '{ "lanes": [ { "id": "codex-exec", "probe": %s } ] }\n' "$_probe" \
    > "$fT/scripts/lanes/lanes.local.json"
  plant_cli "$sT" codex
  capture "$sT" "$hT" "$fT" --with-codex
  [ "$rc" -eq 0 ] || fail "caseT[$_probe]: run should succeed (got rc=$rc): $out"
  ep=$(epilogue "$out")
  grepq "$ep" -E '(ok|~) +codex' \
    && fail "caseT[$_probe]: a degenerate overlay probe must NOT read present: $ep"
  grepq "$ep" 'lanes.local.json' \
    || fail "caseT[$_probe]: the reason should name the overlay: $ep"
done

# shellcheck disable=SC2016
HOME="$work" "$node_bin" -e '
(async () => {
  const { pathToFileURL } = require("url");
  const m = await import(pathToFileURL(process.argv.splice(1, 1)[0]).href);
  const base = { lanes: [ { id: "ollama-local", probe: { kind: "path", cli: "ollama" } } ] };
  const ctx = { env: {}, pathHas: () => true, installed: {} };  // pretend the binary IS there
  // Sanity: with no overlay the lane DOES resolve, so an exclusion below can
  // only come from the degenerate overlay probe.
  if (!m.resolveLanes(base, ctx).map((l) => l.id).includes("ollama-local")) {
    console.error("baseline: lane should resolve with no overlay"); process.exit(1);
  }
  for (const probe of [null, undefined, {}, { kind: "" }, { kind: "future-thing" }]) {
    const merged = m.mergeLocalOverlay(base, { lanes: [ { id: "ollama-local", probe } ] });
    if (m.resolveLanes(merged, ctx).map((l) => l.id).includes("ollama-local")) {
      console.error("resolver INCLUDED a degenerate-probe lane: " + JSON.stringify(probe));
      process.exit(1);
    }
  }
})().catch((e) => { console.error(e && e.message ? e.message : e); process.exit(1); });
' "$(winpath "$repo_root/scripts/lanes/resolve.mjs")" \
  || fail "caseT: resolveLanes no longer excludes degenerate-probe lanes — the premise moved"
echo "ok: caseT degenerate overlay probes fail closed, consistent with resolveLanes"

sU1="$work/u1"; mkdir -p "$sU1"; hU1="$work/u1-home"; mkdir -p "$hU1"
fU1="$work/u1-fix"; make_fixture "$fU1"
printf '{ "lanes": [ { "id": "codex-exec", "probe": { "kind": "never" } } ] }\n' \
  > "$fU1/scripts/lanes/lanes.local.json"
plant_cli "$sU1" codex
capture "$sU1" "$hU1" "$fU1" --with-codex
ep=$(epilogue "$out")
grepq "$ep" 'config set lanes.codex-exec on' \
  || fail "caseU1: the re-enable command must still be present: $ep"
grepq "$ep" -F "$CODEX_SETUP_STEP" \
  || fail "caseU1: a DISABLED lane must keep its setup step: $ep"
remediation_line=$(printf '%s' "$ep" | grep -n 'config set lanes.codex-exec on' | head -1 | cut -d: -f1)
setup_line=$(printf '%s' "$ep" | grep -nF "$CODEX_SETUP_STEP" | tail -1 | cut -d: -f1)
[ "$remediation_line" -lt "$setup_line" ] \
  || fail "caseU1: remediation should come BEFORE the setup step: $ep"

sU2="$work/u2"; mkdir -p "$sU2"; hU2="$work/u2-home"; mkdir -p "$hU2"
fU2="$work/u2-fix"; make_fixture "$fU2"
printf '{ "lanes": [ { "id": "codex-exec", "probe": { "kind": "always" } } ] }\n' \
  > "$fU2/scripts/lanes/lanes.local.json"
capture "$sU2" "$hU2" "$fU2" --with-codex
ep=$(epilogue "$out")
grepq "$ep" -E 'XX +codex +MISCONFIGURED' \
  || fail "caseU2: forced-on-but-absent should read MISCONFIGURED: $ep"
grepq "$ep" -F "$CODEX_INSTALL_HINT" \
  || fail "caseU2: the install command must survive: $ep"
grepq "$ep" -F "$CODEX_SETUP_STEP" \
  || fail "caseU2: a MISCONFIGURED lane must keep its setup step: $ep"
echo "ok: caseU overlay remediation preserves the setup note, ordered after the fix"

sV="$work/v"; mkdir -p "$sV"; hV="$work/v-home"; mkdir -p "$hV"
fV="$work/v-fix"; make_fixture "$fV"
printf '{ "lanes": [ { "id": "codex-exec", "probe": { "kind": "never" } } ] }\n' \
  > "$fV/scripts/lanes/lanes.local.json"
capture "$sV" "$hV" "$fV" --with-codex
[ "$rc" -eq 0 ] || fail "caseV: dry-run should succeed (got rc=$rc): $out"
ep=$(epilogue "$out")
grepq "$ep" -F "$CODEX_INSTALL_HINT" \
  || fail "caseV: the install command must be listed: $ep"
grepq "$ep" 'config set lanes.codex-exec on' \
  || fail "caseV: the overlay re-enable must ALSO be listed: $ep"
grepq "$ep" -F "$(nodehint "$(winpath "$wizard")") config set lanes.codex-exec on" \
  || fail "caseV: the overlay re-enable must name the ABSOLUTE bin.js: $ep"
grepq "$ep" -F 'node scripts/himmelctl/bin.js' \
  && fail "caseV: no clone-relative himmelctl command may be printed: $ep"
grepq "$ep" -F "$CODEX_SETUP_STEP" \
  || fail "caseV: the setup step must survive here too: $ep"
grepq "$ep" 'DISABLED by scripts/lanes/lanes.local.json' \
  || fail "caseV: the row should say the overlay also blocks it: $ep"
i_install=$(printf '%s' "$ep" | grep -nF "$CODEX_INSTALL_HINT" | head -1 | cut -d: -f1)
i_enable=$(printf '%s' "$ep" | grep -n 'config set lanes.codex-exec on' | head -1 | cut -d: -f1)
i_setup=$(printf '%s' "$ep" | grep -nF "$CODEX_SETUP_STEP" | head -1 | cut -d: -f1)
{ [ "$i_install" -lt "$i_enable" ] && [ "$i_enable" -lt "$i_setup" ]; } \
  || fail "caseV: steps must read install -> re-enable -> setup (got $i_install/$i_enable/$i_setup): $ep"
echo "ok: caseV absent+disabled lists install, overlay re-enable, and setup in order"

# shellcheck disable=SC2016
"$node_bin" -e '
const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8");
// evalProbe is one switch over string literals; `default:` is the fail-closed
// arm and carries no label, so the case labels ARE the decidable set.
const fromSource = [...src.matchAll(/case\s+"([a-z]+)":|case\s+.([a-z]+).:/g)]
  .map((m) => m[1] || m[2]).filter(Boolean).sort();
const declared = [...require(process.argv[1]).EVALUABLE_PROBE_KINDS].sort();
if (fromSource.length === 0) {
  console.error("drift test found no case labels in probe.mjs — the parse assumption moved");
  process.exit(1);
}
if (fromSource.join(",") !== declared.join(",")) {
  console.error("EVALUABLE_PROBE_KINDS has drifted from probe.mjs\n  probe.mjs: " +
    fromSource.join(",") + "\n  declared : " + declared.join(","));
  process.exit(1);
}
' "$(winpath "$repo_root/scripts/himmelctl/lib/adopter-profile.js")" \
  "$(winpath "$repo_root/scripts/lanes/probe.mjs")" \
  || fail "caseW: EVALUABLE_PROBE_KINDS no longer matches probe.mjs"
echo "ok: caseW EVALUABLE_PROBE_KINDS matches evalProbe's decidable kinds"

sX="$work/x"; mkdir -p "$sX"; hX="$work/x-home"; mkdir -p "$hX"
fX="$work/x-fix"; make_fixture "$fX"
adopt_ran_x="$work/X-ADOPT-RAN"
cat > "$fX/scripts/adopt.sh" <<STUB
#!/usr/bin/env bash
printf 'ran\n' > "$adopt_ran_x"
exit 0
STUB
chmod +x "$fX/scripts/adopt.sh"
mkdir -p "$fX/scripts/handover"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fX/scripts/handover/set-handover-dir.sh"
chmod +x "$fX/scripts/handover/set-handover-dir.sh"
raceX="$work/x-vault-appears"
profX="$work/x-profile.json"
printf '{\n  "role": "adopter",\n  "tier": "standard",\n  "scope": "project",\n  "vault": { "mode": "default-template", "path": "%s" },\n  "handover": { "mode": "external", "path": "%s" },\n  "pluginSet": "lean",\n  "lanes": [],\n  "lanesMeaningful": true,\n  "alwaysOn": false\n}\n' \
  "$(winpath "$raceX")" "$(winpath "$raceX")" > "$profX"
pX=$(build_path "$sX" bash jq python3 npm -- "${LANE_TOOLS[@]}")
make_git_stub "$sX" "https://github.com/someone/other-repo.git"
set +e
out=$(PATH="$pX" HOME="$hX" USERPROFILE="$(winpath "$hX")" HIMMELCTL_CACHE_DIR="$(winpath "$hX.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hX.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fX")" \
      "$node_bin" "$wizard" install --from-profile "$(winpath "$profX")" \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] \
  || fail "caseX: a destination that appeared mid-window must abort (got rc=$rc): $out"
grepq "$out" 'since the preflight check' \
  || fail "caseX: the abort should say the destination changed after the first check: $out"
[ -f "$adopt_ran_x" ] \
  && fail "caseX: adopt.sh must NOT run once the re-check refuses: $out"
grepq "$out" 'scaffolded' \
  && fail "caseX: a refused run must never claim scaffolding: $out"
echo "ok: caseX the occupied-vault gate is re-evaluated immediately before the spawn"

sY="$work/y"; mkdir -p "$sY"; hY="$work/y-home"; mkdir -p "$hY"
fY="$work/y-fix"; make_fixture "$fY"
printf '{ "lanes": [ { "id": "codex-exec", "probe": { "kind": "never" } } ] }\n' \
  > "$fY/scripts/lanes/lanes.local.json"
altY="$work/y-registry.json"
printf '{ "lanes": [ { "id": "codex-exec", "probe": { "kind": "path", "cli": "codex" } } ] }\n' > "$altY"
plant_cli "$sY" codex
pY=$(build_path "$sY" bash jq python3 npm -- "${LANE_TOOLS[@]}")
make_git_stub "$sY" "https://github.com/someone/other-repo.git"
set +e
out=$(PATH="$pY" HOME="$hY" USERPROFILE="$(winpath "$hY")" HIMMELCTL_CACHE_DIR="$(winpath "$hY.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hY.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      LANES_REGISTRY="$(winpath "$altY")" \
      HIMMELCTL_REPO_ROOT="$(winpath "$fY")" \
      "$node_bin" "$wizard" install --dry-run --with-codex </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseY: dry-run under LANES_REGISTRY should succeed (got rc=$rc): $out"
ep=$(epilogue "$out")
grepq "$ep" -E '~ +codex +binary present' \
  || fail "caseY: under LANES_REGISTRY the overlay must be IGNORED: $ep"
grepq "$ep" 'DISABLED' \
  && fail "caseY: the skipped overlay must not still disable the lane: $ep"
set +e
out=$(PATH="$pY" HOME="$hY" USERPROFILE="$(winpath "$hY")" HIMMELCTL_CACHE_DIR="$(winpath "$hY.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hY.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fY")" \
      "$node_bin" "$wizard" install --dry-run --with-codex </dev/null 2>&1)
set -e
grepq "$(epilogue "$out")" 'DISABLED' \
  || fail "caseY: without the override the overlay must still apply: $(epilogue "$out")"
echo "ok: caseY LANES_REGISTRY replaces the registry and skips the overlay, like the resolver"

profile_scope='codex-exec,hermes-oneshot'
for _combo in none codex hermes both; do
  sZ="$work/z-$_combo"; mkdir -p "$sZ"; hZ="$work/z-$_combo-home"; mkdir -p "$hZ"
  fZ="$work/z-$_combo-fix"; make_fixture "$fZ"
  profZ="$work/z-$_combo-profile.json"
  case "$_combo" in
    none)    _profile_lanes='[]'; _expected='' ;;
    codex)   _profile_lanes='["codex"]'; _expected='codex-exec' ;;
    hermes)  _profile_lanes='["hermes"]'; _expected='hermes-oneshot' ;;
    both)    _profile_lanes='["codex","hermes"]'; _expected='codex-exec,hermes-oneshot' ;;
  esac
  printf '{\n  "role": "adopter",\n  "tier": "standard",\n  "scope": "project",\n  "vault": { "mode": "none", "path": "" },\n  "handover": { "mode": "inline", "path": "" },\n  "pluginSet": "lean",\n  "lanes": %s,\n  "lanesMeaningful": true,\n  "alwaysOn": false\n}\n' \
    "$_profile_lanes" > "$profZ"
  pZ=$(build_path "$sZ" bash jq python3 npm -- "${LANE_TOOLS[@]}")
  make_git_stub "$sZ" "https://github.com/someone/other-repo.git"
  set +e
  out=$(PATH="$pZ" HOME="$hZ" USERPROFILE="$(winpath "$hZ")" HIMMELCTL_CACHE_DIR="$(winpath "$hZ.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hZ.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
        HIMMELCTL_REPO_ROOT="$(winpath "$fZ")" \
        "$node_bin" "$wizard" install --from-profile "$(winpath "$profZ")" \
        </dev/null 2>&1); rc=$?
  set -e
  [ "$rc" -eq 0 ] || fail "caseZ/$_combo: applied install should succeed (got rc=$rc): $out"
  [ -f "$fZ/scripts/lanes/lanes.local.json" ] \
    || fail "caseZ/$_combo: applied install did not write lanes.local.json"
  # shellcheck disable=SC2016
  HOME="$work" "$node_bin" -e '
  (async () => {
    const fs = require("fs");
    const path = require("path");
    const { pathToFileURL } = require("url");
    const root = process.argv[1];
    const expected = process.argv[2] ? process.argv[2].split(",") : [];
    const m = await import(pathToFileURL(process.argv[3]).href);
    const scope = process.argv[4].split(",");
    const base = JSON.parse(fs.readFileSync(path.join(root, "scripts", "lanes", "lanes.json"), "utf8"));
    const local = JSON.parse(fs.readFileSync(path.join(root, "scripts", "lanes", "lanes.local.json"), "utf8"));
    if (JSON.stringify(local.profileAllowlist) !== JSON.stringify(expected)) {
      throw new Error("persisted allowlist mismatch: " + JSON.stringify(local.profileAllowlist) + " != " + JSON.stringify(expected));
    }
    if (JSON.stringify(local.profileAllowlistScope) !== JSON.stringify(scope)) {
      throw new Error("persisted allowlist scope mismatch: " + JSON.stringify(local.profileAllowlistScope) + " != " + JSON.stringify(scope));
    }
    const merged = m.mergeLocalOverlay(base, local);
    const ctx = {
      env: { ZAI_API_KEY: "k", OPENROUTER_API_KEY: "k", CR_PROFILE: "paid" },
      pathHas: () => true,
      installed: { hermes: true },
    };
    const optionalIds = (registry) => m.resolveLanes(registry, ctx)
      .filter((lane) => lane.class !== "claude-tier").map((lane) => lane.id).sort();
    const baseAvailable = optionalIds(base);
    const effective = optionalIds(merged);
    const effectiveInScope = effective.filter((id) => scope.includes(id));
    const want = [...expected].sort();
    if (JSON.stringify(effectiveInScope) !== JSON.stringify(want)) {
      throw new Error("effective wizard-owned inventory mismatch: " + JSON.stringify(effectiveInScope) + " != " + JSON.stringify(want));
    }
    const outsideScope = baseAvailable.filter((id) => !scope.includes(id));
    const missingOutside = outsideScope.filter((id) => !effective.includes(id));
    if (missingOutside.length > 0) {
      throw new Error("out-of-scope registry lanes were suppressed: " + JSON.stringify(missingOutside));
    }
    const suppressed = m.resolveLaneInventory(merged, ctx)
      .filter((row) => row.suppressedByProfile).map((row) => row.lane.id);
    if (suppressed.some((id) => !scope.includes(id))) {
      throw new Error("out-of-scope lane reported suppressed-by-profile: " + JSON.stringify(suppressed));
    }
    if (suppressed.some((id) => expected.includes(id))) {
      throw new Error("allowlisted lane reported suppressed: " + JSON.stringify(suppressed));
    }
  })().catch((e) => { console.error(e && e.message ? e.message : e); process.exit(1); });
  ' "$(winpath "$fZ")" "$_expected" "$(winpath "$repo_root/scripts/lanes/resolve.mjs")" "$profile_scope" \
    || fail "caseZ/$_combo: persisted profile did not produce the expected resolver inventory"
done
echo "ok: caseZ applied profiles constrain only the wizard-owned subset; all other registry lanes stay on base probes"

sAA="$work/aa"; mkdir -p "$sAA"; hAA="$work/aa-home"; mkdir -p "$hAA"
fAA="$work/aa-fix"; make_fixture "$fAA"
mutationAA="$work/aa-core-install-ran"
cat > "$fAA/scripts/adopt.sh" <<STUB
#!/usr/bin/env bash
printf 'ran\n' > "$mutationAA"
exit 0
STUB
chmod +x "$fAA/scripts/adopt.sh"
profAA="$work/aa-profile.json"
cat > "$profAA" <<'JSON'
{
  "role": "adopter",
  "tier": "standard",
  "scope": "project",
  "vault": { "mode": "none", "path": "" },
  "handover": { "mode": "inline", "path": "" },
  "pluginSet": "lean",
  "lanes": ["codex"],
  "alwaysOn": false
}
JSON
pAA=$(build_path "$sAA" bash jq python3 npm -- "${LANE_TOOLS[@]}")
make_git_stub "$sAA" "https://github.com/someone/other-repo.git"
set +e
out=$(PATH="$pAA" HOME="$hAA" USERPROFILE="$(winpath "$hAA")" HIMMELCTL_CACHE_DIR="$(winpath "$hAA.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hAA.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      LANES_REGISTRY="$(winpath "$fAA/scripts/lanes/lanes.json")" \
      HIMMELCTL_REPO_ROOT="$(winpath "$fAA")" \
      "$node_bin" "$wizard" install --from-profile "$(winpath "$profAA")" \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] \
  || fail "caseAA: applied install under LANES_REGISTRY must fail instead of reporting ignored persistence: $out"
grepq "$out" 'LANES_REGISTRY is set' \
  || fail "caseAA: failure must name the active registry override: $out"
grepq "$out" 'ignores lanes.local.json' \
  || fail "caseAA: failure must explain why persistence cannot bind: $out"
grepq "$out" 'lane profile: allowlisted' \
  && fail "caseAA: ignored persistence must never print a success line: $out"
grepq "$out" 'lane profile preflight failed' \
  || fail "caseAA: LANES_REGISTRY must fail in the pre-install validation phase: $out"
[ -f "$mutationAA" ] \
  && fail "caseAA: LANES_REGISTRY preflight must abort before adopt.sh mutates anything"
[ -f "$fAA/scripts/lanes/lanes.local.json" ] \
  && fail "caseAA: refusal should happen before writing an overlay the resolver ignores"
echo "ok: caseAA LANES_REGISTRY aborts in preflight before the core installer or overlay write"

sAB="$work/ab"; mkdir -p "$sAB"; hAB="$work/ab-home"; mkdir -p "$hAB"
fAB="$work/ab-fix"; make_fixture "$fAB"
mkdir -p "$fAB/scripts/handover"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fAB/scripts/handover/set-handover-dir.sh"
chmod +x "$fAB/scripts/handover/set-handover-dir.sh"
handoverAB="$work/ab-handover"
profAB="$work/ab-profile.json"
printf '{\n  "role": "adopter",\n  "tier": "standard",\n  "scope": "user",\n  "vault": { "mode": "none" },\n  "handover": { "mode": "external", "path": "%s" },\n  "pluginSet": "lean",\n  "lanes": [],\n  "lanesMeaningful": true,\n  "alwaysOn": false\n}\n' \
  "$(winpath "$handoverAB")" > "$profAB"
denyAB="$work/deny-lane-overlay-write.js"
cat > "$denyAB" <<'JS'
const fs = require('fs');
const path = require('path');
const realAccessSync = fs.accessSync;
fs.accessSync = function (p, mode) {
  if (path.resolve(String(p)) === path.resolve(process.env.DENY_LANE_OVERLAY_DIR)) {
    const err = new Error('simulated permission denied');
    err.code = 'EACCES';
    throw err;
  }
  return realAccessSync.call(fs, p, mode);
};
require('module').syncBuiltinESMExports();
JS
cacheAB="$hAB.himmelctl-cache"
pAB=$(build_path "$sAB" bash jq python3 npm -- "${LANE_TOOLS[@]}")
make_git_stub "$sAB" "https://github.com/someone/other-repo.git"
set +e
out=$(PATH="$pAB" HOME="$hAB" USERPROFILE="$(winpath "$hAB")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheAB")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheAB/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fAB")" \
      DENY_LANE_OVERLAY_DIR="$(winpath "$fAB/scripts/lanes")" \
      NODE_OPTIONS="--require=$(winpath "$denyAB")" \
      "$node_bin" "$wizard" install --from-profile "$(winpath "$profAB")" \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseAB: an unwritable in-tree lane overlay dir must fall back to the cache dir, not fail: $out"
grepq "$out" 'lane profile: allowlisted' \
  || fail "caseAB: install must still report the lane profile persisted via the cache-dir fallback: $out"
[ -f "$cacheAB/lanes.local.json" ] \
  || fail "caseAB: overlay must land under the himmelctl cache dir when scripts/lanes/ is unwritable"
[ -f "$fAB/scripts/lanes/lanes.local.json" ] \
  && fail "caseAB: overlay must NOT be written into the unwritable in-tree lanes dir"
echo "ok: caseAB unwritable in-tree lane overlay dir falls back to the himmelctl cache dir instead of aborting"

failRenameAB2="$work/ab2-fail-overlay-rename.js"
cat > "$failRenameAB2" <<'JS'
const fs = require('fs');
const path = require('path');
const realRenameSync = fs.renameSync;
fs.renameSync = function (from, to) {
  if (process.env.FAIL_LANE_OVERLAY_RENAME === '1' && path.basename(String(to)) === 'lanes.local.json') {
    const err = new Error('simulated overlay write failure');
    err.code = 'ENOSPC';
    throw err;
  }
  return realRenameSync.call(fs, from, to);
};
require('module').syncBuiltinESMExports();
JS
ab2_run() {
  local n="$1" prior="$2" arc="$3" frn="$4"
  local s="$work/ab2-$n" h="$work/ab2-$n-home" f="$work/ab2-$n-fix"
  mkdir -p "$s" "$h"; make_fixture "$f"
  ab2_marker="$work/ab2-$n-ran"; ab2_overlay="$f/scripts/lanes/lanes.local.json"
  rm -f "$ab2_marker"
  printf '#!/usr/bin/env bash\nprintf ran > "%s"\nexit %s\n' "$ab2_marker" "$arc" > "$f/scripts/adopt.sh"
  chmod +x "$f/scripts/adopt.sh"
  ab2_prior='{"lanes":[],"profileAllowlist":["hermes-oneshot"],"profileAllowlistScope":["codex-exec","hermes-oneshot"]}'
  ab2_prior_file="$work/ab2-$n-prior"; printf '%s\n' "$ab2_prior" > "$ab2_prior_file"
  if [ "$prior" = yes ]; then printf '%s\n' "$ab2_prior" > "$ab2_overlay"; else rm -f "$ab2_overlay"; fi
  local prof="$work/ab2-$n-profile.json"
  printf '{\n  "role": "adopter",\n  "tier": "standard",\n  "scope": "project",\n  "vault": { "mode": "none", "path": "" },\n  "handover": { "mode": "inline", "path": "" },\n  "pluginSet": "lean",\n  "lanes": ["codex"],\n  "lanesMeaningful": true,\n  "alwaysOn": false\n}\n' > "$prof"
  local p; p=$(build_path "$s" bash jq python3 npm -- "${LANE_TOOLS[@]}")
  make_git_stub "$s" "https://github.com/someone/other-repo.git"
  set +e
  ab2_out=$(PATH="$p" HOME="$h" USERPROFILE="$(winpath "$h")" HIMMELCTL_CACHE_DIR="$(winpath "$h.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
        HIMMELCTL_REPO_ROOT="$(winpath "$f")" FAIL_LANE_OVERLAY_RENAME="$frn" \
        NODE_OPTIONS="--require=$(winpath "$failRenameAB2")" \
        "$node_bin" "$wizard" install --from-profile "$(winpath "$prof")" </dev/null 2>&1); ab2_rc=$?
  set -e
}
ab2_run a yes 0 1
[ "$ab2_rc" -ne 0 ] || fail "caseAB2a: a failed overlay write must exit nonzero: $ab2_out"
[ -f "$ab2_marker" ] && fail "caseAB2a: overlay write failure must abort BEFORE adopt.sh mutates the machine"
cmp -s "$ab2_overlay" "$ab2_prior_file" || fail "caseAB2a: prior overlay bytes must be intact"
ab2_run b no 0 1
[ "$ab2_rc" -ne 0 ] || fail "caseAB2b: a failed overlay write must exit nonzero: $ab2_out"
[ -f "$ab2_marker" ] && fail "caseAB2b: overlay write failure must abort BEFORE adopt.sh mutates the machine"
[ -e "$ab2_overlay" ] && fail "caseAB2b: no overlay may be left behind by a failed write"
ab2_run c yes 3 0
[ "$ab2_rc" -ne 0 ] || fail "caseAB2c: a failed core install must exit nonzero: $ab2_out"
[ -f "$ab2_marker" ] || fail "caseAB2c: adopt.sh must have run, else the restore is untested: $ab2_out"
cmp -s "$ab2_overlay" "$ab2_prior_file" || fail "caseAB2c: failed install must restore the prior overlay bytes"
ab2_run d no 3 0
[ "$ab2_rc" -ne 0 ] || fail "caseAB2d: a failed core install must exit nonzero: $ab2_out"
[ -f "$ab2_marker" ] || fail "caseAB2d: adopt.sh must have run, else the removal is untested: $ab2_out"
[ -e "$ab2_overlay" ] && fail "caseAB2d: failed install must remove the overlay it staged"
ab2_run e no 0 0
[ "$ab2_rc" -eq 0 ] || fail "caseAB2e: successful install should exit 0 (rc=$ab2_rc): $ab2_out"
grepq "$ab2_out" 'lane profile: allowlisted codex-exec' || fail "caseAB2e: success must report the allowlist: $ab2_out"
grep -q '"codex-exec"' "$ab2_overlay" || fail "caseAB2e: allowlist must be persisted on success"
echo "ok: caseAB2 lane allowlist is staged before the core install and restored if the install fails"

ab3Preload="$work/ab3-preload.js"
cat > "$ab3Preload" <<'JS'
const fs = require('fs');
const cp = require('child_process');
const realSpawnSync = cp.spawnSync;
const sigs = ['SIGINT', 'SIGTERM', 'SIGHUP'];
const counts = () => sigs.map((s) => process.listenerCount(s)).join(',');
cp.spawnSync = function (cmd, args, opts) {
  const isStep = String(cmd).endsWith('adopt.sh') || String((args || [])[0] || '').endsWith('adopt.sh');
  if (isStep) {
    if (process.env.AB3_COUNTS_FILE) fs.writeFileSync(process.env.AB3_COUNTS_FILE + '.during', counts());
    if (process.env.AB3_THROW_STEP === '1') throw new Error('simulated core-step throw');
  }
  return realSpawnSync.apply(cp, arguments);
};
if (process.env.AB3_SIGNAL_AFTER_STAGE === '1') {
  const realLog = console.log;
  console.log = function (msg) {
    const r = realLog.apply(console, arguments);
    if (String(msg).startsWith('lane profile: allowlisted')) process.kill(process.pid, 'SIGTERM');
    return r;
  };
}
process.on('exit', () => { if (process.env.AB3_COUNTS_FILE) fs.writeFileSync(process.env.AB3_COUNTS_FILE + '.exit', counts()); });
JS
ab3_run() {
  local n="$1" prior="$2" mode="$3"
  local s="$work/ab3-$n" h="$work/ab3-$n-home" f="$work/ab3-$n-fix"
  mkdir -p "$s" "$h"; make_fixture "$f"
  ab3_marker="$work/ab3-$n-ran"; ab3_pidfile="$work/ab3-$n-pid"; ab3_counts="$work/ab3-$n-counts"
  ab3_overlay="$f/scripts/lanes/lanes.local.json"
  rm -f "$ab3_marker" "$ab3_pidfile" "$ab3_counts".*
  case "$mode" in
    signal:*) printf '#!/usr/bin/env bash\necho $$ > "%s"\nprintf ran > "%s"\nexec sleep 20\n' "$ab3_pidfile" "$ab3_marker" > "$f/scripts/adopt.sh" ;;
    sigparent|sigparentwire) printf '#!/usr/bin/env bash\necho $$ > "%s"\nprintf ran > "%s"\nsleep 3\nexit 0\n' "$ab3_pidfile" "$ab3_marker" > "$f/scripts/adopt.sh" ;;
    killed)   printf '#!/usr/bin/env bash\nprintf ran > "%s"\nkill -KILL $$\n' "$ab3_marker" > "$f/scripts/adopt.sh" ;;
    lockwait) printf '#!/usr/bin/env bash\nprintf ran > "%s"\nmkdir "%s.lock"\nprintf %%s %s > "%s.lock/owner"\nexit 3\n' "$ab3_marker" "$ab3_overlay" "$$" "$ab3_overlay" > "$f/scripts/adopt.sh" ;;
    *)        printf '#!/usr/bin/env bash\nprintf ran > "%s"\nexit 0\n' "$ab3_marker" > "$f/scripts/adopt.sh" ;;
  esac
  chmod +x "$f/scripts/adopt.sh"
  ab3_prior='{"lanes":[],"profileAllowlist":["hermes-oneshot"],"profileAllowlistScope":["codex-exec","hermes-oneshot"]}'
  ab3_prior_file="$work/ab3-$n-prior"; printf '%s\n' "$ab3_prior" > "$ab3_prior_file"
  if [ "$prior" = yes ]; then printf '%s\n' "$ab3_prior" > "$ab3_overlay"; else rm -f "$ab3_overlay"; fi
  local prof="$work/ab3-$n-profile.json"
  printf '{\n  "role": "adopter",\n  "tier": "standard",\n  "scope": "project",\n  "vault": { "mode": "none", "path": "" },\n  "handover": { "mode": "inline", "path": "" },\n  "pluginSet": "lean",\n  "lanes": ["codex"],\n  "lanesMeaningful": true,\n  "alwaysOn": false\n}\n' > "$prof"
  case "$mode" in
    step:*|sigparentwire)
      local vault="$work/ab3-$n-vault" st="${mode#step:}"
      ab3_wire_marker="$work/ab3-$n-wire-ran"; rm -f "$ab3_wire_marker"
      mkdir -p "$vault" "$f/scripts/lib" "$f/scripts/himmelctl"
      printf '{"template":"luna-second-brain"}\n' > "$vault/.vault-template.json"
      printf 'require("fs").writeFileSync("%s", "ran");\nprocess.exit(%s);\n' "$(winpath "$ab3_wire_marker")" "$([ "$st" = wire ] && echo 5 || echo 0)" > "$f/scripts/himmelctl/bin.js"
      printf '#!/usr/bin/env bash\nexit 0\n' > "$f/scripts/lib/station-env.sh"
      printf '#!/usr/bin/env bash\nexit 0\n' > "$f/scripts/lib/wire-pretooluse-hooks.sh"
      printf '#!/usr/bin/env bash\nexit %s\n' "$([ "$st" = apply ] && echo 5 || echo 0)" > "$f/scripts/luna-upgrade-all.sh"
      printf '#!/usr/bin/env bash\nexit %s\n' "$([ "$st" = overlay ] && echo 5 || echo 0)" > "$f/scripts/setup.sh"
      chmod +x "$f/scripts/lib/station-env.sh" "$f/scripts/lib/wire-pretooluse-hooks.sh" "$f/scripts/luna-upgrade-all.sh" "$f/scripts/setup.sh"
      printf '{\n  "schemaVersion": 2,\n  "profile": "custom",\n  "tier": "standard",\n  "scope": "project",\n  "vault": { "mode": "existing", "path": "%s" },\n  "handover": { "mode": "inline", "path": "" },\n  "pluginSet": "lean",\n  "lanes": ["codex"],\n  "lanesMeaningful": true,\n  "alwaysOn": false,\n  "devOverlay": true\n}\n' "$vault" > "$prof" ;;
  esac
  local p; p=$(build_path "$s" bash jq python3 npm sleep -- "${LANE_TOOLS[@]}")
  make_git_stub "$s" "https://github.com/someone/other-repo.git"
  local out="$work/ab3-$n-out" throw=0 stagesig=0
  [ "$mode" = throw ] && throw=1
  [ "$mode" = stagesig ] && stagesig=1
  local pid=""
  set +e
  set -m
  PATH="$p" HOME="$h" USERPROFILE="$(winpath "$h")" HIMMELCTL_CACHE_DIR="$(winpath "$h.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
    HIMMELCTL_REPO_ROOT="$(winpath "$f")" AB3_COUNTS_FILE="$ab3_counts" AB3_THROW_STEP="$throw" AB3_SIGNAL_AFTER_STAGE="$stagesig" \
    NODE_OPTIONS="--require=$(winpath "$ab3Preload")" \
    timeout 20 "$node_bin" "$wizard" install --from-profile "$(winpath "$prof")" </dev/null >"$out" 2>&1 &
  pid=$!
  set +m
  case "$mode" in
    signal:*|sigparent|sigparentwire)
      local sig="${mode#signal:}" i=0
      case "$mode" in sigparent*) sig=SIGTERM ;; esac
      while [ ! -s "$ab3_pidfile" ] && [ "$i" -lt 150 ]; do sleep 0.1; i=$((i + 1)); done
      if [ ! -s "$ab3_pidfile" ]; then kill -KILL "$pid" 2>/dev/null; set -e; fail "caseAB3 $n: stub adopt.sh never started: $(cat "$out")"; fi
      case "$mode" in sigparent*) kill "-$sig" "$(pgrep -P "$pid" | head -n 1)" 2>/dev/null ;; *) kill "-$sig" "$pid" 2>/dev/null ;; esac
      case "$mode" in sigparent*) ;; *) kill "-$sig" "$(cat "$ab3_pidfile")" 2>/dev/null ;; esac ;;
  esac
  case "$mode" in
    lockwait)
      local j=0
      while [ ! -d "$ab3_overlay.lock" ] && [ "$j" -lt 150 ]; do sleep 0.1; j=$((j + 1)); done
      [ -d "$ab3_overlay.lock" ] || { kill -KILL "$pid" 2>/dev/null; set -e; fail "caseAB3 $n: stub never took the lock: $(cat "$out")"; }
      sleep 0.5; kill -TERM "$(pgrep -P "$pid" | head -n 1)" 2>/dev/null
      sleep 1; rm -rf "$ab3_overlay.lock" ;;
  esac
  wait "$pid"; ab3_rc=$?
  [ -s "$ab3_pidfile" ] && kill -KILL "$(cat "$ab3_pidfile")" 2>/dev/null
  set -e
  ab3_out=$(cat "$out")
}
for ab3_sig in INT TERM; do
  ab3_run "sig$ab3_sig" yes "signal:SIG$ab3_sig"
  [ -f "$ab3_marker" ] || fail "caseAB3 $ab3_sig: stub core step must have started: $ab3_out"
  cmp -s "$ab3_overlay" "$ab3_prior_file" || fail "caseAB3 $ab3_sig: an interrupted install must restore the prior overlay bytes"
  [ "$ab3_rc" -ne 0 ] || fail "caseAB3 $ab3_sig: an interrupted install must exit nonzero (rc=$ab3_rc)"
  ab3_run "sig${ab3_sig}n" no "signal:SIG$ab3_sig"
  [ -e "$ab3_overlay" ] && fail "caseAB3 $ab3_sig: no prior overlay -> the staged overlay must be removed after an interrupt"
done
ab3_run throw yes throw
[ "$ab3_rc" -ne 0 ] || fail "caseAB3c: a throwing core step must exit nonzero: $ab3_out"
cmp -s "$ab3_overlay" "$ab3_prior_file" || fail "caseAB3c: a throwing install must restore the prior overlay bytes"
ab3_run throwno no throw
[ -e "$ab3_overlay" ] && fail "caseAB3c: no prior overlay -> a throwing install must remove the staged overlay"
ab3_run sigparent yes sigparent
[ "$ab3_rc" -ne 0 ] || fail "caseAB3g: a cancelled install whose child succeeded must still exit nonzero: $ab3_out"
cmp -s "$ab3_overlay" "$ab3_prior_file" || fail "caseAB3g: a cancelled install must restore the prior overlay bytes"
ab3_run sigparentwire yes sigparentwire
[ "$ab3_rc" -ne 0 ] || fail "caseAB3h: a cancelled install must exit nonzero: $ab3_out"
[ -e "$ab3_wire_marker" ] && fail "caseAB3h: the wire step must not start after a cancellation"
cmp -s "$ab3_overlay" "$ab3_prior_file" || fail "caseAB3h: a cancelled install must restore the prior overlay bytes"
ab3_run stagesig yes stagesig
[ "$ab3_rc" -ne 0 ] || fail "caseAB3i: an install cancelled right after staging must exit nonzero: $ab3_out"
[ -f "$ab3_marker" ] && fail "caseAB3i: adopt.sh must not run after a cancellation at staging"
cmp -s "$ab3_overlay" "$ab3_prior_file" || fail "caseAB3i: a signal right after staging must restore the prior overlay bytes"
ab3_run stagesigno no stagesig
[ -e "$ab3_overlay" ] && fail "caseAB3i: no prior overlay -> a signal right after staging must remove the staged overlay"
ab3_run lockwait yes lockwait
[ "$ab3_rc" -ne 0 ] || fail "caseAB3j: a failed install must exit nonzero: $ab3_out"
cmp -s "$ab3_overlay" "$ab3_prior_file" || fail "caseAB3j: a signal during the restore's lock wait must still restore the prior bytes"
ab3_run killed yes killed
[ "$ab3_rc" -ne 0 ] || fail "caseAB3d: a signal-killed core step must exit nonzero: $ab3_out"
cmp -s "$ab3_overlay" "$ab3_prior_file" || fail "caseAB3d: a signal-killed core step must restore the prior bytes"
for ab3_step in wire apply overlay; do
  ab3_run "step$ab3_step" yes "step:$ab3_step"
  [ "$ab3_rc" -eq 5 ] || fail "caseAB3f $ab3_step: the failing step's rc must propagate (rc=$ab3_rc): $ab3_out"
  cmp -s "$ab3_overlay" "$ab3_prior_file" || fail "caseAB3f $ab3_step: a failed $ab3_step step must restore the prior overlay bytes"
  ab3_run "step${ab3_step}n" no "step:$ab3_step"
  [ -e "$ab3_overlay" ] && fail "caseAB3f $ab3_step: no prior overlay -> a failed $ab3_step step must remove the staged overlay"
done
ab3_run ok yes ok
[ "$ab3_rc" -eq 0 ] || fail "caseAB3e: successful install should exit 0 (rc=$ab3_rc): $ab3_out"
grep -q '"codex-exec"' "$ab3_overlay" || fail "caseAB3e: success must keep the NEW allowlist: $(cat "$ab3_overlay")"
ls "$ab3_overlay".restore.* >/dev/null 2>&1 && fail "caseAB3e: a successful install must leave no .restore.* file"
[ "$(cat "$ab3_counts.during")" = "1,1,1" ] || fail "caseAB3e: SIGINT/SIGTERM/SIGHUP must each be held during the step (got $(cat "$ab3_counts.during"))"
[ "$(cat "$ab3_counts.exit")" = "0,0,0" ] || fail "caseAB3e: the signal handlers must be removed after the install (got $(cat "$ab3_counts.exit"))"
echo "ok: caseAB3 an interrupted, throwing or signal-killed install restores the previous lane allowlist; success keeps the new one and drops the handlers"

ab4_dir="$work/ab4"; mkdir -p "$ab4_dir"
ab4_js="$work/ab4-restore.js"
cat > "$ab4_js" <<'JS'
const fs = require('fs');
const path = require('path');
const { spawn } = require('child_process');
const [libPath, writerPath, dir] = process.argv.slice(2);
const fail = (m) => { console.error(m); process.exit(1); };
const lib = require(libPath);
(async () => {
  const writer = await import(require('url').pathToFileURL(writerPath).href);
  const file = path.join(dir, 'lanes.local.json');
  const prior = Buffer.from('{"lanes":[],"prior":true}\n');
  fs.writeFileSync(file, '{"lanes":[],"staged":true}\n');
  if (process.argv[5] === 'child') {
    lib.restoreProfileLaneAllowlist(file, prior, writer);
    return;
  }
  // (a) failing rename: no .restore.* left, error surfaces, lock released
  const realRename = fs.renameSync;
  fs.renameSync = () => { const e = new Error('simulated rename failure'); e.code = 'ENOSPC'; throw e; };
  let threw = false;
  try { lib.restoreProfileLaneAllowlist(file, prior, writer); } catch (e) { threw = e.code === 'ENOSPC'; }
  fs.renameSync = realRename;
  if (!threw) fail('a failing rename must surface its error');
  const left = fs.readdirSync(dir).filter((n) => n.includes('.restore.'));
  if (left.length) fail('restore left a temp behind: ' + left.join(','));
  if (fs.existsSync(file + '.lock')) fail('a failed restore must release the lock');
  // (b) hold the writer's lock; a restore in another process must wait for it
  writer.acquireLock(file);
  const child = spawn(process.execPath, [__filename, libPath, writerPath, dir, 'child'], { stdio: 'inherit' });
  let exited = false;
  child.on('exit', (code) => { exited = true; if (code !== 0) fail('child restore failed rc=' + code); });
  await new Promise((r) => setTimeout(r, 600));
  if (exited) fail('restore ran while the writer held the lock');
  if (fs.readFileSync(file, 'utf8').includes('prior')) fail('restore wrote while the writer held the lock');
  writer.releaseLock(file);
  await new Promise((r) => child.on('exit', r));
  if (!fs.readFileSync(file, 'utf8').includes('prior')) fail('restore must write the prior bytes once the lock is free');
  if (fs.existsSync(file + '.lock')) fail('restore must release the lock it took');
  if (fs.readdirSync(dir).some((n) => n.includes('.restore.'))) fail('a successful restore left a temp behind');
  process.exit(0);
})().catch((e) => fail(String(e && e.stack || e)));
JS
timeout 20 "$node_bin" "$ab4_js" "$(winpath "$repo_root/scripts/himmelctl/lib/adopter-profile.js")" "$(winpath "$repo_root/scripts/lanes/set-lane-override.mjs")" "$(winpath "$ab4_dir")" \
  || fail "caseAB4: restoreProfileLaneAllowlist must remove its temp on failure and serialize on the writer's lock"
echo "ok: caseAB4 restore removes its temp on a failed rename and waits on the writer's lock"

ab5_dir="$work/ab5"; mkdir -p "$ab5_dir"
ab5_js="$work/ab5-restore.js"
cat > "$ab5_js" <<'JS'
const fs = require('fs');
const path = require('path');
const [libPath, writerPath, dir] = process.argv.slice(2);
const fail = (m) => { console.error(m); process.exit(1); };
const lib = require(libPath);
(async () => {
  process.umask(0o022);
  const writer = await import(require('url').pathToFileURL(writerPath).href);
  const file = path.join(dir, 'lanes.local.json');
  const victim = path.join(dir, 'victim');
  fs.writeFileSync(victim, 'keep');
  fs.writeFileSync(file, '{"lanes":[],"staged":true}\n');
  fs.chmodSync(file, 0o666);
  fs.symlinkSync(victim, `${file}.restore.${process.pid}`);
  lib.restoreProfileLaneAllowlist(file, Buffer.from('{"lanes":[],"prior":true}\n'), writer);
  if (fs.readFileSync(victim, 'utf8') !== 'keep') fail('restore wrote through a planted temp-name symlink');
  if (!fs.readFileSync(file, 'utf8').includes('prior')) fail('restore must still write the prior bytes');
  const mode = (fs.statSync(file).mode & 0o777).toString(8);
  if (mode !== '666') fail('restore must keep the file mode, got ' + mode);
  fs.writeFileSync(file, '{"lanes":[]}\n');
  fs.chmodSync(file, 0o600);
  fs.symlinkSync(victim, `${file}.tmp.${process.pid}`);
  writer.writeProfileAllowlist(file, ['codex'], ['codex']);
  if (fs.readFileSync(victim, 'utf8') !== 'keep') fail('the profile write went through a leftover at its temp name');
  const written = (fs.statSync(file).mode & 0o777).toString(8);
  if (written !== '600') fail('the profile write must keep the file mode, got ' + written);
  lib.restoreProfileLaneAllowlist(file, Buffer.from('{"lanes":[]}\n'), writer);
  const back = (fs.statSync(file).mode & 0o777).toString(8);
  if (back !== '600') fail('the rollback must keep the file mode, got ' + back);
  process.exit(0);
})().catch((e) => fail(String(e && e.stack || e)));
JS
timeout 20 "$node_bin" "$ab5_js" "$(winpath "$repo_root/scripts/himmelctl/lib/adopter-profile.js")" "$(winpath "$repo_root/scripts/lanes/set-lane-override.mjs")" "$(winpath "$ab5_dir")" \
  || fail "caseAB5: restoreProfileLaneAllowlist must not follow a planted temp-name symlink and must keep the file mode"
echo "ok: caseAB5 restore does not write through a planted temp symlink and keeps the file mode"

# shellcheck disable=SC2016
"$node_bin" -e '
const a = require(process.argv[1]);
const fail = (m) => { console.error(m); process.exit(1); };

if (a.resolveActiveFeatures(undefined) !== null) fail("undefined answers should fail open (null), not a Set");
if (a.resolveActiveFeatures(null) !== null) fail("null answers should fail open (null), not a Set");

const bare = { scope: "project", vault: { mode: "none", path: "" }, lanes: [] };
const bareFeatures = a.resolveActiveFeatures(bare);
if (!(bareFeatures instanceof Set)) fail("a real (even minimal) answers object must return a Set, not null");
if (!bareFeatures.has("core")) fail("core must always be on");
if (bareFeatures.has("vault")) fail("vault=none must not turn on the vault feature");
if (bareFeatures.has("cadence")) fail("no cadences section (never asked) must not turn on the cadence feature");
if (bareFeatures.has("bridge") || bareFeatures.has("whisper")) fail("no bridge section (never asked) must not turn on bridge/whisper");
if (bareFeatures.has("lane:codex") || bareFeatures.has("lane:hermes")) fail("empty lanes must not turn on either lane feature");

const vaultOn = a.resolveActiveFeatures(Object.assign({}, bare, { vault: { mode: "default-template", path: "/v" } }));
if (!vaultOn.has("vault")) fail("vault.mode!=none must turn on the vault feature");

const cadenceOn = a.resolveActiveFeatures(Object.assign({}, bare, { cadences: { pipeline: "armed" } }));
if (!cadenceOn.has("cadence")) fail("any armed cadence must turn on the cadence feature");
const cadenceOff = a.resolveActiveFeatures(Object.assign({}, bare, { cadences: { pipeline: "off" } }));
if (cadenceOff.has("cadence")) fail("an explicitly-off cadence disposition must not turn on the cadence feature");
const cadenceLegacy = a.resolveActiveFeatures(Object.assign({}, bare, { luna: { cadenceEnabled: true } }));
if (!cadenceLegacy.has("cadence")) fail("legacy luna.cadenceEnabled=true must still turn on the cadence feature");

const bridgeOn = a.resolveActiveFeatures(Object.assign({}, bare, { bridge: { enabled: true } }));
if (!bridgeOn.has("bridge")) fail("bridge.enabled=true must turn on the bridge feature");
if (!bridgeOn.has("whisper")) fail("bridge.enabled=true must ALSO turn on the whisper feature");
const bridgeOff = a.resolveActiveFeatures(Object.assign({}, bare, { bridge: { enabled: false } }));
if (bridgeOff.has("bridge") || bridgeOff.has("whisper")) fail("bridge.enabled=false must not turn on bridge/whisper");

const codexOn = a.resolveActiveFeatures(Object.assign({}, bare, { lanes: ["codex"] }));
if (!codexOn.has("lane:codex")) fail("lanes containing codex must turn on lane:codex");
if (codexOn.has("lane:hermes")) fail("selecting codex must not also turn on lane:hermes");
const hermesOn = a.resolveActiveFeatures(Object.assign({}, bare, { lanes: ["hermes"] }));
if (!hermesOn.has("lane:hermes")) fail("lanes containing hermes must turn on lane:hermes");
' "$(winpath "$repo_root/scripts/himmelctl/lib/adopter-profile.js")" \
  || fail "caseAC: resolveActiveFeatures() selection->feature mapping is wrong"
echo "ok: caseAC resolveActiveFeatures() fails open on a missing answers object and maps vault/cadence/bridge+whisper/lanes correctly otherwise"

# shellcheck disable=SC2016
"$node_bin" -e '
const a = require(process.argv[1]);
const fail = (m) => { console.error(m); process.exit(1); };
const ans = { role:"adopter", scope:"project", vault:{mode:"none",path:""},
              handover:{mode:"inline",path:""}, pluginSet:"lean", lanes:[], alwaysOn:false };
const manualText = (s) => s.manual.map((m) => [m.what, m.how, m.note].join(" ")).join("\n");

const missing = a.buildSummary(ans, [], { derived:"x", dryRun:false,
  gitHooks: { applicable:true, verified:true, placed:false, missing:["pre-commit","commit-msg","pre-push"] } });
const mt = manualText(missing);
if (!/git gate hooks/.test(mt)) fail("missing hooks produced no still-manual row");
if (!/commit-msg/.test(mt)) fail("the row must NAME the hooks that are missing");
if (!/NOT gated/.test(mt)) fail("the row must state the consequence, not just the fact");
if (!/re-run/.test(mt)) fail("the row must carry a remedy, not just a defect report");

const placed = a.buildSummary(ans, [], { derived:"x", dryRun:false,
  gitHooks: { applicable:true, verified:true, placed:true, missing:[] } });
if (/git gate hooks/.test(manualText(placed))) fail("hooks that ARE placed must produce no still-manual row");

// a probe that could not run is its own row, and it must
// not be silently folded into either of the two states above.
const unverified = a.buildSummary(ans, [], { derived:"x", dryRun:false,
  gitHooks: { applicable:true, verified:false, reason:"git rev-parse --git-path hooks failed" } });
const ut = manualText(unverified);
if (!/could NOT be verified/.test(ut)) fail("an unverifiable hooks probe produced no still-manual row");
if (!/possibly ungated/.test(ut)) fail("the unverifiable row must not read as reassurance");
if (/NOT placed/.test(ut)) fail("an unverifiable probe must not be reported as a known-missing gate");

const nonRepo = a.buildSummary(ans, [], { derived:"x", dryRun:false,
  gitHooks: { applicable:false } });
if (/git gate hooks/.test(manualText(nonRepo))) fail("a non-git target must produce no still-manual row");

const dry = a.buildSummary(ans, [], { derived:"x", dryRun:true, gitHooks: null });
if (/git gate hooks/.test(manualText(dry))) fail("--dry-run must not claim a hooks probe it never ran");
' "$(winpath "$repo_root/scripts/himmelctl/lib/adopter-profile.js")" \
  || fail "caseAD1: buildSummary does not report the git gate hooks honestly"

adBin="$work/ad-bin"; mkdir -p "$adBin"
adRepo="$work/ad-repo"; mkdir -p "$adRepo"
(
  cd "$adRepo" || exit 1
  git init -q . >/dev/null 2>&1
  git config user.email ad@example.invalid
  git config user.name  "Case AD"
  : > seed.txt
  git add seed.txt >/dev/null 2>&1
  git commit -qm "seed" >/dev/null 2>&1
) || fail "caseAD2: could not build the fixture repo"

probe_hooks() {
  # shellcheck disable=SC2016
  ( cd "$1" && "$node_bin" -e '
const s = require(process.argv[1]).gitGateHooksState();
console.log([s.applicable, s.placed === undefined ? "-" : s.placed, (s.missing || []).join(",") || "-"].join(" "));
' "$(winpath "$repo_root/scripts/himmelctl/bin.js")" )
}

adNonRepo=$(probe_hooks "$adBin") || fail "caseAD2: probe failed on a non-repo dir"
[ "$adNonRepo" = "false - -" ] \
  || fail "caseAD2: a non-git dir must probe applicable=false, got [$adNonRepo]"

adBare=$(probe_hooks "$adRepo") || fail "caseAD2: probe failed on the fixture repo"
case "$adBare" in
  "true false "*commit-msg*) : ;;
  *) fail "caseAD2: a repo with no gate hooks must probe placed=false naming commit-msg, got [$adBare]" ;;
esac

adHooks=$( cd "$adRepo" && git rev-parse --git-path hooks )
case "$adHooks" in /*) : ;; *) adHooks="$adRepo/$adHooks" ;; esac
mkdir -p "$adHooks"
for h in pre-commit commit-msg pre-push; do
  printf '#!/bin/sh\nexit 0\n' > "$adHooks/$h"
  chmod +x "$adHooks/$h"
done
adFull=$(probe_hooks "$adRepo") || fail "caseAD2: probe failed after placing hooks"
[ "$adFull" = "true true -" ] \
  || fail "caseAD2: all three hooks present must probe placed=true, got [$adFull]"

chmod -x "$adHooks/commit-msg"
adNoExec=$(probe_hooks "$adRepo") || fail "caseAD2: probe failed on a non-executable hook"
case "$adNoExec" in
  "true false "*commit-msg*) : ;;
  *) fail "caseAD2: a NON-EXECUTABLE commit-msg must read as missing, got [$adNoExec]" ;;
esac
chmod +x "$adHooks/commit-msg"

rm -f "$adHooks/pre-push"
mkdir -p "$adHooks/pre-push"
adDir=$(probe_hooks "$adRepo") || fail "caseAD2: probe failed on a directory-shaped hook"
case "$adDir" in
  "true false "*pre-push*) : ;;
  *) fail "caseAD2: a DIRECTORY at the hook path must read as missing, got [$adDir]" ;;
esac
rmdir "$adHooks/pre-push"
printf '#!/bin/sh\nexit 0\n' > "$adHooks/pre-push"
chmod +x "$adHooks/pre-push"

adWt="$work/ad-wt"
( cd "$adRepo" && git worktree add -q -b case-ad-wt "$adWt" >/dev/null 2>&1 ) \
  || fail "caseAD2: git worktree add failed -- the linked-worktree arm is the whole point of the path resolution under test and must not be skipped"
[ -f "$adWt/.git" ] \
  || fail "caseAD2: fixture assumption broken -- a linked worktree's .git should be a FILE"
[ -e "$adWt/.git/hooks" ] \
  && fail "caseAD2: fixture assumption broken -- <worktree>/.git/hooks should not exist"
adWtOut=$(probe_hooks "$adWt") || fail "caseAD2: probe failed inside the worktree"
[ "$adWtOut" = "true true -" ] \
  || fail "caseAD2: a worktree must read the SHARED common-dir hooks as placed, got [$adWtOut]"
echo "ok: caseAD git gate hooks are reported from disk — missing/placed/non-repo/dry-run all distinct, worktree hooks dir resolved"

# shellcheck disable=SC2016
"$node_bin" -e '
const a = require(process.argv[1]);
const fail = (m) => { console.error(m); process.exit(1); };
const ans = { role:"adopter", scope:"project", vault:{mode:"none",path:""},
              handover:{mode:"inline",path:""}, pluginSet:"lean", lanes:[], alwaysOn:false };
const manualText = (s) => s.manual.map((m) => [m.what, m.how, m.note].join(" ")).join("\n");

const unresolved = a.buildSummary(ans, [], { derived:"x", dryRun:false,
  userSlug: { applicable:true, verified:true, resolved:false } });
const ut = manualText(unresolved);
if (!/USER_SLUG/.test(ut)) fail("an unresolved slug produced no still-manual row");
if (!/handover bucket paths/.test(ut)) fail("the row must state the consequence, not just the fact");
if (!/gh auth login/.test(ut)) fail("the row must carry the remedies, not just a defect report");

const resolved = a.buildSummary(ans, [], { derived:"x", dryRun:false,
  userSlug: { applicable:true, verified:true, resolved:true } });
if (/USER_SLUG/.test(manualText(resolved))) fail("a slug that DID resolve must produce no still-manual row");

// A probe that could not run is its own row -- the caseAD/codex-2 lesson: an
// unverifiable state must not be folded into either known state.
const unverified = a.buildSummary(ans, [], { derived:"x", dryRun:false,
  userSlug: { applicable:true, verified:false, reason:"check-user-slug.sh exited rc=127" } });
const vt = manualText(unverified);
if (!/could NOT be verified/.test(vt)) fail("an unverifiable slug probe produced no still-manual row");
if (/did NOT resolve/.test(vt)) fail("an unverifiable probe must not be reported as a known-unresolved slug");
// the prescribed command must match what
// userSlugState() actually ran (with --dotenv-root), or an operator whose
// USER_SLUG lives only in .env is told to run a command that misreports them.
if (!/check-user-slug\.sh --dotenv-root/.test(vt)) fail("the unverified row prescribed command must carry --dotenv-root");

const nonApplicable = a.buildSummary(ans, [], { derived:"x", dryRun:false,
  userSlug: { applicable:false } });
if (/USER_SLUG/.test(manualText(nonApplicable))) fail("a non-applicable slug state must produce no still-manual row");

const dry = a.buildSummary(ans, [], { derived:"x", dryRun:true, userSlug: null });
if (/USER_SLUG/.test(manualText(dry))) fail("--dry-run must not claim a slug probe it never ran");
' "$(winpath "$repo_root/scripts/himmelctl/lib/adopter-profile.js")" \
  || fail "caseAS1: buildSummary does not report the USER_SLUG step honestly"

probe_slug() {
  # shellcheck disable=SC2016
  HIMMELCTL_REPO_ROOT="$1" "$node_bin" -e '
const s = require(process.argv[1]).userSlugState();
console.log([s.applicable, s.verified === undefined ? "-" : s.verified,
             s.resolved === undefined ? "-" : s.resolved].join(" "));
' "$(winpath "$repo_root/scripts/himmelctl/bin.js")"
}
as_stub() {
  mkdir -p "$1/scripts/setup"
  printf '#!/usr/bin/env bash\nexit %s\n' "$2" > "$1/scripts/setup/check-user-slug.sh"
  chmod +x "$1/scripts/setup/check-user-slug.sh"
}
as_stub_argv() {
  mkdir -p "$1/scripts/setup"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'printf '\''%%s\n'\'' "$@" > %q/argv-capture\n' "$1"
    printf 'exit %s\n' "$2"
  } > "$1/scripts/setup/check-user-slug.sh"
  chmod +x "$1/scripts/setup/check-user-slug.sh"
}
asOk="$work/as-ok";   as_stub "$asOk" 0
asAdv="$work/as-adv"; as_stub "$asAdv" 3
asBad="$work/as-bad"; as_stub "$asBad" 7
asGone="$work/as-gone"; mkdir -p "$asGone/scripts/setup"

asOkOut=$(probe_slug "$asOk") || fail "caseAS2: probe failed on the rc=0 stub"
[ "$asOkOut" = "true true true" ] \
  || fail "caseAS2: rc=0 must read as resolved, got [$asOkOut]"
asAdvOut=$(probe_slug "$asAdv") || fail "caseAS2: probe failed on the rc=3 stub"
[ "$asAdvOut" = "true true false" ] \
  || fail "caseAS2: rc=3 (advised) must read as verified-but-unresolved, got [$asAdvOut]"
asBadOut=$(probe_slug "$asBad") || fail "caseAS2: probe failed on the rc=7 stub"
[ "$asBadOut" = "true false -" ] \
  || fail "caseAS2: an unexpected rc must read as unverified, got [$asBadOut]"
asGoneOut=$(probe_slug "$asGone") || fail "caseAS2: probe failed on the missing-script fixture"
[ "$asGoneOut" = "true false -" ] \
  || fail "caseAS2: an absent check-user-slug.sh must read as unverified, got [$asGoneOut]"

asArgv="$work/as-argv"; as_stub_argv "$asArgv" 0
argvProbeOut=$(probe_slug "$asArgv") || fail "caseAS2: probe failed on the argv-capture stub"
[ "$argvProbeOut" = "true true true" ] \
  || fail "caseAS2: argv-capture stub did not read as resolved, got [$argvProbeOut]"
capturedArgv=$(cat "$asArgv/argv-capture" 2>/dev/null || echo "")
grep -q -F <<<"$capturedArgv" -- "--dotenv-root" \
  || fail "caseAS2: the probe did not pass --dotenv-root, argv was [$capturedArgv]"
case "$(grep -A1 -x -F <<<"$capturedArgv" -- "--dotenv-root" | tail -n 1)" in
  */as-argv) ;;
  *) fail "caseAS2: --dotenv-root must be followed by the repo root, argv was [$capturedArgv]" ;;
esac
echo "ok: caseAS the USER_SLUG step is reported from a replay of its own check — resolved/unresolved/unverified/dry-run all distinct"

# shellcheck disable=SC2016
"$node_bin" -e '
const a = require(process.argv[1]);
const fail = (m) => { console.error(m); process.exit(1); };
const ans = { role:"adopter", scope:"project", vault:{mode:"none",path:""},
              handover:{mode:"inline",path:""}, pluginSet:"lean", lanes:[], alwaysOn:false };
const manualText = (s) => s.manual.map((m) => [m.what, m.how, m.note].join(" ")).join("\n");

const applied = a.buildSummary(ans, [], { derived:"x", dryRun:false,
  workspaceTrust: { applied:true, dir:"/some/dir" } });
if (!applied.installed.some((l) => /workspace trusted: \/some\/dir/.test(l))) fail("a successful trust write produced no installed row");
if (!applied.installed.some((l) => /hasTrustDialogAccepted/.test(l))) fail("the success row must name the key it wrote");
if (/workspace trust/.test(manualText(applied))) fail("a successful trust write must not ALSO produce a still-manual row");

const failedRun = a.buildSummary(ans, [], { derived:"x", dryRun:false,
  workspaceTrust: { applied:false, dir:"/some/dir", reason:"could not write /some/home/.claude.json: EACCES" } });
const ft = manualText(failedRun);
if (!/workspace trust NOT set/.test(ft)) fail("a failed trust write produced no still-manual row");
if (!/permissions\.allow/.test(ft)) fail("the row must state the consequence (permissions.allow/additionalDirectories ignored)");
if (!/EACCES/.test(ft)) fail("the row must carry the underlying reason");
if (!/accept the trust dialog/.test(ft)) fail("the row must carry the exact remedy");
if (/workspace trusted/.test(failedRun.installed.join("\n"))) fail("a failed trust write must not be reported as installed");

const dry = a.buildSummary(ans, [], { derived:"x", dryRun:true, workspaceTrust: null });
if (!dry.planned.some((l) => /workspace trust/.test(l))) fail("--dry-run must preview the trust step, not stay silent");
if (dry.installed.length !== 0) fail("--dry-run must never claim anything was installed");

const noProbe = a.buildSummary(ans, [], { derived:"x", dryRun:false, workspaceTrust: undefined });
if (/workspace trust/i.test(noProbe.installed.join("\n") + manualText(noProbe))) fail("no workspaceTrust result at all must produce no row (never claim a step that did not run)");
' "$(winpath "$repo_root/scripts/himmelctl/lib/adopter-profile.js")" \
  || fail "caseAT1: buildSummary does not report workspace trust honestly"

atTarget="$work/at-target"; mkdir -p "$atTarget"
atCfgOk="$work/at-cfg-ok.json"
# shellcheck disable=SC2016
probe_trust() {
  ( cd "$2" && TRUST_WRITE_JITTER_MS=0 WORKSPACE_TRUST_CONFIG="$1" "$node_bin" -e '
console.log(JSON.stringify(require(process.argv[1]).applyWorkspaceTrust()));
' "$(winpath "$repo_root/scripts/himmelctl/bin.js")" )
}

atKey=$(cd "$atTarget" && pwd -P)
if command -v cygpath >/dev/null 2>&1; then atKey=$(cygpath -m "$atKey"); fi
atOut=$(probe_trust "$atCfgOk" "$atTarget") || fail "caseAT2: probe failed against a fresh config"
grepq "$atOut" '"applied":true' \
  || fail "caseAT2: a fresh config must probe applied:true, got [$atOut]"
[ -f "$atCfgOk" ] || fail "caseAT2: ensure-workspace-trust.sh did not create $atCfgOk"
"$node_bin" -e '
const j = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
const key = process.argv[2];
if (!j.projects || !j.projects[key] || j.projects[key].hasTrustDialogAccepted !== true) process.exit(1);
' "$atCfgOk" "$atKey" \
  || fail "caseAT2: $atCfgOk does not carry projects[<abs target>].hasTrustDialogAccepted=true"

atHomeBad="$work/at-home-bad"; : > "$atHomeBad"
atBadCfg="$atHomeBad/.claude.json"
atBadOut=$(probe_trust "$atBadCfg" "$atTarget") || fail "caseAT2: the probe function itself must not fail even when the write fails"
grepq "$atBadOut" '"applied":false' \
  || fail "caseAT2: an unwritable config dir must probe applied:false, got [$atBadOut]"
grepq "$atBadOut" '"reason"' \
  || fail "caseAT2: an applied:false result must carry a reason, got [$atBadOut]"
echo "ok: caseAT the install trusts the workspace via ensure-workspace-trust.sh — success/failure both reported, --dry-run writes nothing"

# shellcheck disable=SC2016
"$node_bin" -e '
const a = require(process.argv[1]);
const fail = (m) => { console.error(m); process.exit(1); };
const ans = { role:"adopter", scope:"project", vault:{mode:"none",path:""},
              handover:{mode:"inline",path:""}, pluginSet:"lean", lanes:[], alwaysOn:false };
const row = (s) => s.skipped.find((l) => /permissions\.allow/.test(l));
for (const dryRun of [false, true]) {
  const r = row(a.buildSummary(ans, [], { derived:"x", dryRun }));
  if (!r) fail(`dryRun=${dryRun}: no skipped row states that permissions.allow is left empty`);
  if (!/intentional/.test(r)) fail(`the row must say the emptiness is intended, got: ${r}`);
  if (!/auto-approve-safe-bash/.test(r)) fail(`the row must name where approvals come from, got: ${r}`);
  if (/ships none|ships no/.test(r)) fail(`the template now carries a permissions.allow block, so the row must not say it ships none, got: ${r}`);
  if (!/install writes none at either scope/.test(r)) fail(`the row must say what the install writes, got: ${r}`);
  if (!/reference content/.test(r) || !/user-scope settings/.test(r) || !/by hand/.test(r))
    fail(`the row must say the template blocks are reference content merged by hand into user-scope settings, got: ${r}`);
}
if (row(a.buildSummary(Object.assign({}, ans, { profile:"luna" }), [], { derived:"x", dryRun:false })))
  fail("profile=luna wires no settings.json, so it must not claim anything about permissions.allow");
const ft = a.buildSummary(ans, [], { derived:"x", dryRun:false,
  workspaceTrust: { applied:false, dir:"/d", reason:"r" } }).manual.map((m) => m.what).join("\n");
if (/your permissions\.allow/.test(ft)) fail(`the trust row must not claim the install wrote permissions.allow entries, got: ${ft}`);
' "$(winpath "$repo_root/scripts/himmelctl/lib/adopter-profile.js")" \
  || fail "caseAU: the summary does not state that an empty permissions.allow is intended"
echo "ok: caseAU an adopter install states that permissions.allow is intentionally empty (applied + --dry-run), never on profile=luna"

# shellcheck disable=SC2016
"$node_bin" -e '
const a = require(process.argv[1]);
const fail = (m) => { console.error(m); process.exit(1); };
const mk = (vault) => ({ role:"adopter", scope:"project", vault, handover:{mode:"inline",path:""},
                         pluginSet:"lean", lanes:[], alwaysOn:false });
const rowsOf = (s) => [].concat(s.installed, s.planned);
const vaultRows = (ans, dryRun) => rowsOf(a.buildSummary(ans, [], { derived:"x", dryRun })).filter((l) => /luna vault/.test(l));
for (const vault of [{ mode:"existing", path:"/v" }, { mode:"default-template", path:"/v" }]) {
  for (const dryRun of [false, true]) {
    const rows = vaultRows(mk(vault), dryRun);
    if (!rows.some((l) => /session end hook/i.test(l)))
      fail(`${vault.mode} dryRun=${dryRun}: the vault row must name the session end hook, got: ${JSON.stringify(rows)}`);
  }
}
// a reused stamped vault is not scaffolded, but adopt.sh still wires the hook into the settings file
const reused = a.buildSummary(mk({ mode:"default-template", path:"/v" }), [], { derived:"x", dryRun:false, vaultScaffolded:false });
if (![].concat(reused.skipped, rowsOf(reused)).some((l) => /luna vault/.test(l) && /session end hook/i.test(l)))
  fail(`a reused stamped vault must say the session end hook is wired, got: ${JSON.stringify(reused.skipped)}`);
const none = a.buildSummary(mk({ mode:"none", path:"" }), [], { derived:"x", dryRun:false });
if ([].concat(rowsOf(none), none.skipped).some((l) => /session end hook/i.test(l)))
  fail("vault=none installs no vault, so it must not claim a session end hook");
' "$(winpath "$repo_root/scripts/himmelctl/lib/adopter-profile.js")" \
  || fail "caseAV: the install summary does not name the session end hook for a vault install"
echo "ok: caseAV summary_names_session_end (applied + --dry-run, never on vault=none)"

hookdir="$(mktemp -d "$work/aw-hook.XXXXXX")" || fail "caseAW: no temp dir"
printf '{"hooks":[]}\n' > "$hookdir/array.json"
hookjs="$(winpath "$hookdir")"
mkdir -p "$hookdir/clone \$x/scripts/hooks"; : > "$hookdir/clone \$x/scripts/hooks/end-session-wiki.sh"
hookcfg() { local extra='{}'; if [ -n "${2:-}" ]; then extra="$2"; fi; jq -n --arg c "$1" --argjson extra "$extra" '{hooks: {SessionEnd: [{hooks: [{type: "command", command: $c}]}]}} + $extra'; }
hookcmd="if [ -f \"$hookjs/clone \\\$x/scripts/hooks/end-session-wiki.sh\" ]; then bash \"$hookjs/clone \\\$x/scripts/hooks/end-session-wiki.sh\"; fi"
hookcfg "$hookcmd" > "$hookdir/wired.json"
hookcfg "$hookcmd" '{"disableAllHooks":true}' > "$hookdir/off.json"
hookcfg "$hookcmd" '{"disableAllHooks":false}' > "$hookdir/on.json"
hookcfg "bash \"$hookjs/gone/scripts/hooks/end-session-wiki.sh\"" > "$hookdir/gone.json"
# shellcheck disable=SC2016
hookcfg 'bash "$CLAUDE_PROJECT_DIR/scripts/hooks/end-session-wiki.sh"' > "$hookdir/projdir.json"
printf '{"hooks":{"SessionEnd":[{"hooks":[{"type":"command","command":"bash other.sh"}]}]}}\n' > "$hookdir/other.json"
hookcfg "bash \"$hookjs/clone \\\$x/scripts/hooks/end-session-wiki.sh.bak\"" > "$hookdir/bak.json"
hookcfg "echo see $hookjs/scripts/hooks/end-session-wiki.sh" > "$hookdir/mention.json"
# shellcheck disable=SC2016
hookcfg 'bash "$HIMMEL_REPO/scripts/hooks/end-session-wiki.sh"' "$(jq -n --arg r "$hookjs/clone \$x" '{env: {HIMMEL_REPO: $r}}')" > "$hookdir/fromenv.json"
# shellcheck disable=SC2016
hookcfg 'bash "$AW_UNSET_VAR/scripts/hooks/end-session-wiki.sh"' > "$hookdir/unset.json"
hookcfg "  bash \"$hookjs/clone \\\$x/scripts/hooks/end-session-wiki.sh\"" > "$hookdir/indented.json"
mkdir -p "$hookdir/asdir/scripts/hooks/end-session-wiki.sh"
hookcfg "bash \"$hookjs/asdir/scripts/hooks/end-session-wiki.sh\"" > "$hookdir/asdir.json"
mkdir -p "$hookdir/shut/scripts/hooks"; : > "$hookdir/shut/scripts/hooks/end-session-wiki.sh"
hookcfg "bash \"$hookjs/shut/scripts/hooks/end-session-wiki.sh\"" > "$hookdir/shut.json"
chmod 000 "$hookdir/shut"
printf 'not json {\n' > "$hookdir/broken.json"
# shellcheck disable=SC2016
"$node_bin" -e '
const a = require(process.argv[1]);
const dir = process.argv[2];
const fail = (m) => { console.error(m); process.exit(1); };
const mk = (vault) => ({ role:"adopter", scope:"project", vault, handover:{mode:"inline",path:""},
                         pluginSet:"lean", lanes:[], alwaysOn:false });
const all = (s) => [].concat(s.installed, s.planned, s.skipped, s.manual.map((m) => m.what + " " + m.how)).join("\n");
const vaultRows = (s) => [].concat(s.installed, s.planned, s.skipped).filter((l) => /luna vault/.test(l)).join("\n");
const state = (...names) => a.sessionEndHookState(names.map((n) => dir + "/" + n));
if (typeof a.sessionEndHookState !== "function") fail("adopter-profile exports no sessionEndHookState");
if (state("array.json").wired !== false) fail("hooks:[] must read as not wired, got " + JSON.stringify(state("array.json")));
if (state("other.json").wired !== false) fail("a SessionEnd without end-session-wiki.sh must read as not wired");
if (state("absent.json").wired !== false) fail("an absent file must read as not wired");
if (state("broken.json").wired !== false) fail("an unparseable file must read as not wired");
if (state("indented.json").wired !== true) fail("a command with leading space must read as wired, got " + JSON.stringify(state("indented.json")));
for (const name of ["bak.json", "mention.json", "unset.json", "asdir.json"])
  if (state(name).wired !== false) fail(name + " must read as not wired, got " + JSON.stringify(state(name)));
const root = process.getuid && process.getuid() === 0;
if (!root && process.platform !== "win32" && state("shut.json").wired !== false) fail("a script that cannot be reached must read as not wired");
if (state("fromenv.json").wired !== true) fail("a variable set in the settings env must expand, got " + JSON.stringify(state("fromenv.json")));
if (state("wired.json").wired !== true) fail("a wired file must read as wired, got " + JSON.stringify(state("wired.json")));
if (state("array.json", "wired.json").wired !== true) fail("wired in either listed file is wired");
if (state("gone.json", "wired.json").wired !== true) fail("a script that exists in either listed file is wired");
const projdir = (d) => a.sessionEndHookState([dir + "/projdir.json"], { projectDir: d }).wired;
if (projdir(dir + "/clone $x") !== true) fail("a hook below $CLAUDE_PROJECT_DIR whose script exists must read as wired");
if (projdir(dir) !== false) fail("a hook below $CLAUDE_PROJECT_DIR whose script is gone must read as not wired");
const inherit = (name) => a.sessionEndHookState([dir + "/" + name], { inherited: [dir + "/off.json"] });
if (inherit("wired.json").wired !== false) fail("disableAllHooks in the user settings turns the hook off");
if (inherit("on.json").wired !== true) fail("disableAllHooks false in the nearer file wins over the user settings");
const stepOf = (scope, name) => {
  const s = a.buildSummary(Object.assign(mk({ mode:"existing", path:"/v" }), { scope }), [], { derived:"x", dryRun:false, sessionEndHook: state(name) });
  if (!/session end hook NOT set up/.test(vaultRows(s))) fail(name + ": the summary must say NOT set up, got: " + vaultRows(s));
  const step = s.manual.find((m) => /session end hook/i.test(m.what));
  if (!step) fail(name + ": no manual step, got: " + all(s));
  return step;
};
const offStep = stepOf("project", "off.json");
if (!offStep.what.includes(dir + "/off.json") || !/disableAllHooks/.test(offStep.what)) fail("off.json: the step must name the file and disableAllHooks, got: " + offStep.what);
const goneStep = stepOf("project", "gone.json");
if (!goneStep.what.includes(dir + "/gone/scripts/hooks/end-session-wiki.sh")) fail("gone.json: the step must name the missing script, got: " + goneStep.what);
const absentStep = stepOf("project", "array.json");
if (!/this repo.s settings lack it/.test(absentStep.what)) fail("project scope: the step must say that the settings of this repo lack the hook, got: " + absentStep.what);
if (/not captured/.test(absentStep.what)) fail("project scope: the step must not claim that sessions are not captured, got: " + absentStep.what);
if (/this repo/.test(stepOf("user", "array.json").what)) fail("user scope: the step must not speak of this repo");
for (const vault of [{ mode:"existing", path:"/v" }, { mode:"default-template", path:"/v" }]) {
  const bad = a.buildSummary(mk(vault), [], { derived:"x", dryRun:false, sessionEndHook: state("array.json") });
  if (/session end hook wired/i.test(vaultRows(bad))) fail(vault.mode + ": hooks:[] must not claim the session end hook is wired, got: " + vaultRows(bad));
  if (!bad.manual.some((m) => /session end hook/i.test(m.what) && /NOT wired/.test(m.what))) fail(vault.mode + ": the summary must list the unwired hook as a manual step, got: " + all(bad));
  const good = a.buildSummary(mk(vault), [], { derived:"x", dryRun:false, sessionEndHook: state("wired.json") });
  if (!/session end hook wired/i.test(vaultRows(good))) fail(vault.mode + ": a wired hook must still be reported as wired, got: " + vaultRows(good));
  if (good.manual.some((m) => /session end hook/i.test(m.what))) fail(vault.mode + ": a wired hook adds no manual step");
}
const reused = a.buildSummary(mk({ mode:"default-template", path:"/v" }), [], { derived:"x", dryRun:false, vaultScaffolded:false, sessionEndHook: state("array.json") });
if (/session end hook wired/i.test(vaultRows(reused))) fail("a reused vault with an unwired hook must not claim it is wired, got: " + vaultRows(reused));
const dry = a.buildSummary(mk({ mode:"existing", path:"/v" }), [], { derived:"x", dryRun:true, sessionEndHook: null });
if (!/would wire the session end hook/.test(vaultRows(dry))) fail("a dry run still says it would wire the hook, got: " + vaultRows(dry));
' "$(winpath "$repo_root/scripts/himmelctl/lib/adopter-profile.js")" "$(winpath "$hookdir")" \
  || fail "caseAW: the summary reports the session end hook from the wire's real result"
chmod 700 "$hookdir/shut"
rm -rf "$hookdir"
echo "ok: caseAW the session end hook line follows the settings file, never a hardcoded claim ({\"hooks\":[]} reads as not wired)"

echo "PASS: test-wizard-adopter-profile.sh (41 cases)"
