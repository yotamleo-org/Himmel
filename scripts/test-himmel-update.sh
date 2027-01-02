#!/usr/bin/env bash
# himmel-update.sh resolves its own repo root via BASH_SOURCE/.. and cd's there,
# so we test it by COPYING it into a throwaway mock clone and running it from
# inside that clone — same technique as test-himmel-update-check.sh, sharing
# its channel-fixture helpers via scripts/lib/himmel-update-fixtures.sh.
#
# Bash 3.2 compatible.

set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/himmel-update.sh"

if [ ! -f "$SCRIPT" ]; then
    echo "FAIL: $SCRIPT not found" >&2
    exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-$HOME}/himmel-update.XXXXXX")" || exit 1
TMP="$(cd "$TMP" && pwd -P)" || exit 1
trap 'rm -rf "$TMP"' EXIT

mkdir "$TMP/npm-bin" && printf '#!/bin/sh\nexit 1\n' > "$TMP/npm-bin/npm" && chmod +x "$TMP/npm-bin/npm" || exit 1
export PATH="$TMP/npm-bin:$PATH"

export HIMMELCTL_CACHE_DIR="$TMP/himmelctl-cache"
mkdir -p "$HIMMELCTL_CACHE_DIR"
unset HIMMEL_UPDATE_CHANNEL

export HOME="$TMP/suite-home"
export CLAUDE_CONFIG_DIR="$TMP/suite-no-claude-config"
mkdir -p "$HOME/.claude/plugins"
printf '{"himmel":{"source":{"source":"directory","path":"/stub/marketplace"}}}\n' \
    > "$HOME/.claude/plugins/known_marketplaces.json"

export STUB_CALLS="$TMP/claude-calls.log"
export HIMMEL_UPDATE_CLAUDE_BIN="$TMP/stub-claude"
cat > "$HIMMEL_UPDATE_CLAUDE_BIN" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_CALLS"
[ "$#" -eq 4 ] && [ "$*" = "plugin marketplace update himmel" ] || exit 2
grep -q '"himmel"' "$HOME/.claude/plugins/known_marketplaces.json"
STUB
chmod +x "$HIMMEL_UPDATE_CLAUDE_BIN"

# shellcheck source=lib/himmel-update-fixtures.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/himmel-update-fixtures.sh"

echo "Test 19 (residual): malformed profile channel does not abort an unrelated --only marketplace item"
make_repo_channel
PROFILE_DIR="$TMP/th19-profile"
mkdir -p "$PROFILE_DIR"
printf '{"channel":false}\n' > "$PROFILE_DIR/install-profile.json"

capture_only_marketplace_rc_and_calls() {
    : > "$STUB_CALLS"
    rc=0
    env -u CLAUDE_CONFIG_DIR HIMMELCTL_CACHE_DIR="$PROFILE_DIR" bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only marketplace >/dev/null 2>&1 || rc=$?
    calls="$(cat "$STUB_CALLS")"
}

capture_only_marketplace_rc_and_calls
assert_eq "malformed channel: --only marketplace (unrelated item) still exits 0" "0" "$rc"
assert_eq "--only marketplace calls the marketplace update once" "plugin marketplace update himmel" "$calls"

echo "Test 19 RED control: himmel-update.sh without the marketplace update"
# shellcheck disable=SC2016 # the sed pattern matches the literal $claude_bin
sed 's/"$claude_bin"  *plugin  *marketplace  *update  *himmel/true/' "$SCRIPT" > "$CHECKOUT_DIR/scripts/himmel-update.sh"
mutated=yes
if cmp -s "$SCRIPT" "$CHECKOUT_DIR/scripts/himmel-update.sh"; then mutated=no; fi
assert_eq "the mutation changed the copy" "yes" "$mutated"
capture_only_marketplace_rc_and_calls
assert_eq "mutated copy: runs to a clean exit" "0" "$rc"
assert_eq "mutated copy: no marketplace update call is recorded" "" "$calls"

