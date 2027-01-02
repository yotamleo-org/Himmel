#!/usr/bin/env bash
# What the scans of a pull request read: its changed files, or the whole tree when a scan's own rules change or the change cannot be worked out.
# Usage: scan-scope.sh <out dir>, from the top of a checkout of GitHub's merge commit with its parents, or of a merge queue's entry, which has one.
# Prints for GITHUB_OUTPUT: secrets= and shell= all | files | none, packages= true | false. For files, <out dir>/tree is a git repository of the changed files alone.
set -uo pipefail
[ "$#" = 1 ] || { echo "usage: scan-scope.sh <out dir>" >&2; exit 2; }
case "$1" in /*) out=$1 ;; *) out=$PWD/$1 ;; esac
tree=$out/tree
mkdir -p "$tree" || exit 2

everywhere='\.github/workflows/pr\.yml|scripts/ci/scan-scope\.sh'
secret_rules="$everywhere|\\.gitleaks\\.toml|(.*/)?\\.(gitleaksignore|gitattributes)|scripts/ci/check-packed-files\\.py"
shell_rules="$everywhere|scripts/ci/(test-)?check-bash32-parse\\.sh|scripts/lib/(prim|sha256-bin|git-clean)\\.sh"
package_rules="$everywhere|(.*/)?(package\\.json|package-lock\\.json|npm-shrinkwrap\\.json|bun\\.lockb?|bunfig\\.toml|\\.npmrc|\\.bun-version|uv\\.lock|pyproject\\.toml)|scripts/hooks/check-(lockfile-integrity|uv-lock|npm-audit|npm-licenses|npm-audit-signatures)\\.sh|scripts/hooks/license-scanner/.*"

absent() {
    grep -qzxE "$1" "$2"
    [ "$?" = 1 ]
}
changed_tree() {
    { [ "${GITHUB_EVENT_NAME:-}" = merge_group ] || git rev-parse -q --verify 'HEAD^2^{commit}' > /dev/null; } \
        && git diff --name-only -z --no-renames HEAD^1 HEAD > "$out/touched" \
        && git diff --name-only -z --diff-filter=ACMRT HEAD^1 HEAD > "$out/changed" \
        && git checkout-index -z --stdin --prefix="$tree/" < "$out/changed" \
        && git init -q "$tree" \
        && git -C "$tree" add -f -A \
        && [ "$(git -C "$tree" ls-files -z | tr -cd '\0' | wc -c)" -eq "$(tr -cd '\0' < "$out/changed" | wc -c)" ] \
        && cp .gitleaks.toml "$tree/"
}

secrets=all shell=all packages=true
if changed_tree >&2; then
    if absent "$secret_rules" "$out/touched"; then
        if [ -s "$out/changed" ]; then secrets=files; else secrets=none; fi
    fi
    if absent "$shell_rules" "$out/touched"; then
        linked=$(git -C "$tree" ls-files -s -- '*.sh' | grep -c '^120000 ')
        if absent '.*\.sh' "$out/changed"; then shell=none; elif [ "$linked" = 0 ]; then shell=files; fi
    fi
    if absent "$package_rules" "$out/touched"; then packages=false; fi
fi
printf 'secrets=%s\nshell=%s\npackages=%s\n' "$secrets" "$shell" "$packages"
