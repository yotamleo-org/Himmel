#!/usr/bin/env bash
# flag-parity.sh — docs name a --flag the script they cite does not have.
#
# For every tracked *.sh named in the docs, briefs and templates, takes the
# `--flag` tokens written AFTER the script name on the same line and checks that
# the script's source carries that exact token (usage header, case arm, or parser).
# A doc flag the script lacks is a FAIL. A flag a script's usage header declares
# that no doc mentions next to it is reported as advisory (--advisory), never a fail.
#
# Usage:
#   bash scripts/lint/flag-parity.sh                    # whole tree
#   bash scripts/lint/flag-parity.sh --staged           # only findings touching a staged file
#   bash scripts/lint/flag-parity.sh --changed A..B     # only findings touching a file changed in the range
#   bash scripts/lint/flag-parity.sh --baseline FILE    # accept the (doc, script, flag) rows in FILE
#   bash scripts/lint/flag-parity.sh --baseline FILE --write-baseline   # (re)write FILE from the findings
#   bash scripts/lint/flag-parity.sh --advisory         # also list undocumented usage-header flags
#   bash scripts/lint/flag-parity.sh --help
#
# Scope: docs/**/*.md, .claude/commands/*.md, marketplace/plugins/*/skills/**/SKILL.md
# (docs/handover/*template*.md sits under docs/). A script is resolved by repo path
# suffix, or by basename when exactly one tracked script has it; an ambiguous
# basename is skipped. The flags of a mention end at `|`, `&&`, `;` or the next
# script name on the line. A change to a script re-checks every doc citing it.
#
# Baseline: rows of `doc<TAB>script<TAB>flag`. Only a row not in it fails, so the
# gate lands green and refuses NEW drift. A stale row is harmless.
#
# Exit: 0 = clean, 1 = drift, 2 = usage error.
# bash 3.2-safe; cross-platform (Git Bash / macOS / Linux).

set -uo pipefail

mode=all
range=""
baseline=""
write_baseline=0
advisory=0

while [ $# -gt 0 ]; do
  case "$1" in
    --help|-h) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    --staged) mode=staged ;;
    --changed) mode=changed; shift; range="${1:-}"; [ -n "$range" ] || { echo "flag-parity: --changed needs a git range" >&2; exit 2; } ;;
    --baseline) shift; baseline="${1:-}"; [ -n "$baseline" ] || { echo "flag-parity: --baseline needs a file" >&2; exit 2; } ;;
    --write-baseline) write_baseline=1 ;;
    --advisory) advisory=1 ;;
    *) echo "flag-parity: unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done
if [ "$write_baseline" = 1 ] && [ -z "$baseline" ]; then
  echo "flag-parity: --write-baseline needs --baseline FILE" >&2; exit 2
fi

# shellcheck source=../lib/prim.sh
lib=$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd) || exit 2
. "$lib/prim.sh" || { echo "flag-parity: cannot load scripts/lib/prim.sh" >&2; exit 2; }

root=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "flag-parity: not a git repository" >&2; exit 2; }
cd "$root" || exit 2

tmp=$(tmpdir) || exit 2
trap 'rm -rf "$tmp"' EXIT

