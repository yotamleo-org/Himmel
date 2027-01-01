#!/usr/bin/env bash
# Suite for scripts/history/prune-history-copy.sh, on synthetic archives only.
# Promise: a prune that removes without --apply, removes a young or foreign file, removes before its manifest row exists, or touches anything outside the archive folder breaks one of these cases.
# shellcheck disable=SC2015  # `A && pass || fail`: pass() cannot fail
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TOOL="$HERE/prune-history-copy.sh"
. "$HERE/../lib/himmel-tmp.sh" || exit 1
failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

ROOT="$(himmel_tmp_root)" || exit 1
mkdir -p "$ROOT" || exit 1
WORK="$(mktemp -d "$ROOT/test-prune-history-copy.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HIMMEL_TMP_ROOT="$ROOT"
unset HIMMEL_HISTORY_ARCHIVE_DIR HIMMEL_HISTORY_PRUNE_DAYS

export HOME="$WORK/home"
export CLAUDE_CONFIG_DIR="$WORK/cfg"
mkdir -p "$HOME" "$CLAUDE_CONFIG_DIR/projects/proj"
printf '{"cleanupPeriodDays":30}\n' > "$CLAUDE_CONFIG_DIR/settings.json"
printf 'real transcript\n' > "$CLAUDE_CONFIG_DIR/projects/proj/live.jsonl"
printf '{"theme":"x"}\n' > "$HOME/settings.json"

ARC="$WORK/archive"
OUT="$WORK/outside"
NOWE="$(date +%s)"

if sha256sum /dev/null >/dev/null 2>&1; then
    sha() { sha256sum "$@"; }
else
    sha() { shasum -a 256 "$@"; }
fi
if stat -c '%Y' "$WORK" >/dev/null 2>&1; then # gnu-ok: BSD stat is the else branch
    mt() { stat -c '%Y' "$1"; } # gnu-ok: BSD stat is the else branch
else
    mt() { stat -f '%m' "$1"; }
fi

set_age() {
    local f="$1" days="$2" e ts
    e=$((NOWE - days * 86400))
    ts="$(date -r "$e" +%Y%m%d%H%M.%S 2>/dev/null || date -d "@$e" +%Y%m%d%H%M.%S)"
    touch -t "$ts" "$f"
}
mkcopy() {
    local rel="$1" copy_days="$2" ledger_days="${3:-}"
    mkdir -p "$ARC/$(dirname "$rel")"
    printf 'synthetic compressed bytes for %s\n' "$rel" > "$ARC/$rel.zst"
    set_age "$ARC/$rel.zst" "$copy_days"
    [ -z "$ledger_days" ] || printf '%s\t100\t%s\t40\n' "$rel" "$((NOWE - ledger_days * 86400))" >> "$ARC/ledger.tsv"
}
snap() {
    (cd "$1" && find . | sort && find . -type f | sort | while IFS= read -r f; do printf '%s %s ' "$f" "$(mt "$f")"; sha "$f"; done) | sha
}
build_archive() {
    rm -rf "$ARC" "$OUT"
    mkdir -p "$ARC" "$OUT"
    : > "$ARC/ledger.tsv"
    mkcopy proj-a/old1.jsonl 5 300
    mkcopy proj-a/old2.jsonl 5 200
    mkcopy proj-b/sub/old3.jsonl 5 181
    mkcopy proj-a/young1.jsonl 5 10
    mkcopy proj-b/young2.jsonl 5 179
    mkcopy proj-a/ledger-young.jsonl 400 20
    mkcopy proj-b/nolog-old.jsonl 250
    mkcopy proj-b/nolog-young.jsonl 3
    printf 'outside bytes\n' > "$OUT/old.zst"
    set_age "$OUT/old.zst" 900
    printf 'secret\n' > "$OUT/secret.zst"
    set_age "$OUT/secret.zst" 900
}

run() { bash "$TOOL" "$@" 2>&1; }
exists() { [ -e "$ARC/$1.zst" ]; }
gone() { [ ! -e "$ARC/$1.zst" ]; }
manifest_rows() { [ -f "$ARC/prune-manifest.tsv" ] && wc -l < "$ARC/prune-manifest.tsv" | tr -d ' ' || echo 0; }

