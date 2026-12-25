#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2181,SC2016 # compact status assertions; SC2016: raw-shape command strings are intentionally single-quoted literals.
# Tests for block-rogue-codex-exec.sh.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/block-rogue-codex-exec.sh"

fails=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1" >&2; fails=$((fails + 1)); }

ERR="$(mktemp -t rogue-codex-err.XXXXXX)" || exit 1
WG_TMP="$(mktemp -d -t rogue-codex-wg.XXXXXX)" || exit 1
trap 'rm -rf "$ERR" "$WG_TMP"' EXIT
mkdir -p "$WG_TMP/on" "$WG_TMP/off"
printf '{"policy":{"workflowGuards":{"rogue_codex_exec":true}}}\n' > "$WG_TMP/on/config.json"
export HIMMEL_CONFIG_DIR="$WG_TMP/on"
unset CODEX_EXEC_RAW_OK HIMMEL_CODEX_DISPATCH

run_hook() {
  printf '{"tool_name":"%s","tool_input":{"command":%s}}' "$1" "$(printf '%s' "$2" | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>console.log(JSON.stringify(d)))' 2>/dev/null || printf '%s' "$2" | python3 -c 'import json,sys; print(json.dumps(sys.stdin.read()))')" | bash "$HOOK" >/dev/null 2>"$ERR"
  RC=$?
}

run_hook Bash 'codex exec --sandbox workspace-write "do the thing"'
[ "$RC" -eq 2 ] && pass "raw codex exec blocked" || fail "raw shape allowed (rc=$RC)"
grep -q "dispatch-codex-exec.sh" "$ERR" || fail "refusal does not name the chokepoint"
grep -q "CODEX_EXEC_RAW_OK=1" "$ERR" || fail "refusal does not name the bypass"

run_hook Bash 'bash scripts/codex/dispatch-codex-exec.sh --worktree .claude/worktrees/wt do-it'
[ "$RC" -eq 0 ] && pass "chokepoint invocation allowed" || fail "chokepoint blocked (rc=$RC)"
run_hook Bash 'bash /c/Users/y/Documents/github/himmel/scripts/codex/dispatch-codex-exec.sh --worktree wt exec-something'
[ "$RC" -eq 0 ] && pass "absolute-path chokepoint invocation allowed" || fail "absolute chokepoint blocked (rc=$RC)"

run_hook Bash 'codex exec do-it # dispatch-codex-exec.sh'
[ "$RC" -eq 2 ] && pass "comment-spoofed chokepoint name still blocked" || fail "comment spoof bypassed the guard (rc=$RC)"

run_hook Bash 'codex --version'
[ "$RC" -eq 0 ] && pass "codex without exec allowed" || fail "diagnostics blocked (rc=$RC)"

run_hook Bash 'codex login status'
[ "$RC" -eq 0 ] && pass "codex login allowed" || fail "codex login blocked (rc=$RC)"

run_hook Bash 'git commit -m "feat: block rogue codex exec dispatch"'
[ "$RC" -eq 0 ] && pass "tokens in quoted commit message allowed" || fail "commit message false positive (rc=$RC)"

run_hook Bash 'grep -rn "codex exec" scripts/hooks/'
[ "$RC" -eq 0 ] && pass "tokens in grep pattern allowed" || fail "grep pattern false positive (rc=$RC)"

run_hook Bash 'echo hello'
[ "$RC" -eq 0 ] && pass "token-free command allowed" || fail "token-free blocked (rc=$RC)"

run_hook Bash 'echo codex exec'
[ "$RC" -eq 0 ] && pass "benign echo with codex/exec args allowed" || fail "echo codex exec false-positive blocked (rc=$RC)"

run_hook Bash 'true && codex exec do it'
[ "$RC" -eq 2 ] && pass "codex after && separator still blocked" || fail "codex after && bypassed (rc=$RC)"
run_hook Bash 'echo hi | codex exec do it'
[ "$RC" -eq 2 ] && pass "codex after a pipe still blocked" || fail "codex after pipe bypassed (rc=$RC)"

run_hook PowerShell 'codex exec do it'
[ "$RC" -eq 2 ] && pass "PowerShell raw shape blocked" || fail "PowerShell raw shape allowed (rc=$RC)"

run_hook Bash 'CODEX.exe exec do it'
[ "$RC" -eq 2 ] && pass "uppercase CODEX.exe raw shape blocked" || fail "uppercase CODEX bypassed the guard (rc=$RC)"

run_hook Bash '(codex exec do it)'
[ "$RC" -eq 2 ] && pass "subshell-grouped raw shape blocked" || fail "subshell (codex bypassed (rc=$RC)"
run_hook Bash 'out=$(codex exec do it)'
[ "$RC" -eq 2 ] && pass "command-substituted raw shape blocked" || fail "command-subst codex bypassed (rc=$RC)"
run_hook Bash '/c/Users/y/AppData/Local/codex/codex.exe exec do it'
[ "$RC" -eq 2 ] && pass "path-qualified codex.exe raw shape blocked" || fail "path-qualified codex bypassed (rc=$RC)"

