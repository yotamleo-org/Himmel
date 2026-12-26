#!/usr/bin/env bash
# Smoke test for scripts/hooks/block-rogue-claude-schedule.sh.
#
# Usage: bash scripts/hooks/test-block-rogue-claude-schedule.sh
#
# Exit codes:
#   0 — all cases passed
#   1 — at least one case failed
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/block-rogue-claude-schedule.sh"
[ -x "$HOOK" ] || chmod +x "$HOOK"

FAILED=0
WG_TMP="$(mktemp -d -t rogue-sched.XXXXXX)" || exit 1
trap 'rm -rf "$WG_TMP"' EXIT
WG_ON_CFG="$WG_TMP/wg-on"
mkdir -p "$WG_ON_CFG"
printf '{"policy":{"workflowGuards":{"rogue_claude_schedule":true}}}\n' > "$WG_ON_CFG/config.json"

run_case() {
    local input="$1"
    local env_assign="${2:-}"
    if [ -n "$env_assign" ]; then
        printf '%s' "$input" | HIMMEL_CONFIG_DIR="$WG_ON_CFG" env "$env_assign" bash "$HOOK" >/dev/null 2>&1
    else
        printf '%s' "$input" | HIMMEL_CONFIG_DIR="$WG_ON_CFG" bash "$HOOK" >/dev/null 2>&1
    fi
    echo "$?"
}

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}

j_bash()  { printf '{"tool_name":"Bash","tool_input":{"command":%s}}'  "$(printf '%s' "$1" | jq -Rs .)"; }
j_pwsh()  { printf '{"tool_name":"PowerShell","tool_input":{"command":%s}}' "$(printf '%s' "$1" | jq -Rs .)"; }

# shellcheck disable=SC2016
INCIDENT='$claude = "C:\Users\u\.local\bin\claude.exe"
Set-Content -Path $bat640 -Value "`"$claude`" `"load /c/.../next-session.md overnight mode`"" -Encoding ASCII
schtasks /create /tn "HIMMEL-Arm-640-detector" /tr "$bat640" /sc ONCE /st 04:30 /f'

assert_rc "incident (PowerShell)"      2 "$(run_case "$(j_pwsh "$INCIDENT")")"
assert_rc "schtasks /create /tr claude.exe"       2 "$(run_case "$(j_bash 'schtasks /create /tn X /tr "C:\\Users\\u\\.local\\bin\\claude.exe load h" /sc ONCE /st 04:30 /f')")"
assert_rc "schtasks /create bareword claude"      2 "$(run_case "$(j_bash 'schtasks /create /tn X /tr "claude \"load h\"" /sc ONCE /st 09:00 /f')")"
assert_rc "Register-ScheduledTask claude.exe"     2 "$(run_case "$(j_pwsh 'Register-ScheduledTask -TaskName X -Action (New-ScheduledTaskAction -Execute "claude.exe" -Argument "load h")')")"
assert_rc "Register-ScheduledJob claude.exe"      2 "$(run_case "$(j_pwsh 'Register-ScheduledJob -Name X -ScriptBlock { claude.exe "load h" }')")"
assert_rc "schtasks /create /tr claude.cmd"       2 "$(run_case "$(j_bash 'schtasks /create /tn X /tr "C:\\Users\\u\\.local\\bin\\claude.cmd load h" /sc ONCE /st 09:00 /f')")"
assert_rc "crontab install claude"                2 "$(run_case "$(j_bash 'echo "30 4 * * * /home/u/.local/bin/claude \"load h\"" | crontab -')")"
assert_rc "at now claude"                         2 "$(run_case "$(j_bash 'echo "claude \"load h\"" | at now + 1 hour')")"

