#!/usr/bin/env bash
# selector: tree-scan
# Promise: no tracked non-history file references a retired message channel.
# Usage: test-message-channels.sh [--count | --list [rows]]
set -u

ACTIVE_ROWS=""

ROW_IDS=()
ROW_ERES=()
row() { ROW_IDS+=("$1"); ROW_ERES+=("$2"); }
row M1 'himmel-bus|mcp__himmel-bus|mcp__plugin_himmel-bus|bus-deliver|BUS_STORE_GUARD|HIMMEL_BUS_'
row M2 'peerSend|peerInbox|peerLedger|drainPeerInbox|followPeerInbox|framePeerLine|appendChained|readPast|withChainLock|sendToSession|readContext|appendContext|bus\.ts send'
row M3 'consoleInboxPath|inbox-follow\.sh'
row M5a 'relay-bind|relay-launch|relay_instances|t3-relay|t3 set|\.t3_thread([^_A-Za-z]|$)|t3_thread["'"'"']|t3_tombstones'
row M5b 'HIMMEL_CONSOLE_RELAY|guard-relay-writes|chief-relay'
row M6 'cp-events|native-waiter'
row M8 'sendText|bus-idle-waker'
row M11 'inbox-send\.sh|claudex-inbox|inbox-audit\.sh|notify-chief-on-prompt'
row M12 'SENDMESSAGE to=|gd_sendmessage_line'

excluded() {
    case "$1" in
        CHANGELOG*|*/CHANGELOG*) return 0 ;;
        docs/decisions/*|docs/release/*-notes.md|docs/migration/renamed-identifiers.md) return 0 ;;
        fixture/*|fixtures/*|testdata/*|*/fixture/*|*/fixtures/*|*/testdata/*|*-fixtures/*) return 0 ;;
        scripts/eval/*/results/*|scripts/eval/*/tasks/*|scripts/eval/prose-ablation/marks/*) return 0 ;;
        scripts/evidence/drivers/*) return 0 ;;
        *.patch|*.jsonl|*.golden) return 0 ;;
        scripts/ci/suite-durations.tsv|scripts/lint/*baseline*) return 0 ;;
        scripts/t3/test-message-channels.sh) return 0 ;;
    esac
    return 1
}

hits() {
    local id="$1" i line path rest
    for i in "${!ROW_IDS[@]}"; do
        [ "${ROW_IDS[$i]}" = "$id" ] || continue
        while IFS= read -r line; do
            path="${line%%:*}"
            rest="${line#*:}"
            excluded "$path" || printf '%s:%s\n' "$path" "${rest%%:*}"
        done < <(git grep -nIE -e "${ROW_ERES[$i]}" 2>/dev/null)
        return 0
    done
    echo "unknown row: $id" >&2
    return 2
}

git rev-parse --show-toplevel >/dev/null 2>&1 || { echo "not in a git checkout" >&2; exit 2; }
cd "$(git rev-parse --show-toplevel)" || exit 2

case "${1:-}" in
    --count)
        for id in "${ROW_IDS[@]}"; do
            printf '%s %s\n' "$id" "$(hits "$id" | cut -d: -f1 | sort -u | grep -c .)"
        done
        ;;
    --list)
        shift
        want="${*//,/ }"
        [ -n "$want" ] || want="${ROW_IDS[*]}"
        for id in $want; do hits "$id" || exit 2; done | cut -d: -f1 | sort -u
        ;;
    "")
        n=0
        for id in $ACTIVE_ROWS; do
            while IFS= read -r h; do
                [ -n "$h" ] || continue
                echo "HIT $id $h"
                n=$((n + 1))
            done < <(hits "$id")
        done
        echo "message-channels: ${ACTIVE_ROWS:-no} active rows, $n hits"
        [ "$n" -eq 0 ]
        ;;
    *)
        echo "usage: test-message-channels.sh [--count | --list [rows]]" >&2
        exit 2
        ;;
esac