echo "Test 20: a successful update ends with one proof runner call, a failed one has none"
make_repo_channel
git -C "$CHECKOUT_DIR" push --quiet -u origin "HEAD:$CHECKOUT_ORIG_BRANCH" 2>/dev/null
cp "$(dirname "$SCRIPT")/lib/plugin-cache-drift.sh" "$CHECKOUT_DIR/scripts/lib/"
mkdir -p "$CHECKOUT_DIR/scripts/proof"
export PROOF_CALLS="$TMP/proof.calls"
cat > "$CHECKOUT_DIR/scripts/proof/run.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$0" >> "$PROOF_CALLS"
exit 1
STUB
update_with_claude_exit() {
    : > "$PROOF_CALLS"
    # shellcheck disable=SC2016
    printf '#!/bin/sh\n[ "$1" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }\nexit %s\n' "$1" > "$TMP/proof-claude"
    chmod +x "$TMP/proof-claude"
    rc=0
    HIMMEL_UPDATE_CLAUDE_BIN="$TMP/proof-claude" HIMMEL_UPDATE_AUTOSTASH='' \
        bash "$CHECKOUT_DIR/scripts/himmel-update.sh" >/dev/null 2>&1 || rc=$?
}
doctor_report="$HOME/.himmel/state/doctor-cadence/report.json"
mkdir -p "$(dirname "$doctor_report")"
echo '{}' > "$doctor_report"
update_with_claude_exit 0
assert_eq "an update drops the doctor's saved answers, so the next look runs it" "gone" "$([ -e "$doctor_report" ] && echo there || echo gone)"
assert_eq "a successful update exits 0 although the proof runner exits 1" "0" "$rc"
assert_eq "a successful update calls the proof runner once" "$CHECKOUT_DIR/scripts/proof/run.sh" "$(cat "$PROOF_CALLS")"
update_with_claude_exit 3
assert_eq "a failed update exits 1" "1" "$rc"
assert_eq "a failed update does not call the proof runner" "" "$(cat "$PROOF_CALLS")"

assert_lacks() {
    local desc="$1" pattern="$2" actual="$3"
    if grepq "$actual" "$pattern"; then
        assert_fail "$desc — pattern '$pattern' present"
    else
        assert_pass "$desc"
    fi
}
file_mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
ESC=$(printf '\033')
unset NO_COLOR FORCE_COLOR HIMMEL_UPDATE_VERBOSE HIMMEL_UPDATE_NO_SUDO HIMMEL_UPDATE_INTERACTIVE HIMMEL_UPDATE_LOGGING
unset STUB_UNIT_INSTALLED STUB_UNIT_STATE STUB_RESTART_RC STUB_SUDO_RC

echo "Test 21: concise default vs -vvv, and the always-on install log"
make_repo_channel
git -C "$CHECKOUT_DIR" push --quiet -u origin "HEAD:$CHECKOUT_ORIG_BRANCH" 2>/dev/null
T21_LOGS="$TMP/t21-logs"
upd() {
    local rc=0 o
    o=$(HIMMEL_UPDATE_LOG_DIR="$T21_LOGS" bash "$CHECKOUT_DIR/scripts/himmel-update.sh" "$@" 2>&1) || rc=$?
    printf '%s\n@rc=%s\n' "$o" "$rc"
}
upd_rc() { printf '%s\n' "$1" | sed -n 's/^@rc=//p' | tail -n 1; }
concise=$(upd --check)
verbose=$(upd --check -vvv)
long_form=$(upd --check --verbose)
assert_eq "default --check exits 0" "0" "$(upd_rc "$concise")"
assert_eq "-vvv --check exits 0" "0" "$(upd_rc "$verbose")"
assert_eq "--verbose --check exits 0" "0" "$(upd_rc "$long_form")"
assert_contains "default: keeps the status table" "==> update chain status" "$concise"
assert_lacks "default: drops a routine no-op section" "==> himmel-marketplace plugin install-state" "$concise"
assert_contains "-vvv: prints the routine section" "==> himmel-marketplace plugin install-state" "$verbose"
assert_contains "--verbose: prints the routine section" "==> himmel-marketplace plugin install-state" "$long_form"
assert_contains "-vvv: keeps the status table" "==> update chain status" "$verbose"
assert_contains "default: prints the log path" "^log: .*/himmel-update-[0-9]*-[0-9-]*\.log" "$concise"
assert_contains "-vvv: prints the log path" "^log: .*/himmel-update-[0-9]*-[0-9-]*\.log" "$verbose"
concise_log=$(printf '%s\n' "$concise" | sed -n 's/^log: \([^ ]*\).*/\1/p' | head -n 1)
assert_eq "log file exists" "yes" "$([ -f "$concise_log" ] && echo yes || echo no)"
assert_eq "log file is mode 0600" "600" "$(file_mode "$concise_log")"
assert_contains "a concise run still logs the full transcript" "==> himmel-marketplace plugin install-state" "$(cat "$concise_log")"
assert_eq "latest log exists" "yes" "$([ -f "$T21_LOGS/himmel-update-latest.log" ] && echo yes || echo no)"
assert_eq "latest log is mode 0600" "600" "$(file_mode "$T21_LOGS/himmel-update-latest.log")"
only_out=$(upd --only plugins)
assert_eq "--only plugins exits 0" "0" "$(upd_rc "$only_out")"
assert_contains "--only prints the chosen step in full" "==> himmel-marketplace plugin install-state" "$only_out"
only_log=$(printf '%s\n' "$only_out" | sed -n 's/^log: \([^ ]*\).*/\1/p' | head -n 1)
assert_eq "latest log is the last run's transcript" "same" "$(cmp -s "$only_log" "$T21_LOGS/himmel-update-latest.log" && echo same || echo differ)"
assert_eq "latest log is not empty" "yes" "$([ -s "$T21_LOGS/himmel-update-latest.log" ] && echo yes || echo no)"