CFG_BEFORE="$(snap "$CLAUDE_CONFIG_DIR")"
HOME_BEFORE="$(snap "$HOME")"

echo "== archive folder not configured"
out="$(run --dest "$WORK/no-such-archive")"; rc=$?
[ "$rc" -eq 0 ] && grep -q 'not configured' <<< "$out" && pass "missing folder: not configured, exit 0" || fail "missing folder rc=$rc: $out"
[ ! -e "$WORK/no-such-archive" ] && pass "nothing created" || fail "created the missing folder"
out="$(run)"; rc=$?
[ "$rc" -eq 0 ] && grep -q 'not configured' <<< "$out" && pass "no --dest at all: not configured, exit 0" || fail "no dest rc=$rc: $out"
out="$(run --apply --dest "$WORK/no-such-archive")"; rc=$?
[ "$rc" -eq 0 ] && grep -q 'not configured' <<< "$out" && pass "--apply on a missing folder also exits 0" || fail "apply missing rc=$rc"

echo "== dry run is the default and removes nothing"
build_archive
before="$(snap "$ARC")"
out_before="$(snap "$OUT")"
out="$(run --dest "$ARC")"; rc=$?
[ "$rc" -eq 0 ] && pass "dry run exits 0" || fail "dry run rc=$rc: $out"
[ "$(snap "$ARC")" = "$before" ] && pass "archive byte-identical after the dry run" || fail "dry run changed the archive"
[ ! -e "$ARC/prune-manifest.tsv" ] && [ ! -e "$ARC/prune-state.tsv" ] && [ ! -e "$ARC/.prune.lock" ] && pass "no manifest, state or lock written" || fail "dry run wrote a file"
grep -q 'would remove proj-a/old1.jsonl.zst  age 300 days' <<< "$out" && pass "lists per-file age" || fail "no age line: $out"
grep -Eq 'would remove proj-a/old1.jsonl.zst.* [0-9]+ B ' <<< "$out" && pass "lists per-file size" || fail "no size: $out"
grep -q 'proj-a/old1.jsonl.zst.*date from ledger' <<< "$out" && grep -q 'proj-b/nolog-old.jsonl.zst.*date from copy-mtime' <<< "$out" && pass "names the date source per file" || fail "no date source: $out"
grep -q '4 file(s)' <<< "$out" && grep -q 'dry run: nothing was removed' <<< "$out" && pass "prints totals and the dry-run notice" || fail "no totals: $out"
! grep -q 'would remove proj-a/young1\|would remove proj-b/young2\|would remove proj-a/ledger-young\|would remove proj-b/nolog-young' <<< "$out" && pass "younger files not listed" || fail "listed a young file"

echo "== --days and the default"
out="$(run --dest "$ARC" --days 30)"
grep -q '5 file(s)' <<< "$out" && pass "--days 30 widens the selection" || fail "--days 30: $out"
out="$(HIMMEL_HISTORY_PRUNE_DAYS=250 run --dest "$ARC")"
grep -q 'older than 250 days' <<< "$out" && pass "the setting HIMMEL_HISTORY_PRUNE_DAYS overrides the 180 default" || fail "env days: $out"
out="$(HIMMEL_HISTORY_PRUNE_DAYS=250 run --dest "$ARC" --days 190)"
grep -q 'older than 190 days' <<< "$out" && pass "the flag beats the setting" || fail "flag precedence: $out"
grep -q 'older than 180 days' <<< "$(run --dest "$ARC")" && pass "default is 180 days" || fail "default not 180"
for bad in "--days 0" "--days x" "--days 100000" "--days 99999999999999999999" "--max-files x" "--max-files -1" "--max-files 0" "--bogus"; do
    # shellcheck disable=SC2086  # the flag and its value are meant to split
    out="$(run --dest "$ARC" $bad)"; rc=$?
    [ "$rc" -eq 2 ] && pass "refused: $bad" || fail "$bad rc=$rc"
done
[ "$(snap "$ARC")" = "$before" ] && pass "refusals changed nothing" || fail "refusals changed the archive"