run_hook Bash 'CODEX_HOME=/tmp/x codex exec do it'
[ "$RC" -eq 2 ] && pass "env-assignment prefix still blocked" || fail "VAR=v codex exec bypassed (rc=$RC)"
run_hook Bash 'A=1 B=2 codex exec do it'
[ "$RC" -eq 2 ] && pass "multiple env assignments still blocked" || fail "A=1 B=2 codex exec bypassed (rc=$RC)"
run_hook Bash 'true && FOO=bar codex exec do it'
[ "$RC" -eq 2 ] && pass "env prefix after a separator still blocked" || fail "&& FOO=bar codex exec bypassed (rc=$RC)"
run_hook Bash 'echo FOO=1 codex exec'
[ "$RC" -eq 0 ] && pass "env-looking ARGS to a benign command still allowed" || fail "echo FOO=1 codex exec false-positive blocked (rc=$RC)"

run_hook Bash 'codex exec;'
[ "$RC" -eq 2 ] && pass "codex exec; (semicolon-terminated verb) blocked" || fail "codex exec; bypassed (rc=$RC)"
run_hook Bash 'codex exec|cat'
[ "$RC" -eq 2 ] && pass "codex exec|cat (pipe-terminated verb) blocked" || fail "codex exec|cat bypassed (rc=$RC)"
run_hook Bash 'codex exec>out.txt'
[ "$RC" -eq 2 ] && pass "codex exec>out (redirect-terminated verb) blocked" || fail "codex exec>out bypassed (rc=$RC)"
run_hook Bash '(codex exec)'
[ "$RC" -eq 2 ] && pass "codex exec) (subshell-close-terminated verb) blocked" || fail "(codex exec) bypassed (rc=$RC)"
run_hook Bash 'bash scripts/codex/dispatch-codex-exec.sh --worktree wt; echo done'
[ "$RC" -eq 0 ] && pass "chokepoint followed by ; still allowed" || fail "chokepoint with a trailing ; blocked (rc=$RC)"

run_hook Bash 'codex --version && echo exec'
[ "$RC" -eq 0 ] && pass "codex diagnostics followed by an unrelated exec word allowed" || fail "codex --version && echo exec false-positive blocked (rc=$RC)"
run_hook Bash 'codex login; bash scripts/foo.sh exec'
[ "$RC" -eq 0 ] && pass "codex verb-less command followed by an unrelated exec arg allowed" || fail "codex login; ... exec false-positive blocked (rc=$RC)"
run_hook Bash 'codex --sandbox workspace-write exec do it'
[ "$RC" -eq 2 ] && pass "flags between codex and exec still blocked" || fail "codex <flags> exec bypassed (rc=$RC)"

run_hook Bash "'codex' exec do it"
[ "$RC" -eq 2 ] && pass "single-quoted command name still blocked" || fail "'codex' exec bypassed (rc=$RC)"
run_hook Bash '"codex.exe" exec do it'
[ "$RC" -eq 2 ] && pass "double-quoted codex.exe command name still blocked" || fail '"codex.exe" exec bypassed (rc='"$RC"')'
run_hook Bash 'git commit -m "codex exec is now guarded"'
[ "$RC" -eq 0 ] && pass "quoted data containing the codex/exec pair allowed" || fail "quoted data false-positive blocked (rc=$RC)"

run_hook Bash 'codex --version && echo codex exec'
[ "$RC" -eq 0 ] && pass "later benign codex/exec text does not block a diagnostics run" || fail "codex --version && echo codex exec false-positive blocked (rc=$RC)"

CODEX_EXEC_RAW_OK=1 run_hook Bash 'codex exec do it'
[ "$RC" -eq 0 ] && pass "CODEX_EXEC_RAW_OK=1 bypasses the guard" || fail "bypass env ignored (rc=$RC)"

. "$SCRIPT_DIR/../lib/himmel-tmp.sh" || exit 1
SD="$(himmel_tmp_mkdir rogue-codex)" || exit 1
trap 'rm -f "$ERR"; rm -rf "$SD"' EXIT
printf '%s\n' '#!/usr/bin/env bash' 'set -e' 'for i in 1 2; do' '  codex exec --sandbox workspace-write "do the thing"' 'done' > "$SD/rogue.sh"
printf '%s\n' 'FOO=1 codex exec do it' > "$SD/rogue-env.sh"
printf '%s\n' '#!/usr/bin/env bash' 'bash scripts/codex/dispatch-codex-exec.sh --worktree .claude/worktrees/wt do-it' 'codex --version' > "$SD/chokepoint.sh"
printf '%s\n' '#!/usr/bin/env bash' '# codex exec is guarded; use the dispatcher' 'echo "codex exec is now guarded"' 'git commit -m "codex exec do it"' 'echo codex exec' > "$SD/benign.sh"

