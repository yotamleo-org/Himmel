#!/usr/bin/env bash
# standalone-cli: operator — read-only size report of the vault clutter no tool owns, run on demand
# Platform guard (posix-bash): POSIX bash 3.2+.
# Usage: vault-clutter-size.sh [--vault DIR] [--rules FILE] [--out-dir DIR] [--max-files N] [--budget-seconds N]
set -uo pipefail
export LC_ALL=C
umask 077

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 2
VAULT="${OBSIDIAN_VAULT_PATH:-}"
RULES="${VAULT_CLUTTER_RULES:-$HERE/vault-clutter-classes.tsv}"
OUT="${LUNA_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/luna}/vault-clutter-size"
MAX_FILES=0
BUDGET=300
BATCH="${VAULT_CLUTTER_BATCH:-500}"
NL=$'\n'
TAB=$'\t'

usage() {
  echo "usage: vault-clutter-size.sh [--vault DIR] [--rules FILE] [--out-dir DIR] [--max-files N] [--budget-seconds N]" >&2
  echo "--out-dir is this script's own folder: a fresh run replaces its cursor, listing, progress and links files" >&2
  echo "exit: 0 report written or vault not configured, 2 usage, 3 partial (rerun to resume), 4 another run holds the lock" >&2
  exit 2
}
die() { echo "vault-clutter-size: $*" >&2; exit 2; }
is_count() { case "$1" in '' | *[!0-9]*) return 1 ;; *) return 0 ;; esac; }

while [ $# -gt 0 ]; do
  case "$1" in
    --vault | --rules | --out-dir | --max-files | --budget-seconds)
      [ $# -ge 2 ] || die "$1 needs a value" ;;
  esac
  case "$1" in
    --vault) VAULT="$2"; shift 2 ;;
    --rules) RULES="$2"; shift 2 ;;
    --out-dir) OUT="$2"; shift 2 ;;
    --max-files) MAX_FILES="$2"; shift 2 ;;
    --budget-seconds) BUDGET="$2"; shift 2 ;;
    -h | --help) usage ;;
    *) die "unknown argument '$1'" ;;
  esac
