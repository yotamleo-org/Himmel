#!/usr/bin/env bash
# Unit tests for scripts/luna/qmd-staleness.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$SCRIPT_DIR/qmd-staleness.sh"

PASS=0
FAIL=0
TMP_ROOT=""

# shellcheck disable=SC2329,SC2317
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }
assert_contains() {
    local name="$1" needle="$2" haystack="$3"
    if grep -qF -- "$needle" <<<"$haystack"; then pass "$name"; else fail "$name" "missing: $needle"; fi
}
assert_not_contains() {
    local name="$1" needle="$2" haystack="$3"
    if grep -qF -- "$needle" <<<"$haystack"; then fail "$name" "unexpected: $needle"; else pass "$name"; fi
}
assert_rc() {
    local name="$1" want="$2" got="$3"
    if [ "$got" = "$want" ]; then pass "$name"; else fail "$name" "expected rc=$want, got rc=$got"; fi
}
summary() {
    echo
    echo "===================================="
    echo "test summary: $PASS passed, $FAIL failed"
    echo "===================================="
    [ "$FAIL" -gt 0 ] && exit 1 || exit 0
}

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/qmd-staleness-test.XXXXXX")
FAKE="$TMP_ROOT/fake-qmd.sh"
FIXTURE="$TMP_ROOT/status.txt"
STAMP_FILE="$TMP_ROOT/refresh-stamp"

cat >"$FAKE" <<'EOF'
#!/usr/bin/env bash
if [ -n "${QMD_FAKE_RC:-}" ] && [ "$QMD_FAKE_RC" != "0" ]; then exit "$QMD_FAKE_RC"; fi
if [ "${1:-}" = "ls" ]; then
    if [ -n "${QMD_LS_FIXTURE:-}" ]; then cat "$QMD_LS_FIXTURE"; else echo "No files found in collection: luna"; fi # read-sink-ok: fake qmd test stub reads scratch fixture created by this suite
    exit 0
fi
if [ "${1:-}" != "status" ]; then
    echo "fake-qmd: expected 'status' as the first argument, got '${1:-<none>}'" >&2
    exit 64
fi
cat "$QMD_FIXTURE"
EOF
chmod +x "$FAKE"

FXHOME="$TMP_ROOT/home"
mkdir -p "$FXHOME"
export HOME="$FXHOME"
unset XDG_CONFIG_HOME XDG_CACHE_HOME QMD_CONFIG_DIR QMD_LS_FIXTURE
run_guard() {
    HOME="$FXHOME" QMD_FIXTURE="$FIXTURE" QMD_REFRESH_STAMP="$STAMP_FILE" bash "$SCRIPT" --qmd-bin "$FAKE" "$@" 2>&1
}

set_fixture() { printf '%s\n' "$1" >"$FIXTURE"; }

iso_from_epoch() {
    TZ=UTC date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null \
        || TZ=UTC date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null
}

HOST_FRESH='QMD Status

Index: C:/Users/example/.cache/qmd/index.sqlite
Size:  458.3 MB
MCP:   running (PID 37828) at http://localhost:8181

Documents
  Total:    17141 files indexed
  Vectors:  76055 embedded
  Updated:  2h ago

