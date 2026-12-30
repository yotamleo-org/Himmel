#!/usr/bin/env bash
# transcript-archive.sh - keep a compressed copy of old session transcripts. Usage: transcript-archive.sh --dest <dir> [--kind claude|codex|antigravity] [--source <dir>] [--older-than <days>] [--budget-seconds <n>] [--dry-run]
# COPIES only: it never deletes or moves a source file and never writes a harness setting. One transcript at a time, resumable through <dest>/ledger.tsv; no model call, no network call.
# Exit: 0 done; 1 a copy failed its check or a source .jsonl.zst was corrupt and refused (not recorded, retried next run), the ledger cannot be written, or part of the store could not be read; 2 usage error, refused destination, or a scratch or ledger read/write failure before any copy; 3 budget spent or a file changed while copying, run again.
set -uo pipefail
set -f
umask 077

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 2
. "$HERE/../lib/claude-config-dir.sh" || exit 2
. "$HERE/../lib/himmel-tmp.sh" || exit 2

SRC=""
DEST=""
KIND=claude
DAYS=30
BUDGET=240
DRY=0

usage() { echo "Usage: transcript-archive.sh --dest <dir> [--kind claude|codex|antigravity] [--source <dir>] [--older-than <days>] [--budget-seconds <n>] [--dry-run]" >&2; exit 2; }
die() { echo "transcript-archive: $1" >&2; exit 2; }
is_pos_int() { case "$1" in ''|*[!0-9]*|0*) return 1 ;; esac; }
needs_value() { [ "$1" -ge 2 ] && case "$2" in ''|-*) return 1 ;; esac; }

while [ $# -gt 0 ]; do
    case "$1" in
        --source) needs_value $# "${2:-}" || usage; SRC="$2"; shift 2 ;;
        --kind) needs_value $# "${2:-}" || usage; KIND="$2"; shift 2 ;;
        --dest) needs_value $# "${2:-}" || usage; DEST="$2"; shift 2 ;;
        --older-than) needs_value $# "${2:-}" || usage; DAYS="$2"; shift 2 ;;
        --budget-seconds) needs_value $# "${2:-}" || usage; BUDGET="$2"; shift 2 ;;
        --dry-run) DRY=1; shift ;;
        *) usage ;;
    esac
done

[ -n "$DEST" ] || usage
case "$KIND" in claude|codex|antigravity) ;; *) usage ;; esac
is_pos_int "$DAYS" || die "--older-than needs a whole number of days, 1 or more"
is_pos_int "$BUDGET" || die "--budget-seconds needs a whole number, 1 or more"
command -v zstd >/dev/null 2>&1 || die "zstd is missing; install it first"
if [ "$KIND" = antigravity ]; then command -v sqlite3 >/dev/null 2>&1 || die "sqlite3 is missing; install it first"; fi
[ -n "$SRC" ] || [ "$KIND" != claude ] || SRC="$(claude_config_dir)/projects"
[ -n "$SRC" ] || die "--source is required with --kind $KIND"
[ -d "$SRC" ] || die "source is not a directory: $SRC"

real_path() {
    local p="$1" rest=""
    while [ ! -d "$p" ]; do
        rest="/$(basename "$p")$rest"
        p="$(dirname "$p")"
    done
    printf '%s%s\n' "$(cd -P "$p" && pwd)" "$rest"
}

