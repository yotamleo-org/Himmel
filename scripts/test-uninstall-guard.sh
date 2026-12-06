#!/usr/bin/env bash
# Isolated predicate harness for suspicious_rm_path in scripts/uninstall.sh
#  (the rule Ruling 135 wrote down after the 2026-09-03 wipe).
#
# The guard is asserted DIRECTLY: `. uninstall.sh --source-only` defines the
# functions and stops before the banner, so every row below is a return code.
# No uninstall.sh run, no removal, no real path — the worst a broken guard can
# do here is print FAIL. This is where the guard is mutation-proven (drop an
# arm in a scratch copy, the matching rows go red). NEVER prove it by
# reverting the guard in-tree and running scripts/test-uninstall.sh: its wet
# rows rely on this guard as their only protection.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
FAILED=0
TMP=$(mktemp -d "${TMPDIR:-/tmp}/uninstall-guard.XXXXXX") || { echo "FAIL could not create temp dir"; exit 1; }
trap 'rm -rf "$TMP"' EXIT

HOME="$TMP/home"
export HOME
mkdir -p "$HOME/.claude/himmel" "$TMP/deep/cache"

# shellcheck source=uninstall.sh
# shellcheck disable=SC1091
. "$HERE/uninstall.sh" --source-only

refused() {
    if suspicious_rm_path "$1"; then
        echo "PASS refused: '$1'"
    else
        echo "FAIL allowed: '$1'"
        FAILED=$((FAILED + 1))
    fi
}
allowed() {
    if suspicious_rm_path "$1"; then
        echo "FAIL over-refused: '$1'"
        FAILED=$((FAILED + 1))
    else
        echo "PASS allowed: '$1'"
    fi
}

refused_protected() {
    if protected_path "$1"; then
        echo "PASS protected_path refused: '$1'"
    else
        echo "FAIL protected_path allowed: '$1'"
        FAILED=$((FAILED + 1))
    fi
}
allowed_protected() {
    if protected_path "$1"; then
        echo "FAIL protected_path over-refused: '$1'"
        FAILED=$((FAILED + 1))
    else
        echo "PASS protected_path allowed: '$1'"
    fi
}

refused ''
refused '/'
refused "$HOME"
refused "$HOME/"
for p in 'C:' 'C:/' "C:\\" 'c:/' 'D:/' "Z:\\"; do
    refused "$p"
done
if [ -d /c ]; then
    refused '/c'
    refused '/c/'
else
    echo "SKIP /c rows — no /c mount on this platform"
fi
_one_letter=""
for _d in /[A-Za-z]; do
    [ -d "$_d" ] && { _one_letter="$_d"; break; }
done
if [ -n "$_one_letter" ]; then
    refused "$_one_letter"
else
    echo "SKIP one-letter top-level dir row — none present"
fi

allowed "$TMP/deep/cache"
allowed "$HOME/.claude/himmel"
allowed 'C:/Users/somebody/.claude/himmel'   # leak-allow: home-path fixture username, not a real path
allowed "$TMP/does-not-exist"

for p in '/' "$HOME" "$HOME/.claude" "$HOME/.claude.json" "$HOME/.claude/.credentials.json" \
         "$HOME/.claude/settings.json" "$HOME/.claude/plugins" "$HOME/.claude/projects" \
         "$HOME/.codex" "$HOME/.ssh" "$HOME/.gitconfig" "$HOME/.config" "$HOME/.local" \
         "$HOME/.cache" "$HOME/.bashrc" "$HOME/.profile" "$HOME/.zshrc" "$HOME/Documents" \
         '/etc' '/usr' '/bin' '/var' '/opt'; do
    refused_protected "$p"
done
refused_protected "$HOME/.claude/.."

allowed_protected "$HOME/.claude/himmel"
allowed_protected "$HOME/.claude/channels/telegram"
allowed_protected "$HOME/.claude/handover/bridge"
refused_protected "$HOME/.claude/himmel-not-created-yet"
allowed_protected "/tmp/uninstall-guard-protected-fixture-$$"

mkdir -p "$HOME/.ssh/keys"
refused_protected "$HOME/.ssh/keys"
refused_protected "$HOME/Documents/project"
refused_protected "$HOME/.claude/plugins/x"
refused_protected "$HOME/.config/x"
allowed_protected "$HOME/.claude/himmel"
allowed_protected "$HOME/.claude/channels/telegram"
allowed_protected "$HOME/.claude/handover/bridge"
allowed_protected "$TMP/anything"

SYMA_HOME="$TMP/syma-home"
mkdir -p "$SYMA_HOME/.claude" "$SYMA_HOME/Documents"
ln -s "$SYMA_HOME/Documents" "$SYMA_HOME/.claude/channels"
_sym_saved_home="$HOME"
HOME="$SYMA_HOME"
export HOME
refused_protected "$HOME/Documents/telegram"
refused_protected "$HOME/.claude/channels/telegram"
HOME="$_sym_saved_home"
export HOME

