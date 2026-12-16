#!/usr/bin/env bash
# Tests for scripts/cr/install-cr-gate.sh.
# SC2015: `cond && pass || fail` is this suite family's house assertion
# shape (test-cr-pending-audit.sh, test-clear-cr-marker.sh) — pass() cannot
# fail, so the A&&B||C caveat does not apply here.
# SC2012: retained for any remaining ls-based listing in this suite.
#
# shellcheck disable=SC2015,SC2012
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALLER="$SCRIPT_DIR/install-cr-gate.sh"
REPO_ROOT="$SCRIPT_DIR/../.."
# shellcheck source=scripts/lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/fixture-tempdir.sh"
# shellcheck source=scripts/lib/canon-path.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/canon-path.sh"
# shellcheck source=scripts/lib/worktree-prune-scoped.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/worktree-prune-scoped.sh"

PASS=0
FAIL=0
SKIP=0
TMP_ROOT=""
cleanup() {
    [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ] && rm -rf "$TMP_ROOT" 2>/dev/null || true
    worktree_prune_under "$REPO_ROOT" "$TMP_ROOT"
}
trap cleanup EXIT

pass() { PASS=$((PASS + 1)); }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1" >&2; }
skip() { SKIP=$((SKIP + 1)); echo "SKIP $1"; }

sed_inplace() {
    local f
    for f; do :; done
    sed -i.bak "$@" && rm -f "$f.bak"
}

# shellcheck source=scripts/lib/timeout-bin.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/timeout-bin.sh"
run_bounded() {
    if [ -n "$_TIMEOUT_BIN" ]; then "$_TIMEOUT_BIN" "$@"; return; fi
    local secs="$1" pid wd rc
    shift
    "$@" &
    pid=$!
    ( sleep "$secs"; kill "$pid" 2>/dev/null ) >/dev/null 2>&1 &
    wd=$!
    wait "$pid"; rc=$?
    kill "$wd" 2>/dev/null; wait "$wd" 2>/dev/null
    return "$rc"
}

is_mingw() {
    case "$(uname -s 2>/dev/null || echo)" in
        *MINGW*|*MSYS*|*CYGWIN*|*NT*) return 0 ;; *) return 1 ;;
    esac
}

TMP_ROOT=$(fixture_mktemp_dir) || exit 1
TMP_ROOT=$(canon_path_native "$TMP_ROOT") || exit 1

GIT_CONFIG_GLOBAL="$TMP_ROOT/empty-gitconfig"
: > "$GIT_CONFIG_GLOBAL"
GIT_CONFIG_SYSTEM="$TMP_ROOT/empty-gitsystem"
: > "$GIT_CONFIG_SYSTEM"
export GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM

mk_foreign_repo() {
    d="$1"; mkdir -p "$d/origin.git" "$d/work"
    git init --bare -q "$d/origin.git"
    git -C "$d/origin.git" symbolic-ref HEAD refs/heads/main
    git clone -q "$d/origin.git" "$d/work"
    git -C "$d/work" config user.name  "himmel-test"
    git -C "$d/work" config user.email "himmel-test@example.invalid"
    ( cd "$d/work" && git commit -q --allow-empty -m init && git push -q origin HEAD:refs/heads/main \
        && git remote set-head origin -a >/dev/null 2>&1 \
        && git checkout -qb feat/x && git commit -q --allow-empty -m change )
    git -C "$d/work" symbolic-ref refs/remotes/origin/HEAD >/dev/null \
        || { echo "fixture: origin/HEAD not established in $d/work" >&2; return 1; }
}

baked_path_of() {
    sed -n 's/^# himmel-cr-gate-path: //p' "$1" 2>/dev/null | head -n1
}

