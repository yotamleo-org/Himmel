#!/usr/bin/env bash
# shellcheck disable=SC2016
# Promise: the audit edits a note, skips the usage preflight, makes a second model call, sends a private note or keeps a row with no real evidence file
set -uo pipefail
unset HIMMEL_BILLED_OK WMA_SLICE_SIZE

HERE="$(cd "$(dirname "$0")" && pwd)"
AUDIT="$HERE/weekly-memory-audit.sh"
LINT="$HERE/../ci/test-billed-optin.sh"

FAILED=0; SB="$(mktemp -d -t wma.XXXXXX)" || exit 2
[ -d "$SB" ] || exit 2
trap 'chmod -R u+rwx "$SB" 2>/dev/null; rm -rf "$SB"' EXIT
MEM="$SB/mem"; REPO="$SB/repo"; ST="$SB/state"; CORR="$ST/corr"; STUB="$SB/stub"
STATEF="$ST/audit.json"; ULOG="$ST/usage.jsonl"
ulog_count() { wc -l < "$ULOG" | tr -d ' '; }  # read-sink-ok: the suite's own scratch file
ulog_text() { cat "$ULOG"; }  # read-sink-ok: the suite's own scratch file

ok() { if "${@:2}"; then echo "PASS $1"; else echo "FAIL $1"; FAILED=1; fi; }
assert_rc() { if [ "$3" = "$2" ]; then echo "PASS $1 (rc=$3)"; else echo "FAIL $1 (want $2, got $3)"; FAILED=1; fi; }
has() { grep -qF -- "$2" <<< "$1"; }
lacks() { ! grep -qF -- "$2" <<< "$1"; }
calls() { cat "$STUB/count" 2>/dev/null || echo 0; }

mkdir -p "$REPO/docs" "$REPO/scripts" "$STUB"
printf 'x\n' > "$REPO/docs/real.md"
printf 'x\n' > "$REPO/scripts/tool.sh"

