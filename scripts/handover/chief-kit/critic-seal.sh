#!/usr/bin/env bash
# scripts/handover/chief-kit/critic-seal.sh - seal a saved critic return to the bytes the
# critic read.
#
# Usage: critic-seal.sh <verdict-file> <file-the-critic-read> <sha256-the-critic-quoted>
#
# Inserts `CONTENT-SHA256 <sha> <path of the file, relative to the verdict file's folder>` directly
# above the verdict line (the last non-blank line stays `SPEC|PLAN CLEAN` or `... FINDINGS <n>`; a page
# critic return `<page>.critic-page-r<n>.md` ends `PAGE CLEAN` or `PAGE FINDINGS <n>` and adds no ledger row).
# `chief-route.ts send-file` re-hashes the named file and refuses a spec or plan page whose bytes
# changed after the critic read them. Refuses, and leaves the verdict file untouched, when:
#   - the verdict file or the read file is missing, or the verdict file's last line is no verdict;
#   - the verdict file holds a `<task-notification>` block lacking a `<tool-use-id>` or an `<output-file>`
#     (a pasted completion notice, not the critic's return; the refusal names the cause);
#   - the verdict file does not itself quote the sha (the critic's return is the proof of what it read);
#   - the read file on disk no longer hashes to the quoted sha (it changed since the critic read it);
#   - the verdict file already seals that same file. A critic that read several files (the spec and its
#     rendered page) gets one seal per distinct file, so run the helper once per file read;
#   - the return is a round past the five free rounds of its kind that nothing opens: neither a blocking
#     finding (round six) nor a `round-critical` record (`chief-route.ts critic-round-check`), which also records a ledger row for the return once its
#     specs root is seeded, and refuses when it cannot. A new critic name or a scope edit does not restart the count.
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 1
# shellcheck source=../../lib/prim.sh
. "$HERE/../../lib/prim.sh" || { echo "critic-seal: cannot load primitives" >&2; exit 1; }

die() { echo "critic-seal: $*" >&2; exit 1; }

[ "$#" -eq 3 ] || die "usage: critic-seal.sh <verdict-file> <file-the-critic-read> <sha256-the-critic-quoted>"
verdict=$1; read_file=$2; quoted=$3

