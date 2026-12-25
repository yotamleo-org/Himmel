#!/usr/bin/env bash
# evidence: An agent session cannot relax a guard through himmelctl config (the command hook denies it and the writer refuses it), while an unprotected setting still writes.
# not-shown: The operator's own terminal, where the guard change is accepted; the config UI, the env migrator and a live harness dispatching the hook.
# mutate: scripts/hooks/block-himmel-config-writes.sh::config_path_open "$path" || deny_cli "himmelctl config $verb on a protected path ($path)"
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
echo 'EVIDENCE-CLAIM holds'
