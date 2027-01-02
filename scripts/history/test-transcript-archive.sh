#!/usr/bin/env bash
# Suite for scripts/history/transcript-archive.sh, on synthetic transcripts only.
# Promise: a transcript copy that is lost, copied twice, unchecked, or that touches the source store breaks one of these cases.
# shellcheck disable=SC2015  # `A && pass || fail`: pass() cannot fail
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TOOL="$HERE/transcript-archive.sh"
. "$HERE/../lib/himmel-tmp.sh" || exit 1
. "$HERE/../lib/portable-time.sh" || exit 1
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
unset SHIM_SLEEP SHIM_CORRUPT SHIM_TOUCH SHIM_RIVAL SHIM_HALF

SRC="$WORK/store"
DEST="$WORK/archive"
mkdir -p "$WORK/shim"
cat > "$WORK/shim/zstd" <<'SHIM'
#!/usr/bin/env bash
last="${*: -1}"
case " $* " in
    *" -t "*)
        "$REAL_ZSTD" "$@" || exit $?
        if [ -n "${SHIM_RIVAL:-}" ] && mkdir "$SHIM_RIVAL" 2>/dev/null; then
            SHIM_RIVAL='' SHIM_HALF=1 bash "$SHIM_TOOL" --source "$SHIM_SRC" --dest "$SHIM_DEST" >/dev/null 2>&1
        fi
        exit 0
        ;;
    *" -c "*)
        if [ -n "${SHIM_HALF:-}" ]; then
            printf 'half'
            kill -9 "$PPID"
            exit 0
        fi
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

days_ago() {
    local days="$1"
    shift
    portable_touch_ago "$((days * 1440))" "$@" || exit 1
}

mk() {
    local rel="$1" days="$2" lines="${3:-300}"
    mkdir -p "$SRC/$(dirname "$rel")"
    awk -v n="$lines" -v f="$rel" 'BEGIN { for (i = 0; i < n; i++) printf "{\"n\":%d,\"file\":\"%s\",\"text\":\"synthetic line %d\"}\n", i, f, i }' > "$SRC/$rel"
    days_ago "$days" "$SRC/$rel"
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
    days_ago 90 "$WORK/outside/secret.jsonl"
    ln -s "$WORK/outside/secret.jsonl" "$SRC/proj-a/link.jsonl"
    ln -s "$WORK/outside" "$SRC/proj-b/linkdir"
}

snapshot() {
    python3 -I - "$1" "${2:-tree}" <<'PY'
import hashlib, os, stat, sys
from pathlib import Path

root, kind = Path(sys.argv[1]), sys.argv[2]
rows = []
def visit(path):
    info = path.lstat()
    mode = info.st_mode
    if kind == "private" and mode & 0o077:
        sys.exit(f"Non-private archive entry: {path}")
    if kind == "database" and path.name.endswith("-shm"):
        return
    content = None
    if stat.S_ISREG(mode):
        content = hashlib.sha256(path.read_bytes()).hexdigest()
    elif stat.S_ISLNK(mode):
        content = os.readlink(path)
    elif stat.S_ISDIR(mode):
        for child in sorted(path.iterdir()):
            visit(child)
    rows.append((str(path.relative_to(root)), mode, info.st_size, info.st_mtime_ns, content))

visit(root)
if not any(stat.S_ISREG(row[1]) for row in rows):
    sys.exit(f"No files to compare in {root}")
print(hashlib.sha256(repr(rows).encode()).hexdigest())
PY
}

unchanged() {
    local before="$1" after
    shift
    after="$(snapshot "$@")" && [ -n "$before" ] && [ "$after" = "$before" ]
}

run() { PATH="$WORK/shim:$PATH" bash "$TOOL" "$@" 2>&1; }
ledger_rows() { [ -f "$DEST/ledger.tsv" ] && wc -l < "$DEST/ledger.tsv" | tr -d ' ' || echo 0; }

echo "== refuses a bad destination"
build_store
before="$(snapshot "$SRC")" || exit 1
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
unchanged "$before" "$SRC" && pass "source untouched by refusals" || fail "source changed by refusals"

