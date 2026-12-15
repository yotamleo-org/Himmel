#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FDI="$SCRIPT_DIR/file-deferred-issues.sh"
S=SENTINEL-12681

PASS=0
FAIL=0
TMP_ROOT=""
# shellcheck disable=SC2329,SC2317  # invoked via the EXIT trap
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; [ $# -ge 2 ] && printf '    %s\n' "$2"; FAIL=$((FAIL+1)); }
assert_contains() {
    case "$2" in
        *"$3"*) pass "$1" ;;
        *)      fail "$1" "expected to contain '$3' in: $2" ;;
    esac
}
assert_not_contains() {
    case "$2" in
        *"$3"*) fail "$1" "expected NOT to contain '$3' in: $2" ;;
        *)      pass "$1" ;;
    esac
}
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected='$2' actual='$3'"; fi; }

TMP_ROOT=$(mktemp -d -t test-fdi.XXXXXX) || exit 1
if command -v cygpath >/dev/null 2>&1; then TMP_ROOT=$(cygpath -m "$TMP_ROOT"); fi
export HIMMEL_CONFIG_DIR="$TMP_ROOT/config"

REPO="$TMP_ROOT/repo"
git init -q "$REPO"
git -C "$REPO" config user.email t@example.com
git -C "$REPO" config user.name tester
git -C "$REPO" commit -q --allow-empty -m init
git -C "$REPO" checkout -q -b feat/tst-5-fixture
HEAD_SHA=$(git -C "$REPO" rev-parse HEAD)
LEDGER="$TMP_ROOT/ledger.jsonl"

STUB_LOG="$TMP_ROOT/stub.log"
BIN="$TMP_ROOT/bin"; mkdir -p "$BIN"
BIN_UNIX=$(cygpath -u "$BIN" 2>/dev/null || printf '%s' "$BIN")
cat >"$BIN/gh" <<'STUB'
#!/usr/bin/env bash
printf 'gh %s\n' "$*" >>"$STUB_LOG"
case "$* " in
    *"repo view"*nameWithOwner*) echo "owner/repo" ;;
    *"issue list"*)              printf '' ;;
    *"issue create"*)            echo "https://github.com/owner/repo/issues/99" ;;
esac
exit 0
STUB
cat >"$BIN/jira" <<'STUB'
#!/usr/bin/env bash
printf 'jira %s\n' "$*" >>"$STUB_LOG"
prev=""
for a in "$@"; do
    case "$prev" in --desc-file|--comment-file) cat "$a" >>"$STUB_LOG" ;; esac
    prev="$a"
done
[ "$1" = create ] && echo "Created TST-31"
exit 0
STUB
chmod +x "$BIN/gh" "$BIN/jira"

INPUT="$TMP_ROOT/review.txt"
cat >"$INPUT" <<'EOF'
src/a.ts:10: NIT: SENTINEL-12681 rename foo. use bar.
docs/readme.md: LOW: SENTINEL-12681 missing example. add one.

## Suggestions (2 found)
- [codex-2]: SENTINEL-12681 parser stores raw values [scripts/foo.py:308]
- [glm-3]: SENTINEL-12681 a finding with no location
EOF

seed_row() {
    CR_LEDGER="$LEDGER" bash "$SCRIPT_DIR/ledger-append.sh" finding --branch feat/tst-5-fixture \
        --head "$HEAD_SHA" --model codex --id "$1" --severity sug --file "$2" --line "$3" \
        --verdict deferred --fu-class polish --reason-code polish --reason fixture --text "$4" >/dev/null 2>&1
}
seed_matched() {
    : >"$LEDGER"
    seed_row t1 src/a.ts 10 "$S rename foo. use bar." \
        && seed_row t2 docs/readme.md "" "$S missing example. add one." \
        && seed_row codex-2 scripts/foo.py 308 "- [codex-2]: $S parser stores raw values [scripts/foo.py:308]" \
        && seed_row glm-3 "" "" "- [glm-3]: $S a finding with no location"
}

run() {
    local key="$1" tracker="$2" forge="$3"; shift 3
    : >"$STUB_LOG"
    ( cd "$REPO" && PATH="$BIN_UNIX:$PATH" JIRA_PROJECT_KEY="$key" TRACKER="$tracker" FORGE="$forge" \
        GH_CMD="$BIN/gh" JIRA_CMD="$BIN/jira" STUB_LOG="$STUB_LOG" CR_LEDGER="$LEDGER" \
        bash "$FDI" "$@" 2>&1 )
}
silent() {
    assert_not_contains "$1: no finding text in output" "$2" "$S"
    assert_not_contains "$1: no finding text in the stubs" "$(cat "$STUB_LOG")" "$S"
    assert_eq "$1: zero tracker or PR calls" "0" "$(wc -c <"$STUB_LOG" | tr -d ' ')"
}
COUNT_LINE="review findings are dispositioned in the ledger: 4 lines, nothing filed"
mode_row() {
    local row="$1" key="$2" tracker="$3" forge="$4" mode="$5"; shift 5
    local out rc
    out=$(run "$key" "$tracker" "$forge" --pr 1 --input "$INPUT" "$@"); rc=$?
    assert_eq "$row → exit 0" "0" "$rc"
    assert_contains "$row prints the tracker mode" "$out" "tracker=$mode"
    assert_contains "$row prints the count line" "$out" "$COUNT_LINE"
    silent "$row" "$out"
}

