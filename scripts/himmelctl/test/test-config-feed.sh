#!/usr/bin/env bash
# test-config-feed.sh: `himmelctl report --json` (lib/config-feed.js), redact.js and the flag-registry lint.

set -uo pipefail

repo_root=$(git rev-parse --show-toplevel)
# shellcheck disable=SC1091
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
wizard="$repo_root/scripts/himmelctl/bin.js"
lint="$repo_root/scripts/install/flag-registry-lint.mjs"
[ -f "$wizard" ] || { echo "FAIL: $wizard not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "FAIL: jq required" >&2; exit 1; }
node_bin=$(command -v node)

fail() { echo "FAIL: $1" >&2; exit 1; }
pass() { echo "PASS: $1"; }

work=$(mktemp -d "${TMPDIR:-/tmp}/config-feed.XXXXXX") || exit 1
work=$(cd "$work" && pwd -P) || exit 1
trap 'rm -rf "$work"' EXIT

fixtureRepo="$work/repo"
mkdir -p "$fixtureRepo/scripts/install" "$fixtureRepo/scripts/lanes"
cp "$repo_root/scripts/install/manifest.json" "$fixtureRepo/scripts/install/manifest.json"
cat > "$fixtureRepo/scripts/lanes/lanes.json" <<'JSON'
{"lanes":[{"id":"haiku","label":"Haiku"},{"id":"codex","label":"Codex"}]}
JSON
CANARY="canary-s3cr3t-value-9f8e7d"
printf 'HIMMEL_INITIATIVE=execute,pr\nJIRA_API_TOKEN=%s\n' "$CANARY" > "$fixtureRepo/.env"

homeDir="$work/home"
mkdir -p "$homeDir/.claude" "$homeDir/.himmel/state/doctor-cadence"
printf 'FAIL C44-skill-index\n' > "$homeDir/.himmel/state/doctor-cadence/last.tsv"
mkdir -p "$homeDir/.claude/pipeline-cadence" "$homeDir/.claude/qmd-cadence" "$homeDir/.claude/rollup-cadence"
printf '[fired 2026-11-03 04:10:00]\nPIPELINE-WORKER-DONE\n[exit rc=0]\n' > "$homeDir/.claude/pipeline-cadence/pipeline-harvest.log"
printf '[fired 2026-11-04 04:00:00]\nboom\n[exit rc=1]\n' > "$homeDir/.claude/pipeline-cadence/pipeline-health.log"
printf '[fired 2026-11-05 09:00:00]\n[exit rc=0]\n' > "$homeDir/.claude/pipeline-cadence/pipeline-health.log.prev"
printf '[fired 2026-11-04 05:00:00]\nqmd-reindex: start\n' > "$homeDir/.claude/qmd-cadence/qmd-reindex.log"
: > "$homeDir/.claude/rollup-cadence/rollup.log"
cacheDir="$work/cache"; mkdir -p "$cacheDir"
cat > "$cacheDir/install-profile.json" <<'JSON'
{"role":"adopter","tier":"standard","scope":"user","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false}
JSON

target="$work/target"; mkdir -p "$target"

doctorLog="$work/doctor.calls"
stubDoctor="$work/stub-doctor.sh"
cat > "$stubDoctor" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$doctorLog"
printf '%s\n' '{"sev":"OK","id":"C1-guardrail","msg":"guardrail ok","remedy":"","scope":"shared"}'
printf '%s\n' '{"sev":"WARN","id":"C3-luna","msg":"luna dirty (execute,pr)","remedy":"commit it","scope":"project","repo":"himmel"}'
printf '%s\n' '{"sev":"FAIL","id":"C9-leak","msg":"token is $CANARY here","remedy":"rotate"}'
STUB
chmod +x "$stubDoctor"

scriptRoot="$work/scripts-root"
mkdir -p "$scriptRoot/scripts/luna" "$scriptRoot/scripts/cleanup" "$scriptRoot/scripts/machine-setup" "$scriptRoot/scripts/eval"
for s in luna/pipeline-cadence luna/qmd-cadence doctor-cadence eval/rollup-cadence; do
  cat > "$scriptRoot/scripts/$s.sh" <<'STUB'
#!/usr/bin/env bash
[ "$1" = status ] || exit 2
echo "ARMED      HIMMEL-Stub (cron: 30 01 * * *)"
STUB
done
cat > "$scriptRoot/scripts/machine-setup/plugin-profile.sh" <<'STUB'
#!/usr/bin/env bash
cat <<'JSON'
{"always":[{"spec":"qmd@himmel","state":"enabled"}],"connectors":[],"onDemand":[{"spec":"context7@claude-plugins-official","state":"disabled","neededBy":"docs"},{"spec":"typescript-lsp@claude-plugins-official","state":"enabled","neededBy":"ts"}]}
JSON
STUB
chmod +x "$scriptRoot"/scripts/*.sh "$scriptRoot"/scripts/*/*.sh

fakeBin="$work/fakebin"; mkdir -p "$fakeBin"
cronLog="$work/crontab.calls"
printf '#!/usr/bin/env bash\necho called >> "%s"\nexit 1\n' "$cronLog" > "$fakeBin/crontab"
chmod +x "$fakeBin/crontab"

export KSTUB_STORE="$work/keyring.tsv" KSTUB_LOG="$work/keyring.log" KSTUB_LOCKED=false
: > "$KSTUB_STORE"; : > "$KSTUB_LOG"
cat > "$fakeBin/secret-tool" <<'STUB'
#!/usr/bin/env bash
printf 'secret-tool %s\n' "$*" >> "$KSTUB_LOG"
verb="$1"; shift
[ "${1:-}" = --all ] && shift
q=""
while [ "$#" -ge 2 ]; do q="$q $1=$2"; shift 2; done
[ "$verb" = lookup ] || exit 1
[ -z "${KSTUB_LOOKUP_FAIL:-}" ] || exit 1
while IFS="$(printf '\t')" read -r attrs val; do
    m=1
    for p in $q; do case " $attrs " in *" $p "*) ;; *) m=0 ;; esac; done
    [ "$m" = 1 ] && { printf '%s' "$val"; exit 0; }
done < "$KSTUB_STORE"
exit 1
STUB
cat > "$fakeBin/busctl" <<'STUB'
#!/usr/bin/env bash
case "$*" in *" Locked") echo "b ${KSTUB_LOCKED:-false}" ;; esac
STUB
chmod +x "$fakeBin/secret-tool" "$fakeBin/busctl"
export DBUS_SESSION_BUS_ADDRESS="unix:path=$work/stub-bus"
unset CREDENTIALS_DIRECTORY
for _bin in secret-tool busctl; do
  [ "$(PATH="$fakeBin:$PATH" command -v "$_bin")" = "$fakeBin/$_bin" ] || fail "$_bin does not resolve to the stub keyring; aborting before any real keyring call"
done

run_report() {
  ( cd "$target" && TZ=UTC HOME="$homeDir" \
      HIMMELCTL_CACHE_DIR="$cacheDir" HIMMELCTL_REPO_ROOT="$fixtureRepo" \
      HIMMEL_LUNA_CONFIG_PATH="$cacheDir-luna-config.json" \
      HIMMEL_REPORT_DOCTOR="${DOCTOR_STUB:-$stubDoctor}" HIMMEL_REPORT_CADENCE_ROOT="$scriptRoot" \
      PATH="$fakeBin:$PATH" "$node_bin" "$wizard" report --json "$@" )
}

out="$work/report.json"
run_report > "$out" 2> "$work/report.err" || { cat "$work/report.err" >&2; fail "report --json exited non-zero"; }
jq -e '.schema == "himmel-config-feed/1"' "$out" >/dev/null || fail "envelope schema"
for k in generatedAt target base rows summary; do
  jq -e "has(\"$k\")" "$out" >/dev/null || fail "envelope lacks $k"
done