echo "== dry run writes nothing"
out="$(run --source "$SRC" --dest "$DEST" --dry-run)"; rc=$?
[ "$rc" -eq 0 ] && pass "dry run exits 0" || fail "dry run rc=$rc"
[ ! -e "$DEST" ] && pass "destination not created" || fail "dry run created $DEST"
grep -q '^0-7 days  *1 ' <<< "$out" && grep -q '^8-30 days  *1 ' <<< "$out" && grep -q '^31-90 days  *3 ' <<< "$out" && pass "age bands count files" || fail "band table wrong: $out"
grep -q 'selected: 5 transcript' <<< "$out" && pass "selection counts only old, unmemoried transcripts" || fail "selection wrong: $out"
grep -q 'sampled ratio' <<< "$out" && pass "estimate shown" || fail "no estimate"
unchanged "$before" "$SRC" && pass "source untouched by dry run" || fail "source changed by dry run"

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
unchanged "$before" "$SRC" && pass "source tree identical before and after" || fail "source tree changed"
private="$(snapshot "$DEST" private)" && [ -n "$private" ] && pass "archive readable by its owner only" || fail "archive permissions could not be verified"
grep -q '^\[[0-9]*/[0-9]*\] copied ' <<< "$out" && pass "progress lines printed" || fail "no progress lines"
[ -z "$(find "$DEST" -name '*.partial*')" ] && pass "no partial file left behind" || fail "partial file left behind"

echo "== second run skips unchanged files"
rows="$(ledger_rows)"
out="$(run --source "$SRC" --dest "$DEST")"; rc=$?
[ "$rc" -eq 0 ] && grep -q 'nothing to copy' <<< "$out" && [ "$(ledger_rows)" -eq "$rows" ] && pass "nothing copied again" || fail "second run copied: $out"

echo "== a changed file is copied again"
printf '{"n":9999,"appended":true}\n' >> "$SRC/proj-a/old1.jsonl"
days_ago 60 "$SRC/proj-a/old1.jsonl"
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
before="$(snapshot "$SRC")" || exit 1
out1="$(SHIM_SLEEP=1 run --source "$SRC" --dest "$DEST" --budget-seconds 2)"; rc1=$?
[ "$rc1" -eq 3 ] && grep -q 'PARTIAL, run again' <<< "$out1" && pass "first run stops cleanly: PARTIAL, exit 3" || fail "first run rc=$rc1: $out1"
n1="$(ledger_rows)"
[ "$n1" -ge 1 ] && [ "$n1" -lt 5 ] && pass "first run copied some ($n1 of 5)" || fail "first run copied $n1"
out2="$(run --source "$SRC" --dest "$DEST" --budget-seconds 60)"; rc2=$?
[ "$rc2" -eq 0 ] && pass "second run finishes, exit 0" || fail "second run rc=$rc2: $out2"
total_copied=$(( $(grep -c ' copied ' <<< "$out1") + $(grep -c ' copied ' <<< "$out2") ))
[ "$total_copied" -eq 5 ] && [ "$(ledger_rows)" -eq 5 ] && pass "5 files copied in two runs, none twice" || fail "copied $total_copied, ledger $(ledger_rows)"
[ "$(sort "$DEST/ledger.tsv" | cut -f1 | uniq -d | wc -l | tr -d ' ')" -eq 0 ] && pass "no path twice in the ledger" || fail "duplicate ledger path"
unchanged "$before" "$SRC" && pass "source tree identical after the cut run and the resume" || fail "source changed"

