#!/usr/bin/env bash
# Pre-push hook: verify npm package signatures via `npm audit signatures`.
# Catches tampered tarballs and registry-substitution attacks that plain
# `npm audit` does not detect.
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -euo pipefail

# shellcheck source=scripts/lib/git-clean.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/git-clean.sh"
git_env_scrub
unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS

listing="$(mktemp -t npmsig.XXXXXX)" || { echo "ERROR: mktemp failed — cannot enumerate packages to verify." >&2; exit 1; }
trap 'rm -f "$listing"' EXIT
if ! {
    git ls-files -z ':(glob)**/package.json' ':(exclude,glob)**/node_modules/**' ':(exclude)scripts/lanes/bench/fixtures/*' &&
        { [ ! -d scripts ] || find scripts -maxdepth 3 -name package.json -not -path '*/node_modules/*' -print0; }
} >"$listing" || ! (export LC_ALL=C; sort -zu -o "$listing" "$listing"); then
    echo "ERROR: the package folders could not be listed — cannot enumerate packages to verify." >&2
    exit 1
fi
pkgs=()
while IFS= read -r -d '' _line; do
    if [ ! -e "$_line" ] && [ ! -L "$_line" ] && [ ! -d "$(dirname "$_line")/node_modules" ]; then
        echo "→ npm audit signatures: skipping $(dirname "$_line") — package.json is not on disk and nothing is installed there"
        continue
    fi
    pkgs+=("$_line")
done <"$listing"

if [ ${#pkgs[@]} -eq 0 ]; then
    echo "→ npm audit signatures: no package.json found — nothing to verify"
    exit 0
fi

echo "→ npm audit signatures: package folders read:"
for pkg in "${pkgs[@]}"; do echo "     $(dirname "$pkg")"; done

NPM_MIN_MAJOR=11
npm_checked=0
npm_ok=0
require_npm() {
    if [ "$npm_checked" -eq 0 ]; then
        npm_checked=1
        local ver major
        ver="$(npm --version 2>/dev/null | head -1 | tr -d '\r' || true)"
        major="${ver%%.*}"
        case "$major" in
            ''|*[!0-9]*)
                echo "ERROR: npm did not report a usable version (got: '$ver')." >&2
                echo "       npm >= $NPM_MIN_MAJOR is required to verify registry signatures." >&2 ;;
            *)
                if [ "$major" -ge "$NPM_MIN_MAJOR" ]; then
                    npm_ok=1
                else
                    echo "ERROR: npm $ver is too old to verify registry signatures — need npm >= $NPM_MIN_MAJOR." >&2
                    echo "       npm < $NPM_MIN_MAJOR bundles a registry public key that expired 2025-01-29, so" >&2
                    echo "       every package fails with EEXPIREDSIGNATUREKEY. That is a stale verifier," >&2
                    echo "       not a tampered package. Debian/Ubuntu's apt npm is 9.2.0." >&2
                    echo "       Fix: sudo npm install -g npm@$NPM_MIN_MAJOR" >&2
                    echo "       Pin the major — npm@latest is npm 12, which refuses node 22.22.x with" >&2
                    echo "       EBADENGINE. Re-check with \`npm --version\` (the upgrade lands in" >&2
                    echo "       /usr/local/bin, so a shell that resolves /usr/bin first still sees 9)." >&2
                fi ;;
        esac
    fi
    [ "$npm_ok" -eq 1 ]
}

fail=0
for pkg in "${pkgs[@]}"; do
    dir=$(dirname "$pkg")

    if [ -f "$dir/bun.lock" ] || [ -f "$dir/bun.lockb" ]; then
        echo "→ npm audit signatures: skipping $dir — bun lockfile present (not an npm package)"
        continue
    fi
    if grep -q '"bun install' "$dir/package.json" 2>/dev/null; then
        echo "→ npm audit signatures: skipping $dir — package.json scripts use 'bun install' (bun package, not npm)"
        continue
    fi

    if [ ! -e "$pkg" ] && [ ! -L "$pkg" ]; then
        echo "ERROR: $pkg is missing, but $dir/node_modules is there — its packages cannot be verified." >&2
        echo "       Restore the file (git checkout -- $pkg) or remove $dir/node_modules." >&2
        fail=1
        continue
    fi

    if (cd "$dir" && node -e 'const p=JSON.parse(require("fs").readFileSync("package.json","utf8"));const n=Object.keys(p.dependencies||{}).length+Object.keys(p.optionalDependencies||{}).length+Object.keys(p.peerDependencies||{}).length+Object.keys(p.bundleDependencies||p.bundledDependencies||{}).length;process.exit(n?1:0)') 2>/dev/null; then
        echo "→ npm audit signatures: skipping $dir — no production/optional/peer dependencies (nothing to verify)"
        continue
    fi

    if [ ! -d "$dir/node_modules" ]; then
        echo "ERROR: npm audit signatures cannot run in $dir — no node_modules." >&2
        echo "       Run \`npm ci\` in $dir before pushing." >&2
        fail=1
        continue
    fi
    if ! require_npm; then fail=1; continue; fi
    echo "→ npm audit signatures (production) in $dir"
    if ! (cd "$dir" && npm audit signatures --omit=dev); then
        fail=1
    fi
done

if [ $fail -ne 0 ]; then
    echo "" >&2
    echo "ERROR: npm audit signatures failed (see per-package output above)." >&2
    echo "       The offending package(s) are listed in the output above." >&2
    echo "       Remediation: \`npm ci\` in the affected dir to re-install from" >&2
    echo "       the registry; if the failure persists, the package may be" >&2
    echo "       tampered or unsigned — investigate before pushing." >&2
    echo "" >&2
    echo "       NOTE: there is no per-package allowlist in this hook —" >&2
    echo "       intentionally. Legitimate unsigned packages (e.g. pre-signing-" >&2
    echo "       era deps) must be evaluated by hand; only \`git push --no-verify\`" >&2
    echo "       bypasses the gate. Document the bypass reason in the PR." >&2
fi

exit $fail
