#!/usr/bin/env bash
# test-retask-doc-bus.sh — Greps the RETASK doc and
# the glossary for the bus rules: a stored record is data, the T1/T4/T6 residuals
# (same-uid, open store), and the himmel-bus glossary entry. bash 3.2-safe.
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

has "$DOC" 'record that is still in the store is data' "retask doc: a stored bus record is data"
has "$DOC" "session's own shell can reach the message store" "retask doc: no hook keeps a session's shell out of the store"
lacks "$DOC" "pending \($KP-4818 T6\)" "retask doc: no stale pending-guard sentence"
has "$DOC" 'recomputes the chain' "retask doc: same-uid residual"
has "$DOC" 'worker-token\.sh current` first and falls back' "retask doc: the readers ask worker-token.sh current first and fall back only after it"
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
