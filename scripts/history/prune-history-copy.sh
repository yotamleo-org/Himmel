#!/usr/bin/env bash
# prune-history-copy.sh - remove compressed transcript copies older than N days from a transcript-archive.sh archive. Usage: prune-history-copy.sh --dest <archive-dir> [--days <n>, default 180] [--max-files <n>] [--apply]
# DRY RUN unless --apply. Touches only *.zst inside the archive folder, never the transcript store or a harness setting; age is the ledger.tsv date else the copy mtime; a prune-manifest.tsv row (path, sha256, original_date, removed_at) is written BEFORE each removal, and a failed write keeps the file; no model call, no network call.
# Exit: 0 done or archive not configured; 1 a removal failed or a symlink escaping the archive was refused (also on a capped run); 2 usage error, refused destination, unscannable archive or lock held; 3 --max-files reached with more left and nothing failed, run again.
set -uo pipefail
set -f
umask 077

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 2
. "$HERE/../lib/claude-config-dir.sh" || exit 2
. "$HERE/../lib/himmel-tmp.sh" || exit 2

DEST="${HIMMEL_HISTORY_ARCHIVE_DIR:-}"
DAYS="${HIMMEL_HISTORY_PRUNE_DAYS:-180}"
MAX=""
APPLY=0

usage() { echo "Usage: prune-history-copy.sh --dest <archive-dir> [--days <n>] [--max-files <n>] [--apply]" >&2; exit 2; }
die() { echo "prune-history-copy: $1" >&2; exit 2; }
is_pos_int() { case "$1" in ''|*[!0-9]*|0*) return 1 ;; esac; }
needs_value() { [ "$1" -ge 2 ] && case "$2" in ''|-*) return 1 ;; esac; }

while [ $# -gt 0 ]; do
    case "$1" in
        --dest) needs_value $# "${2:-}" || usage; DEST="$2"; shift 2 ;;
        --days) needs_value $# "${2:-}" || usage; DAYS="$2"; shift 2 ;;
        --max-files) needs_value $# "${2:-}" || usage; MAX="$2"; shift 2 ;;
        --apply) APPLY=1; shift ;;
        --dry-run) APPLY=0; shift ;;
        *) usage ;;
    esac
done

if [ -z "$DEST" ] || [ ! -e "$DEST" ]; then
    echo "not configured: no archive folder at '${DEST:-<unset>}'; nothing to prune"
    exit 0
