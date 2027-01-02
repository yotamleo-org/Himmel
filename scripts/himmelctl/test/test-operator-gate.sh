#!/usr/bin/env bash
# Promise: an agent session is refused operator-only config writes; the operator at a terminal is not.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/../../lib/testlib-stand-in-program.sh"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
GATE="$REPO/scripts/himmelctl/lib/operator-gate.js"
CLEAN="$HERE/fixtures/operator-proc-clean"
# shellcheck source=_hermetic-home.sh
. "$HERE/_hermetic-home.sh"
tmp=$(mktemp -d "${_HPROV_BASE%/}/operator-gate.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
unset HIMMELCTL_OPERATOR_PROC
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
has() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1 (missing '$2' in: $3)" ;; esac; }
lacks() { case "$3" in *"$2"*) fail "$1 (found '$2' in: $3)" ;; *) pass "$1" ;; esac; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2', got '$3')"; fi; }

JS='const r = require(process.argv[1]).check(JSON.parse(process.argv[2] || "{}"));
console.log(r.ok ? "ok" : "refused: " + r.reasons.join("; "))'
under() { local fx="$1"; shift; HIMMELCTL_OPERATOR_PROC="$fx" node -e "$JS" "$GATE" "$@" 2>/dev/null; }
n=0
fixture() { n=$((n + 1)); FX="$tmp/fx$n"; cp -R "$CLEAN" "$FX"; }
entry() {
    mkdir -p "$FX/$1"
    printf '%s (%s) S %s 1 1 0 -1 0\n' "$1" "$2" "$3" > "$FX/$1/stat"
    printf '%s\n' "$2" > "$FX/$1/comm"
    local pid="$1"; shift 3
    : > "$FX/$pid/cmdline"
    local a; for a in "$@"; do printf '%s\0' "$a" >> "$FX/$pid/cmdline"; done
}

eq "the clean fixture is admitted" ok "$(under "$CLEAN")"
for m in CLAUDECODE CLAUDE_CODE_ENTRYPOINT HIMMEL_CONSOLE_LEG HIMMEL_RELEASE_MANAGER HIMMEL_BRIDGE_SESSION \
    CODEX_THREAD_ID CODEX_SANDBOX_NETWORK_DISABLED ANTIGRAVITY_AGENT AGY_SESSION HERMES_UNKNOWN_NAME; do
    fixture; printf '{"%s":"1"}\n' "$m" > "$FX/environ.json"
    has "marker $m refuses" "env marker $m" "$(under "$FX")"
done
fixture; printf '{"CLAUDECODE":"","CODEX_THREAD_ID":""}\n' > "$FX/environ.json"
eq "an empty marker does not refuse" ok "$(under "$FX")"

fixture; printf '{"HERMES_HOME":"/x/.hermes","HERMES_DIR":"/x/hermes-agent","HERMES_PY":"/x/venv/bin/python"}\n' > "$FX/environ.json"
eq "a terminal with only an installed Hermes's variables is admitted" ok "$(under "$FX")"
for m in HERMES_AGENT HERMES_TURN_LINEAGE HERMES_SESSION_ID HERMES_RPC_TOKEN HERMES_DELEGATED_CHILD_CONTEXT; do
    fixture; printf '{"HERMES_HOME":"/x/.hermes","%s":"1"}\n' "$m" > "$FX/environ.json"
    entry 300 bash 200 bash; entry 200 bash 1 bash
    has "a shell a Hermes session started, carrying $m, is refused" "env marker $m" "$(under "$FX")"
done

for h in claude codex agy antigravity gemini hermes t3code; do
    fixture; entry 300 "$h" 200 "$h"
    has "ancestor $h refuses" "pid 300 ($h)" "$(under "$FX")"