case "/$DEST/" in
    */../*) die "--dest must not contain .." ;;
esac
SRC="$(cd -P "$SRC" && pwd)" || die "cannot enter source"
DEST="$(real_path "$DEST")" || die "cannot resolve destination"
case "$DEST/" in
    "$SRC"/*) die "destination $DEST is inside the source $SRC; pick a folder outside the transcript store" ;;
esac

if stat -c '%s %Y' "$HERE" >/dev/null 2>&1; then # gnu-ok: BSD stat is the else branch
    stat_fields() { stat -c '%s %Y' "$1"; } # gnu-ok: BSD stat is the else branch
else
    stat_fields() { stat -f '%z %m' "$1"; }
fi
source_fields() {
    local own wal
    own="$(stat_fields "$1")" || return 1
    if [ "$KIND" = antigravity ] && [ -f "$1-wal" ] && wal="$(stat_fields "$1-wal")" && [ "${wal#* }" -gt "${own#* }" ]; then own="${own% *} ${wal#* }"; fi
    printf '%s\n' "$own"
}

ROOT="$(himmel_tmp_root 2>/dev/null)" || ROOT="${TMPDIR:-}"
[ -n "$ROOT" ] || die "no scratch root"
mkdir -p "$ROOT" || die "cannot create scratch root"
WORK="$(mktemp -d "$ROOT/transcript-archive.XXXXXX")" || die "cannot create scratch folder" # prim-ok: scratch root comes from himmel_tmp_root, not RAM
trap 'rm -rf "$WORK"' EXIT

LEDGER="$DEST/ledger.tsv"
[ ! -L "$LEDGER" ] || die "$LEDGER is a symbolic link; remove it or pick another destination"
NOW="$(date +%s)"

: > "$WORK/all.tsv"
skipped_name=0
n_scanned=0
scan_incomplete=0
case "$KIND" in
    claude) find -P "$SRC" -mindepth 2 -type d -name memory -prune -o -type f -name '*.jsonl' -print0 > "$WORK/found0" || scan_incomplete=1 ;;
    codex) find -P "$SRC" -type f \( -name '*.jsonl' -o -name '*.jsonl.zst' \) -print0 > "$WORK/found0" || scan_incomplete=1 ;;
    antigravity) find -P "$SRC" -type f \( -name '*.db' -o -name '*.sqlite' -o -name '*.sqlite3' \) -print0 > "$WORK/found0" || scan_incomplete=1 ;;
esac
sort -z "$WORK/found0" > "$WORK/sorted0" || die "cannot sort the transcript list"
while IFS= read -r -d '' f; do
    rel="${f#"$SRC"/}"
    if [ "$KIND" = claude ]; then
        case "$rel" in
            */*) ;;
            *) continue ;;
        esac
    fi
    case "$rel" in
        *$'\t'*|*$'\n'*) skipped_name=$((skipped_name + 1)); continue ;;
    esac
    fields="$(source_fields "$f")" || continue
    mt="${fields#* }"
    isz=0
    case "$rel" in *.zst) isz=1 ;; esac
    printf '%s\t%s\t%s\t%s\t%s\n' "${rel%.zst}" "${fields% *}" "$mt" "$rel" "$isz" >> "$WORK/all.tsv" || die "cannot write the scratch list; free space in $ROOT"
    n_scanned=$((n_scanned + 1))
    [ $((n_scanned % 2000)) -ne 0 ] || echo "scanning: $n_scanned transcripts so far"
done < "$WORK/sorted0"
echo "scanned $n_scanned transcripts under $SRC"
[ "$scan_incomplete" -eq 0 ] || echo "WARNING: part of the store could not be read, so this list is incomplete"
[ "$skipped_name" -eq 0 ] || echo "skipped $skipped_name file(s) whose name holds a tab or newline"

if [ "$KIND" = codex ]; then
    { awk -F'\t' 'NR == FNR { if (!($1 in m) || $3 + 0 > m[$1]) { m[$1] = $3 + 0; w[$1] = $4 } next } w[$1] == $4' "$WORK/all.tsv" "$WORK/all.tsv" > "$WORK/newest.tsv" && mv -f "$WORK/newest.tsv" "$WORK/all.tsv"; } || die "cannot write the scratch list; free space in $ROOT"
fi

CUT=$((NOW - DAYS * 86400))
: > "$WORK/done.tsv"
[ ! -f "$LEDGER" ] || awk -F'\t' 'NF >= 4 { last[$1] = $2 "\t" $3 } END { for (k in last) print k "\t" last[k] }' "$LEDGER" > "$WORK/done.tsv" || die "cannot read the ledger $LEDGER"
: > "$WORK/have.txt"
[ ! -d "$DEST" ] || find -P "$DEST" -type f -name '*.zst' -print > "$WORK/have.txt" || die "cannot list the archive $DEST"
awk -F'\t' -v cut="$CUT" -v dest="$DEST/" '
    FILENAME == ARGV[1] { done[$1] = $2 "\t" $3; dmt[$1] = $3; next }
    FILENAME == ARGV[2] { have[substr($0, length(dest) + 1)] = 1; next }
    $3 <= cut && !(($1 ".zst") in have && ($1 in done) && ($5 == 1 ? dmt[$1] == $3 : done[$1] == $2 "\t" $3)) && !seen[$1]++ { print }
