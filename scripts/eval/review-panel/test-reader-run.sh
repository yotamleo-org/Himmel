#!/usr/bin/env bash
# Promise: the reader of the review trial gets every planted fault, and an answer that cannot be read is counted as such.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(git -C "$HERE" rev-parse --show-toplevel)"
. "$REPO/scripts/lib/himmel-tmp.sh" || exit 1
T="$(himmel_tmp_mkdir reader-run)" || exit 1
[ -n "$T" ] || exit 1
trap 'rm -rf "$T"' EXIT
fail=0
ok() { if [ "$2" -eq 0 ]; then echo "PASS $1"; else echo "FAIL $1"; fail=1; fi; }

mkdir -p "$T/bin" "$T/out/stand-in"
cat > "$T/bin/claude" <<'STUB'
#!/usr/bin/env bash
cat >> "${0%/*}/../asked"
printf '%s\n' "$*" >> "${0%/*}/../calls"
change="$(git diff main...change)"
case " $* " in
*" --json-schema "*)
    echo '{"type":"result","result":"","structured_output":{"verdicts":[{"n":1,"verdict":"planted","why":"same cause"}]}}'
    exit 0 ;;
esac
say=none
case "$change" in
*'+keep="${LOG_KEEP:-3}"'*) say='I have some thoughts about this change.' ;;
*'+check "above the range gives hi" "$(bash'*) say='scripts/tools/test-clamp.sh:11: compares the output with itself' ;;
esac
printf '{"type":"result","result":"%s","usage":{"input_tokens":1,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":1}}\n' "$say"
STUB
chmod +x "$T/bin/claude"
echo "Read the change." > "$T/text.md"

run() {
    local script="$1" repo="$2"; shift 2
    HIMMEL_BILLED_OK="${BILLED-1}" PATH="$T/bin:$PATH" python3 "$HERE/$script" --repo "$repo" --rev HEAD --work "$T/work" --out "$T/out/stand-in" --model stand-in "$@"
}
cases=delta-01,delta-08,delta-10
run reader_run.py "$REPO" --text "$T/text.md" --only "$cases" > "$T/read.log" 2>&1
ok "three changes are read" $?
grep -q 'Bash(git diff main...change)' "$T/calls" && ! grep -qE 'Bash\([^)]*\*' "$T/calls"
ok "the model may run exact git commands only" $?
grep -q 'compares the output with itself' "$T/out/stand-in/delta-01.jsonl"
ok "the reader of a delta case gets the patch that holds the fault" $?
grep -q '"result": "none"' "$T/out/stand-in/delta-08.jsonl"
ok "the reader of its twin gets the change without the fault" $?

run reader_grade.py "$REPO" --only "$cases" > "$T/grade.log" 2>&1
ok "three answers are graded" $?
row="$(python3 "$HERE/reader_table.py" "$T/out/stand-in" | tail -1)"
case "$row" in *'50 % (1 of 2;'*'0 % (0 of 1;'*'| 1 of 3 |'*) r=0 ;; *) r=1; echo "$row" ;; esac
ok "one of two faults found, no wrong finding, one answer that cannot be read" "$r"

cp "$T/out/stand-in/delta-01.jsonl" "$T/out/stand-in/real-019.jsonl"
run reader_grade.py "$REPO" --only real-019 > "$T/two.log" 2>&1 && grep -q 'shellcheck-pr-range.sh:[0-9]* and scripts/ci/shellcheck-pr-range.sh:181, kind' "$T/asked"
ok "the grader is told both places of a fault that sits at two" $?

for script in reader_run.py reader_grade.py; do
    ! BILLED=0 run "$script" "$REPO" --only delta-02 > "$T/unasked.log" 2>&1 && grep -q 'HIMMEL_BILLED_OK=1' "$T/unasked.log" && [ ! -e "$T/out/stand-in/delta-02.jsonl" ]
    ok "$script starts no model without the opt-in" $?
done

P=scripts/eval/review-panel
mkdir -p "$T/set/$P/key" "$T/set/$P/fixtures"
cp "$HERE/fixtures/delta-08.patch" "$T/set/$P/fixtures/delta-01.patch"
cp "$HERE/fixtures/delta-08.patch" "$T/set/$P/fixtures/delta-08.patch"
cp "$HERE/fixtures/delta-08.delta.patch" "$T/set/$P/fixtures/delta-01.delta.patch"
cp "$HERE/fixtures/delta-08.delta.patch" "$T/set/$P/fixtures/delta-08.delta.patch"
python3 - "$HERE/key/seeds.json" "$T/set/$P/key/seeds.json" <<'PY'
import json, sys
cases = json.load(open(sys.argv[1]))["cases"]
json.dump({"cases": {c: cases[c] for c in ("delta-01", "delta-08")}}, open(sys.argv[2], "w"))
PY
git -C "$T/set" init -q
git -C "$T/set" add -A
git -C "$T/set" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m set
said="$(run reader_run.py "$T/set" --text "$T/text.md" 2>&1)"
rc=$?
[ "$rc" -ne 0 ] && case "$said" in *'fault of delta-01 is not in what the reader gets'*) true ;; *) false ;; esac
ok "a fault the reader would not see stops the run and is named" $?
exit "$fail"