done
fixture; entry 300 2.1.346 200 /opt/x; ln -s /opt/claude/versions/2.1.346 "$FX/300/exe"
has "an exe under claude/versions refuses" "pid 300 (claude)" "$(under "$FX")"
fixture; entry 300 bash 200 /usr/bin/claude
has "argv[0] naming a harness refuses" "pid 300 (claude)" "$(under "$FX")"
fixture; entry 300 node 200 node /x/node_modules/@anthropic-ai/claude-code/cli.js
has "node running the claude-code cli refuses" "pid 300 (claude)" "$(under "$FX")"
fixture; entry 300 node 200 node /x/node_modules/@openai/codex/bin/codex.js
has "node running codex refuses" "pid 300 (codex)" "$(under "$FX")"
fixture; entry 300 node 200 node /x/server.js
eq "control: another node script is admitted" ok "$(under "$FX")"
fixture; entry 300 'a b)c' 200 bash
eq "a comm holding a space and ) is admitted" ok "$(under "$FX")"
entry 200 claude 1 claude
has "and the walk still reaches the parent above it" "pid 200 (claude)" "$(under "$FX")"
fixture; rm "$FX/200/stat"
has "an unreadable stat refuses" "cannot walk" "$(under "$FX")"
chain() {
    local i=1000 end=$((1000 + $1))
    fixture; printf '101 (node) R 1000 1 1 0 -1 0\n' > "$FX/self/stat"
    while [ "$i" -lt "$end" ]; do entry "$i" sh "$((i + 1))" sh; i=$((i + 1)); done
    entry "$end" sh 1 sh
}
chain 10; eq "control: a short chain is admitted" ok "$(under "$FX")"
chain 10; entry 1010 sh 0 sh; eq "a chain whose top parent lies outside the pid namespace is admitted" ok "$(under "$FX")"
chain 10; entry 1010 claude 0 claude; has "and a harness at that top still refuses" "pid 1010 (claude)" "$(under "$FX")"
chain 65; has "a chain over 64 hops refuses" "cannot walk" "$(under "$FX")"

has "requireTty refuses a pipe" "not a terminal" "$(under "$CLEAN" '{"requireTty":true}' </dev/null)"
if command -v python3 >/dev/null 2>&1; then
    out=$(HIMMELCTL_OPERATOR_PROC="$CLEAN" python3 -I "$HERE/pty-run.py" 120 \
        node -e "$JS" "$GATE" '{"requireTty":true}' </dev/null 2>/dev/null | tr -d '\r')
    eq "the clean fixture in a pty is admitted with requireTty" ok "$out"
else
    echo "SKIP pty case: no python3"
fi

cg() { printf '0::/user.slice/user-1000.slice/user@1000.service/app.slice/%s\n' "$1" > "$FX/self/cgroup"; }
slice=app-t3code.slice/app-t3code-agents.slice/app-t3code-agents-0123456789ab.slice
term="$slice/t3code-terminal-1a2b3c4d.scope"
agent="$slice/t3code-claude-1a2b3c4d.scope"
hermes_home() { printf '{"HERMES_HOME":"/x/.hermes"}\n' > "$FX/environ.json"; }
t3_shell() { fixture; cg "$1"; entry 300 bash 200 bash; entry 200 t3code 1 t3code; }

t3_shell "$term"
eq "a shell in a T3 terminal is admitted" ok "$(under "$FX")"
t3_shell app-t3code.slice/app-t3code-agents.slice/t3code-terminal-1a2b3c4d.scope
eq "and one directly under the agents slice" ok "$(under "$FX")"
t3_shell "$term"; hermes_home
eq "and HERMES_HOME there is no reason to refuse" ok "$(under "$FX")"
t3_shell "$term"; entry 200 t3code 150 t3code; entry 150 t3code 1 t3code
eq "a T3 terminal below two T3 processes is admitted" ok "$(under "$FX")"
t3_shell "$term"; printf '{"CLAUDECODE":"1"}\n' > "$FX/environ.json"
has "a marker still refuses in a T3 terminal" "env marker CLAUDECODE" "$(under "$FX")"

for g in "$agent" "$slice/t3code-codex-1a2b3c4d.scope" app-com.t3tools.T3Code-4242.scope \
    "$term/sub.scope" t3code-terminal-1a2b3c4d.scope; do
    t3_shell "$g"
    has "a shell under t3code in ${g##*-0123456789ab.slice/} is refused" "pid 200 (t3code)" "$(under "$FX")"
done

fixture; cg "$agent"; entry 300 claude 200 claude; entry 200 t3code 1 t3code
out=$(under "$FX")
has "an agent's own shell is refused by its agent" "pid 300 (claude)" "$out"
has "and by T3" "pid 200 (t3code)" "$out"
fixture; cg "$term"; entry 300 claude 250 claude; entry 250 bash 200 bash; entry 200 t3code 1 t3code
out=$(under "$FX")
has "an agent started inside a T3 terminal is refused" "pid 300 (claude)" "$out"
lacks "for the agent, not for T3" "(t3code)" "$out"