echo "T1: install into a clean fixture"
d="$TMP_ROOT/f1"; mk_foreign_repo "$d" || exit 1
hook="$d/work/.git/hooks/pre-push"
out=$(bash "$INSTALLER" --target "$d/work" 2>&1); rc=$?
[ "$rc" -eq 0 ] && [ -x "$hook" ] && grep -Fq '# himmel-cr-gate-v1' "$hook" \
    && pass || fail "T1 rc=$rc out=$out"

echo "T2: install again -> already-current, byte-identical"
before=$(md5sum "$hook" 2>/dev/null || cksum "$hook")
out=$(bash "$INSTALLER" --target "$d/work" 2>&1); rc=$?
after=$(md5sum "$hook" 2>/dev/null || cksum "$hook")
[ "$rc" -eq 0 ] && printf '%s' "$out" | grep -Fq "already-current" && [ "$before" = "$after" ] \
    && pass || fail "T2 rc=$rc out=$out"

echo "T3: --status after install -> installed"
out=$(bash "$INSTALLER" --target "$d/work" --status 2>&1); rc=$?
[ "$rc" -eq 0 ] && printf '%s' "$out" | grep -Fq "installed" && pass || fail "T3 rc=$rc out=$out"

echo "T4: --remove -> hook gone; --status -> absent"
out=$(bash "$INSTALLER" --target "$d/work" --remove 2>&1); rc=$?
out2=$(bash "$INSTALLER" --target "$d/work" --status 2>&1); rc2=$?
[ "$rc" -eq 0 ] && [ ! -e "$hook" ] && [ "$rc2" -eq 0 ] && printf '%s' "$out2" | grep -Fq "absent" \
    && pass || fail "T4 rc=$rc out=$out rc2=$rc2 out2=$out2"

echo "T5: --remove again -> nothing to remove"
out=$(bash "$INSTALLER" --target "$d/work" --remove 2>&1); rc=$?
[ "$rc" -eq 0 ] && printf '%s' "$out" | grep -Fq "nothing to remove" && pass || fail "T5 rc=$rc out=$out"

echo "T6: --remove on a hand-written foreign pre-push -> exit 2, untouched"
printf '#!/bin/sh\necho foreign\n' > "$hook"; chmod +x "$hook"
before=$(cat "$hook")
out=$(bash "$INSTALLER" --target "$d/work" --remove 2>&1); rc=$?
after=$(cat "$hook")
[ "$rc" -eq 2 ] && [ "$before" = "$after" ] && pass || fail "T6 rc=$rc out=$out"

echo "T7: install over a hand-written foreign pre-push -> exit 2, untouched"
out=$(bash "$INSTALLER" --target "$d/work" 2>&1); rc=$?
after=$(cat "$hook")
[ "$rc" -eq 2 ] && [ "$before" = "$after" ] && pass || fail "T7 rc=$rc out=$out"

echo "T8: same with --force -> exit 0, replaced by himmel hook"
out=$(bash "$INSTALLER" --target "$d/work" --force 2>&1); rc=$?
[ "$rc" -eq 0 ] && grep -Fq '# himmel-cr-gate-v1' "$hook" && pass || fail "T8 rc=$rc out=$out"

echo "T9: --target = a non-work-tree dir -> exit 2, nothing created"
notrepo="$TMP_ROOT/notrepo"; mkdir -p "$notrepo"
out=$(bash "$INSTALLER" --target "$notrepo" 2>&1); rc=$?
[ "$rc" -eq 2 ] && [ ! -e "$notrepo/.git" ] && pass || fail "T9 rc=$rc out=$out"

