#!/usr/bin/env bash
# Platform guard: bash + node + jq.
# test-luna-config-migration.sh: `himmelctl install` tolerates an unknown key in ~/.himmel/config.json and migrates a legacy config.
set -u

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_hermetic-home.sh
. "$here/_hermetic-home.sh"
repo="$(cd "$here/../../.." && pwd)"
wizard="$repo/scripts/himmelctl/bin.js"
lunacfg="$(winpath "$repo/scripts/himmelctl/lib/luna-config.js")"
fails=0
passes=0
check() {
    if [ "$2" = "$3" ]; then passes=$((passes + 1)); echo "ok - $1"
    else fails=$((fails + 1)); echo "FAIL - $1: [$2] != [$3]"; fi
}

node_bin="$(command -v node || true)"
if [ -z "$node_bin" ]; then echo "SKIP - node not installed"; exit 0; fi
command -v jq >/dev/null 2>&1 || { echo "SKIP - jq not installed"; exit 0; }

work_raw=$(mktemp -d "${TMPDIR:-/tmp}/luna-cfg-mig.XXXXXX") || { echo "FAIL: mktemp" >&2; exit 1; }
trap '[ -n "${work_raw:-}" ] && [ -d "$work_raw" ] && rm -rf "$work_raw"' EXIT
# shellcheck source=../../lib/canon-path.sh
. "$repo/scripts/lib/canon-path.sh"
work=$(canon_path_native "$work_raw") || { echo "FAIL: canon $work_raw" >&2; exit 1; }

if command -v sha256sum >/dev/null 2>&1; then
  _sha256() { sha256sum "$1" | cut -d' ' -f1; }
elif command -v shasum >/dev/null 2>&1; then
  _sha256() { shasum -a 256 "$1" | cut -d' ' -f1; }
else
  echo "FAIL: sha256sum or shasum required" >&2
  exit 1
fi
sha() { if [ -e "$1" ]; then _sha256 "$1"; else echo absent; fi; }

clone="$work/clone"
mkdir -p "$clone/scripts/lanes" "$clone/scripts/machine-setup" "$clone/scripts/lib"
printf '#!/usr/bin/env bash\nexit 0\n' > "$clone/scripts/adopt.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$clone/scripts/setup.sh"
chmod +x "$clone/scripts/adopt.sh" "$clone/scripts/setup.sh"
printf '{ "plugins": [] }\n' > "$clone/scripts/machine-setup/full-plugin-enable.json"
cp "$repo/scripts/lanes/lanes.json" "$clone/scripts/lanes/lanes.json"
cp "$repo/scripts/lib/ensure-workspace-trust.sh" "$clone/scripts/lib/"

new_home() { local h="$work/$1"; mkdir -p "$h/.himmel"; echo "$h"; }

run_install() {
    local home="$1"; shift
    ( cd "$clone" && env -u HIMMEL_PROVENANCE_IID -u DRY_RUN \
        HOME="$home" USERPROFILE="$(winpath "$home")" \
        HIMMEL_PROVENANCE_DIR="$(winpath "$home/prov")" \
        HIMMELCTL_CACHE_DIR="$(winpath "$home/himmelctl-cache")" \
        HIMMEL_LUNA_CONFIG_PATH="$(winpath "$home/.himmel/config.json")" \
        HIMMELCTL_BIN_DIR="$(winpath "$home/bin")" \
        HIMMELCTL_INTERACTIVE=0 HIMMELCTL_REPO_ROOT="$(winpath "$clone")" \
        "$node_bin" "$wizard" install --scope user "$@" </dev/null 2>&1 )
}

validates() {
    "$node_bin" -e "
const l=require(process.argv[1]);
const e=l.validateConfig(JSON.parse(require('fs').readFileSync(process.argv[2],'utf8')));
console.log(e.length===0?'valid':'invalid: '+e.join('; '));" "$lunacfg" "$(winpath "$1")"
}

nbak() { find "$1/.himmel" -maxdepth 1 -name 'config.json.bak-*' 2>/dev/null | wc -l | tr -d ' '; }  # gnu-ok: BSD find supports -maxdepth
nlines() { printf '%s\n' "$1" | grep -c "$2"; }