fixture; cg app-konsole-1.scope; entry 300 bash 200 bash; entry 200 konsole 1 konsole; hermes_home
eq "a shell in the operator's own terminal with HERMES_HOME is admitted" ok "$(under "$FX")"

# shellcheck disable=SC2016 # the shim's own variables
printf '%s\n' '#!/usr/bin/env bash' \
    'case "$4" in 1) ppid=0 cmd=/sbin/launchd ;; *) ppid=1 cmd="$PS_PARENT" ;; esac' \
    'case "$2" in comm=) echo "$cmd" ;; *tty=*) echo "$ppid ?? $cmd" ;; *) echo "$ppid $cmd" ;; esac' > "$tmp/ps"
chmod +x "$tmp/ps"
ps_case() { env -i PATH="$PATH" PS_PARENT="$1" node -e "$JS" "$GATE" "{\"platform\":\"darwin\",\"psCmd\":\"$2\"}" 2>/dev/null; }
has "a ps parent named claude refuses on darwin" "(claude)" "$(ps_case /usr/local/bin/claude "$tmp/ps")"
eq "control: a ps parent named zsh is admitted" ok "$(ps_case /bin/zsh "$tmp/ps")"
has "a failing ps refuses" "cannot walk" "$(ps_case /bin/zsh "$tmp/no-ps")"

hermes_child() { env -i PATH="$PATH" HERMES_HOME=/x/.hermes PS_PARENT="$1" node -e "$JS" "$GATE" "{\"platform\":\"darwin\",\"psCmd\":\"$tmp/ps\"}" 2>/dev/null; }
mac_python=/Library/Frameworks/Python.framework/Versions/3.11/Resources/Python.app/Contents/MacOS/Python
has "a child of a Python-run Hermes is refused on darwin" "(hermes)" \
    "$(hermes_child "$mac_python /Users/x/.local/bin/hermes gateway")"
has "and of Hermes run as a module" "(hermes)" \
    "$(hermes_child "/Users/x/.hermes/hermes-agent/venv/bin/python3 -m hermes_cli.main mcp")"
has "and with interpreter flags before the script" "(hermes)" "$(hermes_child "/usr/bin/python3 -u -X dev /Users/x/.local/bin/hermes")"
eq "control: a child of another Python program is admitted" ok "$(hermes_child "/usr/bin/python3 /Users/x/server.py")"
eq "control: and of one that only gets a Hermes path as data" ok \
    "$(hermes_child "/usr/bin/python3 /Users/x/server.py /Users/x/.hermes/hermes-agent/notes.txt")"
eq "control: and of code given with -c" ok "$(hermes_child "/usr/bin/python3 -uc pass /Users/x/.local/bin/hermes")"
eq "control: and of a script read from stdin" ok "$(hermes_child "/usr/bin/python3 - /Users/x/.local/bin/hermes")"

T3APP='/Users/x/Applications/T3 Code (Nightly).app/Contents/MacOS/T3 Code (Nightly)'
# shellcheck disable=SC2016 # the shim's own variables
printf '%s\n' '#!/usr/bin/env bash' \
    'case "$4" in' \
    '    1) ppid=0 tty="??" cmd=/sbin/launchd ;;' \
    '    99999900) ppid=1 tty="$T3_TTY" cmd="$T3APP" ;;' \
    '    99999800) ppid=99999900 tty="$BELOW_TTY" cmd="$BELOW" ;;' \
    '    *) ppid=99999800 tty="$BELOW_TTY" cmd=/bin/sh ;;' \
    'esac' \
    'case "$2" in comm=) echo "$cmd" ;; *tty=*) echo "$ppid $tty $cmd" ;; *) echo "$ppid $cmd" ;; esac' > "$tmp/macps"
