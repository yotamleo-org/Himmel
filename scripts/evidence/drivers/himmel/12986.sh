#!/usr/bin/env bash
# evidence: a T3 settings file that already carries claudeAgent_creative gets that instance adopted by provider-instances.sh from the registry's Claude creative profile, which resolves to as many plugins as the registry lists for it, with no second instance made.
# not-shown: the --apply write to the operator's real T3 Code settings file and a live Claude thread started on the instance
# mutate: scripts/lanes/plugin-profiles.mjs::for (const id of (Array.isArray(spec?.enable) ? spec.enable : [])) enabledPlugins[id] = true;
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
gen="$PWD/scripts/t3/provider-instances.sh"
[ -f "$gen" ] || { echo "setup: provider-instances.sh absent"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq absent"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: node absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-12986.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture dir
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home/.himmel" "$w/t3/userdata" || { echo "setup: no fixture dirs"; exit 2; }
s="$w/t3/userdata/settings.json"
printf '%s\n' '{"t3":{"instance_narrow":[]}}' >"$w/home/.himmel/config.json"
printf '%s\n' '{"providerInstances":{"claudeAgent_creative":{"driver":"claudeAgent","displayName":"Claude (creative)","enabled":true}}}' >"$s"

echo "== the registry's creative profile"
n="$(node scripts/lanes/plugin-profiles.mjs creative 2>&1 | jq '[.enabledPlugins[] | select(.)] | length' 2>/dev/null)"
want="$(jq '.profiles.creative as $c | (.base - ($c.drop // []) - ($c.nativeDrop // []) + $c.enable + .floor) | unique | length' scripts/lanes/plugin-profiles.json 2>/dev/null)"
echo "creative resolves to ${n:-no} enabled plugins; the registry lists ${want:-none}"
echo "== dry run over a settings file that already carries claudeAgent_creative"
out="$(HOME="$w/home" HIMMEL_TMP_ROOT="$w/disk" HIMMEL_TEST_FIXTURE=1 bash "$gen" --dry-run --only claudeAgent_creative --settings-file "$s" 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^[-+ ]+"(claudeAgent[A-Za-z0-9_.-]*)": \{|"launchArgs"' | sed -E "s#--settings [^ \"]*/#--settings <launch-profiles>/#"
echo "instance_narrow list: $(grep '^claudeAgent' <<<"$out" | tr '\n' ' ')"
[ "$rc" = 0 ] || fail "the dry run exited $rc"
grep -qx 'claudeAgent_creative' <<<"$out" || fail "claudeAgent_creative is unknown to the registry: it is not on the instance_narrow list"
grep -qE '^\+ +"launchArgs": "--settings [^ ]*/creative\.json' <<<"$out" || fail "claudeAgent_creative did not get the creative profile's settings"
grep -qE '^\+ +"claudeAgent_[A-Za-z0-9_.-]*": \{' <<<"$out" && fail "the dry run would add a second Claude instance"
[ "${want:-0}" -gt 0 ] && [ "$n" = "$want" ] || fail "creative resolves to ${n:-no} plugins, the registry lists ${want:-none}"
echo "EVIDENCE-CLAIM holds"