run_hook Bash "bash $SD/rogue.sh"
[ "$RC" -eq 2 ] && pass "bash <script with raw codex exec> blocked" || fail "script-file raw run allowed via bash (rc=$RC)"
grep -q "dispatch-codex-exec.sh" "$ERR" || fail "script refusal does not name the chokepoint"
grep -q "CODEX_EXEC_RAW_OK=1" "$ERR" || fail "script refusal does not name the bypass"
run_hook Bash "sh -e $SD/rogue.sh"
[ "$RC" -eq 2 ] && pass "sh -e <script> blocked" || fail "script-file raw run allowed via sh -e (rc=$RC)"
run_hook Bash "bash -O extglob $SD/rogue.sh"
[ "$RC" -eq 2 ] && pass "bash -O <option> <script> blocked" || fail "script-file raw run allowed via bash -O (rc=$RC)"
run_hook Bash "bash -o ; bash $SD/rogue.sh"
[ "$RC" -eq 2 ] && pass "bash -o <separator> keeps the next script scanned" || fail "bash -o swallowed the separator and its next script (rc=$RC)"
run_hook Bash "bash -O \"extglob\" $SD/rogue.sh"
[ "$RC" -eq 2 ] && pass "bash -O with a quoted option name still scans the script" || fail "quoted option name hid the script (rc=$RC)"
run_hook Bash "bash --version; bash $SD/rogue.sh"
[ "$RC" -eq 2 ] && pass "a flag word ending in a separator keeps the next script scanned" || fail "flag word swallowed the separator (rc=$RC)"
run_hook Bash "bash -e >/dev/null 2>&1 $SD/rogue.sh"
[ "$RC" -eq 2 ] && pass "redirections between the interpreter and the script keep it scanned" || fail "redirection hid the script (rc=$RC)"
run_hook Bash "bash $SD/m1.sh; bash $SD/m2.sh; bash $SD/m3.sh; bash $SD/m4.sh; bash $SD/m5.sh; bash $SD/m6.sh; bash $SD/m7.sh; bash $SD/m8.sh; bash $SD/m9.sh; bash $SD/rogue.sh"
[ "$RC" -eq 2 ] && pass "missing operands do not spend the script budget" || fail "nine missing operands exhausted the budget before a script (rc=$RC)"
run_hook Bash "source $SD/rogue.sh"
[ "$RC" -eq 2 ] && pass "source <script> blocked" || fail "script-file raw run allowed via source (rc=$RC)"
run_hook Bash ". $SD/rogue.sh"
[ "$RC" -eq 2 ] && pass ". <script> blocked" || fail "script-file raw run allowed via dot (rc=$RC)"
run_hook Bash "$SD/rogue.sh"
[ "$RC" -eq 2 ] && pass "direct path run of a script blocked" || fail "script-file raw run allowed via direct path (rc=$RC)"
run_hook Bash "true && /usr/bin/env bash $SD/rogue.sh arg"
[ "$RC" -eq 2 ] && pass "script run after a separator via env bash blocked" || fail "script-file raw run allowed via env bash (rc=$RC)"
run_hook Bash "bash $SD/rogue-env.sh"
[ "$RC" -eq 2 ] && pass "script with an env-prefixed raw run blocked" || fail "script env-prefixed raw run allowed (rc=$RC)"
run_hook Bash "bash \"$SD/rogue.sh\""
[ "$RC" -eq 2 ] && pass "quoted script path blocked" || fail "script-file raw run allowed via quoted path (rc=$RC)"

{ printf '%s\n' 'codex exec do it'; head -c 200000 /dev/zero | tr '\0' 'a' | fold -w 80; } > "$SD/big.sh"
[ "$(wc -c < "$SD/big.sh")" -gt 65536 ] || fail "big.sh fixture is not over 64 KiB"
run_hook Bash "bash $SD/big.sh"
[ "$RC" -eq 2 ] && pass "raw run at the top of a script over 64 KiB blocked" || fail "large script raw run allowed (rc=$RC)"
HOME="$SD" run_hook Bash 'bash ~/rogue.sh'
[ "$RC" -eq 2 ] && pass "tilde script path blocked" || fail "script-file raw run allowed via ~ path (rc=$RC)"
HOME="$SD" run_hook Bash 'bash $HOME/rogue.sh'
[ "$RC" -eq 2 ] && pass "\$HOME script path blocked" || fail "script-file raw run allowed via \$HOME path (rc=$RC)"

run_hook Bash "bash $SD/chokepoint.sh"
[ "$RC" -eq 0 ] && pass "script that uses the chokepoint allowed" || fail "chokepoint script blocked (rc=$RC)"
run_hook Bash "bash $SD/benign.sh"
[ "$RC" -eq 0 ] && pass "script with codex/exec only in comments, quoted data and args allowed" || fail "benign script false-positive blocked (rc=$RC)"
run_hook Bash "cat $SD/rogue.sh"
[ "$RC" -eq 0 ] && pass "cat of a script not blocked" || fail "cat of a script blocked (rc=$RC)"
run_hook Bash "grep exec $SD/rogue.sh"
[ "$RC" -eq 0 ] && pass "grep over a script not blocked" || fail "grep over a script blocked (rc=$RC)"
run_hook Bash "bash $SD/missing.sh"
[ "$RC" -eq 0 ] && pass "missing script file allowed" || fail "missing script blocked (rc=$RC)"
CODEX_EXEC_RAW_OK=1 run_hook Bash "bash $SD/rogue.sh"
[ "$RC" -eq 0 ] && pass "CODEX_EXEC_RAW_OK=1 bypasses the script scan" || fail "bypass env ignored for a script (rc=$RC)"