manifest_n=$(jq '.items|length' "$repo_root/scripts/install/manifest.json")
n_item=$(jq '[.rows[]|select(.source=="item")]|length' "$out")
n_item_cad=$(jq '[.rows[]|select(.source=="cadence")]|length' "$out")
[ "$n_item_cad" -eq 4 ] || fail "expected 4 cadence rows, got $n_item_cad"
folded=$(jq -r '[.items[].id|select(.=="pipeline-cadence" or .=="doctor-cadence" or .=="rollup-cadence")]|length' "$repo_root/scripts/install/manifest.json")
[ "$n_item" -eq $((manifest_n - folded)) ] || fail "item rows $n_item != manifest $manifest_n - folded $folded"
pass "a1 item rows and 4 cadence rows"
HIMMEL_SECRETS_KEYRING=off run_report > "$work/switch.json" 2>/dev/null || fail "a2 report exited non-zero"
jq -e '([.rows[]|select(.source=="flag")|.declared.desired]|unique)==["off"] and .summary.off>0 and .summary.off==([.rows[]|select(.health=="off")]|length)' "$work/switch.json" >/dev/null || fail "a2 the word off is blacked out in the report"
if grep -q "$CANARY" "$work/switch.json"; then fail "a2 a secret value reached the feed"; fi
pass "a2 a switch word under a secret-looking name stays readable everywhere else"

[ "$(jq '[.rows[]|select(.source=="doctor")]|length' "$out")" -eq 3 ] || fail "doctor rows != 3"
jq -e '[.rows[]|select(.id=="doctor:C3-luna")]|length==1' "$out" >/dev/null || fail "doctor:C3-luna row id"
reg_n=$(jq '.flags|length' "$repo_root/scripts/himmelctl/lib/bypass-flags.json" 2>/dev/null || echo 0)
[ "$reg_n" -gt 0 ] || fail "bypass-flags.json missing or empty"
[ "$(jq '[.rows[]|select(.source=="flag")]|length' "$out")" -eq "$reg_n" ] || fail "flag rows != registry"
sec_n=$(( $(jq ".secrets|length" "$repo_root/scripts/himmelctl/lib/secrets-manifest.json") + $(node -e "console.log(require(process.argv[1]).CONFIG_SETTINGS.length)" "$repo_root/scripts/himmelctl/lib/secret-store.js") ))
[ "$(jq '[.rows[]|select(.source=="secret")]|length' "$out")" -eq "$sec_n" ] || fail "secret rows != manifest plus himmel.conf settings"
[ "$(jq '[.rows[]|select(.source=="plugin")]|length' "$out")" -eq 2 ] || fail "plugin rows != 2 optional"
[ "$(jq '[.rows[]|select(.source=="lane")]|length' "$out")" -eq 2 ] || fail "lane rows != 2"
[ "$(jq '[.rows[]|select(.source=="initiative")]|length' "$out")" -eq 7 ] || fail "initiative rows != 7"
pass "a2 per-source row counts"

bad=$(jq -r '.rows[]|select((.id|type)!="string" or (.source|type)!="string" or (.group|type)!="string" or (.title|type)!="string" or (.declared|type)!="object" or (.installed.state|type)!="string" or (.fires.state|type)!="string" or (.health|type)!="string" or (.fix|type)!="object" or (.control.class|type)!="string" or (.sensitive|type)!="boolean" or has("probedAt")==false)|.id' "$out")
[ -z "$bad" ] || fail "rows missing spec §4 fields: $bad"
[ "$(jq '[.rows[].id]|length - (unique|length)' "$out")" -eq 0 ] || fail "duplicate row ids: $(jq -r '[.rows[].id]|group_by(.)|map(select(length>1)|.[0])|join(",")' "$out")"
pass "a3 every row has the §4 fields, ids unique"

bad=$(jq -r '.rows[]|select(((.scope // "")|IN("shared","project")|not) or ((.fix.by // "")|IN("configure","operator","chief")|not) or (.fix.by=="configure" and ((.fix.tile // "")|IN("secrets","review","tracker","scope")|not)))|.id' "$out") || fail "a4 jq failed on $out"
[ -z "$bad" ] || fail "rows without scope / fix.by / fix.tile: $bad"
classify() { "$node_bin" -e 'const f=require(process.argv[1]);const [src,id]=process.argv[2].split("|");const r=f.classifyRow({source:src,id,fix:{remedy:process.argv[3]||""}});console.log([r.scope,r.by,r.tile||"-"].join(" "))' "$repo_root/scripts/himmelctl/lib/config-feed.js" "$1" "${2:-}"; }
[ "$(classify 'secret|secret:TELEGRAM_BOT_TOKEN')" = "shared configure secrets" ] || fail "a4 telegram token: $(classify 'secret|secret:TELEGRAM_BOT_TOKEN')"
[ "$(classify 'secret|secret:JIRA_PROJECT_KEY')" = "project configure tracker" ] || fail "a4 jira project key: $(classify 'secret|secret:JIRA_PROJECT_KEY')"
classifyJ() { "$node_bin" -e 'const f=require(process.argv[1]);const r=f.classifyRow(JSON.parse(process.argv[2]));console.log([r.scope,r.by,r.tile||"-"].join(" "))' "$repo_root/scripts/himmelctl/lib/config-feed.js" "$1"; }
[ "$(classifyJ '{"source":"doctor","id":"doctor:C12-gh-auth","scope":"shared","fix":{"remedy":"gh auth login"}}')" = "shared operator -" ] || fail "a4 gh auth"
[ "$(classifyJ '{"source":"doctor","id":"doctor:C12-gh-auth","scope":"shared","fix":{"remedy":""}}')" = "shared chief -" ] || fail "a4 an operator row with no command falls to the chief"
for c in C38-uv C44-skill-index C45-qmd-daemon C83-qmd-embed-backlog C80-status-drift C40-qmd-vec; do
  row=$(printf '{"source":"doctor","id":"doctor:%s","scope":"shared","fix":{"remedy":""}}' "$c")
  [ "$(classifyJ "$row")" = "shared chief -" ] || fail "a4 $c declared shared reads $(classifyJ "$row")"
done
[ "$(classifyJ '{"source":"doctor","id":"doctor:C3-luna","scope":"project","repo":"himmel","fix":{"remedy":""}}')" = "project chief -" ] || fail "a4 C3 declared project"
[ "$(classifyJ '{"source":"doctor","id":"doctor:C77-undeclared","fix":{"remedy":""}}')" = "project chief -" ] || fail "a4 an undeclared doctor row defaults to the project"
[ "$(classifyJ '{"source":"item","kind":"vault","id":"qmd-himmel-collection","healthScope":"project","fix":{"remedy":""}}')" = "project chief -" ] || fail "a4 an item healthScope beats its kind default"
[ "$(classifyJ '{"source":"item","kind":"vault","id":"qmd-index","fix":{"remedy":""}}')" = "shared chief -" ] || fail "a4 an item with no healthScope keeps its kind default"
jq -e '[.rows[]|select(.id=="doctor:C1-guardrail")|.scope=="shared"]==[true]' "$out" >/dev/null || fail "a4 a declared-shared doctor row is shared in the feed"
jq -e '[.rows[]|select(.id=="doctor:C3-luna")|.scope=="project" and .repo=="himmel"]==[true]' "$out" >/dev/null || fail "a4 a declared repo reaches the feed row"
jq -e '[.rows[]|select(.id=="qmd-himmel-collection")|.scope=="project" and .repo=="himmel"]==[true]' "$out" >/dev/null || fail "a4 qmd-himmel-collection is project himmel in the feed"
jq -e '[.rows[]|select(.id=="qmd-index")|.scope=="shared"]==[true]' "$out" >/dev/null || fail "a4 qmd-index stays shared in the feed"
[ "$(classify 'initiative|initiative:execute')" = "project configure scope" ] || fail "a4 initiative: $(classify 'initiative|initiative:execute')"
[ "$(classify 'lane|lane:codex')" = "shared configure review" ] || fail "a4 lane: $(classify 'lane|lane:codex')"
[ "$(classify 'cadence|qmd-cadence')" = "shared configure scope" ] || fail "a4 cadence: $(classify 'cadence|qmd-cadence')"
pass "a4 every row carries scope, fix.by and (for configure) fix.tile"

