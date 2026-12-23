#!/usr/bin/env bash
# test-parked-on-prompt.sh — Hermetic tests for parked-on-prompt.sh, which
# reads the trust shadow ledger and names a worker whose newest ledger row is an
# unanswered permission prompt. The ledger is a fixture under a temp dir
# (--ledger); the real ~/.claude/himmel/trust ledger is never read.
#
# PLATFORM GUARD: the chief kit is Linux-only
# (GNU date -d); this Bash 3.2 suite exercises that platform-specific script.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="$HERE/parked-on-prompt.sh"
W="$(mktemp -d "${TMPDIR:-/tmp}/parked-on-prompt-test.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
fails=0

pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
eq() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi
}

S1=11111111-1111-4111-8111-111111111111
S2=22222222-2222-4222-8222-222222222222
ago() { date -u -d "-$1 minutes" +%Y-%m-%dT%H:%M:%S.000Z; }  # gnu-ok: Linux-only kit
row() {
    if [ -n "${4:-}" ]; then
        printf '{"ts":"%s","kind":"%s","session_id":"%s","notification_type":"%s"}\n' "$(ago "$1")" "$3" "$2" "$4"
    else
        printf '{"ts":"%s","kind":"%s","session_id":"%s"}\n' "$(ago "$1")" "$3" "$2"
    fi
}
doc() {
    printf -- '---\nresume_cwd: /x\nsession_ids: %s\n---\n\n# worker\n' "$2" > "$W/$1.md"
    printf '%s\n' "$W/$1.md"
}
run() { bash "$SUT" --ledger "$W/ledger.jsonl" "$@" 2>/dev/null; }

D1="$(doc legA "$S1")"

{ row 30 "$S1" request; row 12 "$S1" permission_request; } > "$W/ledger.jsonl"
eq 'unanswered permission_request older than the floor is parked' 'parked=legA:12m' "$(run --min 5 "$D1")"

{ row 12 "$S1" permission_request; row 11 "$S1" outcome; } > "$W/ledger.jsonl"
eq 'a later outcome row clears it' 'parked=none' "$(run --min 5 "$D1")"

{ row 1 "$S1" permission_request; } > "$W/ledger.jsonl"
eq 'younger than the floor is not parked' 'parked=none' "$(run --min 5 "$D1")"

{ row 9 "$S1" notification permission_prompt; } > "$W/ledger.jsonl"
eq 'a permission_prompt notification is parked' 'parked=legA:9m' "$(run --min 5 "$D1")"
{ row 9 "$S1" notification idle_prompt; } > "$W/ledger.jsonl"
eq 'an idle_prompt notification is not parked' 'parked=none' "$(run --min 5 "$D1")"

{ row 12 "$S1" permission_request; row 2 "$S2" outcome; } > "$W/ledger.jsonl"
eq 'rows of another session do not clear it' 'parked=legA:12m' "$(run --min 5 "$D1")"

D2="$(doc legB "$S2")"
eq 'only the parked worker is named' 'parked=legA:12m' "$(run --min 5 "$D1" "$D2")"

rm -f "$W/ledger.jsonl"
eq 'no ledger is parked=none' 'parked=none' "$(run --min 5 "$D1")"
printf '# no frontmatter\n' > "$W/bare.md"
{ row 12 "$S1" permission_request; } > "$W/ledger.jsonl"
eq 'a doc without session_ids is skipped' 'parked=none' "$(run --min 5 "$W/bare.md")"

eq 'TICK_PARKED_MIN sets the floor' 'parked=none' "$(TICK_PARKED_MIN=20 run "$D1")"

out="$(timeout 5 bash "$SUT" --ledger "$W/ledger.jsonl" "$D1" --min 2>/dev/null)"; rc=$?
eq 'a trailing --min terminates' '0:parked=legA:12m' "$rc:$out"
out="$(timeout 5 bash "$SUT" "$D1" --ledger 2>/dev/null)"; rc=$?
eq 'a trailing --ledger terminates' '0:parked=none' "$rc:$out"

D3="$(doc legC "$S1,$S2")"
{ row 900 "$S1" permission_request; row 3 "$S2" outcome; } > "$W/ledger.jsonl"
eq 'an old parked session does not park the relaunched worker' 'parked=none' "$(run --min 5 "$D3")"
{ row 900 "$S1" permission_request; row 8 "$S2" permission_request; } > "$W/ledger.jsonl"
eq 'the newest session parked is named with its own age' 'parked=legC:8m' "$(run --min 5 "$D3")"
{ row 900 "$S1" permission_request; } > "$W/ledger.jsonl"
eq 'a newest id without rows falls back to the previous id' 'parked=legC:900m' "$(run --min 5 "$D3")"