echo "T10: --target = the himmel checkout -> exit 2, himmel hooks dir unchanged"
himmel_hooks_dir=$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir)/hooks
out=$(bash "$INSTALLER" --target "$REPO_ROOT" 2>&1); rc=$?
leaked=$(grep -lF '# himmel-cr-gate-v1' "$himmel_hooks_dir"/* 2>/dev/null || true)
[ "$rc" -eq 2 ] && [ -z "$leaked" ] && pass || fail "T10 rc=$rc leaked='$leaked' out=$out"

echo "T11: --target with core.hooksPath=.githooks -> lands at <target>/.githooks/pre-push"
d2="$TMP_ROOT/f2"; mk_foreign_repo "$d2" || exit 1
git -C "$d2/work" config --local core.hooksPath .githooks
out=$(bash "$INSTALLER" --target "$d2/work" 2>&1); rc=$?
[ "$rc" -eq 0 ] && [ -f "$d2/work/.githooks/pre-push" ] && [ ! -f "$d2/work/.git/hooks/pre-push" ] \
    && pass || fail "T11 rc=$rc out=$out"

echo "T12: --status on a fixture-local hook whose baked path is sed-edited to a nonexistent file -> stale"
d3="$TMP_ROOT/f3"; mk_foreign_repo "$d3" || exit 1
hook3="$d3/work/.git/hooks/pre-push"
bash "$INSTALLER" --target "$d3/work" >/dev/null 2>&1
sed_inplace -e 's|^gate=.*|gate=/no/such/gate.sh|' \
       -e 's|^# himmel-cr-gate-path: .*|# himmel-cr-gate-path: /no/such/gate.sh|' "$hook3"
out=$(bash "$INSTALLER" --target "$d3/work" --status 2>&1); rc=$?
[ "$rc" -eq 1 ] && printf '%s' "$out" | grep -Fq "stale" && pass || fail "T12 rc=$rc out=$out"

echo "T13: running that edited fixture hook directly -> exit 2 + named remedy on stderr"
out=$(bash "$hook3" </dev/null 2>&1); rc=$?
[ "$rc" -eq 2 ] && printf '%s' "$out" | grep -Fq "install-cr-gate.sh" && pass || fail "T13 rc=$rc out=$out"

if is_mingw; then
    echo "T14 (MINGW only): baked path matches ^[A-Za-z]:/"
    d4="$TMP_ROOT/f4"; mk_foreign_repo "$d4" || exit 1
    bash "$INSTALLER" --target "$d4/work" >/dev/null 2>&1
    baked=$(baked_path_of "$d4/work/.git/hooks/pre-push")
    case "$baked" in
        [A-Za-z]:/*) pass ;;
        *) fail "T14 baked=$baked" ;;
    esac
else
    echo "T14 (MINGW only): SKIP (not running under MINGW/MSYS/CYGWIN)"
fi

echo "T15: installer invoked from a THROWAWAY LINKED WORKTREE -> baked path names the PRIMARY checkout"
expected_primary=$(git -C "$REPO_ROOT" worktree list --porcelain | sed -n 's/^worktree //p;1q')
if command -v cygpath >/dev/null 2>&1; then
    expected_primary=$(cygpath -m "$expected_primary")
fi
w15="$TMP_ROOT/f15-worktree"
if git -C "$REPO_ROOT" worktree add --detach -q "$w15" >/dev/null 2>&1; then
    w15_native="$w15"
    if command -v cygpath >/dev/null 2>&1; then
        w15_native=$(cygpath -m "$w15")
    fi
    installer15="$w15/scripts/cr/install-cr-gate.sh"
    d5="$TMP_ROOT/f5"; mk_foreign_repo "$d5" || exit 1
    bash "$installer15" --target "$d5/work" >/dev/null 2>&1
    baked=$(baked_path_of "$d5/work/.git/hooks/pre-push")
    case "$baked" in
        "$w15_native"/*) fail "T15 baked path names the throwaway worktree, not primary: $baked" ;;
        *)
            if [ -n "$baked" ] && [ -f "$baked" ]; then
                case "$baked" in "$expected_primary"/*) pass ;; *) fail "T15 baked=$baked expected under $expected_primary" ;; esac
            else
                fail "T15 baked path missing/empty: $baked"
            fi
            ;;
    esac
    git -C "$REPO_ROOT" worktree remove --force "$w15" >/dev/null 2>&1 || rm -rf "$w15" 2>/dev/null || true
else
    skip "T15 — could not create a throwaway git worktree of REPO_ROOT in this environment; worktree-vs-primary discrimination unavailable"
fi

echo "T16: invoked with cwd = the target repo (the realistic deployment shape)"
d6="$TMP_ROOT/f6"; mk_foreign_repo "$d6" || exit 1
out=$(cd "$d6/work" && bash "$INSTALLER" --target . 2>&1); rc=$?
[ "$rc" -eq 0 ] && [ -f "$d6/work/.git/hooks/pre-push" ] && grep -Fq '# himmel-cr-gate-v1' "$d6/work/.git/hooks/pre-push" \
    && pass || fail "T16 rc=$rc out=$out"

echo "T17: target whose origin is non-github -> exit 0, install succeeds, warning on stderr"
d7="$TMP_ROOT/f7"; mk_foreign_repo "$d7" || exit 1
git -C "$d7/work" remote set-url origin https://bitbucket.org/o/n
out=$(bash "$INSTALLER" --target "$d7/work" 2>&1); rc=$?
[ "$rc" -eq 0 ] && printf '%s' "$out" | grep -Fq "not github.com" && pass || fail "T17 rc=$rc out=$out"

echo "T20: repo-local core.hooksPath='~/hooks' is TILDE-EXPANDED by git, not treated as repo-relative [codex-2]"
d9="$TMP_ROOT/f9"; mk_foreign_repo "$d9" || exit 1
fake_home="$TMP_ROOT/fakehome"; mkdir -p "$fake_home"
# shellcheck disable=SC2088  # the LITERAL tilde is the point: git expands it, we must not
git -C "$d9/work" config --local core.hooksPath '~/hooks'
out=$(HOME="$fake_home" bash "$INSTALLER" --target "$d9/work" 2>&1); rc=$?
[ "$rc" -eq 0 ] \
    && [ ! -e "$d9/work/~" ] \
    && [ ! -e "$d9/work/.githooks" ] \
    && [ -f "$d9/work/.git/hooks/pre-push" ] \
    && printf '%s' "$out" | grep -Fq "$fake_home/hooks" \
    && pass || fail "T20 rc=$rc out=$out"

echo "T21: a GLOBAL-scope core.hooksPath installs PER-REPO and warns [codex-1]"
d10="$TMP_ROOT/f10"; mk_foreign_repo "$d10" || exit 1
shared_hooks="$TMP_ROOT/shared-hooks"; mkdir -p "$shared_hooks"
g10="$TMP_ROOT/gitconfig-global-hookspath"
printf '[core]\n\thooksPath = %s\n' "$shared_hooks" > "$g10"
out=$(GIT_CONFIG_GLOBAL="$g10" bash "$INSTALLER" --target "$d10/work" 2>&1); rc=$?
[ "$rc" -eq 0 ] \
    && [ -f "$d10/work/.git/hooks/pre-push" ] \
    && [ ! -e "$shared_hooks/pre-push" ] \
    && printf '%s' "$out" | grep -Fq "INSTALLED BUT INERT" \
    && printf '%s' "$out" | grep -Fq "core.hooksPath '$d10/work/.git/hooks'" \
    && printf '%s' "$out" | grep -Fq "rev-parse --path-format=absolute --git-common-dir" \
    && pass || fail "T21 rc=$rc out=$out"

echo "T21b: a GLOBAL hooks dir that CHAINS to the repo hook reports 'should fire', not inert"
d12="$TMP_ROOT/f12"; mk_foreign_repo "$d12" || exit 1
chain_hooks="$TMP_ROOT/chain-hooks"; mkdir -p "$chain_hooks"
cat > "$chain_hooks/pre-push" <<'CHAIN'
#!/bin/sh
repo_hook="$(git rev-parse --git-dir 2>/dev/null)/hooks/pre-push"
if [ -x "$repo_hook" ] && [ "$repo_hook" != "$0" ]; then
	"$repo_hook" "$@"
fi
CHAIN
chmod +x "$chain_hooks/pre-push"
g12="$TMP_ROOT/gitconfig-global-chain"
printf '[core]\n\thooksPath = %s\n' "$chain_hooks" > "$g12"
out=$(GIT_CONFIG_GLOBAL="$g12" bash "$INSTALLER" --target "$d12/work" 2>&1); rc=$?
[ "$rc" -eq 0 ] \
    && printf '%s' "$out" | grep -Fq "appears to CHAIN" \
    && ! printf '%s' "$out" | grep -Fq "INSTALLED BUT INERT" \
    && pass || fail "T21b rc=$rc out=$out"

echo "T22: a rewrite lands COMPLETE and leaves no staging residue (not failed-write coverage)"
d11="$TMP_ROOT/f11"; mk_foreign_repo "$d11" || exit 1
bash "$INSTALLER" --target "$d11/work" >/dev/null 2>&1
hook11="$d11/work/.git/hooks/pre-push"
sed_inplace -e 's|^gate=.*|gate=/deliberately/different/path.sh|' \
       -e 's|^# himmel-cr-gate-path: .*|# himmel-cr-gate-path: /deliberately/different/path.sh|' "$hook11"
before11=$(cat "$hook11")
out_dry=$(bash "$INSTALLER" --target "$d11/work" --status 2>&1)
printf '%s' "$out_dry" | grep -Fq "stale" || fail "T22 precondition: edited hook should read 'stale', got: $out_dry"
out=$(bash "$INSTALLER" --target "$d11/work" 2>&1); rc=$?
residue=$(find "$d11/work/.git/hooks" -name '*.himmel-tmp.*' 2>/dev/null)
[ "$rc" -eq 0 ] \
    && [ "$(cat "$hook11")" != "$before11" ] \
    && bash -n "$hook11" 2>/dev/null \
    && grep -Fq '# himmel-cr-gate-v1' "$hook11" \
    && [ -z "$residue" ] \
    && pass || fail "T22 rc=$rc residue='$residue' out=$out"

echo "T23: a gate path holding shell/sed metacharacters round-trips intact [codex-3]"
meta_root="$TMP_ROOT/meta&dir\$x"
mkdir -p "$meta_root/scripts/cr" "$meta_root/scripts/hooks"
cp "$INSTALLER" "$meta_root/scripts/cr/install-cr-gate.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$meta_root/scripts/hooks/check-cr-before-push.sh"
chmod +x "$meta_root/scripts/hooks/check-cr-before-push.sh"
git init -q "$meta_root"
git -C "$meta_root" config user.name himmel-test
git -C "$meta_root" config user.email himmel-test@example.invalid
d13="$TMP_ROOT/f13"; mk_foreign_repo "$d13" || exit 1
out=$(bash "$meta_root/scripts/cr/install-cr-gate.sh" --target "$d13/work" 2>&1); rc=$?
hook13="$d13/work/.git/hooks/pre-push"
if [ "$rc" -eq 0 ] && [ -f "$hook13" ]; then
    # shellcheck disable=SC2154  # $gate is assigned by the eval on this line
    seen=$( eval "$(grep -E '^gate=' "$hook13" | head -n1)"; printf '%s' "$gate" )
    want="$meta_root/scripts/hooks/check-cr-before-push.sh"
    [ "$seen" = "$want" ] && [ -f "$seen" ] && bash -n "$hook13" 2>/dev/null \
        && pass || fail "T23 metachar path mangled: got '$seen' want '$want'"
else
    fail "T23 install failed rc=$rc out=$out"
fi

echo "T24: the inert-gate remedy names an ABSOLUTE hooks dir, never '.git/hooks' [round-4 codex-1]"
d14="$TMP_ROOT/f14"; mk_foreign_repo "$d14" || exit 1
shared14="$TMP_ROOT/shared-hooks-14"; mkdir -p "$shared14"
g14="$TMP_ROOT/gitconfig-global-14"
printf '[core]\n\thooksPath = %s\n' "$shared14" > "$g14"
out=$(GIT_CONFIG_GLOBAL="$g14" bash "$INSTALLER" --target "$d14/work" 2>&1); rc=$?
[ "$rc" -eq 0 ] \
    && printf '%s' "$out" | grep -Fq "core.hooksPath '$d14/work/.git/hooks'" \
    && ! printf '%s' "$out" | grep -Eq "core\.hooksPath[= ]+'?\.git/hooks'?" \
    && pass || fail "T24 rc=$rc out=$out"

echo "T18a: a bare trailing --target -> usage error, NOT an infinite loop"
out=$(run_bounded 15 bash "$INSTALLER" --target 2>&1); rc=$?
[ "$rc" -eq 2 ] && printf '%s' "$out" | grep -Fq "requires a value" && pass || fail "T18a rc=$rc out=$out"

echo "T18b: unknown flag -> usage error"
out=$(run_bounded 15 bash "$INSTALLER" --target "$d/work" --bogus 2>&1); rc=$?
[ "$rc" -eq 2 ] && printf '%s' "$out" | grep -Fq "unknown argument" && pass || fail "T18b rc=$rc out=$out"

echo "T19 (e2e, LAST): install then git push origin feat/x -> marker written with pushed SHA"
d8="$TMP_ROOT/f8"; mk_foreign_repo "$d8" || exit 1
bash "$INSTALLER" --target "$d8/work" >/dev/null 2>&1
echo "change" > "$d8/work/change.sh"
git -C "$d8/work" add change.sh
git -C "$d8/work" commit -q -m "add change"
pushed_sha=$(git -C "$d8/work" rev-parse feat/x)
push_out=$(cd "$d8/work" && git push origin feat/x 2>&1); push_rc=$?
marker="$d8/work/.git/cr-pending/feat/x"
if [ -f "$marker" ]; then
    field2=$(cut -d'|' -f2 "$marker" | tr -d ' ')
    [ "$field2" = "$pushed_sha" ] && pass || fail "T19 marker field2=$field2 expected=$pushed_sha"
else
    fail "T19 push_rc=$push_rc push_out=$push_out (no marker at $marker)"
fi

echo "T27: --impl-family installs the gate AND records the family; a re-run changes nothing"
d="$TMP_ROOT/f24"; mk_foreign_repo "$d" || exit 1
hook="$d/work/.git/hooks/pre-push"
rec="$d/work/.git/cr-impl-family/feat/x"
out=$(bash "$INSTALLER" --target "$d/work" --impl-family Codex 2>&1); rc=$?
[ "$rc" -eq 0 ] && [ -x "$hook" ] && [ "$(cat "$rec" 2>/dev/null)" = "codex" ] \
    && pass || fail "T27a rc=$rc out=$out"
before="$(cksum "$hook" "$rec")"
out=$(bash "$INSTALLER" --target "$d/work" --impl-family codex 2>&1); rc=$?
after="$(cksum "$hook" "$rec")"
[ "$rc" -eq 0 ] && grep -Fq "already-current" <<< "$out" && [ "$before" = "$after" ] \
    && pass || fail "T27b rc=$rc out=$out"

echo "T28: --impl-family with a bad value -> non-zero, no record written"
d="$TMP_ROOT/f25"; mk_foreign_repo "$d" || exit 1
out=$(bash "$INSTALLER" --target "$d/work" --impl-family 'bad family' 2>&1); rc=$?
[ "$rc" -ne 0 ] && [ ! -e "$d/work/.git/cr-impl-family/feat/x" ] \
    && pass || fail "T28 rc=$rc out=$out"

echo "T29: --impl-family without a value, or with --status/--remove -> exit 2"
d="$TMP_ROOT/f26"; mk_foreign_repo "$d" || exit 1
out1=$(bash "$INSTALLER" --target "$d/work" --impl-family 2>&1); rc1=$?
out2=$(bash "$INSTALLER" --target "$d/work" --status --impl-family codex 2>&1); rc2=$?
out3=$(bash "$INSTALLER" --target "$d/work" --remove --impl-family codex 2>&1); rc3=$?
[ "$rc1" -eq 2 ] && [ "$rc2" -eq 2 ] && [ "$rc3" -eq 2 ] && [ ! -e "$d/work/.git/cr-impl-family" ] \
    && pass || fail "T29 rc1=$rc1 rc2=$rc2 rc3=$rc3 out1=$out1 out2=$out2 out3=$out3"

echo "T30: an EMPTY --impl-family value is refused, not read as 'no family requested'"
out1=$(bash "$INSTALLER" --target "$d/work" --impl-family "" 2>&1); rc1=$?
out2=$(bash "$INSTALLER" --target "$d/work" --impl-family= 2>&1); rc2=$?
[ "$rc1" -eq 2 ] && [ "$rc2" -eq 2 ] && [ ! -e "$d/work/.git/cr-impl-family" ] \
    && grep -Fq "requires a non-empty value" <<< "$out1" && grep -Fq "requires a non-empty value" <<< "$out2" \
    && pass || fail "T30 rc1=$rc1 rc2=$rc2 out1=$out1 out2=$out2"

echo "T31: an inherited CDPATH cannot send the family record to another repo"
dd="$TMP_ROOT/f28"; mk_foreign_repo "$dd" || exit 1
d="$TMP_ROOT/f27"; mk_foreign_repo "$d" || exit 1
out=$(cd "$d" && CDPATH="$dd" bash "$INSTALLER" --target work --impl-family codex 2>&1); rc=$?
[ "$rc" -eq 0 ] && [ "$(cat "$d/work/.git/cr-impl-family/feat/x" 2>/dev/null)" = "codex" ] \
    && [ ! -e "$dd/work/.git/cr-impl-family" ] \
    && pass || fail "T31 rc=$rc out=$out target_rec=$(cat "$d/work/.git/cr-impl-family/feat/x" 2>&1) decoy_has_dir=$([ -e "$dd/work/.git/cr-impl-family" ] && echo yes || echo no)"

echo "T32: --impl-family with a REFUSED install (foreign hook, no --force) writes no record"
d="$TMP_ROOT/f29"; mk_foreign_repo "$d" || exit 1
mkdir -p "$d/work/.git/hooks"
printf '#!/bin/sh\necho foreign\n' > "$d/work/.git/hooks/pre-push"; chmod +x "$d/work/.git/hooks/pre-push"
out=$(bash "$INSTALLER" --target "$d/work" --impl-family codex 2>&1); rc=$?
[ -f "$d/work/.git/hooks/pre-push" ] && [ "$rc" -eq 2 ] && [ ! -e "$d/work/.git/cr-impl-family" ] \
    && grep -Fq "foreign" "$d/work/.git/hooks/pre-push" \
    && pass || fail "T32 rc=$rc out=$out"

echo "T33: --impl-family followed by an option is a missing value, not 'the family is --remove'"
d="$TMP_ROOT/f30"; mk_foreign_repo "$d" || exit 1
bash "$INSTALLER" --target "$d/work" >/dev/null 2>&1
out=$(bash "$INSTALLER" --target "$d/work" --impl-family --remove 2>&1); rc=$?
[ "$rc" -eq 2 ] && [ -x "$d/work/.git/hooks/pre-push" ] && [ ! -e "$d/work/.git/cr-impl-family" ] \
    && grep -Fq "requires a value" <<< "$out" \
    && pass || fail "T33 rc=$rc out=$out"

echo
if [ "$SKIP" -gt 0 ]; then
    echo "install-cr-gate tests: $PASS passed, $FAIL failed, $SKIP skipped"
else
    echo "install-cr-gate tests: $PASS passed, $FAIL failed"
fi
[ "$FAIL" -eq 0 ] || exit 1
