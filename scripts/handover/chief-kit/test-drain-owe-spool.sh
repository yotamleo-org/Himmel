#!/usr/bin/env bash
# Promise: drain-owe-spool.sh moves a project's owe-spool.jsonl rows into the bucket's owed.jsonl with no chief tick running, adds nothing on a re-run, and leaves other projects' rows alone (an undrained spool hides owed rows from the chief and the Shift page).
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../../.." && pwd)"
DRAIN="$REPO_ROOT/scripts/handover/drain-owe-spool.sh"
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
        python3 -I "$HERE/owed-events.py" spool --spool "$SPOOL" --key "$1" --pr "$2" --repo owner/repo
}
drain() { bash "$DRAIN" --bucket "$BUCKET" --chief chief-a --spool "$SPOOL" --project ACME --handover-root "$ROOT"; }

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

out="$(bash "$HERE/drain-owe-spool.sh" --bucket "$BUCKET" --chief chief-a --spool "$W/empty-spool" --project ACME --handover-root "$ROOT")"; rc=$?
check "9 old chief-kit/drain-owe-spool.sh works through the forwarder" "$rc:$out" '0:{"spool_bad": []}'
mkdir -p "$W/fwd/chief-kit"
cp "$HERE/drain-owe-spool.sh" "$W/fwd/chief-kit/drain-owe-spool.sh"
cat > "$W/fwd/drain-owe-spool.sh" <<'EOF'
printf 'here=%s|forwarded:%s' "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" "$#"; printf '|%s' "$@"; exit 7
EOF
fwd_real="$(cd -P "$W/fwd" && pwd -P)"
fwd_out="$(bash "$W/fwd/chief-kit/drain-owe-spool.sh" a 'b c' 2>&1)"; fwd_rc=$?
check "9 chief-kit/drain-owe-spool.sh forwards arguments and exit to ../drain-owe-spool.sh" "$fwd_rc:$fwd_out" "7:here=$fwd_real|forwarded:2|a|b c"
ln -s "$W/fwd/chief-kit" "$W/kit-link"
fwd_out="$(bash "$W/kit-link/drain-owe-spool.sh" a 'b c' 2>&1)"; fwd_rc=$?
check "9 chief-kit/drain-owe-spool.sh resolves ../drain-owe-spool.sh physically through a symlinked chief-kit" "$fwd_rc:$fwd_out" "7:here=$fwd_real|forwarded:2|a|b c"

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
