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
mkdir -p "$repo/scripts/lib" "$repo/scripts/copied" "$repo/scripts/listed" "$out" || exit 2
g() { git -C "$repo" -c user.name=t -c user.email=t -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }

echo 'helper=1' > "$repo/scripts/lib/helper.sh"
echo 'echo started' > "$repo/scripts/lib/started.sh"
echo 'echo copied' > "$repo/scripts/copied/in-copy.sh"
echo 'x' > "$repo/scripts/listed/one"
echo 'x' > "$repo/scripts/lib/modecheck.sh"
: > "$repo/scripts/lib/empty.sh"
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

mkdir "$TMP/empty" || exit 2
if ! python3 -I "$REPLAY" --records "$TMP/empty" --repo "$repo" --no-today > "$TMP/replay" 2>&1 &&
    grep -q 'no record under' "$TMP/replay"; then
    ok "replay refuses a folder with no record"
else
    cat "$TMP/replay" >&2
    bad "replay refuses a folder with no record"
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
printf './scripts/test-plant.sh\n' > "$out/skips-1.txt"
echo 's' >> "$repo/scripts/never-touched.txt"
says skipped chosen "replay chooses a test whose recorded run printed a skip"
rm "$out/skips-1.txt"
printf 'ran 1 scripts/test-plant.sh\n' > "$out/manifest-1.txt"
echo 'z' >> "$repo/scripts/never-touched.txt"
says red chosen "replay chooses a test whose recorded run was red"
if grep -qx '# no usable record: scripts/test-plant.sh' "$TMP/replay"; then ok "replay names a test without a usable record"; else cat "$TMP/replay" >&2; bad "replay names a test without a usable record"; fi
if python3 -I "$REPLAY" --records "$out" --repo "$repo" --fixed "$TMP/fixed" --reds "$TMP/reds" > "$TMP/replay" 2>/dev/null &&
    grep -q "scripts/test-plant.sh	chosen	-" "$TMP/replay"; then ok "a today's list that fails is shown as unknown"; else cat "$TMP/replay" >&2; bad "a today's list that fails is shown as unknown"; fi

mkdir -p "$repo/scripts/cr" || exit 2
cat > "$repo/scripts/cr/impacted-suites.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$HIMMEL_REPO" > "$PLANT_TMP/seen-himmel-repo"
[ "$#" = 2 ] && [ "$2" = "--shell" ] || { echo "unexpected args: $*" >&2; exit 2; }
printf 'scripts/test-plant.sh\n'
EOF
g add scripts/cr/impacted-suites.sh && g commit -qm "add stub selector" || exit 2
echo 't' >> "$repo/scripts/never-touched.txt"
g add scripts/never-touched.txt && g commit -qm "unrelated after stub selector" || exit 2
g worktree add -q --detach "$TMP/linked-replay" HEAD || exit 2
printf 'ran 0 scripts/test-plant.sh\nran 0 scripts/test-git.sh\n' > "$out/manifest-1.txt"
if env -u HIMMEL_REPO python3 -I "$REPLAY" --records "$out" --repo "$TMP/linked-replay" --fixed "$TMP/fixed" \
    --merges "HEAD^..HEAD" --reds "$TMP/reds" > "$TMP/replay" 2>"$TMP/replay.err" &&
    grep -q "scripts/test-plant.sh	MISSED	chosen" "$TMP/replay" &&
    grep -qE '^# middle list: record [0-9]+, today 1$' "$TMP/replay" &&
    [ "$(cd "$(cat "$TMP/seen-himmel-repo")" && pwd -P)" = "$(cd "$repo" && pwd -P)" ]; then
    ok "replay prints today's list beside the record's list from a linked worktree"
else
    cat "$TMP/replay" "$TMP/replay.err" >&2
    bad "replay prints today's list beside the record's list from a linked worktree"
fi

[ "$fails" -eq 0 ] || { echo "test-record-reads: $fails failed" >&2; exit 1; }
echo "test-record-reads: all passed"