jq -e '.rows[]|select(.id=="doctor-cadence")|.fires.state=="yes" and (.fires.at|type)=="string"' "$out" >/dev/null || fail "doctor cadence fires != yes with a timestamp"
fires_of() { jq -c ".rows[]|select(.id==\"$1\")|.fires" "${2:-$out}"; }
[ "$(fires_of pipeline-cadence)" = '{"state":"yes","evidence":"pipeline-health.log run log, exit rc=1","at":"2026-11-04T04:00:00.000Z"}' ] || fail "c pipeline fires: $(fires_of pipeline-cadence)"
[ "$(fires_of qmd-cadence)" = '{"state":"yes","evidence":"qmd-reindex.log run log, no exit line (still running, or died)","at":"2026-11-04T05:00:00.000Z"}' ] || fail "c qmd fires: $(fires_of qmd-cadence)"
jq -e '.rows[]|select(.id=="rollup-cadence")|.fires.state=="no-run" and .fires.at==null and (.fires.evidence|contains("rollup-cadence"))' "$out" >/dev/null || fail "c rollup (empty log) fires: $(fires_of rollup-cadence)"
[ "$(jq '[.rows[]|select(.fires.state=="yes")]|map(.id)|sort|join(",")' "$out")" = '"doctor-cadence,pipeline-cadence,qmd-cadence"' ] || fail "fires=yes on a row other than doctor and the logged cadences"
rm -rf "$homeDir/.claude/rollup-cadence"
run_report --items rollup-cadence > "$work/nolog.json" 2> "$work/nolog.err" || { cat "$work/nolog.err" >&2; fail "report --items rollup-cadence exited non-zero"; }
jq -e '.rows[]|select(.id=="rollup-cadence")|.fires.state=="no-run"' "$work/nolog.json" >/dev/null || fail "c rollup (no log dir) fires: $(fires_of rollup-cadence "$work/nolog.json")"
pass "c fires: doctor yes from last.tsv, pipeline and qmd yes from their run logs, rollup no-run"

qmdDir="$homeDir/.claude/qmd-cadence"
cp "$qmdDir/qmd-reindex.log" "$work/qmd-reindex.keep"
printf '[fired 2026-11-04 05:00:00]\nboom\n[exit rc=1]\n' > "$qmdDir/qmd-reindex.log"
mkdir -p "$work/cron-bin"
# shellcheck disable=SC2016  # the stub's own argument
printf '#!/bin/sh\n[ "$1" != -l ] || { echo "no crontab for tester" >&2; exit 1; }\ncat >/dev/null\n' > "$work/cron-bin/crontab"
chmod +x "$work/cron-bin/crontab"
HOME="$homeDir" QMD_CADENCE_CRONTAB="$work/cron-bin/crontab" HIMMEL_CRONTAB_LOCK="$work/crontab.lock" \
  HIMMEL_OBSERVABILITY_CONFIG="$work/observability.json" HIMMEL_PROVENANCE_DIR="$work/prov" \
  bash "$repo_root/scripts/luna/post-merge-cadence.sh" on >/dev/null || fail "c the search refresh after a merge cannot be switched on"
mergeLog=$(sed -n 's/^log=//p' "$qmdDir/post-merge-refresh.sh")
[ -n "$mergeLog" ] || fail "c the runner of the search refresh names no log"
printf '[fired 2026-11-04 06:00:00]\n[exit rc=0]\n' > "$mergeLog"
run_report --items qmd-cadence > "$work/merge.json"
[ "$(jq -r '.rows[]|select(.id=="qmd-cadence")|.fires.evidence' "$work/merge.json")" = 'qmd-reindex.log run log, exit rc=1' ] \
  || fail "c a clean run after a merge hides the failed daily search run: $(fires_of qmd-cadence "$work/merge.json")"
rm -f "$mergeLog" "$qmdDir/post-merge-refresh.sh"; mv "$work/qmd-reindex.keep" "$qmdDir/qmd-reindex.log"
pass "c a failed daily search run still shows after a clean run of the search refresh"

if grep -q "$CANARY" "$out"; then fail "canary leaked into report output"; fi
jq -e '.rows[]|select(.id=="doctor:C9-leak")|(.installed.detail//"")+(.fix.remedy//"")+(.title//"")|contains("‹redacted›")' "$out" >/dev/null || fail "canary row not marked ‹redacted›"
pass "d canary absent, row shows ‹redacted›"
jq -e '.rows[]|select(.id=="doctor:C3-luna")|.title|contains("execute,pr")' "$out" >/dev/null || fail "non-secret .env value was redacted from a title"
pass "d3 non-secret .env values are not redacted"
redRepo="$work/red-repo"; mkdir -p "$redRepo/scripts/install" "$redRepo/scripts/lanes"
cp "$fixtureRepo/scripts/install/manifest.json" "$redRepo/scripts/install/"; cp "$fixtureRepo/scripts/lanes/lanes.json" "$redRepo/scripts/lanes/"
printf 'HIMMEL_INITIATIVE=execute,pr\n' > "$redRepo/.env"
# shellcheck disable=SC2015
leak=$( cd "$target" && HOME="$homeDir" \
      HIMMELCTL_CACHE_DIR="$cacheDir" HIMMELCTL_REPO_ROOT="$redRepo" \
      HIMMEL_LUNA_CONFIG_PATH="$cacheDir-luna-config.json" \
      HIMMEL_REPORT_DOCTOR="$stubDoctor" HIMMEL_REPORT_CADENCE_ROOT="$scriptRoot" \
      PATH="$fakeBin:$PATH" "$node_bin" "$wizard" report --json | grep -c "$CANARY" || true )
[ "$leak" -ge 1 ] || fail "RED control: a canary absent from .env did not leak (check is vacuous)"
pass "d2 RED control leaks with redaction off"

: > "$doctorLog"; rm -f "$doctorLog"
run_report --items qmd-cadence,doctor-cadence > "$work/items.json"
[ ! -e "$doctorLog" ] || fail "cadence-only --items invoked the doctor"
[ "$(jq '.rows|length' "$work/items.json")" -eq 2 ] || fail "--items returned $(jq '.rows|length' "$work/items.json") rows, want 2"
run_report --items doctor:C3-luna > "$work/items2.json"
[ -e "$doctorLog" ] || fail "--items for a doctor row did not run the doctor"
[ "$(jq '.rows|length' "$work/items2.json")" -eq 1 ] || fail "--items doctor:C3-luna row count"
pass "e --items re-probe skips the doctor unless a doctor row is asked for"

[ ! -e "$cronLog" ] || fail "the report called crontab"
pass "e2 crontab never called"

deadDoctor="$work/dead-doctor.sh"
cat > "$deadDoctor" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' '{"sev":"OK","id":"C1-guardrail","msg":"guardrail ok","remedy":""}'
kill -KILL $$
STUB
chmod +x "$deadDoctor"
DOCTOR_STUB="$deadDoctor" run_report > "$work/dead.json" 2> "$work/dead.err" || fail "report exited non-zero on a killed doctor"
jq -e '[.rows[]|select(.id=="doctor:C1-guardrail")]|length==1' "$work/dead.json" >/dev/null || fail "partial doctor row dropped"
jq -e '.rows[]|select(.id=="doctor:run")|.health=="warn" and .installed.state=="degraded"' "$work/dead.json" >/dev/null || fail "killed doctor emitted no doctor:run failure row"
pass "e3 killed doctor adds a doctor:run failure row beside the partial rows"
DOCTOR_STUB="$deadDoctor" run_report --items doctor:C1-guardrail > "$work/dead2.json" 2> "$work/dead2.err" || fail "--items report exited non-zero on a killed doctor"
jq -e '[.rows[]|select(.id=="doctor:run")]|length==1' "$work/dead2.json" >/dev/null || fail "--items filter hid the doctor:run failure row"
pass "e4 an --items filter keeps the doctor:run failure row"

