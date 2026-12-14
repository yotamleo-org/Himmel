#!/usr/bin/env bash
# Pins scripts/himmelctl/lib/operator-gate.js: markers, harness ancestry, TTY and the guarded fixture seam.
# The fixture cases run under HIMMELCTL_OPERATOR_PROC; the live cases walk the real /proc.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
GATE="$REPO/scripts/himmelctl/lib/operator-gate.js"
CLEAN="$HERE/fixtures/operator-proc-clean"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/operator-gate.XXXXXX") || exit 1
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
    CODEX_THREAD_ID CODEX_SANDBOX_NETWORK_DISABLED ANTIGRAVITY_AGENT AGY_SESSION HERMES_HOME; do
    fixture; printf '{"%s":"1"}\n' "$m" > "$FX/environ.json"
    has "marker $m refuses" "env marker $m" "$(under "$FX")"
done
fixture; printf '{"CLAUDECODE":"","HERMES_HOME":""}\n' > "$FX/environ.json"
eq "an empty marker does not refuse" ok "$(under "$FX")"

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
chain 65; has "a chain over 64 hops refuses" "cannot walk" "$(under "$FX")"

has "requireTty refuses a pipe" "not a terminal" "$(under "$CLEAN" '{"requireTty":true}' </dev/null)"
if command -v python3 >/dev/null 2>&1; then
    out=$(HIMMELCTL_OPERATOR_PROC="$CLEAN" python3 -I -c 'import pty,sys; sys.exit(pty.spawn(sys.argv[1:]) >> 8)' \
        node -e "$JS" "$GATE" '{"requireTty":true}' </dev/null 2>/dev/null | tr -d '\r')
    eq "the clean fixture in a pty is admitted with requireTty" ok "$out"
else
    echo "SKIP pty case: no python3"
fi

# shellcheck disable=SC2016 # the shim's own variables
printf '%s\n' '#!/usr/bin/env bash' 'case "$*" in *"-p 1") echo "0 /sbin/launchd" ;; *) echo "1 $PS_PARENT" ;; esac' > "$tmp/ps"
chmod +x "$tmp/ps"
ps_case() { env -i PATH="$PATH" PS_PARENT="$1" node -e "$JS" "$GATE" "{\"platform\":\"darwin\",\"psCmd\":\"$2\"}" 2>/dev/null; }
has "a ps parent named claude refuses on darwin" "(claude)" "$(ps_case /usr/local/bin/claude "$tmp/ps")"
eq "control: a ps parent named zsh is admitted" ok "$(ps_case /bin/zsh "$tmp/ps")"
has "a failing ps refuses" "cannot walk" "$(ps_case /bin/zsh "$tmp/no-ps")"

has "a real CLAUDECODE is refused with the seam unset" "env marker CLAUDECODE" \
    "$(env -i PATH="$PATH" CLAUDECODE=1 node -e 'const r = require(process.argv[1]).check({ env: process.env }); console.log(r.reasons.join("; "))' "$GATE")"

if [ -r /proc/self/stat ]; then
    cp "$(command -v bash)" "$tmp/claude"; cp "$(command -v bash)" "$tmp/plainsh"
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
            'read -r _ < "$1"; HIMMELCTL_OPERATOR_PROC="$2" node -e "$3" "$4" > "$5" 2>/dev/null; echo d > "$6"' \
            _ "$tmp/go" "$CLEAN" "$JS" "$ga/scripts/himmelctl/lib/operator-gate.js" "$tmp/detached.out" "$tmp/done" \
            </dev/null >/dev/null 2>&1 & )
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

echo "operator-gate: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