assert_rc "sanctioned arm-resume.sh"              0 "$(run_case "$(j_bash 'bash scripts/handover/arm-resume.sh --time 04:30 --handover /c/h/next-session.md')")"
assert_rc "sanctioned pipeline-cadence arm"       0 "$(run_case "$(j_bash 'bash scripts/luna/pipeline-cadence.sh arm --harvest-time 02:00')")"
assert_rc "schtasks /query (read, no create)"     0 "$(run_case "$(j_bash 'schtasks /query /tn HIMMEL-Pipeline-Harvest /fo LIST')")"
assert_rc "schtasks /create non-claude task"      0 "$(run_case "$(j_bash 'schtasks /create /tn Backup /tr "robocopy C:\\a C:\\b" /sc DAILY /st 01:00 /f')")"
assert_rc "crontab -l (read)"                     0 "$(run_case "$(j_bash 'crontab -l')")"
assert_rc "plain claude launch (not scheduled)"   0 "$(run_case "$(j_bash 'claude "do a thing"')")"
assert_rc "cat ~/.claude/settings.json"           0 "$(run_case "$(j_bash 'cat ~/.claude/settings.json')")"
assert_rc "git commit msg mentioning claude+at"   0 "$(run_case "$(j_bash 'git commit -m "fire claude at 0430"')")"
assert_rc "multi-line commit claude+at (prose)"   0 "$(run_case "$(j_bash "$(printf 'git commit -m "fix claude bug\nat 0430 it still failed"')")")"
assert_rc "schtasks /create backup of .claude"    0 "$(run_case "$(j_bash 'schtasks /create /tn Backup /tr "robocopy C:\\Users\\u\\.claude C:\\backup" /sc DAILY /st 01:00 /f')")"
assert_rc "sanctioned schedule-resume.sh"         0 "$(run_case "$(j_bash 'bash scripts/handover/schedule-resume.sh --time 04:30 --handover /c/h.md')")"
assert_rc "non-Bash/PS tool ignored"              0 "$(run_case '{"tool_name":"Read","tool_input":{"file_path":"x"}}')"

assert_rc "short-circuit literal-dot pin"         2 "$(run_case "$(j_bash 'schtasks /create /tn X /tr "C:/tmp/arm-resume_sh claude.exe" /sc ONCE /st 04:30 /f')")"
assert_rc "mycrontab (no command position)"       0 "$(run_case "$(j_bash 'mycrontab claude.exe --version')")"
assert_rc "crontab at end anchor + claude.exe"    2 "$(run_case "$(j_bash 'claude.exe --version; echo "0 4 * * * x" | crontab')")"
assert_rc "; at 0430 claude.exe"                  2 "$(run_case "$(j_bash 'echo hi; at 0430 /usr/bin/claude.exe')")"
assert_rc "at the end (no timespec)"              0 "$(run_case "$(j_bash 'echo claude.exe at the end')")"
assert_rc "cat 0430.txt (at inside cat)"          0 "$(run_case "$(j_bash 'cat 0430.txt claude.exe')")"
assert_rc "schtasks /create /tr claude.ps1"       2 "$(run_case "$(j_bash 'schtasks /create /tn X /tr "C:/bin/claude.ps1 load h" /sc ONCE /st 04:30 /f')")"
assert_rc "schtasks /create /tr claude.bat"       0 "$(run_case "$(j_bash 'schtasks /create /tn X /tr "claude.bat load h" /sc ONCE /st 04:30 /f')")"
assert_rc "backslash-path \\claude + space"       2 "$(run_case "$(j_bash 'schtasks /create /tn X /tr "C:\bin\claude load h" /sc ONCE /st 04:30 /f')")"
assert_rc "/claude at end anchor"                 2 "$(run_case "$(j_bash 'schtasks /create /tn X /tr /usr/local/bin/claude')")"
assert_rc "schtasks /create claudette (near-miss)" 0 "$(run_case "$(j_bash 'schtasks /create /tn X /tr "claudette run" /sc ONCE /st 04:30 /f')")"

assert_rc "incident + ROGUE_SCHEDULE_OK=1"        0 "$(run_case "$(j_pwsh "$INCIDENT")" "ROGUE_SCHEDULE_OK=1")"

WG_EMPTY_CFG="$WG_TMP/wg-empty"
mkdir -p "$WG_EMPTY_CFG"
printf '{}\n' > "$WG_EMPTY_CFG/config.json"
assert_rc "default OFF allows incident (PowerShell)" 0 "$(printf '%s' "$(j_pwsh "$INCIDENT")" | HIMMEL_CONFIG_DIR="$WG_EMPTY_CFG" bash "$HOOK" >/dev/null 2>&1; echo "$?")"
assert_rc "default OFF allows crontab install claude" 0 "$(printf '%s' "$(j_bash 'echo "30 4 * * * /home/u/.local/bin/claude \"load h\"" | crontab -')" | HIMMEL_CONFIG_DIR="$WG_EMPTY_CFG" bash "$HOOK" >/dev/null 2>&1; echo "$?")"

NOLIB="$WG_TMP/nolib/scripts/hooks"
mkdir -p "$NOLIB"
cp "$HOOK" "$NOLIB/"
cp -R "$(dirname "$HOOK")/lib" "$NOLIB/"
NOLIB_HOOK="$NOLIB/$(basename "$HOOK")"
assert_rc "missing workflow-guards.sh still denies" 2 "$(printf '%s' "$(j_pwsh "$INCIDENT")" | HIMMEL_CONFIG_DIR="$WG_EMPTY_CFG.d" bash "$NOLIB_HOOK" >/dev/null 2>&1; echo "$?")"