saved="$homeDir/.himmel/state/doctor-cadence/report.json"
save_report() {
  jq -n --argjson age "$1" '(now - $age | floor | todate) as $at | {at: $at, rows: [
    {sev: "WARN", id: "C8-cadence", msg: "a saved finding", remedy: "do it", scope: "project", at: $at},
    {sev: "WARN", id: "C48-tmp-usage", msg: "an old quick answer", remedy: "", scope: "project", at: $at}]}' > "$saved"
}
quickDoctor="$work/quick-doctor.sh"
cat > "$quickDoctor" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$doctorLog"
printf '%s\n' '{"sev":"OK","id":"C48-tmp-usage","msg":"a new quick answer","remedy":""}'
STUB
chmod +x "$quickDoctor"
save_report 3600; rm -f "$doctorLog"
DOCTOR_STUB="$quickDoctor" run_report > "$work/saved.json" 2> "$work/saved.err" || fail "report exited non-zero with saved answers"
[ "$(cat "$doctorLog")" = "--json --no-color --only C13,C45,C47,C48,C77,C148" ] || fail "e7 with saved answers the doctor ran as: $(cat "$doctorLog")"
jq -e '[.rows[]|select(.source=="doctor")|[.id,.title]] == [["doctor:C8-cadence","a saved finding"],["doctor:C48-tmp-usage","a new quick answer"]]' "$work/saved.json" >/dev/null || fail "e7 the saved and the quick answers are not joined"
[ "$(jq -r '.rows[]|select(.id=="doctor:C8-cadence").probedAt' "$work/saved.json")" = "$(jq -r .at "$saved")" ] || fail "e7 a saved answer does not carry its own time"
pass "e7 a report of today is shown, and only the quick checks run"
save_report 97200; rm -f "$doctorLog"
run_report > /dev/null 2>&1 || fail "report exited non-zero with old answers"
[ "$(cat "$doctorLog")" = "--json --no-color" ] || fail "e8 with answers of 27 hours ago the doctor ran as: $(cat "$doctorLog")"
pass "e8 answers older than 26 hours start one full run"
save_report 3600; rm -f "$doctorLog"
run_report --items doctor:C9-leak > /dev/null 2>&1 || fail "--items report exited non-zero with saved answers"
[ "$(cat "$doctorLog")" = "--json --no-color --only C9" ] || fail "e9 a named check ran the doctor as: $(cat "$doctorLog")"
pass "e9 a check asked for by its id runs alone"
rm -f "$saved"

envDoctor="$work/env-doctor.sh"
cat > "$envDoctor" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' '{"sev":"FAIL","id":"C8-envleak","msg":"saw plainsecretvalue99 here","remedy":""}'
printf '%s\n' '{"sev":"OK","id":"C9-plainsecretvalue99","msg":"ok","remedy":""}'
STUB
chmod +x "$envDoctor"
DOCTOR_STUB="$envDoctor" HIMMEL_TEST_API_TOKEN=plainsecretvalue99 run_report > "$work/env.json" 2> "$work/env.err" || fail "report exited non-zero (env-secret case)"
if grep -q plainsecretvalue99 "$work/env.json"; then fail "process.env-only secret leaked into the report"; fi
pass "e5 a secret known only from process.env is redacted"

DOCTOR_STUB="$envDoctor" HIMMEL_TEST_API_TOKEN=plainsecretvalue99 run_report --items 'doctor:C9-‹redacted›' > "$work/env2.json" 2> "$work/env2.err" || fail "report exited non-zero (redacted --items)"
jq -e '[.rows[]|select(.source=="doctor")]|length==1' "$work/env2.json" >/dev/null || fail "--items did not match a row by its redacted id"
pass "e6 --items finds a row by the redacted id the report prints"

badScripts="$work/bad-scripts-root"; cp -R "$scriptRoot" "$badScripts"
printf '#!/usr/bin/env bash\necho "ARMED      HIMMEL-Stub (cron: 30 01 * * *)"\nexit 3\n' > "$badScripts/scripts/doctor-cadence.sh"
chmod +x "$badScripts/scripts/doctor-cadence.sh"
( cd "$target" && HOME="$homeDir" \
    HIMMELCTL_CACHE_DIR="$cacheDir" HIMMELCTL_REPO_ROOT="$fixtureRepo" \
    HIMMEL_LUNA_CONFIG_PATH="$cacheDir-luna-config.json" \
    HIMMEL_REPORT_DOCTOR="$stubDoctor" HIMMEL_REPORT_CADENCE_ROOT="$badScripts" \
    PATH="$fakeBin:$PATH" "$node_bin" "$wizard" report --json --items doctor-cadence ) > "$work/bad-cad.json" 2>/dev/null || fail "report exited non-zero (bad cadence)"
jq -e '.rows[]|select(.id=="doctor-cadence")|.health!="ok"' "$work/bad-cad.json" >/dev/null || fail "ARMED + non-zero exit still reads healthy"
pass "e7 a cadence probe exiting non-zero after ARMED is not healthy"

jq -e '.rows[]|select(.id=="secret:TELEGRAM_BOT_TOKEN")|.health=="off"' "$out" >/dev/null || fail "required secret of an unselected feature reads fail"
pass "e8 required secret outside the selected features is off"

"$node_bin" "$lint" --root "$repo_root" >/dev/null 2>"$work/lint.err" || { cat "$work/lint.err" >&2; fail "lint fails on the real tree"; }
pass "f1 lint passes on the real tree"

lintRoot="$work/lintroot"
mkdir -p "$lintRoot/scripts/hooks" "$lintRoot/scripts/himmelctl/lib"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\n[ "${FAKE_THING_OK:-}" = 1 ] && exit 0\n' > "$lintRoot/scripts/hooks/block-fake.sh"
printf '{"flags":[]}\n' > "$lintRoot/scripts/himmelctl/lib/bypass-flags.json"
if "$node_bin" "$lint" --root "$lintRoot" >/dev/null 2>"$work/lint2.err"; then fail "lint passed a hook reading FAKE_THING_OK with no entry"; fi
grep -q FAKE_THING_OK "$work/lint2.err" || fail "lint failure does not name FAKE_THING_OK"
printf '{"flags":[{"name":"FAKE_THING_OK","hooks":["scripts/hooks/block-fake.sh"],"bypasses":"x","remedy":"y"},{"name":"GHOST_OK","hooks":["scripts/hooks/no-such.sh"],"bypasses":"x","remedy":"y"}]}\n' > "$lintRoot/scripts/himmelctl/lib/bypass-flags.json"
if "$node_bin" "$lint" --root "$lintRoot" >/dev/null 2>"$work/lint3.err"; then fail "lint passed an entry naming no hook"; fi
grep -q GHOST_OK "$work/lint3.err" || fail "lint failure does not name GHOST_OK"
pass "f2 lint fails on an unregistered flag and on a ghost entry"

printf 'TELEGRAM_BOT_TOKEN=repo-root-other-bot-aaaa\nFIRECRAWL_API_KEY=repo-env-firecrawl-bbbb\n' >> "$fixtureRepo/.env"
mkdir -p "$homeDir/.claude/channels/telegram"
sec() { jq -r --arg n "secret:$1" '.rows[]|select(.id==$n)|.installed.state' "$2"; }
WHISPER_MODEL='' WHISPER_DIR='' FIRECRAWL_API_KEY='' TELEGRAM_ENV='' run_report --items secret:TELEGRAM_BOT_TOKEN,secret:FIRECRAWL_API_KEY,secret:JIRA_API_TOKEN,secret:WHISPER_MODEL > "$work/g1.json" 2>/dev/null || fail "g report exited non-zero"
[ "$(sec TELEGRAM_BOT_TOKEN "$work/g1.json")" = absent ] || fail "g1 TELEGRAM_BOT_TOKEN read as present from the repo-root .env (bridge file absent)"
[ "$(sec FIRECRAWL_API_KEY "$work/g1.json")" = absent ] || fail "g1 FIRECRAWL_API_KEY (process-env only) read as present from the repo-root .env"
[ "$(sec JIRA_API_TOKEN "$work/g1.json")" = present ] || fail "g1 JIRA_API_TOKEN (repo .env is its source) not present"
[ "$(sec WHISPER_MODEL "$work/g1.json")" = absent ] || fail "g1 WHISPER_MODEL present with no model file"
printf 'TELEGRAM_BOT_TOKEN=bridge-own-token-dddd\n' > "$homeDir/.claude/channels/telegram/.env"
mkdir -p "$homeDir/.himmel/whisper"; printf 'model' > "$homeDir/.himmel/whisper/ggml-small.bin"
WHISPER_MODEL='' WHISPER_DIR='' FIRECRAWL_API_KEY=process-env-key-eeee TELEGRAM_ENV='' run_report --items secret:TELEGRAM_BOT_TOKEN,secret:FIRECRAWL_API_KEY,secret:WHISPER_MODEL > "$work/g2.json" 2>/dev/null || fail "g2 report exited non-zero"
for n in TELEGRAM_BOT_TOKEN FIRECRAWL_API_KEY WHISPER_MODEL; do
  [ "$(sec "$n" "$work/g2.json")" = present ] || fail "g2 $n not present from its own source"
