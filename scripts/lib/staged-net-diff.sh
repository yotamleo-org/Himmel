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

sub quote_diff_path {
    my ($prefix, $p) = @_;
    my $full = "$prefix$p";
    return $full unless $full =~ /["\\\x00-\x1f\x7f]/;
    my %esc = (
        "\\" => "\\\\", "\"" => "\\\"",
        "\a" => "\\a",  "\b" => "\\b",
        "\t" => "\\t",  "\n" => "\\n",
        "\x0b" => "\\v", "\f" => "\\f",
        "\r" => "\\r",
    );
    $full =~ s/(["\\\x00-\x1f\x7f])/exists $esc{$1} ? $esc{$1} : sprintf("\\%03o", ord($1))/ge;
    return "\"$full\"";
}

sub rename_source {
    my ($parent, $target) = @_;
    local $/ = "\0";
    open my $ad, '-|', 'git', '--literal-pathspecs', 'diff', '--cached', '--no-renames',
        '--diff-filter=AD', '--name-status', '-z', $parent, '--' or die $!;
    my ($has_d, $has_a) = (0, 0);
    while (defined(my $st = <$ad>)) {
        chomp $st;
        my $name = <$ad>;
        defined $name or die "truncated status against $parent";
        chomp $name;
        $has_d = 1 if $st eq 'D';
        $has_a = 1 if $st eq 'A' && $name eq $target;
    }
    close $ad or die "cannot inspect changes against $parent";
    return undef unless $has_d && $has_a;
    open my $ren, '-|', 'git', 'diff', '--cached', '--find-renames', '-l0',
        '--diff-filter=R', '--name-status', '-z', $parent, '--' or die $!;
    my $found;
    while (defined(my $st = <$ren>)) {
        chomp $st;
        my $old = <$ren>;
        my $new = <$ren>;
        defined $old && defined $new or die "truncated rename against $parent";
        chomp $old;
        chomp $new;
        $found = $old if $new eq $target;
    }
    close $ren or die "cannot inspect renames against $parent";
    return $found;
}

my $find_renames = 0;
if (@ARGV && $ARGV[0] eq '--find-renames') {
    $find_renames = 1;
    shift @ARGV;
}
my ($path, @parents) = @ARGV;
my (%count, %text);
for my $parent (@parents) {
    my $src = $find_renames ? rename_source($parent, $path) : undef;
    my @cmd = (
        'git', '--literal-pathspecs', '-c', 'diff.outputIndicatorNew=+',
        'diff', '--cached',
        (defined $src ? ('--find-renames', '-l0') : ('--no-renames')),
        '--no-ext-diff', '--no-textconv', '--no-color',
        '--output-indicator-new=+', '--output-indicator-old=-', '--output-indicator-context= ',
        '--text', '--inter-hunk-context=0', '-U0', $parent, '--',
        (defined $src ? ($src, $path) : ($path)),
    );
    open my $diff, '-|', @cmd or die $!;
    my $line;
    while (<$diff>) {
        if (/^@@ -[0-9,]+ \+(\d+)(?:,\d+)? @@/) { $line = $1; next; }
        next unless defined $line && /^\+(.*)/s;
        $count{$line}++;
        $text{$line++} = $1;
    }
    close $diff or die "cannot diff against $parent";
}
my $qa = quote_diff_path('a/', $path);
my $qb = quote_diff_path('b/', $path);
print "diff --git $qa $qb\n+++ $qb\n";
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
