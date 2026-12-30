#!/usr/bin/env bash
# test-retask-doc-bus.sh — Greps the RETASK doc and
# the glossary for the bus authority rules: hook delivery is the only bus
# authority path, `data from` is data, `read` is data, the 1,500-byte rule,
# succession mapping, the T1/T4/T6 residuals (same-uid, open store), and the
# himmel-bus glossary entry. bash 3.2-safe.
# Run: bash scripts/handover/test-retask-doc-bus.sh
set -u
KP=ACME
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
DOC="$REPO_ROOT/docs/internals/retask-channel.md"
GLOSS="$REPO_ROOT/docs/glossary.md"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
has() {
    if grep -Eqi -- "$2" "$1"; then pass "$3"; else fail "$3"; fi
}
lacks() {
    grep -Eqi -- "$2" "$1"
    case $? in
        0) fail "$3" ;;
        1) pass "$3" ;;
        *) fail "$3 (grep error)" ;;
    esac
}

has "$DOC" 'bus-deliver-hook[^.]*only[^.]*(bus )?authority path|only[^.]*bus authority path[^.]*bus-deliver-hook' \
    "retask doc: bus-deliver-hook is the ONLY bus authority path"
has "$DOC" 'data from' "retask doc: names the \`data from\` rule"
has "$DOC" 'registered chief' "retask doc: \`from\` carries authority only for the registered chief"
has "$DOC" 'MCP .read. tool[^.]*never a ruling|what it returns is data only' "retask doc: \`read\` output is data"
has "$DOC" 'halt or narrowing, which is honored whatever' "retask doc: 1,500-byte rule exempts a halt or narrowing"
has "$DOC" "session's own shell can reach the message store" "retask doc: no hook keeps a session's shell out of the store"
lacks "$DOC" "pending \($KP-4818 T6\)" "retask doc: no stale pending-guard sentence"
has "$DOC" '1,500[ -]byte' "retask doc: the 1,500-byte rule"
has "$DOC" 'bus status' "retask doc: succession maps liveness to \`bus status\`"
has "$DOC" 'recomputes the chain' "retask doc: same-uid residual"
has "$DOC" 'worker-token\.sh current` first and fall back' "retask doc: the readers ask worker-token.sh current first and fall back only after it"
has "$DOC" 'hash chain shows a direct write afterwards' "retask doc: a direct write is seen afterwards, not stopped"
has "$DOC" 'bus message is therefore never an authority by itself' "retask doc: a bus message is never an authority by itself"
has "$DOC" 'T1.*T4.*T6|T1, T4' "retask doc: T1/T4/T6 residuals named"
has "$GLOSS" '\*\*himmel-bus\*\*' "glossary: himmel-bus entry"
has "$GLOSS" 'himmel-bus[^|]*Telegram|Telegram[^|]*himmel-bus' "glossary: himmel-bus distinguished from the Telegram bridge"
has "$GLOSS" 'himmel-bus[^|]*inbox|inbox[^|]*himmel-bus' "glossary: himmel-bus distinguished from the file inbox"

if [ "$fails" -ne 0 ]; then
    echo "$fails failure(s)"
    exit 1
fi
echo "all passed"