cat > "$STUB/claude" <<'EOS'
#!/usr/bin/env bash
n=$(cat "$STUB_DIR/count" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$STUB_DIR/count"
cat > "$STUB_DIR/prompt.$n"
echo "$*" > "$STUB_DIR/argv.$n"
pwd > "$STUB_DIR/cwd.$n"
echo "${CLAUDE_CODE_DISABLE_AUTO_MEMORY:-}" > "$STUB_DIR/mem.$n"
[ -f "$STUB_DIR/fail" ] && exit 7
cat "$STUB_DIR/envelope.json"
EOS
chmod +x "$STUB/claude"
printf '#!/usr/bin/env bash\necho PROCEED\n' > "$STUB/pf-go"; chmod +x "$STUB/pf-go"
printf '#!/usr/bin/env bash\necho SKIPPED-BANK\n' > "$STUB/pf-no"; chmod +x "$STUB/pf-no"
export STUB_DIR="$STUB"

envelope() {
  python3 -I -c 'import json,sys; print(json.dumps({"is_error": False, "result": sys.argv[1], "usage": {"input_tokens": 1234, "output_tokens": 56}, "total_cost_usd": 0.02}))' "$1" > "$STUB/envelope.json"
}
note() { printf -- '---\nname: %s\nverified: %s\n---\n\n%s\n' "${1%.md}" "$2" "$3" > "$MEM/$1"; }
fresh() {
  rm -rf "$MEM" "$ST" "$STUB/count" "$STUB/fail" "$STUB"/prompt.* "$STUB"/argv.*
  mkdir -p "$MEM"
  printf '# Memory index\n- [a](a-oldest.md)\n' > "$MEM/MEMORY.md"
  note a-oldest.md 2026-01-01 'line about docs/real.md and docs/ghost.md'
  note b-second.md 2026-02-01 'second note body'
  note c-third.md 2026-03-01 'third note body'
  note d-fourth.md 2026-04-01 'fourth note body'
  note e-fifth.md 2026-05-01 'fifth note body'
  envelope '{"rows":[]}'
}
tree_sum() { (cd "$MEM" && find . -type f | LC_ALL=C sort | while read -r f; do printf '%s ' "$f"; cksum < "$f"; done; find . -type f -exec python3 -I -c 'import os,sys; [print(os.stat(a).st_mtime_ns, a) for a in sys.argv[1:]]' {} + | LC_ALL=C sort); }
run() {
  WMA_CLAUDE="$STUB/claude" WMA_PREFLIGHT_CMD="${PF:-$STUB/pf-go}" bash "$AUDIT" --memdir "$MEM" --repo "$REPO" \
    --corrections-dir "$CORR" --state-file "$STATEF" --usage-log "$ULOG" --date 2026-12-17 "$@"
}

fresh
out="$(WMA_CLAUDE="$STUB/claude" WMA_PREFLIGHT_CMD="$STUB/pf-go" bash "$AUDIT" --memdir "$MEM" --repo "$REPO" --corrections-dir "$CORR" --state-file "$STATEF" --usage-log "$ULOG" 2>&1)"; rc=$?
assert_rc "no opt-in refuses" 2 "$rc"
ok "no opt-in made no call" test "$(calls)" = 0
ok "no opt-in wrote nothing" test ! -e "$ST"

fresh
out="$(HIMMEL_BILLED_OK=1 WMA_CLAUDE="$STUB/claude" WMA_PREFLIGHT_CMD="$STUB/pf-go" bash "$AUDIT" --memdir "$MEM" --repo "$REPO" --corrections-dir "$CORR" --state-file "$STATEF" --usage-log "$ULOG" --slice-size 2 2>&1)"; rc=$?
assert_rc "HIMMEL_BILLED_OK=1 opts in" 0 "$rc"
ok "HIMMEL_BILLED_OK=1 made one call" test "$(calls)" = 1

fresh
before="$(tree_sum)"
out="$(run --billed --slice-size 2 2>&1)"; rc=$?
assert_rc "run 1" 0 "$rc"
p1="$(cat "$STUB/prompt.1")"
ok "run 1 sends the oldest" has "$p1" "NOTE a-oldest.md"
ok "run 1 sends the second oldest" has "$p1" "NOTE b-second.md"
ok "run 1 leaves the newer ones" lacks "$p1" "NOTE c-third.md"
out="$(run --billed --slice-size 2 2>&1)"; rc=$?
assert_rc "run 2" 0 "$rc"
p2="$(cat "$STUB/prompt.2")"
ok "run 2 rotates to the next oldest" has "$p2" "NOTE c-third.md"
ok "run 2 rotates to the one after" has "$p2" "NOTE d-fourth.md"
ok "run 2 does not repeat run 1" lacks "$p2" "NOTE a-oldest.md"
out="$(run --billed --slice-size 2 2>&1)"
p3="$(cat "$STUB/prompt.3")"
ok "run 3 takes the remainder" has "$p3" "NOTE e-fifth.md"
out="$(run --billed --slice-size 2 2>&1)"
p4="$(cat "$STUB/prompt.4")"
ok "run 4 wraps to the oldest" has "$p4" "NOTE a-oldest.md"
ok "store and index byte-identical after 4 runs" test "$before" = "$(tree_sum)"
ok "prompt never carries the index" lacks "$p1$p2$p3$p4" "Memory index"

fresh
printf -- '---\nname: nov\n---\n\nno verified date\n' > "$MEM/z-noverified.md"
touch -t 201001010000 "$MEM/z-noverified.md"
out="$(run --billed --slice-size 1 2>&1)"
ok "a note without verified falls back to mtime and sorts oldest" has "$(cat "$STUB/prompt.1")" "NOTE z-noverified.md"

fresh
note api-token-notes.md 2020-01-01 'SECRETMARK-A'
note prod-env-keys.md 2020-01-02 'SECRETMARK-B'
note health-log.md 2020-01-03 'HEALTHMARK-A'
printf -- '---\nname: finance-q3\ndescription: quarterly money notes\nverified: 2020-01-04\n---\n\nMONEYMARK-A\n' > "$MEM/budget-q3.md"
note neutral-name.md 2020-01-05 'BODYMARK-A my salary is high and my medication changed'
printf -- '---\nname: bank-monitor\ndescription: investigate the incremental diagnostics healthcheck\nverified: 2020-01-06\n---\n\nORDINARYMARK-A\n' > "$MEM/bank-monitor.md"
out="$(run --billed --slice-size 3 2>&1)"; rc=$?
assert_rc "privacy run" 0 "$rc"
p="$(cat "$STUB/prompt.1")"
for m in SECRETMARK-A SECRETMARK-B HEALTHMARK-A MONEYMARK-A BODYMARK-A; do ok "never sent: $m" lacks "$p" "$m"; done
ok "secret-named notes counted" has "$out" "skipped_secret=2"
ok "health and money notes counted" has "$out" "skipped_private=3"
ok "the slice still fills with ordinary notes" has "$p" "NOTE a-oldest.md"
ok "an engineering note that shares a word with a private one is still sent" has "$p" "ORDINARYMARK-A"

fresh
envelope '{"rows":[
 {"note":"a-oldest.md","line":5,"verdict":"outdated","evidence":"docs/real.md:1","proposed_new_line":"fixed\tline"},
 {"note":"a-oldest.md","line":5,"verdict":"wrong","evidence":"docs/ghost.md","proposed_new_line":"dropped"},
 {"note":"a-oldest.md","line":5,"verdict":"contradiction","evidence":"../outside.md","proposed_new_line":"dropped too"},
 {"note":"b-second.md","line":5,"verdict":"ok","evidence":"docs/real.md","proposed_new_line":""},
 {"note":"b-second.md","line":99,"verdict":"wrong","evidence":"docs/real.md","proposed_new_line":"line out of range"},
 {"note":"not-in-slice.md","line":1,"verdict":"wrong","evidence":"docs/real.md","proposed_new_line":"unknown note"},
 {"note":"a-oldest.md","line":5,"verdict":"wrong","evidence":"docs","proposed_new_line":"directory evidence"},
 {"note":["a-oldest.md"],"line":5,"verdict":"wrong","evidence":"docs/real.md","proposed_new_line":"list note"}]}'