FULL='{"version":1,"luna":{"vaultPath":"/u/vault","cadence":{"enabled":true,"schedules":{"fetchHealth":{"time":"05:15"},"harvest":{"time":"06:00"},"synthesize":{"time":"07:00"},"health":{"time":"08:00","day":"MON"}},"models":{"harvest":"opus","synthesize":"opus","health":"sonnet"}},"phi":{"declared":true}},"bridge":{"enabled":true,"envPath":"/u/env","whisper":{"cli":"/u/whisper","model":"ggml-base.bin"}}}'
mk() { printf '%s\n' "$2" > "$1/.himmel/config.json"; }

hE=$(new_home e); mk "$hE" "$FULL"
before=$(sha "$hE/.himmel/config.json")
outE=$(run_install "$hE"); rcE=$?
check "e valid file: rc" "$rcE" "0"
check "e valid file: byte-identical" "$(sha "$hE/.himmel/config.json")" "$before"
check "e valid file: no backup" "$(nbak "$hE")" "0"
check "e valid file: no migrated line" "$(nlines "$outE" 'migrated ~/.himmel/config.json')" "0"
check "e valid file: no unknown-key warning" "$(nlines "$outE" 'WARN.*does not manage')" "0"
[ "$rcE" -eq 0 ] || echo "note: $outE"

UNK=$(printf '%s' "$FULL" | jq -c '. + {userKey:"keep-me"} | .luna.note = {"a":[1,2]} | .bridge.whisper.extra = 7')
hA=$(new_home a); mk "$hA" "$UNK"
before=$(sha "$hA/.himmel/config.json")
outA=$(run_install "$hA"); rcA=$?
check "a unknown keys: rc" "$rcA" "0"
check "a unknown keys: file byte-identical (nothing else changed)" "$(sha "$hA/.himmel/config.json")" "$before"
check "a unknown keys: exactly one warning" "$(nlines "$outA" 'WARN.*does not manage')" "1"
check "a unknown keys: the warning names every unknown path" \
    "$(printf '%s\n' "$outA" | grep 'does not manage' | grep 'userKey' | grep 'luna\.note' | grep -c 'bridge\.whisper\.extra')" "1"
check "a unknown keys: no backup, nothing migrated" "$(nbak "$hA")" "0"
[ "$rcA" -eq 0 ] || echo "note: $outA"

UNK2=$(printf '%s' "$UNK" | jq -c 'del(.bridge.whisper.model)')
hA2=$(new_home a2); mk "$hA2" "$UNK2"
outA2=$(run_install "$hA2"); rcA2=$?
check "a2 unknown+missing: rc" "$rcA2" "0"
check "a2 unknown+missing: userKey survives" "$(jq -r '.userKey' "$hA2/.himmel/config.json")" "keep-me"
check "a2 unknown+missing: nested unknowns survive" "$(jq -c '[.luna.note, .bridge.whisper.extra]' "$hA2/.himmel/config.json")" '[{"a":[1,2]},7]'
check "a2 unknown+missing: valid afterwards" "$(validates "$hA2/.himmel/config.json")" "valid"
check "a2 unknown+missing: still one warning" "$(nlines "$outA2" 'WARN.*does not manage')" "1"