echo "Test 22: colour only on a colour terminal, never with NO_COLOR / --no-color / a pipe"
piped=$(upd --check)
assert_lacks "piped stdout carries no ANSI escape" "$ESC" "$piped"
no_color_env=$(NO_COLOR=1 FORCE_COLOR=1 upd --check)
assert_lacks "NO_COLOR=1 carries no ANSI escape" "$ESC" "$no_color_env"
no_color_flag=$(FORCE_COLOR=1 upd --check --no-color)
assert_lacks "--no-color carries no ANSI escape" "$ESC" "$no_color_flag"
colored=$(NO_COLOR='' FORCE_COLOR=1 upd --check)
assert_contains "a colour terminal gets ANSI escapes" "$ESC\[" "$colored"
assert_contains "unchanged rows are dim" "${ESC}\[2m.*up-to-date" "$colored"

echo "Test 23: a failed update is red, names the log, and exits 1"
make_repo_channel
git -C "$CHECKOUT_DIR" push --quiet -u origin "HEAD:$CHECKOUT_ORIG_BRANCH" 2>/dev/null
cp "$(dirname "$SCRIPT")/lib/plugin-cache-drift.sh" "$CHECKOUT_DIR/scripts/lib/"
cat > "$TMP/t23-claude" <<'STUB'
#!/bin/sh
[ "${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
echo "api_key=hunter2secret99 ghp_abcdefghijklmnop1234"
echo 'token="quoted secret77"'
echo "password='two words99'"
echo 'secret="a \"b\" esc55"'
echo 'token="unterminated44 tail88'
echo "secret='unterminated55 tail99"
echo "keys sk-ant-api03-abcdefSECRET1234 sk-proj-zyxwvuSECRET5678"
echo "clone https://deploy:hunter9pass@git.example.com/repo.git"
echo "aws AKIAIOSFODNN7EXAMPLE"
echo "Authorization: Basic dXNlcjpwYXNzd29yZA=="
echo "app gh""s_$(printf 'a_b.c-%.0s' $(seq 1 20))eeee end"
echo "the ghs_ prefix is kept"
id=123456789; sep=:; kind=gl; head=ey
echo "bot ${id}${sep}AAHdqTcvCH1vGWJxfSeofSAs0K5PALDsawx"
echo "${kind}pat-abcdefghij0123456789"
echo "jwt ${head}JhbGciOiJIUzI1NiJ9.${head}JzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"
printf 'proxy-authorization:\tBASIC\tYWRtaW46cGFzczk5\n'
echo "authorization: basic c2hvcnQx"
echo "Basic YWRtaW46"
echo "basic configuration at 12:34:56 is kept"
exit 3
STUB
chmod +x "$TMP/t23-claude"
T23_LOGS="$TMP/t23-logs"
t23_rc=0
t23_out=$(FORCE_COLOR=1 HIMMEL_UPDATE_LOG_DIR="$T23_LOGS" HIMMEL_UPDATE_CLAUDE_BIN="$TMP/t23-claude" HIMMEL_UPDATE_AUTOSTASH='' \
    bash "$CHECKOUT_DIR/scripts/himmel-update.sh" 2>&1) || t23_rc=$?
assert_eq "failed update exits 1" "1" "$t23_rc"
assert_contains "failure is bold red and names the log" "${ESC}\[1;31m.*failed.*full log: .*himmel-update-.*\.log" "$t23_out"
t23_log=$(find "$T23_LOGS" -name 'himmel-update-2*.log' | head -n 1)
assert_contains "the log holds the failing step" "plugin marketplace update himmel" "$(cat "$t23_log")"
assert_lacks "the log redacts key=value secrets" "hunter2secret99" "$(cat "$t23_log")"
assert_lacks "the log redacts GitHub tokens" "ghp_abcdefghijklmnop1234" "$(cat "$t23_log")"
assert_lacks "the log redacts a long GitHub App token whole" "c-eeee" "$(cat "$t23_log")"
assert_contains "the ghs_ prefix alone stays in the log" "the ghs_ prefix is kept" "$(cat "$t23_log")"
assert_lacks "the log redacts quoted secrets" "secret77" "$(cat "$t23_log")"
assert_lacks "the log redacts quoted secrets with spaces" "words99" "$(cat "$t23_log")"
assert_lacks "the log redacts secrets with escaped quotes" "esc55" "$(cat "$t23_log")"
assert_lacks "the log redacts an unterminated quoted secret" "unterminated44" "$(cat "$t23_log")"
assert_lacks "the log redacts the words after an unterminated double quote" "tail88" "$(cat "$t23_log")"
assert_lacks "the log redacts the words after an unterminated single quote" "tail99" "$(cat "$t23_log")"
assert_lacks "the log redacts Anthropic API keys" "SECRET1234" "$(cat "$t23_log")"
assert_lacks "the log redacts OpenAI project keys" "SECRET5678" "$(cat "$t23_log")"
assert_lacks "the log redacts URL credentials" "hunter9pass" "$(cat "$t23_log")"
assert_lacks "the log redacts AWS access keys" "AKIAIOSFODNN7EXAMPLE" "$(cat "$t23_log")"
assert_lacks "the log redacts Basic auth tokens" "dXNlcjpwYXNzd29yZA" "$(cat "$t23_log")"
assert_lacks "the log redacts an upper-case tab-separated Basic header" "YWRtaW46cGFzczk5" "$(cat "$t23_log")"
assert_lacks "the log redacts a lower-case Basic header with a short token" "c2hvcnQx" "$(cat "$t23_log")"
assert_lacks "the log redacts a bare Basic token of eight characters" "Basic YWRtaW46" "$(cat "$t23_log")"
assert_lacks "the log redacts Telegram bot tokens" "AAHdqTcvCH1vGWJxfSeofSAs0K5PALDsawx" "$(cat "$t23_log")"
assert_lacks "the log redacts GitLab tokens" "pat-abcdefghij0123456789" "$(cat "$t23_log")"
assert_lacks "the log redacts JWTs" "dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U" "$(cat "$t23_log")"
assert_contains "the log keeps ordinary prose and clock times" "basic configuration at 12:34:56 is kept" "$(cat "$t23_log")"
assert_contains "the log keeps a redacted quoted entry" "password=\*\*\*" "$(cat "$t23_log")"
assert_contains "the log keeps the key name" "api_key=\*\*\*" "$(cat "$t23_log")"

mkdir -p "$TMP/t23b-bin"
printf '#!/bin/sh\ncase "$*" in *mode=out*) exit 2 ;; esac\nexec %s "$@"\n' "$(command -v awk)" > "$TMP/t23b-bin/awk"
chmod +x "$TMP/t23b-bin/awk"
t23b_rc=0
t23b_out=$(PATH="$TMP/t23b-bin:$PATH" HIMMEL_UPDATE_LOG_DIR="$TMP/t23b-logs" bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only plugins 2>&1) || t23b_rc=$?
assert_eq "an unusable awk does not stop the update" "0" "$t23b_rc"
assert_contains "an unusable awk is named in a warning" "this awk cannot run the output filter" "$t23b_out"
assert_contains "an unusable awk still prints the step" "==> himmel-marketplace plugin install-state" "$t23b_out"
assert_eq "an unusable awk writes no log" "no" "$([ -d "$TMP/t23b-logs" ] && echo yes || echo no)"

echo "Test 24: telegram-bridge.service restarts on telegram changes, skips when absent"
STUB_BIN="$TMP/t24-bin"
mkdir -p "$STUB_BIN"
export STUB_SYSTEMCTL_CALLS="$TMP/t24-systemctl.calls"
cat > "$STUB_BIN/systemctl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_SYSTEMCTL_CALLS"
[ "${1:-}" = "--user" ] || { echo "stub systemctl: --user is required" >&2; exit 64; }
shift
case "${1:-}" in
    cat|is-active|restart) [ "${2:-}" = telegram-bridge.service ] || { echo "stub systemctl: unexpected unit" >&2; exit 64; } ;;