seed_matched || { echo "fixture ledger could not be seeded" >&2; exit 1; }
echo "TEST: FDI1 jira polish"
mode_row FDI1 TST "" github jira
echo "TEST: FDI2 jira hardening"
mode_row FDI2 TST "" github jira --fu-class hardening --fu-why no-check --fu-override decision-762
echo "TEST: FDI3 forge (implicit)"
mode_row FDI3 "" "" github forge
echo "TEST: FDI4 none (explicit local, then himmel.tracker none)"
mode_row "FDI4 local" "" local github none
git -C "$REPO" config himmel.tracker none
mode_row "FDI4 config none" "" "" github none
git -C "$REPO" config --unset himmel.tracker
echo "TEST: FDI5 dry-run"
mode_row FDI5 TST "" github jira --dry-run

echo "TEST: FDI6 a malformed tracker setting still exits 2"
out=$(run "" bogus github --pr 1 --input "$INPUT"); rc=$?
assert_eq "FDI6 → exit 2" "2" "$rc"
silent FDI6 "$out"

echo "TEST: TX2 an unmatched line at step 7 exits 4 naming file:line and id"
: >"$LEDGER"
out=$(run TST "" github --pr 1 --input "$INPUT"); rc=$?
assert_eq "TX2 → exit 4" "4" "$rc"
assert_contains "TX2 names file:line" "$out" "src/a.ts:10 rt-"
assert_contains "TX2 names the citation-less line" "$out" "(no file) rt-"
silent TX2 "$out"

echo "TEST: TX2 a textless row with a reused panel id does not stand for the finding"
: >"$LEDGER"
seed_row codex-2 scripts/foo.py 308 ""; rc=$?
assert_eq "textless row seeded" "0 1" "$rc $(grep -c '"finding_id":"codex-2"' "$LEDGER")"
REUSED="$TMP_ROOT/reused.txt"
printf '%s\n' "## Suggestions (1 found)" "- [codex-2]: $S a different finding [scripts/foo.py:308]" >"$REUSED"
out=$(run TST "" github --pr 1 --input "$REUSED"); rc=$?
assert_eq "textless reused id → exit 4" "4" "$rc"
silent "textless reused id" "$out"

echo "TEST: a tag the panel adds to its printed line does not unmatch the ledger row"
seed_matched; rc=$?
assert_eq "tagged: fixture ledger seeded" "0" "$rc"
TAGGED="$TMP_ROOT/tagged.txt"
printf '%s\n' "## Suggestions (1 found)" "- [codex-2]: $S parser stores raw values [prefilter-demoted] [scripts/foo.py:308]" >"$TAGGED"
out=$(run TST "" github --pr 1 --input "$TAGGED"); rc=$?
assert_eq "tagged panel line → exit 0" "0" "$rc"
silent "tagged panel line" "$out"

rows() { grep -c '"kind":"finding"' "$LEDGER" 2>/dev/null || true; }
echo "TEST: TX1 a text-only nit is imported once"
: >"$LEDGER"
NIT="$TMP_ROOT/nit.txt"
printf '%s\n' "src/b.ts:7: NIT: $S tidy this. do it." "- src/b.ts:7: NIT: $S tidy this. do it." >"$NIT"
out=$(run TST "" github --import --input "$NIT" --head "$HEAD_SHA"); rc=$?
assert_eq "TX1 → exit 0" "0" "$rc"
assert_eq "TX1 writes one row for a repeated line" "1" "$(rows)"
assert_contains "TX1 row is model review-toolkit" "$(cat "$LEDGER")" '"model":"review-toolkit"'
assert_contains "TX1 row carries the branch" "$(cat "$LEDGER")" '"branch":"feat/tst-5-fixture"'
silent TX1 "$out"

echo "TEST: TX3 an import replay writes nothing"
before=$(cksum <"$LEDGER")
out=$(run TST "" github --import --input "$NIT" --head "$HEAD_SHA"); rc=$?
assert_eq "TX3 → exit 0" "0" "$rc"
assert_eq "TX3 ledger unchanged" "$before" "$(cksum <"$LEDGER")"
silent TX3 "$out"

echo "TEST: TX3 an imported row needs a final verdict before step 7 passes"
out=$(run TST "" github --pr 1 --input "$NIT"); rc=$?
assert_eq "open imported row → exit 4" "4" "$rc"
id=$(sed -n 's/.*"finding_id":"\(rt-[0-9a-f]*\)".*/\1/p' "$LEDGER")
CR_LEDGER="$LEDGER" bash "$SCRIPT_DIR/ledger-append.sh" amend --branch feat/tst-5-fixture --head "$HEAD_SHA" --id "$id" \
    --set verdict=disproved --set reason_code=wrong --set class=unattributed --reason fixture >/dev/null 2>&1; rc=$?