echo "== a corrupt copy is caught and not recorded"
build_store
out="$(SHIM_CORRUPT=old2 run --source "$SRC" --dest "$DEST")"; rc=$?
[ "$rc" -eq 1 ] && grep -q 'FAILED proj-a/old2.jsonl' <<< "$out" && pass "exit 1 and the file is named" || fail "corrupt rc=$rc: $out"
! grep -q '^proj-a/old2.jsonl	' "$DEST/ledger.tsv" && [ ! -e "$DEST/proj-a/old2.jsonl.zst" ] && pass "not in the ledger, no archive file" || fail "corrupt copy was kept"
[ -z "$(find "$DEST" -name '*.partial*')" ] && pass "no partial file left behind" || fail "partial file left behind"
[ "$(ledger_rows)" -eq 4 ] && pass "the other 4 were still copied" || fail "ledger rows $(ledger_rows)"
out="$(run --source "$SRC" --dest "$DEST")"; rc=$?
[ "$rc" -eq 0 ] && grep -q 'copied proj-a/old2.jsonl' <<< "$out" && pass "next run copies it correctly" || fail "retry rc=$rc: $out"

echo "== a file that changes while copying is left for the next run"
build_store
out="$(SHIM_TOUCH=old3 run --source "$SRC" --dest "$DEST")"; rc=$?
[ "$rc" -eq 3 ] && grep -q 'PARTIAL, run again' <<< "$out" && pass "reported as partial, exit 3" || fail "changed file not reported as partial (rc=$rc)"
grep -q 'CHANGED proj-a/old3.jsonl' <<< "$out" && ! grep -q '^proj-a/old3.jsonl	' "$DEST/ledger.tsv" && [ ! -e "$DEST/proj-a/old3.jsonl.zst" ] && pass "not recorded" || fail "recorded a file that changed mid-copy: $out"

echo "== two runs at once never put each other's half-written copy in place"
rm -rf "$SRC" "$DEST"
mk proj-a/old1.jsonl 60
out="$(HIMMEL_TMP_ROOT="$WORK" SHIM_RIVAL="$WORK/rival" SHIM_TOOL="$TOOL" SHIM_SRC="$SRC" SHIM_DEST="$DEST" run --source "$SRC" --dest "$DEST")"; rc=$?
[ -d "$WORK/rival" ] && pass "a second run started while the first held its copy" || fail "the second run never started: $out"
[ "$rc" -eq 0 ] && "$REAL_ZSTD" -dc "$DEST/proj-a/old1.jsonl.zst" 2>/dev/null | cmp -s - "$SRC/proj-a/old1.jsonl" && pass "the copy put in place holds the source bytes" || fail "a broken copy was put in place (rc=$rc): $out"

echo "== what a stopped run left behind goes after a day"
: > "$DEST/proj-a/gone.jsonl.zst.partial.111"
days_ago 3 "$DEST/proj-a/gone.jsonl.zst.partial.111"
: > "$DEST/proj-a/live.jsonl.zst.partial.222"
out="$(run --source "$SRC" --dest "$DEST")"
[ ! -e "$DEST/proj-a/gone.jsonl.zst.partial.111" ] && pass "an old leftover is removed" || fail "the old leftover stays: $out"
[ -e "$DEST/proj-a/live.jsonl.zst.partial.222" ] && pass "a fresh temporary file is left alone" || fail "removed a fresh temporary file"

CSRC="$WORK/codex"
CDEST="$WORK/codex-archive"
mkc() {
    mkdir -p "$CSRC/$(dirname "$1")"
    awk -v f="$1" 'BEGIN { for (i = 0; i < 200; i++) printf "{\"n\":%d,\"file\":\"%s\"}\n", i, f }' > "$CSRC/$1"
    days_ago "$2" "$CSRC/$1"
}
mkcz() { mkc "$1" "$2"; "$REAL_ZSTD" -q --rm "$CSRC/$1" -o "$CSRC/$1.zst" && days_ago "$2" "$CSRC/$1.zst"; }
build_codex() {
    rm -rf "$CSRC" "$CDEST"
    mkc rollout-2026-10-01T10-00-00-aaaa.jsonl 60
    mkcz rollout-2026-10-02T10-00-00-bbbb.jsonl 60
    mkc 2026/10/03/rollout-2026-10-03T10-00-00-cccc.jsonl 60
    mkcz 2026/10/04/rollout-2026-10-04T10-00-00-dddd.jsonl 60
    mkc rollout-2026-12-01T10-00-00-eeee.jsonl 3
    mkcz rollout-2026-12-02T10-00-00-ffff.jsonl 3
    printf 'not a session\n' > "$CSRC/notes.txt"
    days_ago 60 "$CSRC/notes.txt"
}