esac
case "${1:-}" in
    cat) [ "${STUB_UNIT_INSTALLED:-1}" = 1 ] ;;
    is-active)
        seq="$(dirname "$0")/state-seq"
        if [ -s "$seq" ]; then
            s=$(head -n 1 "$seq"); sed '1d' "$seq" > "$seq.n"; mv "$seq.n" "$seq"
        else
            s="${STUB_UNIT_STATE:-active}"
        fi
        echo "$s"; [ "$s" = active ] ;;
    restart) exit "${STUB_RESTART_RC:-0}" ;;
    *) exit 0 ;;
esac
STUB
chmod +x "$STUB_BIN/systemctl"
make_repo_channel
git -C "$CHECKOUT_DIR" push --quiet -u origin "HEAD:$CHECKOUT_ORIG_BRANCH" 2>/dev/null
cp "$(dirname "$SCRIPT")/lib/plugin-cache-drift.sh" "$CHECKOUT_DIR/scripts/lib/"
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$1" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }\nexit 0\n' > "$TMP/t24-claude"
chmod +x "$TMP/t24-claude"
tg() {
    : > "$STUB_SYSTEMCTL_CALLS"
    HIMMEL_UPDATE_LOG_DIR="$TMP/t24-logs" HIMMEL_TELEGRAM_CONFIRM_SECS=0 PATH="$STUB_BIN:$PATH" \
        HIMMEL_UPDATE_CLAUDE_BIN="$TMP/t24-claude" HIMMEL_UPDATE_AUTOSTASH='' \
        bash "$CHECKOUT_DIR/scripts/himmel-update.sh" "$@" 2>&1
}
tg_calls() { grep 'telegram-bridge' "$STUB_SYSTEMCTL_CALLS" || true; }