assert_eq "imported row amended" "0" "$rc"
out=$(run TST "" github --pr 1 --input "$NIT"); rc=$?
assert_eq "final imported row → exit 0" "0" "$rc"
assert_contains "one duplicated line counts once" "$out" "ledger: 1 lines, nothing filed"

echo "TEST: TX4 an escape-class text-only finding with no ledger row blocks"
: >"$LEDGER"
ESC="$TMP_ROOT/esc.txt"
printf '%s\n' "src/c.ts:3: DEFERRED: $S the guard is bypassed by a trailing slash. normalise." >"$ESC"
out=$(run "" local local-git --pr 1 --input "$ESC"); rc=$?
assert_eq "TX4 → exit 4" "4" "$rc"
silent TX4 "$out"

echo "TEST: TX4 a finding whose location or tag is in backticks is still read"
TICKED="$TMP_ROOT/ticked.txt"
# shellcheck disable=SC2016  # the backticks are literal fixture text
for shape in '`src/c.ts:3`: NIT:' '- `src/c.ts`:3: NIT:' '`src/c.ts`: NIT:' 'src/c.ts:3: `NIT`:' '`src/c.ts:3:` NIT:' '`src/c.ts:3: NIT`:'; do
    : >"$LEDGER"
    printf '%s\n' "$shape $S tidy this. do it." >"$TICKED"
    out=$(run TST "" github --pr 1 --input "$TICKED"); rc=$?
    assert_eq "TX4 '$shape' → exit 4" "4" "$rc"
    want="src/c.ts"
    case "$shape" in *:3*) want="src/c.ts:3" ;; esac
    assert_contains "TX4 '$shape' names the clean location" "$out" "unmatched $want rt-"
    case "$out" in *'`'*) fail "TX4 '$shape' anchor carries no backtick" "$(printf '%s' "$out" | grep unmatched)" ;; esac
    silent "TX4 '$shape'" "$out"
done

echo "TEST: TX5 a CRLF review file is read like an LF one"
: >"$LEDGER"
CRLF="$TMP_ROOT/crlf.txt"
printf '%s\r\n' "src/c.ts:3: NIT: $S tidy this. do it." "## Suggestions (1 found)" "- [codex-9]: $S parser stores raw values [scripts/foo.py:308]" >"$CRLF"
out=$(run TST "" github --pr 1 --input "$CRLF"); rc=$?
assert_eq "TX5 → exit 4" "4" "$rc"
assert_contains "TX5 reads both shapes" "$out" "2 of 2 review findings"

echo "TEST: TX6 --import with --dry-run is refused and writes nothing"
: >"$LEDGER"
out=$(run TST "" github --import --dry-run --input "$NIT" --head "$HEAD_SHA"); rc=$?
assert_eq "TX6 → exit 1" "1" "$rc"
assert_eq "TX6 writes no row" "0" "$(rows)"

echo "TEST: TX7 a row or amend with no branch never stands for this branch's finding"
UNSCOPED="$TMP_ROOT/unscoped.txt"
printf '%s\n' "src/c.ts:3: NIT: $S tidy this. do it." >"$UNSCOPED"
printf '%s\n' '{"kind":"finding","head":"'"$HEAD_SHA"'","finding_id":"u1","file":"src/c.ts","line":"3","text":"'"$S"' tidy this. do it.","verdict":"fixed"}' >"$LEDGER"
out=$(run TST "" github --pr 1 --input "$UNSCOPED"); rc=$?
assert_eq "TX7 unscoped fixed row → exit 4" "4" "$rc"
out=$(run TST "" github --import --input "$UNSCOPED" --head "$HEAD_SHA"); rc=$?
assert_eq "TX7 import still records the branch's row" "0 1" "$rc $(grep -c '"branch":"feat/tst-5-fixture"' "$LEDGER")"
id=$(sed -n 's/.*"finding_id":"\(rt-[0-9a-f]*\)".*/\1/p' "$LEDGER" | head -n 1)
printf '%s\n' '{"kind":"amend","branch":"","target_head":"'"$HEAD_SHA"'","finding_id":"'"$id"'","set":{"verdict":"fixed"}}' >>"$LEDGER"
out=$(HOME="$TMP_ROOT/nohome" run TST "" github --pr 1 --input "$UNSCOPED"); rc=$?
assert_eq "TX7 unscoped amend → exit 4" "4" "$rc"

echo "TEST: TX8 a dash-prefixed input name is read as a file, not a cat option"
printf '%s\n' "src/c.ts:3: NIT: $S tidy this. do it." >"$REPO/--version"
: >"$LEDGER"
out=$(run TST "" github --pr 1 --input --version); rc=$?
rm -f "$REPO/--version"
assert_eq "TX8 → exit 4" "4" "$rc"
assert_contains "TX8 reads the finding" "$out" "1 of 1 review findings"

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
[ "$FAIL" -gt 0 ] && exit 1
exit 0