chmod +x "$tmp/macps"
mac_case() {
    env -i PATH="$PATH" T3APP="$T3APP" BELOW="$1" BELOW_TTY="$2" T3_TTY="$3" \
        node -e "$JS" "$GATE" "{\"platform\":\"darwin\",\"psCmd\":\"$tmp/macps\"}" 2>/dev/null
}
eq "a shell in a T3 terminal is admitted on darwin" ok "$(mac_case /bin/zsh ttys003 '??')"
has "a program under T3 without a terminal is refused on darwin" "(t3code)" "$(mac_case /opt/x/runner '??' '??')"
has "and one only holding T3's own terminal is refused" "(t3code)" "$(mac_case /opt/x/runner ttys001 ttys001)"
has "an agent under T3 is refused whatever its terminal" "(claude)" "$(mac_case /usr/local/bin/claude ttys003 '??')"

has "a real CLAUDECODE is refused with the seam unset" "env marker CLAUDECODE" \
    "$(env -i PATH="$PATH" CLAUDECODE=1 node -e 'const r = require(process.argv[1]).check({ env: process.env }); console.log(r.reasons.join("; "))' "$GATE")"

if [ -r /proc/self/stat ]; then
    stand_in_program "$(command -v bash)" "$tmp/claude"; stand_in_program "$(command -v bash)" "$tmp/plainsh"
    # shellcheck disable=SC2016 # $$, $1 and $2 expand in the copied shell
    live='echo "copy=$$"; node -e "$1" "$2" "{\"env\":{}}"; :'
    out=$("$tmp/claude" -c "$live" _ "$JS" "$GATE")
    copy=$(printf '%s\n' "$out" | sed -n 's/^copy=//p')
    has "a live ancestor copied to claude refuses, naming its pid" "pid $copy (claude)" "$out"
    out=$("$tmp/plainsh" -c "$live" _ "$JS" "$GATE")
    copy=$(printf '%s\n' "$out" | sed -n 's/^copy=//p')
    lacks "control: the same copy under another name is not named" "pid $copy (" "$out"
else
    echo "SKIP live /proc cases"
fi

tree() {
    mkdir -p "$1/scripts/himmelctl/lib" "$1/scripts/lib"
    cp "$GATE" "$REPO/scripts/himmelctl/lib/helpers.js" "$1/scripts/himmelctl/lib/"
    cp "$REPO/scripts/lib/config-seam-gate.sh" "$REPO/scripts/lib/chokepoint-seam-guard.sh" "$1/scripts/lib/"
    cp "$REPO/scripts/chokepoints.json" "$1/scripts/"
}
tree "$tmp/anchorcopy"; mkdir "$tmp/anchorcopy/.git"
out=$(HIMMELCTL_OPERATOR_PROC="$CLEAN" CODEX_THREAD_ID=x node -e "$JS" "$tmp/anchorcopy/scripts/himmelctl/lib/operator-gate.js" 2>/dev/null)
has "a non-worktree copy refuses the seam to a Codex process" "seam refused" "$out"
has "and names the real marker" "CODEX_THREAD_ID" "$out"
rmdir "$tmp/anchorcopy/.git"; echo 'gitdir: /nonexistent' > "$tmp/anchorcopy/.git"
eq "control: the same tree as a linked worktree honours the seam" ok \
    "$(HIMMELCTL_OPERATOR_PROC="$CLEAN" CODEX_THREAD_ID=x node -e "$JS" "$tmp/anchorcopy/scripts/himmelctl/lib/operator-gate.js" 2>/dev/null)"

if command -v setsid >/dev/null 2>&1 && [ -r /proc/self/stat ]; then
    ga="$tmp/ga"; tree "$ga"; echo 'gitdir: /nonexistent' > "$ga/.git"
    mkfifo "$tmp/go" "$tmp/done"
    detached() {
        exec 3<>"$tmp/go" 4<>"$tmp/done"
        # shellcheck disable=SC2016 # expands in the detached fake claude
        ( setsid env -i PATH="$PATH" HIMMEL_REPO="$ga" "$@" "$tmp/claude" -c \
            'read -r _; HIMMELCTL_OPERATOR_PROC="$1" node -e "$2" "$3" > "$4" 2>/dev/null; echo d > "$5"' \
            _ "$CLEAN" "$JS" "$ga/scripts/himmelctl/lib/operator-gate.js" "$tmp/detached.out" "$tmp/done" \
            <"$tmp/go" >/dev/null 2>&1 & )
        echo g >&3
        read -r -t 60 -u 4 _ || echo "timed out" > "$tmp/detached.out"
        exec 3>&- 4>&-
        cat "$tmp/detached.out"
    }
    has "the real seam guard refuses a seam absent from the launch env" "seam refused" "$(detached CSG_UNUSED=1)"
    eq "control: the same seam set at launch is honoured" ok "$(detached "HIMMELCTL_OPERATOR_PROC=$CLEAN")"