' "$WORK/done.tsv" "$WORK/have.txt" "$WORK/all.tsv" > "$WORK/cand.tsv" || die "cannot build the list of transcripts to copy; free space in $ROOT"
TOTAL="$(wc -l < "$WORK/cand.tsv" | tr -d ' ')"

human() {
    awk -v b="$1" 'BEGIN { split("B KB MB GB TB", u, " "); i = 1; while (b >= 1024 && i < 5) { b /= 1024; i++ } printf (i == 1 ? "%d %s" : "%.1f %s"), b, u[i] }'
}

if [ "$DRY" -eq 1 ]; then
    ratio=""
    if [ "$TOTAL" -gt 0 ]; then
        step=$(((TOTAL + 19) / 20))
        raw_s=0
        zst_s=0
        while IFS=$'\t' read -r _ size _ srel zflag; do
            if [ "$zflag" = 1 ]; then c="$size"; else c="$(zstd -3 -q -c -- "$SRC/$srel" 2>/dev/null | wc -c | tr -d ' ')" || continue; fi
            raw_s=$((raw_s + size))
            zst_s=$((zst_s + c))
        done < <(awk -v s="$step" 'NR % s == 1 || s == 1' "$WORK/cand.tsv")
        [ "$raw_s" -le 0 ] || ratio="$(awk -v z="$zst_s" -v r="$raw_s" 'BEGIN { printf "%.4f", z / r }')"
    fi
    echo
    echo "age band (by file time)   files   raw size   estimated archive"
    awk -F'\t' -v now="$NOW" -v ratio="${ratio:-0}" -v have="${ratio:+1}" '
        function band(d) { return d <= 7 ? 1 : d <= 30 ? 2 : d <= 90 ? 3 : d <= 180 ? 4 : 5 }
        function hum(b,   i, u) { split("B KB MB GB TB", u, " "); i = 1; while (b >= 1024 && i < 5) { b /= 1024; i++ } return (i == 1 ? sprintf("%d %s", b, u[i]) : sprintf("%.1f %s", b, u[i])) }
        { d = int((now - $3) / 86400); b = band(d); n[b]++; s[b] += $2 }
        END {
            name[1] = "0-7 days"; name[2] = "8-30 days"; name[3] = "31-90 days"; name[4] = "91-180 days"; name[5] = "over 180 days"
            for (b = 1; b <= 5; b++) printf "%-24s %6d   %-9s  %s\n", name[b], n[b] + 0, hum(s[b]), (have ? hum(s[b] * ratio) : "n/a")
        }' "$WORK/all.tsv"
    sel_raw="$(awk -F'\t' '{ s += $2 } END { print s + 0 }' "$WORK/cand.tsv")"
    echo
    echo "selected: $TOTAL transcript(s) older than $DAYS days and not yet copied, $(human "$sel_raw") raw"
    if [ -n "$ratio" ]; then
        echo "estimate: about $(human "$(awk -v s="$sel_raw" -v r="$ratio" 'BEGIN { printf "%d", s * r }')") compressed (sampled ratio $ratio; yours may differ)"
    else
        echo "estimate: none (nothing selected to sample)"
    fi
    echo "dry run: nothing was written to the destination or the source"
    [ "$scan_incomplete" -eq 0 ] || exit 1
    exit 0
fi

[ ! -d "$DEST" ] || find -P "$DEST" -type f -name '*.zst.partial*' -mtime +0 -exec rm -f {} +

if [ "$TOTAL" -eq 0 ]; then
    echo "nothing to copy: no transcript older than $DAYS days is missing from $DEST"
    [ "$scan_incomplete" -eq 0 ] || exit 1
    exit 0
fi

mkdir -p "$DEST" || die "cannot create destination $DEST"
echo "copying $TOTAL transcript(s) older than $DAYS days to $DEST, budget $BUDGET s"

