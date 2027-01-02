#!/usr/bin/env bash
# Usage: before-reviews.sh --title-file FILE --body-file FILE [--recording FOLDER], from the top of a clean branch; HIMMEL_REPO is the main checkout.
# Writes the generated pages and lists again, in a commit of its own, then runs the small checks of the upload.
# Exit: 0 green, 1 something named above is red, 2 it could not run.
set -uo pipefail
die() { echo "before-reviews: $*" >&2; exit 2; }
case "${HIMMEL_REPO:-}" in /*) ;; *) die "use an absolute HIMMEL_REPO" ;; esac
title=""
for ((i = 1; i < $#; i++)); do
    if [ "${!i}" = --title-file ]; then i=$((i + 1)); title=${!i}; fi
done
[ -f "$title" ] || die "supply --title-file and --body-file"
state=$(git status --porcelain) || die "this is no checkout"
[ -z "$state" ] || die "commit or remove these first: $(head -n 5 <<< "$state" | paste -sd ' ' -)"

if ! said=$(bash scripts/ci/renew-generated.sh 2>&1); then
    printf 'FAIL generated: a generated page or list cannot be written:\n%s\n' "$said"
    git add -A && git restore --staged --worktree .
    exit 1
fi
state=$(git status --porcelain) || die "the renewed pages cannot be read"
if [ -n "$state" ]; then
    key=$(grep -oE '\[[A-Z][A-Z0-9]*-[0-9]+\]' "$title" | head -n 1)
    model=$(git log -1 --format='%(trailers:key=Co-Authored-By)') || die "the last commit cannot be read"
    if ! git add -A || ! git commit -q -m "chore(docs): $key generated pages and lists are written again" ${model:+-m "$model"}; then die "cannot commit the renewed pages"; fi
    printf 'NOTE generated: new commit %s, look at it and use it from now on:\n%s\n' "$(git rev-parse --short=12 HEAD)" "$said"
fi
echo "PASS generated"
exec bash "$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh" small "$@"