tg_rc=0; tg_out=$(tg --only telegram) || tg_rc=$?
assert_eq "--only telegram: exits 0" "0" "$tg_rc"
assert_contains "--only telegram: restarts the active unit" "^--user restart telegram-bridge.service$" "$(tg_calls)"
assert_contains "--only telegram: reports it active" "telegram-bridge.service is active" "$tg_out"
assert_contains "--only telegram: status row is updated" "telegram  *updated" "$tg_out"

tg_rc=0; tg_out=$(STUB_UNIT_INSTALLED=0 tg --only telegram) || tg_rc=$?
assert_eq "--only telegram, not installed: exits 0" "0" "$tg_rc"
assert_lacks "--only telegram, not installed: no restart" "restart" "$(tg_calls)"
assert_contains "--only telegram, not installed: row is skipped" "telegram  *skipped.*not installed" "$tg_out"

tg_rc=0; tg_out=$(STUB_UNIT_STATE=inactive tg --only telegram) || tg_rc=$?
assert_eq "--only telegram, stopped unit: exits 0" "0" "$tg_rc"
assert_lacks "--only telegram, stopped unit: stays stopped" "restart" "$(tg_calls)"

tg_rc=0; tg_out=$(STUB_RESTART_RC=1 tg --only telegram) || tg_rc=$?
assert_eq "--only telegram, restart fails: exits 1" "1" "$tg_rc"
assert_contains "--only telegram, restart fails: row is failed" "telegram  *failed" "$tg_out"