echo "== codex: compressed and top-level files are copied"
build_codex
cbefore="$(snapshot "$CSRC")" || exit 1
out="$(run --kind codex --source "$CSRC" --dest "$CDEST")"; rc=$?
[ "$rc" -eq 0 ] && pass "codex run exits 0" || fail "codex run rc=$rc: $out"
ok=1
for rel in rollout-2026-10-01T10-00-00-aaaa rollout-2026-10-02T10-00-00-bbbb 2026/10/03/rollout-2026-10-03T10-00-00-cccc 2026/10/04/rollout-2026-10-04T10-00-00-dddd; do
    z="$CDEST/$rel.jsonl.zst"
    [ -f "$z" ] && "$REAL_ZSTD" -t -q "$z" && grep -q "\"file\":\"$rel.jsonl\"" < <("$REAL_ZSTD" -dc "$z") || { ok=0; echo "    bad copy: $rel"; }
done
[ "$ok" -eq 1 ] && pass "plain and compressed, top-level and nested, each passes zstd -t" || fail "a codex copy is wrong"
cmp -s "$CSRC/rollout-2026-10-02T10-00-00-bbbb.jsonl.zst" "$CDEST/rollout-2026-10-02T10-00-00-bbbb.jsonl.zst" && pass "a .jsonl.zst is copied byte for byte" || fail "compressed file was re-encoded"
[ ! -e "$CDEST/rollout-2026-12-01T10-00-00-eeee.jsonl.zst" ] && [ ! -e "$CDEST/rollout-2026-12-02T10-00-00-ffff.jsonl.zst" ] && pass "recent sessions skipped by the age rule" || fail "copied a recent session"
[ ! -e "$CDEST/notes.txt.zst" ] && pass "non-session file skipped" || fail "copied notes.txt"
unchanged "$cbefore" "$CSRC" && pass "codex source untouched" || fail "codex source changed"
[ "$(wc -l < "$CDEST/ledger.tsv" | tr -d ' ')" -eq 4 ] && pass "ledger holds the 4 sessions" || fail "codex ledger rows wrong"

echo "== codex: a rename from .jsonl to .jsonl.zst is the same session"
rows="$(wc -l < "$CDEST/ledger.tsv" | tr -d ' ')"
"$REAL_ZSTD" -q "$CSRC/rollout-2026-10-01T10-00-00-aaaa.jsonl" -o "$CSRC/rollout-2026-10-01T10-00-00-aaaa.jsonl.zst"
touch -r "$CSRC/rollout-2026-10-01T10-00-00-aaaa.jsonl" "$CSRC/rollout-2026-10-01T10-00-00-aaaa.jsonl.zst"
rm -f "$CSRC/rollout-2026-10-01T10-00-00-aaaa.jsonl"
out="$(run --kind codex --source "$CSRC" --dest "$CDEST")"; rc=$?
[ "$rc" -eq 0 ] && grep -q 'nothing to copy' <<< "$out" && [ "$(wc -l < "$CDEST/ledger.tsv" | tr -d ' ')" -eq "$rows" ] && pass "renamed session not copied again" || fail "rename copied again (rc=$rc): $out"