run_hook Bash 'timeout 600 codex exec do it'
[ "$RC" -eq 2 ] && pass "timeout-wrapped raw run blocked" || fail "timeout 600 codex exec bypassed (rc=$RC)"
run_hook Bash 'nohup codex exec do it &'
[ "$RC" -eq 2 ] && pass "nohup-wrapped raw run blocked" || fail "nohup codex exec bypassed (rc=$RC)"
run_hook Bash 'sudo -n codex exec do it'
[ "$RC" -eq 2 ] && pass "sudo-wrapped raw run blocked" || fail "sudo codex exec bypassed (rc=$RC)"
run_hook Bash 'if codex exec do it; then echo ok; fi'
[ "$RC" -eq 2 ] && pass "raw run after if blocked" || fail "if codex exec bypassed (rc=$RC)"
run_hook Bash '! codex exec do it'
[ "$RC" -eq 2 ] && pass "negated raw run blocked" || fail "! codex exec bypassed (rc=$RC)"
run_hook Bash "timeout 600 bash $SD/rogue.sh"
[ "$RC" -eq 2 ] && pass "timeout-wrapped script run blocked" || fail "timeout bash script bypassed (rc=$RC)"
run_hook Bash "nohup bash $SD/rogue.sh &"
[ "$RC" -eq 2 ] && pass "nohup-wrapped script run blocked" || fail "nohup bash script bypassed (rc=$RC)"
run_hook Bash "sudo bash $SD/rogue.sh"
[ "$RC" -eq 2 ] && pass "sudo-wrapped script run blocked" || fail "sudo bash script bypassed (rc=$RC)"
run_hook Bash "if bash $SD/rogue.sh; then echo ok; fi"
[ "$RC" -eq 2 ] && pass "script run after if blocked" || fail "if bash script bypassed (rc=$RC)"
run_hook Bash "! bash $SD/rogue.sh"
[ "$RC" -eq 2 ] && pass "negated script run blocked" || fail "! bash script bypassed (rc=$RC)"
run_hook Bash 'timeout 1.5 codex exec do it'
[ "$RC" -eq 2 ] && pass "fractional timeout wrapper blocked" || fail "timeout 1.5 codex exec bypassed (rc=$RC)"
run_hook Bash 'sudo -u root codex exec do it'
[ "$RC" -eq 2 ] && pass "sudo -u user wrapper blocked" || fail "sudo -u root codex exec bypassed (rc=$RC)"
run_hook Bash 'for p in a b; do codex exec "$p"; done'
[ "$RC" -eq 2 ] && pass "raw run in a for loop blocked" || fail "for-loop codex exec bypassed (rc=$RC)"
run_hook Bash 'command -v codex exec'
[ "$RC" -eq 0 ] && pass "command -v lookup of two names allowed" || fail "command -v codex exec blocked (rc=$RC)"
run_hook Bash 'echo "command -v"; echo "hint; codex exec example"'
[ "$RC" -eq 0 ] && pass "a quoted command -v does not unbalance the quote strip" || fail "quoted command -v text blocked (rc=$RC)"
run_hook Bash 'command -v x $(codex exec y)'
[ "$RC" -eq 2 ] && pass "substitution after command -v still blocked" || fail "command -v x \$(codex exec y) bypassed (rc=$RC)"
run_hook Bash 'command -v x `codex exec y`'
[ "$RC" -eq 2 ] && pass "backtick substitution after command -v still blocked" || fail "command -v x backtick codex exec bypassed (rc=$RC)"
run_hook Bash 'command -v x >(codex exec y)'
[ "$RC" -eq 2 ] && pass "process substitution after command -v still blocked" || fail "command -v x >(codex exec y) bypassed (rc=$RC)"
run_hook Bash 'command -p -v codex exec'
[ "$RC" -eq 0 ] && pass "command -p -v lookup allowed" || fail "command -p -v codex exec blocked (rc=$RC)"
run_hook Bash "command -v $SD/rogue.sh"
[ "$RC" -eq 0 ] && pass "command -v of a script path is a lookup, not a run" || fail "command -v of a script blocked (rc=$RC)"
run_hook Bash 'command codex exec do it'
[ "$RC" -eq 2 ] && pass "command-prefixed raw run blocked" || fail "command codex exec bypassed (rc=$RC)"
run_hook Bash "command bash $SD/rogue.sh"
[ "$RC" -eq 2 ] && pass "command-prefixed script run blocked" || fail "command bash script bypassed (rc=$RC)"
run_hook Bash 'timeout 600 codex --version'
[ "$RC" -eq 0 ] && pass "wrapped codex without exec allowed" || fail "wrapped codex --version blocked (rc=$RC)"