echo "== --apply removes only the older files, manifest first"
out="$(run --dest "$ARC" --apply)"; rc=$?
[ "$rc" -eq 0 ] && pass "apply exits 0" || fail "apply rc=$rc: $out"
ok=1
for r in proj-a/old1.jsonl proj-a/old2.jsonl proj-b/sub/old3.jsonl proj-b/nolog-old.jsonl; do gone "$r" || { ok=0; echo "    still there: $r"; }; done
[ "$ok" -eq 1 ] && pass "the 4 older copies are gone (ledger date and copy-mtime fallback)" || fail "an older copy survived"
ok=1
for r in proj-a/young1.jsonl proj-b/young2.jsonl proj-a/ledger-young.jsonl proj-b/nolog-young.jsonl; do exists "$r" || { ok=0; echo "    removed: $r"; }; done
[ "$ok" -eq 1 ] && pass "young copies kept, including an old-mtime copy whose ledger date is young" || fail "a young copy was removed"
[ "$(manifest_rows)" -eq 4 ] && pass "one manifest row per removal" || fail "manifest rows $(manifest_rows)"
row="$(grep '^proj-a/old1.jsonl.zst	' "$ARC/prune-manifest.tsv")"
[ "$(awk -F'\t' '{ print NF }' <<< "$row")" -eq 4 ] && pass "row has 4 tab-separated fields" || fail "bad row: $row"
want_sha="$(printf 'synthetic compressed bytes for %s\n' proj-a/old1.jsonl | sha | awk '{ print $1 }')"
[ "$(cut -f2 <<< "$row")" = "$want_sha" ] && pass "row carries the sha256 of the removed file" || fail "sha mismatch: $row"
[ "$(cut -f3 <<< "$row")" -eq $((NOWE - 300 * 86400)) ] && pass "row carries the original transcript date" || fail "date field: $row"
removed_at="$(cut -f4 <<< "$row")"
[ "$removed_at" -ge "$NOWE" ] && pass "row carries removed_at" || fail "removed_at: $row"
[ -f "$ARC/ledger.tsv" ] && [ "$(wc -l < "$ARC/ledger.tsv" | tr -d ' ')" -eq 6 ] && pass "ledger left as it was" || fail "ledger changed"
[ ! -e "$ARC/.prune.lock" ] && pass "lock released" || fail "lock left behind"
[ "$(snap "$OUT")" = "$out_before" ] && pass "files outside the archive untouched" || fail "outside folder changed"
out="$(run --dest "$ARC" --apply)"; rc=$?
[ "$rc" -eq 0 ] && grep -q '0 file(s)' <<< "$(run --dest "$ARC")" && [ "$(manifest_rows)" -eq 4 ] && pass "a second apply has nothing left to do" || fail "second apply rc=$rc: $out"

echo "== a manifest row that cannot be written keeps the file"
build_archive
: > "$ARC/prune-manifest.tsv"
chmod 444 "$ARC/prune-manifest.tsv"
if [ -w "$ARC/prune-manifest.tsv" ]; then
    echo "  SKIP  manifest stays writable for this user (root); not testable here"
else
    before_ok="$(snap "$OUT")"
    out="$(run --dest "$ARC" --apply)"; rc=$?
    [ "$rc" -eq 1 ] && grep -q 'cannot write the manifest row' <<< "$out" && pass "exit 1 and the reason is named" || fail "manifest failure rc=$rc: $out"
    ok=1
    for r in proj-a/old1.jsonl proj-a/old2.jsonl proj-b/sub/old3.jsonl proj-b/nolog-old.jsonl; do exists "$r" || { ok=0; echo "    removed without a row: $r"; }; done
    [ "$ok" -eq 1 ] && pass "no file removed when its row cannot be written" || fail "removed without a manifest row"
    out="$(run --dest "$ARC" --apply --max-files 2)"; rc=$?
    [ "$rc" -eq 1 ] && grep -q 'NOT CLEAN' <<< "$out" && pass "a capped run with failed removals exits 1, not 3" || fail "stalled run rc=$rc: $out"
    [ "$(snap "$OUT")" = "$before_ok" ] && pass "outside untouched" || fail "outside changed"
    chmod 644 "$ARC/prune-manifest.tsv"
    out="$(run --dest "$ARC" --apply)"; rc=$?
    [ "$rc" -eq 0 ] && gone proj-a/old1.jsonl && [ "$(manifest_rows)" -eq 4 ] && pass "with the manifest writable the next run removes them" || fail "retry rc=$rc: $out"