else
    echo "SKIP scratch-anchor seam cases: no setsid or /proc"
fi

BIN="$REPO/scripts/himmelctl/bin.js"
H="$tmp/cli"
CFG="$H/.himmel/config.json"
mkdir -p "$H/.himmel"
fixture; printf '{"CODEX_THREAD_ID":"x"}\n' > "$FX/environ.json"; MARKED="$FX"
cli() {
    local proc="$1"; shift
    ( cd "$tmp" && HOME="$H" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_CONFIG_DIR="$H/.himmel" \
        HIMMEL_CONFIG_AUDIT_DIR="$H/state" HIMMEL_CONFIG_AUDIT_ENV_FILE="$H/no.env" \
        HIMMELCTL_OPERATOR_PROC="$proc" "$@" 2>&1 </dev/null )
}
marked() { out=$(cli "$MARKED" node "$BIN" config "$@"); rc=$?; }
last() { printf '%s\n' "$out" | tail -n 1; }
at_pty() {
    out=$(cli "$CLEAN" python3 -I "$HERE/pty-run.py" 120 \
        node "$BIN" config "$@"); rc=$?
    out=${out//$'\r'/}
}
bytes() { if [ -e "$CFG" ]; then cksum < "$CFG"; else echo absent; fi; }
reset_cfg() { local d='{"version":1}'; printf '%s\n' "${1:-$d}" > "$CFG"; before=$(bytes); }

if ! command -v python3 >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
    echo "SKIP config CLI cases: python3 and jq are needed"
else
reset_cfg
marked set policy.guards.guard-worker-wakeup off
eq "(a) a marked process cannot set a guard" 3 "$rc"
has "(a) the refusal names the marker" "env marker CODEX_THREAD_ID" "$out"
eq "(a) and writes nothing" "$before" "$(bytes)"

marked set policy.PREPUBLISH_TESTS_HERE on
eq "(a) a marked process cannot say whether tests may start here" 3 "$rc"
eq "(a) and writes nothing" "$before" "$(bytes)"

marked set policy.destructive_check off
eq "(a) an agent cannot switch off the check on commands that destroy" 3 "$rc"
eq "(a) and writes nothing" "$before" "$(bytes)"
at_pty set policy.destructive_check maybe
eq "(b) the check on commands that destroy takes on or off only" 2 "$rc"
at_pty set policy.destructive_check off
eq "(b) the user can switch it off" "0 off" "$rc $(jq -r .policy.destructive_check "$CFG")"
marked list policy.destructive_check --json
eq "(b) and the list shows it with its words for the page" "off off true Safety" "$(last | jq -r '.rows[0] | "\(.value) \(.choice) \(.protected) \(.page.section)"')"
at_pty reset policy.destructive_check
eq "(b) and back on" "0 null" "$rc $(jq -r .policy.destructive_check "$CFG")"

at_pty set policy.guards.guard-worker-wakeup off
eq "(b) the operator can set it" 0 "$rc"
marked get policy.guards.guard-worker-wakeup
eq "(b) get prints value and layer" "policy.guards.guard-worker-wakeup: off (layer: config.json:policy.guards)" "$(last)"

reset_cfg
at_pty set policy.guards.block-read-secrets warn
eq "(c) a mode outside allowedModes exits 2" 2 "$rc"
has "(c) with the allowedModes reason" "not in allowedModes" "$out"
eq "(c) and writes nothing" "$before" "$(bytes)"
marked set policy.guards.block-read-secrets warn --dry-run
eq "(c) bin.js validates before the gate and in a dry run" 2 "$rc"
has "(c) naming its own usage" "himmelctl: config set:" "$out"

reset_cfg '{"version":1,"policy":{"guards":{"guard-worker-wakeup":"off"}}}'
marked reset policy.guards.guard-worker-wakeup --yes
eq "(d') a marked process cannot reset a guard" 3 "$rc"
eq "(d') and writes nothing" "$before" "$(bytes)"
at_pty reset policy.guards.guard-worker-wakeup --yes
eq "(d) the operator can reset it" 0 "$rc"
eq "(d) the key is gone" null "$(jq -c '.policy.guards["guard-worker-wakeup"]' "$CFG")"
marked get policy.guards.guard-worker-wakeup
eq "(d) and get falls back to the registry" "policy.guards.guard-worker-wakeup: off (layer: registry-default)" "$(last)"

reset_cfg
marked set reports.report_day utc
eq "(e) an unprotected key needs no operator" 0 "$rc"
eq "(e) and is written" utc "$(jq -r '.reports.report_day' "$CFG")"
mkdir -p "$H/vault"
marked set luna.vaultPath "$H/vault"
eq "(e) the behaviour route stays open" 0 "$rc"

marked list policy.guards --json
eq "(f) list exits 0" 0 "$rc"
eq "(f) one row per workflow guard" "$(jq '[.guards[]|select(.tier=="workflow")]|length' "$REPO/scripts/guardrails/guards.json")" \
    "$(last | jq '[.rows[]|select(.tier=="workflow")]|length')"
eq "(f) one hard-guard count" "$(jq '[.guards[]|select(.tier!="workflow")]|length' "$REPO/scripts/guardrails/guards.json")" \
    "$(last | jq '.hardGuards')"
eq "(f) every row carries mustRun" true "$(last | jq '[.rows[]|select(.tier=="workflow")|has("mustRun")]|all')"
marked list policy.guards
eq "(f) the text form prints one hard-guard line" 1 "$(printf '%s\n' "$out" | grep -c '^hard guards: ')"

reset_cfg
marked set telegram '{}' --json
eq "(g) an ancestor of protected keys is protected" 3 "$rc"
eq "(g) and writes nothing" "$before" "$(bytes)"

out=$(cli "$MARKED" env -u HIMMEL_POLICY_FOLLOWS_HOME HIMMEL_LUNA_CONFIG_PATH="$CFG" node "$BIN" config list luna --json); rc=$?
eq "(h) list luna exits 0 under a moved HOME" 0 "$rc"
has "(h) and warns about it" "is not your passwd home" "$out"

reset_cfg
PTY_INPUT=$'\n' at_pty set telegram.project /work/shop
eq "(k) a project is not taken over without a yes" 3 "$rc"
has "(k) the hooks are named before the question" "hooks) run here too" "${out%%"[y/N]"*}"
has "(k) and the environment settings" "environment settings count" "${out%%"[y/N]"*}"
eq "(k) and writes nothing" "$before" "$(bytes)"
PTY_INPUT=$'\n' at_pty set telegram '{"project":"/work/shop"}' --json
eq "(k) nor through the section above it" "3 $before" "$rc $(bytes)"
PTY_INPUT=$'y\n' at_pty set telegram.project /work/shop
eq "(k) a yes writes it" "0 /work/shop" "$rc $(jq -r '.telegram.project' "$CFG")"
at_pty reset telegram.project
eq "(k) taking it back needs no question" "0 null" "$rc $(jq -r '.telegram.project' "$CFG")"
PTY_INPUT=$'\n' at_pty set telegram.bots.family.on true
eq "(l) a further bot is not switched on without a yes" "3 null" "$rc $(jq -r '.telegram.bots.family.on' "$CFG")"
has "(l) and the risk is named before the question" "read the files on this computer" "${out%%"[y/N]"*}"
PTY_INPUT=$'y\n' at_pty set telegram.bots.family.on true
eq "(l) a yes switches it on" "0 true" "$rc $(jq -r '.telegram.bots.family.on' "$CFG")"

reset_cfg
at_pty set policy.limits.subagentCaps.spawnDepth 3
eq "(i) a nested limit can be set" 0 "$rc"
marked get policy.limits.subagentCaps.spawnDepth
has "(i) and read back" "policy.limits.subagentCaps.spawnDepth: 3 " "$out"
before=$(bytes)
marked reset policy.limits.subagentCaps
eq "(j) a subtree reset needs --yes" 2 "$rc"
has "(j) and lists the children" "policy.limits.subagentCaps.spawnDepth" "$out"
marked reset policy.limits.subagentCaps --dry-run
eq "(j) a reset dry run exits 0" 0 "$rc"
marked set policy.guards.guard-worker-wakeup off --dry-run
eq "(j) a set dry run exits 0" 0 "$rc"
eq "(j) and neither writes" "$before" "$(bytes)"
at_pty reset policy.limits.subagentCaps --yes
eq "(i) reset removes the subtree" "0 null" "$rc $(jq -c '.policy.limits.subagentCaps' "$CFG")"

marked set policy.Guards.guard-worker-wakeup off
eq "a miscased path is unknown" 2 "$rc"
marked set reports.nonsense x
eq "an unknown field is refused" 2 "$rc"
marked set reports.shift_idle_min soon
eq "a non-number for a number is refused" 2 "$rc"
marked set lane_grants.codex x
eq "a list value needs --json" 2 "$rc"
marked get no.such.path
eq "an unknown get exits 2" 2 "$rc"

if [ "$(id -u)" != 0 ]; then
    reset_cfg
    at_pty set policy.limits.fleetCap 3
    cat > "$tmp/nopost.js" <<'JS'
const fs = require('fs');
const path = require('path');
const real = fs.renameSync;
fs.renameSync = (a, b) => {
  real(a, b);
  if (b === process.env.NOPOST_CFG) fs.chmodSync(path.join(process.env.HIMMEL_CONFIG_AUDIT_DIR, 'audit.jsonl'), 0o444);
};
JS
    out=$(cli "$CLEAN" env NOPOST_CFG="$CFG" python3 -I "$HERE/pty-run.py" 120 \
        node -r "$tmp/nopost.js" "$BIN" config set policy.limits.fleetCap 2); rc=$?
    eq "(k) a failed audit row exits 4" 4 "$rc"
    has "(k) naming the backup" "committed but unaudited, backup " "$out"
    eq "(k) and the value is on disk" 2 "$(jq -r '.policy.limits.fleetCap' "$CFG")"
fi

marked migrate
eq "(l) migrate is not a verb yet" 2 "$rc"

reset_cfg
printf 'TRACKER=local\n' > "$H/.himmel/himmel.conf"
marked get commit.tracker
eq "(m) a set himmel.conf key shows its layer" "commit.tracker: local (layer: himmel.conf)" "$(last)"
marked get commit.ticketIdRequired
eq "(m) an unset one says default" "commit.ticketIdRequired: (unset) (layer: default)" "$(last)"
marked reset commit.tracker
eq "a behaviour reset drops the key" "0 " "$rc $(grep '^TRACKER=' "$H/.himmel/himmel.conf")"

reset_cfg
out=$(env -i PATH="$PATH" HOME="$H" HIMMEL_CONFIG_AUDIT_DIR="$H/state" HIMMEL_CONFIG_DIR="$H/.himmel" \
    HIMMEL_CONFIG_AUDIT_ENV_FILE="$H/no.env" CLAUDECODE=1 HIMMEL_LUNA_CONFIG_PATH="$CFG" \
    node "$BIN" config set policy.guards.guard-worker-wakeup off 2>&1 </dev/null); rc=$?
eq "(n) the real environment's marker refuses with the seam unset" 3 "$rc"
eq "(n) and writes nothing" "$before" "$(bytes)"
fi

chain 10; rm -r "$FX/1"; entry 1010 sh 0 sh
has "a parent outside the namespace with pid 1 unreadable refuses" "cannot walk" "$(under "$FX")"
chain 10; entry 1010 sh 0 sh; entry 1 claude 0 claude
has "a parent outside the namespace under a harness pid 1 refuses" "pid 1 (claude)" "$(under "$FX")"
chain 10; printf '101 (node) R 0 1 1 0 -1 0\n' > "$FX/self/stat"
has "a process whose own parent is outside the namespace refuses" "cannot walk" "$(under "$FX")"
fixture; printf '101 (node) R 0 1 1 0 -1 0\n' > "$FX/self/stat"; rm -r "$FX/1"
has "and refuses with no pid 1 to inspect" "cannot walk" "$(under "$FX")"
chain 10; entry 1010 sh 0 sh; rm "$FX/1/comm" "$FX/1/cmdline"
has "a parent outside the namespace with pid 1 unidentifiable refuses" "cannot identify pid 1" "$(under "$FX")"

echo "operator-gate: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