SHIM_DIR="$SD/shimbin"
mkdir -p "$SHIM_DIR"
ln -s "$SCRIPT_DIR/../codex/codex-exec-shim.sh" "$SHIM_DIR/codex"
mkdir -p "$SD/real"
printf '%s\n' '#!/usr/bin/env bash' 'echo "real-codex-ran $* marker=${HIMMEL_CODEX_DISPATCH-unset}"' > "$SD/real/codex"
chmod +x "$SD/real/codex"
SHIM_DIR_B="$SD/shimbin-b"
mkdir -p "$SHIM_DIR_B"
ln -s "$SCRIPT_DIR/../codex/codex-exec-shim.sh" "$SHIM_DIR_B/codex"
[ -L "$SHIM_DIR_B/codex" ] && [ -L "$SHIM_DIR/codex" ] || fail "the two shim links were not created"
run_shim() {
  OUT="$(env -u HIMMEL_CODEX_DISPATCH -u CODEX_EXEC_RAW_OK "PATH=$SHIM_DIR:$SHIM_DIR_B:$SD/real:$PATH" "$@" 2>&1)"
  RC=$?
}

run_shim codex exec go on
[ "$RC" -eq 2 ] && pass "shim refuses codex exec" || fail "shim let codex exec through (rc=$RC)"
case "$OUT" in *dispatch-codex-exec.sh*CODEX_EXEC_RAW_OK=1*) pass "shim refusal names the chokepoint and the bypass" ;; *) fail "shim refusal text: $OUT" ;; esac
run_shim codex e go on
[ "$RC" -eq 2 ] && pass "shim refuses the e alias" || fail "shim let codex e through (rc=$RC)"
run_shim codex --version
[ "$RC" -eq 0 ] && [ "$OUT" = "real-codex-ran --version marker=unset" ] && pass "shim passes a non-exec run to the real codex, through two shim dirs" || fail "shim pass-through broke (rc=$RC out=$OUT)"
mkdir -p "$SD/badbin"
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$SD/badbin/readlink"
chmod +x "$SD/badbin/readlink"
OUT="$(env -u HIMMEL_CODEX_DISPATCH -u CODEX_EXEC_RAW_OK "PATH=$SD/badbin:$SHIM_DIR:$SHIM_DIR_B:$SD/real:$PATH" codex --version 2>&1)"
RC=$?
[ "$RC" -eq 0 ] && [ "$OUT" = "real-codex-ran --version marker=unset" ] && pass "a shim that cannot read the other shim's link still reaches the real codex" || fail "readlink failure broke the shim (rc=$RC out=$OUT)"
run_shim HIMMEL_CODEX_DISPATCH=1 codex exec go on
[ "$RC" -eq 0 ] && [ "$OUT" = "real-codex-ran exec go on marker=unset" ] && pass "shim lets the dispatcher's marked run through and strips the marker" || fail "marked run refused or marker leaked (rc=$RC out=$OUT)"
run_shim codex -m model e go on
[ "$RC" -eq 2 ] && pass "shim refuses the e alias after an option value" || fail "shim let codex -m model e through (rc=$RC)"
run_shim CODEX_EXEC_RAW_OK=1 codex exec go on
[ "$RC" -eq 0 ] && pass "CODEX_EXEC_RAW_OK=1 bypasses the shim" || fail "bypass ignored by the shim (rc=$RC)"
run_shim bash "$SD/rogue.sh"
[ "$RC" -ne 0 ] && case "$OUT" in *refused*) true ;; *) false ;; esac && pass "a script-file codex exec exits non-zero with the refusal text" || fail "script-file run not refused at exec (rc=$RC out=$OUT)"
run_shim HIMMEL_CODEX_DISPATCH=1 CODEX_BIN="$SHIM_DIR/codex" codex exec go on
[ "$RC" -eq 2 ] && case "$OUT" in *real-codex-ran*) false ;; *) true ;; esac && pass "a marked run whose CODEX_BIN is a shim link is refused" || fail "CODEX_BIN shim link passed a run (rc=$RC out=$OUT)"
run_shim HIMMEL_CODEX_DISPATCH=1 CODEX_BIN="$SCRIPT_DIR/../codex/codex-exec-shim.sh" codex exec go on
[ "$RC" -eq 2 ] && case "$OUT" in *real-codex-ran*) false ;; *) true ;; esac && pass "a marked run whose CODEX_BIN is the shim script is refused" || fail "CODEX_BIN shim script passed a run (rc=$RC out=$OUT)"
run_shim HIMMEL_CODEX_DISPATCH=1 CODEX_BIN=codex codex exec go on
[ "$RC" -eq 0 ] && [ "$OUT" = "real-codex-ran exec go on marker=unset" ] && pass "a bare CODEX_BIN name still routes a marked run" || fail "bare CODEX_BIN refused (rc=$RC out=$OUT)"
mkdir -p "$SD/cwd/relbin"
printf '%s\n' '#!/usr/bin/env bash' 'echo "cwd-codex-ran $*"' > "$SD/cwd/codex"
cp "$SD/cwd/codex" "$SD/cwd/relbin/codex"
chmod +x "$SD/cwd/codex" "$SD/cwd/relbin/codex"
[ -x "$SD/cwd/codex" ] && [ -x "$SD/cwd/relbin/codex" ] || fail "the cwd codex fixtures were not created"
OUT="$(cd "$SD/cwd" && env -u HIMMEL_CODEX_DISPATCH -u CODEX_EXEC_RAW_OK "PATH=$SHIM_DIR::$SD/real:$PATH" codex --version 2>&1)"
RC=$?
[ "$RC" -eq 0 ] && [ "$OUT" = "real-codex-ran --version marker=unset" ] && pass "the shim skips an empty PATH entry" || fail "empty PATH entry resolved against the cwd (rc=$RC out=$OUT)"
OUT="$(cd "$SD/cwd" && env -u HIMMEL_CODEX_DISPATCH -u CODEX_EXEC_RAW_OK "PATH=$SHIM_DIR:relbin:$SD/real:$PATH" codex --version 2>&1)"
RC=$?
[ "$RC" -eq 0 ] && [ "$OUT" = "real-codex-ran --version marker=unset" ] && pass "the shim skips a relative PATH entry" || fail "relative PATH entry resolved against the cwd (rc=$RC out=$OUT)"

