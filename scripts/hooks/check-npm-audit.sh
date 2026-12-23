#!/usr/bin/env bash
# Pre-push hook: run `npm audit` on every top-level package.json in the repo.
# Blocks push on high or critical production-dep vulnerabilities.
set -euo pipefail

if ! pkgs_raw=$(git ls-files '*package.json' ':(exclude)*/node_modules/*' ':(exclude)scripts/lanes/bench/fixtures/*'); then
    echo "ERROR: 'git ls-files' failed — cannot enumerate packages to audit." >&2
    exit 1
fi
pkgs=()
if [ -n "$pkgs_raw" ]; then
    while IFS= read -r _line; do pkgs+=("$_line"); done <<<"$pkgs_raw"
fi

if [ ${#pkgs[@]} -eq 0 ]; then
    echo "→ npm audit: no committed package.json found — nothing to audit"
    exit 0
fi

is_transport_error() {
    grep -Eqi \
        'audit endpoint returned an error|ENOAUDIT|ENOTFOUND|ECONNREFUSED|ECONNRESET|ETIMEDOUT|Bad Request|code E[45][0-9]{2}' \
        <<< "$1"
}

fail=0
indeterminate=0
for pkg in "${pkgs[@]}"; do
    dir=$(dirname "$pkg")

    if [ -f "$dir/bun.lock" ] || [ -f "$dir/bun.lockb" ]; then
        echo "→ npm audit: skipping $dir — bun lockfile present (not an npm package)"
        continue
    fi
    if grep -q '"bun install' "$dir/package.json" 2>/dev/null; then
        echo "→ npm audit: skipping $dir — package.json scripts use 'bun install' (bun package, not npm)"
        continue
    fi

    if [ ! -d "$dir/node_modules" ]; then
        if [ -f "$dir/package-lock.json" ]; then
            echo "→ npm audit: node_modules missing in $dir — running 'npm ci --omit=dev --ignore-scripts'"
            if ! (cd "$dir" && npm ci --omit=dev --ignore-scripts); then
                echo "ERROR: 'npm ci --omit=dev --ignore-scripts' failed in $dir — cannot npm audit." >&2
                echo "       The install itself broke; fix it (e.g. lockfile drift, registry auth) before pushing." >&2
                fail=1
                continue
            fi
        else
            echo "ERROR: no package-lock.json in $dir — cannot npm audit." >&2
            echo "       Generate it first: npm install --package-lock-only (in $dir)" >&2
            fail=1
            continue
        fi
    fi
    echo "→ npm audit in $dir"
    audit_rc=0
    if audit_out=$(cd "$dir" && npm audit --omit=dev --audit-level=high 2>&1); then
        :
    else
        audit_rc=$?
    fi
    echo "$audit_out"
    if [ $audit_rc -ne 0 ] && is_transport_error "$audit_out"; then
        echo "→ npm audit: registry error in $dir, retrying..."
        if [ "${NPM_AUDIT_RETRY_SLEEP:-3}" -gt 0 ]; then
            sleep "${NPM_AUDIT_RETRY_SLEEP:-3}"
        fi
        audit_rc=0
        if retry_out=$(cd "$dir" && npm audit --omit=dev --audit-level=high 2>&1); then
            :
        else
            audit_rc=$?
        fi
        echo "$retry_out"
        if [ $audit_rc -eq 0 ]; then
            echo "→ npm audit: registry error in $dir, retry succeeded"
        elif is_transport_error "$retry_out"; then
            indeterminate=1
            registry=$(cd "$dir" && npm config get registry 2>/dev/null) || registry="(unknown — npm config get registry failed)"
            echo "ERROR: npm audit could not reach the registry for $dir (retry) — audit is INDETERMINATE, not a vulnerability finding" >&2
            echo "       registry: $registry" >&2
        else
            fail=1
        fi
    elif [ $audit_rc -ne 0 ]; then
        fail=1
    fi
done

if [ $fail -ne 0 ]; then
    echo ""
    echo "ERROR: npm audit found high/critical vulnerabilities. Push blocked."
    echo "       Run \`npm audit fix\` or \`npm audit --omit=dev\` in the affected package."
fi

if [ $fail -ne 0 ] || [ $indeterminate -ne 0 ]; then
    exit 1
fi
exit 0
