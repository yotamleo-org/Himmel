#!/usr/bin/env bash
# Smoke test for scripts/hooks/check-npm-audit-signatures.sh.
#
# Scope: the SKIP/BLOCK branching logic (hermetic — no network, no real
# `npm audit signatures`). Focus is the zero-prod-dep carve-out and
# the guarantee it did NOT weaken the real block:
#   1. zero-prod-dep package (devDeps only)     → SKIP (exit 0), nothing to verify.
#   2. prod-dep package, node_modules MISSING   → BLOCK (exit 1) — the gate still
#      fails closed when a signable tree was never materialized.
#   3. bun package (bun.lock)                    → SKIP (exit 0) — existing behavior.
#   4. prod-dep package + node_modules present   → reaches `npm audit signatures`
#      (asserted via a stubbed npm; hermetic).
#
# Plus the npm VERSION floor: npm < 11 bundles a registry public
# key that expired 2025-01-29, so `npm audit signatures` fails every package
# with EEXPIREDSIGNATUREKEY on Debian/Ubuntu's apt npm (9.2.0) and refuses every
# push. The gate must name the tool and the remedy instead of surfacing the raw
# registry error — and must NOT run the signature check through a verifier that
# cannot verify (cases 6 and 7).
#
# The gate enumerates the package.json files of the repository at CWD,
# so each case runs from a temp repository holding scripts/<pkg>/.
#
# Usage: bash scripts/hooks/test-check-npm-audit-signatures.sh
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
SIG_SH="$SCRIPT_DIR/check-npm-audit-signatures.sh"
# shellcheck source=scripts/lib/git-clean.sh
. "$SCRIPT_DIR/../lib/git-clean.sh"
git_env_scrub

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

make_pkg() {
    local body="$1" extra="${2:-}" dir
    dir=$(mktemp -d "${TMPDIR:-/tmp}/cr-npmsig-pkg.XXXXXX") || return 1
    mkdir -p "$dir/scripts/testpkg"
    printf '%s\n' "$body" > "$dir/scripts/testpkg/package.json"
    if [ "$extra" = "modules" ]; then
        mkdir -p "$dir/scripts/testpkg/node_modules"
    elif [ "$extra" = "bunlock" ]; then
        touch "$dir/scripts/testpkg/bun.lock"
    fi
    git -C "$dir" init -q && git -C "$dir" add scripts || return 1
    echo "$dir"
}

_lp_dir=$(mktemp -d "${TMPDIR:-/tmp}/cr-npmsig-lang.XXXXXX") || exit 1
cat > "$_lp_dir/lang-probe.sh" <<'PROBE'
trap 'case $BASH_COMMAND in *LC_ALL:-*LANG:-*|"export LANG=C") ;; *) [ -s "$LANG_SEEN" ] || { printenv LANG || echo unset; } >"$LANG_SEEN" ;; esac' DEBUG
PROBE
lang_seen=''
for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    : > "$_lp_dir/lang-seen"
    (cd "$_lp_dir" && env -u LC_ALL -u LANG -u LC_CTYPE ${lang_set:+"$lang_set"} BASH_ENV="$_lp_dir/lang-probe.sh" LANG_SEEN="$_lp_dir/lang-seen" \
        bash "$SIG_SH" >/dev/null 2>&1 </dev/null) || :
    lang_seen="$lang_seen$(cat "$_lp_dir/lang-seen")|"
done
assert_eq "14303 check-npm-audit-signatures starts with a language" 'C|en_US.UTF-8|unset|' "$lang_seen"
rm -rf "$_lp_dir"