cp -R "$(dirname "$HOOK")/../lib" "$WG_TMP/nolib/scripts/lib"
cat > "$WG_TMP/nolib/scripts/lib/workflow-guards.sh" <<'EOF'
workflow_guard_enabled() {
    echo "asked $1" >> "$ASKED"
    [ "$ANSWER" != warn ] || echo "reminder" >&2
    [ "$ANSWER" = on ]
}
EOF
STUB_BIN="$WG_TMP/nojq-bin"
mkdir -p "$STUB_BIN"
for t in bash cat dirname tr; do ln -s "$(command -v "$t")" "$STUB_BIN/$t"; done
export ASKED="$WG_TMP/asked"
ask_case() {
    local label="$1" answer="$2" want="$3" input="$4" rc=0 asked=0 text
    shift 4
    rm -f "$ASKED"
    printf '%s' "$input" | env ANSWER="$answer" "$@" bash "$NOLIB_HOOK" >"$WG_TMP/out" 2>"$WG_TMP/err" || rc=$?
    [ ! -e "$ASKED" ] || asked=$(grep -c . "$ASKED")
    text=silent
    if grep -q reminder "$WG_TMP/err"; then text=reminder; fi
    if grep -q "block-rogue-claude-schedule: refusing" "$WG_TMP/err"; then text=refusal; fi
    if grep -q "jq not on PATH" "$WG_TMP/err"; then text=no-jq; fi
    [ "$text" != silent ] || [ ! -s "$WG_TMP/err" ] || text="other: $(cat "$WG_TMP/err")"
    [ ! -s "$WG_TMP/out" ] || text="$text and stdout"
    assert_rc "$label" "$want" "rc $rc, asked $asked, $text"
}
HIT="$(j_bash 'echo "0 4 * * * /usr/bin/claude x" | crontab -')"
for answer in on off warn; do
    ask_case "$answer: a harmless command is not asked about" "$answer" "rc 0, asked 0, silent" "$(j_bash 'ls -la')"
    ask_case "$answer: damaged input is not asked about" "$answer" "rc 0, asked 0, silent" "not json"
    ask_case "$answer: a sanctioned script is not asked about" "$answer" "rc 0, asked 0, silent" "$(j_bash 'bash scripts/handover/arm-resume.sh; crontab /bin/claude')"
done
ask_case "on: a scheduled claude is asked about and refused" on "rc 2, asked 1, refusal" "$HIT"
ask_case "off: a scheduled claude is asked about and passes" off "rc 0, asked 1, silent" "$HIT"
ask_case "warn: a scheduled claude passes with the reminder" warn "rc 0, asked 1, reminder" "$HIT"
ask_case "on: the bypass still passes" on "rc 0, asked 1, silent" "$HIT" ROGUE_SCHEDULE_OK=1
ask_case "on: without jq every command is refused" on "rc 2, asked 1, no-jq" "$(j_bash 'ls -la')" PATH="$STUB_BIN"
ask_case "off: without jq the answer is asked first" off "rc 0, asked 1, silent" "$HIT" PATH="$STUB_BIN"
damaged_case() {
    local label="$1" want="$2" input="$3" rc=0 text=silent
    printf '%s' "$input" | LC_ALL=C bash "$NOLIB_HOOK" >"$WG_TMP/out" 2>"$WG_TMP/err" || rc=$?
    [ ! -s "$WG_TMP/err" ] || text="other: $(cat "$WG_TMP/err")"
    if grep -q "workflow-guards.sh: line 1: syntax error" "$WG_TMP/err"; then text="syntax error"; fi
    assert_rc "$label" "$want" "rc $rc, $text"
}
echo 'if then' > "$WG_TMP/nolib/scripts/lib/workflow-guards.sh"
damaged_case "workflow-guards.sh with a syntax error: a harmless command is refused" "rc 2, syntax error" "$(j_bash 'ls -la')"
damaged_case "workflow-guards.sh with a syntax error: a scheduled claude is refused" "rc 2, syntax error" "$HIT"
echo false > "$WG_TMP/nolib/scripts/lib/workflow-guards.sh"
damaged_case "workflow-guards.sh that ends with a failure: the hook ends with it" "rc 1, silent" "$(j_bash 'ls -la')"

if [ "$FAILED" -ne 0 ]; then
    echo "FAILED: $FAILED case(s)"
    exit 1
fi
echo "All block-rogue-claude-schedule cases passed."
exit 0