mkdir -p "$SD/native"
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s" "$PATH"' > "$SD/native/claude"
mkdir -p "$SD/lane"
cp "$SD/native/claude" "$SD/lane/claude-openrouter"
chmod +x "$SD/native/claude" "$SD/lane/claude-openrouter"
LAUNCH_OUT="$(env -u WORKER_SESSION_REMOTE_CONTROL -u WORKER_SESSION_CODE_MODE -u WORKER_SESSION_PROFILE_NO_SETTING_SOURCES HIMMEL_TMP_ROOT="$SD/shimroot" WORKER_SESSION_CLAUDE_BIN="$SD/native/claude" bash "$SCRIPT_DIR/../lanes/worker-claude-launcher.sh" 2>&1)"
LAUNCH_FIRST="${LAUNCH_OUT%%:*}"
case "$LAUNCH_FIRST" in "$SD/shimroot/codex-shim-"*) [ -L "$LAUNCH_FIRST/codex" ] && pass "the worker launcher puts a codex shim dir first on PATH" || fail "no codex link in $LAUNCH_FIRST" ;; *) fail "launcher PATH: $LAUNCH_OUT" ;; esac
LAUNCH_OUT="$(env -u WORKER_SESSION_REMOTE_CONTROL -u WORKER_SESSION_CODE_MODE -u WORKER_SESSION_PROFILE_NO_SETTING_SOURCES HIMMEL_TMP_ROOT="$SD/shimroot" WORKER_SESSION_CLAUDE_BIN="$SD/lane/claude-openrouter" bash "$SCRIPT_DIR/../lanes/worker-claude-launcher.sh" 2>&1)"
LAUNCH_RC=$?
[ "$LAUNCH_RC" -eq 0 ] && [ "$LAUNCH_OUT" = "$PATH" ] && pass "a lane launcher keeps its PATH" || fail "lane launcher PATH changed or failed (rc=$LAUNCH_RC): $LAUNCH_OUT"
mkdir -p "$SD/native-m"
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s" "${HIMMEL_CODEX_DISPATCH-unset}"' > "$SD/native-m/claude"
chmod +x "$SD/native-m/claude"
LAUNCH_OUT="$(env -u WORKER_SESSION_REMOTE_CONTROL -u WORKER_SESSION_CODE_MODE -u WORKER_SESSION_PROFILE_NO_SETTING_SOURCES HIMMEL_CODEX_DISPATCH=1 HIMMEL_TMP_ROOT="$SD/shimroot" WORKER_SESSION_CLAUDE_BIN="$SD/native-m/claude" bash "$SCRIPT_DIR/../lanes/worker-claude-launcher.sh" 2>&1)"
LAUNCH_RC=$?
[ "$LAUNCH_RC" -eq 0 ] && [ "$LAUNCH_OUT" = unset ] && pass "the worker launcher clears an inherited dispatch marker" || fail "inherited HIMMEL_CODEX_DISPATCH reached the worker or the launch failed (rc=$LAUNCH_RC): $LAUNCH_OUT"

UNSAFE_CMDS=(
  'codex exec --yolo hi'
  'codex exec --dangerously-bypass-approvals-and-sandbox hi'
  'codex exec --sandbox danger-full-access hi'
  'codex exec -s "danger-full-access" hi'
  'codex exec -sdanger-full-access hi'
  'codex exec --sandbox=danger-full-access hi'
  'codex exec -c sandbox_mode=danger-full-access hi'
  'codex exec --config sandbox_mode="danger-full-access" hi'
  'codex exec -p wide hi'
  'codex exec --profile wide hi'
  'codex exec --disable hooks hi'
  'codex exec --enable x hi'
  'codex exec --add-dir /etc hi'
  'codex exec --dangerously-bypass-hook-trust hi'
  'codex exec --ignore-rules hi'
  'codex -c a=b exec hi'
  'codex exec "a; b" --yolo'
  'codex exec hi 2>&1 --yolo'
  'codex exec $(cat brief) --yolo'
  'FOO="a b" codex exec --yolo'
  $'codex exec hi \\\n  --yolo'
  $'codex exec "line one\nline two" --yolo'
  $'cat <<EOF\ndon\'t\nEOF\ncodex exec --yolo'
  'codex exec --yolo>out.log hi'
  'codex exec --sandbox danger-full-access>out.log hi'
  'codex exec --sandbox=danger-full-access>out.log hi'
  'codex exec --sandbox danger-full-access</dev/null'
  'codex exec --sandbox >out.log danger-full-access hi'
  'codex exec --sandbox 2>&1 danger-full-access hi'
  'codex exec -s &>out.log danger-full-access hi'
  'codex exec >$(date).log --yolo'
  'codex exec --sandbox {fd}>out.log danger-full-access hi'
  'codex exec -s {_log2}<in danger-full-access hi'
)
for mode in on off; do
  for c in "${UNSAFE_CMDS[@]}"; do
    HIMMEL_CONFIG_DIR="$WG_TMP/$mode" run_hook Bash "$c"
    [ "$RC" -eq 2 ] && grep -q "trust-widening" "$ERR" && pass "guard $mode refuses: $c" || fail "guard $mode allowed (rc=$RC): $c"
    CODEX_EXEC_RAW_OK=1 HIMMEL_CONFIG_DIR="$WG_TMP/$mode" run_hook Bash "$c"
    [ "$RC" -eq 2 ] && pass "guard $mode RAW_OK refuses: $c" || fail "guard $mode RAW_OK allowed (rc=$RC): $c"
  done