migrate_case() {
    local name="$1" fixture="$2" want="$3" jqx="$4" wantv="$5"
    local h; h=$(new_home "b-$name"); mk "$h" "$fixture"
    local orig="$work/b-$name.orig"; cp "$h/.himmel/config.json" "$orig"
    local out rc
    out=$(run_install "$h"); rc=$?
    check "b/$name: rc" "$rc" "0"
    [ "$rc" -eq 0 ] || echo "note: $out"
    check "b/$name: valid v1 afterwards" "$(validates "$h/.himmel/config.json")" "valid"
    check "b/$name: every user value kept" "$(jq -c "$jqx" "$h/.himmel/config.json")" "$wantv"
    check "b/$name: one line per filled field" "$(nlines "$out" 'migrated ~/.himmel/config.json')" "$want"
    check "b/$name: exactly one backup" "$(nbak "$h")" "1"
    local bak; bak=$(find "$h/.himmel" -maxdepth 1 -name 'config.json.bak-*' | head -1)  # gnu-ok: BSD find supports -maxdepth
    check "b/$name: the backup is byte-exact" "$(sha "$bak")" "$(sha "$orig")"
    check "b/$name: the ledger records the config rewrite with a backup" \
        "$(jq -rs '[.[] | select(.kind=="json-key" and .op=="replace" and (.path|endswith("config.json")))] | length >= 1' "$h/prov/provenance.jsonl" 2>/dev/null)" "true"
    check "b/$name: the ledger backup of the pre-image exists" \
        "$(find "$h/prov/provenance-backups" -type f 2>/dev/null | wc -l | tr -d ' ' | awk '{print ($1>=1)?"yes":"no"}')" "yes"
    local sha1 ledn; sha1=$(sha "$h/.himmel/config.json"); ledn=$(jq -rs 'length' "$h/prov/provenance.jsonl" 2>/dev/null)
    local out2 rc2
    out2=$(run_install "$h"); rc2=$?
    check "c/$name: second run rc" "$rc2" "0"
    check "c/$name: second run leaves the file byte-identical" "$(sha "$h/.himmel/config.json")" "$sha1"
    check "c/$name: second run takes no second backup" "$(nbak "$h")" "1"
    check "c/$name: second run migrates nothing" "$(nlines "$out2" 'migrated ~/.himmel/config.json')" "0"
    check "c/$name: second run records no config row" \
        "$(jq -rs '[.[] | select(.kind=="json-key" and (.path|endswith("config.json")))] | length' "$h/prov/provenance.jsonl" 2>/dev/null)" \
        "$(jq -rs --argjson n "$ledn" '[.[0:$n][] | select(.kind=="json-key" and (.path|endswith("config.json")))] | length' "$h/prov/provenance.jsonl" 2>/dev/null)"
}

USERV='[.luna.vaultPath,.luna.cadence.enabled,.luna.cadence.models.harvest,.luna.phi.declared,.bridge.enabled,.bridge.envPath,.bridge.whisper.cli]'
USERV_WANT='["/u/vault",true,"opus",true,true,"/u/env",null]'

migrate_case leaves "$(printf '%s' "$FULL" | jq -c 'del(.version, .luna.cadence.models.synthesize, .luna.cadence.models.health, .bridge.whisper.model) | .bridge.whisper.cli = null')" 4 "$USERV" "$USERV_WANT"
migrate_case section "$(printf '%s' "$FULL" | jq -c 'del(.bridge.whisper)')" 2 '[.luna.vaultPath,.bridge.envPath,.bridge.whisper.cli,.bridge.whisper.model]' '["/u/vault","/u/env",null,"ggml-small.bin"]'
migrate_case sparse '{"version":1,"luna":{"vaultPath":"/u/vault"}}' 14 '[.luna.vaultPath,.luna.cadence.enabled,.bridge.enabled]' '["/u/vault",false,false]'
migrate_case sched "$(printf '%s' "$FULL" | jq -c 'del(.luna.cadence.schedules.health.time) | .bridge.whisper.cli = null')" 1 '[.luna.cadence.schedules.health.day, .luna.cadence.schedules.health.time, .luna.cadence.schedules.harvest.time]' '["MON","04:00","06:00"]'

hD=$(new_home d); printf '{ "luna": not json' > "$hD/.himmel/config.json"
before=$(sha "$hD/.himmel/config.json")
outD=$(run_install "$hD"); rcD=$?
check "d invalid JSON: install still refuses (rc non-zero)" "$([ "$rcD" -ne 0 ] && echo yes || echo no)" "yes"
check "d invalid JSON: file untouched" "$(sha "$hD/.himmel/config.json")" "$before"
check "d invalid JSON: no backup or temp file written" "$(find "$hD/.himmel" -maxdepth 1 -name 'config.json.*' | wc -l | tr -d ' ')" "0"  # gnu-ok: BSD find supports -maxdepth
check "d invalid JSON: names the file" "$([ "$(printf '%s\n' "$outD" | grep -c "$hD/.himmel/config.json")" -ge 1 ] && echo yes || echo no)" "yes"
check "d invalid JSON: a hand-fix command with the backup path" \
    "$(printf '%s\n' "$outD" | grep -c "hand-fix: cp .*config.json.hand-fix.bak")" "1"

hand_fix=$(printf '%s\n' "$outD" | sed -n 's/.*hand-fix: \(cp .*\), then re-run himmelctl.*/\1/p' | head -1)
check "d2 invalid JSON: a hand-fix command was printed" "$([ -n "$hand_fix" ] && echo yes || echo no)" "yes"
check "d2 invalid JSON: EDITOR with arguments splits into words" \
    "$(cd "$work" && EDITOR='echo --wait' bash -c "$hand_fix" 2>&1)" "--wait $hD/.himmel/config.json"