Collections
  himmel (qmd://himmel/)
    Files:    285 (updated 1d ago)
  luna-curated (qmd://luna-curated/)
    Files:    362 (updated 6d ago)'

STATION_PENDING='QMD Status

Index: C:/Users/example/.cache/qmd/index.sqlite
Size:  482.7 MB
MCP:   running (PID 31236) at http://localhost:8181

Documents
  Total:    14918 files indexed
  Vectors:  72898 embedded
  Pending:  1193 need embedding (run '"'"'qmd embed'"'"')
  Updated:  1d ago'

mk_docs() {
    printf 'QMD Status\n\nDocuments\n  Total:    10 files indexed\n  Vectors:  20 embedded\n'
    if [ $# -ge 2 ] && [ -n "$2" ]; then printf '  Pending:  %s\n' "$2"; fi
    printf '  Updated:  %s\n' "$1"
}

echo "== fresh and complete =="
set_fixture "$HOST_FRESH"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "host fixture is fresh+complete -> rc 0" 0 "$rc"
assert_contains "prints the all-clear" "OK qmd-staleness: newest indexed doc edited" "$out"
assert_contains "all-clear cites the real age" "2h ago" "$out"

echo "== no refresh stamp present falls back to the proxy, naming it =="
rm -f "$STAMP_FILE"
set_fixture "$HOST_FRESH"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "absent stamp falls back to proxy -> rc 0" 0 "$rc"
assert_contains "names the proxy as the source" "source: proxy" "$out"

echo "== a valid refresh stamp is preferred over the proxy =="
set_fixture "$HOST_FRESH"
STAMP_EPOCH=$(( $(date -u +%s) - 90000 ))
printf '%s %s\n' "$(iso_from_epoch "$STAMP_EPOCH")" "$STAMP_EPOCH" >"$STAMP_FILE"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "valid stamp within budget -> rc 0" 0 "$rc"
assert_contains "names the stamp as the source" "source: stamp" "$out"
assert_not_contains "does not fall back to the proxy age when a stamp is present" "2h ago" "$out"
rm -f "$STAMP_FILE"

echo "== a stale refresh stamp is honored even when the proxy looks fresh =="
set_fixture "$HOST_FRESH"
STAMP_EPOCH=$(( $(date -u +%s) - 200000 ))
printf '%s %s\n' "$(iso_from_epoch "$STAMP_EPOCH")" "$STAMP_EPOCH" >"$STAMP_FILE"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "stale stamp overrides a fresh-looking proxy -> rc 3" 3 "$rc"
assert_contains "names the stamp as the source" "source: stamp" "$out"
rm -f "$STAMP_FILE"

echo "== a malformed refresh stamp falls back to the proxy, naming it =="
set_fixture "$HOST_FRESH"
printf 'not-a-stamp\n' >"$STAMP_FILE"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "malformed stamp falls back to proxy -> rc 0" 0 "$rc"
assert_contains "falls back to the proxy" "source: proxy" "$out"
assert_contains "still reports the proxy's real age" "2h ago" "$out"
rm -f "$STAMP_FILE"

echo "== a stamp epoch with a leading zero is not misread as octal [codex-2] =="
set_fixture "$HOST_FRESH"
STAMP_EPOCH=$(( $(date -u +%s) - 1234567 ))
printf '%s 0%s\n' "$(iso_from_epoch "$STAMP_EPOCH")" "$STAMP_EPOCH" >"$STAMP_FILE"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "leading-zero epoch parsed as decimal is stale -> rc 3" 3 "$rc"
assert_contains "names the stamp as the source" "source: stamp" "$out"
rm -f "$STAMP_FILE"

echo "== a stamp with a mismatched epoch (shape-valid, wrong value) falls back to the proxy =="
set_fixture "$HOST_FRESH"
printf '2020-01-01T00:00:00Z %s\n' "$(date -u +%s)" >"$STAMP_FILE"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "mismatched-epoch stamp falls back to proxy -> rc 0" 0 "$rc"
assert_contains "falls back to the proxy" "source: proxy" "$out"
assert_contains "still reports the proxy's real age" "2h ago" "$out"
rm -f "$STAMP_FILE"

echo "== a stamp whose epoch matches its ISO date within tolerance is still trusted =="
set_fixture "$HOST_FRESH"
MATCH_EPOCH=$(( $(date -u +%s) - 90000 ))
printf '%s %s\n' "$(iso_from_epoch "$MATCH_EPOCH")" "$MATCH_EPOCH" >"$STAMP_FILE"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "matched stamp within budget -> rc 0" 0 "$rc"
assert_contains "names the stamp as the source" "source: stamp" "$out"
rm -f "$STAMP_FILE"

echo "== the top-level Updated: is not confused with a collection's =="
set_fixture 'QMD Status

Documents
  Total:    10 files indexed
  Vectors:  20 embedded
  Updated:  2h ago

Collections
  himmel (qmd://himmel/)
    Files:    285 (updated 30d ago)
  luna-curated (qmd://luna-curated/)
    Files:    362 (updated 6d ago)'
out=$(run_guard) && rc=0 || rc=$?
assert_rc "collection '(updated 30d ago)' suffixes are ignored" 0 "$rc"
assert_contains "the verdict cites the TOP-LEVEL age" "2h ago" "$out"

echo "== --quiet =="
out=$(run_guard --quiet) && rc=0 || rc=$?
assert_rc "quiet keeps rc 0" 0 "$rc"
assert_not_contains "quiet suppresses the all-clear" "OK qmd-staleness" "$out"

echo "== stale =="
set_fixture "$(mk_docs '3d ago')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "3d with 36h budget -> rc 3" 3 "$rc"
assert_contains "names STALE, hedged" "qmd index may be STALE" "$out"
assert_contains "states what the number actually measures" "newest document this index knows about" "$out"
assert_contains "offers the index-stopped reading" "the index stopped being refreshed" "$out"
assert_contains "and the quiet-corpus reading" "corpus" "$out"
assert_contains "names the underlying figure" "MAX(source-file mtime)" "$out"
assert_not_contains "never asserts staleness as fact" "index is STALE" "$out"
assert_contains "warns misses are unproven" "MISSES AS UNPROVEN" "$out"
assert_contains "advises refreshing this station locally" "bash scripts/luna/qmd-reindex.sh" "$out"
assert_not_contains "does not claim incompleteness" "INCOMPLETE" "$out"

echo "== --quiet still prints the notice =="
out=$(run_guard --quiet) && rc=0 || rc=$?
assert_rc "quiet preserves the stale rc" 3 "$rc"
assert_contains "quiet never suppresses a warning" "qmd index may be STALE" "$out"

echo "== incomplete only =="
set_fixture "$(mk_docs '2h ago' "1193 need embedding (run 'qmd embed')")"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "fresh index with pending chunks -> rc 4" 4 "$rc"
assert_contains "names INCOMPLETE" "qmd index is INCOMPLETE" "$out"
assert_contains "cites the pending count" "1193 chunks still need embedding" "$out"
assert_not_contains "2h is not stale under a 36h budget" "may be STALE" "$out"
assert_contains "explains lex still works" "lexical" "$out"
assert_contains "advises the local refresh runner" "Refresh the local index: bash scripts/luna/qmd-reindex.sh" "$out"
assert_not_contains "does not advise a retired receiver transport" "ship-index.sh" "$out"
assert_not_contains "does not forbid local refresh" "Do NOT reindex" "$out"

echo "== a floored 'Nd' age is read at its WORST case, not its floor =="
set_fixture "$STATION_PENDING"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "second-station fixture (1d, 1193 pending) -> rc 5, not a fresh-looking rc 4" 5 "$rc"
assert_contains "reports the staleness it used to hide" "qmd index may be STALE" "$out"
assert_contains "and still reports the pending chunks" "1193 chunks pending" "$out"
set_fixture "$(mk_docs '1d ago')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "'1d ago' is NOT certifiable under a 36h budget" 3 "$rc"
out=$(run_guard --max-age-hours 47) && rc=0 || rc=$?
assert_rc "'1d ago' IS fresh under a budget covering its worst case" 0 "$rc"
set_fixture "$(mk_docs '36h ago')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "an hour-granularity age at exactly the budget stays fresh" 0 "$rc"

echo "== stale AND incomplete =="
set_fixture "$(mk_docs '5d ago' "77 need embedding (run 'qmd embed')")"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "both -> rc 5" 5 "$rc"
assert_contains "reports both in one line" "may be STALE (5d ago) and IS INCOMPLETE (77 chunks pending)" "$out"

echo "== budget boundary =="
set_fixture "$(mk_docs '36h ago')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "exactly at budget is NOT stale" 0 "$rc"
set_fixture "$(mk_docs '37h ago')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "one hour past budget is stale" 3 "$rc"

echo "== age units =="
set_fixture "$(mk_docs 'just now')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "'just now' -> fresh" 0 "$rc"
set_fixture "$(mk_docs 'unexpected just now garbage')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "a string merely CONTAINING 'just now' -> rc 6, not an all-clear" 6 "$rc"
assert_not_contains "and never an all-clear" "OK qmd-staleness" "$out"
set_fixture "$(mk_docs 'just now-ish')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "'just now-ish' is not 'just now'" 6 "$rc"
set_fixture "$(mk_docs '45m ago')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "minutes -> fresh" 0 "$rc"
set_fixture "$(mk_docs '2w ago')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "weeks -> stale" 3 "$rc"
set_fixture "$(mk_docs '1mo ago')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "months are STALE, never minutes" 3 "$rc"
assert_contains "months notice cites the real age" "1mo ago" "$out"
set_fixture "$(mk_docs '2 months ago')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "spelled-out months -> stale" 3 "$rc"
set_fixture "$(mk_docs '1y ago')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "years -> stale" 3 "$rc"
set_fixture "$(mk_docs '30 minutes ago')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "spelled-out minutes still fresh" 0 "$rc"
set_fixture "$(mk_docs '5 hours ago')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "spelled-out hours still fresh" 0 "$rc"
set_fixture "$(mk_docs '3 fortnights ago')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "unknown unit -> rc 6, not a guess" 6 "$rc"
set_fixture "$(mk_docs '1d ago')"
out=$(run_guard --max-age-hours 12) && rc=0 || rc=$?
assert_rc "custom budget is honoured" 3 "$rc"

echo "== zero-padded ages are decimal, not octal =="
set_fixture "$(mk_docs '09d ago')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "'09d ago' is 9 days STALE, not an arithmetic error" 3 "$rc"
assert_not_contains "no raw bash arithmetic error leaks out" "value too great for base" "$out"
assert_not_contains "and it is not misreported as unparseable" "could not parse the index age" "$out"
set_fixture "$(mk_docs '08 days ago')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "spelled-out zero-padded days too" 3 "$rc"
set_fixture "$(mk_docs '007w ago')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "multi-zero padding too" 3 "$rc"
set_fixture "$(mk_docs '08h ago')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "'08h ago' is 8 hours, comfortably inside a 36h budget" 0 "$rc"

echo "== fail-closed: unreadable report =="
set_fixture 'QMD Status

Documents
  Total:    10 files indexed
  Vectors:  20 embedded'
out=$(run_guard) && rc=0 || rc=$?
assert_rc "missing Updated: -> rc 6, not a silent all-clear" 6 "$rc"
assert_contains "says it cannot read the block" "could not read the Documents block" "$out"
assert_contains "tells the reader to distrust the index" "UNVERIFIED" "$out"

set_fixture 'QMD Status

Documents
  Updated:  2h ago'
out=$(run_guard) && rc=0 || rc=$?
assert_rc "missing Total:/Vectors: -> rc 6" 6 "$rc"

set_fixture "$(mk_docs 'sometime last Tuesday')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "unparseable age -> rc 6" 6 "$rc"
assert_contains "names the age it could not parse" "could not parse the index age" "$out"

set_fixture "$(mk_docs '2h ago' 'lots of chunks need embedding')"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "present-but-unparseable Pending: -> rc 6" 6 "$rc"
assert_contains "names the pending line it could not parse" "could not parse the pending count" "$out"

echo "== qmd absent vs qmd broken are DIFFERENT exit codes =="
set_fixture "$HOST_FRESH"
out=$(QMD_FAKE_RC=1 QMD_FIXTURE="$FIXTURE" bash "$SCRIPT" --qmd-bin "$FAKE" 2>&1) && rc=0 || rc=$?
assert_rc "'qmd status' failing -> rc 7, NOT the silent rc 2" 7 "$rc"
assert_contains "rc 7 says qmd is installed but did not answer" "qmd IS installed here" "$out"
assert_contains "rc 7 names the exit code it saw" "failed (exit 1)" "$out"
assert_contains "rc 7 tells the reader to distrust the index" "UNVERIFIED" "$out"
out=$(QMD_FAKE_RC=3 QMD_FIXTURE="$FIXTURE" bash "$SCRIPT" --qmd-bin "$FAKE" 2>&1) && rc=0 || rc=$?
assert_rc "any nonzero from 'qmd status' -> rc 7" 7 "$rc"
out=$(QMD_FIXTURE="$FIXTURE" bash "$SCRIPT" --qmd-bin "$TMP_ROOT/does-not-exist" 2>&1) && rc=0 || rc=$?
assert_rc "missing qmd binary -> rc 2 (not installed, stays silent)" 2 "$rc"
assert_contains "rc 2 names the unusable path" "is not an executable file" "$out"
out=$(QMD_FIXTURE="$FIXTURE" bash "$SCRIPT" --qmd-bin "$TMP_ROOT" 2>&1) && rc=0 || rc=$?
assert_rc "a directory as --qmd-bin -> rc 2, not rc 7" 2 "$rc"
out=$(QMD_FIXTURE="$FIXTURE" bash "$SCRIPT" --qmd-bin "$FAKE" --qmd-js "$TMP_ROOT/no-such.js" 2>&1) && rc=0 || rc=$?
assert_rc "missing --qmd-js file -> rc 2" 2 "$rc"

echo "== required collections =="
set_fixture "$HOST_FRESH"
out=$(run_guard --require-collections himmel,luna-curated) && rc=0 || rc=$?
assert_rc "all required collections present -> rc 0" 0 "$rc"
out=$(run_guard --require-collections himmel,salus) && rc=0 || rc=$?
assert_rc "fresh+complete index missing a required collection -> rc 8" 8 "$rc"
assert_contains "names the missing collection" "MISSING required collection(s): salus" "$out"
assert_contains "explains a miss against it is meaningless" "NOT SEARCHABLE here at all" "$out"
assert_not_contains "does not invent staleness" "may be STALE" "$out"
out=$(run_guard --require-collections salus,notes) && rc=0 || rc=$?
assert_contains "names EVERY missing collection" "salus, notes" "$out"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "collection check is opt-in (absent flag -> rc 0)" 0 "$rc"
set_fixture 'QMD Status

Documents
  Total:    10 files indexed
  Vectors:  20 embedded
  Updated:  9d ago

Collections
  himmel (qmd://himmel/)
    Files:    285 (updated 1d ago)'
out=$(run_guard --require-collections himmel,salus) && rc=0 || rc=$?
assert_rc "missing collection outranks stale in the exit code" 8 "$rc"
assert_contains "but the banner still reports the staleness" "qmd index may be STALE" "$out"
assert_contains "and still reports the missing collection" "MISSING required collection(s): salus" "$out"
set_fixture "$(mk_docs '2h ago')"
out=$(run_guard --require-collections himmel) && rc=0 || rc=$?
assert_rc "no Collections block + a required set -> rc 6, not a pass" 6 "$rc"
assert_contains "says it could not read the collection list" "no Collections block" "$out"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "no Collections block WITHOUT the flag is still fine" 0 "$rc"

echo "== a collection that lost most of its documents =="
set_fixture "$HOST_FRESH"
printf 'himmel\t1195\t4\n' >"$TMP_ROOT/index.shrunk"
out=$(QMD_INDEX_PATH="$TMP_ROOT/index.sqlite" run_guard --quiet) && rc=0 || rc=$?
assert_rc "a shrunken collection in a fresh index -> rc 9" 9 "$rc"
assert_contains "names the collection and both numbers" '"himmel" had 1195 documents and 4 at the last count' "$out"
assert_contains "names the accept command" "qmd-reindex.sh --accept-sizes" "$out"
set_fixture "$(mk_docs '3d ago')"
out=$(QMD_INDEX_PATH="$TMP_ROOT/index.sqlite" run_guard) && rc=0 || rc=$?
assert_rc "stale outranks shrunken in the exit code" 3 "$rc"
assert_contains "but the banner still names the collection" '"himmel" had 1195 documents and 4 at the last count' "$out"
rm -f "$TMP_ROOT/index.shrunk"

echo "== required-collections usage errors =="
set_fixture "$HOST_FRESH"
out=$(run_guard --require-collections) && rc=0 || rc=$?
assert_rc "flag without a value -> rc 1" 1 "$rc"
out=$(run_guard --require-collections "") && rc=0 || rc=$?
assert_rc "empty list -> rc 1, never a silently-skipped check" 1 "$rc"
out=$(run_guard --require-collections "himmel,,luna") && rc=0 || rc=$?
assert_rc "empty entry -> rc 1" 1 "$rc"
out=$(run_guard --require-collections "himmel,") && rc=0 || rc=$?
assert_rc "trailing comma -> rc 1" 1 "$rc"
out=$(run_guard --require-collections "himmel luna") && rc=0 || rc=$?
assert_rc "space-separated (not comma) -> rc 1" 1 "$rc"
out=$(QMD_FIXTURE="$FIXTURE" bash "$SCRIPT" --qmd-bin "" 2>&1) && rc=0 || rc=$?
assert_rc "empty --qmd-bin -> rc 1, never a silent PATH fallback" 1 "$rc"
out=$(run_guard --qmd-js "") && rc=0 || rc=$?
assert_rc "empty --qmd-js -> rc 1" 1 "$rc"

echo "== usage errors =="
out=$(run_guard --max-age-hours abc) && rc=0 || rc=$?
assert_rc "non-numeric budget -> rc 1, never a silent default" 1 "$rc"
out=$(run_guard --max-age-hours -5) && rc=0 || rc=$?
assert_rc "negative budget -> rc 1" 1 "$rc"
out=$(run_guard --max-age-hours) && rc=0 || rc=$?
assert_rc "budget flag without a value -> rc 1" 1 "$rc"
out=$(run_guard --nope) && rc=0 || rc=$?
assert_rc "unknown flag -> rc 1" 1 "$rc"
out=$(QMD_FIXTURE="$FIXTURE" bash "$SCRIPT" --qmd-js "$FAKE" 2>&1) && rc=0 || rc=$?
assert_rc "--qmd-js without --qmd-bin -> rc 1, never a silent discard" 1 "$rc"
assert_contains "says which flag it needs" "--qmd-js requires --qmd-bin" "$out"
out=$(run_guard --help) && rc=0 || rc=$?
assert_rc "--help -> rc 0" 0 "$rc"
assert_contains "--help shows the exit codes" "Exit codes" "$out"

echo "== the configured embed model is shown =="
CFG_DIR="$TMP_ROOT/qmd-config"
mkdir -p "$CFG_DIR"
printf 'models:\n  embed: openai:qwen/qwen3-embedding-8b\n' >"$CFG_DIR/index.yml"
set_fixture "$HOST_FRESH"
out=$(QMD_CONFIG_DIR="$CFG_DIR" run_guard) && rc=0 || rc=$?
assert_rc "healthy index with a configured model -> rc 0" 0 "$rc"
assert_contains "all-clear names the configured embed model" "embed-model=openai:qwen/qwen3-embedding-8b" "$out"
set_fixture "$(mk_docs '2h ago' "1193 need embedding (run 'qmd embed')")"
out=$(QMD_CONFIG_DIR="$CFG_DIR" run_guard) && rc=0 || rc=$?
assert_contains "the incomplete notice names it too" "embed-model=openai:qwen/qwen3-embedding-8b" "$out"
rm -f "$CFG_DIR/index.yml"
set_fixture "$HOST_FRESH"
out=$(unset QMD_EMBED_MODEL; QMD_CONFIG_DIR="$CFG_DIR" run_guard) && rc=0 || rc=$?
assert_contains "no config falls back to the default model" "embed-model=hf:ggml-org/embeddinggemma-300M-GGUF" "$out"

echo "== the salus named index is flagged when notes outrun its refresh =="
SAL_CFG="$FXHOME/.config/qmd"
SAL_CACHE="$FXHOME/.cache/qmd"
SAL_NOTES="$FXHOME/salus-notes"
mkdir -p "$SAL_CFG" "$SAL_CACHE" "$SAL_NOTES"
printf 'collections:\n  salus:\n    path: %s\n    pattern: "**/*.md"\nmodels:\n  embed: hf:Qwen/Qwen3-Embedding-0.6B-GGUF\n' "$SAL_NOTES" >"$SAL_CFG/salus.yml"
touch_ago() {
    local ep=$(( $(date +%s) - $1 * 3600 ))
    touch -d "@$ep" "$2" 2>/dev/null || touch -t "$(date -r "$ep" +%Y%m%d%H%M.%S)" "$2"
}
set_fixture "$HOST_FRESH"

out=$(run_guard) && rc=0 || rc=$?
assert_rc "default index fresh and no salus index yet, no notes -> rc 0" 0 "$rc"

: >"$SAL_CACHE/salus.sqlite"; touch_ago 120 "$SAL_CACHE/salus.sqlite"
: >"$SAL_NOTES/secret-patient-note.md"; touch_ago 48 "$SAL_NOTES/secret-patient-note.md"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "salus index older than a salus note -> rc 3" 3 "$rc"
assert_contains "the advisory names the salus index" "salus" "$out"
assert_contains "the advisory counts the newer notes" "1 note(s) newer" "$out"
assert_contains "the advisory names the salus refresh command" "qmd-reindex.sh --index salus" "$out"
assert_not_contains "the advisory never prints a note name" "secret-patient-note" "$out"

out=$(run_guard --index salus) && rc=0 || rc=$?
assert_rc "--index salus alone reports the same verdict -> rc 3" 3 "$rc"

touch_ago 200 "$SAL_NOTES/secret-patient-note.md"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "salus note older than the index (quiet corpus) -> rc 0" 0 "$rc"

touch "$SAL_NOTES/secret-patient-note.md"
touch_ago 1 "$SAL_CACHE/salus.sqlite"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "salus index refreshed within the budget -> rc 0" 0 "$rc"

printf 'salus\t300\t9\n' >"$SAL_CACHE/salus.shrunk"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "a shrunken salus index -> rc 9" 9 "$rc"
assert_contains "the accept command names the salus index" "--accept-sizes --index salus" "$out"
rm -f "$SAL_CACHE/salus.shrunk"

touch_ago 120 "$SAL_CACHE/salus.sqlite"
: >"$SAL_CACHE/salus.refresh-stamp"; touch_ago 1 "$SAL_CACHE/salus.refresh-stamp"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "a fresh salus refresh stamp outranks the sqlite mtime -> rc 0" 0 "$rc"

printf 'collections:\n  salus:\n    path: %s/gone\n' "$FXHOME" >"$SAL_CFG/salus.yml"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "a salus collection path that does not exist -> rc 6, never an all-clear" 6 "$rc"
assert_contains "the notice says the index could not be read" "could not be read" "$out"
printf 'models:\n  embed: x\n' >"$SAL_CFG/salus.yml"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "a salus.yml with no collection path -> rc 6" 6 "$rc"

rm -f "$SAL_CFG/salus.yml"
rm -f "$SAL_CACHE/salus.refresh-stamp"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "no salus.yml -> the salus check is off, rc 0" 0 "$rc"

V="$TMP_ROOT/curated"
mkdir -p "$V/handovers/acme/widget/specs/plan" "$V/handovers/acme/other/specs" "$V/notes/sessions"
cat > "$SAL_CFG/index.yml" <<EOF
collections:
  luna:
    path: $V
    pattern: "**/*.md"
    membership_mode: luna-curated
    curated_allow_prefixes:
      - "handovers/acme/widget/specs/"
    curated_deny_prefixes:
      - "handovers/acme/widget/specs/drafts/"
      - "handovers/acme/widget/specs/archive/"
EOF
cp "$SAL_CFG/index.yml" "$SAL_CFG/curated.yml"
: > "$SAL_CACHE/curated.refresh-stamp"; touch_ago 120 "$SAL_CACHE/curated.refresh-stamp"
touch "$V/handovers/acme/other/specs/a.md" "$V/notes/sessions/a.md"
out=$(run_guard --index curated) && rc=0 || rc=$?
assert_rc "excluded churn is not named-index staleness" 0 "$rc"
touch "$V/handovers/acme/widget/specs/plan/p.md"
out=$(run_guard --index curated) && rc=0 || rc=$?
assert_rc "admitted spec edit is stale" 3 "$rc"
assert_contains "only admitted edit counts" "1 note(s) newer" "$out"

rm -f "$V/handovers/acme/widget/specs/plan/p.md"
STAMP_EPOCH=$(( $(date -u +%s) - 200000 ))
printf '%s %s\n' "$(iso_from_epoch "$STAMP_EPOCH")" "$STAMP_EPOCH" >"$STAMP_FILE"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "excluded-only churn leaves default index fresh" 0 "$rc"
touch "$V/handovers/acme/widget/specs/plan/p.md"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "admitted spec edit makes old default stamp stale" 3 "$rc"
rm -f "$V/handovers/acme/widget/specs/plan/p.md"
printf '1 B  Dec 10  qmd://luna/handovers/acme/widget/specs/plan/p.md\n' >"$TMP_ROOT/active-ls"
out=$(QMD_LS_FIXTURE="$TMP_ROOT/active-ls" run_guard) && rc=0 || rc=$?
assert_rc "deleted admitted file still active in DB makes expired stamp stale" 3 "$rc"
mkdir -p "$TMP_ROOT/other"
printf '  other:\n    path: %s/other\n    pattern: "**/*.md"\n' "$TMP_ROOT" >>"$SAL_CFG/index.yml"
touch "$TMP_ROOT/other/README.md"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "a curated collection cannot mask staleness of another collection" 3 "$rc"
mv "$V" "$V.gone"
out=$(run_guard) && rc=0 || rc=$?
assert_rc "missing curated root is unverified" 6 "$rc"

summary