notice_check() {
  awk '
    {
      t = $0; sub(/^[ \t]*/, "", t)
      n = 0; while (substr(t, n + 1, 1) == "`") n++
      if (n >= 3 && (fence || substr(t, n + 1) !~ /`/)) {
        if (!fence) fence = n
        else if (n >= fence && substr(t, n + 1) ~ /^[ \t]*$/) fence = 0
        next
      }
      if (fence) next
      line = $0
      gsub(/`+[^`]*`+/, " ", line)
      while (line != "") {
        op = index(line, "<task-notification>")
        cl = index(line, "</task-notification>")
        if (!inb) {
          if (!op) break
          inb = 1; id = 0; of = 0; line = substr(line, op + 19)
          continue
        }
        if (op && (!cl || op < cl)) { bad = 1; id = 0; of = 0; line = substr(line, op + 19); continue }
        seg = cl ? substr(line, 1, cl - 1) : line
        if (seg ~ /<tool-use-id>[ \t]*[^< \t][^<]*<\/tool-use-id>/) id = 1
        if (seg ~ /<output-file>[ \t]*[^< \t][^<]*<\/output-file>/) of = 1
        if (!cl) break
        if (!id || !of) bad = 1
        inb = 0; line = substr(line, cl + 20)
      }
    }
    END { if (fence || (inb && (!id || !of))) bad = 1; if (bad) print "bad" }
  ' "$1"
}

[ -f "$verdict" ] || die "verdict file not found: $verdict"
[ -f "$read_file" ] || die "file the critic read not found: $read_file"
[[ "$quoted" =~ ^[0-9a-f]{64}$ ]] || die "not a sha256 (64 lowercase hex): $quoted"

notice_refusal=$(notice_check "$verdict") || die "cannot scan $verdict for a pasted completion notice"
[ -z "$notice_refusal" ] || die "$verdict holds a task-notification block with no tool-use-id or no output-file; a completion notice pasted into a verdict file is not the critic's own return, so the seal refuses it"

# Each reader below consumes the whole file before the match: a `grep -q` at the end of a pipe exits
# at its first hit, and under pipefail the upstream grep then dies of SIGPIPE on a large return.
return_text=$(grep -v '^CONTENT-SHA256 ' "$verdict")

read_cr=$'\r'; read_nbsp=$'\xc2\xa0'; read_hex='^[0-9a-fA-F]{7,}$'; read_sha='^[0-9a-fA-F]{64}$'
read_head='^READ(-[A-Z0-9]+)?([[:space:]]|'"$read_nbsp"')*([^[:space:]]*)'
read_sha_first='^READ(-SHA256)?\ [0-9a-f]{64}\ {1,2}[^[:space:]][^'"$read_cr"']*$'
read_path_first='^READ(-SHA256)?\ /([^'"$read_cr"']*[^[:space:]])?\ [0-9a-f]{64}$'
read_lines=$(grep -nE "^READ(-[A-Z0-9]+)?([[:space:]]|$read_nbsp|\$)" "$verdict"); read_scan=$?
[ "$read_scan" -le 1 ] || die "cannot scan $verdict for READ lines"
while IFS= read -r numbered; do
  [ -n "$numbered" ] || continue
  lineno=${numbered%%:*}; text=${numbered#*:}
  [[ "$text" =~ $read_head ]]; read_first=${BASH_REMATCH[3]}
  read_trim=${text//$read_nbsp/ }; read_trim=${read_trim%"${read_trim##*[![:space:]]}"}; read_last=${read_trim##*[[:space:]]}
  if [ -n "$read_first" ] && [[ "$read_first" != /* ]] && ! [[ "$read_first" =~ $read_hex ]] && ! [[ "$read_last" =~ $read_sha ]]; then continue; fi
  read_exotic=$(LC_ALL=C; case "$text" in *[!\ -~$'\t']*) echo yes ;; esac)
  [ -z "$read_exotic" ] || die "$verdict:$lineno: malformed READ line '$text'; a READ quote holds printable ASCII only, so no seal is written"
  [[ "$text" =~ $read_sha_first || "$text" =~ $read_path_first ]] \
    || die "$verdict:$lineno: malformed READ line '$text'; a READ quote is 'READ <sha256> <path>' or 'READ <absolute path> <sha256>', so no seal is written"
done <<<"$read_lines"

grep -qwF -- "$quoted" <<<"$return_text" || die "$verdict does not quote $quoted; the critic's return must quote the sha256 of the file it read, or the seal would only vouch for whatever is on disk now"

actual=$(sha256sum "$read_file" | cut -d' ' -f1)
[ "$actual" = "$quoted" ] || die "$read_file hashes to $actual, not the $quoted the critic quoted; it changed since the critic read it, re-run the critic"

last=$(awk 'NF { l = $0 } END { print l }' "$verdict")
if [[ "$(basename "$verdict")" =~ \.critic-page-r[0-9]+\.md$ ]]; then
  [[ "$last" =~ ^[[:space:]]*PAGE\ (CLEAN|FINDINGS\ [0-9]+)[[:space:]]*$ ]] \
    || die "$verdict last line is '$last', not PAGE CLEAN or PAGE FINDINGS <n>"
else
  [[ "$last" =~ ^[[:space:]]*(SPEC|PLAN)\ (CLEAN|FINDINGS\ [0-9]+)[[:space:]]*$ ]] \
    || die "$verdict last line is '$last', not SPEC|PLAN CLEAN or SPEC|PLAN FINDINGS <n>"
fi

verdict_dir=$(cd "$(dirname "$verdict")" && pwd -P) || die "cannot enter the verdict file's folder"
read_abs="$(cd "$(dirname "$read_file")" && pwd -P)/$(basename "$read_file")" || die "cannot resolve $read_file"
rel=$(python3 -I -c 'import os, sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$read_abs" "$verdict_dir") || die "cannot relativise $read_file"
sealed_paths=$(grep '^CONTENT-SHA256 ' "$verdict" | cut -d' ' -f3-)
if grep -qxF -- "$rel" <<<"$sealed_paths"; then die "$verdict already seals $rel"; fi

round_refusal=$(bun "$HERE/../../telegram/chief-route.ts" critic-round-check "$verdict" "$read_file" 2>&1) || die "$round_refusal"

awk -v seal="CONTENT-SHA256 $quoted $rel" '
  { line[NR] = $0; if ($0 ~ /[^[:space:]]/) last = NR }
  END { for (i = 1; i <= NR; i++) { if (i == last) print seal; print line[i] } }
' "$verdict" | atomic_write "$verdict" || die "could not write $verdict"