REPO="$(cd "$HERE/../../.." && pwd)"
printf '%s\n' "import { append } from '$REPO/scripts/trust/shadow-ledger.mjs'; const [ts, sid, kind, nt] = process.argv.slice(2); append({ ts, kind, session_id: sid, ...(nt ? { notification_type: nt } : {}) });" > "$W/app.mjs"
iso() { date -u -d "-$1 minutes" +%Y-%m-%dT%H:%M:%S.000Z; }  # gnu-ok: Linux-only kit
newrow() { HIMMEL_TRUST_LEDGER_DIR="$T" node "$W/app.mjs" "$(iso "$1")" "$2" "$3" "${4:-}"; }
plain() { printf '{"ts":"%s","kind":"%s","session_id":"%s"}\n' "$(iso "$2")" "$3" "$1"; }
runt() { HIMMEL_TRUST_LEDGER_DIR="$T" bash "$SUT" "$@" 2>/dev/null; }
fresh() { T="$W/trust.$1"; rm -rf "$T"; mkdir -p "$T"; }

fresh a
newrow 30 "$S1" request; newrow 12 "$S1" permission_request
eq 'new layout: unanswered permission_request is parked' 'parked=legA:12m' "$(runt --min 5 "$D1")"
fresh b
newrow 12 "$S1" permission_request; newrow 11 "$S1" outcome
eq 'new layout: a later outcome row clears it' 'parked=none' "$(runt --min 5 "$D1")"
fresh c
newrow 9 "$S1" notification permission_prompt
eq 'new layout: a permission_prompt notification is parked' 'parked=legA:9m' "$(runt --min 5 "$D1")"
fresh d
newrow 12 "$S1" permission_request; newrow 2 "$S2" outcome
eq 'new layout: rows of another session do not clear it' 'parked=legA:12m' "$(runt --min 5 "$D1")"
eq 'new layout: no trust folder is parked=none' 'parked=none' "$(HIMMEL_TRUST_LEDGER_DIR="$W/none" bash "$SUT" "$D1")"

day_dir() { printf '%s/days/%s\n' "$T" "$(date -u -d "-$1 minutes" +%Y-%m-%d)"; }  # gnu-ok: Linux-only kit
fresh e
newrow 12 "$S1" permission_request
mkdir -p "$(day_dir 11)"; plain "$S1" 11 outcome > "$(day_dir 11)/s-$S1.4242-deadbeef.jsonl"
eq 'the newest row wins: an overflow file clears it' 'parked=none' "$(runt --min 5 "$D1")"
fresh f
newrow 12 "$S1" permission_request
plain "$S1" 11 outcome > "$T/ledger.jsonl"
eq 'the newest row wins: ledger.jsonl clears it' 'parked=none' "$(runt --min 5 "$D1")"
fresh g
newrow 12 "$S1" permission_request
mkdir -p "$T/legacy"; plain "$S1" 11 outcome > "$T/legacy/2020-01-01.jsonl"
eq 'the newest row wins: a legacy file clears it' 'parked=none' "$(runt --min 5 "$D1")"
fresh h
newrow 12 "$S1" permission_request
mkdir -p "$T/days/2999-01-01"; printf '{"ts":"2999-01-01T00:00:00.000Z","kind":"outcome","session_id":"%s"}\n' "$S1" > "$T/days/2999-01-01/s-$S1.jsonl"
eq 'the newest row wins: the next day file clears it' 'parked=none' "$(runt --min 5 "$D1")"

fresh i
mkdir -p "$T/legacy"; plain "$S1" 12 permission_request > "$T/legacy/2020-01-02.jsonl"
eq 'a prompt only in the newest legacy file is named' 'parked=legA:12m' "$(runt --min 5 "$D1")"
fresh j
mkdir -p "$T/legacy"; plain "$S1" 12 permission_request > "$T/legacy/2020-01-01.jsonl"; plain "$S2" 1 outcome > "$T/legacy/2020-01-02.jsonl"
eq 'a prompt only in the second newest legacy file is named' 'parked=legA:12m' "$(runt --min 5 "$D1")"

fresh k
newrow 12 "$S1" permission_request
plain "$S1" 40 request > "$T/ledger.jsonl"
rows_last="$(HIMMEL_TRUST_LEDGER_DIR="$T" node "$REPO/scripts/trust/shadow-ledger.mjs" rows --session "$S1" 2>/dev/null | tail -n 1)"
case "$rows_last" in *'"kind":"permission_request"'*) pass 'the reader and rows agree on the newest row' ;; *) fail "the reader and rows disagree: $rows_last" ;; esac
eq 'the reader names the same row' 'parked=legA:12m' "$(runt --min 5 "$D1")"

[ "$fails" -eq 0 ] || { printf '%s failure(s)\n' "$fails"; exit 1; }
printf 'all passed\n'