# shellcheck disable=SC2016  # the literal `${EDITOR:-vi}` is what the printed line must carry
check "d2 invalid JSON: the editor default is left to the shell" \
    "$(printf '%s\n' "$hand_fix" | grep -cF '${EDITOR:-vi} "')" "1"

hG=$(new_home g); mk "$hG" '{"version":1,"luna":{"vaultPath":"/u/vault"}}'
profG="$work/profG.json"
cat > "$profG" <<JSON
{
  "role": "adopter", "tier": "standard", "scope": "user",
  "vault": { "mode": "none", "path": "" },
  "handover": { "mode": "inline", "path": "" },
  "pluginSet": "lean", "lanes": [], "lanesMeaningful": true, "alwaysOn": false,
  "luna": { "phiDeclared": false },
  "bridge": { "enabled": false }
}
JSON
outG=$(run_install "$hG" --from-profile "$(winpath "$profG")"); rcG=$?
check "g wizard==default: rc" "$rcG" "0"
[ "$rcG" -eq 0 ] || echo "note: $outG"
check "g wizard==default: luna.phi.declared (answered false = the default) reads as a wizard answer" \
    "$(nlines "$outG" 'migrated ~/.himmel/config.json: luna.phi.declared = false (wizard answer)')" "1"
check "g wizard==default: bridge.enabled (answered false = the default) reads as a wizard answer" \
    "$(nlines "$outG" 'migrated ~/.himmel/config.json: bridge.enabled = false (wizard answer)')" "1"
check "g wizard==default: a field the wizard did not supply still reads as the default" \
    "$(nlines "$outG" 'migrated ~/.himmel/config.json: luna.cadence.enabled = false (default)')" "1"

hF=$(new_home f); mk "$hF" "$(printf '%s' "$FULL" | jq -c '.luna.cadence.enabled = "yes"')"
before=$(sha "$hF/.himmel/config.json")
outF=$(run_install "$hF"); rcF=$?
check "f wrong type: rc non-zero" "$([ "$rcF" -ne 0 ] && echo yes || echo no)" "yes"
check "f wrong type: the refusal names the file" "$(printf '%s\n' "$outF" | grep -c 'could not read ~/.himmel/config.json')" "1"
check "f wrong type: file untouched" "$(sha "$hF/.himmel/config.json")" "$before"
check "f wrong type: no backup" "$(nbak "$hF")" "0"

outU=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$work/absent/config.json")" "$node_bin" -e "
const l=require(process.argv[1]);
const i=l.inspect();
console.log(JSON.stringify({existed:i.existed,filled:i.filled.length,unknown:i.unknown.length}));" "$lunacfg" 2>&1)
check "u absent file: inspect() reports nothing to migrate" "$outU" '{"existed":false,"filled":0,"unknown":0}'

fx="$here/fixtures"
live="$fx/config-live-shape.json"
inv="$fx/config-inventory-paths.json"
check "I6 a: no inventory path holds an integer segment" \
    "$(jq '[.[][] | select(test("^-?[0-9]+$"))] | length' "$inv")" "0"
check "I6 a: every inventory path survives into the live-shape fixture" "$(jq -r --slurpfile inv "$inv" '
    . as $doc
    | def has_path($p): if ($p | length) == 0 then true
        elif type != "object" then false
        elif $p[0] == "<key>" then any(.[]; has_path($p[1:]))
        elif has($p[0]) then .[$p[0]] | has_path($p[1:])
        else false end;
      [$inv[0][] | . as $p | select($doc | has_path($p) | not) | join(".")] | join(" ")' "$live")" ""

inspect_js() {
    HIMMEL_LUNA_CONFIG_PATH="$1" "$node_bin" -e "
const i = require(process.argv[1]).inspect();
console.log($2);" "${3:-$lunacfg}" 2>&1
}
check "I6 a: the live-shape fixture loads with no unknown key" "$(inspect_js "$live" 'i.unknown.join(" ")')" ""
check "I6 a: and with nothing invalid" "$(inspect_js "$live" 'JSON.stringify(i.invalid)')" "[]"