i=0
copied=0
failed=0
raw_done=0
zst_done=0
partial=0
changed=0
SECONDS=0
while IFS=$'\t' read -r rel size mtime srel zflag; do
    if [ "$SECONDS" -ge "$BUDGET" ]; then
        partial=1
        break
    fi
    i=$((i + 1))
    src="$SRC/$srel"
    out="$DEST/$rel.zst"
    tmp="$out.partial.$$"
    mkdir -p "$(dirname "$out")" || { echo "[$i/$TOTAL] FAILED $srel: cannot create folder"; failed=$((failed + 1)); continue; }
    rm -f "$tmp"
    if [ "$KIND" = antigravity ]; then
        bak="$WORK/backup.db"
        rm -f "$bak"
        db="$src"
        if [ ! -s "$src-wal" ] && [ ! -s "$src-journal" ]; then
            db="${src//%/%25}"; db="${db//\?/%3f}"; db="file:${db//#/%23}?immutable=1"
        fi
        if ! (cd "$WORK" && sqlite3 -init /dev/null -readonly -cmd '.timeout 5000' "$db" ".backup backup.db") >/dev/null 2> "$WORK/backup.err"; then
            echo "[$i/$TOTAL] FAILED $srel: the database backup failed: $(tail -n 1 "$WORK/backup.err")"
            rm -f "$bak"; failed=$((failed + 1)); continue
        fi
        if [ "$(sqlite3 -init /dev/null -readonly "$bak" 'PRAGMA integrity_check' 2>/dev/null)" != ok ]; then
            echo "[$i/$TOTAL] FAILED $srel: the backup did not open cleanly, not recorded"
            rm -f "$bak"; failed=$((failed + 1)); continue
        fi
        if ! zstd -3 -q -c -- "$bak" > "$tmp" 2>/dev/null; then
            echo "[$i/$TOTAL] FAILED $srel: compression error"
            rm -f "$bak" "$tmp"; failed=$((failed + 1)); continue
        fi
        rm -f "$bak"
    elif [ "$zflag" = 1 ]; then
        if ! zstd -t -q -- "$src" 2>/dev/null; then
            echo "[$i/$TOTAL] REFUSED $srel: not a valid zstd file, not copied"
            failed=$((failed + 1)); continue
        fi
        if ! cp -- "$src" "$tmp" 2>/dev/null; then
            echo "[$i/$TOTAL] FAILED $srel: cannot copy"
            rm -f "$tmp"; failed=$((failed + 1)); continue
        fi
    elif ! zstd -3 -q -c -- "$src" > "$tmp" 2>/dev/null; then
        echo "[$i/$TOTAL] FAILED $srel: compression error"
        rm -f "$tmp"; failed=$((failed + 1)); continue
    fi
    if ! zstd -t -q -- "$tmp" 2>/dev/null; then
        echo "[$i/$TOTAL] FAILED $srel: the copy did not pass zstd -t, not recorded"
        rm -f "$tmp"; failed=$((failed + 1)); continue
    fi
    now_fields="$(source_fields "$src" 2>/dev/null)" || now_fields=""
    if [ "$now_fields" != "$size $mtime" ]; then
        echo "[$i/$TOTAL] CHANGED $srel while copying, left for the next run"
        rm -f "$tmp"; changed=$((changed + 1)); continue
    fi
    csize="$(wc -c < "$tmp" | tr -d ' ')"
    mv -f -- "$tmp" "$out" || { echo "[$i/$TOTAL] FAILED $srel: cannot place the copy"; rm -f "$tmp"; failed=$((failed + 1)); continue; }
    printf '%s\t%s\t%s\t%s\n' "$rel" "$size" "$mtime" "$csize" >> "$LEDGER" || { echo "FAILED: cannot write $LEDGER"; exit 1; }
    copied=$((copied + 1))
    raw_done=$((raw_done + size))
    zst_done=$((zst_done + csize))
    echo "[$i/$TOTAL] copied $srel ($(human "$size") -> $(human "$csize"))"
done < "$WORK/cand.tsv"

echo "copied $copied this run: $(human "$raw_done") raw -> $(human "$zst_done") compressed, $failed failed, $changed changed while copying"
[ "$changed" -eq 0 ] || partial=1
if [ "$partial" -eq 1 ]; then
    echo "PARTIAL, run again"
    exit 3
fi
[ "$failed" -eq 0 ] && [ "$scan_incomplete" -eq 0 ] || exit 1
echo "done"
exit 0
