#!/usr/bin/env bash
# evidence: a ~/.jq that redefines test() to answer false no longer opens a guard: guard-t3-thread-tools.sh still refuses a chief-shaped thread title, with and without that file.
# verify: fix
# mutate: scripts/hooks/guard-t3-thread-tools.sh::guard-t3-thread-tools.sh: lib/hook-jq.sh missing
# not-shown: the other hooks this change moves to the jq wrapper; this proof drives guard-t3-thread-tools.sh only
set -u

hook=scripts/hooks/guard-t3-thread-tools.sh
[ -f "$hook" ] || { echo "EVIDENCE-CLAIM fails: hook-absent"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq not on PATH"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-11540.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/user" "$w/t3/userdata" "$w/config" || { echo "setup: no scratch home"; exit 2; }
printf '%s\n' '{"providerInstances":{"codex":{"driver":"codex","enabled":true}}}' >"$w/t3/userdata/settings.json"
payload='{"tool_name":"mcp__t3-code__t3_thread_update","tool_input":{"threadId":"t","title":"Release-chief"}}'

verdict() {
    printf '%s' "$payload" | env -u HIMMEL_CONSOLE -u HIMMEL_CONSOLE_LEG -u HIMMEL_MAINTAINER_ACTION -u T3_THREAD_TOOLS_OK -u T3M_DB \
        HOME="$w/user" T3CODE_HOME="$w/t3" HIMMEL_CONFIG_DIR="$w/config" HIMMEL_GUARD_REFUSALS_LOG="$w/refusals.log" \
        bash "$hook" >/dev/null 2>"$w/err"
    echo "$?"
}
bad=""

echo "== without a ~/.jq the chief title is refused"
rc=$(verdict)
echo "   exit $rc"
[ "$rc" = 2 ] || bad="$bad control-rc$rc"
grep -q 'chief-shaped thread title' "$w/err" || bad="$bad control-reason"

echo "== with a ~/.jq that makes test() answer false the chief title is still refused"
printf '%s\n' "def test(\$re): false;" "def test(\$re; \$flags): false;" >"$w/user/.jq"
[ "$(HOME="$w/user" command jq -n '"a" | test("a")')" = false ] || { echo "setup: this jq does not load ~/.jq"; exit 2; }
rc=$(verdict)
echo "   exit $rc"
[ "$rc" = 2 ] || bad="$bad hostile-rc$rc"
grep -q 'chief-shaped thread title' "$w/err" || bad="$bad hostile-reason"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