scratch="$work/scratch/scripts/himmelctl/lib"
mkdir -p "$scratch"
cp "$repo/scripts/himmelctl/lib/luna-config.js" "$repo/scripts/himmelctl/lib/provenance.js" \
    "$repo/scripts/himmelctl/lib/config-keys.json" "$scratch/"
protected_js='const l = require(process.argv[1]); console.log(process.argv.slice(2).filter((p) => !l.isProtectedPath(p)).join(" "))'
check "a' control: reports.x is unprotected" \
    "$("$node_bin" -e "$protected_js" "$scratch/luna-config.js" reports.x 2>&1)" "reports.x"
jq '.sections |= map(select(.path != "reports"))' "$repo/scripts/himmelctl/lib/config-keys.json" > "$scratch/config-keys.json"
check "a' with the reports entry gone, reports.x is protected" \
    "$("$node_bin" -e "$protected_js" "$scratch/luna-config.js" reports.x 2>&1)" ""
mk_json="$work/jira.json"
printf '{"version":1,"jira":{"sectorField":"f"}}\n' > "$mk_json"
check "a' control: the typed jira node knows sectorField" \
    "$(inspect_js "$mk_json" 'i.unknown.join(" ")' "$scratch/luna-config.js")" ""
"$node_bin" -e '
const fs = require("fs"); const f = process.argv[1];
const s = fs.readFileSync(f, "utf8"); const t = s.replace("sectorField: STRING", "");
if (s === t) throw new Error("typed node not found"); fs.writeFileSync(f, t);' "$scratch/luna-config.js" 2>/dev/null
check "a' with that typed node removed, the path reads as unknown" \
    "$(inspect_js "$mk_json" 'i.unknown.join(" ")' "$scratch/luna-config.js")" "jira.sectorField"

cat > "$work/counter.cjs" <<'JS'
const cp = require('node:child_process');
let n = 0;
for (const name of ['spawnSync', 'execFileSync']) {
  const real = cp[name];
  cp[name] = (...args) => { if (JSON.stringify(args.slice(0, 2)).includes('policy.mjs')) n += 1; return real(...args); };
}
process.on('exit', () => process.stdout.write(`spawns=${n}\n`));
JS
spawns() {
    HIMMEL_LUNA_CONFIG_PATH="$1" "$node_bin" -r "$work/counter.cjs" -e 'require(process.argv[1]).inspect()' "$lunacfg" 2>&1
}
check "a'' one inspect() of the live shape spawns policy.mjs once" "$(spawns "$live")" "spawns=1"
check "a'' a file with no policy or features block spawns it never" "$(spawns "$mk_json")" "spawns=0"

bad="$work/bad.json"
printf '{"version":1,"policy":{"guards":{"block-read-secrets":"off"},"lower":1},"bridge":{"whisper":{"modelPath":7}},"reports":{"shift_cuts":["20:00","08:00"]},"lane_grants":{"codex":"net-read"}}\n' > "$bad"
check "b a hard guard set to off is listed as invalid, without a throw" \
    "$(inspect_js "$bad" 'i.invalid.map((e) => e.path).sort().join(" ")')" \
    "bridge.whisper.modelPath lane_grants.codex policy.guards.block-read-secrets reports.shift_cuts"
check "b an unlisted lower-case policy key is unknown, not invalid" "$(inspect_js "$bad" 'i.unknown.join(" ")')" "policy.lower"

check "c protected paths" "$("$node_bin" -e "$protected_js" "$lunacfg" \
    jira.newKey telegram vm.remote.host foo.bar policy.guards.read-clamp bridge.whisper.cli 2>&1)" ""
open_paths="luna.vaultPath reports.x vm.mode bridge.enabled lanes.x initiative.x commit.x hooks.plugin.x handover.root himmel.repo tracker.teamMode jira.testProject"
# shellcheck disable=SC2086 # one argument per path
check "c agent-settable paths" "$("$node_bin" -e "$protected_js" "$lunacfg" $open_paths 2>&1)" "$open_paths"

check "d the defaults hold no modelPath and no firecrawl_base_url" "$("$node_bin" -e '
const s = JSON.stringify(require(process.argv[1]).defaultConfig());
console.log(["modelPath", "firecrawl_base_url"].filter((k) => s.includes(k)).join(" "))' "$lunacfg" 2>&1)" ""

echo "passes=$passes fails=$fails"
[ "$fails" -eq 0 ]
