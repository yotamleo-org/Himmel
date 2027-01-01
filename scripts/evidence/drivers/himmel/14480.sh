#!/usr/bin/env bash
# evidence: A recording names the files a test read, and the replay chooses that test for a change to one of them and names the test that has no record.
# not-shown: the nightly workflow and its sixteen shards; the pull request's own test-record run proves them
# not-shown: reads through git, folder listings, new and removed files and killed processes; test-record-reads.sh proves them
# verify: feature
# mutate: scripts/ci/replay-record.py::"# no usable record: %s
set -u

REC="$PWD/scripts/ci/record-reads.py"
REPLAY="$PWD/scripts/ci/replay-record.py"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
if [ ! -f "$REC" ]; then
    echo "1. record what a test reads"
    fail "there is no recorder, so no record of what a test reads"
fi

w="$(mktemp -d "${TMPDIR:?}/ev.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export GIT_CONFIG_GLOBAL="/dev/null"
g() { git -C "$w/r" -c user.name=t -c user.email=t -c core.hooksPath=/dev/null "$@"; }

mkdir -p "$w/r/scripts" || fail "no scratch repository"
echo 'helper=1' > "$w/r/scripts/helper.sh"
echo 'x' > "$w/r/scripts/other.txt"
printf '. scripts/helper.sh\n' > "$w/r/scripts/test-plant.sh"
printf 'true\n' > "$w/r/scripts/test-idle.sh"
{ g init -q && g add -A && g commit -qm base; } || fail "no scratch repository"
: > "$w/fixed"

echo "1. record a test that loads one helper"
( cd "$w/r" && python3 -I "$REC" --root "$w/r" --out "$w/records-1.jsonl" -- bash -c 'bash scripts/test-plant.sh' ) || fail "the recorded run failed"
echo 'ran 0 scripts/test-plant.sh' > "$w/manifest-1.txt"
grep -q '"opened": \[[^]]*"scripts/helper.sh"' "$w/records-1.jsonl" || fail "the helper is not in the record"
echo "   the record holds scripts/helper.sh"

replay() {
    g add -A && g commit -qm "$1" || return 1
    printf 'HEAD\tscripts/test-plant.sh\n' > "$w/reds"
    python3 -I "$REPLAY" --records "$w" --repo "$w/r" --fixed "$w/fixed" --no-today --reds "$w/reds" > "$w/replay"
}

echo "2. change a file the test never read"
echo 'y' >> "$w/r/scripts/other.txt"
replay other || fail "the replay failed"
grep -q 'scripts/test-plant.sh	MISSED' "$w/replay" || fail "an unrelated change chose the test"
echo "   the test is left out"

echo "3. change the helper"
echo 'helper=2' > "$w/r/scripts/helper.sh"
replay helper || fail "the replay failed"
grep -q 'scripts/test-plant.sh	chosen' "$w/replay" || fail "a change to a read file did not choose the test"
echo "   the test is chosen"

echo "4. the test without a record is named"
grep -x '# no usable record: scripts/test-idle.sh' "$w/replay" || fail "the test without a record is not named"
echo "   it is named"

echo "EVIDENCE-CLAIM holds"
