#!/usr/bin/env bash
# Promise: drain-owe-spool.sh moves a project's owe-spool.jsonl rows into the bucket's owed.jsonl with no chief tick running, adds nothing on a re-run, and leaves other projects' rows alone (an undrained spool hides owed rows from the chief and the Shift page).
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../../.." && pwd)"
DRAIN="$REPO_ROOT/scripts/handover/drain-owe-spool.sh"
OLD_DRAIN="$HERE/drain-owe-spool.sh"
OWED="$HERE/owed-events.py"
W="$(mktemp -d "${TMPDIR:?}/drain-spool.XXXXXX")" || { echo "FAIL: mktemp" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"; mkdir -p "$HOME"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2] != [$3]"; fails=$((fails + 1)); fi; }

ROOT="$W/root"; BUCKET="$ROOT/bucket-a"; SPOOL="$W/state/owe-spool.jsonl"
mkdir -p "$BUCKET"
owed_count() { bash "$HERE/owe.sh" list --all --json --bucket "$BUCKET" | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)))'; }
spool_put() {
    printf 'proof\t2026-11-16\tthe live proof\tthe live proof: owed -> proof by 2026-11-16\n' |
        python3 -I "$OWED" spool --spool "$SPOOL" --key "$1" --pr "$2" --repo owner/repo
}
drain() { bash "$DRAIN" --bucket "$BUCKET" --chief chief-a --spool "$SPOOL" --project ACME --handover-root "$ROOT"; }

fwd_d="$W/fwd/scripts/handover"; mkdir -p "$fwd_d/chief-kit"
cp "$OLD_DRAIN" "$fwd_d/chief-kit/drain-owe-spool.sh"
printf '%s\n' '#!/usr/bin/env bash' 'printf "forwarded:%s" "$#"; printf "|%s" "$@"; exit 7' > "$fwd_d/drain-owe-spool.sh"
out="$(bash "$fwd_d/chief-kit/drain-owe-spool.sh" --bucket 'b dir' --chief c 2>&1)"; rc=$?
check "0 old path forwards args and exit to ../drain-owe-spool.sh (rc)" "$rc" 7
check "0 old path forwards args and exit to ../drain-owe-spool.sh (out)" "$out" 'forwarded:4|--bucket|b dir|--chief|c'

out="$(drain)"; check "1 no spool is an empty drain" "$out" '{"spool_bad": []}'
check "1 no spool adds nothing" "$(owed_count)" 0