done
for v in bridge-own-token-dddd process-env-key-eeee repo-root-other-bot-aaaa; do
  if grep -q "$v" "$work/g1.json" "$work/g2.json"; then fail "g3 a secret value ($v) reached the feed"; fi
done
node_missing=$("$node_bin" -e 'const f=require(process.argv[1]);const m=require(process.argv[2]);const miss=m.secrets.map(s=>s.name).filter(n=>!(f.PRESENCE_SOURCES||{})[n]);process.stdout.write(miss.join(","))' "$repo_root/scripts/himmelctl/lib/config-feed.js" "$repo_root/scripts/himmelctl/lib/secrets-manifest.json" 2>&1)
[ -z "$node_missing" ] || fail "g4 manifest secrets with no presence source: $node_missing"
pass "g secret presence per consumer source, no values emitted, manifest fully covered"

if [ "$(uname -s)" = Darwin ]; then
echo "SKIP: g5 — the resolver skips the keyring on Darwin (macOS Keychain backend is a follow-up)"
else
envBefore=$(cat "$fixtureRepo/.env")
printf 'HIMMEL_INITIATIVE=execute,pr\n' > "$fixtureRepo/.env"
HIMMEL_SECRETS_KEYRING='' WHISPER_MODEL='' WHISPER_DIR='' run_report --items secret:JIRA_API_TOKEN > "$work/g5a.json" 2>/dev/null || fail "g5 report exited non-zero"
[ "$(sec JIRA_API_TOKEN "$work/g5a.json")" = absent ] || fail "g5 JIRA_API_TOKEN read as present with no .env line and an empty keyring"
printf 'service=himmel key=JIRA_API_TOKEN scope=user\tkeyring-only-token-ffff\n' > "$KSTUB_STORE"; : > "$KSTUB_LOG"
HIMMEL_SECRETS_KEYRING='' WHISPER_MODEL='' WHISPER_DIR='' run_report --items secret:JIRA_API_TOKEN > "$work/g5b.json" 2>/dev/null || fail "g5 report exited non-zero"
[ "$(sec JIRA_API_TOKEN "$work/g5b.json")" = present ] || fail "g5 a keyring-only JIRA_API_TOKEN did not read as present (S0-R8)"
grep -q 'secret-tool lookup .*JIRA_API_TOKEN' "$KSTUB_LOG" || fail "g5 the stub log shows no lookup argv (got: $(cat "$KSTUB_LOG"))"
if grep -q 'keyring-only-token-ffff' "$KSTUB_LOG" "$work/g5b.json"; then fail "g5 the keyring value reached the log or the feed"; fi
KSTUB_LOOKUP_FAIL=1 HIMMEL_SECRETS_KEYRING='' WHISPER_MODEL='' WHISPER_DIR='' run_report --items secret:JIRA_API_TOKEN > "$work/g5c.json" 2>/dev/null || fail "g5 report exited non-zero"
[ "$(sec JIRA_API_TOKEN "$work/g5c.json")" = absent ] || fail "g5 a failing keyring lookup must read as absent, not present"
: > "$KSTUB_STORE"
printf '%s\n' "$envBefore" > "$fixtureRepo/.env"
pass "g5 a keyring-only repo-.env secret reads present (value never emitted); a failing lookup reads absent"
fi

mkdir -p "$homeDir/.himmel/profiles"
printf 'JIRA_BASE_URL=https://config-presence.example.invalid\nJIRA_EMAIL=fixture@example.invalid\nJIRA_PROJECT_KEY=DUMMY\n' > "$homeDir/.himmel/himmel.conf"
JIRA_BASE_URL='' JIRA_EMAIL='' JIRA_PROJECT_KEY='' HIMMEL_PROFILE='' HIMMEL_CONFIG_DIR='' run_report --items secret:JIRA_BASE_URL,secret:JIRA_EMAIL,secret:JIRA_PROJECT_KEY > "$work/g-jira.json" 2>/dev/null || fail "g Jira config report failed"
for n in JIRA_BASE_URL JIRA_EMAIL JIRA_PROJECT_KEY; do
  [ "$(sec "$n" "$work/g-jira.json")" = present ] || fail "g $n missing from config-only presence"
done
if grep -q 'config-presence.example.invalid\|fixture@example.invalid' "$work/g-jira.json"; then fail "g Jira config value leaked into report"; fi
pass "g Jira config-only presence agrees with CLI without emitting values"
printf 'model' > "$work/conf-model.bin"
printf 'WHISPER_MODEL=%s\n' "$work/conf-model.bin" >> "$homeDir/.himmel/himmel.conf"
WHISPER_MODEL='' WHISPER_DIR="$work/no-whisper" HIMMEL_PROFILE='' HIMMEL_CONFIG_DIR='' run_report --items secret:WHISPER_MODEL > "$work/g-whisper.json" 2>/dev/null || fail "g whisper report failed"
[ "$(sec WHISPER_MODEL "$work/g-whisper.json")" = present ] || fail "g the model named in himmel.conf not present"
pass "g the speech model named in himmel.conf reads present"

redact_js="$repo_root/scripts/himmelctl/lib/redact.js"
probes_js="$repo_root/scripts/himmelctl/lib/probes.js"
rj() { "$node_bin" -e "const r=require(process.argv[1]);const p=require(process.argv[2]);$1" "$redact_js" "$probes_js"; }
o=$(rj 'const l=r.envValues("DB_PASSWORD=ab12\n",p.parseDotEnv);process.stdout.write(r.redact("pw is ab12 and ab12xyz",{literals:l}))')
case "$o" in *"is ab12 "*) fail "h1 a 4-char secret value was not scrubbed: $o";; esac
case "$o" in *ab12xyz*) :;; *) fail "h1 a short literal shredded a longer word: $o";; esac
pass "h1 short secret values scrubbed on word boundaries"
o=$(rj 'process.stdout.write(r.envValues("A_TOKEN=off\nB_SECRET=true\nC_TOKEN=\"False\"\nD_TOKEN=0\nE_TOKEN=offside\n",p.parseDotEnv).join(" "))') || fail "h1b node run failed"
[ "$o" = offside ] || fail "h1b switch words are taken for secret values: $o"
pass "h1b a switch word is no secret value, a longer word is"
o=$(rj 'const raw="API_SECRET=\"firstlinesecret\nsecondlinesecret\"\nOTHER_TOKEN=\"danglingquote\n";const l=r.envValues(raw,p.parseDotEnv);process.stdout.write(r.redact("a firstlinesecret b secondlinesecret c danglingquote d",{literals:l}))') || fail "h2 node redaction run failed"
for v in firstlinesecret secondlinesecret danglingquote; do
  case "$o" in *"$v"*) fail "h2 multiline/unbalanced-quote value leaked ($v): $o";; esac
