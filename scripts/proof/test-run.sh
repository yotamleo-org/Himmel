#!/usr/bin/env bash
# test-run.sh — scripts/proof/run.sh against a fixture primary checkout, a
# fixture bucket, a logging owe.sh in front of the real one, and a stub Jira CLI.
# Exit: 0 = all pass, 1 = a case failed.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REAL="$(cd "$HERE/../.." && pwd)"
FAILED=0
check() {
    if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (want '$2', got '$3')"; FAILED=$((FAILED + 1)); fi
}
[ -f "$HERE/run.sh" ] || { echo "FAIL scripts/proof/run.sh exists"; exit 1; }

# shellcheck source=../lib/git-clean.sh
. "$REAL/scripts/lib/git-clean.sh"
git_env_scrub

W="$(mktemp -d -t proof-run.XXXXXX)" || exit 1
W="$(cd "$W" && pwd -P)" || exit 1
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"
mkdir -p "$HOME"
unset HANDOVER_DIR USER_SLUG HIMMEL_BUCKET_DIR HIMMEL_PROOF_STATE_DIR
export PROOF_CHECK_TIMEOUT=2

P="$W/primary"
KIT="$P/scripts/handover/chief-kit"
CHECKS="$P/scripts/proof/checks"
BUCKET="$W/state/tester/primary"
mkdir -p "$P/scripts/lib" "$KIT" "$CHECKS" "$BUCKET" "$W/jira"
cp "$REAL"/scripts/lib/*.sh "$REAL"/scripts/lib/*.tsv "$P/scripts/lib/"
cp "$HERE/run.sh" "$P/scripts/proof/run.sh"
cp "$REAL/scripts/handover/chief-kit/owe.sh" "$KIT/owe-real.sh"
cp "$REAL/scripts/handover/chief-kit/proof_wake.py" "$KIT/proof_wake.py"
cat > "$KIT/owe.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$OWE_LOG"
if [ "$1" = "${OWE_REFUSE:-}" ]; then exit 5; fi
exec bash "$(dirname "$0")/owe-real.sh" "$@"
SH
cat > "$W/jira-stub" <<'SH'
#!/usr/bin/env bash
case "$1" in
    comments) cat "$JIRA_DIR/$2" 2>/dev/null; exit 0 ;;
    comment) printf '%s\n' "$3" >> "$JIRA_DIR/$2" ;;
    *) echo "unexpected $*" >> "$JIRA_DIR/unexpected" ;;
esac
SH
chmod +x "$W/jira-stub"
export OWE_LOG="$W/owe.log" JIRA_DIR="$W/jira" OWE_JIRA_CLI="$W/jira-stub" OWE_NOW_EPOCH=1796126400
: > "$OWE_LOG"

check_file() {
    local dir
    dir="$CHECKS/$(printf '%s' "${1%-*}" | tr '[:upper:]' '[:lower:]')"
    mkdir -p "$dir"
    printf '%s/%s.sh' "$dir" "${1##*-}"
}
put_check() {
    { echo '#!/usr/bin/env bash'; echo "# expires: $2"; echo "# needs: $3"; printf '%s\n' "$4"; } > "$(check_file "$1")"
}
put_check PRJ-1 2026-12-20 station 'echo marker-pass; env; exit 0'
put_check PRJ-2 2026-12-20 station 'echo marker-fail; exit 1'
put_check PRJ-3 2026-12-01 station 'echo marker-wait; exit 2'
put_check PRJ-4 2026-11-30 station 'echo marker-old; exit 2'
put_check PRJ-6 2026-12-20 vm 'echo ran > ~/vm-ran; exit 0'
put_check PRJ-7 2026-12-20 mac 'echo ran > ~/mac-ran; exit 0'
put_check PRJ-8 2026-12-20 station 'sleep 30; exit 0'
put_check PRJ-9 2026-12-20 station 'echo committed; exit 2'
put_check PRJ-17 2026-12-20 station 'for i in {1..17}; do echo row; sleep 0.3; done; exit 0'
put_check PRJ-11 2026-12-20 station 'echo ok; exit 0'
put_check PRJ-12 2026-12-20 station 'echo ok; exit 0'
put_check PRJ-13 2026-12-20 operator 'echo ran > ~/operator-ran; exit 0'
printf '#!/usr/bin/env bash\n# needs: station\nexit 0\n' > "$(check_file PRJ-14)"
put_check AB2-15 2026-12-20 station 'echo digit-project; exit 0'
put_check PRJ-16 2026-12-20 station 'echo flat; exit 0'
mv "$(check_file PRJ-16)" "$CHECKS/PRJ-16.sh"

git init -q "$P"
git -C "$P" add -A
git -C "$P" -c user.name=t -c user.email=t@t commit -q -m fixture
git -C "$P" update-ref refs/remotes/origin/main HEAD
put_check PRJ-9 2026-12-20 station 'echo ran > ~/edited-ran; exit 0'
put_check PRJ-10 2026-12-20 station 'echo ran > ~/untracked-ran; exit 0'

add_proof() { bash "$KIT/owe-real.sh" add --bucket "$BUCKET" --chief tester --kind proof --key "$1" --text "$1 live proof" \
    --metadata '{"due":"2026-12-14"}' >/dev/null; }
add_step() {
    bash "$KIT/owe-real.sh" add --bucket "$BUCKET" --chief tester --kind step --key "$1" --text "$1 step" \
        --metadata "{\"actor\":\"$2\",\"due\":\"2026-12-14\"}" >/dev/null
}
add_step PRJ-1 proof
add_proof PRJ-1
add_step PRJ-1 proof
add_step PRJ-1 chief
bash "$KIT/owe-real.sh" add --bucket "$BUCKET" --chief tester --kind proof --key PRJ-1 --text 'PRJ-1 validate' \
    --metadata '{"action":"validate-proof","validation":"pending","due":"2026-12-14"}' >/dev/null
add_proof PRJ-2
add_step PRJ-2 proof
for k in 3 4 5 6 7 8 9 10 13 14; do add_proof "PRJ-$k"; done
add_step PRJ-11 proof
add_step PRJ-11 proof
add_proof PRJ-12
add_proof PRJ-12
add_proof AB2-15
add_proof PRJ-16
add_proof PRJ-17

open_n() {
    bash "$KIT/owe-real.sh" list --bucket "$BUCKET" --json | jq --arg k "$1" '[.[] | select(.key == $k
        and ((.kind == "proof" and .action == null) or (.kind == "step" and .actor == "proof")))] | length'
}
chief_n() {
    bash "$KIT/owe-real.sh" list --bucket "$BUCKET" --json | jq --arg k "$1" \
        '[.[] | select(.key == $k and .chief == "proof-runner")] | length'
}
lines_n() { if [ -f "$JIRA_DIR/$1" ]; then grep -c "$2" "$JIRA_DIR/$1"; else echo 0; fi; }
run_proofs() { (cd "$W" && HIMMEL_BUCKET_DIR="$BUCKET" LEAKED_SETTING=leak bash "$P/scripts/proof/run.sh" > "$W/out" 2>&1); }

run_proofs
check "the run exits 0" 0 "$?"
check "PASS closes every proof row of the ticket" 0 "$(open_n PRJ-1)"
check "PASS posts one PROOF line per closed proof row" 3 "$(lines_n PRJ-1 '^PROOF ')"
check "the PROOF line names the kind-proof row, PASS and the kept output" 1 "$(lines_n PRJ-1 "^PROOF o2 PASS 2026-12-01 $HOME/.himmel/state/proof/runs/PRJ-1-o2-2026-12-01-[0-9a-f]*-PASS\.log$")"
check "PASS leaves the chief step and the validate-proof row" "o4 o5" "$(bash "$KIT/owe-real.sh" list --bucket "$BUCKET" --json | jq -r '[.[] | select(.key == "PRJ-1") | .id] | join(" ")')"
art="$(sed -n 's/^PROOF o2 PASS [^ ]* //p' "$JIRA_DIR/PRJ-1")"
check "the kept output holds what the check printed" 1 "$(grep -c '^marker-pass$' "$art")"
check "the check gets a scrubbed environment" 0 "$(grep -c LEAKED_SETTING "$art")"
check "the check is told the bucket" 1 "$(grep -cx "PROOF_BUCKET=$BUCKET" "$art")"
check "the kept output is private" 1 "$(find "$art" -perm 600 | grep -c .)"
check "no check output reaches the runner's own output" 0 "$(grep -c marker- "$W/out")"
check "PASS with step rows alone posts one PROOF line per row" 2 "$(lines_n PRJ-11 '^PROOF ')"
check "... and closes them all" 0 "$(open_n PRJ-11)"
check "PASS with two kind-proof rows closes both" 0 "$(open_n PRJ-12)"
check "... each on its own PROOF line, which owe.sh requires" 2 "$(lines_n PRJ-12 '^PROOF o[0-9]* PASS ')"

check "FAIL closes no row" 2 "$(open_n PRJ-2)"
check "FAIL posts one FAIL line" 1 "$(lines_n PRJ-2 '^PROOF o6 FAIL 2026-12-01 ')"
check "FAIL puts one line on the chief's list" 1 "$(chief_n PRJ-2)"
check "that line is already due, so the chief wakes" "chief 2026-11-30" "$(bash "$KIT/owe-real.sh" list --bucket "$BUCKET" --json | jq -r '.[] | select(.key == "PRJ-2" and .chief == "proof-runner") | "\(.actor) \(.due)"')"

check "not yet closes no row" 1 "$(open_n PRJ-3)"
check "not yet posts nothing" 0 "$(lines_n PRJ-3 .)"
check "not yet on its expires day adds no line" 0 "$(chief_n PRJ-3)"
check "a past expires closes no row" 1 "$(open_n PRJ-4)"
check "a past expires posts nothing on the ticket" 0 "$(lines_n PRJ-4 .)"
check "a past expires puts one line on the chief's list" 1 "$(chief_n PRJ-4)"

check "no check file leaves the row open" 1 "$(open_n PRJ-5)"
check "no check file is never named to owe.sh" 0 "$(grep -c 'PRJ-5' "$OWE_LOG")"
for k in 6 7 13; do
    check "a needs the station cannot meet leaves PRJ-$k open" 1 "$(open_n "PRJ-$k")"
    check "... with no line on the chief's list" 0 "$(chief_n "PRJ-$k")"
done
check "a vm, mac or operator check is never attempted" 0 "$(compgen -G "$HOME/*-ran" | grep -c .)"
check "a check past its timeout closes nothing" 1 "$(open_n PRJ-8)"
check "... and posts nothing" 0 "$(lines_n PRJ-8 .)"
check "... and its output says what was seen" 1 "$(grep -c '^\[LOOK\] PRJ-8 .*no sign of progress, stopping it' "$HOME/.himmel/state/proof/runs/PRJ-8-latest.log")"
check "a check past its timeout that still prints is not cut off" 0 "$(open_n PRJ-17)"
check "an edited check is not run: the committed one is" 1 "$(open_n PRJ-9)"
check "an untracked check is not run" 1 "$(open_n PRJ-10)"
check "a check with no expires line is not run" 1 "$(open_n PRJ-14)"
check "a project with a digit finds its check under the lower-case project" 0 "$(open_n AB2-15)"
check "a check left at the old flat path is not run" 1 "$(open_n PRJ-16)"

before="$(cksum < "$BUCKET/owed.jsonl")"
run_proofs
check "a second run exits 0" 0 "$?"
check "a second run leaves the ledger as it was" "$before" "$(cksum < "$BUCKET/owed.jsonl")"
check "a second FAIL posts no second line" 1 "$(lines_n PRJ-2 '^PROOF ')"
check "the committed copy of an edited check is the one that ran" committed "$(cat "$HOME/.himmel/state/proof/runs/PRJ-9-latest.log")"

add_proof PRJ-12
LATEST="$HOME/.himmel/state/proof/runs/PRJ-12-latest.log"
rm -f "$LATEST"
mkdir "$LATEST"
run_proofs
check "output that cannot be kept makes the run exit 1" 1 "$?"
check "... closes nothing" 1 "$(open_n PRJ-12)"
check "... and is never a FAIL" 0 "$(lines_n PRJ-12 ' FAIL ')"
rmdir "$LATEST"
run_proofs
check "a later PASS on the same day keeps its own output file" 2 "$(sed -n 's/^PROOF .* //p' "$JIRA_DIR/PRJ-12" | sort -u | while read -r f; do cat "$f"; done | grep -c '^ok$')"

OWE_NOW_EPOCH=$((OWE_NOW_EPOCH + 86400))
run_proofs
check "a FAIL on the next day posts and wakes nothing more" "1 1" "$(lines_n PRJ-2 '^PROOF ') $(chief_n PRJ-2)"
check "a check that expired since then puts its line on the chief's list" 1 "$(chief_n PRJ-3)"
check "an older expired check keeps its one line" 1 "$(chief_n PRJ-4)"

add_step PRJ-11 proof
add_step PRJ-11 proof
OWE_REFUSE=close run_proofs
check "a refused close makes the run exit 1" 1 "$?"
check "... and leaves the rows open" 2 "$(open_n PRJ-11)"
HIMMEL_BUCKET_DIR="$W/none" bash "$P/scripts/proof/run.sh" >/dev/null 2>&1
check "a station with no bucket exits 0" 0 "$?"
mkdir -p "$W/empty"
: > "$W/empty/owed.jsonl"
out="$(HIMMEL_BUCKET_DIR="$W/empty" bash "$P/scripts/proof/run.sh" 2>&1)"
check "a ledger with no proof obligation exits 0 and says nothing" "0 " "$? $out"
HANDOVER_DIR="$W/state" USER_SLUG=tester bash "$P/scripts/proof/run.sh" >/dev/null 2>&1
check "the bucket is found from the handover root and the user slug" 0 "$(open_n PRJ-11)"

add_proof PRJ-11
git -C "$P" -c user.name=t -c user.email=t@t commit -q --allow-empty -m unmerged
run_proofs
check "a checkout ahead of main runs no check" 1 "$(open_n PRJ-11)"
git -C "$P" update-ref refs/remotes/origin/main HEAD
run_proofs
check "... and runs it once merged" 0 "$(open_n PRJ-11)"
check "the Jira CLI is only asked to read and comment" no "$([ -e "$JIRA_DIR/unexpected" ] && echo yes || echo no)"

echo
if [ "$FAILED" -eq 0 ]; then echo "test-run: all passed"; exit 0; fi
echo "test-run: $FAILED failed"
exit 1
