#!/usr/bin/env bash
# test-wizard-questions.sh: hermetic tests for the install wizard's question engine and answer schema/cache.

set -euo pipefail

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

work=$(mktemp -d)
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

questions_cwd="$work/suite-cwd"; mkdir -p "$questions_cwd"; cd "$questions_cwd"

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
  printf '#!/usr/bin/env bash\necho "2.1.357 (Claude Code)"\n' > "$_stub/claude"
  chmod +x "$_stub/claude"
  local _scrubbed="$PATH"
  if [ "${#_absent[@]}" -gt 0 ]; then
    _scrubbed=$(scrub_path "$PATH" "${_absent[@]}")
  fi
  printf '%s:%s' "$_stub" "$_scrubbed"
}

count_questions() { printf '%s' "$1" | grep -cE '^\? .*\[' || true; }

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

stub1="$work/case1"; mkdir -p "$stub1"
c1path=$(build_path "$stub1" bash jq python3 npm -- )
h1="$work/h1"; mkdir -p "$h1"
set +e
out=$(PATH="$c1path" HOME="$h1" USERPROFILE="$(winpath "$h1")" HIMMELCTL_CACHE_DIR="$(winpath "$h1.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h1.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      "$node_bin" "$wizard" install 2>&1 <<INPUT
starter
project
none
inline

no
INPUT
)
rc=$?
set -e
[ "$rc" -eq 0 ] || fail "case1: starter-profile run should succeed (got rc=$rc)"
qs=$(count_questions "$out")
[ "$qs" -eq 9 ] \
  || fail "case1: starter profile + vault=none should ask 6 main questions (pluginSet is no longer asked) + cadences + disarm-consent + himmel-guard = 9 (got $qs): $out"
grepq "$out" '"schemaVersion": 2' \
  || fail "case1: cache/summary should carry schemaVersion 2 (got: $out)"
grepq "$out" '"profile": "starter"' \
  || fail "case1: summary should show profile=starter (got: $out)"
grepq "$out" '"devOverlay": false' \
  || fail "case1: summary should show devOverlay=false (--contribute not passed) (got: $out)"
grepq "$out" '"role"' \
  && fail "case1: v2 answers must never carry a role field (got: $out)"
grepq "$out" '? scope \[' \
  || fail "case1: scope should be asked (universal now) (got: $out)"
grepq "$out" '"luna"' \
  && fail "case1: vault=none must not unlock/fabricate a luna section (got: $out)"
grepq "$out" '"bridge"' \
  && fail "case1: vault=none must not unlock/fabricate a bridge section (got: $out)"
grepq "$out" 'CR_REQUIRE_CROSS_MODEL cannot be satisfied' \
  || fail "case1: the lanes question should disclose the CR-floor consequence (got: $out)"