done
SAFE_CMDS=(
  'codex exec --sandbox workspace-write hi'
  'codex exec -C /x -s read-only hi'
  'codex exec hi && mkdir -p out'
  'codex exec hi; bash -c true'
  'codex exec "explain --yolo and -c"'
  'codex exec hi # --yolo'
  'grep -c x f | codex exec -'
  'codex exec --sandbox read-only >out.log 2>&1 hi'
  'codex exec hi >--yolo'
)
for c in "${SAFE_CMDS[@]}"; do
  HIMMEL_CONFIG_DIR="$WG_TMP/off" run_hook Bash "$c"
  [ "$RC" -eq 0 ] && pass "default OFF allows: $c" || fail "default OFF blocked (rc=$RC): $c"
done
mkdir -p "$SD/badawk"
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$SD/badawk/awk"
chmod +x "$SD/badawk/awk"
PATH="$SD/badawk:$PATH" HIMMEL_CONFIG_DIR="$WG_TMP/off" run_hook Bash 'codex exec --yolo hi'
[ "$RC" -eq 2 ] && pass "a failing awk refuses a raw codex exec" || fail "failing awk let --yolo through (rc=$RC)"
printf '%s\n' '#!/usr/bin/env bash' 'mkdir -p out' 'codex exec --sandbox workspace-write hi' > "$SD/safe.sh"
printf '%s\n' '#!/usr/bin/env bash' 'codex exec --yolo hi' > "$SD/yolo.sh"
HIMMEL_CONFIG_DIR="$WG_TMP/off" run_hook Bash "bash $SD/safe.sh"
[ "$RC" -eq 0 ] && pass "default OFF allows a sandboxed script run" || fail "default OFF blocked a sandboxed script (rc=$RC)"
CODEX_EXEC_RAW_OK=1 HIMMEL_CONFIG_DIR="$WG_TMP/off" run_hook Bash "bash $SD/yolo.sh"
[ "$RC" -eq 2 ] && pass "default OFF refuses a --yolo script even under RAW_OK" || fail "--yolo script allowed (rc=$RC)"

for flag in --yolo --dangerously-bypass-approvals-and-sandbox -sdanger-full-access -cx=y --config=x=y -pwide --profile=wide --disable=hooks --enable=x --add-dir=/etc --dangerously-bypass-hook-trust --ignore-rules; do
  run_shim HIMMEL_CONFIG_DIR="$WG_TMP/off" codex exec "$flag" go
  [ "$RC" -eq 2 ] && case "$OUT" in *trust-widening*) true ;; *) false ;; esac && pass "shim OFF refuses $flag" || fail "shim OFF let $flag through (rc=$RC out=$OUT)"
  run_shim HIMMEL_CONFIG_DIR="$WG_TMP/off" CODEX_EXEC_RAW_OK=1 codex exec "$flag" go
  [ "$RC" -eq 2 ] && pass "shim OFF RAW_OK refuses $flag" || fail "shim RAW_OK let $flag through (rc=$RC)"
done
run_shim HIMMEL_CONFIG_DIR="$WG_TMP/off" codex exec --sandbox workspace-write go
[ "$RC" -eq 0 ] && [ "$OUT" = "real-codex-ran exec --sandbox workspace-write go marker=unset" ] && pass "symlinked shim OFF allows a sandboxed raw run" || fail "symlinked shim OFF refused a sandboxed run (rc=$RC out=$OUT)"
mkdir -p "$SD/lone" "$SD/lonebin"
cp "$SCRIPT_DIR/../codex/codex-exec-shim.sh" "$SD/lone/codex-exec-shim.sh"
chmod +x "$SD/lone/codex-exec-shim.sh"
ln -s "$SD/lone/codex-exec-shim.sh" "$SD/lonebin/codex"
OUT="$(env -u HIMMEL_CODEX_DISPATCH "PATH=$SD/lonebin:$SD/real:$PATH" CODEX_EXEC_RAW_OK=1 codex exec go 2>&1)"
RC=$?
[ "$RC" -eq 2 ] && case "$OUT" in *codex-arg-filter*) true ;; *) false ;; esac && pass "shim without codex-arg-filter.sh refuses exec" || fail "shim without the filter ran (rc=$RC out=$OUT)"