printf 'active\ninactive\n' > "$STUB_BIN/state-seq"
tg_rc=0; tg_out=$(tg --only telegram) || tg_rc=$?
assert_eq "--only telegram, unit drops after restart: exits 1" "1" "$tg_rc"
assert_contains "--only telegram, unit drops after restart: names the journal" "journalctl --user -u telegram-bridge.service" "$tg_out"

tg_rc=0; tg_out=$(tg) || tg_rc=$?
assert_eq "full update, no telegram change: exits 0" "0" "$tg_rc"
assert_eq "full update, no telegram change: the unit is never touched" "" "$(tg_calls)"

PUSHER="$TMP/t24-pusher"
git clone --quiet "$(git -C "$CHECKOUT_DIR" remote get-url origin)" "$PUSHER" 2>/dev/null
git -C "$PUSHER" config user.email test@test.test
git -C "$PUSHER" config user.name Test
git -C "$PUSHER" checkout --quiet "$CHECKOUT_ORIG_BRANCH" 2>/dev/null || true
mkdir -p "$PUSHER/scripts/telegram"
printf 'v2\n' > "$PUSHER/scripts/telegram/poller.ts"
git -C "$PUSHER" add -f scripts/telegram/poller.ts
git -C "$PUSHER" commit --quiet -m "telegram change"
git -C "$PUSHER" push --quiet origin "HEAD:$CHECKOUT_ORIG_BRANCH" 2>/dev/null

tg_rc=0; tg_out=$(tg --check) || tg_rc=$?
assert_eq "--check with a telegram change: exits 0" "0" "$tg_rc"
assert_lacks "--check with a telegram change: restarts nothing" "restart" "$(tg_calls)"
assert_contains "--check with a telegram change: says it would restart" "would restart telegram-bridge.service" "$tg_out"

tg_rc=0; tg_out=$(STUB_UNIT_INSTALLED=0 tg) || tg_rc=$?
assert_eq "full update pulling a telegram change, no unit: exits 0" "0" "$tg_rc"
assert_lacks "full update pulling a telegram change, no unit: no restart" "restart" "$(tg_calls)"
assert_contains "full update pulling a telegram change, no unit: row says skipped" "telegram  *skipped.*not installed" "$tg_out"

git -C "$CHECKOUT_DIR" reset --quiet --hard HEAD~1
tg_rc=0; tg_out=$(tg) || tg_rc=$?
assert_eq "full update pulling a telegram change: exits 0" "0" "$tg_rc"
assert_contains "full update pulling a telegram change: restarts the unit" "^--user restart telegram-bridge.service$" "$(tg_calls)"
assert_contains "full update pulling a telegram change: status row is updated" "telegram  *updated" "$tg_out"

echo "Test 25: stale afk-sudo helper — sudo refresh only when interactive"
mkdir -p "$CHECKOUT_DIR/scripts/lib/afk-sudo" "$TMP/t25-libexec"
cat > "$CHECKOUT_DIR/scripts/lib/afk-sudo/install.sh" <<'STUB'
stale_files() { [ ! -e "$STUB_AFK_FRESH" ] || return 0; echo "$2/afk-sudo"; }
STUB
export STUB_SUDO_CALLS="$TMP/t25-sudo.calls"
cat > "$STUB_BIN/sudo" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_SUDO_CALLS"
exit "${STUB_SUDO_RC:-0}"
STUB
chmod +x "$STUB_BIN/sudo"
export STUB_AFK_FRESH="$TMP/t25-fresh-marker"
afk() {
    : > "$STUB_SUDO_CALLS"
    HIMMEL_UPDATE_LOG_DIR="$TMP/t25-logs" HIMMEL_AFK_LIBEXEC="$TMP/t25-libexec" PATH="$STUB_BIN:$PATH" \
        bash "$CHECKOUT_DIR/scripts/himmel-update.sh" "$@" 2>&1 < /dev/null
}
afk_user=$(id -un)
afk_root=$(cd "$CHECKOUT_DIR" && pwd -P)
want_sudo="bash $afk_root/scripts/lib/afk-sudo/install.sh --user $afk_user"