done
pass "h2 multiline and unbalanced-quote .env values scrubbed"
# shellcheck disable=SC2016  # the node source and the secret value are literal, the $ is not a shell expansion
o=$(rj 'const l=r.envValues("DB_PASSWORD=ab.d+(x)\nAPI_TOKEN=(a+)+$z\n",p.parseDotEnv);process.stdout.write(r.redact("one ab.d+(x) two abxd+(x) three (a+)+$z four aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa!",{literals:l}))') || fail "h2c node redaction run failed"
# shellcheck disable=SC2016  # the secret value is literal
case "$o" in *"ab.d+(x)"*|*'(a+)+$z'*) fail "h2c a metacharacter secret value leaked: $o";; esac
case "$o" in *"abxd+(x)"*) :;; *) fail "h2c a value was matched as a pattern (abxd+(x) was scrubbed): $o";; esac
pass "h2c secret values are matched literally"
o=$(rj 'const raw="API_SECRET=\"say \\\"hi\nescapedtailsecret\"\n";const l=r.envValues(raw,p.parseDotEnv);process.stdout.write(r.redact("x escapedtailsecret y",{literals:l}))') || fail "h2b node redaction run failed"
case "$o" in *escapedtailsecret*) fail "h2b escaped-quote multiline value leaked its tail: $o";; esac
pass "h2b escaped quote does not end a multiline value"
printf 'JIRA_API_TOKEN=\nOTHER=value\n' > "$work/empty-assign.env"
o=$("$node_bin" -e 'const c=require(process.argv[1]);process.stdout.write(String(c.envFileHasKey(process.argv[2],"JIRA_API_TOKEN")))' "$repo_root/scripts/himmelctl/lib/config-feed.js" "$work/empty-assign.env") || fail "h2c node run failed"
[ "$o" = false ] || fail "h2c empty assignment read as present (got $o)"
printf 'JIRA_API_TOKEN="\nmultilinevalue"\n' > "$work/ml-assign.env"
o=$("$node_bin" -e 'const c=require(process.argv[1]);process.stdout.write(String(c.envFileHasKey(process.argv[2],"JIRA_API_TOKEN")))' "$repo_root/scripts/himmelctl/lib/config-feed.js" "$work/ml-assign.env") || fail "h2c node run failed"
[ "$o" = true ] || fail "h2c multiline quoted assignment read as absent (got $o)"
printf 'JIRA_API_TOKEN=""\r\n' > "$work/crlf-empty.env"
o=$("$node_bin" -e 'const c=require(process.argv[1]);process.stdout.write(String(c.envFileHasKey(process.argv[2],"JIRA_API_TOKEN")))' "$repo_root/scripts/himmelctl/lib/config-feed.js" "$work/crlf-empty.env") || fail "h2c node run failed"
[ "$o" = false ] || fail "h2c CRLF empty quoted assignment read as present (got $o)"
printf 'JIRA_API_TOKEN="\n\nmultilinevalue"\n' > "$work/ml-blank.env"
o=$("$node_bin" -e 'const c=require(process.argv[1]);process.stdout.write(String(c.envFileHasKey(process.argv[2],"JIRA_API_TOKEN")))' "$repo_root/scripts/himmelctl/lib/config-feed.js" "$work/ml-blank.env") || fail "h2c node run failed"
[ "$o" = true ] || fail "h2c multiline quoted assignment with a blank first line read as absent (got $o)"
pass "h2c empty assignment is not present (LF and CRLF); multiline quoted one is, blank first line included"
unreadRepo="$work/unread-repo"; mkdir -p "$unreadRepo/scripts/install" "$unreadRepo/scripts/lanes" "$unreadRepo/.env"
cp "$fixtureRepo/scripts/install/manifest.json" "$unreadRepo/scripts/install/"; cp "$fixtureRepo/scripts/lanes/lanes.json" "$unreadRepo/scripts/lanes/"
( cd "$target" && HOME="$homeDir" \
    HIMMELCTL_CACHE_DIR="$cacheDir" HIMMELCTL_REPO_ROOT="$unreadRepo" \
    HIMMEL_LUNA_CONFIG_PATH="$cacheDir-luna-config.json" \
    HIMMEL_REPORT_DOCTOR="$stubDoctor" HIMMEL_REPORT_CADENCE_ROOT="$scriptRoot" \
    PATH="$fakeBin:$PATH" "$node_bin" "$wizard" report --json ) > "$work/unread.json" 2>/dev/null || fail "h3 report exited non-zero on an unreadable .env"
[ "$(jq -r '.redaction.env' "$work/unread.json")" = unreadable ] || fail "h3 unreadable .env not reported in the envelope (got $(jq -c '.redaction' "$work/unread.json"))"
[ "$(jq -r '.redaction.env' "$out")" = ok ] || fail "h3 readable .env not reported ok"
pass "h3 an unreadable .env is stated in the envelope"
mkdir -p "$work/unread-home"
( cd "$target" && unset JIRA_BASE_URL JIRA_EMAIL JIRA_PROJECT_KEY JIRA_API_TOKEN HIMMEL_PROFILE HIMMEL_CONFIG_DIR && HOME="$work/unread-home" \
    HIMMELCTL_CACHE_DIR="$cacheDir" HIMMELCTL_REPO_ROOT="$unreadRepo" \
    HIMMEL_LUNA_CONFIG_PATH="$cacheDir-luna-config.json" \
    HIMMEL_REPORT_DOCTOR="$stubDoctor" HIMMEL_REPORT_CADENCE_ROOT="$scriptRoot" \
    PATH="$fakeBin:$PATH" "$node_bin" "$wizard" report --json ) > "$work/unread-nojira.json" 2> "$work/unread-nojira.err" \
  || fail "h3 no report with an unreadable .env and no Jira settings: $(cat "$work/unread-nojira.err")"
for n in JIRA_BASE_URL JIRA_EMAIL JIRA_PROJECT_KEY JIRA_API_TOKEN; do
  jq -e --arg id "secret:$n" --arg f "$unreadRepo/.env" '.rows[]|select(.id==$id)|.installed.detail == "not known: cannot read \($f)" and (.fix.remedy|contains($f))' "$work/unread-nojira.json" >/dev/null \
    || fail "h3 $n does not say which file could not be read: $(jq -c --arg id "secret:$n" '.rows[]|select(.id==$id)' "$work/unread-nojira.json")"
done
pass "h3 a report without Jira settings works beside an unreadable .env and names the file"
( cd "$target" && HIMMEL_REPORT_NO_REDACT=1 HOME="$homeDir" \
      HIMMELCTL_CACHE_DIR="$cacheDir" HIMMELCTL_REPO_ROOT="$fixtureRepo" \
      HIMMEL_LUNA_CONFIG_PATH="$cacheDir-luna-config.json" \
      HIMMEL_REPORT_DOCTOR="$stubDoctor" HIMMEL_REPORT_CADENCE_ROOT="$scriptRoot" \
      PATH="$fakeBin:$PATH" "$node_bin" "$wizard" report --json ) > "$work/h4.json" || fail "h4 report run failed"
[ -s "$work/h4.json" ] || fail "h4 report produced no output"
leak4=$(grep -c "$CANARY" "$work/h4.json" || true)
[ "$leak4" -eq 0 ] || fail "h4 HIMMEL_REPORT_NO_REDACT=1 still disables redaction in production code"
if grep -rq NO_REDACT "$repo_root/scripts/himmelctl/lib"; then fail "h4 NO_REDACT still referenced under scripts/himmelctl/lib"; fi
pass "h4 no production redaction kill-switch"
emptyRoot="$work/lint-nohooks"; mkdir -p "$emptyRoot/scripts/himmelctl/lib"
printf '{"flags":[]}\n' > "$emptyRoot/scripts/himmelctl/lib/bypass-flags.json"
if "$node_bin" "$lint" --root "$emptyRoot" >/dev/null 2>"$work/lint4.err"; then fail "h5 lint passed vacuously with no scripts/hooks"; fi
grep -q 'scripts/hooks' "$work/lint4.err" || fail "h5 lint failure does not name scripts/hooks"
pass "h5 flag-registry-lint fails on a missing hooks dir (the node 22 pin is set in the CI lint job, not checked here)"