for outside in marketplace/plugins/demo plugins/demo scripts/a/b/c/d; do
    d0=$(make_pkg '{"name":"z"}') || exit 1
    mkdir -p "$d0/$outside"
    printf '%s\n' '{"name":"p","dependencies":{"leftpad":"1.0.0"}}' > "$d0/$outside/package.json"
    git -C "$d0" add "$outside" || exit 1
    rc=0
    out0=$( cd "$d0" && bash "$SIG_SH" 2>&1 ) || rc=$?
    assert_eq "prod-dep pkg under $outside, no node_modules → gate blocks (exit 1)" "1" "$rc"
    if grepq "$out0" -x "     $outside"; then
        echo "PASS $outside is named among the folders read"
    else
        echo "FAIL $outside is named among the folders read"
        echo "     output: $out0"
        FAILED=$((FAILED + 1))
    fi
    rm -rf "$d0"
done

df=$(make_pkg '{"name":"z"}') || exit 1
mkdir -p "$df/scripts/lanes/bench/fixtures/x"
printf '%s\n' '{"name":"p","dependencies":{"leftpad":"1.0.0"}}' > "$df/scripts/lanes/bench/fixtures/x/package.json"
git -C "$df" add scripts || exit 1
rc=0
( cd "$df" && bash "$SIG_SH" >/dev/null 2>&1 ) || rc=$?
assert_eq "benchmark fixture package is not read (exit 0)" "0" "$rc"
rm -rf "$df"

d1=$(make_pkg '{"name":"z","devDependencies":{"typescript":"^6.0.0"}}') || exit 1
rc=0
out1=$( cd "$d1" && bash "$SIG_SH" 2>&1 ) || rc=$?
assert_eq "zero-prod-dep pkg → gate exits 0 (skip)" "0" "$rc"
if grepq "$out1" 'nothing to verify'; then
    echo "PASS zero-prod-dep pkg → 'nothing to verify' skip notice"
else
    echo "FAIL zero-prod-dep pkg → skip notice"
    echo "     output: $out1"
    FAILED=$((FAILED + 1))
fi
rm -rf "$d1"

d2=$(make_pkg '{"name":"p","dependencies":{"leftpad":"1.0.0"}}') || exit 1
rc=0
out2=$( cd "$d2" && bash "$SIG_SH" 2>&1 ) || rc=$?
assert_eq "prod-dep pkg, no node_modules → gate blocks (exit 1)" "1" "$rc"
if grepq "$out2" 'no node_modules'; then
    echo "PASS prod-dep pkg, no node_modules → block message printed"
else
    echo "FAIL prod-dep pkg, no node_modules → block message printed"
    echo "     output: $out2"
    FAILED=$((FAILED + 1))
fi
rm -rf "$d2"

d3=$(make_pkg '{"name":"b","dependencies":{"x":"1.0.0"}}' bunlock) || exit 1
rc=0
out3=$( cd "$d3" && bash "$SIG_SH" 2>&1 ) || rc=$?
assert_eq "bun.lock pkg → gate exits 0 (skip)" "0" "$rc"
if grepq "$out3" 'skipping.*bun'; then
    echo "PASS bun.lock pkg → bun skip notice printed"
else
    echo "FAIL bun.lock pkg → bun skip notice printed"
    echo "     output: $out3"
    FAILED=$((FAILED + 1))
fi
rm -rf "$d3"

npm_stub=$(mktemp -d "${TMPDIR:-/tmp}/cr-npmsig-npmstub.XXXXXX") || exit 1
cat > "$npm_stub/npm" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = "--version" ]; then
    printf '%s\n' "${NPM_STUB_VERSION:-11.19.1}"
    exit 0
fi
echo "$1 $2" >> "$NPM_LOG"
exit 0
STUB
chmod +x "$npm_stub/npm"

run_with_npm() {
    rc=0
    ( cd "$2" && PATH="$npm_stub:$PATH" NPM_LOG="$3" NPM_STUB_VERSION="$1" bash "$SIG_SH" ) > "$4" 2>&1 || rc=$?
}