SYMA2_HOME="$TMP/syma2-home"
mkdir -p "$SYMA2_HOME/.claude" "$TMP/syma2-elsewhere"
ln -s "$TMP/syma2-elsewhere" "$SYMA2_HOME/.claude/channels"
_sym_saved_home="$HOME"
HOME="$SYMA2_HOME"
export HOME
refused_protected "$HOME/.claude/channels/telegram"
HOME="$_sym_saved_home"
export HOME

SYMB_HOME="$TMP/symb-home"
mkdir -p "$SYMB_HOME/Documents/claude-elsewhere"
ln -s "$SYMB_HOME/Documents/claude-elsewhere" "$SYMB_HOME/.claude"
_sym_saved_home="$HOME"
HOME="$SYMB_HOME"
export HOME
refused_protected "$HOME/.claude/himmel"
HOME="$_sym_saved_home"
export HOME

SYMC_HOME="$TMP/symc-home"
mkdir -p "$SYMC_HOME/.claude/himmel" "$SYMC_HOME/.claude/channels/telegram" \
         "$SYMC_HOME/.claude/handover/bridge" "$SYMC_HOME/Documents"
_sym_saved_home="$HOME"
HOME="$SYMC_HOME"
export HOME
allowed_protected "$HOME/.claude/himmel"
allowed_protected "$HOME/.claude/channels/telegram"
allowed_protected "$HOME/.claude/handover/bridge"
allowed_protected "$HOME/.claude/himmel/../himmel"
refused_protected "$HOME/.claude/channels/../../Documents"
allowed_protected "$HOME//.claude//himmel/"
HOME="$_sym_saved_home"
export HOME

allowed_protected "$TMP/uninstall-guard-lexical-fixture-$$"

SYME_HOME="$TMP/syme-home"
mkdir -p "$SYME_HOME/.claude/himmel" "$SYME_HOME/.claude/handover/bridge" \
         "$SYME_HOME/Documents/elsewhere" "$TMP/e-elsewhere"
ln -s "$SYME_HOME/Documents/elsewhere" "$SYME_HOME/.claude/link"
ln -s "$TMP/e-elsewhere" "$SYME_HOME/.claude/link2"
_sym_saved_home="$HOME"
HOME="$SYME_HOME"
export HOME
refused_protected "$HOME/.claude/link/../himmel"
refused_protected "$HOME/.claude/link/../channels/telegram"
refused_protected "$HOME/.claude/link2/../himmel"
allowed_protected "$HOME/.claude/himmel/../himmel"
allowed_protected "$HOME/.claude/handover/../handover/bridge"
HOME="$_sym_saved_home"
export HOME

SYMF_HOME="$TMP/symf-home"
mkdir -p "$SYMF_HOME/.claude/himmel" "$TMP/symf-elsewhere"
ln -s "$TMP/symf-elsewhere" "$TMP/symf-link"
_sym_saved_home="$HOME"
HOME="$SYMF_HOME"
export HOME
refused_protected "$TMP/symf-link/../symf-home/.claude/himmel"
refused_protected "$TMP/symf-link/../symf-home/.claude/channels/telegram"
refused_protected "$HOME/../symf-home/.claude/himmel"
allowed_protected "$HOME/.claude/../.claude/himmel"
HOME="$_sym_saved_home"
export HOME

SYMG_HOME="$TMP/symg-home"
mkdir -p "$SYMG_HOME/.claude" "$SYMG_HOME/Documents" "$TMP/g-elsewhere" "$TMP/g-elsewhere2"
ln -s "$TMP/g-elsewhere" "$SYMG_HOME/.claude/link"
ln -s "$TMP/g-elsewhere2" "$SYMG_HOME/Documents/link2"
_sym_saved_home="$HOME"
HOME="$SYMG_HOME"
export HOME
refused_protected "$HOME/.claude/link/data"
refused_protected "$HOME/Documents/link2/x"
allowed_protected "$TMP/g-elsewhere/data"
allowed_protected "$HOME/.claude/himmel"
allowed_protected "$HOME/.claude/channels/telegram"
allowed_protected "$HOME/.claude/handover/bridge"
HOME="$_sym_saved_home"
export HOME