disclosure_before_prompt=$(printf '%s' "$out" | awk '
  /Claude-only, and CR_REQUIRE_CROSS_MODEL/ { seen = 1 }
  /^\? lanes \[/ { print (seen ? "yes" : "no"); exit }
')
[ "$disclosure_before_prompt" = "yes" ] \
  || fail "case1: the CR-floor disclosure must print BEFORE the lanes prompt, not after (got: $out)"
echo "ok: case1 starter profile -> 7 questions + summary profile=starter/devOverlay=false, no fabricated luna/bridge; CR-floor disclosure prints before lanes"

stub1n="$work/case1n"; mkdir -p "$stub1n"
c1npath=$(build_path "$stub1n" bash jq python3 npm -- )
h1n="$work/h1n"; mkdir -p "$h1n"
set +e
out=$(PATH="$c1npath" HOME="$h1n" USERPROFILE="$(winpath "$h1n")" HIMMELCTL_CACHE_DIR="$(winpath "$h1n.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h1n.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      HIMMEL_USER_SCOPE_INSTALL=0 "$node_bin" "$wizard" install 2>&1 <<INPUT
starter
none
inline

no
INPUT
)
rc=$?
set -e
[ "$rc" -eq 0 ] || fail "case1n: a new computer's run should succeed (got rc=$rc): $out"
grepq "$out" '? scope \[' && fail "case1n: a new computer must not be asked the scope: $out"
grepq "$out" '"scope": "project"' || fail "case1n: a new computer installs at project scope: $out"
echo "ok: case1n a new computer is not asked the scope"

stub2="$work/case2"; mkdir -p "$stub2"
c2path=$(build_path "$stub2" bash jq python3 npm -- )
h2="$work/h2"; mkdir -p "$h2"
set +e
outLuna=$(PATH="$c2path" HOME="$h2" USERPROFILE="$(winpath "$h2")" HIMMELCTL_CACHE_DIR="$(winpath "$h2.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h2.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      "$node_bin" "$wizard" install --dry-run 2>&1 <<< "luna"); rcLuna=$?
set -e
[ "$rcLuna" -eq 0 ] || fail "case2(luna): should succeed (got rc=$rcLuna): $outLuna"
grepq "$outLuna" -F '? vault [none|default-template|existing] (default: default-template)' \
  || fail "case2(luna): the luna preset should seed vault default=default-template (got: $outLuna)"
grepq "$outLuna" -F '? cadences —' \
  || fail "case2(luna): seeding a vault should unlock the cascading second-brain questions (got: $outLuna)"
grepq "$outLuna" '"profile": "luna"' \
  || fail "case2(luna): summary should record profile=luna (got: $outLuna)"

stub2b="$work/case2b"; mkdir -p "$stub2b"
c2bpath=$(build_path "$stub2b" bash jq python3 npm -- )
h2b="$work/h2b"; mkdir -p "$h2b"
set +e
outOp=$(PATH="$c2bpath" HOME="$h2b" USERPROFILE="$(winpath "$h2b")" HIMMELCTL_CACHE_DIR="$(winpath "$h2b.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h2b.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      "$node_bin" "$wizard" install --dry-run --contribute 2>&1 <<< "operator"); rcOp=$?
set -e
[ "$rcOp" -eq 0 ] || fail "case2(operator): should succeed (got rc=$rcOp): $outOp"
grepq "$outOp" -F '? vault [none|default-template|existing] (default: existing)' \
  || fail "case2(operator): should seed vault default=existing (got: $outOp)"
grepq "$outOp" -F '? handover [inline|external] (default: external)' \
  || fail "case2(operator): should seed handover default=external (got: $outOp)"
grepq "$outOp" -F '(default: yes)' \
  || fail "case2(operator): should seed alwaysOn default=yes (got: $outOp)"
grepq "$outOp" -F '? cadences — recurring scheduled jobs to arm now [pipeline,qmd,drift-fix,upstream-watch,security-audit,doctor,rollup,vault-stall,state-pulse,himmel-update|none] (default: pipeline,qmd)' \
  || fail "case2(operator): should seed cadences default=pipeline,qmd, offering the requires:'none' rows too (got: $outOp)"
grepq "$outOp" -F '? configure the telegram bridge (voice/text ingestion)? [off|on] (default: on)' \
  || fail "case2(operator): should seed bridge default=on (got: $outOp)"
adopter_profile_lib_w="$(winpath "$repo_root/scripts/himmelctl/lib/adopter-profile.js")"
bridge_persist_artifact=$("$node_bin" -e "process.stdout.write(require('$adopter_profile_lib_w').bridgePersistenceArtifact() || '')")
_needles=('? vault path' '? handover path' '? lanes' \
          'always-on machine' '? cadences —' \
          'Protected Health Information' \
          "personal/medical vault this machine's agents must never send" \
          'walk through secrets' \
          'configure the telegram bridge')
if [ -n "$bridge_persist_artifact" ]; then
  _needles+=('install bridge persistence now')
fi
for _needle in "${_needles[@]}"; do
  grepq "$outOp" -F "$_needle" \
    || fail "case2(operator): operator must still ask every question, not skip '$_needle' (got: $outOp)"
done
if [ -z "$bridge_persist_artifact" ]; then
  grepq "$outOp" -F 'has no installer for platform' \
    || fail "case2(operator): a platform with no bridge-persistence installer should print the skip notice instead of asking (got: $outOp)"
  grepq "$outOp" -F 'install bridge persistence now' \
    && fail "case2(operator): a platform with no bridge-persistence installer must NOT ask the consent prompt (got: $outOp)"
fi

stub2c="$work/case2c"; mkdir -p "$stub2c"
c2cpath=$(build_path "$stub2c" bash jq python3 npm -- )
h2c="$work/h2c"; mkdir -p "$h2c"
set +e
outCustom=$(PATH="$c2cpath" HOME="$h2c" USERPROFILE="$(winpath "$h2c")" HIMMELCTL_CACHE_DIR="$(winpath "$h2c.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h2c.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      "$node_bin" "$wizard" install --dry-run 2>&1 <<< "custom"); rcCustom=$?
set -e
[ "$rcCustom" -eq 0 ] || fail "case2(custom): should succeed (got rc=$rcCustom): $outCustom"
grepq "$outCustom" -F '? vault [none|default-template|existing] (default: none)' \
  || fail "case2(custom): custom keeps today's plain vault default=none, no seeding (got: $outCustom)"
grepq "$outCustom" -F '? handover [inline|external] (default: inline)' \
  || fail "case2(custom): custom keeps the plain handover default=inline (got: $outCustom)"
echo "ok: case2 profile presets seed defaults (luna/operator) without ever skipping a question; custom keeps plain defaults"

stub3="$work/case3"; mkdir -p "$stub3"
c3path=$(build_path "$stub3" bash jq python3 npm -- )
h3="$work/h3"; mkdir -p "$h3"
set +e
out=$(PATH="$c3path" HOME="$h3" USERPROFILE="$(winpath "$h3")" HIMMELCTL_CACHE_DIR="$(winpath "$h3.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h3.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      "$node_bin" "$wizard" install 2>&1 <<INPUT
bogus
starter
project
none
inline
INPUT
)
rc=$?
set -e
[ "$rc" -eq 0 ] || fail "case3: invalid-then-valid run should succeed (got rc=$rc)"
reprompts=$(printf '%s' "$out" | grep -cE '^\? profile \[' || true)
[ "$reprompts" -eq 2 ] \
  || fail "case3: profile header should appear twice (invalid then accept) (got $reprompts): $out"
echo "ok: case3 invalid enum -> profile re-prompted once then accepted"

stub4="$work/case4"; mkdir -p "$stub4"
c4path=$(build_path "$stub4" bash jq python3 npm -- )
h4="$work/h4"; mkdir -p "$h4"
set +e
out=$(PATH="$c4path" HOME="$h4" USERPROFILE="$(winpath "$h4")" HIMMELCTL_CACHE_DIR="$(winpath "$h4.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h4.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      "$node_bin" "$wizard" install </dev/null 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "case4: non-interactive no-profile should exit non-zero (got $rc)"
grepq "$out" 'requires --from-profile' \
  || fail "case4: should print a --from-profile hint (got: $out)"
grepq "$out" -E '^\? ' \
  && fail "case4: non-interactive refuse must NOT start the question engine (got: $out)"
echo "ok: case4 non-interactive no profile -> refuse + message, no hang, no question printed"

stub5="$work/case5"; mkdir -p "$stub5"
c5path=$(build_path "$stub5" bash git jq python3 npm -- )
h5="$work/h5"; mkdir -p "$h5"
cache5_posix="$work/case5-cache"; mkdir -p "$cache5_posix"
cache5_node=$(winpath "$cache5_posix")
fixture5="$work/case5-fixture"; mkdir -p "$fixture5/scripts"
printf '#!/usr/bin/env bash\necho adopt-started\n' > "$fixture5/scripts/adopt.sh"
chmod +x "$fixture5/scripts/adopt.sh"
printf '%s\n' '[["[?] lanes ", "none"],["Proceed[?]", "y"]]' > "$work/case5-rules.json"
env -i PATH="$c5path" HOME="$h5" USERPROFILE="$(winpath "$h5")" TMPDIR="$work" \
    HIMMEL_USER_SCOPE_INSTALL=1 HIMMELCTL_INTERACTIVE=1 HIMMELCTL_UI_HANDOFF=0 HIMMELCTL_BASH=bash HIMMELCTL_REPO_ROOT="$(winpath "$fixture5")" \
    HIMMELCTL_CACHE_DIR="$cache5_node" HIMMEL_LUNA_CONFIG_PATH="$cache5_node-luna-config.json" \
    HIMMELCTL_BIN_DIR="$HIMMELCTL_BIN_DIR" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_SECRETS_KEYRING=off \
    HIMMEL_PROVENANCE_DIR="$work/prov5" HIMMEL_CONFIG_AUDIT_ENV_FILE="$work/no-dotenv5" \
    python3 "$repo_root/scripts/himmelctl/test/pty-drive.py" "$work/case5-log" "$work/case5-rules.json" -- "$node_bin" "$wizard" install \
    || fail "case5: confirmed install should succeed"
grep -qF 'Proceed? [Y/n]' "$work/case5-log" || fail "case5: expected the confirmation prompt"
grep -qF 'adopt-started' "$work/case5-log" || fail "case5: confirmed install should run adopt"
cachefile="$cache5_posix/install-profile.json"
[ -f "$cachefile" ] || fail "case5: cache file should be written (expected $cachefile)"
cache_body=$(cat "$cachefile")
grepq "$cache_body" '"schemaVersion": 2' \
  || fail "case5: cache should record schemaVersion 2 (got: $cache_body)"
grepq "$cache_body" '"profile": "starter"' \
  || fail "case5: cache should record profile=starter (got: $cache_body)"
grepq "$cache_body" '"devOverlay": false' \
  || fail "case5: cache should record devOverlay=false (got: $cache_body)"
if grepq "$cache_body" '"tier"'; then
  fail "case5: cache must NOT carry the dropped tier placeholder (got: $cache_body)"
fi
grepq "$cache_body" '"lanes": \[\]' \
  || fail "case5: cache should record the answered empty lane set (got: $cache_body)"
grepq "$cache_body" '"alwaysOn": false' \
  || fail "case5: cache should record the answered alwaysOn=no (got: $cache_body)"
grepq "$cache_body" '"channel": "pre"' \
  || fail "case5: a new adopter's cache should default channel=pre (got: $cache_body)"
set +e
out_b=$(PATH="$c5path" HOME="$h5" USERPROFILE="$(winpath "$h5")" HIMMELCTL_CACHE_DIR="$(winpath "$h5.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h5.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
        HIMMELCTL_REPO_ROOT="$(winpath "$fixture5")" \
        "$node_bin" "$wizard" install --from-profile "$(winpath "$cachefile")" \
        </dev/null 2>&1); rc_b=$?
set -e
[ "$rc_b" -eq 0 ] || fail "case5: --from-profile should succeed (got rc=$rc_b): $out_b"
prompts=$(printf '%s' "$out_b" | grep -cE '^\? ' || true)
[ "$prompts" -eq 0 ] \
  || fail "case5: --from-profile must ask ZERO questions (got $prompts): $out_b"
json_b=$(printf '%s' "$out_b" | sed -n '/^{/,/^}/p')
[ "$json_b" = "$cache_body" ] \
  || fail "case5: --from-profile should reproduce the cache byte-stable
got:      <$json_b>
expected: <$cache_body>"
echo "ok: case5 interactive writes v2 cache; --from-profile round-trips byte-stable, zero prompts"

stub5b="$work/case5b"; mkdir -p "$stub5b"
c5bpath=$(build_path "$stub5b" bash jq python3 npm -- )
h5b="$work/h5b"; mkdir -p "$h5b"
fixture5b="$work/case5b-fixture"; mkdir -p "$fixture5b/scripts"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fixture5b/scripts/adopt.sh"
chmod +x "$fixture5b/scripts/adopt.sh"
profile5b="$work/case5b-profile.json"
cat > "$profile5b" <<JSON
{"schemaVersion":2,"profile":"starter","devOverlay":false,"scope":"project","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false,"channel":"stable"}
JSON
set +e
out_5b=$(PATH="$c5bpath" HOME="$h5b" USERPROFILE="$(winpath "$h5b")" HIMMELCTL_CACHE_DIR="$(winpath "$h5b.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h5b.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
        HIMMELCTL_REPO_ROOT="$(winpath "$fixture5b")" \
        "$node_bin" "$wizard" install --from-profile "$(winpath "$profile5b")" \
        </dev/null 2>&1); rc_5b=$?
set -e
[ "$rc_5b" -eq 0 ] || fail "case5b: --from-profile with an explicit channel should succeed (got rc=$rc_5b): $out_5b"
cachefile5b="$h5b.himmelctl-cache/install-profile.json"
[ -f "$cachefile5b" ] || fail "case5b: cache file should be written (expected $cachefile5b)"
cache_body_5b=$(cat "$cachefile5b")
grepq "$cache_body_5b" '"channel": "stable"' \
  || fail "case5b: an existing channel:stable must survive the replay unchanged (got: $cache_body_5b)"
echo "ok: case5b --from-profile with an existing channel value never coerces it to the default"

stub5c="$work/case5c"; mkdir -p "$stub5c"
c5cpath=$(build_path "$stub5c" bash jq python3 npm -- )
h5c="$work/h5c"; mkdir -p "$h5c"
fixture5c="$work/case5c-fixture"; mkdir -p "$fixture5c/scripts"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fixture5c/scripts/adopt.sh"
chmod +x "$fixture5c/scripts/adopt.sh"
cachedir5c="$h5c.himmelctl-cache"; mkdir -p "$cachedir5c"
cat > "$cachedir5c/install-profile.json" <<JSON
{"schemaVersion":2,"profile":"starter","devOverlay":false,"scope":"project","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false}
JSON
profile5c="$work/case5c-profile.json"
cat > "$profile5c" <<JSON
{"schemaVersion":2,"profile":"starter","devOverlay":false,"scope":"project","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false}
JSON
set +e
out_5c=$(PATH="$c5cpath" HOME="$h5c" USERPROFILE="$(winpath "$h5c")" HIMMELCTL_CACHE_DIR="$(winpath "$cachedir5c")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cachedir5c/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
        HIMMELCTL_REPO_ROOT="$(winpath "$fixture5c")" \
        "$node_bin" "$wizard" install --from-profile "$(winpath "$profile5c")" \
        </dev/null 2>&1); rc_5c=$?
set -e
[ "$rc_5c" -eq 0 ] || fail "case5c: --from-profile on an existing station should succeed (got rc=$rc_5c): $out_5c"
cachefile5c="$cachedir5c/install-profile.json"
cache_body_5c=$(cat "$cachefile5c")
if grepq "$cache_body_5c" '"channel"'; then
  fail "case5c: an existing station's channel-less re-install must not gain a channel key (got: $cache_body_5c)"
fi
echo "ok: case5c an existing station's channel-less --from-profile re-install is never coerced to the default"

stub5d="$work/case5d"; mkdir -p "$stub5d"
c5dpath=$(build_path "$stub5d" bash jq python3 npm -- )
h5d="$work/h5d"; mkdir -p "$h5d"
fixture5d="$work/case5d-fixture"; mkdir -p "$fixture5d/scripts"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fixture5d/scripts/adopt.sh"
chmod +x "$fixture5d/scripts/adopt.sh"
cachedir5d="$h5d.himmelctl-cache"; mkdir -p "$cachedir5d"
cat > "$cachedir5d/install-profile.json" <<JSON
{"schemaVersion":2,"profile":"starter","devOverlay":false,"scope":"project","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false,"channel":"stable"}
JSON
profile5d="$work/case5d-profile.json"
cat > "$profile5d" <<JSON
{"schemaVersion":2,"profile":"starter","devOverlay":false,"scope":"project","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false}
JSON
set +e
out_5d=$(PATH="$c5dpath" HOME="$h5d" USERPROFILE="$(winpath "$h5d")" HIMMELCTL_CACHE_DIR="$(winpath "$cachedir5d")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cachedir5d/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
        HIMMELCTL_REPO_ROOT="$(winpath "$fixture5d")" \
        "$node_bin" "$wizard" install --from-profile "$(winpath "$profile5d")" \
        </dev/null 2>&1); rc_5d=$?
set -e
[ "$rc_5d" -eq 0 ] || fail "case5d: --from-profile on an existing stable-channel station should succeed (got rc=$rc_5d): $out_5d"
cachefile5d="$cachedir5d/install-profile.json"
cache_body_5d=$(cat "$cachefile5d")
grepq "$cache_body_5d" '"channel": "stable"' \
  || fail "case5d: a channel-less re-install must carry the existing station's channel forward, not drop it (got: $cache_body_5d)"
echo "ok: case5d an existing station's cached channel survives a channel-less --from-profile re-install"

stub6="$work/case6"; mkdir -p "$stub6"
c6path=$(build_path "$stub6" bash jq python3 npm -- )
h6="$work/h6"; mkdir -p "$h6"
bad="$work/bad-profile.json"
cat > "$bad" <<JSON
{"schemaVersion":2,"devOverlay":false,"tier":"standard","scope":"project","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"alwaysOn":false}
JSON
set +e
out=$(PATH="$c6path" HOME="$h6" USERPROFILE="$(winpath "$h6")" HIMMELCTL_CACHE_DIR="$(winpath "$h6.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h6.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      "$node_bin" "$wizard" install --from-profile "$(winpath "$bad")" \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "case6: missing-profile v2 cache should exit non-zero (got $rc)"
grepq "$out" -i "field 'profile'" \
  || fail "case6: should name the missing profile field (got: $out)"
grepq "$out" -E '^\? ' \
  && fail "case6: missing-profile cache must NOT start the question engine (got: $out)"
echo "ok: case6a --from-profile missing profile -> non-zero + message, no hang"

badVer="$work/bad-schemaversion.json"
cat > "$badVer" <<JSON
{"schemaVersion":3,"profile":"custom","devOverlay":false,"tier":"standard","scope":"project","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"alwaysOn":false}
JSON
set +e
outVer=$(PATH="$c6path" HOME="$h6" USERPROFILE="$(winpath "$h6")" HIMMELCTL_CACHE_DIR="$(winpath "$h6.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h6.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      "$node_bin" "$wizard" install --from-profile "$(winpath "$badVer")" \
      </dev/null 2>&1); rcVer=$?
set -e
[ "$rcVer" -ne 0 ] || fail "case6b: unknown schemaVersion should exit non-zero (got $rcVer)"
grepq "$outVer" -i "field 'schemaVersion'" \
  || fail "case6b: should name the bad schemaVersion field (got: $outVer)"
echo "ok: case6b --from-profile with an unknown schemaVersion -> non-zero + message naming the field"

fullV2="$work/v2-pluginset-full.json"
cat > "$fullV2" <<JSON
{"schemaVersion":2,"profile":"custom","devOverlay":false,"tier":"standard","scope":"project","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"full","lanes":[],"alwaysOn":false}
JSON
set +e
outFullV2=$(PATH="$c6path" HOME="$h6" USERPROFILE="$(winpath "$h6")" HIMMELCTL_CACHE_DIR="$(winpath "$h6.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h6.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      "$node_bin" "$wizard" install --from-profile "$(winpath "$fullV2")" \
      </dev/null 2>&1); rcFullV2=$?
set -e
[ "$rcFullV2" -eq 2 ] || fail "case6c: v2 profile with pluginSet=full should exit 2 (got $rcFullV2): $outFullV2"
grepq "$outFullV2" -i "field 'pluginSet'" \
  || fail "case6c: should name the pluginSet field (got: $outFullV2)"
echo "ok: case6c --from-profile v2 with pluginSet=full -> exit 2 + message naming pluginSet"

fixture6d="$work/case6d-fixture"; mkdir -p "$fixture6d/scripts"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fixture6d/scripts/adopt.sh"
chmod +x "$fixture6d/scripts/adopt.sh"

vaultCadence="$work/vault-cadence-conflict.json"
cat > "$vaultCadence" <<JSON
{"schemaVersion":2,"profile":"custom","devOverlay":false,"tier":"standard","scope":"project","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false,"cadences":{"pipeline":"armed"}}
JSON
set +e
outVaultCadence=$(PATH="$c6path" HOME="$h6" USERPROFILE="$(winpath "$h6")" HIMMELCTL_CACHE_DIR="$(winpath "$h6.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h6.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixture6d")" \
      "$node_bin" "$wizard" install --from-profile "$(winpath "$vaultCadence")" \
      </dev/null 2>&1); rcVaultCadence=$?
set -e
[ "$rcVaultCadence" -eq 2 ] || fail "case6d: vault=none + cadences.pipeline=armed should exit 2 (got $rcVaultCadence): $outVaultCadence"
grepq "$outVaultCadence" -F -- 'pipeline' \
  || fail "case6d: should name the offending cadence id 'pipeline' (got: $outVaultCadence)"
grepq "$outVaultCadence" -i "vault" \
  || fail "case6d: should name the unmet vault requirement (got: $outVaultCadence)"
echo "ok: case6d --from-profile with a requires:vault cadence armed while vault.mode=none -> exit 2 naming the cadence and vault"

emptyCadences="$work/empty-cadences.json"
cat > "$emptyCadences" <<JSON
{"schemaVersion":2,"profile":"custom","devOverlay":false,"tier":"standard","scope":"project","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false,"cadences":{}}
JSON
set +e
outEmptyCadences=$(PATH="$c6path" HOME="$h6" USERPROFILE="$(winpath "$h6")" HIMMELCTL_CACHE_DIR="$(winpath "$h6.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h6.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixture6d")" \
      "$node_bin" "$wizard" install --from-profile "$(winpath "$emptyCadences")" \
      </dev/null 2>&1); rcEmptyCadences=$?
set -e
[ "$rcEmptyCadences" -eq 2 ] || fail "case6e: an empty cadences:{} should exit 2 (got $rcEmptyCadences): $outEmptyCadences"
grepq "$outEmptyCadences" -F -- "field 'cadences'" \
  || fail "case6e: should name the 'cadences' field (got: $outEmptyCadences)"
echo "ok: case6e --from-profile with an empty cadences:{} -> exit 2 naming the field"

stub7="$work/case7"; mkdir -p "$stub7"
c7path=$(build_path "$stub7" bash jq python3 npm -- )
h7="$work/h7"; mkdir -p "$h7"
set +e
out=$(PATH="$c7path" HOME="$h7" USERPROFILE="$(winpath "$h7")" HIMMELCTL_CACHE_DIR="$(winpath "$h7.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h7.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      "$node_bin" "$wizard" install --contribute 2>&1 <<INPUT
starter
project
none
inline
none
no
INPUT
)
rc=$?
set -e
[ "$rc" -eq 0 ] || fail "case7: --contribute run should succeed (got rc=$rc): $out"
qs=$(count_questions "$out")
[ "$qs" -eq 9 ] \
  || fail "case7: --contribute must not change the question count (baseline 9, pluginSet no longer asked, got $qs): $out"
grepq "$out" '"devOverlay": true' \
  || fail "case7: --contribute should record devOverlay=true (got: $out)"
grepq "$out" -iE '\? .*contribut' \
  && fail "case7: devOverlay must NEVER be its own question (got: $out)"
echo "ok: case7 --contribute sets devOverlay=true without asking a question or changing the question count"

stub8="$work/case8"; mkdir -p "$stub8"
c8path=$(build_path "$stub8" bash jq python3 npm -- )
h8="$work/h8"; mkdir -p "$h8"
set +e
out=$(PATH="$c8path" HOME="$h8" USERPROFILE="$(winpath "$h8")" HIMMELCTL_CACHE_DIR="$(winpath "$h8.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h8.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      "$node_bin" "$wizard" install --dry-run --default-scope user 2>&1 <<INPUT
starter

none
inline
INPUT
)
rc=$?
set -e
[ "$rc" -eq 0 ] || fail "case8: user-scope hint run should succeed (got rc=$rc): $out"
grepq "$out" -F '? scope [project|user] (default: user)' \
  || fail "case8: scope question should display user as its default (got: $out)"
grepq "$out" '"scope": "user"' \
  || fail "case8: accepting the scope default should record user (got: $out)"
grepq "$out" -E 'derived:.*adopt\.sh --profile core --scope user --with-qmd --with-bun$' \
  || fail "case8: accepted hint should derive the normal user-scope plan (got: $out)"
echo "ok: case8 --default-scope user -> confirmable scope default=user + normal derived plan"

stub9="$work/case9"; mkdir -p "$stub9"
c9path=$(build_path "$stub9" bash jq python3 npm -- )
h9="$work/h9"; mkdir -p "$h9"
set +e
out=$(PATH="$c9path" HOME="$h9" USERPROFILE="$(winpath "$h9")" HIMMELCTL_CACHE_DIR="$(winpath "$h9.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h9.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      "$node_bin" "$wizard" install 2>&1 <<INPUT
1
1
1
1
2
1
INPUT
)
rc=$?
set -e
[ "$rc" -eq 0 ] || fail "case9: numbered-answer run should succeed (got rc=$rc): $out"
grepq "$out" '"profile": "starter"' \
  || fail "case9: answering '1' for profile should record starter (got: $out)"
grepq "$out" '"hermes"' \
  || fail "case9: answering '2' for lanes (codex|hermes, default none) should record hermes (got: $out)"
grepq "$out" '"codex"' \
  && fail "case9: answering '2' for lanes should select ONLY hermes, not codex nor the empty default — proves the digit was parsed, not defaulted (got: $out)"
grepq "$out" '"alwaysOn": true' \
  || fail "case9: answering '1' for always-on (yes|no, default no) should record the NON-default true — proves the digit was parsed, not defaulted (got: $out)"
grepq "$out" -F '  1) starter (recommended — press Enter) —' \
  || fail "case9: the profile prompt must print a numbered menu with the default marked + help text (got: $out)"
grepq "$out" -F '  2) luna —' \
  || fail "case9: the profile prompt must list every option by number with help text (got: $out)"
echo "ok: case9 numbered option selection parses digits (proven via non-default picks) and prints the help menu"

wizard_src=$(cat "$wizard")
grepq "$wizard_src" -F -- '? does this vault handle Protected Health Information (PHI)? [yes|no] (default: no)\n> ' \
  || fail "case10: the PHI declaration prompt must keep its exact explicit yes/no wording, never a numbered menu"
grepq "$wizard_src" -F -- "? do you keep a personal/medical vault this machine's agents must never send to cloud backends? [yes|no] (default: no)\\n> " \
  || fail "case10: the personal/medical vault declaration prompt must keep its exact explicit yes/no wording, never a numbered menu"
grepq "$wizard_src" -F -- 'now (marks this vault PHI to every local guard that checks it; consented, --dry-run shows it) [yes|no] (default: no)\n> ' \
  || fail "case10: the .salus-marker consent prompt must keep its exact explicit yes/no wording, never a numbered menu"
# shellcheck disable=SC2016
grepq "$wizard_src" -F -- '`? disarm any existing cadence jobs now for: ${declinedIds.join(' \
  || fail "case10: the disarm-cadence consent prompt must keep its exact prefix wording, never a numbered menu"
grepq "$wizard_src" -F -- "(each unit's own disarm subcommand; consented, --dry-run shows it) [yes|no] (default: no)\\n> " \
  || fail "case10: the disarm-cadence consent prompt must keep its exact suffix wording, never a numbered menu"
# shellcheck disable=SC2016
grepq "$wizard_src" -F -- 'install bridge persistence now (${persistArtifact}; consented, --dry-run shows it) [yes|no] (default: no)\n> ' \
  || fail "case10: the bridge-persistence consent prompt must keep its exact explicit yes/no wording, never a numbered menu"
ask_enum_body=$(awk '/^async function askEnum\(/{f=1} f{print; if (/^}/) exit}' "$wizard")
[ -n "$ask_enum_body" ] \
  || fail "case10: could not locate askEnum()'s function body in bin.js — has it been renamed?"
grepq "$ask_enum_body" '\[0-9\]' \
  && fail "case10: askEnum() must NOT accept a bare numeric index — that would let a digit silently satisfy a consent/PHI prompt (got: $ask_enum_body)"
echo "ok: case10 PHI/consent prompts are untouched by the numbered-menu conversion, and askEnum() itself accepts no bare digit"


stub12="$work/case12"; mkdir -p "$stub12"
c12path=$(build_path "$stub12" bash jq python3 npm -- )
h12="$work/h12"; mkdir -p "$h12"
set +e
out12=$(PATH="$c12path" HOME="$h12" USERPROFILE="$(winpath "$h12")" HIMMELCTL_CACHE_DIR="$(winpath "$h12.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$h12.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      "$node_bin" "$wizard" install --dry-run 2>&1 <<< "$(printf 'custom\n\ndefault-template\n\n\nnone\n\n\nnone\n\n\n\non\n\n')"); rc12=$?
set -e
[ "$rc12" -eq 0 ] || fail "case12: bridge=on run should succeed (got rc=$rc12): $out12"
for _gone in '? bridge .env path' '? whisper CLI path' '? whisper model' '"envPath"' '"whisperCli"' '"whisperModel"'; do
  grepq "$out12" -F "$_gone" \
    && fail "case12: bridge=on must not ask for or record '$_gone' — the bridge does not use it (got: $out12)"
done
grepq "$out12" -F 'DRY: bridge config -> enabled=true' \
  || fail "case12: the run should have turned the bridge on (got: $out12)"
echo "ok: case12 bridge=on asks for no .env path, speech program or model"

echo "PASS"