foldDoctor="$work/stub-doctor-fold.sh"
cat > "$foldDoctor" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' '{"sev":"OK","id":"C1-guardrail","msg":"guardrail ok","remedy":""}'
printf '%s\n' '{"sev":"WARN","id":"C3-luna","msg":"luna dirty","remedy":"commit it"}'
printf '%s\n' '{"sev":"WARN","id":"C16-status","msg":"2 himmelctl install/wiring finding(s)","remedy":"node scripts/himmelctl/bin.js status"}'
printf '%s\n' '{"sev":"INFO","id":"C19-observability","msg":"observability not desired","remedy":""}'
printf '%s\n' '{"sev":"FAIL","id":"C9-scheduler","msg":"no scheduler backend","remedy":"install cron"}'
printf '%s\n' '{"sev":"FAIL","id":"C30-bridge-liveness","msg":"bridge down","remedy":"restart the bridge"}'
printf '%s\n' '{"sev":"WARN","id":"C20-node","msg":"node mismatch","remedy":"nvm use"}'
STUB
chmod +x "$foldDoctor"
foldOut="$work/fold.json"
DOCTOR_STUB="$foldDoctor" run_report > "$foldOut" 2>/dev/null || fail "i1 report exited non-zero"
rank() { case "$1" in fail) echo 2 ;; warn) echo 1 ;; *) echo 0 ;; esac; }
srank() { case "$1" in FAIL) echo 2 ;; WARN) echo 1 ;; *) echo 0 ;; esac; }
disagree=0
for pair in C19-observability:INFO:observability-stack \
            C9-scheduler:FAIL:scheduler-backend C30-bridge-liveness:FAIL:bridge-health C20-node:WARN:node; do
  did=${pair%%:*}; rest=${pair#*:}; dsev=${rest%%:*}; owner=${rest#*:}
  [ "$(jq "[.rows[]|select(.id==\"doctor:$did\")]|length" "$foldOut")" -eq 0 ] || fail "i1 doctor:$did still a row (owner $owner)"
  oh=$(jq -r ".rows[]|select(.id==\"$owner\")|.health" "$foldOut")
  [ -n "$oh" ] || fail "i1 owner row $owner missing"
  n=$(jq "[.rows[]|select(.id==\"probe-disagree:$did\")]|length" "$foldOut")
  if [ "$(srank "$dsev")" -gt "$(rank "$oh")" ]; then
    [ "$n" -eq 1 ] || fail "i1 doctor $dsev vs $owner $oh: expected one probe-disagree:$did, got $n"
    want=$(printf '%s' "$dsev" | tr '[:upper:]' '[:lower:]')
    jq -e ".rows[]|select(.id==\"probe-disagree:$did\")|.health==\"$want\" and ((.installed.detail+.title)|contains(\"$did\") and contains(\"$owner\")) and (.fix.remedy|length>0)" "$foldOut" >/dev/null || fail "i1 probe-disagree:$did must keep the doctor's $want, name both probes, carry a remedy"
    disagree=$((disagree+1))
  else
    [ "$n" -eq 0 ] || fail "i1 probe-disagree:$did emitted though doctor $dsev does not exceed $owner $oh"
  fi
done
[ "$disagree" -ge 1 ] || fail "i1 no disagreement exercised (vacuous)"
[ "$(jq '[.rows[]|select(.id=="doctor:C16-status")]|length' "$foldOut")" -eq 0 ] || fail "i1 doctor:C16-status duplicates the status rows"
jq -e '[.rows[]|select(.id=="doctor:C1-guardrail" or .id=="doctor:C3-luna")]|length==2' "$foldOut" >/dev/null || fail "i1 unfolded doctor rows were dropped"
pass "i1 folded doctor rows leave the feed; a worse doctor verdict becomes one probe-disagree row ($disagree)"

for f in "$foldOut" "$out"; do
  bad=$(jq -r '.rows[]|select(.health=="fail" or .health=="warn")|select((.fix.remedy|type)!="string" or (.fix.remedy|test("^\\s*$")) or (.fix.remedy|test("^(tbd|todo|n/a|none|-+|\\.+)$";"i")) or (.source!="doctor" and ((.fix.remedy|length)<8 or (.fix.remedy|test("\\s")|not))))|.id' "$f") || fail "i2 jq failed on $f"
  [ -z "$bad" ] || fail "i2 fail/warn rows without a usable remedy: $bad"
done
pass "i2 every fail/warn row has a non-empty, non-placeholder remedy"

anchor="$work/anchor"; mkdir -p "$anchor/scripts/install" "$anchor/scripts/lanes"
cp "$fixtureRepo/scripts/install/manifest.json" "$anchor/scripts/install/"; cp "$fixtureRepo/scripts/lanes/lanes.json" "$anchor/scripts/lanes/"
g() { git -C "$anchor" -c user.name=t -c user.email=t@t.invalid -c commit.gpgsign=false "$@"; }
git init -q "$anchor" || fail "i3 fixture git init"
g add -A || fail "i3 fixture add"
g commit -q -m init || fail "i3 fixture commit"
g worktree add -q -b wt "$work/wt" || fail "i3 fixture worktree"
mkdir -p "$anchor/scripts/jira/dist"; echo '// built' > "$anchor/scripts/jira/dist/index.js"
wtOut="$work/wt.json"
( cd "$target" && HOME="$homeDir" \
    HIMMELCTL_CACHE_DIR="$cacheDir" HIMMELCTL_REPO_ROOT="$work/wt" \
    HIMMEL_LUNA_CONFIG_PATH="$cacheDir-luna-config.json" \
    HIMMEL_REPORT_DOCTOR="$foldDoctor" HIMMEL_REPORT_CADENCE_ROOT="$scriptRoot" \
    PATH="$fakeBin:$PATH" "$node_bin" "$wizard" report --json ) > "$wtOut" 2>/dev/null || fail "i3 report from a worktree exited non-zero"
[ "$(jq -r .base "$wtOut")" = "$anchor" ] || fail "i3 base is $(jq -r .base "$wtOut"), expected the anchor $anchor"
wtLeaks=$(jq -r --arg wt "$work/wt" '.rows[]|select(((.installed.detail//"")+(.title//"")+(.fix.remedy//""))|contains($wt))|.id' "$wtOut")
[ -z "$wtLeaks" ] || fail "i3 rows judged the worktree, not the anchor: $wtLeaks"
[ "$(jq -r '.rows[]|select(.id=="jira-cli-dist-build")|.installed.detail' "$wtOut" | grep -c "$work/wt" || true)" -eq 0 ] || fail "i3 jira-cli-dist-build names the worktree"
pass "i3 from a worktree the report resolves the station anchor"
leak=$( cd "$target" && HIMMELCTL_REPO_ROOT="$fixtureRepo" "$node_bin" -e '
  const f = require(process.argv[1]);
  try { f.buildFeed({ manifest: null, scope: "user", targetPath: ".", answers: {} }); } catch (e) {}
  process.stdout.write(process.env.HIMMELCTL_REPO_ROOT);' "$repo_root/scripts/himmelctl/lib/config-feed.js" ) || true
[ "$leak" = "$fixtureRepo" ] || fail "i4 HIMMELCTL_REPO_ROOT leaked/changed after a throwing buildFeed: $leak"
pass "i4 HIMMELCTL_REPO_ROOT restored after buildFeed throws"

bundle_lint="$repo_root/scripts/install/bundle-registry-lint.mjs"
table="$repo_root/scripts/himmelctl/lib/feed-bundles.json"
jq -e '(.bundles|type)=="array" and ([.bundles[]|has("id") and has("title")]|all)' "$out" >/dev/null || fail "j1 envelope lacks bundles [{id,title}]"
bad=$(jq -r '[.bundles[].id] as $b|.rows[]|select((.bundle|type)!="string" or (.bundle|IN($b[])|not))|.id' "$out")
[ -z "$bad" ] || fail "j1 rows with no bundle or one missing from envelope.bundles: $bad"
jq -e '.rows[]|select(.id=="doctor:C9-leak")|.bundle=="unsorted"' "$out" >/dev/null || fail "j1 an unregistered doctor id did not land in unsorted"
jq -e '.bundles[-1]|.id=="unsorted" and .title=="Unsorted"' "$out" >/dev/null || fail "j1 envelope lacks Unsorted last"
jq -e '.rows[]|select(.id=="doctor:C3-luna")|.bundle=="vault"' "$out" >/dev/null || fail "j1 doctor:C3-luna is not in vault"
pass "j1 every row has a bundle named in envelope.bundles; an unregistered id lands in unsorted"
jq -e --slurpfile t "$table" '[.bundles[]|select(.id!="unsorted")|.id] as $got|($t[0].bundles|map(.id)|map(select(. as $i|$got|index($i)))) == $got' "$out" >/dev/null || fail "j2 envelope.bundles is not in table order: $(jq -c '[.bundles[].id]' "$out")"
jq -e --slurpfile t "$table" '[.bundles[]|select(.id!="unsorted")]|all(.title as $x|$t[0].bundles|map(.title)|index($x))' "$out" >/dev/null || fail "j2 envelope titles differ from the table"
pass "j2 envelope.bundles is in table order with table titles"
jq -e '.rows|length==1' "$work/items2.json" >/dev/null || fail "j3 precondition: items2 is one row"
jq -e --slurpfile t "$table" '.rows[0].bundle=="vault" and ([.bundles[].id]==[$t[0].bundles[].id])' "$work/items2.json" >/dev/null || fail "j3 --items doctor:C3-luna envelope is not exactly the table's bundles: $(jq -c '[.bundles[].id]' "$work/items2.json")"
run_report --items doctor:C9-leak > "$work/j3.json" 2>/dev/null || fail "j3 report exited non-zero"
jq -e '.rows[0].bundle=="unsorted" and (.bundles[-1].id=="unsorted")' "$work/j3.json" >/dev/null || fail "j3 --items on the unregistered row lacks Unsorted"
pass "j3 Unsorted is in the envelope only when a surviving row uses it"
n=0
for did in $(jq -r '.rows[]|select(.id|startswith("probe-disagree:"))|.id|sub("probe-disagree:";"")' "$foldOut"); do
  exp=$(jq -r --arg id "probe-disagree:$did" '.bundles[]|select(.rows|index($id))|.id' "$table")
  own=$(jq -r --arg id "doctor:$did" '.bundles[]|select(.rows|index($id))|.id' "$table")
  if [ -z "$exp" ] || [ "$exp" != "$own" ]; then fail "j4 probe-disagree:$did table bundle '$exp' != its doctor check's '$own'"; fi
  jq -e --arg id "probe-disagree:$did" --arg b "$exp" '.rows[]|select(.id==$id)|.bundle==$b' "$foldOut" >/dev/null || fail "j4 probe-disagree:$did is not in $exp"
  n=$((n+1))
done
[ "$n" -ge 1 ] || fail "j4 no probe-disagree row exercised (vacuous)"
pass "j4 probe-disagree rows land in their doctor check's bundle ($n)"
vaultRepo="$work/vault-repo"; mkdir -p "$vaultRepo/scripts/install" "$vaultRepo/scripts/lanes"
cp "$fixtureRepo/scripts/install/manifest.json" "$vaultRepo/scripts/install/"; cp "$fixtureRepo/scripts/lanes/lanes.json" "$vaultRepo/scripts/lanes/"
printf 'HIMMEL_INITIATIVE=execute,pr\nVAULT_API_TOKEN=vault\n' > "$vaultRepo/.env"
vaultDoctor="$work/vault-doctor.sh"
cat > "$vaultDoctor" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' '{"sev":"WARN","id":"C3-luna","msg":"the vault is dirty","remedy":"commit it"}'
STUB
chmod +x "$vaultDoctor"
( cd "$target" && HOME="$homeDir" \
    HIMMELCTL_CACHE_DIR="$cacheDir" HIMMELCTL_REPO_ROOT="$vaultRepo" \
    HIMMEL_LUNA_CONFIG_PATH="$cacheDir-luna-config.json" \
    HIMMEL_REPORT_DOCTOR="$vaultDoctor" HIMMEL_REPORT_CADENCE_ROOT="$scriptRoot" \
    PATH="$fakeBin:$PATH" "$node_bin" "$wizard" report --json ) > "$work/j5.json" 2>/dev/null || fail "j5 report exited non-zero"
jq -e '.rows[]|select(.id=="doctor:C3-luna")|.title|contains("‹redacted›")' "$work/j5.json" >/dev/null || fail "j5 control: the .env value 'vault' was not redacted from a title (vacuous)"
jq -e '.rows[]|select(.id=="doctor:C3-luna")|.bundle=="vault"' "$work/j5.json" >/dev/null || fail "j5 the row's bundle was redacted"
jq -e '[.bundles[]|select(.id=="vault")]|length==1 and .[0].title=="Vault & capture"' "$work/j5.json" >/dev/null || fail "j5 the envelope's vault bundle was redacted"
pass "j5 a .env value equal to a bundle id does not rewrite bundle fields (title is still redacted)"

"$node_bin" "$bundle_lint" --root "$repo_root" >"$work/bl.out" 2>"$work/bl.err" || { cat "$work/bl.err" >&2; fail "k1 bundle lint fails on the real tree"; }
grep -q 'bundle-registry-lint: ok' "$work/bl.out" || fail "k1 bundle lint did not print ok"
pass "k1 bundle lint passes on the real tree"
bl_base="$repo_root/scripts/himmelctl/test/fixtures/bundle-lint/base"
bl_root() { rm -rf "$work/blr"; cp -R "$bl_base" "$work/blr"; }
bl_table() { printf '%s\n' "$1" > "$work/blr/scripts/himmelctl/lib/feed-bundles.json"; }
bl_expect() {
  if "$node_bin" "$bundle_lint" --root "$work/blr" >/dev/null 2>"$work/blr.err"; then fail "k $1: lint passed"; fi
  grep -q "$2" "$work/blr.err" || fail "k $1: finding does not carry '$2': $(cat "$work/blr.err")"
}
bl_root
"$node_bin" "$bundle_lint" --root "$work/blr" >/dev/null 2>"$work/blr.err" || { cat "$work/blr.err" >&2; fail "k2 the fixture base does not pass (control)"; }
printf '{"items":[{"id":"node"},{"id":"extra-item"}]}\n' > "$work/blr/scripts/install/manifest.json"
bl_expect UNMAPPED 'UNMAPPED extra-item'
bl_root; bl_table '{"bundles":[{"id":"all","title":"All","rows":["node","no*","doctor:*","probe-disagree:*","plugin:*","lane:*","flag:*","secret:*","initiative:*","pipeline-cadence","qmd-cadence","doctor-cadence","rollup-cadence"]}]}'
bl_expect MULTI 'MULTI node'
bl_root; bl_table '{"bundles":[{"id":"all","title":"All","rows":["node","ghost-row","doctor:*","probe-disagree:*","plugin:*","lane:*","flag:*","secret:*","initiative:*","pipeline-cadence","qmd-cadence","doctor-cadence","rollup-cadence"]}]}'
bl_expect DEAD 'DEAD all ghost-row'
bl_root; bl_table '{"bundles":[{"id":"all","title":"All","rows":["node","doctor:*","probe-disagree:*","plugin:*","lane:*","flag:*","secret:*","initiative:*","pipeline-cadence","qmd-cadence","doctor-cadence","rollup-cadence"]},{"id":"all","title":"Again","rows":[]}]}'
bl_expect DUPLICATE 'DUPLICATE all'
bl_root; bl_table '{"bundles":[{"id":"all","title":"All","rows":["node","doctor:*","probe-disagree:*","plugin:*","lane:*","flag:*","secret:*","initiative:*","pipeline-cadence","qmd-cadence","doctor-cadence","rollup-cadence"]},{"id":"unsorted","title":"Unsorted","rows":[]}]}'
bl_expect RESERVED 'RESERVED unsorted'
bl_root; bl_table '{"bundles":[{"id":"all","title":"All","rows":["node","doctor:*","probe-disagree:*","plugin:*","lane:*","flag:*","secret:*","initiative:*","pipeline-cadence","qmd-cadence","doctor-cadence","rollup-cadence"]},{"id":"bare","title":"No rows"}]}'
bl_expect MALFORMED 'bare'
pass "k2 bundle lint fails on UNMAPPED / MULTI / DEAD / DUPLICATE / RESERVED / malformed"
bl_root
printf '{"items":[]}\n' > "$work/blr/scripts/install/manifest.json"
printf '#!/usr/bin/env bash\n' > "$work/blr/scripts/himmel-doctor.sh"
vacRoot="$work/blr"
if "$node_bin" "$bundle_lint" --root "$vacRoot" >/dev/null 2>"$work/bl3.err"; then fail "k3 bundle lint passed an empty registry root"; fi
grep -q 'vacuously' "$work/bl3.err" || fail "k3 vacuous refusal does not say so: $(cat "$work/bl3.err")"
pass "k3 bundle lint refuses to pass vacuously"

echo "ALL PASS"