d4=$(make_pkg '{"name":"p","dependencies":{"leftpad":"1.0.0"}}' modules) || exit 1
log4=$(mktemp)
rc=0
( cd "$d4" && PATH="$npm_stub:$PATH" NPM_LOG="$log4" bash "$SIG_SH" >/dev/null 2>&1 ) || rc=$?
got4=$(tr '\n' ' ' < "$log4" | sed 's/ *$//')
assert_eq "prod-dep pkg + node_modules → gate reaches npm audit signatures" "audit signatures" "$got4"
assert_eq "prod-dep pkg + node_modules → gate passes when signatures ok (exit 0)" "0" "$rc"
rm -rf "$d4"; rm -f "$log4"

d5=$(make_pkg '{"name":"o","optionalDependencies":{"fsevents":"2.3.0"}}') || exit 1
rc=0
out5=$( cd "$d5" && bash "$SIG_SH" 2>&1 ) || rc=$?
assert_eq "optionalDependencies-only pkg, no node_modules → gate blocks (exit 1, not skipped)" "1" "$rc"
if grepq "$out5" 'nothing to verify'; then
    echo "FAIL optionalDependencies-only pkg was wrongly skipped as zero-dep"
    echo "     output: $out5"
    FAILED=$((FAILED + 1))
else
    echo "PASS optionalDependencies-only pkg not skipped (signature gate stays active)"
fi
rm -rf "$d5"

d6=$(make_pkg '{"name":"p","dependencies":{"leftpad":"1.0.0"}}' modules) || exit 1
log6=$(mktemp "${TMPDIR:-/tmp}/cr-npmsig-log.XXXXXX") || exit 1
of6=$(mktemp "${TMPDIR:-/tmp}/cr-npmsig-out.XXXXXX") || exit 1
run_with_npm "9.2.0" "$d6" "$log6" "$of6"
out6=$(cat "$of6")
assert_eq "npm 9.2.0 → gate blocks (exit 1)" "1" "$rc"
assert_eq "npm 9.2.0 → npm audit signatures is never invoked" "" "$(tr -d '\n' < "$log6")"
if grepq "$out6" -F 'need npm >= 11'; then
    echo "PASS npm 9.2.0 → names the version floor"
else
    echo "FAIL npm 9.2.0 → names the version floor"
    echo "     output: $out6"
    FAILED=$((FAILED + 1))
fi
if grepq "$out6" -F 'npm install -g npm@11'; then
    echo "PASS npm 9.2.0 → names the pinned-major remedy"
else
    echo "FAIL npm 9.2.0 → names the pinned-major remedy"
    echo "     output: $out6"
    FAILED=$((FAILED + 1))
fi
rm -rf "$d6"; rm -f "$log6" "$of6"

d7=$(make_pkg '{"name":"p","dependencies":{"leftpad":"1.0.0"}}' modules) || exit 1
log7=$(mktemp "${TMPDIR:-/tmp}/cr-npmsig-log.XXXXXX") || exit 1
of7=$(mktemp "${TMPDIR:-/tmp}/cr-npmsig-out.XXXXXX") || exit 1
run_with_npm "11.19.1" "$d7" "$log7" "$of7"
assert_eq "npm 11.19.1 → gate passes (exit 0)" "0" "$rc"
assert_eq "npm 11.19.1 → gate still reaches npm audit signatures" "audit signatures" "$(tr '\n' ' ' < "$log7" | sed 's/ *$//')"
rm -rf "$d7"; rm -f "$log7" "$of7"

du=$(make_pkg '{"name":"z"}') || exit 1
mkdir -p "$du/plugins/café"
printf '%s\n' '{"name":"p","dependencies":{"leftpad":"1.0.0"}}' > "$du/plugins/café/package.json"
git -C "$du" add plugins || exit 1
outu=$( cd "$du" && bash "$SIG_SH" 2>&1 )
assert_eq "prod-dep pkg under a non-ASCII folder → the folder is read by its name" "yes" "$(grepq "$outu" -F 'cannot run in plugins/café' && echo yes || echo no)"
rm -rf "$du"

