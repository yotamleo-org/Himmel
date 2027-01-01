#!/usr/bin/env bash
# Promise: the record holds every repository file a test reads, and the replay never leaves out a test whose record holds the change.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
REC="$ROOT/scripts/ci/record-reads.py"
REPLAY="$ROOT/scripts/ci/replay-record.py"
. "$ROOT/scripts/lib/prim.sh" || exit 2
while IFS= read -r v; do unset "$v"; done < <(git rev-parse --local-env-vars)

skip=""
if ! command -v strace >/dev/null 2>&1; then
    skip="no strace"
elif ! grep -q '^TracerPid:[[:space:]]*0$' /proc/self/status 2>/dev/null; then
    skip="already traced, or not Linux"
fi
if [ -n "$skip" ]; then
    if [ "${HIMMEL_REQUIRE_STRACE:-0}" = 1 ]; then
        echo "FAIL - $skip, and HIMMEL_REQUIRE_STRACE=1" >&2
        exit 1
    fi
    echo "SKIP: test-record-reads: $skip"
    exit 0
fi

TMP="$(tmpdir)" || exit 2
trap 'rm -rf "$TMP"' EXIT
repo="$TMP/repo"
out="$TMP/records"
mkdir -p "$repo/scripts/lib" "$repo/scripts/copied" "$repo/scripts/listed" "$repo/scripts/only-seen" "$out" || exit 2
g() { git -C "$repo" -c user.name=t -c user.email=t -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }

echo 'helper=1' > "$repo/scripts/lib/helper.sh"
echo 'echo started' > "$repo/scripts/lib/started.sh"
echo 'echo copied' > "$repo/scripts/copied/in-copy.sh"
echo 'x' > "$repo/scripts/listed/one"
echo 'x' > "$repo/scripts/only-seen/one"
echo 'x' > "$repo/scripts/lib/modecheck.sh"
: > "$repo/scripts/lib/empty.sh"
ln -s helper.sh "$repo/scripts/lib/link.sh" || exit 2
printf 'git rev-parse HEAD\n' > "$repo/scripts/test-head.sh"
printf 'git rev-parse --show-toplevel\n' > "$repo/scripts/test-top.sh"
echo 'x' > "$repo/scripts/through-git.txt"
echo 'x' > "$repo/scripts/never-touched.txt"
for n in 1 2 3 4; do echo 'x' > "$repo/scripts/filler-$n.txt"; done
cat > "$repo/scripts/test-plant.sh" <<'EOF'
set -eu
cd "$(dirname "$0")/.."
. scripts/lib/helper.sh
name=started
bash "scripts/lib/$name.sh"
[ ! -f scripts/looked-for.sh ]
[ ! -x scripts/lib/modecheck.sh ]
[ ! -s scripts/lib/empty.sh ]
[ -d scripts/only-seen ]
readlink scripts/lib/link.sh
sleep 30 &
kill -KILL "$!"
wait "$!" || true
copy="$(mktemp -d "$PLANT_TMP/copy.XXXXXX")" || exit 1
cp -r scripts/copied "$copy/"
( cd "$copy" && bash copied/in-copy.sh )
for f in scripts/listed/*; do [ -f "$f" ]; done
rm -rf "$copy"
EOF
cat > "$repo/scripts/test-git.sh" <<'EOF'
set -eu
cd "$(dirname "$0")/.."
git show HEAD:scripts/through-git.txt
EOF
export PLANT_TMP="$TMP"
g init -q && g add -A && g commit -qm base || exit 2

fails=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

( cd "$repo" && python3 -I "$REC" --root "$repo" --out "$out/records-1.jsonl" -- \
    bash -c 'bash scripts/test-plant.sh && bash -e ./scripts/test-git.sh && bash scripts/test-head.sh && bash scripts/test-top.sh' ) > "$TMP/log" 2>&1 ||
    { cat "$TMP/log" >&2; bad "the recorded run failed"; }

has() {
    python3 -I - "$out/records-1.jsonl" "$1" "$2" "$3" <<'PY'
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1])]
row = next((r for r in rows if r["suite"] == sys.argv[2]), None)
if row is None:
    sys.exit(2)
kind, value = sys.argv[3], sys.argv[4]
if kind in ("git", "overflow"):
    sys.exit(0 if row[kind] is (value == "true") else 1)
if kind == "any":
    sys.exit(0 if any(value in row[k] for k in ("opened", "seen", "absent", "listed")) else 1)
sys.exit(0 if value in row[kind] else 1)
PY
}
want() { if has "scripts/$1" "$2" "$3"; then ok "$4"; else bad "$4"; fi; }

want test-plant.sh opened scripts/lib/helper.sh "a loaded helper is recorded"
want test-plant.sh opened scripts/lib/started.sh "a script started through a variable is recorded"
want test-plant.sh absent scripts/looked-for.sh "a file only looked for is recorded as absent"
want test-plant.sh opened scripts/copied/in-copy.sh "a folder copied and used in the copy is recorded"
want test-plant.sh listed scripts/listed "a listed folder is recorded"
want test-plant.sh git false "a test that reads no git object is not marked"
want test-git.sh git true "a read through git is recorded"
want test-head.sh git true "a read of the current commit is recorded"
want test-top.sh git false "finding the repository is not a read through git"
want test-plant.sh overflow false "a test that ended is not marked cut off"
has scripts/test-plant.sh any scripts/never-touched.txt
if [ "$?" = 1 ]; then ok "an untouched file does not appear"; else bad "an untouched file does not appear"; fi

g worktree add -q --detach "$TMP/linked" HEAD || exit 2
( cd "$TMP/linked" && python3 -I "$REC" --root "$TMP/linked" --out "$TMP/linked.jsonl" -- \
    bash -c 'bash scripts/test-git.sh' ) > "$TMP/log" 2>&1 || { cat "$TMP/log" >&2; bad "the linked worktree run failed"; }
if grep -q '"git": true' "$TMP/linked.jsonl"; then ok "a read through git is recorded in a linked worktree"; else bad "a read through git is recorded in a linked worktree"; fi

cat > "$TMP/linked/scripts/test-leftover.sh" <<'EOF'
sleep 90 &
echo "$!" > "$PLANT_TMP/left.pid"
EOF
( cd "$TMP/linked" && timeout 60 python3 -I "$REC" --root "$TMP/linked" --out "$TMP/left.jsonl" -- \
    bash -c 'bash scripts/test-leftover.sh; bash scripts/test-head.sh; exit 3' ) > "$TMP/log" 2>&1
rc=$?
kill "$(cat "$TMP/left.pid")" 2>/dev/null
if [ "$rc" = 3 ] &&
    grep -qE '"suite": "scripts/test-head\.sh", "git": [a-z]+, "overflow": false' "$TMP/left.jsonl" &&
    grep -qE '"suite": "scripts/test-leftover\.sh", "git": [a-z]+, "overflow": true' "$TMP/left.jsonl"; then
    ok "a process left in the background does not hold the recording, and only its own test is cut off"
else
    cat "$TMP/log" "$TMP/left.jsonl" >&2
    bad "a process left in the background does not hold the recording, and only its own test is cut off (exit $rc)"
fi

mkdir "$TMP/empty" || exit 2
if ! python3 -I "$REPLAY" --records "$TMP/empty" --repo "$repo" --no-today > "$TMP/replay" 2>&1 &&
    grep -q 'no record under' "$TMP/replay"; then
    ok "replay refuses a folder with no record"
else
    cat "$TMP/replay" >&2
    bad "replay refuses a folder with no record"
fi
: > "$TMP/empty/left-out-1.txt"
if python3 -I "$REPLAY" --records "$TMP/empty" --repo "$repo" --fixed /dev/null --no-today > "$TMP/replay" 2>&1 &&
    grep -qx '# no usable record: scripts/test-plant.sh' "$TMP/replay"; then
    ok "a night whose parts recorded nothing still names every test"
else
    cat "$TMP/replay" >&2
    bad "a night whose parts recorded nothing still names every test"
fi

printf 'ran 0 scripts/test-plant.sh\nran 0 scripts/test-git.sh\n' > "$out/manifest-1.txt"
: > "$TMP/fixed"
change() {
    g add -A && g commit -qm "$1" || return 1
    printf 'HEAD\tscripts/test-plant.sh\n' > "$TMP/reds"
    python3 -I "$REPLAY" --records "$out" --repo "$repo" --fixed "$TMP/fixed" --no-today \
        --reds "$TMP/reds" > "$TMP/replay" || return 1
    grep -q "scripts/test-plant.sh	$2	-" "$TMP/replay"
}
says() { if change "$1" "$2"; then ok "$3"; else cat "$TMP/replay" >&2; bad "$3"; fi; }
echo 'y' >> "$repo/scripts/never-touched.txt"
says unrelated MISSED "replay leaves a test out for an unrelated file"
echo 'helper=2' > "$repo/scripts/lib/helper.sh"
says helper chosen "replay chooses a test for a file it opened"
rm "$repo/scripts/lib/helper.sh"
says gone chosen "replay chooses a test for the removal of a file it opened"
echo 'helper=3' > "$repo/scripts/lib/helper.sh"
says back chosen "replay chooses a test for the addition of a file it opened"
echo 'x' > "$repo/scripts/looked-for.sh"
says looked chosen "replay chooses a test for a new file it looked for"
echo 'x' > "$repo/scripts/listed/two"
says listed chosen "replay chooses a test for a new file in a folder it listed"
rm "$repo/scripts/listed/two"
says removed chosen "replay chooses a test for a removed file in a folder it listed"
chmod +x "$repo/scripts/lib/modecheck.sh"
says mode chosen "replay chooses a test for a new mode of a file it only saw"
echo 'x' > "$repo/scripts/lib/empty.sh"
says filled chosen "replay chooses a test for an empty file it only saw that gets content"
ln -sfn started.sh "$repo/scripts/lib/link.sh"
says relinked chosen "replay chooses a test for a new target of a link it read"
rm -r "$repo/scripts/only-seen"
says emptied chosen "replay chooses a test for a removal that empties a folder it only saw"
printf 'scripts/test-plant.sh\n' > "$out/skips-1.txt"
echo 's' >> "$repo/scripts/never-touched.txt"
says skipped chosen "replay chooses a test whose recorded run printed a skip"
rm "$out/skips-1.txt"
printf 'ran 1 scripts/test-plant.sh\n' > "$out/manifest-1.txt"
printf '[SKIP] ./scripts/test-%s.sh — drives a real VM\n' head > "$out/left-out-1.txt"
printf '[SKIP] ./scripts/test-%s.sh — drives a real VM\n' head top > "$out/left-out-2.txt"
echo 'z' >> "$repo/scripts/never-touched.txt"
says red chosen "replay chooses a test whose recorded run was red"
if grep -qx '# no usable record: scripts/test-plant.sh' "$TMP/replay"; then ok "replay names a test without a usable record"; else cat "$TMP/replay" >&2; bad "replay names a test without a usable record"; fi
why() { if grep -qxF "#   why: $2" <<< "$(grep -A1 -x "# no usable record: scripts/$1" "$TMP/replay")"; then ok "$3"; else cat "$TMP/replay" >&2; bad "$3"; fi; }
why test-plant.sh "its run ended with 1" "replay says that a test without a usable record was red"
why test-head.sh "left out by the runner: drives a real VM" "replay gives the runner's reason for a test that every part leaves out"
why test-top.sh "no record of a finished run" "replay does not call a test left out when one part had to run it"
rm "$out"/left-out-*.txt
if python3 -I "$REPLAY" --records "$out" --repo "$repo" --fixed "$TMP/fixed" --reds "$TMP/reds" > "$TMP/replay" 2>/dev/null &&
    grep -q "scripts/test-plant.sh	chosen	-" "$TMP/replay"; then ok "a today's list that fails is shown as unknown"; else cat "$TMP/replay" >&2; bad "a today's list that fails is shown as unknown"; fi

mkdir -p "$repo/scripts/ci" "$repo/scripts/cr" || exit 2
cp "$ROOT/scripts/ci/impacted-selection.sh" "$repo/scripts/ci/" || exit 2
printf '%s\n' '^scripts/trusted\.txt$' > "$repo/scripts/ci/ci-trust-paths.txt"
printf 'scripts/test-git.sh\tlocal\tplanted\nscripts/test-top.sh\tdaily\tplanted\n' > "$repo/scripts/ci/suite-tiers.tsv"
: > "$repo/scripts/cr/anchor-handoff.sh"
cat > "$repo/scripts/cr/impacted-suites.sh" <<'EOF'
#!/usr/bin/env bash
[ "$#" = 2 ] && [ "$2" = "--shell" ] || { echo "unexpected args: $*" >&2; exit 2; }
printf 'scripts/test-plant.sh\n'
EOF
g add -A && g commit -qm "add stub selector" || exit 2
printf 'ran 0 scripts/test-plant.sh\nran 0 scripts/test-git.sh\n' > "$out/manifest-1.txt"
today() {
    local tree="$1" tests="$2" size="$3" name="$4" row good=1
    printf 'HEAD\t%s\n' "$tests" > "$TMP/reds"
    shift 4
    python3 -I "$REPLAY" --records "$out" --repo "$tree" --fixed "$TMP/fixed" \
        --merges "HEAD^..HEAD" --reds "$TMP/reds" > "$TMP/replay" 2>"$TMP/replay.err" || good=0
    grep -qE "^# middle list: record [0-9]+, today $size\$" "$TMP/replay" || good=0
    for row in "$@"; do grep -qxF "HEAD	$row" "$TMP/replay" || good=0; done
    if [ "$good" = 1 ]; then ok "$name"; else cat "$TMP/replay" "$TMP/replay.err" >&2; bad "$name"; fi
}
echo 't' >> "$repo/scripts/never-touched.txt"
g add -A && g commit -qm "unrelated after stub selector" || exit 2
g worktree add -q --detach "$TMP/linked-replay" HEAD || exit 2
today "$TMP/linked-replay" scripts/test-plant.sh 1 "replay prints today's list beside the record's list from a linked worktree" \
    "scripts/test-plant.sh	MISSED	chosen	"
sha="$(g rev-parse HEAD)"
good=1
for where in "${sha:0:10}" HEAD; do
    for row in "scripts/test-plant.sh	-	today" "scripts/test-head.sh	record	-"; do
        grep -qxF "test	$where	$row" "$TMP/replay" || good=0
    done
done
if [ "$good" = 1 ]; then ok "replay names each test of either list, for a merge and for a red run"; else cat "$TMP/replay" >&2; bad "replay names each test of either list, for a merge and for a red run"; fi
echo 't' > "$repo/scripts/trusted.txt"
g add -A && g commit -qm "a trust path" || exit 2
today "$repo" "scripts/test-head.sh scripts/test-git.sh" 2 "today's list has the pr tier for a trust path" \
    "scripts/test-head.sh	chosen	chosen	" "scripts/test-git.sh	chosen	MISSED	"
echo '# t' >> "$repo/scripts/ci/suite-tiers.tsv"
g add -A && g commit -qm "a selector path" || exit 2
today "$repo" "scripts/test-git.sh scripts/test-top.sh" 3 "today's list is the full run without the daily tier for a selector path, and the red rows say so" \
    "scripts/test-git.sh	chosen	chosen	record,today" "scripts/test-top.sh	chosen	MISSED	record,today"
printf '[SKIP] ./scripts/test-head.sh — drives a real VM\n' > "$out/left-out-1.txt"
today "$repo" "scripts/test-head.sh" 2 "today's list has no test that the runner always leaves out" \
    "scripts/test-head.sh	chosen	MISSED	record,today"
printf '# planted\nscripts/test-plant.sh\n' > "$repo/scripts/ci/run-by-js-job.txt"
echo '# u' >> "$repo/scripts/ci/suite-tiers.tsv"
g add -A && g commit -qm "a test the JS jobs run" || exit 2
today "$repo" "scripts/test-plant.sh" 1 "today's list has no test that the JS jobs run" \
    "scripts/test-plant.sh	chosen	MISSED	record,today"

wf="$ROOT/.github/workflows/test-record.yml"
if grep -qE '^ +shard: .*"16", "daily"\]' "$wf" &&
    grep -qF "SUITE_TIER_MODE: \${{ matrix.shard == 'daily' && 'daily' || 'all' }}" "$wf"; then
    ok "the workflow records the daily tier"
else
    bad "the workflow records the daily tier"
fi
if grep -qF 'replay-record.py --records records > names.txt' "$wf"; then ok "the workflow names every test without a usable record"; else bad "the workflow names every test without a usable record"; fi
step() { ( cd "$job" && rm -rf temp/fail-logs && STUB_RC=$1 PART=daily SHARD=1/1 MANIFEST=records/manifest-daily.txt RECORDS=records/records-daily.jsonl \
    RUNNER_TEMP="$job/temp" GITHUB_STEP_SUMMARY="$job/summary" bash -e "$job/step.sh" ) > "$TMP/log" 2>&1; }
job="$TMP/job"
mkdir -p "$job/scripts/ci" "$job/.git/info" "$job/temp" || exit 2
awk '/^      - name: Record this part/ { step = 1; next } step && /^      - / { exit }
    body { print substr($0, 11) } step && /^        run: \|$/ { body = 1 }' "$wf" > "$job/step.sh"
cat > "$job/scripts/ci/record-reads.py" <<'EOF'
import os, sys
print("[SKIP] ./scripts/test-vm.sh \u2014 drives a real VM")
os.makedirs(os.environ["FAIL_LOG_DIR"])
open(os.path.join(os.environ["FAIL_LOG_DIR"], ".run-complete"), "w").close()
open(sys.argv[sys.argv.index("--out") + 1], "w").write("{}\n")
sys.exit(int(os.environ["STUB_RC"]))
EOF
if step 0 &&
    grep -qxF '[SKIP] ./scripts/test-vm.sh — drives a real VM' "$job/records/left-out-daily.txt"; then
    ok "the workflow keeps the runner's reason for each test it leaves out"
else
    cat "$TMP/log" >&2
    bad "the workflow keeps the runner's reason for each test it leaves out"
fi
if grep -qF 'HOME_CANARY_RUNNER_FAIL_OK: "1"' "$wf" && ! step 1; then ok "a part whose run broke a home rule is red"; else bad "a part whose run broke a home rule is red"; fi

[ "$fails" -eq 0 ] || { echo "test-record-reads: $fails failed" >&2; exit 1; }
echo "test-record-reads: all passed"