before="$(tree_sum)"
out="$(run --billed --slice-size 2 2>&1)"; rc=$?
assert_rc "evidence run" 0 "$rc"
tsv="$(cat "$CORR/2026-12-17.tsv" 2>/dev/null)"
ok "report has the header" has "$tsv" "$(printf 'note\tline\tverdict\tevidence\tproposed_new_line\taction')"
ok "the row with real evidence is kept as proposed" has "$tsv" "$(printf 'a-oldest.md\t5\toutdated\tdocs/real.md:1\tfixed line\tproposed')"
ok "a missing evidence path is dropped" lacks "$tsv" "ghost"
ok "an escaping evidence path is dropped" lacks "$tsv" "dropped too"
ok "an ok row is not reported" lacks "$tsv" "$(printf 'b-second.md\t5\tok')"
ok "an out-of-range line is dropped" lacks "$tsv" "out of range"
ok "a note outside the slice is dropped" lacks "$tsv" "unknown note"
ok "exactly one data row" test "$(wc -l < "$CORR/2026-12-17.tsv" | tr -d ' ')" = 2
ok "the drops are counted" has "$out" "dropped_no_evidence=3"
ok "a directory is not evidence" lacks "$tsv" "directory evidence"
ok "a non-string note is dropped without a crash" lacks "$tsv" "list note"
ok "store and index byte-identical" test "$before" = "$(tree_sum)"
ok "one model call" test "$(calls)" = 1
ok "one usage record" test "$(ulog_count)" = 1
ok "usage record carries the tokens" has "$(ulog_text)" '"input_tokens": 1234'
ok "claude is started isolated from the project memory" has "$(cat "$STUB/argv.1")" "--safe-mode"
ok "claude auto-memory is switched off" test "$(cat "$STUB/mem.1")" = 1
ok "claude does not start in the repo" test "$(cat "$STUB/cwd.1")" != "$REPO"
ok "claude does not start in the memory store" test "$(cat "$STUB/cwd.1")" != "$MEM"
ok "the call is tool-free with a permission mode and json output" has "$(cat "$STUB/argv.1")" '--output-format json --permission-mode plan --tools'

