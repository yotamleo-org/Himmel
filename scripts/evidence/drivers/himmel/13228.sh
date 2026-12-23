#!/usr/bin/env bash
# evidence: the doctor fails on a project Codex hook entry whose approval is stale, and is OK once it is approved (https://developers.openai.com/codex/hooks)
# verify: fix
# mutate: scripts/himmel-doctor.sh::run_check C148 check_c148_codex_hook_trust
# not-shown: a real codex app-server (a stand-in answers hooks/list, https://developers.openai.com/codex/hooks), the update report (its suite covers it) and macOS
set -uo pipefail

command -v node >/dev/null 2>&1 || { echo "setup: no node"; exit 2; }
[ -f scripts/himmel-doctor.sh ] || { echo "setup: no doctor"; exit 2; }
t="$(mktemp -d "${TMPDIR:-/tmp}/ev-13228.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$t"' EXIT

cat > "$t/codex" <<'STUB'
#!/usr/bin/env bash
read -r _; printf '{"id":1,"result":{}}\n'
read -r _; read -r _
printf '{"id":2,"result":{"data":[{"cwd":"/s","errors":[],"hooks":[{"key":"/s/.codex/hooks.json:pre_tool_use:0:0","source":"project","pluginId":null,"trustStatus":"%s","matcher":"Bash","command":"bash run-hook.sh --sandbox block-git-stash.sh"}]}]}}\n' "$STUB_STATUS"
cat > /dev/null
STUB
chmod +x "$t/codex"

doctor() { STUB_STATUS="$1" DOCTOR_CODEX_BIN="$t/codex" bash scripts/himmel-doctor.sh --root "$PWD" --only C148 --no-color 2>&1; }

stale=$(doctor modified)
stale_rc=$?
approved=$(doctor trusted)
approved_rc=$?
printf 'stale (exit %s):\n%s\napproved (exit %s):\n%s\n' "$stale_rc" "$stale" "$approved_rc" "$approved"

if [ "$stale_rc" -eq 1 ] && grep 'FAIL C148-codex-hook-trust: .*pre_tool_use:0:0.*block-git-stash.sh' <<< "$stale" >/dev/null \
    && [ "$approved_rc" -eq 0 ] && grep 'OK   C148-codex-hook-trust' <<< "$approved" >/dev/null; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: the doctor did not tell a stale Codex hook approval from a current one"
exit 1