if [ "$mode" = staged ]; then
  scope=('*.sh' 'docs/*.md' '.claude/commands/*.md' 'marketplace/plugins/*/skills/*SKILL.md')
  merge_file=$(git rev-parse --git-path MERGE_HEAD) || exit 2
  if [ -f "$merge_file" ]; then
    . "$lib/staged-net-diff.sh" || exit 2
    staged_merge_paths "$merge_file" || exit 2
    : > "$tmp/touched"
    for path in ${STAGED_NET_PATHS[@]+"${STAGED_NET_PATHS[@]}"}; do
      case "$path" in *.sh|docs/*.md|.claude/commands/*.md|marketplace/plugins/*/skills/*SKILL.md) ;; *) continue ;; esac
      case "$path" in *$'\n'*) echo "flag-parity: newline in changed path" >&2; exit 2 ;; esac
      printf '%s\n' "$path" >> "$tmp/touched" || exit 2
    done
  else
    git -c core.quotePath=false diff --cached --name-only --diff-filter=ACMR -- "${scope[@]}" > "$tmp/touched" || exit 2
  fi
  if [ ! -s "$tmp/touched" ] && [ "$write_baseline" = 0 ] && [ "$advisory" = 0 ]; then
    echo "flag-parity: clean (no staged scripts or docs in scope)"
    exit 0
  fi
fi

git ls-files -- '*.sh' > "$tmp/scripts" || exit 2
git ls-files -- 'docs/*.md' '.claude/commands/*.md' 'marketplace/plugins/*/skills/*SKILL.md' > "$tmp/docs" || exit 2
[ -s "$tmp/docs" ] || { echo "flag-parity: clean (no docs in scope)"; exit 0; }
if [ "$mode" = staged ] && [ -f "$merge_file" ]; then
  mkdir "$tmp/index" || exit 2
  git ls-files -z -- "${scope[@]}" | python3 "$lib/staged-index-files.py" "$tmp/index" || exit 2
  case "$baseline" in ''|/*) ;; *) baseline="$root/$baseline" ;; esac
  cd "$tmp/index" || exit 2
fi

# 1. doc mentions: doc<TAB>script<TAB>flag
awk -v scriptlist="$tmp/scripts" -v flist="$tmp/docs" '
  BEGIN {
    while ((getline p < flist) > 0) ARGV[ARGC++] = p
    close(flist)
    while ((getline p < scriptlist) > 0) {
      full[p] = 1
      n = split(p, parts, "/"); b = parts[n]
      cnt[b]++; byb[b] = p
    }
    close(scriptlist)
  }
  function resolve(tok,   b, n, parts) {
    sub(/^\.\//, "", tok)
    if (tok in full) return tok
    n = split(tok, parts, "/"); b = parts[n]
    if (n == 1) return (cnt[b] == 1) ? byb[b] : ""
    if (cnt[b] == 1 && index(byb[b], tok) > 0 && substr(byb[b], length(byb[b]) - length(tok) + 1) == tok) return byb[b]
    return ""
  }
  {
    line = $0
    # collect script tokens with their offsets
    ns = 0; off = 0; rest = line
    while (match(rest, /[A-Za-z0-9_.\/+-]+\.sh/)) {
      tok = substr(rest, RSTART, RLENGTH)
      ns++; spos[ns] = off + RSTART; send[ns] = off + RSTART + RLENGTH; sres[ns] = resolve(tok)
      off += RSTART + RLENGTH - 1; rest = substr(rest, RSTART + RLENGTH)
    }
    for (i = 1; i <= ns; i++) {
      if (sres[i] == "") continue
      seg = substr(line, send[i])
      if (i < ns) seg = substr(line, send[i], spos[i + 1] - send[i])
      if (match(seg, /\|\||&&|;|\|/)) seg = substr(seg, 1, RSTART - 1)
      while (match(seg, /(^|[^A-Za-z0-9_-])--[A-Za-z][A-Za-z0-9-]*/)) {
        f = substr(seg, RSTART, RLENGTH)
        sub(/^[^-]*/, "", f)
        sub(/-+$/, "", f)
        print FILENAME "\t" sres[i] "\t" f
        seg = substr(seg, RSTART + RLENGTH)
      }
    }
  }
' > "$tmp/mentions.raw" || { echo "flag-parity: cannot read a tracked doc; refusing to report clean" >&2; exit 2; }
sort -u "$tmp/mentions.raw" > "$tmp/mentions"

