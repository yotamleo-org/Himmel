#!/usr/bin/env bash
# scripts/handover/move-renamed-dirs.sh — rewrite one rename slice's old directory and path spellings in a handover tree.
# Exit: 0 done or nothing pending, 1 --check found pending work, 2 refused (nothing changed).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"

help_text() {
  cat <<'EOF'
move-renamed-dirs.sh — rewrite one rename slice's old directory and path spellings in a handover tree.

Reads directory and path rows for --slice from the alias registry and rewrites
matching old spellings in regular *.md and *.sh files under --handover-root
(.git pruned, symlinks skipped, nothing staged). Matches whole path runs only
and skips any pair whose new spelling already appears on that line. Idempotent.

Usage:
  move-renamed-dirs.sh --slice <S> --handover-root <dir> [--registry <file>] [--check | --dry-run]
  move-renamed-dirs.sh -h | --help

Options:
  --slice <S>           Slice name in column 5 of the registry (required).
  --handover-root <dir> Handover directory to scan or rewrite (required).
  --registry <file>     Alias registry TSV (default: scripts/lib/rename-aliases.tsv).
  --dry-run             Print "<count><TAB><file>" and totals without modifying files.
  --check               Like --dry-run, but exit 1 when any replacements are pending.
                        Mutually exclusive with --dry-run.
  -h, --help            Show this help and exit 0.

Exit codes:
  0  Done, nothing pending, or --help.
  1  --check found pending replacements.
  2  Bad arguments, missing registry or directory, no rows for slice, or failure.
EOF
}

usage() {
  echo "usage: move-renamed-dirs.sh --slice <S> --handover-root <dir> [--registry <file>] [--check | --dry-run]" >&2
  exit 2
}
registry="$HERE/../lib/rename-aliases.tsv" slice='' root='' mode=apply
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) help_text; exit 0 ;;
    --slice) [ $# -ge 2 ] || usage; slice=$2; shift 2 ;;
    --registry) [ $# -ge 2 ] || usage; registry=$2; shift 2 ;;
    --handover-root) [ $# -ge 2 ] || usage; root=$2; shift 2 ;;
    --check) [ "$mode" = apply ] || usage; mode=check; shift ;;
    --dry-run) [ "$mode" = apply ] || usage; mode=dry; shift ;;
    *) usage ;;
  esac
done
[ -n "$slice" ] && [ -n "$root" ] || usage
[ -f "$registry" ] || { echo "move-renamed-dirs: registry missing: $registry" >&2; exit 2; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/move-renamed-dirs.XXXXXX")" || exit 2 # prim-ok: the script sources no lib so it runs on either tree layout
trap 'rm -rf "$tmp"' EXIT
awk -F'\t' -v s="$slice" '!/^[[:space:]]*#/ && $5 == s && ($3 == "directory" || $3 == "path") && $1 != "" && $2 != "" { print $1 "\t" $2 "\t" $3 }' \
  "$registry" > "$tmp/rows" || exit 2
[ -s "$tmp/rows" ] || { echo "move-renamed-dirs: no directory or path rows for slice $slice in $registry" >&2; exit 2; }

# shellcheck disable=SC2016  # perl source: $ must not expand here
REWRITE='
use strict; use warnings;
my ($mode, $rows) = @ARGV;
open my $rf, "<", $rows or die "rows: $!\n";
my @r;
while (<$rf>) { chomp; my ($o, $n) = split /\t/; push @r, [$o, $n] }
close $rf;
@r = sort { length($b->[0]) <=> length($a->[0]) } @r;
my @re = map { my $q = quotemeta $_->[0]; qr/(?<![A-Za-z0-9_.-])$q(?![A-Za-z0-9_-])(?!\.[A-Za-z0-9_])/ } @r;
local $/ = "\0";
while (my $f = <STDIN>) {
  chomp $f;
  next if -l $f || ! -f $f;
  open my $in, "<:raw", $f or die "$f: $!\n";
  my @lines = do { local $/ = "\n"; <$in> };
  close $in;
  my $n = 0;
  for my $l (@lines) {
    my $orig = $l;
    for my $i (0 .. $#r) {
      next if index($orig, $r[$i][1]) >= 0;
      my $c = ($l =~ s/$re[$i]/$r[$i][1]/g);
      $n += $c || 0;
    }
  }
  next unless $n;
  print "$n\t$f\n";
  next unless $mode eq "apply";
  open my $out, ">:raw", $f or die "$f: $!\n";
  print {$out} @lines or die "$f: $!\n";
  close $out or die "$f: $!\n";
}
'
rewrite() { perl -e "$REWRITE" "$1" "$tmp/rows"; }

report() {
  [ -s "$1" ] || return 0
  cat "$1" # read-sink-ok: callers pass only this script's own rewrite output under $tmp
  awk -F'\t' '{ n += $1 } END { printf "total: %d replacements in %d files\n", n, NR }' "$1"
  return 1
}

[ -d "$root" ] || { echo "move-renamed-dirs: not a directory: $root" >&2; exit 2; }
find "$root" -name .git -prune -o -type f \( -name '*.md' -o -name '*.sh' \) -print0 > "$tmp/files" || exit 2
case "$mode" in apply) how=apply ;; *) how=count ;; esac
rewrite "$how" < "$tmp/files" > "$tmp/out" || { echo "move-renamed-dirs: rewrite under $root failed" >&2; exit 2; }
if report "$tmp/out"; then exit 0; fi
[ "$mode" = check ] && exit 1
exit 0
