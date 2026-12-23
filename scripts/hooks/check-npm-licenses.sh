#!/usr/bin/env bash
# Pre-push hook: enforce production-dependency license allowlist.
# Enumerates EVERY committed package.json via `git ls-files` (tracked files
# only), so plugins under marketplace/ and plugins/ are covered too — not just
# the packages under scripts/. The node_modules pathspec exclude is defensive:
# `git ls-files` already omits untracked nested worktrees + dependency trees.
# Installs license-checker independently of the inspected dependency trees.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

ALLOWED="MIT;ISC;BSD-2-Clause;BSD-3-Clause;Apache-2.0;CC0-1.0;Unlicense;0BSD;Python-2.0;PSF-2.0"

if ! pkgs_raw=$(git ls-files '*package.json' ':(exclude)*/node_modules/*' ':(exclude)scripts/lanes/bench/fixtures/*' ':(exclude).github/claude-cli/*'); then
    echo "ERROR: 'git ls-files' failed — cannot enumerate packages to license-check." >&2
    exit 1
fi
pkgs=()
if [ -n "$pkgs_raw" ]; then
    while IFS= read -r _line; do pkgs+=("$_line"); done <<<"$pkgs_raw"
fi

if [ ${#pkgs[@]} -eq 0 ]; then
    echo "→ license-checker: no committed package.json found — nothing to check"
    exit 0
fi

scanner_dir=
trap '[ -z "$scanner_dir" ] || rm -rf "$scanner_dir"' EXIT
fail=0
for pkg in "${pkgs[@]}"; do
    dir=$(dirname "$pkg")
    if { [ -f "$dir/bun.lock" ] || [ -f "$dir/bun.lockb" ]; } && [ ! -f "$dir/package-lock.json" ]; then
        echo "→ license-checker: $dir is bun-managed (bun lockfile, no package-lock.json) — skipping npm license check (bun deps covered by bun-suites)"
        continue
    fi
    if [ ! -d "$dir/node_modules" ]; then
        if [ -f "$dir/package-lock.json" ]; then
            echo "→ license-checker: node_modules missing in $dir — running 'npm ci --omit=dev --ignore-scripts'"
            if ! (cd "$dir" && npm ci --omit=dev --ignore-scripts); then
                echo "ERROR: 'npm ci --omit=dev --ignore-scripts' failed in $dir — cannot license-check." >&2
                echo "       The install itself broke; fix it (e.g. lockfile drift, registry auth) before pushing." >&2
                fail=1
                continue
            fi
        else
            echo "→ license-checker: node_modules + package-lock.json missing in $dir — falling back to 'npm install --omit=dev --ignore-scripts'"
            if ! (cd "$dir" && npm install --omit=dev --ignore-scripts); then
                echo "ERROR: 'npm install --omit=dev --ignore-scripts' failed in $dir — cannot license-check." >&2
                echo "       The install itself broke; fix it before pushing." >&2
                fail=1
                continue
            fi
        fi
    fi
    if [ -z "$scanner_dir" ]; then
        # prim-ok: fixed external root must not honor an inspected-tree TMPDIR
        scanner_dir=$(mktemp -d /tmp/himmel-license-checker.XXXXXX) || exit 1
        scanner_dir=$(cd "$scanner_dir" && pwd -P) || exit 1
        cp "$SCRIPT_DIR/license-scanner/package.json" "$SCRIPT_DIR/license-scanner/package-lock.json" "$scanner_dir/"
        if ! (cd "$scanner_dir" && npm ci --include=dev --ignore-scripts --no-audit --no-fund --prefix "$scanner_dir"); then
            echo "ERROR: independent license-checker install failed — cannot license-check." >&2
            exit 1
        fi
    fi
    target_dir=$(cd "$dir" && pwd -P)
    echo "→ license-checker in $dir (allowed: $ALLOWED)"
    if ! (cd "$scanner_dir" && "$scanner_dir/node_modules/.bin/license-checker" --start "$target_dir" --production --excludePrivatePackages --onlyAllow="$ALLOWED"); then
        fail=1
    fi
done

if [ $fail -ne 0 ]; then
    echo ""
    echo "ERROR: license check failed (see per-package output above)." >&2
    echo "       For an unknown license: remove the dep, or update the allowlist" >&2
    echo "       in scripts/hooks/check-npm-licenses.sh after confirming it is acceptable." >&2
fi

exit $fail
