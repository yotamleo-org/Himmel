#!/usr/bin/env bash
# test-wizard-contributor-profile.sh: hermetic coverage for the
# contributor-dev overlay, now `devOverlay` (the old
# adopter|contributor role fork is gone: devOverlay is an orthogonal layer
# on top of a profile install, set only via --contribute, never a question;
# see bin.js's deriveOverlayCommand()/printContributorProfile()). The overlay
# keeps setup.sh as the idempotent mutation primitive. It now runs
# AFTER adopt.sh, as an ADDITIONAL step, not a replacement for it, and
# reports actual post-run state through the shared manifest/probe/dependency
# engines plus the canonical lane resolver. Its report prints ALONGSIDE the
# universal epilogue (bin.js's printAdopterEpilogue), never instead of it.
#
# Covers:
#   A. dry-run reports missing three-stage git hooks, Jira dist, shell-test
#      tools, Codex/Hermes and handover guidance without running setup.sh,
#      and the universal epilogue (lanes/hardening/summary) prints alongside it.
#   A2. a LEGACY v1 role='contributor' cache still migrates to devOverlay=true
#      and keeps its own lanes:[] exemption.
#   A3. 2 fix: the SAME legacy cache, APPLIED, must never
#      persist an authoritative empty lane allowlist for a lanes question it
#      was never asked: no lanes.local.json write, honest skip message only.
#   B. applied setup is invoked once; hook/Jira artifacts created by the stub
#      are re-probed as present rather than optimistically claimed; the (now
#      universal) lane-profile allowlist persists too.
#   C. repeated dry-runs produce byte-identical contributor reports.
#   D. Codex/Hermes guidance is platform-correct and hardening remains a
#      printed pointer, never an executed machine-hardening step.
#   E. a manifest-less checkout still installs rc=0 + WARN
#      defect 1: a reporting failure must never abort a succeeded install).
#   F. applied install is hermetic: PATH launchers land only in the fixture
#      HIMMELCTL_BIN_DIR, never the real user bin.

set -euo pipefail

