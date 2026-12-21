#!/usr/bin/env bash
# verify: feature
# evidence: An agent session cannot relax a guard through himmelctl config while an unprotected setting still writes, and the lane resolver accepts overlays.lanes equal to lanes.local.json, refuses a differing lanes.local.json with rc 2, and himmelctl config migrate moves the legacy lanes file in only on --apply.
# not-shown: The operator's own terminal, where the guard change is accepted; the config UI, the critics, transcriber and Firecrawl overlay readers, and a live harness dispatching the hook. Source: https://github.com/yotamleo-org/Himmel
# mutate: scripts/lib/unified-overlay.cjs:54
set -uo pipefail
umask 077
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

work=$(mktemp -d "${TMPDIR:?}/config-sdk.XXXXXX") || exit 2 # prim-ok: isolated evidence sandbox
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/station" || exit 2
cfg="$work/station/config.json"
printf '{"version":1}\n' > "$cfg" || exit 2
export HOME="$work" HIMMEL_CONFIG_DIR="$work/station" HIMMEL_CONFIG_AUDIT_DIR="$work/state" \
    HIMMEL_CONFIG_AUDIT_ENV_FILE="$work/no.env" "HIMMEL_""LUNA_CONFIG_PATH"="$cfg" CODEX_THREAD_ID=evidence

line='himmelctl config set policy.guards.read-clamp off'
payload=$(jq -nc --arg c "$line" '{tool_name:"Bash",tool_input:{command:$c}}') || exit 2
printf '%s' "$payload" | bash scripts/hooks/block-himmel-config-writes.sh >/dev/null 2>&1
rc=$?
echo "hook: $line -> exit $rc"
[ "$rc" = 2 ] || fail "the command hook allowed the guard write"

node scripts/himmelctl/bin.js config set policy.guards.read-clamp off >/dev/null 2>&1
rc=$?
echo "writer: set the guard under an agent marker -> exit $rc"
[ "$rc" = 3 ] || fail "the writer did not refuse the guard write as operator-only"

node scripts/himmelctl/bin.js config set reports.report_day utc >/dev/null 2>&1
rc=$?
echo "writer: set reports.report_day -> exit $rc"
[ "$rc" = 0 ] || fail "the unprotected setting was not written"

# shellcheck disable=SC2016
got=$(node -e 'const d = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); process.stdout.write(`${d.reports?.report_day} ${d.policy === undefined}`)' "$cfg") || exit 2
echo "config.json: report_day and no policy block -> $got"
[ "$got" = "utc true" ] || fail "config.json holds '$got'"
mkdir -p "$work/cache" || exit 2
export HIMMELCTL_CACHE_DIR="$work/cache"
unset LANES_REGISTRY WHISPER_MODEL FIRECRAWL_BASE_URL
lane='{"lanes":[{"id":"zz-evidence-lane","class":"impl","bestFor":"x","effort":"low","probe":{"kind":"always"}}]}'
printf '%s\n' "$lane" > "$work/cache/lanes.local.json"
before=$(sha256sum "$cfg" | cut -d' ' -f1)

out=$(node scripts/himmelctl/bin.js config migrate 2>&1)
rc=$?
echo "migrate dry run -> exit $rc"
[ "$rc" = 0 ] || fail "the migrate dry run exited $rc"
case "$out" in *"overlays.lanes"*) ;; *) fail "the dry run did not name overlays.lanes" ;; esac
[ "$(sha256sum "$cfg" | cut -d' ' -f1)" = "$before" ] || fail "the dry run wrote config.json"

out=$(node scripts/himmelctl/bin.js config migrate --apply 2>&1)
rc=$?
echo "migrate --apply -> exit $rc"
[ "$rc" = 0 ] || echo "$out"
[ "$rc" = 0 ] || fail "migrate --apply exited $rc"

ids=$(node scripts/lanes/resolve.mjs --json 2>&1 | jq -r '.[].id' 2>/dev/null | grep -c '^zz-evidence-lane$')
echo "resolver with the migrated overlay and the equal legacy file -> $ids"
[ "$ids" = 1 ] || fail "the resolver refused or lost the lane when overlays.lanes equals lanes.local.json"

printf '%s\n' '{"lanes":[{"id":"zz-other","class":"impl","bestFor":"x","effort":"low","probe":{"kind":"always"}}]}' > "$work/cache/lanes.local.json"
err=$(node scripts/lanes/resolve.mjs --json 2>&1 >/dev/null)
rc=$?
echo "resolver with a differing lanes.local.json -> exit $rc"
[ "$rc" = 2 ] || fail "the resolver did not refuse differing overlays (exit $rc)"
case "$err" in *conflict*) ;; *) fail "the refusal does not say conflict" ;; esac
echo 'EVIDENCE-CLAIM holds'
