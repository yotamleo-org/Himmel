#!/usr/bin/env bash
# evidence: two ready steps reach a fake receiver in one digest, a weekly copy adds no ask, and the notice closes with its source row (https://github.com/yotamleo-org/Himmel).
# verify: fix
# tools: bun
# mutate: scripts/telegram/operator-digest.ts::lines.push(`${i + 1}. ${line}`);
# not-shown: a real chat, the live feed timer or a real T3 chief (https://core.telegram.org/bots/api#sendmessage)
set -u
export HIMMEL_SECRETS_KEYRING=off
ROOT="${EVIDENCE_REPO:-.}"
cd "$ROOT" || { echo "setup: no checkout"; exit 2; }
ROOT="$PWD"
KIT="$ROOT/scripts/handover/chief-kit"
for tool in jq python3 node bun; do command -v "$tool" >/dev/null || { echo "setup: no $tool"; exit 2; }; done
[ -f "$KIT/owed-events.py" ] || { echo "setup: no owed-events.py"; exit 2; }

W="$(mktemp -d -t ev13212.XXXXXX)" || { echo "setup: no scratch"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bucket" "$W/home"
export HOME="$W/home" HIMMEL_TMP_ROOT="$W" HIMMEL_STATE_DB_DIR="$W/db"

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

export CP_STATE_DIR="$W" BRIDGE_ROOT="$W/bridge" TELEGRAM_ACCESS_PATH="$W/access.json" HIMMEL_CONFIG_DIR="$W/home" HIMMEL_JIRA_MIRROR="$W/home"
printf '{"allowFrom":["555"]}\n' >"$TELEGRAM_ACCESS_PATH"
printf '{"v":1,"chiefs":{"chief":{"state":"active","threadId":"11111111-1111-4111-8111-111111111111"}}}\n' >"$W/chief-target.json"
for n in 3 4; do
    step "ACME-$n" 'Choose a day' '{"actor":"operator","action":"next-step","next_action":"Choose a day","capability":"own-account","due":"2026-11-16"}' >/dev/null || exit 2
done
events "$NOW"
printf 'cat >/dev/null\n' >"$W/observe.sh"
printf 'process.exit(0);\n' >"$W/noop.js"
export STATE_FEED_WORK_DIR="$W/bucket/specs/status/" STATE_FEED_GH_READ=/bin/true STATE_FEED_OBSERVE="$W/observe.sh"
export STATE_FEED_LINE_PASS="/dev/null"
export STATE_FEED_HOLD_RELEASE="/dev/null"
export CADENCE_ALERT_SEND_CMD="/bin/true"
export STATE_FEED_IMPORT_WORK="$W/noop.js" STATE_FEED_RESET_ALERT="$W/noop.js"
unset STATE_FEED_DIGEST
want='[555,"Needs you\n1. Choose a day\n2. Choose a day"]'
for pass in 1 2 3; do
    bash scripts/state/state-feed-cadence.sh run --repo "$ROOT" || { echo "setup: feed failed"; exit 2; }
    seen=$(bun -e 'import { flushOutboxes } from "./scripts/telegram/poller.ts";
      await flushOutboxes(process.env.BRIDGE_ROOT, async (chat, text) => {
        console.log(JSON.stringify([chat, text])); return 7;
      });') || exit 2
    echo "fake receiver after feed pass $pass: ${seen:-no message}"
    if [ "$seen" != "$want" ]; then
        echo "EVIDENCE-CLAIM fails: expected one two-step digest on the first feed pass and silence on repeats"
        exit 1
    fi
    want=""
done

if [ "$bad" = 0 ]; then
    echo "EVIDENCE-CLAIM holds"
else
    echo "EVIDENCE-CLAIM fails: an operator ask is repeated, unclear, lost, or outlives its source"
    exit 1
fi