dn=$(make_pkg '{"name":"z"}') || exit 1
mkdir -p "$dn/scripts/late" "$dn/scripts/a/b/c" "$dn/plugins/x"
printf '%s\n' '{"name":"p","dependencies":{"leftpad":"1.0.0"}}' | tee "$dn/scripts/late/package.json" "$dn/scripts/a/b/c/package.json" "$dn/plugins/x/not-package.json" >/dev/null
git -C "$dn" add plugins || exit 1
rc=0
outn=$( cd "$dn" && bash "$SIG_SH" 2>/dev/null ) || rc=$?
assert_eq "uncommitted prod-dep pkg under scripts → gate still blocks (exit 1)" "1" "$rc"
assert_eq "only real package folders are read, each once" "     scripts/late      scripts/testpkg" "$(grep '^     ' <<< "$outn" | tr '\n' ' ' | sed 's/ $//')"
rm -rf "$dn"

di=$(make_pkg '{"name":"p","dependencies":{"leftpad":"1.0.0"}}') || exit 1
mkdir -p "$di/plugins" && mv "$di/scripts/testpkg" "$di/plugins/" && git -C "$di" add -A || exit 1
rc=0
( cd "$di" && GIT_INDEX_FILE="$di/other-index" bash "$SIG_SH" >/dev/null 2>&1 ) || rc=$?
assert_eq "a caller's GIT_INDEX_FILE does not hide a package (exit 1)" "1" "$rc"
mkdir -p "$di/scripts/lanes/bench/fixtures/x" "$di/plugins/upper"
printf '%s\n' '{"name":"p","dependencies":{"leftpad":"1.0.0"}}' | tee "$di/scripts/lanes/bench/fixtures/x/package.json" "$di/plugins/upper/PACKAGE.JSON" >/dev/null
git -C "$di" add -A || exit 1
for v in LITERAL GLOB NOGLOB ICASE; do
    rc=0
    outv=$( cd "$di" && env "GIT_${v}_PATHSPECS=1" bash "$SIG_SH" 2>/dev/null ) || rc=$?
    assert_eq "a caller's GIT_${v}_PATHSPECS does not change the folders read" "1      plugins/testpkg" "$rc $(grep '^     ' <<< "$outv")"
done
rm -rf "$di"

dm=$(make_pkg '{"name":"p","dependencies":{"leftpad":"1.0.0"}}') || exit 1
rm "$dm/scripts/testpkg/package.json"
rc=0
outm=$( cd "$dm" && bash "$SIG_SH" 2>&1 ) || rc=$?
assert_eq "package.json deleted on disk, nothing installed → skipped with a notice (exit 0)" "0 yes" "$rc $(grepq "$outm" 'skipping scripts/testpkg — package.json is not on disk' && echo yes || echo no)"
rm -r "$dm/scripts/testpkg"
rc=0
( cd "$dm" && bash "$SIG_SH" >/dev/null 2>&1 ) || rc=$?
assert_eq "package folder deleted on disk → skipped (exit 0)" "0" "$rc"
mkdir -p "$dm/scripts/testpkg/node_modules"
rc=0
outm=$( cd "$dm" && bash "$SIG_SH" 2>&1 ) || rc=$?
assert_eq "package.json deleted on disk, packages installed → gate blocks and says the file is missing" "1 yes" "$rc $(grepq "$outm" 'scripts/testpkg/package.json is missing' && echo yes || echo no)"
rm -rf "$dm"

df=$(make_pkg '{"name":"z"}') || exit 1
rm -rf "$df/.git"
rc=0
outf=$( cd "$df" && GIT_CEILING_DIRECTORIES="$(dirname "$df")" bash "$SIG_SH" 2>&1 ) || rc=$?
assert_eq "folders that cannot be listed → gate blocks (exit 1)" "1" "$rc"
assert_eq "folders that cannot be listed → the error says so" "yes" "$(grepq "$outf" 'could not be listed' && echo yes || echo no)"
rm -rf "$df"

rm -rf "$npm_stub"

echo ""
if [ "$FAILED" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
fi
echo "$FAILED case(s) FAILED"
exit 1