fresh
out="$(PF="$STUB/pf-no" run --billed 2>&1)"; rc=$?
assert_rc "refusing preflight" 0 "$rc"
ok "refusing preflight made no call" test "$(calls)" = 0
ok "refusing preflight wrote nothing" test ! -e "$ST"
ok "refusing preflight says why" has "$out" "SKIPPED-BANK"

fresh
printf '#!/usr/bin/env bash\n' > "$STUB/pf-empty"; chmod +x "$STUB/pf-empty"
out="$(PF="$STUB/pf-empty" run --billed 2>&1)"; rc=$?
assert_rc "silent preflight skips" 0 "$rc"
ok "silent preflight made no call" test "$(calls)" = 0

fresh
envelope 'this is not json'
out="$(run --billed --slice-size 2 2>&1)"; rc=$?
assert_rc "unusable output fails" 1 "$rc"
ok "unusable output writes no report" test ! -e "$CORR"
ok "unusable output does not advance the slice" test ! -e "$STATEF"
ok "the call that happened is still recorded" test "$(ulog_count)" = 1

fresh
printf 'not json at all' > "$STUB/envelope.json"
out="$(run --billed --slice-size 2 2>&1)"; rc=$?
assert_rc "a garbage envelope fails" 1 "$rc"
ok "a garbage envelope is still recorded as a call" test "$(ulog_count)" = 1
ok "a garbage envelope does not advance the slice" test ! -e "$STATEF"

fresh
touch "$STUB/fail"
out="$(run --billed --slice-size 2 2>&1)"; rc=$?
assert_rc "a failing claude fails the run" 1 "$rc"
ok "a failing claude made one call" test "$(calls)" = 1
ok "a failing claude is still recorded as a call" test "$(ulog_count)" = 1
ok "a failing claude does not advance the slice" test ! -e "$STATEF"

fresh
rm -f "$MEM/d-fourth.md" "$MEM/e-fifth.md"
note health-d.md 2026-04-01 'private one'
note health-e.md 2026-05-01 'private two'
run --billed --slice-size 3 > /dev/null 2>&1
out="$(run --billed --slice-size 3 2>&1)"; rc=$?
assert_rc "a slice that is all private" 0 "$rc"
ok "an all-private slice makes no call" test "$(calls)" = 1
run --billed --slice-size 3 > /dev/null 2>&1
ok "the rotation wraps past an all-private tail" has "$(cat "$STUB/prompt.2")" "NOTE a-oldest.md"

fresh
out="$(run --billed --corrections-dir "$MEM/corr" 2>&1)"; rc=$?
assert_rc "a report dir inside the store is refused" 2 "$rc"
ok "and nothing was called" test "$(calls)" = 0

fresh
rm -f "$MEM"/*.md
out="$(run --billed 2>&1)"; rc=$?
assert_rc "an empty store is a clean no-op" 0 "$rc"
ok "an empty store makes no call" test "$(calls)" = 0

fresh
ok "default slice is 15" grep -q 'WMA_SLICE_SIZE:-15' "$AUDIT"
ok "billed-opt-in lint passes for the script" bash -c '
  printf "scripts/memory/weekly-memory-audit.sh\n" > "$1/list"
  mkdir -p "$1/root/scripts/memory"; cp "$2" "$1/root/scripts/memory/"
  bash "$3" --lint --root "$1/root" --tracked "$1/list"' _ "$SB" "$AUDIT" "$LINT"
ok "billed-opt-in lint is clean on the suite and helper" bash -c '
  printf "scripts/memory/test-weekly-memory-audit.sh\nscripts/memory/weekly-memory-audit.py\n" > "$1/list2"
  mkdir -p "$1/root2/scripts/memory"; cp "$2/test-weekly-memory-audit.sh" "$2/weekly-memory-audit.py" "$1/root2/scripts/memory/"
  bash "$3" --lint --root "$1/root2" --tracked "$1/list2"' _ "$SB" "$HERE" "$LINT"

if [ "$FAILED" = 0 ]; then echo "ALL PASS"; else echo "FAILURES"; exit 1; fi