_hooks_saved_repo="$REPO_ROOT"
_hooks_saved_hooks_repo="$HOOKS_REPO_ROOT"
mkdir -p "$TMP/hooks-bin" "$TMP/hooks-worktree" "$TMP/hooks-repo/.git/hooks"
ln -s "$(command -v grep)" "$TMP/hooks-bin/grep"
printf 'gitdir: /unresolved/fixture\n' > "$TMP/hooks-worktree/.git"
printf '# sample\n' > "$TMP/hooks-repo/.git/hooks/pre-commit.sample"
for hooks_case in G-hooks-1 G-hooks-2 G-hooks-3 G-hooks-3b; do
    case "$hooks_case" in
        G-hooks-1) REPO_ROOT="$TMP/hooks-worktree"; HOOKS_REPO_ROOT="$TMP/hooks-worktree"; hooks_expected=2 ;;
        G-hooks-2) REPO_ROOT="$TMP/hooks-repo"; HOOKS_REPO_ROOT="$TMP/hooks-repo"; hooks_expected=1 ;;
        G-hooks-3)
            printf '# File generated by pre-commit: https://pre-commit.com\n# ID: 138fd403232d2ddd5efb44317e38bf03\n' > "$TMP/hooks-repo/.git/hooks/pre-commit"
            REPO_ROOT="$TMP/hooks-repo"; HOOKS_REPO_ROOT="$TMP/hooks-repo"; hooks_expected=0
            ;;
        G-hooks-3b)
            printf '#!/bin/sh\n# my own gate; runs pre-commit run --all-files when it is installed\n' > "$TMP/hooks-repo/.git/hooks/pre-commit"
            REPO_ROOT="$TMP/hooks-repo"; HOOKS_REPO_ROOT="$TMP/hooks-repo"; hooks_expected=1
            ;;
    esac
    PATH="$TMP/hooks-bin" repo_has_framework_hooks; hooks_rc=$?
    REPO_ROOT="$_hooks_saved_repo"
    HOOKS_REPO_ROOT="$_hooks_saved_hooks_repo"
    if [ "$hooks_rc" -eq "$hooks_expected" ]; then
        echo "PASS $hooks_case (rc=$hooks_rc)"
    else
        echo "FAIL $hooks_case — expected rc=$hooks_expected, got rc=$hooks_rc"
        FAILED=$((FAILED + 1))
    fi
done

mkdir -p "$TMP/hooks-resolved/.git/objects" "$TMP/hooks-resolved/.git/refs" "$TMP/hooks-resolved/.git/hooks"
printf 'ref: refs/heads/main\n' > "$TMP/hooks-resolved/.git/HEAD"
rmdir "$TMP/hooks-resolved/.git/hooks"
REPO_ROOT="$TMP/hooks-resolved"
HOOKS_REPO_ROOT="$TMP/hooks-resolved"
GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null repo_has_framework_hooks; hooks_rc=$?
REPO_ROOT="$_hooks_saved_repo"
HOOKS_REPO_ROOT="$_hooks_saved_hooks_repo"
if [ "$hooks_rc" -eq 1 ]; then
    echo 'PASS G-hooks-4 (rc=1)'
else
    echo "FAIL G-hooks-4 — expected rc=1, got rc=$hooks_rc"
    FAILED=$((FAILED + 1))
fi

mkdir -p "$TMP/hooks-unreadable/.git/objects" "$TMP/hooks-unreadable/.git/refs" "$TMP/hooks-unreadable/.git/hooks"
printf 'ref: refs/heads/main\n' > "$TMP/hooks-unreadable/.git/HEAD"
printf '# File generated by pre-commit: https://pre-commit.com\n# ID: 138fd403232d2ddd5efb44317e38bf03\n' > "$TMP/hooks-unreadable/.git/hooks/commit-msg"
if chmod 000 "$TMP/hooks-unreadable/.git/hooks/commit-msg" 2>/dev/null && [ ! -r "$TMP/hooks-unreadable/.git/hooks/commit-msg" ]; then
    REPO_ROOT="$TMP/hooks-unreadable"
    HOOKS_REPO_ROOT="$TMP/hooks-unreadable"
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null repo_has_framework_hooks; hooks_rc=$?
    REPO_ROOT="$_hooks_saved_repo"
    HOOKS_REPO_ROOT="$_hooks_saved_hooks_repo"
    if [ "$hooks_rc" -eq 2 ]; then
        echo 'PASS G-hooks-5 (rc=2)'
    else
        echo "FAIL G-hooks-5 — expected rc=2, got rc=$hooks_rc"
        FAILED=$((FAILED + 1))
    fi
elif [ "$(id -u)" -eq 0 ]; then
    echo 'SKIP G-hooks-5 (root can read mode-000 files)'
else
    echo 'SKIP G-hooks-5 (chmod 000 did not deny read on this filesystem; fixture cannot be built)'
fi
chmod 600 "$TMP/hooks-unreadable/.git/hooks/commit-msg"
rm -rf "$TMP/hooks-unreadable"