echo "== codex: a session copied as .jsonl, then updated and compressed, is copied again"
build_codex
a="rollout-2026-10-01T10-00-00-aaaa"
out="$(run --kind codex --source "$CSRC" --dest "$CDEST")"; rc=$?
[ "$rc" -eq 0 ] && "$REAL_ZSTD" -t -q "$CDEST/$a.jsonl.zst" || fail "setup: the first copy failed (rc=$rc): $out"
grep -q late < <("$REAL_ZSTD" -dc "$CDEST/$a.jsonl.zst") && fail "setup: late turn already archived"
printf '{"n":999,"late":"appended turn"}\n' >> "$CSRC/$a.jsonl"
"$REAL_ZSTD" -q --rm "$CSRC/$a.jsonl" -o "$CSRC/$a.jsonl.zst"
days_ago 50 "$CSRC/$a.jsonl.zst"
out="$(run --kind codex --source "$CSRC" --dest "$CDEST")"; rc=$?
[ "$rc" -eq 0 ] && grep -q "copied $a.jsonl.zst" <<< "$out" && cmp -s "$CSRC/$a.jsonl.zst" "$CDEST/$a.jsonl.zst" && grep -q late < <("$REAL_ZSTD" -dc "$CDEST/$a.jsonl.zst") && pass "the updated .zst replaced the older shorter copy" || fail "updated zst not re-copied (rc=$rc): $out"
out="$(run --kind codex --source "$CSRC" --dest "$CDEST")"
grep -q 'nothing to copy' <<< "$out" && pass "and then it is stable" || fail "re-copied again: $out"

echo "== codex: a session present as .jsonl and as .jsonl.zst is copied from the newer one"
build_codex
printf '{"n":999,"late":"appended turn"}\n' >> "$CSRC/$a.jsonl"
"$REAL_ZSTD" -q "$CSRC/$a.jsonl" -o "$CSRC/$a.jsonl.zst"
mkc "$a.jsonl" 60
days_ago 50 "$CSRC/$a.jsonl.zst"
out="$(run --kind codex --source "$CSRC" --dest "$CDEST")"; rc=$?
[ "$rc" -eq 0 ] && grep -q late < <("$REAL_ZSTD" -dc "$CDEST/$a.jsonl.zst") && pass "the newer file wins" || fail "the older twin was copied (rc=$rc): $out"
out="$(run --kind codex --source "$CSRC" --dest "$CDEST")"
grep -q 'nothing to copy' <<< "$out" && pass "and the two files do not take turns" || fail "copied again: $out"

echo "== codex: a corrupt .zst is refused and named"
build_codex
printf 'not a zstd stream' > "$CSRC/rollout-2026-10-02T10-00-00-bbbb.jsonl.zst"
days_ago 60 "$CSRC/rollout-2026-10-02T10-00-00-bbbb.jsonl.zst"
out="$(run --kind codex --source "$CSRC" --dest "$CDEST")"; rc=$?
[ "$rc" -eq 1 ] && grep -q 'REFUSED rollout-2026-10-02T10-00-00-bbbb.jsonl.zst' <<< "$out" && pass "exit 1 and the file is named" || fail "corrupt zst rc=$rc: $out"
[ ! -e "$CDEST/rollout-2026-10-02T10-00-00-bbbb.jsonl.zst" ] && ! grep -q 'bbbb' "$CDEST/ledger.tsv" && [ -z "$(find "$CDEST" -name '*.partial*')" ] && pass "not copied, not recorded, no partial left" || fail "corrupt zst was kept"
[ "$(wc -l < "$CDEST/ledger.tsv" | tr -d ' ')" -eq 3 ] && pass "the other 3 were still copied" || fail "codex ledger rows wrong"

echo "== codex: the Claude layout rules are unchanged without --kind"
out="$(run --source "$CSRC" --dest "$WORK/claude-view")"; rc=$?
[ "$rc" -eq 0 ] && [ ! -e "$WORK/claude-view/rollout-2026-10-01T10-00-00-aaaa.jsonl.zst" ] && pass "default kind still skips top-level files" || fail "default kind changed (rc=$rc)"
out="$(run --kind nope --source "$CSRC" --dest "$WORK/x")"; rc=$?
[ "$rc" -eq 2 ] && pass "unknown --kind is a usage error" || fail "unknown kind rc=$rc"

