#!/usr/bin/env bash

staged_merge_paths() {
    local head_file=$1 path result=''
    STAGED_NET_PATHS=()
    STAGED_MERGE_PARENTS=()
    while IFS= read -r path || [ -n "$path" ]; do
        case "$path" in ''|*[!0-9a-f]*) echo "invalid merge parent in $head_file" >&2; return 1 ;; esac
        STAGED_MERGE_PARENTS+=("$path")
    done < "$head_file" || return 1
    [ "${#STAGED_MERGE_PARENTS[@]}" -gt 0 ] || { echo "empty $head_file" >&2; return 1; }
    while IFS= read -r -d '' path || { result=$path; false; }; do
        STAGED_NET_PATHS+=("$path")
    done < <(perl - HEAD "${STAGED_MERGE_PARENTS[@]}" <<'PERL' && printf complete
use strict;
use warnings;
local $/ = "\0";
my %index;
open my $entries, '-|', 'git', 'ls-files', '-s', '-z' or die $!;
while (<$entries>) {
    chomp;
    /\A[0-7]+ ([0-9a-f]+) 0\t(.*)\z/s or die "unmerged or unreadable index entry";
    $index{$2} = $1;
}
close $entries or die "cannot read index";
for my $parent (@ARGV) {
    open my $tree, '-|', 'git', 'ls-tree', '-r', '-z', $parent, '--' or die $!;
    while (<$tree>) {
        chomp;
        /\A[0-7]+ \w+ ([0-9a-f]+)\t(.*)\z/s or die "unreadable tree entry";
        delete $index{$2} if exists $index{$2} && $index{$2} eq $1;
    }
    close $tree or die "cannot read parent $parent";
}
print "$_\0" for sort keys %index;
PERL
    )
    [ "$result" = complete ]
}

staged_merge_added_diff() {
    perl - "$@" <<'PERL'
use strict;
use warnings;
my ($path, @parents) = @ARGV;
die "cannot represent control character in diff path" if $path =~ /[\t\r\n]/;
my (%count, %text);
for my $parent (@parents) {
    open my $diff, '-|', 'git', '--literal-pathspecs', '-c', 'diff.outputIndicatorNew=+',
        'diff', '--cached', '--no-renames', '--no-ext-diff', '--no-textconv', '--no-color',
        '--output-indicator-new=+', '--output-indicator-old=-', '--output-indicator-context= ',
        '--text', '--inter-hunk-context=0', '-U0', $parent, '--', $path or die $!;
    my $line;
    while (<$diff>) {
        if (/^@@ -[0-9,]+ \+(\d+)(?:,\d+)? @@/) { $line = $1; next; }
        next unless defined $line && /^\+(.*)/s;
        $count{$line}++;
        $text{$line++} = $1;
    }
    close $diff or die "cannot diff against $parent";
}
print "diff --git a/$path b/$path\n+++ b/$path\n";
my @lines = sort { $a <=> $b } grep { $count{$_} == @parents } keys %count;
while (@lines) {
    my $first = shift @lines;
    my $last = $first;
    $last = shift @lines while @lines && $lines[0] == $last + 1;
    printf "@@ -0,0 +%d,%d @@\n", $first, $last - $first + 1;
    print "+$text{$_}" for $first .. $last;
}
PERL
}