probe="$W/probe"; mkdir -p "$probe"
if ! printf '{"actor":"proof"}' | bash "$HERE/owe.sh" add --chief c --kind step --key ACME-1 --text x --metadata-stdin --bucket "$probe" >/dev/null 2>&1; then
    echo "SKIP - 2-3 this host's owe.sh add --metadata-stdin reads an empty stdin (macOS); run on Linux"
    [ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
    echo "all passed (2-3 skipped)"; exit 0
fi
spool_put ACME-100 7 || check "2 spool put" fail ok
spool_put OTHER-5 8 || check "2 spool put other" fail ok
out="$(drain)"; rc=$?
check "2 drain rc" "$rc" 0
check "2 drain reports no bad rows" "$out" '{"spool_bad": []}'
check "2 only this project's row reaches owed.jsonl" "$(owed_count)" 1
check "2 the row names the key" "$(bash "$HERE/owe.sh" list --all --json --bucket "$BUCKET" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)[0]["key"])')" ACME-100

drain >/dev/null
check "3 a re-run adds nothing" "$(owed_count)" 1

bash "$DRAIN" >/dev/null 2>&1; check "4 no bucket is usage" "$?" 2

printf 'not json\n' > "$W/bad-spool"
out="$(bash "$DRAIN" --bucket "$BUCKET" --chief chief-a --spool "$W/bad-spool" --project ACME --handover-root "$ROOT")"; rc=$?
check "5 an unparseable spool row exits 1" "$rc" 1
check "5 the bad line is still reported" "$out" '{"spool_bad": [1]}'

mkdir -p "$W/dir-spool/x"
out="$(bash "$DRAIN" --bucket "$BUCKET" --chief chief-a --spool "$W/dir-spool" --project ACME --handover-root "$ROOT")"; rc=$?
check "6 an unopenable spool exits 4" "$rc" 4
check "6 it reports file" "$out" '{"spool_bad": ["file"]}'

out="$(bash "$DRAIN" --bucket "$BUCKET" --chief chief-a --spool "$SPOOL" --project ACME --handover-root "$W/no-such-root" 2>"$W/err")"; rc=$?
check "7 an unresolved handover root fails closed" "$rc" 2
check "7 it prints no success json" "$out" ""
check "7 it says why" "$(grep -c 'no handover root' "$W/err")" 1

mkdir -p "$W/elsewhere"
out="$(bash "$DRAIN" --bucket "$W/elsewhere" --chief chief-a --spool "$SPOOL" --project ACME --handover-root "$ROOT" 2>"$W/err")"; rc=$?
check "8 a bucket outside the root fails closed" "$rc" 2
check "8 it prints no success json" "$out" ""
check "8 it says why" "$(grep -c 'outside the handover root' "$W/err")" 1

DEF_BUCKET="$ROOT/bucket-default"; mkdir -p "$DEF_BUCKET" "$W/defstate"
printf 'proof\t2026-11-16\tthe live proof\tthe live proof: owed -> proof by 2026-11-16\n' |
    python3 -I "$OWED" spool --spool "$W/defstate/owe-spool.jsonl" --key ACME-101 --pr 9 --repo owner/repo || check "9 spool put" fail ok
out="$(TICKET_STATUS_STATE_DIR="$W/defstate" JIRA_PROJECT_KEY=ACME HANDOVER_DIR="$ROOT" bash "$DRAIN" --bucket "$DEF_BUCKET")"; rc=$?
check "9 moved script resolves default spool/project/root via ../lib (rc)" "$rc" 0
check "9 moved script resolves default spool/project/root via ../lib (out)" "$out" '{"spool_bad": []}'
check "9 default-resolved row reaches owed.jsonl" "$(bash "$HERE/owe.sh" list --all --json --bucket "$DEF_BUCKET" | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)))')" 1

OLD_BUCKET="$ROOT/bucket-old"; mkdir -p "$OLD_BUCKET"
printf 'proof\t2026-11-16\tthe live proof\tthe live proof: owed -> proof by 2026-11-16\n' |
    python3 -I "$HERE/owed-events.py" spool --spool "$W/old-spool.jsonl" --key ACME-102 --pr 10 --repo owner/repo || check "10 spool put" fail ok
out="$(bash "$OLD_DRAIN" --bucket "$OLD_BUCKET" --chief chief-old --spool "$W/old-spool.jsonl" --project ACME --handover-root "$ROOT")"; rc=$?
check "10 live drain through old chief-kit path (rc)" "$rc" 0
check "10 live drain through old chief-kit path (out)" "$out" '{"spool_bad": []}'
check "10 old chief-kit path delivers row to owed.jsonl" "$(bash "$HERE/owe.sh" list --all --json --bucket "$OLD_BUCKET" | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)))')" 1

sib_d="$W/sib/scripts/handover"; mkdir -p "$sib_d/chief-kit"
cp "$DRAIN" "$sib_d/drain-owe-spool.sh"
printf 'import sys; print("sibling:" + "|".join(sys.argv[1:])); sys.exit(9)\n' > "$sib_d/owed-events.py"
printf 'import sys; print("old-kit"); sys.exit(8)\n' > "$sib_d/chief-kit/owed-events.py"
printf '{}\n' > "$W/sib-spool.jsonl"
out="$(bash "$sib_d/drain-owe-spool.sh" --bucket "$BUCKET" --chief chief-s --spool "$W/sib-spool.jsonl" --project ACME --handover-root "$ROOT" 2>&1)"; rc=$?
check "11 prefers sibling owed-events.py when moved (rc)" "$rc" 9
check "11 prefers sibling owed-events.py when moved (out)" "${out%%|*}" "sibling:drain"

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
