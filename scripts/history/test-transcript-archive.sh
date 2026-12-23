#!/usr/bin/env bash
# Suite for scripts/history/transcript-archive.sh, on synthetic transcripts only.
# Promise: a transcript copy that is lost, copied twice, unchecked, or that touches the source store breaks one of these cases.
# shellcheck disable=SC2015  # `A && pass || fail`: pass() cannot fail
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TOOL="$HERE/transcript-archive.sh"
. "$HERE/../lib/himmel-tmp.sh" || exit 1
failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

ROOT="$(himmel_tmp_root)" || exit 1
mkdir -p "$ROOT" || exit 1
WORK="$(mktemp -d "$ROOT/test-transcript-archive.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HIMMEL_TMP_ROOT="$ROOT"
REAL_ZSTD="$(command -v zstd)" || { echo "zstd is missing"; exit 1; }
export REAL_ZSTD
unset SHIM_SLEEP SHIM_CORRUPT SHIM_TOUCH

SRC="$WORK/store"
DEST="$WORK/archive"
mkdir -p "$WORK/shim"
cat > "$WORK/shim/zstd" <<'SHIM'
#!/usr/bin/env bash
last="${*: -1}"
case " $* " in
    *" -c "*)
        [ -z "${SHIM_SLEEP:-}" ] || sleep "$SHIM_SLEEP"
        if [ -n "${SHIM_CORRUPT:-}" ] && case "$last" in *"$SHIM_CORRUPT"*) true ;; *) false ;; esac; then
            printf 'not a zstd stream'
            exit 0
        fi
        "$REAL_ZSTD" "$@" || exit $?
        if [ -n "${SHIM_TOUCH:-}" ] && case "$last" in *"$SHIM_TOUCH"*) true ;; *) false ;; esac; then
            printf 'late line\n' >> "$last"
        fi
        ;;
    *) exec "$REAL_ZSTD" "$@" ;;
esac
SHIM
chmod +x "$WORK/shim/zstd"

mk() {
    local rel="$1" days="$2" lines="${3:-300}"
    mkdir -p "$SRC/$(dirname "$rel")"
    awk -v n="$lines" -v f="$rel" 'BEGIN { for (i = 0; i < n; i++) printf "{\"n\":%d,\"file\":\"%s\",\"text\":\"synthetic line %d\"}\n", i, f, i }' > "$SRC/$rel"
    touch -d "$days days ago" "$SRC/$rel"
}

build_store() {
    rm -rf "$SRC" "$DEST"
    mk proj-a/old1.jsonl 60
    mk proj-a/old2.jsonl 45
    mk proj-a/old3.jsonl 100
    mk proj-b/old4.jsonl 35
    mk proj-b/sub/agent-old5.jsonl 200
    mk proj-a/new1.jsonl 2
    mk proj-b/new2.jsonl 29
    mk proj-a/memory/old-note.jsonl 90
    mk proj-a/notes.txt 90
    mk top-level-old.jsonl 90
    mkdir -p "$WORK/outside"
    printf 'outside\n' > "$WORK/outside/secret.jsonl"
    touch -d "90 days ago" "$WORK/outside/secret.jsonl"
    ln -s "$WORK/outside/secret.jsonl" "$SRC/proj-a/link.jsonl"
    ln -s "$WORK/outside" "$SRC/proj-b/linkdir"
}

snapshot() {
    (cd "$SRC" && find . -printf '%p %y %s %T@\n' | sort && find . -type f -exec sha256sum {} + | sort) | sha256sum
}

run() { PATH="$WORK/shim:$PATH" bash "$TOOL" "$@" 2>&1; }
ledger_rows() { [ -f "$DEST/ledger.tsv" ] && wc -l < "$DEST/ledger.tsv" | tr -d ' ' || echo 0; }

echo "== refuses a bad destination"
build_store
before="$(snapshot)"
out="$(run --source "$SRC" --dest "$SRC/archive")"; rc=$?
[ "$rc" -eq 2 ] && pass "dest inside source exits 2" || fail "dest inside source rc=$rc"
grep -q 'inside the source' <<< "$out" && pass "says why" || fail "no reason given: $out"
[ ! -e "$SRC/archive" ] && pass "nothing created in the source" || fail "created $SRC/archive"
out="$(run --source "$SRC" --dest "$SRC/proj-a/deeper/archive")"; rc=$?
[ "$rc" -eq 2 ] && [ ! -e "$SRC/proj-a/deeper" ] && pass "not-yet-existing dest inside source refused" || fail "deep dest rc=$rc"
ln -s "$SRC" "$WORK/srclink"
out="$(run --source "$SRC" --dest "$WORK/srclink/archive")"; rc=$?
[ "$rc" -eq 2 ] && pass "dest through a symlink into the source refused" || fail "symlinked dest rc=$rc"
out="$(run --source "$SRC")"; rc=$?
[ "$rc" -eq 2 ] && pass "missing --dest is a usage error" || fail "no dest rc=$rc"
out="$(cd "$WORK" && run --source "$SRC" --dest --dry-run)"; rc=$?
[ "$rc" -eq 2 ] && [ ! -e "$WORK/--dry-run" ] && pass "a flag is never taken as the --dest value" || fail "flag taken as a value, rc=$rc"
out="$(run --source "$SRC" --dest "$WORK/outside/nope/../../store/archive")"; rc=$?
[ "$rc" -eq 2 ] && grep -q 'must not contain' <<< "$out" && pass "a .. in --dest is refused" || fail "dotdot dest rc=$rc"
mkdir -p "$WORK/linkdest"
ln -s "$SRC/proj-a/old1.jsonl" "$WORK/linkdest/ledger.tsv"
out="$(run --source "$SRC" --dest "$WORK/linkdest")"; rc=$?
[ "$rc" -eq 2 ] && grep -q 'symbolic link' <<< "$out" && pass "a symlinked ledger is refused" || fail "symlinked ledger rc=$rc"
out="$(run --source "$SRC" --dest "$DEST" --older-than 0)"; rc=$?
[ "$rc" -eq 2 ] && pass "--older-than 0 refused" || fail "older-than 0 rc=$rc"
[ "$(snapshot)" = "$before" ] && pass "source untouched by refusals" || fail "source changed by refusals"

