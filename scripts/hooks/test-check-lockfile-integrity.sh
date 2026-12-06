#!/usr/bin/env bash
# Smoke test for scripts/hooks/check-lockfile-integrity.sh.
#
# Scope: the bun RUNTIME guard and bun RESOLUTION.
#
# Resolution: bun's installer exports ~/.bun/bin from ~/.bashrc, which
# non-interactive shells never source — so a hook, an SSH command, CI or an
# agent sees no bun on a box where the operator's own terminal does, and every
# commit (docs-only included) was blocked. The gate must find bun in the
# installer's known locations, and when it genuinely cannot, block only the
# commits that stage something the lockfile check could be wrong about.
#
# Runtime guard: a canary bun fails
# `bun install --frozen-lockfile` on a lockfile that is in fact clean, and the
# gate used to blame "bun.lock out of sync" — a misleading error that blocked
# every commit on the box while the lockfile was fine. The guard must refuse the
# runtime first, and say how to fix it.
#
# Hermetic: a throwaway git repo holding ONE bun package (no npm package, so
# `npm ci` never runs) plus a stub `bun` first on PATH, so nothing installs and
# nothing touches the network.
#
# Usage: bash scripts/hooks/test-check-lockfile-integrity.sh
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
GATE="$SCRIPT_DIR/check-lockfile-integrity.sh"
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/fixture-tempdir.sh"

BASH_ABS=$(command -v bash)
if [ -z "$BASH_ABS" ]; then
    echo "FATAL: cannot resolve bash on PATH" >&2
    exit 1
