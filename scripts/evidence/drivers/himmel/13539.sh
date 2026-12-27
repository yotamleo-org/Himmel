#!/usr/bin/env bash
# evidence: an agent's T3 launch onto an instance whose launch line names a fixed profile path is allowed when the file's sha256 stands in the record beside it, and refused when the file differs from that sum
# verify: fix
# mutate: scripts/hooks/guard-t3-thread-tools.sh::elif [ "$got" != "$want" ]; then file_why=
# not-shown: a running T3 Code server (https://github.com/pingdotgg/t3code) and the launch that follows an allow; the settings file, the profile and the record are made up
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
guard="$PWD/scripts/hooks/guard-t3-thread-tools.sh"
[ -f "$guard" ] || fail "run this driver from the repository root"
. scripts/lib/prim.sh || fail "no prim.sh"
w="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" T3CODE_HOME="$w/t3" HIMMEL_PROFILE_SETTINGS_DIR="$w/lp" HIMMEL_GUARD_REFUSALS_LOG="$w/refusals.jsonl"
unset T3_THREAD_TOOLS_OK
mkdir -p "$HOME" "$T3CODE_HOME/userdata" "$w/lp/t3" || fail "fixture folders"
printf '{}\n' > "$w/lp/t3/worker.json"
sum="$(if command -v sha256sum >/dev/null 2>&1; then sha256sum "$w/lp/t3/worker.json"; else shasum -a 256 "$w/lp/t3/worker.json"; fi | cut -c1-64)"
jq -cn --arg s "$T3CODE_HOME/userdata/settings.json" --arg h "$sum" '{v: 1, settings_file: $s, files: {"worker.json": $h}}' > "$w/lp/t3/approved.json"
jq -cn --arg a "--settings $w/lp/t3/worker.json" '{providerInstances: {claudeAgent_worker: {driver: "claudeAgent", enabled: true, config: {launchArgs: $a}}}}' > "$T3CODE_HOME/userdata/settings.json"
call='{"tool_name":"mcp__t3-code__delegate_task","tool_input":{"task":"x","target":{"providerInstanceId":"claudeAgent_worker"}}}'

out="$(printf '%s' "$call" | bash "$guard" 2>&1)"; rc=$?
echo "the file matches the record: exit $rc"
[ "$rc" = 0 ] || fail "a matching fixed path is refused: $out"
printf 'x' >> "$w/lp/t3/worker.json"
out="$(printf '%s' "$call" | bash "$guard" 2>&1)"; rc=$?
echo "the file was changed by hand: exit $rc"
[ "$rc" = 2 ] || fail "a changed file is not refused"
grep -q 'does not match the approved sum' <<<"$out" || fail "the refusal is not about the sum: $out"
echo "EVIDENCE-CLAIM holds"