mkdir -p "$TMP/hooks-unsearchable/.git/objects" "$TMP/hooks-unsearchable/.git/refs" "$TMP/hooks-unsearchable/.git/hooks"
printf 'ref: refs/heads/main\n' > "$TMP/hooks-unsearchable/.git/HEAD"
printf '# File generated by pre-commit: https://pre-commit.com\n# ID: 138fd403232d2ddd5efb44317e38bf03\n' > "$TMP/hooks-unsearchable/.git/hooks/commit-msg"
if chmod 000 "$TMP/hooks-unsearchable/.git/hooks" 2>/dev/null && { [ ! -r "$TMP/hooks-unsearchable/.git/hooks" ] || [ ! -x "$TMP/hooks-unsearchable/.git/hooks" ]; }; then
    REPO_ROOT="$TMP/hooks-unsearchable"
    HOOKS_REPO_ROOT="$TMP/hooks-unsearchable"
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null repo_has_framework_hooks; hooks_rc=$?
    REPO_ROOT="$_hooks_saved_repo"
    HOOKS_REPO_ROOT="$_hooks_saved_hooks_repo"
    if [ "$hooks_rc" -eq 2 ]; then
        echo 'PASS G-hooks-6 (rc=2)'
    else
        echo "FAIL G-hooks-6 — expected rc=2, got rc=$hooks_rc"
        FAILED=$((FAILED + 1))
    fi
elif [ "$(id -u)" -eq 0 ]; then
    echo 'SKIP G-hooks-6 (root can enumerate mode-000 directories)'
else
    echo 'SKIP G-hooks-6 (chmod 000 did not deny read/search on this filesystem; fixture cannot be built)'
fi
chmod 700 "$TMP/hooks-unsearchable/.git/hooks"
rm -rf "$TMP/hooks-unsearchable"

mkdir -p "$TMP/hooks-grep-error/.git/hooks"
printf '# readable hook\n' > "$TMP/hooks-grep-error/.git/hooks/commit-msg"
rm "$TMP/hooks-bin/grep"
cat > "$TMP/hooks-bin/grep" <<'STUB'
#!/bin/sh
exit 2
STUB
chmod +x "$TMP/hooks-bin/grep"
REPO_ROOT="$TMP/hooks-grep-error"
HOOKS_REPO_ROOT="$TMP/hooks-grep-error"
PATH="$TMP/hooks-bin" repo_has_framework_hooks; hooks_rc=$?
REPO_ROOT="$_hooks_saved_repo"
HOOKS_REPO_ROOT="$_hooks_saved_hooks_repo"
rm "$TMP/hooks-bin/grep"
ln -s "$(command -v grep)" "$TMP/hooks-bin/grep"
if [ "$hooks_rc" -eq 2 ]; then
    echo 'PASS RED 8: G-hooks-7 grep error is unresolved (rc=2)'
else
    echo "FAIL RED 8: G-hooks-7 grep error — expected rc=2, got rc=$hooks_rc"
    FAILED=$((FAILED + 1))
fi
mkdir -p "$TMP/hooks-drive" "$TMP/hooks-drive-repo"
cat > "$TMP/hooks-bin/git" <<'STUB'
#!/bin/sh
[ "$1" = '-C' ] || exit 1
case "$3 $4 $5" in
    'config --get core.hooksPath') exit 1 ;;
    'rev-parse --git-path hooks') printf '%s\n' "$HOOKS_TEST_PATH" ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$TMP/hooks-bin/git"
for hooks_test_path in 'C:/fixture/.git/hooks' 'z:/fixture/.git/hooks' \
    'C:\fixture\.git\hooks' 'z:\fixture\.git\hooks' "$TMP/hooks-posix"; do
    (
        cd "$TMP/hooks-drive" || exit 3
        mkdir -p "$hooks_test_path" || exit 3
        printf '# File generated by pre-commit: https://pre-commit.com\n# ID: 138fd403232d2ddd5efb44317e38bf03\n' > "$hooks_test_path/commit-msg"
        REPO_ROOT="$TMP/hooks-drive-repo"
        HOOKS_REPO_ROOT="$TMP/hooks-drive-repo"
        HOOKS_TEST_PATH="$hooks_test_path" PATH="$TMP/hooks-bin" repo_has_framework_hooks
    ); hooks_rc=$?
    if [ "$hooks_rc" -eq 0 ]; then
        echo "PASS G-hooks-8 $hooks_test_path has framework hooks (rc=0)"
    else
        echo "FAIL G-hooks-8 $hooks_test_path has framework hooks — expected rc=0, got rc=$hooks_rc"
        FAILED=$((FAILED + 1))
    fi
done
rm "$TMP/hooks-bin/git"

echo ""
if [ "$FAILED" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$FAILED FAILURE(S)"
    exit 1
fi