fi
case "$BASH_ABS" in
    /*) ;;
    *) echo "FATAL: bash resolved to a non-absolute path ('$BASH_ABS') — this fixture invokes it after a cd and/or as a shim shebang, both of which need an absolute path" >&2; exit 1 ;;
esac

FAILED=0

assert_eq() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label"
    else
        echo "FAIL $label"
        echo "     expected: $expected"
        echo "     actual:   $actual"
        FAILED=$((FAILED + 1))
    fi
}

assert_says() {
    local label="$1" needle="$2" text="$3"
    if grepq "$text" -- "$needle"; then
        echo "PASS $label"
    else
        echo "FAIL $label"
        echo "     output: $text"
        FAILED=$((FAILED + 1))
    fi
}

make_bun_repo() {
    local dir
    dir=$(fixture_mktemp_dir) || return 1
    (
        fixture_enter_git_init_dir "$dir" || exit 1
        git init -q -b main
        git config user.email t@t
        git config user.name t
        mkdir -p scripts/vitals
        echo '{"name":"vitals"}' > scripts/vitals/package.json
        echo '# lockfile' > scripts/vitals/bun.lock
        echo '# docs' > README.md
        git add -A
        git -c commit.gpgsign=false commit -q -m "init"
    ) || { rm -rf "$dir"; return 1; }
    echo "$dir"
}

make_bun_stub() {
    local dir
    dir=$(fixture_mktemp_dir) || return 1
    cat > "$dir/bun" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    --version)
        [ -n "${BUN_STUB_VERSION:-}" ] && printf '%s\n' "$BUN_STUB_VERSION"
        exit 0 ;;
esac
exit 0
STUB
    chmod +x "$dir/bun"
    echo "$dir"
}

make_empty_home() { fixture_mktemp_dir; }

make_bun_home() {
    local dir
    dir=$(fixture_mktemp_dir) || return 1
    mkdir -p "$dir/.bun/bin"
    cat > "$dir/.bun/bin/bun" <<STUB
#!/usr/bin/env bash
case "\$1" in
    --version) printf '%s\n' "$1"; exit 0 ;;
esac
exit 0
STUB
    chmod +x "$dir/.bun/bin/bun"
    echo "$dir"
}

make_bun_install_dir() {
    local dir
    dir=$(fixture_mktemp_dir) || return 1
    mkdir -p "$dir/bin"
    cat > "$dir/bin/bun" <<STUB
#!/usr/bin/env bash
case "\$1" in
    --version) printf '%s\n' "$1"; exit 0 ;;
esac
exit 0
STUB
    chmod +x "$dir/bin/bun"
    echo "$dir"
}

make_no_bun_path() {
    local dir tool tpath
    dir=$(fixture_mktemp_dir) || return 1
    for tool in find git dirname basename head tr bash; do
        tpath=$(command -v "$tool" 2>/dev/null) || { echo "COULD NOT RESOLVE $tool ON PATH" >&2; return 1; }
        printf '#!%s\nexec "%s" "$@"\n' "$BASH_ABS" "$tpath" > "$dir/$tool"
        chmod +x "$dir/$tool"
    done
    echo "$dir"
}

make_stub_git() {
    local dir real_git
    dir=$(fixture_mktemp_dir) || return 1
    real_git=$(command -v git) || return 1
    cat > "$dir/git" <<STUBGIT
#!/usr/bin/env bash
if [ "\$1" = "diff" ]; then
    echo "fatal: simulated unreadable index" >&2
    exit 128
fi
exec "$real_git" "\$@"
STUBGIT
    chmod +x "$dir/git"
    echo "$dir"
}

make_relpath_bun() {
    mkdir -p "$REPO/relbin"
    cat > "$REPO/relbin/bun" <<STUB
#!/usr/bin/env bash
case "\$1" in
    --version) printf '%s\n' "$1"; exit 0 ;;
esac
exit 0
STUB
    chmod +x "$REPO/relbin/bun"
}

REPO=$(make_bun_repo) || exit 1
STUB=$(make_bun_stub) || exit 1
EMPTY_HOME=$(make_empty_home) || exit 1
BUN_HOME=$(make_bun_home "1.4.0") || exit 1
BUN_INSTALL_DIR=$(make_bun_install_dir "1.4.0") || exit 1
NO_BUN_PATH=$(make_no_bun_path) || exit 1
STUBGIT=$(make_stub_git) || exit 1
make_relpath_bun "1.4.0"
trap 'rm -rf "$REPO" "$STUB" "$EMPTY_HOME" "$BUN_HOME" "$BUN_INSTALL_DIR" "$STUBGIT" "$NO_BUN_PATH"' EXIT

missing=""
for tool in find git dirname basename head tr bash; do
    PATH="$NO_BUN_PATH" command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
done
if PATH="$NO_BUN_PATH" command -v bun >/dev/null 2>&1; then
    echo "FAIL fixture control: allowlist PATH still resolves bun"
    FAILED=$((FAILED + 1))
elif [ -n "$missing" ]; then
    echo "FAIL fixture control: allowlist PATH missing required tool(s):$missing"
    FAILED=$((FAILED + 1))
else
    echo "PASS fixture control: allowlist PATH resolves no bun and every required tool"
fi

stage_lockfile() { ( cd "$REPO" && echo "# touched" >> scripts/vitals/bun.lock && git add scripts/vitals/bun.lock ); }
unstage_all()    { ( cd "$REPO" && git reset -q && git checkout -q -- scripts/vitals/bun.lock ); }

stage_docs_change()   { ( cd "$REPO" && echo "# touched" >> README.md && git add README.md ); }
unstage_docs_change() { ( cd "$REPO" && git reset -q && git checkout -q -- README.md ); }

run_gate() {
    ( cd "$REPO" && PATH="$STUB:$PATH" HOME="$EMPTY_HOME" BUN_STUB_VERSION="$1" \
        env -u BUN_INSTALL bash "$GATE" 2>&1 )
}

run_gate_no_path_bun() {
    ( cd "$REPO" && unset BUN_INSTALL && PATH="$NO_BUN_PATH" HOME="${1:-$EMPTY_HOME}" \
        "$BASH_ABS" "$GATE" 2>&1 )
}

rc=0
out=$(run_gate "1.4.1-canary.20260101T140000") || rc=$?
assert_eq "canary bun → gate blocks (exit 1)" "1" "$rc"
assert_says "canary bun → names the stable-bun fix" \
    "install a stable bun release" "$out"
if grepq "$out" 'out of sync'; then
    echo "FAIL canary bun → does NOT blame lockfile drift"
    echo "     output: $out"
    FAILED=$((FAILED + 1))
else
    echo "PASS canary bun → does NOT blame lockfile drift"
fi

rc=0
out=$(run_gate "1.4.0") || rc=$?
assert_eq "release bun → gate passes (exit 0)" "0" "$rc"
assert_says "release bun → the frozen-lockfile check still runs" \
    "frozen-lockfile" "$out"

rc=0
out=$(run_gate "1.4.0+01c4e2fd6") || rc=$?
assert_eq "build-metadata bun → gate blocks (exit 1)" "1" "$rc"
assert_says "build-metadata bun → names the stable-bun fix" \
    "install a stable bun release" "$out"

stage_lockfile
rc=0
out=$(run_gate "") || rc=$?
unstage_all
assert_eq "silent bun + staged lockfile → gate blocks (exit 1)" "1" "$rc"
assert_says "silent bun → names where it looked for bun" \
    "looked in: PATH" "$out"
if grepq "$out" 'out of sync'; then
    echo "FAIL silent bun → does NOT blame lockfile drift"
    echo "     output: $out"
    FAILED=$((FAILED + 1))
else
    echo "PASS silent bun → does NOT blame lockfile drift"
fi

rc=0
out=$(run_gate_no_path_bun "$BUN_HOME") || rc=$?
assert_eq "bun only in \$HOME/.bun/bin → gate passes (exit 0)" "0" "$rc"
assert_says "bun only in \$HOME/.bun/bin → the frozen-lockfile check still runs" \
    "frozen-lockfile" "$out"

stage_lockfile
rc=0
out=$(run_gate_no_path_bun) || rc=$?
unstage_all
assert_eq "no bun + staged lockfile → gate blocks (exit 1)" "1" "$rc"
assert_says "no bun + staged lockfile → names every location it looked in" \
    "looked in: PATH, \$BUN_INSTALL/bin, \$HOME/.bun/bin" "$out"
assert_says "no bun + staged lockfile → names the ~/.local/bin remedy" \
    "ln -sf ~/.bun/bin/bun ~/.local/bin/bun" "$out"

stage_docs_change
rc=0
out=$(run_gate 1.2.3) || rc=$?
assert_eq "installed bun skips docs-only commit" 0 "$rc"
assert_says "docs-only change skips the installed package manager" 'skipping scripts/vitals' "$out"
rc=0
out=$(run_gate_no_path_bun) || rc=$?
unstage_docs_change
assert_eq "no bun + docs-only commit → gate passes (exit 0)" "0" "$rc"
assert_says "no bun + docs-only commit → says it skipped that package" \
    'skipping scripts/vitals' "$out"
assert_says "no bun + docs-only commit → still names every location it looked in" \
    "looked in: PATH, \$BUN_INSTALL/bin, \$HOME/.bun/bin" "$out"

rc=0
out=$(run_gate_no_path_bun) || rc=$?
assert_eq "no bun + empty index → gate blocks (exit 1)" "1" "$rc"
assert_says "no bun + empty index → says the index is empty / not a pre-commit run" \
    "index is empty, so this is not a pre-commit run" "$out"
assert_says "no bun + empty index → still names every location it looked in" \
    "looked in: PATH, \$BUN_INSTALL/bin, \$HOME/.bun/bin" "$out"

rc=0
out=$(cd "$REPO" && PATH="$NO_BUN_PATH" HOME="$EMPTY_HOME" \
    BUN_INSTALL="$BUN_INSTALL_DIR" "$BASH_ABS" "$GATE" 2>&1) || rc=$?
assert_eq "bun only via \$BUN_INSTALL/bin → gate passes (exit 0)" "0" "$rc"
assert_says "bun only via \$BUN_INSTALL/bin → the frozen-lockfile check still runs" \
    "frozen-lockfile" "$out"

rc=0
out=$(cd "$REPO" && unset BUN_INSTALL && PATH="$STUBGIT:$NO_BUN_PATH" HOME="$EMPTY_HOME" \
    "$BASH_ABS" "$GATE" 2>&1) || rc=$?
assert_eq "unreadable index → gate blocks (exit 1), fail-closed not skip" "1" "$rc"
assert_says "unreadable index → names the unreadable-index reason" \
    "simulated unreadable index" "$out"
assert_says "unreadable index → says the skip cannot be justified" \
    "cannot be justified" "$out"

rc=0
out=$(cd "$REPO" && unset BUN_INSTALL && PATH="relbin:$NO_BUN_PATH" HOME="$EMPTY_HOME" \
    "$BASH_ABS" "$GATE" 2>&1) || rc=$?
assert_eq "bun via relative PATH entry → gate passes (exit 0)" "0" "$rc"
assert_says "bun via relative PATH entry → the frozen-lockfile check still runs" \
    "frozen-lockfile" "$out"

make_site_repo() {
    local dir
    dir=$(fixture_mktemp_dir) || return 1
    (
        fixture_enter_git_init_dir "$dir" || exit 1
        git init -q -b main
        git config user.email t@t
        git config user.name t
        mkdir -p site
        echo '{"name":"site"}' > site/package.json
        echo '# docs' > README.md
        git add -A
        git -c commit.gpgsign=false commit -q -m "init"
    ) || { rm -rf "$dir"; return 1; }
    echo "$dir"
}

SITE_REPO=$(make_site_repo) || exit 1
rc=0
out=$(cd "$SITE_REPO" && "$BASH_ABS" "$GATE" 2>&1) || rc=$?
assert_eq "site/package.json without a lockfile → gate blocks (exit 1)" "1" "$rc"
assert_says "site/package.json without a lockfile → names site/package-lock.json" \
    "missing lockfile: site/package-lock.json" "$out"

echo '{}' > "$SITE_REPO/site/package-lock.json"
rc=0
out=$(cd "$SITE_REPO" && "$BASH_ABS" "$GATE" 2>&1) || rc=$?
assert_eq "untracked site/package-lock.json → gate blocks (exit 1)" "1" "$rc"
assert_says "untracked site/package-lock.json → says it is not tracked" \
    "lockfile not tracked in git: site/package-lock.json" "$out"

git -C "$SITE_REPO" add site/package-lock.json && git -C "$SITE_REPO" -c commit.gpgsign=false commit -qm lock || exit 1
cat > "$STUB/npm" <<'EOF'
#!/bin/sh
if [ "$*" = "ci --dry-run --ignore-scripts" ]; then
    printf '%s\n' "$*" > "$NPM_RECORD"
    exit 1
fi
exit 0
EOF
chmod +x "$STUB/npm"
printf 'docs\n' > "$SITE_REPO/notes.md"
git -C "$SITE_REPO" add notes.md || exit 1
rc=0
out=$(cd "$SITE_REPO" && NPM_RECORD="$SITE_REPO/npm-record.txt" PATH="$STUB:$PATH" "$BASH_ABS" "$GATE" 2>&1) || rc=$?
assert_eq "installed npm skips unrelated staged docs" 0 "$rc"
if [ -e "$SITE_REPO/npm-record.txt" ]; then
    echo "FAIL installed npm must not run on unrelated staged docs"
    FAILED=$((FAILED + 1))
else
    echo "PASS installed npm not invoked on unrelated staged docs"
fi
rc=0
out=$(cd "$SITE_REPO" && NPM_RECORD="$SITE_REPO/npm-record.txt" PATH="$STUB:$PATH" "$BASH_ABS" "$GATE" --all 2>&1) || rc=$?
assert_eq "explicit full check runs npm even with staged docs" 1 "$rc"
assert_says "explicit full check passes ci --dry-run --ignore-scripts" "ci --dry-run --ignore-scripts" "$(cat "$SITE_REPO/npm-record.txt" 2>/dev/null || true)"
assert_says "explicit full check reports the npm failure" "lockfile drift detected in site" "$out"
rm -f "$SITE_REPO/npm-record.txt"
git -C "$SITE_REPO" -c commit.gpgsign=false commit -qm docs || exit 1
rc=0
out=$(cd "$SITE_REPO" && NPM_RECORD="$SITE_REPO/npm-record.txt" PATH="$STUB:$PATH" "$BASH_ABS" "$GATE" 2>&1) || rc=$?
assert_eq "empty index still runs the failing npm check" 1 "$rc"
assert_says "empty index passes ci --dry-run --ignore-scripts" "ci --dry-run --ignore-scripts" "$(cat "$SITE_REPO/npm-record.txt" 2>/dev/null || true)"
assert_says "manual npm failure identifies package" "lockfile drift detected in site" "$out"

echo ""
if [ "$FAILED" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
fi
echo "$FAILED case(s) FAILED"
exit 1