echo "== dry run writes nothing"
out="$(run --source "$SRC" --dest "$DEST" --dry-run)"; rc=$?
[ "$rc" -eq 0 ] && pass "dry run exits 0" || fail "dry run rc=$rc"
[ ! -e "$DEST" ] && pass "destination not created" || fail "dry run created $DEST"
grep -q '^0-7 days  *1 ' <<< "$out" && grep -q '^8-30 days  *1 ' <<< "$out" && grep -q '^31-90 days  *3 ' <<< "$out" && pass "age bands count files" || fail "band table wrong: $out"
grep -q 'selected: 5 transcript' <<< "$out" && pass "selection counts only old, unmemoried transcripts" || fail "selection wrong: $out"
grep -q 'sampled ratio' <<< "$out" && pass "estimate shown" || fail "no estimate"
[ "$(snapshot)" = "$before" ] && pass "source untouched by dry run" || fail "source changed by dry run"

echo "== full run, verified copies, source untouched"
out="$(run --source "$SRC" --dest "$DEST")"; rc=$?
[ "$rc" -eq 0 ] && pass "run exits 0" || fail "run rc=$rc: $out"
[ "$(ledger_rows)" -eq 5 ] && pass "ledger holds the 5 old transcripts" || fail "ledger rows $(ledger_rows)"
ok=1
for rel in proj-a/old1.jsonl proj-a/old2.jsonl proj-a/old3.jsonl proj-b/old4.jsonl proj-b/sub/agent-old5.jsonl; do
    z="$DEST/$rel.zst"
    [ -f "$z" ] && "$REAL_ZSTD" -t -q "$z" && "$REAL_ZSTD" -dc "$z" | cmp -s - "$SRC/$rel" || { ok=0; echo "    bad copy: $rel"; }
done
[ "$ok" -eq 1 ] && pass "each copy passes zstd -t and decompresses to the source bytes" || fail "a copy is wrong"
[ ! -e "$DEST/proj-a/new1.jsonl.zst" ] && [ ! -e "$DEST/proj-b/new2.jsonl.zst" ] && pass "recent transcripts not copied" || fail "copied a recent transcript"
[ ! -e "$DEST/proj-a/memory" ] && [ ! -e "$DEST/proj-a/notes.txt.zst" ] && [ ! -e "$DEST/top-level-old.jsonl.zst" ] && pass "memory folder, non-transcripts and top-level files skipped" || fail "copied a non-transcript"
[ ! -e "$DEST/proj-a/link.jsonl.zst" ] && [ ! -e "$DEST/proj-b/linkdir" ] && pass "no symlink followed out of the source" || fail "followed a symlink"
[ "$(snapshot)" = "$before" ] && pass "source tree identical before and after" || fail "source tree changed"
[ -z "$(find "$DEST" \( -type f -o -type d \) -perm /077)" ] && pass "archive readable by its owner only" || fail "archive is readable by others"
grep -q '^\[[0-9]*/[0-9]*\] copied ' <<< "$out" && pass "progress lines printed" || fail "no progress lines"
[ -z "$(find "$DEST" -name '*.partial')" ] && pass "no partial file left behind" || fail "partial file left behind"

echo "== second run skips unchanged files"
rows="$(ledger_rows)"
out="$(run --source "$SRC" --dest "$DEST")"; rc=$?
[ "$rc" -eq 0 ] && grep -q 'nothing to copy' <<< "$out" && [ "$(ledger_rows)" -eq "$rows" ] && pass "nothing copied again" || fail "second run copied: $out"

