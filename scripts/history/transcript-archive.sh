#!/usr/bin/env bash
# transcript-archive.sh - keep a compressed copy of old session transcripts. Usage: transcript-archive.sh --dest <dir> [--source <dir>] [--older-than <days>] [--budget-seconds <n>] [--dry-run]
# COPIES only: it never deletes or moves a source file and never writes a harness setting. One transcript at a time, resumable through <dest>/ledger.tsv; no model call, no network call.
# Exit: 0 done; 1 a copy failed its check (not recorded, retried next run) or the ledger cannot be written; 2 usage error or refused destination; 3 budget spent, run again.
set -uo pipefail
set -f
umask 077

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 2
. "$HERE/../lib/claude-config-dir.sh" || exit 2
. "$HERE/../lib/himmel-tmp.sh" || exit 2

SRC=""
DEST=""
DAYS=30
BUDGET=240
DRY=0

usage() { echo "Usage: transcript-archive.sh --dest <dir> [--source <dir>] [--older-than <days>] [--budget-seconds <n>] [--dry-run]" >&2; exit 2; }
die() { echo "transcript-archive: $1" >&2; exit 2; }
is_pos_int() { case "$1" in ''|*[!0-9]*|0*) return 1 ;; esac; }

while [ $# -gt 0 ]; do
    case "$1" in
        --source) [ $# -ge 2 ] || usage; SRC="$2"; shift 2 ;;
        --dest) [ $# -ge 2 ] || usage; DEST="$2"; shift 2 ;;
        --older-than) [ $# -ge 2 ] || usage; DAYS="$2"; shift 2 ;;
        --budget-seconds) [ $# -ge 2 ] || usage; BUDGET="$2"; shift 2 ;;
        --dry-run) DRY=1; shift ;;
        *) usage ;;
    esac
done

[ -n "$DEST" ] || usage
is_pos_int "$DAYS" || die "--older-than needs a whole number of days, 1 or more"
is_pos_int "$BUDGET" || die "--budget-seconds needs a whole number, 1 or more"
command -v zstd >/dev/null 2>&1 || die "zstd is missing; install it first"
[ -n "$SRC" ] || SRC="$(claude_config_dir)/projects"
[ -d "$SRC" ] || die "source is not a directory: $SRC"

real_path() {
    local p="$1" rest=""
    while [ ! -d "$p" ]; do
        rest="/$(basename "$p")$rest"
        p="$(dirname "$p")"
    done
    printf '%s%s\n' "$(cd -P "$p" && pwd)" "$rest"
}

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

ROOT="$(himmel_tmp_root 2>/dev/null)" || ROOT="${TMPDIR:-}"
[ -n "$ROOT" ] || die "no scratch root"
mkdir -p "$ROOT" || die "cannot create scratch root"
WORK="$(mktemp -d "$ROOT/transcript-archive.XXXXXX")" || die "cannot create scratch folder" # prim-ok: scratch root comes from himmel_tmp_root, not RAM
trap 'rm -rf "$WORK"' EXIT

LEDGER="$DEST/ledger.tsv"
NOW="$(date +%s)"

: > "$WORK/all.tsv"
skipped_name=0
n_scanned=0
while IFS= read -r -d '' f; do
    rel="${f#"$SRC"/}"
    case "$rel" in
        */*) ;;
        *) continue ;;
    esac
    case "$rel" in
        *$'\t'*|*$'\n'*) skipped_name=$((skipped_name + 1)); continue ;;
    esac
    fields="$(stat_fields "$f")" || continue
    printf '%s\t%s\t%s\n' "$rel" "${fields% *}" "${fields#* }" >> "$WORK/all.tsv"
    n_scanned=$((n_scanned + 1))
    [ $((n_scanned % 2000)) -ne 0 ] || echo "scanning: $n_scanned transcripts so far"
done < <(find -P "$SRC" -mindepth 2 -type d -name memory -prune -o -type f -name '*.jsonl' -print0 | sort -z)
echo "scanned $n_scanned transcripts under $SRC"
[ "$skipped_name" -eq 0 ] || echo "skipped $skipped_name file(s) whose name holds a tab or newline"

CUT=$((NOW - DAYS * 86400))
: > "$WORK/done.tsv"
[ ! -f "$LEDGER" ] || awk -F'\t' 'NF >= 4 { last[$1] = $2 "\t" $3 } END { for (k in last) print k "\t" last[k] }' "$LEDGER" > "$WORK/done.tsv"
awk -F'\t' -v cut="$CUT" '
    FILENAME == ARGV[1] { done[$1] = $2 "\t" $3; next }
    $3 <= cut && done[$1] != $2 "\t" $3 { print }
' "$WORK/done.tsv" "$WORK/all.tsv" > "$WORK/cand.tsv"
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
        while IFS=$'\t' read -r rel size _; do
            c="$(zstd -3 -q -c -- "$SRC/$rel" 2>/dev/null | wc -c | tr -d ' ')" || continue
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
    echo "dry run: nothing was written"
    exit 0
fi

if [ "$TOTAL" -eq 0 ]; then
    echo "nothing to copy: no transcript older than $DAYS days is missing from $DEST"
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
while IFS=$'\t' read -r rel size mtime; do
    if [ "$SECONDS" -ge "$BUDGET" ]; then
        partial=1
        break
    fi
    i=$((i + 1))
    src="$SRC/$rel"
    out="$DEST/$rel.zst"
    tmp="$out.partial"
    mkdir -p "$(dirname "$out")" || { echo "[$i/$TOTAL] FAILED $rel: cannot create folder"; failed=$((failed + 1)); continue; }
    rm -f "$tmp"
    if ! zstd -3 -q -c -- "$src" > "$tmp" 2>/dev/null; then
        echo "[$i/$TOTAL] FAILED $rel: compression error"
        rm -f "$tmp"; failed=$((failed + 1)); continue
    fi
    if ! zstd -t -q -- "$tmp" 2>/dev/null; then
        echo "[$i/$TOTAL] FAILED $rel: the copy did not pass zstd -t, not recorded"
        rm -f "$tmp"; failed=$((failed + 1)); continue
    fi
    now_fields="$(stat_fields "$src" 2>/dev/null)" || now_fields=""
    if [ "$now_fields" != "$size $mtime" ]; then
        echo "[$i/$TOTAL] CHANGED $rel while copying, left for the next run"
        rm -f "$tmp"; continue
    fi
    csize="$(wc -c < "$tmp" | tr -d ' ')"
    mv -f -- "$tmp" "$out" || { echo "[$i/$TOTAL] FAILED $rel: cannot place the copy"; rm -f "$tmp"; failed=$((failed + 1)); continue; }
    printf '%s\t%s\t%s\t%s\n' "$rel" "$size" "$mtime" "$csize" >> "$LEDGER" || { echo "FAILED: cannot write $LEDGER"; exit 1; }
    copied=$((copied + 1))
    raw_done=$((raw_done + size))
    zst_done=$((zst_done + csize))
    echo "[$i/$TOTAL] copied $rel ($(human "$size") -> $(human "$csize"))"
done < "$WORK/cand.tsv"

echo "copied $copied this run: $(human "$raw_done") raw -> $(human "$zst_done") compressed, $failed failed"
if [ "$partial" -eq 1 ]; then
    echo "PARTIAL, run again"
    exit 3
fi
[ "$failed" -eq 0 ] || exit 1
echo "done"
exit 0