afk_rc=0; afk_out=$(HIMMEL_UPDATE_INTERACTIVE=1 afk --only afk_helper) || afk_rc=$?
assert_eq "interactive: exits 0" "0" "$afk_rc"
assert_eq "interactive: runs the installer under sudo" "$want_sudo" "$(cat "$STUB_SUDO_CALLS")"
assert_contains "interactive: status row is updated" "afk_helper  *updated" "$afk_out"

afk_rc=0; afk_out=$(HIMMEL_UPDATE_INTERACTIVE=1 afk --only afk_helper --no-sudo) || afk_rc=$?
assert_eq "--no-sudo: exits 0" "0" "$afk_rc"
assert_eq "--no-sudo: sudo is never run" "" "$(cat "$STUB_SUDO_CALLS")"
assert_contains "--no-sudo: prints the exact command" "sudo $want_sudo" "$afk_out"
assert_contains "--no-sudo: warns" "WARNING" "$afk_out"

afk_rc=0; afk_out=$(afk --only afk_helper) || afk_rc=$?
assert_eq "no terminal: exits 0 without hanging" "0" "$afk_rc"
assert_eq "no terminal: sudo is never run" "" "$(cat "$STUB_SUDO_CALLS")"
assert_contains "no terminal: prints the exact command" "sudo $want_sudo" "$afk_out"

afk_rc=0; afk_out=$(HIMMEL_UPDATE_INTERACTIVE=1 afk --check) || afk_rc=$?
assert_eq "--check: exits 0" "0" "$afk_rc"
assert_eq "--check: sudo is never run" "" "$(cat "$STUB_SUDO_CALLS")"
assert_contains "--check: warns with the command" "Refresh them.*sudo bash" "$afk_out"

afk_rc=0; afk_out=$(HIMMEL_UPDATE_INTERACTIVE=1 STUB_SUDO_RC=1 afk --only afk_helper) || afk_rc=$?
assert_eq "failed sudo: exits 0, the update goes on" "0" "$afk_rc"
assert_contains "failed sudo: row is failed" "afk_helper  *failed" "$afk_out"

: > "$STUB_AFK_FRESH"
afk_rc=0; afk_out=$(HIMMEL_UPDATE_INTERACTIVE=1 afk --only afk_helper) || afk_rc=$?
assert_eq "fresh helper: sudo is never run" "" "$(cat "$STUB_SUDO_CALLS")"
assert_lacks "fresh helper: says nothing" "OLDER" "$afk_out"

echo "Test 26: the retired-plugin removal prompt keeps a terminal stdout"
mkdir -p "$CHECKOUT_DIR/scripts/machine-setup"
cat > "$CHECKOUT_DIR/scripts/machine-setup/remove-retired-plugin.sh" <<'STUB'
#!/usr/bin/env bash
if [ -t 1 ]; then echo tty > "$T26_MARK"; else echo notty > "$T26_MARK"; fi
STUB
chmod +x "$CHECKOUT_DIR/scripts/machine-setup/remove-retired-plugin.sh"
export T26_MARK="$TMP/t26-mark"
rm -f "$T26_MARK"
t26_rc=0
HIMMEL_UPDATE_LOG_DIR="$TMP/t26-logs" HIMMEL_UPDATE_CLAUDE_BIN="$TMP/t24-claude" HIMMEL_UPDATE_AUTOSTASH='' TERM=no-such-terminal COLUMNS='' \
    python3 -I "$(dirname "$SCRIPT")/himmelctl/test/pty-run.py" 300 \
    bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --no-sudo >/dev/null 2>&1 || t26_rc=$?
assert_eq "terminal update: exits 0" "0" "$t26_rc"
assert_eq "terminal update: the child sees a terminal stdout" "tty" "$(cat "$T26_MARK" 2>/dev/null)"
rm -f "$T26_MARK"
t26_rc=0
HIMMEL_UPDATE_LOG_DIR="$TMP/t26-logs" HIMMEL_UPDATE_CLAUDE_BIN="$TMP/t24-claude" HIMMEL_UPDATE_AUTOSTASH='' \
    bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --no-sudo >/dev/null 2>&1 </dev/null || t26_rc=$?