fi
build_archive
ln -s "$WORK/outside/secret.zst" "$ARC/prune-manifest.tsv"
out="$(run --dest "$ARC" --apply)"; rc=$?
[ "$rc" -eq 2 ] && exists proj-a/old1.jsonl && [ "$(cat "$OUT/secret.zst")" = "secret" ] && pass "a symlinked manifest is refused, nothing removed or written through it" || fail "symlinked manifest rc=$rc: $out"

echo "== --max-files caps a run and a rerun resumes"
build_archive
out="$(run --dest "$ARC" --apply --max-files 3)"; rc=$?
[ "$rc" -eq 3 ] && grep -q 'PARTIAL' <<< "$out" && pass "cap reached with more left: PARTIAL, exit 3" || fail "capped rc=$rc: $out"
[ "$(manifest_rows)" -eq 3 ] && pass "exactly 3 removed" || fail "removed $(manifest_rows)"
gone proj-a/old1.jsonl && gone proj-b/nolog-old.jsonl && gone proj-a/old2.jsonl && exists proj-b/sub/old3.jsonl && pass "oldest first" || fail "order wrong"
grep -q '	1$' <<< "$(tail -n 1 "$ARC/prune-state.tsv")" && pass "state file records 1 remaining" || fail "state: $(cat "$ARC/prune-state.tsv" 2>/dev/null)"
out="$(run --dest "$ARC" --apply --max-files 3)"; rc=$?
[ "$rc" -eq 0 ] && grep -q 'done' <<< "$out" && pass "resume finishes, exit 0" || fail "resume rc=$rc: $out"
[ "$(manifest_rows)" -eq 4 ] && [ "$(sort "$ARC/prune-manifest.tsv" | cut -f1 | uniq -d | wc -l | tr -d ' ')" -eq 0 ] && pass "4 removed in two runs, none twice" || fail "manifest rows $(manifest_rows)"
grep -q '	0$' <<< "$(tail -n 1 "$ARC/prune-state.tsv")" && pass "state file records 0 remaining" || fail "final state"
build_archive
out="$(run --dest "$ARC" --max-files 2)"; rc=$?
[ "$rc" -eq 0 ] && grep -q '2 file(s)' <<< "$out" && grep -q '2 more eligible' <<< "$out" && pass "dry run respects the cap and still exits 0" || fail "dry cap rc=$rc: $out"

echo "== symlinks and paths that leave the archive"
build_archive
ln -s "$OUT/secret.zst" "$ARC/proj-a/escape.zst"
ln -s "$OUT" "$ARC/linkdir"
ln -s ../proj-a/young1.jsonl.zst "$ARC/proj-b/inside.zst"
out_before="$(snap "$OUT")"
out="$(run --dest "$ARC" --apply)"; rc=$?
[ "$rc" -eq 1 ] && pass "escaping symlinks: exit 1" || fail "symlink rc=$rc: $out"
grep -q 'REFUSED proj-a/escape.zst' <<< "$out" && grep -q 'REFUSED linkdir' <<< "$out" && pass "file link and folder link both refused by name" || fail "not refused: $out"
grep -q 'SKIPPED proj-b/inside.zst' <<< "$out" && pass "a link that stays inside is skipped, not followed" || fail "inside link: $out"
[ -L "$ARC/proj-a/escape.zst" ] && [ -L "$ARC/linkdir" ] && [ -L "$ARC/proj-b/inside.zst" ] && pass "no link removed" || fail "a link was removed"
[ "$(snap "$OUT")" = "$out_before" ] && [ "$(cat "$OUT/secret.zst")" = "secret" ] && [ -f "$OUT/old.zst" ] && pass "the target folder is untouched (old files in it stay)" || fail "a file outside was touched"
gone proj-a/old1.jsonl && pass "ordinary old copies were still pruned" || fail "old copy kept"
out="$(run --dest "$ARC")"; rc=$?
[ "$rc" -eq 1 ] && grep -q 'REFUSED' <<< "$out" && pass "a dry run reports the escaping link too" || fail "dry symlink rc=$rc"