echo "== antigravity: a live database with a write-ahead file goes through a backup"
sq() { "$REAL_SQLITE" -init /dev/null "$@"; }
REAL_SQLITE="$(command -v sqlite3)"; export REAL_SQLITE
cat > "$WORK/shim/sqlite3" <<'SHIM'
#!/usr/bin/env bash
"$REAL_SQLITE" "$@"; rc=$?
case "$*" in *.backup*) [ -z "${SHIM_WRITE:-}" ] || touch "$SHIM_WRITE" ;; esac
exit "$rc"
SHIM
chmod +x "$WORK/shim/sqlite3"
export SHIM_WRITE=
ASRC="$WORK/agy"
ADEST="$WORK/agy-archive"
rm -rf "$ASRC" "$ADEST"
mkdir -p "$ASRC"
cat > "$WORK/hold-db.py" <<'PY'
import os, sqlite3, sys, time
path, ready, stop = sys.argv[1:4]
c = sqlite3.connect(path)
c.execute("PRAGMA journal_mode=WAL")
c.execute("CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)")
c.executemany("INSERT INTO t (v) VALUES (?)", [("base %d" % i,) for i in range(10)])
c.commit()
c.execute("PRAGMA wal_checkpoint(TRUNCATE)")
c.execute("PRAGMA wal_autocheckpoint=0")
c.executemany("INSERT INTO t (v) VALUES (?)", [("live %d" % i,) for i in range(100)])
c.commit()
open(ready, "w").close()
end = time.time() + 120
while not os.path.exists(stop) and time.time() < end:
    time.sleep(0.1)
c.close()
PY
python3 -I "$WORK/hold-db.py" "$ASRC/conv-live.db" "$WORK/db-ready" "$WORK/db-stop" &
holder=$!
for _ in $(seq 1 100); do [ -e "$WORK/db-ready" ] && break; sleep 0.1; done
days_ago 60 "$ASRC/conv-live.db" "$ASRC/conv-live.db-wal" "$ASRC/conv-live.db-shm"
mkdir -p "$ASRC/old" && sqlite3 "$ASRC/old/conv-quiet.db" "CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT); INSERT INTO t (v) VALUES ('a'),('b');" && days_ago 60 "$ASRC/old/conv-quiet.db"
printf 'x\n' > "$ASRC/old/log.jsonl"; days_ago 60 "$ASRC/old/log.jsonl"
abefore="$(snapshot "$ASRC" database)" || exit 1
mkdir -p "$WORK/rc-home"; printf '.headers on\n.mode box\n' > "$WORK/rc-home/.sqliterc"
cpdir="$WORK/plain-cp"; mkdir -p "$cpdir"; cp "$ASRC/conv-live.db" "$cpdir/c.db"
[ "$(sq "$cpdir/c.db" 'SELECT count(*) FROM t' 2>/dev/null)" = "10" ] && pass "a plain cp of the live database misses the write-ahead rows" || fail "a plain cp does not hold the 10 checkpointed rows alone; the fixture is not live"
out="$(HOME="$WORK/rc-home" run --kind antigravity --source "$ASRC" --dest "$ADEST")"; rc=$?
[ "$rc" -eq 0 ] && pass "antigravity run exits 0, also with a personal .sqliterc" || fail "antigravity run rc=$rc: $out"
rm -rf "$WORK/open" && mkdir "$WORK/open"
if "$REAL_ZSTD" -t -q "$ADEST/conv-live.db.zst" && "$REAL_ZSTD" -dc "$ADEST/conv-live.db.zst" > "$WORK/open/c.db"; then
    [ "$(sq "$WORK/open/c.db" 'SELECT count(*) FROM t')" = "110" ] && [ "$(sq "$WORK/open/c.db" 'PRAGMA integrity_check')" = "ok" ] && pass "the copy opens and returns all 110 rows" || fail "backup copy row count wrong"
else
    fail "no valid compressed backup of the live database"