assert_eq "piped update: exits 0" "0" "$t26_rc"
assert_eq "piped update: the child sees no terminal" "notty" "$(cat "$T26_MARK" 2>/dev/null)"

echo "Test 27: an update ends with the Codex re-approval steps only when an entry is not approved"
# shellcheck source=tests/testlib-codex-hook-stub.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-codex-hook-stub.sh"
make_repo_channel
git -C "$CHECKOUT_DIR" push --quiet -u origin "HEAD:$CHECKOUT_ORIG_BRANCH" 2>/dev/null
cp "$(dirname "$SCRIPT")/lib/plugin-cache-drift.sh" "$CHECKOUT_DIR/scripts/lib/"
mkdir -p "$CHECKOUT_DIR/scripts/codex"
cp "$(dirname "$SCRIPT")/codex/hook-trust-probe.mjs" "$(dirname "$SCRIPT")/codex/hook-chains.mjs" "$CHECKOUT_DIR/scripts/codex/"
codex_stub_make "$TMP/t27-codex"
t27_cmd='bash run-hook.sh --sandbox block-git-stash.sh'
codex_stub_home "$TMP/t27-ok" "$(codex_stub_hook project - trusted pre_tool_use:0:0 "$t27_cmd")"
codex_stub_home "$TMP/t27-stale" "$(codex_stub_hook project - modified pre_tool_use:0:0 "$t27_cmd")" \
    "$(codex_stub_hook plugin himmel-ops@himmel untrusted stop:0:0 'bash /x/pin.sh')"
t27_update() {
    t27_rc=0
    t27_out=$(CODEX_HOME="$TMP/$1" HIMMEL_CODEX_BIN="${2:-$TMP/t27-codex}" HIMMEL_UPDATE_LOG_DIR="$TMP/t27-logs" \
        HIMMEL_UPDATE_CLAUDE_BIN="${3:-$TMP/t24-claude}" HIMMEL_UPDATE_AUTOSTASH='' \
        bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --no-sudo 2>&1 </dev/null) || t27_rc=$?
}
t27_update t27-stale
assert_eq "stale approval: the update still exits 0" "0" "$t27_rc"
t27_last=$(printf '%s\n' "$t27_out" | tail -n 2)
assert_contains "stale approval: the count is in the last lines" "2 himmel hook entries are not approved in Codex" "$t27_last"
assert_contains "stale approval: the steps are the last line" "Fix: open codex in the primary checkout .*, run /hooks, review and approve" "$(printf '%s\n' "$t27_out" | tail -n 1)"
codex_stub_home "$TMP/t27-new" "$(codex_stub_hook plugin himmel-ops@himmel untrusted stop:0:0 'bash /x/pin.sh')"
mkdir -p "$CHECKOUT_DIR/.codex"
echo '{}' > "$CHECKOUT_DIR/.codex/hooks.json"
t27_update t27-new
rm -r "$CHECKOUT_DIR/.codex"
assert_eq "checkout not yet trusted in Codex: one notice" "1" "$(printf '%s\n' "$t27_out" | grep -c 'attention: codex hook approval')"
assert_contains "checkout not yet trusted in Codex: it names the steps" "run /hooks, review and approve" "$(printf '%s\n' "$t27_out" | tail -n 1)"
t27_update t27-ok
assert_eq "all approved: exits 0" "0" "$t27_rc"
assert_lacks "all approved: says nothing about the approval" "codex hook approval\|approved in Codex" "$t27_out"
t27_update t27-ok "$TMP/t27-no-such-codex"
assert_contains "no codex: says it did not check" "codex hook approval not checked: cannot run" "$t27_out"
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$1" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }\nexit 3\n' > "$TMP/t27-claude-fail"
chmod +x "$TMP/t27-claude-fail"
t27_update t27-stale "" "$TMP/t27-claude-fail"
assert_eq "failed update: exits 1" "1" "$t27_rc"
assert_contains "failed update: still prints the steps" "run /hooks, review and approve" "$t27_out"

echo
# shellcheck disable=SC2154 # pass/fail assigned by the sourced fixtures lib
echo "RESULTS: $pass passed, $fail failed"
[ "$fail" -eq 0 ] || exit 1
exit 0