echo "== refused destinations"
build_archive
sib_before="$(snap "$OUT")"
out="$(run --dest "$ARC/proj-a/../../archive" --apply)"; rc=$?
[ "$rc" -eq 2 ] && grep -q 'must not contain' <<< "$out" && pass "a .. in --dest is refused" || fail "dotdot rc=$rc"
mkdir -p "$CLAUDE_CONFIG_DIR/projects/archive"
: > "$CLAUDE_CONFIG_DIR/projects/archive/ledger.tsv"
printf 'x\n' > "$CLAUDE_CONFIG_DIR/projects/archive/old.zst"; set_age "$CLAUDE_CONFIG_DIR/projects/archive/old.zst" 900
CFG_BEFORE="$(snap "$CLAUDE_CONFIG_DIR")"
out="$(run --dest "$CLAUDE_CONFIG_DIR/projects/archive" --apply)"; rc=$?
[ "$rc" -eq 2 ] && grep -q 'harness transcript folder' <<< "$out" && [ -f "$CLAUDE_CONFIG_DIR/projects/archive/old.zst" ] && pass "a folder under the harness transcript store is refused, nothing removed" || fail "harness folder rc=$rc: $out"
ln -s "$CLAUDE_CONFIG_DIR/projects/archive" "$WORK/via-link"
out="$(run --dest "$WORK/via-link" --apply)"; rc=$?
[ "$rc" -eq 2 ] && pass "the same folder through a symlink is refused too" || fail "via link rc=$rc"
out="$(run --dest "$HOME" --apply)"; rc=$?
[ "$rc" -eq 2 ] && grep -q 'refusing .*not an archive folder' <<< "$out" && pass "the home folder is refused" || fail "home rc=$rc: $out"
out="$(run --dest /  --apply)"; rc=$?
[ "$rc" -eq 2 ] && grep -q 'refusing /: not an archive folder' <<< "$out" && pass "/ is refused" || fail "root rc=$rc: $out"
ln -s "$WORK/home" "$WORK/home-link"
out="$(HOME="$WORK/home-link/" run --dest "$WORK/home" --apply)"; rc=$?
[ "$rc" -eq 2 ] && grep -q 'refusing .*not an archive folder' <<< "$out" && pass "the home folder is refused when HOME is a symlink with a trailing slash" || fail "home via link rc=$rc: $out"
out="$(run --dest "$CLAUDE_CONFIG_DIR" --apply)"; rc=$?
[ "$rc" -eq 2 ] && grep -q 'harness config folder' <<< "$out" && pass "the harness config folder itself is refused" || fail "config dir rc=$rc: $out"
mkdir -p "$WORK/plain"; printf 'x\n' > "$WORK/plain/a.zst"; set_age "$WORK/plain/a.zst" 900
out="$(run --dest "$WORK/plain" --apply)"; rc=$?
[ "$rc" -eq 2 ] && grep -q 'no ledger.tsv' <<< "$out" && [ -f "$WORK/plain/a.zst" ] && pass "a folder without a ledger is not an archive: refused, nothing removed" || fail "no-ledger rc=$rc: $out"
printf 'x\n' > "$WORK/notadir"
out="$(run --dest "$WORK/notadir" --apply)"; rc=$?
[ "$rc" -eq 2 ] && pass "a plain file as --dest is refused" || fail "file dest rc=$rc"
[ "$(snap "$OUT")" = "$sib_before" ] && [ -f "$OUT/old.zst" ] && pass "sibling folders keep their old files" || fail "sibling touched"

