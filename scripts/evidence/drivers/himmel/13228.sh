#!/usr/bin/env bash
# evidence: the doctor and the session-start alarm report a project Codex hook entry whose approval is stale, and do not once it is approved (https://developers.openai.com/codex/hooks)
# verify: fix
# mutate: scripts/hooks/check-update-available.sh::../codex/hook-trust-alarm.sh
# not-shown: a real codex app-server (a stand-in answers hooks/list, https://developers.openai.com/codex/hooks), the update report (its suite covers it) and macOS
set -uo pipefail

setup_failed() { printf 'setup: %s\n' "$1"; exit 2; }
mismatch() { printf 'EVIDENCE-CLAIM fails: %s\n' "$1"; exit 1; }
command -v node >/dev/null 2>&1 || setup_failed "no node"
[ -r scripts/himmel-doctor.sh ] && [ -r scripts/hooks/check-update-available.sh ] || setup_failed "missing program"
[ -n "${TMPDIR:-}" ] || setup_failed "no scratch root"
t="$(mktemp -d "${TMPDIR:?}/ev-13228.XXXXXX" 2>/dev/null)" || setup_failed "no scratch directory" # prim-ok: standalone recorder driver
trap 'rm -rf "$t" 2>/dev/null' EXIT

cat 2>/dev/null > "$t/codex" <<'STUB' || setup_failed "cannot create stand-in"
#!/usr/bin/env bash
[ "${1:-}" = app-server ] || exit 2
touch "$STUB_MARK" || exit 2
read -r _; printf '{"id":1,"result":{}}\n'
read -r _; read -r _
printf '{"id":2,"result":{"data":[{"cwd":"/s","errors":[],"hooks":[{"key":"/s/.codex/hooks.json:pre_tool_use:0:0","source":"project","pluginId":null,"trustStatus":"%s","matcher":"Bash","command":"bash run-hook.sh --sandbox block-git-stash.sh"}]}]}}\n' "$STUB_STATUS"
cat > /dev/null
STUB
chmod +x "$t/codex" 2>/dev/null || setup_failed "cannot prepare stand-in"
mkdir -p "$t/state" "$t/codex-conf" 2>/dev/null || setup_failed "cannot prepare state"
touch "$t/state/himmel-update-check-last" 2>/dev/null || setup_failed "cannot prepare update stamp"

mkdir -p "$t/repo" && cp -R scripts .codex "$t/repo/" 2>/dev/null || setup_failed "cannot copy the checkout"
g() { git -C "$t/repo" -c user.name=t -c user.email=t@t "$@"; }
{ g init -q && g add -f .codex && g commit -qm base && g update-ref refs/remotes/origin/main HEAD; } || setup_failed "cannot give the copy a main"

doctor() {
    STUB_STATUS="$1" STUB_MARK="$t/doctor-$1" DOCTOR_CODEX_BIN="$t/codex" \
        bash scripts/himmel-doctor.sh --root "$t/repo" --only C148 --no-color 2>&1
}

stale=$(doctor modified)
stale_rc=$?
approved=$(doctor trusted)
approved_rc=$?
[ -f "$t/doctor-modified" ] && [ -f "$t/doctor-trusted" ] || setup_failed "doctor probe did not run"
case "$stale_rc/$approved_rc" in [01]/[01]) ;; *) setup_failed "doctor could not finish" ;; esac
case "$stale$approved" in *"C148-codex-hook-trust: not checked:"*) setup_failed "doctor probe could not finish" ;; esac
if [ "$stale_rc" -ne 1 ] || ! grep 'FAIL C148-codex-hook-trust: .*pre_tool_use:0:0.*block-git-stash.sh' <<< "$stale" >/dev/null; then
    mismatch "doctor missed the stale project approval"
fi
if [ "$approved_rc" -ne 0 ] || ! grep 'OK   C148-codex-hook-trust' <<< "$approved" >/dev/null; then
    mismatch "doctor did not confirm the approval"
fi
echo "doctor reports stale and approved entries"

alarm() {
    STUB_STATUS="$1" STUB_MARK="$t/alarm-$1" HIMMEL_CODEX_BIN="$t/codex" CODEX_HOME="$t/codex-conf" CLAUDE_PROJECT_DIR="$PWD" \
        UPDATE_CHECK_STATE_DIR="$t/state" UPDATE_CHECK_DISABLE=0 bash scripts/hooks/check-update-available.sh 2>&1
}

alarm_stale=$(alarm modified) || setup_failed "session hook could not finish"
case "$alarm_stale" in *"not checked:"*) setup_failed "session probe could not finish" ;; esac
if [ ! -f "$t/alarm-modified" ] || [[ "$alarm_stale" != *"1 himmel hook entries are not approved"* || "$alarm_stale" != *"type /hooks"* ]]; then
    mismatch "session start missed the stale approval or the approval steps"
fi
echo "session start gives the count and approval steps"
printf '[hooks.state."/s/.codex/hooks.json:pre_tool_use:0:0"]\ntrusted_hash = "approved"\n' 2>/dev/null > "$t/codex-conf/config.toml" || setup_failed "cannot record approval"
alarm_approved=$(alarm trusted) || setup_failed "session hook could not finish"
case "$alarm_approved" in *"not checked:"*) setup_failed "session probe could not finish" ;; esac
[ -f "$t/alarm-trusted" ] && [ -z "$alarm_approved" ] || mismatch "session start did not confirm the approval quietly"
echo "session start rechecks and stays quiet after approval"
echo "EVIDENCE-CLAIM holds"
exit 0