# 2. keep the mentions whose flag the script does not carry
cut -f2 "$tmp/mentions" | sort -u > "$tmp/cited"
[ -s "$tmp/cited" ] || { echo "flag-parity: clean (no doc flags beside a script name)"; exit 0; }
# one pass over the cited scripts: print script<TAB>flag for every flag token a script carries
awk -v flist="$tmp/cited" '
  BEGIN { while ((getline p < flist) > 0) ARGV[ARGC++] = p; close(flist) }
  {
    line = $0
    while (match(line, /--[A-Za-z][A-Za-z0-9-]*/)) {
      f = substr(line, RSTART, RLENGTH); sub(/-+$/, "", f)
      if (!((FILENAME SUBSEP f) in have)) { have[FILENAME SUBSEP f] = 1; print FILENAME "\t" f }
      line = substr(line, RSTART + RLENGTH)
    }
  }
' > "$tmp/carried.raw" || { echo "flag-parity: cannot read a cited script; refusing to report clean" >&2; exit 2; }
sort -u "$tmp/carried.raw" > "$tmp/carried"

awk -F'\t' '
  FILENAME == ARGV[1] { have[$1 "\t" $2] = 1; next }
  !(($2 "\t" $3) in have) { print }
' "$tmp/carried" "$tmp/mentions" > "$tmp/drift"

# 3. scope to the files touched
case "$mode" in
  changed) git diff --name-only --diff-filter=ACMR "$range" > "$tmp/touched" || { echo "flag-parity: cannot diff $range" >&2; exit 2; } ;;
esac
if [ "$mode" != all ]; then
  awk -F'\t' 'FILENAME == ARGV[1] { t[$0] = 1; next } ($1 in t) || ($2 in t)' "$tmp/touched" "$tmp/drift" > "$tmp/scoped"
  # prim-ok: scratch file inside this run's private tmpdir, no reader to protect
  mv "$tmp/scoped" "$tmp/drift"
fi

if [ "$write_baseline" = 1 ]; then
  { [ -f "$baseline" ] && grep '^#' "$baseline"; sort -u "$tmp/drift"; } > "$tmp/newbase"
  cp "$tmp/newbase" "$baseline"
  echo "flag-parity: wrote $(grep -vc '^#' "$baseline") baseline rows to $baseline"
  exit 0
fi

if [ -n "$baseline" ] && [ -f "$baseline" ]; then
  awk 'FILENAME == ARGV[1] { ok[$0] = 1; next } !($0 in ok)' "$baseline" "$tmp/drift" > "$tmp/new"
else
  cp "$tmp/drift" "$tmp/new"
fi

if [ "$advisory" = 1 ]; then
  # usage-header flags (leading comment block) that no doc mentions beside the script
  awk -v flist="$tmp/cited" '
    BEGIN { while ((getline p < flist) > 0) ARGV[ARGC++] = p; close(flist) }
    FNR == 1 { inhdr = 1 }
    inhdr && /^#/ {
      line = $0
      while (match(line, /--[A-Za-z][A-Za-z0-9-]*/)) {
        f = substr(line, RSTART, RLENGTH); sub(/-+$/, "", f)
        print FILENAME "\t" f
        line = substr(line, RSTART + RLENGTH)
      }
      next
    }
    inhdr && FNR > 1 && !/^#/ { inhdr = 0 }
  ' > "$tmp/declared.raw" || { echo "flag-parity: cannot read a cited script; refusing to report clean" >&2; exit 2; }
  sort -u "$tmp/declared.raw" > "$tmp/declared"
  cut -f2,3 "$tmp/mentions" | sort -u > "$tmp/documented"
  comm -23 "$tmp/declared" "$tmp/documented" | sed 's/^/advisory: undocumented in any doc: /' | tr '\t' ' '
fi

if [ -s "$tmp/new" ]; then
  while IFS="$(printf '\t')" read -r doc script flag; do
    echo "$doc: names $flag but $script has no such flag"
  done < "$tmp/new"
  echo "flag-parity: $(wc -l < "$tmp/new" | tr -d ' ') doc flag(s) missing from the script they cite (fix the doc, or add the row to the baseline)" >&2
  exit 1
fi
echo "flag-parity: clean"
exit 0