fi
"$REAL_ZSTD" -dc "$ADEST/old/conv-quiet.db.zst" > "$WORK/open/q.db" 2>/dev/null && [ "$(sq "$WORK/open/q.db" 'SELECT count(*) FROM t')" = "2" ] && pass "a nested quiet database is copied too" || fail "quiet database missing"
[ ! -e "$ADEST/conv-live.db-wal.zst" ] && [ ! -e "$ADEST/conv-live.db-shm.zst" ] && [ ! -e "$ADEST/old/log.jsonl.zst" ] && pass "write-ahead files and logs are not copied on their own" || fail "copied a side file"
unchanged "$abefore" "$ASRC" database && pass "antigravity source untouched" || fail "antigravity source changed"
rows="$(wc -l < "$ADEST/ledger.tsv" | tr -d ' ')"
out="$(run --kind antigravity --source "$ASRC" --dest "$ADEST")"
grep -q 'nothing to copy' <<< "$out" && [ "$(wc -l < "$ADEST/ledger.tsv" | tr -d ' ')" -eq "$rows" ] && pass "second run copies nothing" || fail "second antigravity run copied: $out"
touch "$WORK/db-stop"; wait "$holder"

echo "== antigravity: a closed database in write-ahead mode is copied without a new file beside it"
rm -rf "$ASRC" "$ADEST"; mkdir -p "$ASRC"
q="$ASRC/closed 100% #1?.db"
sq "$q" "PRAGMA journal_mode=WAL; CREATE TABLE t (v TEXT); INSERT INTO t VALUES ('a'),('b'),('c');" >/dev/null
rm -f -- "$q-wal" "$q-shm"
days_ago 60 "$q"
abefore="$(snapshot "$ASRC")" || exit 1
out="$(run --kind antigravity --source "$ASRC" --dest "$ADEST")"; rc=$?
"$REAL_ZSTD" -dc "$ADEST/closed 100% #1?.db.zst" > "$WORK/open/w.db" 2>/dev/null
[ "$rc" -eq 0 ] && [ "$(sq "$WORK/open/w.db" 'SELECT count(*) FROM t')" = 3 ] && pass "the copy holds its 3 rows" || fail "closed database rc=$rc: $out"
unchanged "$abefore" "$ASRC" && pass "no -wal or -shm file appears beside it" || fail "the source folder changed: $(ls -A "$ASRC")"

echo "== antigravity: a database written to during the copy waits for the next run"
rm -rf "$ADEST"
out="$(SHIM_WRITE="$q" run --kind antigravity --source "$ASRC" --dest "$ADEST")"; rc=$?
[ "$rc" -eq 3 ] && grep -q 'CHANGED closed' <<< "$out" && [ -z "$(find "$ADEST" -name '*.zst')" ] && [ ! -s "$ADEST/ledger.tsv" ] && pass "a new turn in the database: not copied, not recorded, exit 3" || fail "changed database rc=$rc: $out"
days_ago 60 "$q"
out="$(SHIM_WRITE="$q-wal" run --kind antigravity --source "$ASRC" --dest "$ADEST")"; rc=$?
[ "$rc" -eq 3 ] && [ ! -s "$ADEST/ledger.tsv" ] && pass "a new turn in the write-ahead file: the same" || fail "changed write-ahead file rc=$rc: $out"
out="$(run --kind antigravity --source "$ASRC" --dest "$ADEST")"; rc=$?
[ "$rc" -eq 0 ] && grep -q 'nothing to copy' <<< "$out" && pass "an old database with a fresh write-ahead file is too young to copy" || fail "copied a database in use: $out"

echo "== antigravity: a database left in the middle of a write is refused and named"
rm -rf "$ASRC" "$ADEST"; mkdir -p "$ASRC" "$WORK/torn"
cat > "$WORK/torn.py" <<'PY'
import shutil, sqlite3, sys
live, store = sys.argv[1:3]
c = sqlite3.connect(live, isolation_level=None)
c.execute("PRAGMA journal_mode=DELETE")
c.execute("CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)")
c.executemany("INSERT INTO t (v) VALUES (?)", [("kept " + "x" * 900,) for i in range(200)])
c.execute("PRAGMA cache_size=2")
c.execute("BEGIN")
c.execute("UPDATE t SET v = 'half ' || v")
for end in ("", "-journal"):
    shutil.copyfile(live + end, store + end)