repo_root=$(git rev-parse --show-toplevel)
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
wizard="$repo_root/scripts/himmelctl/bin.js"
contributor_lib="$repo_root/scripts/himmelctl/lib/contributor-profile.js"
[ -f "$wizard" ] || { echo "FAIL: $wizard not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }
node_bin=$(command -v node)

export HIMMELCTL_BASH=bash
# shellcheck source=lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/hermetic-path.sh"

work=$(mktemp -d)
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

real_user_bin() {
  printf '%s/.local/bin' "$HOME"
}

snapshot_real_bin() {
  local _dir _f _out=''
  _dir="$(real_user_bin)"
  [ -n "$_dir" ] || { printf 'none'; return; }
  [ -d "$_dir" ] || { printf 'none'; return; }
  for _f in "$_dir"/himmelctl "$_dir"/himmelctl.js; do
    [ -e "$_f" ] || continue
    _out="${_out}$(printf '%s=' "${_f##*/}"; cksum < "$_f" 2>/dev/null);"
  done
  printf '%s' "$_out"
}

HERMETIC_COREUTILS=(uname dirname basename mkdir chmod cat cp rm ls sed grep awk
                    mktemp env sort head tail tr wc find date printf sha256sum)

already_linked() { [ -e "$1/$2" ] || [ -L "$1/$2" ]; }

build_path() {
  local _stub="$1"; shift
  local _present=() _absent=() _stage=0 _t
  for _t in "$@"; do
    if [ "$_t" = "--" ]; then _stage=1; continue; fi
    if [ "$_stage" -eq 0 ]; then _present+=("$_t"); else _absent+=("$_t"); fi
  done
  local _src
  for _t in "${HERMETIC_COREUTILS[@]}"; do
    already_linked "$_stub" "$_t" && continue
    _src=$(command -v "$_t" 2>/dev/null) || continue
    case "$_src" in /*) link_hermetic_tool "$_t" "$_stub" ;; esac
  done
  for _t in "${_present[@]}"; do
    already_linked "$_stub" "$_t" && continue
    link_hermetic_tool "$_t" "$_stub"
  done
  local _scrubbed="$PATH"
  if [ "${#_absent[@]}" -gt 0 ]; then
    _scrubbed=$(scrub_path "$PATH" "${_absent[@]}")
  fi
  printf '%s:%s' "$_stub" "$_scrubbed"
}

make_git_stub() {
  local _d="$1" _top="$2"
  cat > "$_d/git" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "remote" ] && [ "\$2" = "get-url" ] && [ "\$3" = "origin" ]; then
  printf '%s\n' 'https://github.com/yotamleo-org/Himmel.git'
  exit 0
fi
if [ "\$1" = "rev-parse" ] && [ "\$2" = "--show-toplevel" ]; then
  printf '%s\n' '$(winpath "$_top")'
  exit 0
fi
exit 0
STUB
  chmod +x "$_d/git"
}

make_fixture() {
  local _d="$1"
  mkdir -p "$_d/scripts/install" "$_d/scripts/lanes" "$_d/scripts/guardrails"
  cp "$repo_root/scripts/install/manifest.json" "$_d/scripts/install/manifest.json"
  cp "$repo_root/scripts/install/deps.json" "$_d/scripts/install/deps.json"
  cp "$repo_root/scripts/lanes/lanes.json" "$_d/scripts/lanes/lanes.json"
  cp "$repo_root/scripts/lanes/probe.mjs" "$_d/scripts/lanes/probe.mjs"
  cp "$repo_root/scripts/lanes/resolve.mjs" "$_d/scripts/lanes/resolve.mjs"
  cp "$repo_root/scripts/lanes/profile-managed.cjs" "$_d/scripts/lanes/profile-managed.cjs"
  cp "$repo_root/scripts/guardrails/lib.sh" "$_d/scripts/guardrails/lib.sh"
  cat > "$_d/scripts/adopt.sh" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
  chmod +x "$_d/scripts/adopt.sh"
  cat > "$_d/scripts/setup.sh" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
  chmod +x "$_d/scripts/setup.sh"
}

profile_file() {
  local _out="$1"
  cat > "$_out" <<'JSON'
{
  "schemaVersion": 2,
  "profile": "custom",
  "devOverlay": true,
  "tier": "standard",
  "scope": "user",
  "vault": { "mode": "none", "path": "" },
  "handover": { "mode": "inline", "path": "" },
  "pluginSet": "lean",
  "lanes": [],
  "lanesMeaningful": true,
  "alwaysOn": false
}
JSON
}

run_contributor() {
  local _stub="$1" _home="$2" _fixture="$3" _profile="$4"; shift 4
  local _p
  _p=$(build_path "$_stub" bash jq python3 npm -- node bun codex hermes shellcheck gitleaks pre-commit gh)
  make_git_stub "$_stub" "$_fixture"
  PATH="$_p" HOME="$_home" USERPROFILE="$(winpath "$_home")" LOCALAPPDATA="$(winpath "$_home/local")" \
    HERMES_HOME="$(winpath "$_home/local/hermes")" HERMES_PY="$(winpath "$_home/local/hermes/python")" \
    HIMMELCTL_INTERACTIVE=0 HIMMELCTL_REPO_ROOT="$(winpath "$_fixture")" \
    HIMMELCTL_CACHE_DIR="$(winpath "$_home/cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$_home/cache")-luna-config.json" \
    HIMMELCTL_BIN_DIR="$(winpath "$_home/.local/bin")" \
    "$node_bin" "$wizard" install --from-profile "$(winpath "$_profile")" "$@" </dev/null 2>&1
}

contributor_report() { printf '%s' "$1" | sed -n '/contributor dev profile/,$p'; }

real_bin_before="$(snapshot_real_bin)"

sA="$work/a-stub"; mkdir -p "$sA"
hA="$work/a-home"; mkdir -p "$hA"
fA="$work/a-fixture"; make_fixture "$fA"; touch "$fA/.himmel-dev"
pA="$work/a-profile.json"; profile_file "$pA"
sentinelA="$work/A-SETUP-RAN"
cat > "$fA/scripts/setup.sh" <<STUB
#!/usr/bin/env bash
printf 'ran\n' > '$(winpath "$sentinelA")'
exit 0
STUB
chmod +x "$fA/scripts/setup.sh"
set +e
out=$(run_contributor "$sA" "$hA" "$fA" "$pA" --dry-run); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseA: contributor dry-run should succeed (got rc=$rc): $out"
[ ! -e "$sentinelA" ] || fail "caseA: --dry-run executed setup.sh"
grepq "$out" '"lanesMeaningful": true' \
  || fail "caseA: explicit empty contributor lane list must be meaningful: $out"
report=$(contributor_report "$out")
grepq "$report" 'pre-commit gates' || fail "caseA: missing pre-commit gate row: $report"
grepq "$report" 'pre-commit, commit-msg, pre-push' \
  || fail "caseA: hook report must name all three configured hook types: $report"
grepq "$report" 'Jira CLI dist' || fail "caseA: missing Jira dist row: $report"
grepq "$report" 'shellcheck' || fail "caseA: shell-test report must include shellcheck: $report"
grepq "$report" 'gitleaks' || fail "caseA: shell-test report must include gitleaks: $report"
grepq "$report" 'gh' || fail "caseA: shell-test report must include gh: $report"
grepq "$report" -E '!! +codex' || fail "caseA: Codex must be a first-class probed item: $report"
grepq "$report" -E '!! +hermes' || fail "caseA: Hermes must be a first-class probed item: $report"
grepq "$report" '/handover-setup' || fail "caseA: unwired handover must print interactive completion guidance: $report"
grepq "$report" 'always-on hardening: skipped (you answered alwaysOn=no)' \
  || fail "caseA: hardening must honestly report the answered alwaysOn=no (got: $report)"
grepq "$report" 'always-on hardening: not asked' \
  && fail "caseA: alwaysOn was genuinely asked+answered here — must not claim 'not asked' (got: $report)"
grepq "$report" 'would run the idempotent contributor setup primitive' \
  || fail "caseA: dry-run must describe setup as planned, not completed: $report"
grepq "$report" 'delegation lanes' \
  || fail "caseA: the universal epilogue's delegation-lanes section must print alongside the overlay report: $report"
grepq "$report" 'install summary' \
  || fail "caseA: the universal epilogue's final summary must print alongside the overlay report: $report"
[ ! -e "$fA/scripts/lanes/lanes.local.json" ] \
  || fail "caseA: a --dry-run must not persist a lane allowlist"
echo "ok: caseA dry-run reports the overlay profile AND the universal epilogue, mutates nothing"

sA2="$work/a2-stub"; mkdir -p "$sA2"
hA2="$work/a2-home"; mkdir -p "$hA2"
fA2="$work/a2-fixture"; make_fixture "$fA2"
pA2="$work/a2-legacy-profile.json"
cat > "$pA2" <<'JSON'
{
  "role": "contributor",
  "tier": "standard",
  "scope": "user",
  "vault": { "mode": "none", "path": "" },
  "handover": { "mode": "inline", "path": "" },
  "pluginSet": "lean",
  "lanes": [],
  "alwaysOn": false
}
JSON
set +e
out=$(run_contributor "$sA2" "$hA2" "$fA2" "$pA2" --dry-run); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseA2: legacy contributor lanes:[] profile must succeed, not exit 2 (got rc=$rc): $out"
if grep -q 'legacy profile has lanes:\[\]' <<<"$out"; then
  fail "caseA2: legacy contributor profile must not hit the adopter lanes-placeholder refusal: $out"
fi
echo "ok: caseA2 legacy contributor lanes:[] profile is accepted (lanes is adopter-only)"

sA3="$work/a3-stub"; mkdir -p "$sA3"
hA3="$work/a3-home"; mkdir -p "$hA3"
fA3="$work/a3-fixture"; make_fixture "$fA3"
pA3="$work/a3-legacy-profile.json"
cat > "$pA3" <<'JSON'
{
  "role": "contributor",
  "tier": "standard",
  "scope": "user",
  "vault": { "mode": "none", "path": "" },
  "handover": { "mode": "inline", "path": "" },
  "pluginSet": "lean",
  "lanes": [],
  "alwaysOn": false
}
JSON
set +e
out=$(run_contributor "$sA3" "$hA3" "$fA3" "$pA3"); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseA3: applied legacy contributor install should succeed (got rc=$rc): $out"
[ ! -f "$fA3/scripts/lanes/lanes.local.json" ] \
  || fail "caseA3: a never-asked legacy lanes:[] must NOT persist an allowlist: $out"
grepq "$out" 'lane profile: lanes never answered on this legacy profile' \
  || fail "caseA3: expected the honest never-asked skip line (got: $out)"
grepq "$out" 'lane profile: allowlisted' \
  && fail "caseA3: a never-asked lanes:[] must never print the persistence success line: $out"
echo "ok: caseA3 an applied legacy contributor install with never-asked lanes:[] writes no allowlist"

sB="$work/b-stub"; mkdir -p "$sB"
hB="$work/b-home"; mkdir -p "$hB"
fB="$work/b-fixture"; make_fixture "$fB"; touch "$fB/.himmel-dev"
pB="$work/b-profile.json"; profile_file "$pB"
sentinelB="$work/B-SETUP-RAN"
cat > "$fB/scripts/setup.sh" <<STUB
#!/usr/bin/env bash
set -e
root="\$(cd -- "\$(dirname -- "\${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p "\$root/.git/hooks" "\$root/scripts/jira/dist"
for hook in pre-commit commit-msg pre-push; do
  printf '#!/usr/bin/env bash\nexit 0\n' > "\$root/.git/hooks/\$hook"
  chmod +x "\$root/.git/hooks/\$hook"
done
printf 'built\n' > "\$root/scripts/jira/dist/index.js"
printf 'ran\n' > '$(winpath "$sentinelB")'
STUB
chmod +x "$fB/scripts/setup.sh"
set +e
out=$(run_contributor "$sB" "$hB" "$fB" "$pB"); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseB: applied contributor install should succeed (got rc=$rc): $out"
[ -f "$sentinelB" ] || fail "caseB: setup.sh was not invoked"
report=$(contributor_report "$out")
grepq "$report" -E 'ok +pre-commit gates +ready' \
  || fail "caseB: post-install probe must attest the three installed gates: $report"
grepq "$report" -E 'ok +Jira CLI dist +ready' \
  || fail "caseB: post-install probe must attest the built Jira artifact: $report"
grepq "$report" 'setup primitive completed; post-install probes above are authoritative' \
  || fail "caseB: applied summary should defer to probes rather than claiming blanket success: $report"
[ -f "$fB/scripts/lanes/lanes.local.json" ] \
  || fail "caseB: an applied install with a real (empty) lane answer should persist the allowlist: $out"
grepq "$out" 'lane profile: allowlisted' \
  || fail "caseB: expected the lane-profile persistence success line (got: $out)"
echo "ok: caseB applied setup runs once, post-probes verify hooks/Jira honestly, and the lane allowlist persists"

sC="$work/c-stub"; mkdir -p "$sC"
hC="$work/c-home"; mkdir -p "$hC"
fC="$work/c-fixture"; make_fixture "$fC"; touch "$fC/.himmel-dev"
pC="$work/c-profile.json"; profile_file "$pC"
out1=$(run_contributor "$sC" "$hC" "$fC" "$pC" --dry-run)
out2=$(run_contributor "$sC" "$hC" "$fC" "$pC" --dry-run)
r1=$(contributor_report "$out1")
r2=$(contributor_report "$out2")
[ "$r1" = "$r2" ] || fail "caseC: repeated contributor reports differ\nfirst: <$r1>\nsecond: <$r2>"
echo "ok: caseC repeated contributor dry-runs are byte-identical"

[ -f "$contributor_lib" ] || fail "caseD: contributor-profile.js not found"
pD=$(build_path "$sA" bash jq python3 npm -- node bun codex hermes shellcheck gitleaks pre-commit gh)
# shellcheck disable=SC2016
"$node_bin" -e '
(async () => {
  const c = require(process.argv[1]);
  const root = process.argv[2];
  const env = Object.assign({}, process.env, { HOME: process.argv[3], LOCALAPPDATA: process.argv[3] + "/local", HERMES_HOME: process.argv[3] + "/local/hermes", HERMES_PY: process.argv[3] + "/local/hermes/python", PATH: process.argv[4] });
  const render = async (platform) => c.reportLines(await c.buildReport({ repoRoot: root, env, platform }), { dryRun: true, derived: "setup" }).join("\n");
  const posix = await render("linux");
  for (const re of [/winget/, /%LOCALAPPDATA%/, /powercfg/]) {
    if (re.test(posix)) throw new Error("linux contributor guidance leaks Windows text " + re + "\n" + posix);
  }
  for (const want of [/install-himmel-codex\.sh/, /install-himmel-profile\.sh/, /\/handover-setup/]) {
    if (!want.test(posix)) throw new Error("linux contributor guidance misses " + want + "\n" + posix);
  }
  if (/CHECKLIST ONLY|powercfg/.test(posix)) throw new Error("contributor profile must not execute or dump machine hardening\n" + posix);
})().catch((e) => { console.error(e && e.message ? e.message : e); process.exit(1); });
' "$(winpath "$contributor_lib")" "$(winpath "$fA")" "$(winpath "$hA")" "$pD" \
  || fail "caseD: contributor guidance is not platform-correct"
echo "ok: caseD contributor lane guidance is platform-correct; hardening stays a pointer"

sE="$work/e-stub"; mkdir -p "$sE"
hE="$work/e-home"; mkdir -p "$hE"
fE="$work/e-fixture"; make_fixture "$fE"; touch "$fE/.himmel-dev"
rm -f "$fE/scripts/install/manifest.json"
pE="$work/e-profile.json"; profile_file "$pE"
set +e
out=$(run_contributor "$sE" "$hE" "$fE" "$pE"); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseE: a manifest-less contributor install must still exit 0 (got rc=$rc): $out"
grepq "$out" 'WARN: contributor dev profile unavailable' \
  || fail "caseE: manifest-less install must WARN the profile report was skipped: $out"
grepq "$out" 'manifest.json' \
  || fail "caseE: WARN must name the unreadable manifest.json: $out"
echo "ok: caseE manifest-less checkout installs rc=0 and WARNs the skipped profile"

sF="$work/f-stub"; mkdir -p "$sF"
hF="$work/f-home"; mkdir -p "$hF"
fF="$work/f-fixture"; make_fixture "$fF"; touch "$fF/.himmel-dev"
pF="$work/f-profile.json"; profile_file "$pF"
set +e
out=$(run_contributor "$sF" "$hF" "$fF" "$pF"); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseF: applied contributor install should succeed (got rc=$rc): $out"
fixtureBin="$hF/.local/bin"
[ -f "$fixtureBin/himmelctl.js" ] \
  || fail "caseF: himmelctl.js must be written into the fixture HIMMELCTL_BIN_DIR ($fixtureBin), not the real user bin: $out"
grepq "$(cat "$fixtureBin/himmelctl.js")" 'generated by himmelctl' \
  || fail "caseF: fixture launcher must carry the ownership marker"
[ -x "$fixtureBin/himmelctl" ] || fail "caseF: must write the executable himmelctl wrapper into the fixture bin: $out"
real_bin_after="$(snapshot_real_bin)"
[ "$real_bin_after" = "$real_bin_before" ] \
  || fail "caseF: applied install leaked/overwrote launchers in the real user bin (before=<$real_bin_before> after=<$real_bin_after>)"
echo "ok: caseF applied install writes launchers only into the fixture HIMMELCTL_BIN_DIR (no real-home leak)"

sG="$work/g-stub"; mkdir -p "$sG"
hG="$work/g-home"; mkdir -p "$hG"
fG="$work/g-fixture"; make_fixture "$fG"
rm -f "$fG/scripts/setup.sh"
pG="$work/g-profile.json"; profile_file "$pG"
stampG="$work/G-ADOPT-RAN"
cat > "$fG/scripts/adopt.sh" <<STUB
#!/usr/bin/env bash
printf 'ran\n' > '$(winpath "$stampG")'
exit 0
STUB
chmod +x "$fG/scripts/adopt.sh"
set +e
out=$(run_contributor "$sG" "$hG" "$fG" "$pG"); rc=$?
set -e
[ "$rc" -eq 1 ] || fail "caseG: devOverlay:true --from-profile outside a checkout should exit 1 (got rc=$rc): $out"
grepq "$out" -F -- '--contribute requires a himmel checkout' \
  || fail "caseG: expected the clear checkout-validity error (got: $out)"
[ ! -e "$stampG" ] \
  || fail "caseG: adopt.sh must NOT run before the devOverlay checkout gate fires (got: $out)"
echo "ok: caseG a devOverlay:true --from-profile outside a himmel checkout fails BEFORE adopt.sh runs"

sH="$work/h-stub"; mkdir -p "$sH"
hH="$work/h-home"; mkdir -p "$hH"
fH="$work/h-fixture"; make_fixture "$fH"
rm -f "$fH/scripts/setup.sh"
cacheH="$work/h-cache"; mkdir -p "$cacheH"
pH=$(build_path "$sH" bash jq python3 npm -- node bun codex hermes shellcheck gitleaks pre-commit gh)
make_git_stub "$sH" "$fH"
set +e
outH=$(PATH="$pH" HOME="$hH" USERPROFILE="$(winpath "$hH")" LOCALAPPDATA="$(winpath "$hH/local")" \
  HERMES_HOME="$(winpath "$hH/local/hermes")" HERMES_PY="$(winpath "$hH/local/hermes/python")" \
  HIMMELCTL_INTERACTIVE=1 HIMMELCTL_REPO_ROOT="$(winpath "$fH")" \
  HIMMELCTL_CACHE_DIR="$(winpath "$cacheH")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheH")-luna-config.json" \
  HIMMELCTL_BIN_DIR="$(winpath "$hH/.local/bin")" \
  "$node_bin" "$wizard" install --contribute <<'STDIN' 2>&1
starter
project
none
inline
lean
none
no
STDIN
); rcH=$?
set -e
[ "$rcH" -eq 1 ] || fail "caseH: interactive --contribute outside a checkout should exit 1 (got rc=$rcH): $outH"
grepq "$outH" -F -- '--contribute requires a himmel checkout' \
  || fail "caseH: expected the clear checkout-validity error (got: $outH)"
grepq "$outH" -F -- '? profile ' \
  && fail "caseH: the question engine must never start (saw the 'profile' question header): $outH"
[ ! -e "$cacheH/install-profile.json" ] \
  || fail "caseH: an invalid --contribute must never persist a devOverlay:true cache"
echo "ok: caseH interactive --contribute outside a himmel checkout fails before any question or cache write"

echo "PASS: test-wizard-contributor-profile.sh (9 cases)"