printf '{"tool_name":"Read","tool_input":{"file_path":"scripts/codex/dispatch-codex-exec.sh"}}' | bash "$HOOK" >/dev/null 2>"$ERR"
[ "$?" -eq 0 ] && pass "payload without a command field allowed" || fail "command-less payload blocked"

mkdir -p "$SD/ask/scripts/hooks" "$SD/ask-nojq"
cp "$HOOK" "$SD/ask/scripts/hooks/"
cp -R "$SCRIPT_DIR/lib" "$SD/ask/scripts/hooks/lib"
cp -R "$SCRIPT_DIR/../lib" "$SD/ask/scripts/lib"
cat > "$SD/ask/scripts/lib/workflow-guards.sh" <<'EOF'
workflow_guard_enabled() {
  cat >/dev/null
  echo "asked $1" >> "$ASKED"
  [ "$ANSWER" != warn ] || echo "reminder" >&2
  [ "$ANSWER" = on ]
}
EOF
for t in bash cat tr; do ln -s "$(command -v "$t")" "$SD/ask-nojq/$t"; done
export ASKED="$SD/asked"
ask_case() {
  local label="$1" answer="$2" want="$3" cmd="$4" rc=0 asked=0 text input
  shift 4
  input="$(jq -cn --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}')"
  [ "$cmd" != DAMAGED ] || input='codex exec {'
  rm -f "$ASKED"
  printf '%s' "$input" | env ANSWER="$answer" "$@" bash "$SD/ask/scripts/hooks/block-rogue-codex-exec.sh" >/dev/null 2>"$ERR" || rc=$?
  [ ! -e "$ASKED" ] || asked=$(grep -c . "$ASKED")
  text=
  if grep -q reminder "$ERR"; then text=" reminder"; fi
  if grep -q "through the chokepoint" "$ERR"; then text="$text raw"; fi
  if grep -q "trust-widening" "$ERR"; then text="$text flag"; fi
  if grep -q "failing closed" "$ERR"; then text="$text closed"; fi
  [ -n "$text" ] || [ ! -s "$ERR" ] || text=" other: $(cat "$ERR")"
  [ "rc $rc, asked $asked,${text:- silent}" = "$want" ] && pass "$label" || fail "$label: rc $rc, asked $asked,${text:- silent}; want $want"
}
for answer in on off warn; do
  ask_case "$answer: a harmless command is not asked about" "$answer" "rc 0, asked 0, silent" 'ls -la'
  ask_case "$answer: quoted words are not asked about" "$answer" "rc 0, asked 0, silent" 'git commit -m "codex exec"'
  ask_case "$answer: a benign script is not asked about" "$answer" "rc 0, asked 0, silent" "bash $SD/benign.sh"
done
ask_case "on: a raw run is asked about and refused" on "rc 2, asked 1, raw" 'codex exec hi'
ask_case "off: a raw run is asked about and passes" off "rc 0, asked 1, silent" 'codex exec hi'
ask_case "warn: a raw run passes with the reminder" warn "rc 0, asked 1, reminder" 'codex exec hi'
ask_case "on: the bypass still passes a raw run" on "rc 0, asked 1, silent" 'codex exec hi' CODEX_EXEC_RAW_OK=1
ask_case "warn: a widening flag is refused after the reminder" warn "rc 2, asked 1, reminder flag" 'codex exec --yolo hi'
ask_case "off: the question leaves the list of scripts intact and comes once" off "rc 2, asked 1, flag" "bash $SD/safe.sh; bash $SD/safe.sh; bash $SD/yolo.sh"
ask_case "warn: damaged input with both words is refused after the reminder" warn "rc 2, asked 1, reminder closed" DAMAGED
ask_case "off: without jq both words are refused" off "rc 2, asked 1, closed" 'codex exec hi' PATH="$SD/ask-nojq"
ask_case "off: without jq a harmless command passes" off "rc 0, asked 1, silent" 'ls -la' PATH="$SD/ask-nojq"
echo 'if then' > "$SD/ask/scripts/lib/workflow-guards.sh"
for row in '0|ls -la' '2|codex exec hi'; do
  RC=0
  jq -cn --arg c "${row#*|}" '{tool_name:"Bash",tool_input:{command:$c}}' | LC_ALL=C bash "$SD/ask/scripts/hooks/block-rogue-codex-exec.sh" >/dev/null 2>"$ERR" || RC=$?
  [ "$RC" -eq "${row%%|*}" ] && grep -q "workflow-guards.sh: line 1: syntax error" "$ERR" && pass "workflow-guards.sh with a syntax error is reported: ${row#*|}" || fail "workflow-guards.sh with a syntax error, ${row#*|}: rc $RC, $(cat "$ERR")"
done

echo
if [ "$fails" -ne 0 ]; then
  echo "FAILED: $fails test(s)"; exit 1
fi
echo "ALL PASS"