c.execute("ROLLBACK")
PY
python3 -I "$WORK/torn.py" "$WORK/torn/t.db" "$ASRC/torn.db" || fail "setup: no torn database"
days_ago 60 "$ASRC/torn.db" "$ASRC/torn.db-journal"
[ "$(sq "file:$ASRC/torn.db?immutable=1" "SELECT count(*) > 0 FROM t WHERE v LIKE 'half %'" 2>/dev/null)" = 1 ] && pass "without its journal the database shows rows that were never committed" || fail "the fixture holds no uncommitted row"
abefore="$(snapshot "$ASRC")" || exit 1
out="$(run --kind antigravity --source "$ASRC" --dest "$ADEST")"; rc=$?
[ "$rc" -eq 1 ] && grep -q 'FAILED torn.db' <<< "$out" && [ ! -e "$ADEST/torn.db.zst" ] && [ ! -s "$ADEST/ledger.tsv" ] && unchanged "$abefore" "$ASRC" && pass "refused, named, not copied, and the source is as it was" || fail "torn database rc=$rc: $out"

echo "== antigravity: a database that will not open is refused and named"
rm -rf "$ASRC" "$ADEST"; mkdir -p "$ASRC"
printf 'this is not a database' > "$ASRC/broken.db"; days_ago 60 "$ASRC/broken.db"
out="$(run --kind antigravity --source "$ASRC" --dest "$ADEST")"; rc=$?
[ "$rc" -eq 1 ] && grep -q 'FAILED broken.db' <<< "$out" && [ ! -e "$ADEST/broken.db.zst" ] && pass "refused, named, not copied" || fail "broken db rc=$rc: $out"

echo "== no model or network use"
guard_hits() { grep -v '^ *#' | grep -v -e 'lib/claude-config-dir.sh' | sed -E -e 's/^usage[(][)] [{] echo "Usage: [^"$`]*" >&2; exit 2; [}]$//' -e 's/"[$]KIND" (=|!=) [a-z]+//g' -e 's/^KIND=[a-z]+//' -e 's/^case "[$]KIND" in claude[|]codex[|]antigravity[)]//' -e 's/^ *(claude|codex)[)]//' -e 's#[.]codex/sessions##g' | grep -E '\b(curl|wget|ssh|scp|nc|ncat|claude|codex|gemini|openrouter)\b'; }
names="$(guard_hits < "$TOOL")"
if [ -n "$names" ]; then fail "script names a network or model tool: $names"; else pass "script names no network or model tool"; fi
missed=""
# shellcheck disable=SC2016 # the shapes are literal script text, never expanded
for shape in 'curl x' 'if curl x; then' 'elif curl x; then' 'while curl x; do' 'until curl x; do' '! curl x' 'else curl x' 'exec curl x' 'command curl x' 'timeout 5 curl x' 'x | codex exec' 'a && claude -p' '$(wget x)' '`ssh h`' '/usr/bin/curl -s "$u"' '"curl" -s x' 'x=$(curl)' 'curl;' 'wget|sh'; do
    [ -n "$(printf '%s\n' "    $shape" | guard_hits)" ] || missed="$missed [$shape]"
done
# shellcheck disable=SC2016 # the shapes are literal script text, never expanded
for shape in 'usage() { echo "Usage: x" >&2; curl x; exit 2; }' 'usage() { echo "Usage: $(curl x)" >&2; exit 2; }' 'x claude|codex|antigravity'; do
    [ -n "$(printf '%s\n' "$shape" | guard_hits)" ] || missed="$missed [$shape]"
done
[ -z "$missed" ] && pass "the guard check catches every command position" || fail "the guard check misses:$missed"
# shellcheck disable=SC2016 # literal script text, never expanded
[ -z "$(guard_hits <<< 'src="$HOME/.codex/sessions"')" ] && pass "a directory name is not a command" || fail "directory name flagged"

echo
if [ "$failures" -eq 0 ]; then echo "ALL PASS"; exit 0; fi
echo "$failures FAILED"
exit 1
