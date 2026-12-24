#!/usr/bin/env bash
# evidence: an operator-owed ask is raised once across weeks in plain words, keeps its question mark, stays raised while another weekly copy is closed, and closes with its source row (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/handover/chief-kit/owe.sh::[ -z "$notices" ] || row=
# not-shown: delivery of the ask to the operator, which this change does not add (https://core.telegram.org/bots/api#sendmessage)
set -u
ROOT="${EVIDENCE_REPO:-.}"
cd "$ROOT" || { echo "setup: no checkout"; exit 2; }
ROOT="$PWD"
KIT="$ROOT/scripts/handover/chief-kit"
for tool in jq python3; do command -v "$tool" >/dev/null || { echo "setup: no $tool"; exit 2; }; done
[ -f "$KIT/owed-events.py" ] || { echo "setup: no owed-events.py"; exit 2; }

W="$(mktemp -d -t ev13212.XXXXXX)" || { echo "setup: no scratch"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bucket" "$W/home"
export HOME="$W/home"

NOW=1794873600
owe() { bash "$KIT/owe.sh" "$@" --bucket "$W/bucket"; }
events() { echo '[]' | python3 -I "$KIT/owed-events.py" --bucket "$W/bucket" --now "$1" >/dev/null || { echo "setup: owed-events failed"; exit 2; }; }
asks() { owe list --all --json | jq "[.[] | select(.event == \"operator-digest\" and .source_id == \"$1\" $2)] | length"; }
ask() { owe list --all --json | jq -r "[.[] | select(.event == \"operator-digest\" and .source_id == \"$1\")][0].$2"; }
step() { owe add --chief chief --kind step --key "$1" --text "$2" --metadata "$3"; }
bad=0
check() {
    echo "$1: $3"
    [ "$2" = "$3" ] || { echo "  want: $2"; bad=1; }
}

mac="$(step ACME-1 'can you run it on the Mac station?' '{"actor":"proof","action":"next-step","source_pr":9}')" || { echo "setup: no ledger row"; exit 2; }
events "$NOW"
events "$((NOW + 8 * 86400))"
check "asks of one source row after two ISO weeks" 1 "$(asks "$mac" '')"
check "ask" "Needs you: ACME-1 waits on a Mac: can you run it on the Mac station?" "$(ask "$mac" text)"

due="$(step ACME-2 'approve the cut' '{"actor":"operator","action":"next-step","due":"2026-11-16"}')" || { echo "setup: no ledger row"; exit 2; }
copy() {
    owe add --chief chief --kind ruling --text 'a weekly copy' --identity "$(printf '%064d' "$1")" \
        --metadata "{\"actor\":\"operator\",\"action\":\"notify\",\"event\":\"operator-digest\",\"source_id\":\"$due\"}"
}
first="$(copy 1)" || { echo "setup: no copy"; exit 2; }
copy 2 >/dev/null || { echo "setup: no second copy"; exit 2; }
owe close --id "$first" --key duplicate
events "$NOW"
check "asks still open after one copy was closed" 1 "$(asks "$due" 'and (.closed | not)')"
owe close --id "$due" --key ACME-2
check "open asks after the source row is closed" 0 "$(asks "$due" 'and (.closed | not)')"

if [ "$bad" = 0 ]; then
    echo "EVIDENCE-CLAIM holds"
else
    echo "EVIDENCE-CLAIM fails: an operator ask is repeated, unclear, lost, or outlives its source"
    exit 1
fi