done
is_count "$MAX_FILES" || die "--max-files must be a whole number (0 = no cap)"
is_count "$BUDGET" || die "--budget-seconds must be a whole number (0 = no limit)"
MAX_FILES=$((10#$MAX_FILES))
BUDGET=$((10#$BUDGET))
{ is_count "$BATCH" && [ "$BATCH" -gt 0 ]; } || die "VAULT_CLUTTER_BATCH must be a positive whole number"

if [ -z "$VAULT" ] || [ ! -d "$VAULT" ]; then
  echo "vault-clutter-size: not configured (set --vault or OBSIDIAN_VAULT_PATH to an existing directory)"
  exit 0
fi
{ [ -f "$RULES" ] && [ -r "$RULES" ]; } || die "rules file not found or not readable: $RULES"
VAULT_P="$(cd "$VAULT" && pwd -P)" || die "cannot enter the vault"

nearest_physical() {
  local p="$1" tail_part=""
  case "$p" in /*) ;; *) p="$PWD/$p" ;; esac
  while [ ! -d "$p" ]; do
    tail_part="/$(basename "$p")$tail_part"
    p="$(dirname "$p")"
  done
  case "$tail_part/" in
    */../*) echo "vault-clutter-size: --out-dir must not climb with .. through a folder that does not exist yet" >&2; return 1 ;;
  esac
  printf '%s%s\n' "$(cd "$p" && pwd -P)" "$tail_part"
}
OUT_P="$(nearest_physical "$OUT")" || die "cannot resolve --out-dir"
case "$OUT_P/" in
  "$VAULT_P"/*) die "--out-dir must be outside the vault (the vault is never written)" ;;
esac
OUT="$OUT_P"
mkdir -p "$OUT" || die "cannot create $OUT"
for _f in cursor cursor.tmp listing.txt progress.tsv progress.tsv.tmp batch.txt batch.out curated.nul links.txt vault-clutter-size.tsv vault-clutter-size.md; do
  [ ! -L "$OUT/$_f" ] || die "$OUT/$_f is a symlink; remove it first"
done

LOCK="$OUT/.lock"
locked=0
for _attempt in 1 2 3; do
  if mkdir "$LOCK" 2> /dev/null; then locked=1; break; fi # prim-ok: a try-lock held for the whole run that exits 4, with_lock would wait for the holder
  holder="$(cat "$LOCK/pid" 2> /dev/null || true)"
  if [ -n "$holder" ] && ! kill -0 "$holder" 2> /dev/null; then rm -rf "$LOCK"; continue; fi
  break
done
if [ "$locked" -ne 1 ]; then
  echo "vault-clutter-size: another run holds $LOCK" >&2
  exit 4
fi
echo "$$" > "$LOCK/pid"
trap 'rm -rf "$LOCK"' EXIT
trap 'exit 130' INT TERM

CURSOR="$OUT/cursor"
LISTING="$OUT/listing.txt"
PROGRESS="$OUT/progress.tsv"
BATCHF="$OUT/batch.txt"
BATCHOUT="$OUT/batch.out"

if stat -c "%s" "$VAULT_P" > /dev/null 2>&1; then # gnu-ok: a GNU probe, the else branch is the BSD stat -f form
  STAT_FMT=(-c '%s %Y %n')
else
  STAT_FMT=(-f '%z %m %N')
fi

AWK_LIB='
function g2re(g,   anc, i, c, re) {
  anc = (substr(g, 1, 1) == "/")
  if (anc) g = substr(g, 2)
  re = "^"
  for (i = 1; i <= length(g); i++) {
    c = substr(g, i, 1)
    if (c == "*") re = re (anc ? "[^/]*" : ".*")
    else if (c == "?") re = re (anc ? "[^/]" : ".")
    else if (index(".^$+()[]{}|\\", c)) re = re "\\" c
    else re = re c
  }
  return re "$"
}
function load_rules(f,   line, n, p) {
  nr = 0; ncls = 0
  while ((getline line < f) > 0) {
    if (line ~ /^[ \t]*(#|$)/) continue
    n = split(line, p, "\t")
    if (n < 2) continue
    nr++; rcls[nr] = p[1]; rre[nr] = g2re(tolower(p[2]))
    if (!(p[1] in rowner)) {
      rowner[p[1]] = p[3]
      if (p[1] !~ /^@/) { ncls++; cname[ncls] = p[1] }
    }
  }
  close(f)
}
function classify(rel,   i, l) {
  l = tolower(rel)
  for (i = 1; i <= nr; i++) if (l ~ rre[i]) return rcls[i]
  return ""
}
function linkkey(s,   k) {
  gsub(/%20/, " ", s)
  sub(/^.*\//, "", s)
  k = tolower(s)
  sub(/\.md$/, "", k)
  return k
}
'

cursor_get() { sed -n "s/^$1=//p" "$CURSOR" 2> /dev/null | head -n 1; }
cursor_put() {
  printf 'vault=%s\nrules=%s\ntotal=%s\nscanned=%s\noffset=%s\nbytes=%s\nprogress=%s\n' \
    "$VAULT_P" "$RULES_SUM" "$total" "$scanned" "$offset" "$bytes" "$(wc -c < "$PROGRESS" | tr -d ' ')" > "$CURSOR.tmp" \
    && mv "$CURSOR.tmp" "$CURSOR"
}

RULES_SUM="$(cksum < "$RULES" | awk '{ print $1 ":" $2 }')"
if [ -s "$CURSOR" ] && [ -f "$LISTING" ] && [ -f "$PROGRESS" ] \
  && [ "$(cursor_get vault)" = "$VAULT_P" ] && [ "$(cursor_get rules)" = "$RULES_SUM" ]; then
  total="$(cursor_get total)"; scanned="$(cursor_get scanned)"
  offset="$(cursor_get offset)"; bytes="$(cursor_get bytes)"
  want_prog="$(cursor_get progress)"
  if [ "$(wc -c < "$PROGRESS" | tr -d ' ')" != "$want_prog" ]; then
    head -c "$want_prog" "$PROGRESS" > "$PROGRESS.tmp" && mv "$PROGRESS.tmp" "$PROGRESS"
  fi
  echo "vault-clutter-size: resuming at $scanned of $total files" >&2
else
  rm -f "$CURSOR" "$LISTING" "$PROGRESS" "$OUT/links.txt"
  (cd "$VAULT_P" && find . -name .git -prune -o -type f ! -path "*$NL*" ! -path "*$TAB*" -print 2> /dev/null) \
    | sort > "$LISTING"
  total="$(wc -l < "$LISTING" | tr -d ' ')"
  scanned=0; offset=0; bytes=0
  : > "$PROGRESS"
  cursor_put
fi

run_scanned=0
run_batches=0
partial=0
while [ "$scanned" -lt "$total" ]; do
  if [ "$run_batches" -gt 0 ]; then
    if [ "$BUDGET" -gt 0 ] && [ "$SECONDS" -ge "$BUDGET" ]; then partial=1; break; fi
    if [ "$MAX_FILES" -gt 0 ] && [ "$run_scanned" -ge "$MAX_FILES" ]; then partial=1; break; fi
  fi
  want="$BATCH"
  if [ "$MAX_FILES" -gt 0 ] && [ $((MAX_FILES - run_scanned)) -lt "$want" ]; then want=$((MAX_FILES - run_scanned)); fi
  [ "$want" -gt 0 ] || { partial=1; break; }
  tail -c +$((offset + 1)) "$LISTING" 2> /dev/null | head -n "$want" > "$BATCHF"
  n="$(wc -l < "$BATCHF" | tr -d ' ')"
  [ "$n" -gt 0 ] || break
  : > "$BATCHOUT"
  b="$( (cd "$VAULT_P" && tr '\n' '\0' < "$BATCHF" | xargs -0 stat "${STAT_FMT[@]}") 2> /dev/null \
    | awk -v rules="$RULES" -v out="$BATCHOUT" "$AWK_LIB"'
      BEGIN { load_rules(rules); sum = 0 }
      {
        size = $1; mt = $2; rel = $0
        sub(/^[0-9]+ [0-9]+ /, "", rel); sub(/^\.\//, "", rel)
        sum += size
        cls = classify(rel)
        if (cls != "" && cls !~ /^@/) printf "%s\t%s\t%s\t%s\n", cls, size, mt, rel >> out
      }
      END { close(out); printf "%.0f\n", sum }')"
  cat "$BATCHOUT" >> "$PROGRESS"
  bytes="$(awk -v a="$bytes" -v b="${b:-0}" 'BEGIN { printf "%.0f", a + b }')"
  offset=$((offset + $(wc -c < "$BATCHF" | tr -d ' ')))
  scanned=$((scanned + n))
  run_scanned=$((run_scanned + n))
  run_batches=$((run_batches + 1))
  cursor_put
done
rm -f "$BATCHF" "$BATCHOUT"

if [ "$partial" -eq 0 ] && [ "$run_batches" -gt 0 ] && [ "$BUDGET" -gt 0 ] && [ "$SECONDS" -ge "$BUDGET" ]; then
  partial=1
fi
if [ "$partial" -eq 1 ]; then
  echo "vault-clutter-size: partial, scanned $scanned of $total files; rerun with the same --out-dir to resume" >&2
  exit 3
fi

curated_list="$OUT/curated.nul"
awk -v rules="$RULES" "$AWK_LIB"'
  BEGIN { load_rules(rules) }
  { rel = $0; sub(/^\.\//, "", rel)
    if (tolower(rel) !~ /\.md$/) next
    if (classify(rel) != "") next
    print "./" rel }' "$LISTING" | tr '\n' '\0' > "$curated_list"
: > "$OUT/links.txt"
if [ -s "$curated_list" ]; then
  (cd "$VAULT_P" && xargs -0 -r grep -ohE '\[\[[^]|#]+|\]\([^)#]+' < "$curated_list" 2> /dev/null) \
    | awk "$AWK_LIB"'
      { s = $0; sub(/^\[\[/, "", s); sub(/^\]\(/, "", s)
        if (s ~ /:\/\//) next
        print linkkey(s) }' | sort -u > "$OUT/links.txt"
fi
rm -f "$curated_list"

TSV="$OUT/vault-clutter-size.tsv"
MD="$OUT/vault-clutter-size.md"
awk -v rules="$RULES" -v links="$OUT/links.txt" -v tsv="$TSV" -v md="$MD" \
  -v tfiles="$total" -v tbytes="$bytes" -v now="$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$AWK_LIB"'
function iso(t,   z, era, doe, yoe, y, doy, mp, d, m) {
  z = int(t / 86400) + 719468
  era = int(z / 146097)
  doe = z - era * 146097
  yoe = int((doe - int(doe / 1460) + int(doe / 36524) - int(doe / 146096)) / 365)
  y = yoe + era * 400
  doy = doe - (365 * yoe + int(yoe / 4) - int(yoe / 100))
  mp = int((5 * doy + 2) / 153)
  d = doy - int((153 * mp + 2) / 5) + 1
  m = (mp < 10) ? mp + 3 : mp - 9
  if (m <= 2) y++
  return sprintf("%04d-%02d-%02d", y, m, d)
}
function pct(a, b) { return (b > 0) ? sprintf("%.1f", 100 * a / b) : "0.0" }
BEGIN {
  load_rules(rules)
  while ((getline k < links) > 0) linked_key[k] = 1
  close(links)
  FS = "\t"
}
{
  c = $1
  files[c]++; size[c] += $2
  if (!(c in oldest) || $3 + 0 < oldest[c] + 0) oldest[c] = $3
  if (!(c in newest) || $3 + 0 > newest[c] + 0) newest[c] = $3
  if (linkkey($4) in linked_key) lk[c]++
}
END {
  print "class\tfiles\tbytes\toldest\tnewest\tlinked_from_curated\tshare_bytes_pct\tshare_files_pct\tsuggested_owner" > tsv
  print "# Vault clutter size report\n" > md
  printf "Generated %s. Vault: %d files, %.0f bytes (a .git folder is not counted).\n\n", now, tfiles, tbytes > md
  print "| Class | Files | Bytes | Oldest | Newest | Linked from curated notes | Share of vault bytes | Share of vault files | Suggested owner |" > md
  print "|---|---:|---:|---|---|---:|---:|---:|---|" > md
  for (i = 1; i <= ncls; i++) {
    c = cname[i]
    f = files[c] + 0; b = size[c] + 0; l = lk[c] + 0
    o = (f > 0) ? iso(oldest[c]) : "-"; n = (f > 0) ? iso(newest[c]) : "-"
    printf "%s\t%d\t%.0f\t%s\t%s\t%d\t%s\t%s\t%s\n", c, f, b, o, n, l, pct(b, tbytes), pct(f, tfiles), rowner[c] > tsv
    printf "| %s | %d | %.0f | %s | %s | %d | %s%% | %s%% | %s |\n", c, f, b, o, n, l, pct(b, tbytes), pct(f, tfiles), rowner[c] > md
    af += f; ab += b; al += l
  }
  printf "(all files)\t%d\t%.0f\t-\t-\t-\t100.0\t100.0\t-\n", tfiles, tbytes > tsv
  printf "\nClassified: %d files, %.0f bytes (%s%% of vault bytes). Linked from curated notes: %d.\n", af, ab, pct(ab, tbytes), al > md
}' "$PROGRESS" || die "could not write the report"

cat "$MD"
rm -f "$CURSOR" "$LISTING" "$PROGRESS" "$OUT/links.txt"
exit 0