fi
is_pos_int "$DAYS" && [ "${#DAYS}" -le 5 ] || die "--days needs a whole number of days, 1 to 99999"
[ -z "$MAX" ] || is_pos_int "$MAX" || die "--max-files needs a whole number, 1 or more"
case "/$DEST/" in
    */../*) die "--dest must not contain .." ;;
esac
[ -d "$DEST" ] || die "archive path is not a folder: $DEST"
DEST="$(cd -P "$DEST" && pwd)" || die "cannot resolve the archive folder"

HOME_REAL="$(cd -P "$HOME" 2>/dev/null && pwd)" || HOME_REAL="$HOME"
[ "$DEST" != "/" ] && [ "$DEST" != "$HOME_REAL" ] || die "refusing $DEST: not an archive folder"
HARNESS="$(claude_config_dir)"
HARNESS="$(cd -P "$HARNESS" 2>/dev/null && pwd)" || HARNESS="$(claude_config_dir)"
case "$HARNESS/" in
    "$DEST"/*) die "refusing $DEST: it is, or holds, the harness config folder" ;;
esac
case "$DEST/" in
    "$HARNESS"/projects/*) die "refusing $DEST: it is the harness transcript folder" ;;
esac
LEDGER="$DEST/ledger.tsv"
MANIFEST="$DEST/prune-manifest.tsv"
STATE="$DEST/prune-state.tsv"
LOCK="$DEST/.prune.lock"
[ -f "$LEDGER" ] && [ ! -L "$LEDGER" ] || die "$DEST has no ledger.tsv (or it is a symbolic link): not a transcript-archive folder"
[ ! -L "$MANIFEST" ] || die "$MANIFEST is a symbolic link; remove it first"
[ ! -L "$STATE" ] || die "$STATE is a symbolic link; remove it first"

if stat -c '%s %Y' "$HERE" >/dev/null 2>&1; then # gnu-ok: BSD stat is the else branch
    stat_fields() { stat -c '%s %Y' "$1"; } # gnu-ok: BSD stat is the else branch
else
    stat_fields() { stat -f '%z %m' "$1"; }
fi
if command -v sha256sum >/dev/null 2>&1; then
    sha256_of() { sha256sum -- "$1" | awk '{ print $1 }'; }
else
    sha256_of() { shasum -a 256 -- "$1" | awk '{ print $1 }'; }
fi
human() {
    awk -v b="$1" 'BEGIN { split("B KB MB GB TB", u, " "); i = 1; while (b >= 1024 && i < 5) { b /= 1024; i++ } printf (i == 1 ? "%d %s" : "%.1f %s"), b, u[i] }'
}

resolve_link() {
    local p="$1" n=0 t d
    while [ -L "$p" ]; do
        n=$((n + 1)); [ "$n" -le 40 ] || return 1
        t="$(readlink "$p")" || return 1
        case "$t" in /*) p="$t" ;; *) p="$(dirname "$p")/$t" ;; esac
    done
    if [ -d "$p" ]; then
        (cd -P "$p" && pwd)
    else
        d="$(cd -P "$(dirname "$p")" 2>/dev/null && pwd)" || return 1
        [ -e "$p" ] || return 1
        printf '%s/%s\n' "$d" "$(basename "$p")"
    fi
}

ROOT="$(himmel_tmp_root 2>/dev/null)" || ROOT="${TMPDIR:-}"
[ -n "$ROOT" ] || die "no scratch root"
mkdir -p "$ROOT" || die "cannot create scratch root"
SCRATCH="$(mktemp -d "$ROOT/prune-history.XXXXXX")" || die "cannot create scratch folder" # prim-ok: scratch root comes from himmel_tmp_root, not RAM
HAVE_LOCK=0
trap 'rm -rf "$SCRATCH"; [ "$HAVE_LOCK" -eq 0 ] || rm -rf "$LOCK"' EXIT

if [ "$APPLY" -eq 1 ]; then
    # shellcheck source=../lib/flock.sh
    . "$HERE/../lib/flock.sh" || die "cannot load the archive mutex"
    [ -n "$HIMMEL_FLOCK_BIN" ] || die "archive mutex is unavailable"
    exec 9<"$DEST" || die "cannot open the archive mutex for $DEST"
    himmel_flock -n -E 4 9
    lock_rc=$?
    [ "$lock_rc" -ne 4 ] || die "another prune run holds $LOCK"
    [ "$lock_rc" -eq 0 ] || die "cannot lock the archive $DEST"
    if [ -e "$LOCK" ] || ! mkdir "$LOCK" 2>/dev/null; then # prim-ok: retain the PID record for live and stale locks from older runs
        holder="$(cat "$LOCK/pid" 2>/dev/null)"
        [ -n "$holder" ] || { sleep 1; holder="$(cat "$LOCK/pid" 2>/dev/null)"; }
        if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
            die "another prune run (pid $holder) holds $LOCK"
        fi
        rm -rf "$LOCK"
        mkdir "$LOCK" 2>/dev/null || die "cannot create the owner directory $LOCK" # prim-ok: the archive directory mutex is already held
    fi
    HAVE_LOCK=1
    printf '%s\n' "$$" > "$LOCK/pid" || die "cannot write the lock owner"
fi

NOW="$(date +%s)"
CUT=$((NOW - DAYS * 86400))

awk -F'\t' 'NF >= 4 { last[$1] = $3 } END { for (k in last) print k "\t" last[k] }' "$LEDGER" > "$SCRATCH/ledger-dates.tsv" || die "cannot read the ledger"

refused=0
find -P "$DEST" -type l -print0 > "$SCRATCH/links.z" || die "cannot scan the archive for symbolic links"
find -P "$DEST" -type f -name '*.zst' -print0 > "$SCRATCH/found.z" || die "cannot scan the archive folder"
sort -z "$SCRATCH/found.z" > "$SCRATCH/sorted.z" || die "cannot sort the file list"
while IFS= read -r -d '' l; do
    target="$(resolve_link "$l")" || target=""
    case "$target/" in
        "$DEST"/*) echo "SKIPPED ${l#"$DEST"/}: symbolic link inside the archive, never followed or removed" ;;
        *) refused=$((refused + 1)); echo "REFUSED ${l#"$DEST"/}: symbolic link leaves the archive folder; not touched" ;;
    esac
done < "$SCRATCH/links.z"

: > "$SCRATCH/all.tsv"
n_all=0
skipped_name=0
while IFS= read -r -d '' f; do
    rel="${f#"$DEST"/}"
    case "$rel" in
        *$'\t'*|*$'\n'*) skipped_name=$((skipped_name + 1)); continue ;;
    esac
    fields="$(stat_fields "$f")" || continue
    size="${fields% *}"
    mtime="${fields#* }"
    key="${rel%.zst}"
    ldate="$(awk -F'\t' -v k="$key" '$1 == k { print $2; exit }' "$SCRATCH/ledger-dates.tsv")"
    case "$ldate" in
        ''|*[!0-9]*) odate="$mtime"; src="copy-mtime" ;;
        *) odate="$ldate"; src="ledger" ;;
    esac
    printf '%s\t%s\t%s\t%s\n' "$odate" "$rel" "$size" "$src" >> "$SCRATCH/all.tsv" || die "cannot write the scratch list"
    n_all=$((n_all + 1))
done < "$SCRATCH/sorted.z"

awk -F'\t' -v cut="$CUT" '$1 < cut' "$SCRATCH/all.tsv" | sort -t$'\t' -k1,1n -k2,2 > "$SCRATCH/cand.tsv" || die "cannot build the list"
ELIGIBLE="$(wc -l < "$SCRATCH/cand.tsv" | tr -d ' ')"
elig_bytes="$(awk -F'\t' '{ s += $3 } END { print s + 0 }' "$SCRATCH/cand.tsv")"
echo "archive $DEST: $n_all compressed copies, $ELIGIBLE older than $DAYS days ($(human "$elig_bytes"))"
[ "$skipped_name" -eq 0 ] || echo "skipped $skipped_name file(s) whose name holds a tab or newline"

if [ -n "$MAX" ] && [ "$ELIGIBLE" -gt "$MAX" ]; then
    head -n "$MAX" "$SCRATCH/cand.tsv" > "$SCRATCH/batch.tsv" || die "cannot write the batch list"
else
    cp "$SCRATCH/cand.tsv" "$SCRATCH/batch.tsv" || die "cannot write the batch list"
fi
BATCH="$(wc -l < "$SCRATCH/batch.tsv" | tr -d ' ')"
REMAINING=$((ELIGIBLE - BATCH))

age_of() { echo $(((NOW - $1) / 86400)); }

if [ "$APPLY" -eq 0 ]; then
    while IFS=$'\t' read -r odate rel size src; do
        echo "would remove $rel  age $(age_of "$odate") days  $(human "$size")  (date from $src)"
    done < "$SCRATCH/batch.tsv"
    b_bytes="$(awk -F'\t' '{ s += $3 } END { print s + 0 }' "$SCRATCH/batch.tsv")"
    echo "total: $BATCH file(s), $(human "$b_bytes") would be removed; $REMAINING more eligible beyond --max-files"
    echo "dry run: nothing was removed or written; add --apply to remove"
    [ "$refused" -eq 0 ] || exit 1
    exit 0
fi

removed=0
failed=0
rm_bytes=0
i=0
while IFS=$'\t' read -r odate rel size src; do
    i=$((i + 1))
    f="$DEST/$rel"
    d="$(cd -P "$(dirname "$f")" 2>/dev/null && pwd)" || { echo "[$i/$BATCH] FAILED $rel: cannot resolve its folder"; failed=$((failed + 1)); continue; }
    case "$d/" in
        "$DEST"/*) ;;
        *) echo "[$i/$BATCH] REFUSED $rel: resolves outside the archive folder"; refused=$((refused + 1)); continue ;;
    esac
    if [ -L "$f" ] || [ ! -f "$f" ]; then
        echo "[$i/$BATCH] SKIPPED $rel: no longer a plain file"
        continue
    fi
    sum="$(sha256_of "$f")" || sum=""
    if [ -z "$sum" ]; then
        echo "[$i/$BATCH] FAILED $rel: cannot hash it, left in place"; failed=$((failed + 1)); continue
    fi
    if ! printf '%s\t%s\t%s\t%s\n' "$rel" "$sum" "$odate" "$NOW" 2>/dev/null >> "$MANIFEST"; then
        echo "[$i/$BATCH] FAILED $rel: cannot write the manifest row, left in place"; failed=$((failed + 1)); continue
    fi
    if rm -f -- "$f"; then
        removed=$((removed + 1)); rm_bytes=$((rm_bytes + size))
        echo "[$i/$BATCH] removed $rel (age $(age_of "$odate") days, date from $src)"
    else
        echo "[$i/$BATCH] FAILED $rel: remove failed (manifest row already written)"; failed=$((failed + 1))
    fi
done < "$SCRATCH/batch.tsv"

echo "removed $removed this run ($(human "$rm_bytes")), $failed failed, $refused refused"
left=$((REMAINING + failed))
STATE_TMP="$(mktemp "$DEST/.prune-state.XXXXXX")" && { printf 'updated_at\tdays\tmax_files\tremoved_this_run\tremaining\n'; printf '%s\t%s\t%s\t%s\t%s\n' "$NOW" "$DAYS" "${MAX:-0}" "$removed" "$left"; } > "$STATE_TMP" && mv -f -- "$STATE_TMP" "$STATE" || echo "WARNING: cannot save $STATE" # prim-ok: the temp file sits beside the state file so mv stays one atomic rename
if [ "$REMAINING" -gt 0 ]; then
    if [ "$failed" -gt 0 ] || [ "$refused" -gt 0 ]; then
        echo "NOT CLEAN: $REMAINING more eligible, but $failed failed and $refused refused above; fix those first (exit 1)"
        exit 1
    fi
    echo "PARTIAL: $REMAINING more eligible, run again"
    exit 3
fi
[ "$failed" -eq 0 ] && [ "$refused" -eq 0 ] || exit 1
echo "done"
exit 0
