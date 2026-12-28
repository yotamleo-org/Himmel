#!/usr/bin/env bash
# proofs-join.sh <driver-dir> <out-prefix> <part.tsv>... - join the night run's parts into one list.
# Exit 1 for incomplete coverage, 2 for usage, refused paths or processing errors.
set -uo pipefail
export LC_ALL=C

[ $# -ge 3 ] || { echo "usage: proofs-join.sh <driver-dir> <out-prefix> <part.tsv>..." >&2; exit 2; }
dir=$1 out=$2
shift 2
. "${BASH_SOURCE[0]%/*}/../lib/prim.sh" || exit 2
root=$(pwd -P)
for part in "$@"; do
    [ ! -L "$part" ] || { echo "proofs-join: a part is a link: $part" >&2; exit 2; }
    case "$part" in */*) real=$(canon_path "${part%/*}") || exit 2 ;; *) real=$root ;; esac
    real=$real/${part##*/}
    case "$real" in
        "$root"/*) cat -- "$real" || exit 2 ;;
        *) echo "proofs-join: a part outside the working directory: $part" >&2; exit 2 ;;
    esac
done > "$out-all.tsv" || exit 2
awk -F'\t' '$2 != "holds" && $2 != "skipped"' "$out-all.tsv" > "$out-failing.tsv" || exit 2
awk -F'\t' 'NF < 3 || $2 !~ /^(holds|broken|timeout|obsolete-target|skipped)$/ { exit 1 }' "$out-all.tsv" ||
    { echo "proofs-join: incomplete or unknown driver result" >&2; exit 1; }
want=$(find "$dir/" -maxdepth 1 -type f -name '*.sh' | sort) || exit 2  # gnu-ok: BSD find supports -maxdepth
got=$(cut -f1 "$out-all.tsv" | sort) || exit 2
if [ -z "$want" ] || [ "$want" != "$got" ]; then
    echo "proofs-join: the list does not name every driver exactly once" >&2
    diff <(printf '%s\n' "$want") <(printf '%s\n' "$got") | head -20 >&2
    exit 1
fi