echo "== a changed file is copied again"
printf '{"n":9999,"appended":true}\n' >> "$SRC/proj-a/old1.jsonl"
touch -d "60 days ago" "$SRC/proj-a/old1.jsonl"
out="$(run --source "$SRC" --dest "$DEST")"; rc=$?
[ "$rc" -eq 0 ] && [ "$(grep -c ' copied ' <<< "$out")" -eq 1 ] && [ "$(ledger_rows)" -eq $((rows + 1)) ] && pass "one changed file re-copied" || fail "recopy wrong (rc=$rc): $out"
"$REAL_ZSTD" -dc "$DEST/proj-a/old1.jsonl.zst" | cmp -s - "$SRC/proj-a/old1.jsonl" && pass "archive holds the new bytes" || fail "archive holds old bytes"
out="$(run --source "$SRC" --dest "$DEST")"
grep -q 'nothing to copy' <<< "$out" && pass "then it is skipped again" || fail "re-copied twice"

echo "== an archive file deleted after the copy is copied again"
rm -f "$DEST/proj-b/old4.jsonl.zst"
out="$(run --source "$SRC" --dest "$DEST" --dry-run)"
grep -q 'selected: 1 transcript' <<< "$out" && pass "dry run counts the missing copy as not yet copied" || fail "missing copy not noticed: $out"
out="$(run --source "$SRC" --dest "$DEST")"; rc=$?
[ "$rc" -eq 0 ] && grep -q 'copied proj-b/old4.jsonl' <<< "$out" && [ -f "$DEST/proj-b/old4.jsonl.zst" ] && pass "the missing copy is made again" || fail "missing copy not restored (rc=$rc): $out"

echo "== budget cut and resume"
build_store
before="$(snapshot)"
out1="$(SHIM_SLEEP=1 run --source "$SRC" --dest "$DEST" --budget-seconds 2)"; rc1=$?
[ "$rc1" -eq 3 ] && grep -q 'PARTIAL, run again' <<< "$out1" && pass "first run stops cleanly: PARTIAL, exit 3" || fail "first run rc=$rc1: $out1"
n1="$(ledger_rows)"
[ "$n1" -ge 1 ] && [ "$n1" -lt 5 ] && pass "first run copied some ($n1 of 5)" || fail "first run copied $n1"
out2="$(run --source "$SRC" --dest "$DEST" --budget-seconds 60)"; rc2=$?
[ "$rc2" -eq 0 ] && pass "second run finishes, exit 0" || fail "second run rc=$rc2: $out2"
total_copied=$(( $(grep -c ' copied ' <<< "$out1") + $(grep -c ' copied ' <<< "$out2") ))
[ "$total_copied" -eq 5 ] && [ "$(ledger_rows)" -eq 5 ] && pass "5 files copied in two runs, none twice" || fail "copied $total_copied, ledger $(ledger_rows)"
[ "$(sort "$DEST/ledger.tsv" | cut -f1 | uniq -d | wc -l | tr -d ' ')" -eq 0 ] && pass "no path twice in the ledger" || fail "duplicate ledger path"
[ "$(snapshot)" = "$before" ] && pass "source tree identical after the cut run and the resume" || fail "source changed"

echo "== a corrupt copy is caught and not recorded"
build_store
out="$(SHIM_CORRUPT=old2 run --source "$SRC" --dest "$DEST")"; rc=$?
[ "$rc" -eq 1 ] && grep -q 'FAILED proj-a/old2.jsonl' <<< "$out" && pass "exit 1 and the file is named" || fail "corrupt rc=$rc: $out"
! grep -q '^proj-a/old2.jsonl	' "$DEST/ledger.tsv" && [ ! -e "$DEST/proj-a/old2.jsonl.zst" ] && pass "not in the ledger, no archive file" || fail "corrupt copy was kept"
[ -z "$(find "$DEST" -name '*.partial')" ] && pass "no partial file left behind" || fail "partial file left behind"
[ "$(ledger_rows)" -eq 4 ] && pass "the other 4 were still copied" || fail "ledger rows $(ledger_rows)"
out="$(run --source "$SRC" --dest "$DEST")"; rc=$?
[ "$rc" -eq 0 ] && grep -q 'copied proj-a/old2.jsonl' <<< "$out" && pass "next run copies it correctly" || fail "retry rc=$rc: $out"

echo "== a file that changes while copying is left for the next run"
build_store
out="$(SHIM_TOUCH=old3 run --source "$SRC" --dest "$DEST")"; rc=$?
[ "$rc" -eq 3 ] && grep -q 'PARTIAL, run again' <<< "$out" && pass "reported as partial, exit 3" || fail "changed file not reported as partial (rc=$rc)"
grep -q 'CHANGED proj-a/old3.jsonl' <<< "$out" && ! grep -q '^proj-a/old3.jsonl	' "$DEST/ledger.tsv" && [ ! -e "$DEST/proj-a/old3.jsonl.zst" ] && pass "not recorded" || fail "recorded a file that changed mid-copy: $out"

echo "== no model or network use"
names="$(grep -v '^ *#' "$TOOL" | grep -v 'lib/claude-config-dir.sh' | grep -E '\b(curl|wget|ssh|scp|nc|ncat|claude|codex|gemini|openrouter)\b')"
if [ -n "$names" ]; then fail "script names a network or model tool"; else pass "script names no network or model tool"; fi

echo
if [ "$failures" -eq 0 ]; then echo "ALL PASS"; exit 0; fi
echo "$failures FAILED"
exit 1
