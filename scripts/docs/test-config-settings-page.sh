#!/usr/bin/env bash
# Promise: docs/config-settings.md lists what himmelctl config knows; a difference is noticed, and the values set on this computer stay off the page
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
GEN="$HERE/gen-config-settings-page.mjs"
PAGE=docs/config-settings.md
# shellcheck source=../lib/fixture-tempdir.sh
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT
fails=0
ok() { echo "ok   $1"; }
bad() { fails=$((fails + 1)); echo "FAIL $1"; [ -z "${2:-}" ] || echo "     $2"; }

if out=$(node "$GEN" --check 2>&1); then ok 'the page lists what himmelctl config knows'; else bad 'the page lists what himmelctl config knows' "$out"; fi

mkdir -p "$TMP/home" "$TMP/conf"
echo '{"version":1,"luna":{"cadence":{"enabled":true}},"jira":{"sectorField":"sample-value"}}' > "$TMP/home/config.json"
printf 'TRACKER=local\nHIMMEL_INITIATIVE=pr\n' > "$TMP/conf/himmel.conf"
if out=$(HIMMEL_LUNA_CONFIG_PATH="$TMP/home/config.json" HIMMEL_CONFIG_DIR="$TMP/conf" node "$GEN" --check 2>&1); then
    ok 'the page is the same whatever is set on this computer'
else
    bad 'the page is the same whatever is set on this computer' "$out"
fi

COPY="$TMP/himmel"
mkdir -p "$COPY/scripts" "$COPY/docs"
for dir in himmelctl lib lanes guardrails machine-setup hooks models; do cp -R "$ROOT/scripts/$dir" "$COPY/scripts/" || exit 1; done
cp "$ROOT/$PAGE" "$COPY/docs/" || exit 1
for source in scripts/lanes/lanes.json scripts/machine-setup/full-plugin-enable.json scripts/lib/flags.tsv; do
    [ -s "$COPY/$source" ] || bad "the names on the page come from $source"
done
if out=$(node "$GEN" --check --root "$COPY" 2>&1); then ok 'the copy is fresh before a change'; else bad 'the copy is fresh before a change' "$out"; fi

noticed() {
    local what=$1 file=$2 old=$3 new=$4 row=$5
    if ! out=$(node -e 'const f=require("fs"),[p,a,b]=process.argv.slice(1),s=f.readFileSync(p,"utf8");if(s.split(a).length!==2){console.log("not once in "+p+": "+a);process.exit(1)}f.writeFileSync(p,s.split(a).join(b))' \
        "$COPY/$file" "$old" "$new"); then bad "noticed: $what" "$out"; return; fi
    out=$(node "$GEN" --check --root "$COPY" 2>&1)
    case "$?:$out" in
        1:*"run: node scripts/docs/gen-config-settings-page.mjs"*) ok "noticed: $what" ;;
        *) bad "noticed: $what" "$out"; return ;;
    esac
    if out=$(node "$GEN" --root "$COPY" 2>&1 && node "$GEN" --check --root "$COPY" 2>&1) && grep -qF -- "$row" "$COPY/$PAGE"; then
        ok "written: $what"
    else
        bad "written: $what" "$out"
    fi
}
# shellcheck disable=SC2016
{
    noticed 'a new setting in config.json' scripts/himmelctl/lib/luna-config.js \
        'jira: section(optionalObject({ ' 'jira: section(optionalObject({ sampleSwitch: BOOLEAN, ' '`jira.sampleSwitch`'
    noticed 'a new line of himmel.conf' scripts/himmelctl/lib/config-keys.json \
        '{ "name": "USER_SLUG", ' '{ "name": "SAMPLE_LINE", "class": "config", "project": true, "explanation": "A sample line.", "effect": "None." }, { "name": "USER_SLUG", ' \
        '| `SAMPLE_LINE` | A sample line. | yes |'
    noticed 'a new limit' scripts/guardrails/guards.json \
        '"limits": {' '"limits": {"sampleLimit": {"type": "integer", "default": 7, "zeroDisables": false, "knob": "SAMPLE_LIMIT"},' \
        '| `policy.limits.sampleLimit` | a whole number of 1 or more | `7` | `SAMPLE_LIMIT` |'
    noticed 'a new step' scripts/himmelctl/bin.js \
        "const INITIATIVE_WORKERS = [" "const INITIATIVE_WORKERS = ['samplestep', " '`initiative.<name>`: `samplestep`'
    noticed 'another value of a setting in himmel.conf' scripts/himmelctl/bin.js \
        "commit.tracker must be 'jira', " "commit.tracker must be 'sample', 'jira', " '`sample`, `jira`, `github`, `local` or `none`'
    noticed 'another description' scripts/himmelctl/lib/config-keys.json \
        'Jira custom field that holds the sector.' 'A sample sentence.' '| `jira.sectorField` | A sample sentence. |'
    noticed 'another exit code in the help' scripts/himmelctl/bin.js \
        'Exit: 0 done, 1 write failed,' 'Exit: 0 done, 1 sample failure,' '| 1 | sample failure |'
}

[ "$fails" -eq 0 ] || { echo "test-config-settings-page: $fails failed"; exit 1; }
echo 'test-config-settings-page: all passed'