echo "== one run at a time"
build_archive
sleep 30 &
holder=$!
mkdir "$ARC/.prune.lock"; printf '%s\n' "$holder" > "$ARC/.prune.lock/pid"
out="$(run --dest "$ARC" --apply)"; rc=$?
[ "$rc" -eq 2 ] && grep -q 'holds' <<< "$out" && exists proj-a/old1.jsonl && pass "a live lock holder blocks the run, nothing removed" || fail "lock rc=$rc: $out"
[ -d "$ARC/.prune.lock" ] && pass "the other run's lock is left alone" || fail "lock was deleted"
out="$(run --dest "$ARC")"; rc=$?
[ "$rc" -eq 0 ] && pass "a dry run needs no lock" || fail "dry run under lock rc=$rc"
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
out="$(run --dest "$ARC" --apply)"; rc=$?
[ "$rc" -eq 0 ] && gone proj-a/old1.jsonl && [ ! -e "$ARC/.prune.lock" ] && pass "a dead holder's lock is reclaimed" || fail "stale lock rc=$rc: $out"

build_archive
# shellcheck source=../lib/flock.sh
. "$HERE/../lib/flock.sh"
exec 9<"$ARC"
if himmel_flock -n 9; then
    out="$(
        export RACE_PRUNE_LOCK="$ARC/.prune.lock"
        # shellcheck disable=SC2329
        mkdir() {
            if [ "$#" -eq 1 ] && [ "$1" = "$RACE_PRUNE_LOCK" ]; then
                command mkdir -p "$1"
                return
            fi
            command mkdir "$@"
        }
        export -f mkdir
        run --dest "$ARC" --apply
    )"; rc=$?
    [ "$rc" -eq 2 ] && grep -q 'another prune run holds' <<< "$out" && exists proj-a/old1.jsonl && pass "the mutex stops a false mkdir winner before it writes" || fail "false mkdir rc=$rc: $out"
    [ ! -e "$ARC/.prune.lock" ] && pass "the losing writer does not create an owner record" || fail "the losing writer created an owner record"
else
    fail "the archive mutex could not be opened for the fixture"
fi
exec 9<&-

echo "== the state file is replaced, never written through a link"
build_archive
ln "$OUT/secret.zst" "$ARC/prune-state.tsv"
out="$(run --dest "$ARC" --apply)"; rc=$?
[ "$rc" -eq 0 ] && [ "$(cat "$OUT/secret.zst")" = "secret" ] && grep -q 'updated_at' "$ARC/prune-state.tsv" && pass "a hard-linked state file: the outside file is unchanged, the state is replaced" || fail "state link rc=$rc: $out"

echo "== a folder that cannot be scanned stops the run"
build_archive
chmod 000 "$ARC/proj-b"
if [ -r "$ARC/proj-b" ]; then
    echo "  SKIP  folder stays readable for this user (root); not testable here"
else
    out="$(run --dest "$ARC" --apply)"; rc=$?
    chmod 755 "$ARC/proj-b"
    [ "$rc" -eq 2 ] && grep -q 'cannot scan' <<< "$out" && exists proj-a/old1.jsonl && pass "an unreadable subfolder: exit 2, nothing removed, never a quiet exit 0" || fail "unreadable rc=$rc: $out"
fi
chmod 755 "$ARC/proj-b"

echo "== nothing outside the archive was read, removed or changed"
[ "$(snap "$CLAUDE_CONFIG_DIR")" = "$CFG_BEFORE" ] && pass "harness config dir (settings and transcript store) identical" || fail "harness dir changed"
[ "$(snap "$HOME")" = "$HOME_BEFORE" ] && pass "home folder identical, its settings file unchanged" || fail "home changed"
code="$(grep -v '^ *#' "$TOOL")"
! grep -Eq 'settings(\.local)?\.json|cleanupPeriodDays' <<< "$code" && pass "script names no settings file" || fail "script names a settings file"
! grep -Eq '\b(curl|wget|ssh|scp|nc|ncat|claude|codex|gemini|openrouter)\b' <<< "$(grep -v 'lib/claude-config-dir.sh' <<< "$code")" && pass "script names no network or model tool" || fail "script names a network or model tool"
# shellcheck disable=SC2016  # the pattern names variables literally
! grep -Eq 'rm .*(\$HOME|~|\$HARNESS|\$SRC|projects)' <<< "$code" && pass "every rm names an archive path or scratch" || fail "suspicious rm"

echo
if [ "$failures" -eq 0 ]; then echo "ALL PASS"; exit 0; fi
echo "$failures FAILED"
exit 1
