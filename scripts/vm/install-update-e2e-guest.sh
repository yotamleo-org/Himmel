#!/bin/bash
# install-update-e2e-guest.sh - runs on a throwaway Linux or macOS machine (bash 3.2): a fresh install, then an update.
# Usage: install-update-e2e-guest.sh <commit> <old commit> <repository URL>
set -u
commit=${1:?commit} old=${2:?old} url=${3:?repository URL}
here=$(cd "$(dirname "$0")" && pwd)
export PAGER=cat GIT_PAGER=cat NONINTERACTIVE=1 HOMEBREW_NO_ASK=1 DISABLE_AUTOUPDATER=1
[ ! -x /opt/homebrew/bin/brew ] || eval "$(/opt/homebrew/bin/brew shellenv)"
export PATH="$HOME/.local/bin:$HOME/.bun/bin:$PATH"

for used in "$HOME/himmel" "$HOME/.himmel" "$HOME/.claude/settings.json" "$HOME/himmel-trial" "$HOME/himmel-e2e-update"; do
    [ ! -e "$used" ] || { echo "REFUSED: $used exists, so this is not a throwaway machine"; exit 2; }
done
! command -v himmel >/dev/null 2>&1 || { echo "REFUSED: himmel is already on PATH"; exit 2; }
[ -z "${CLAUDE_CONFIG_DIR:-}" ] || { echo "REFUSED: CLAUDE_CONFIG_DIR is set, so Claude settings live elsewhere"; exit 2; }

missing=""
for tool in git node jq python3 claude codex; do command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"; done
[ -z "$missing" ] || { echo "MISSING TOOLS:$missing (the guide's first step installs them)"; exit 3; }
git config --global user.name >/dev/null || git config --global user.name "New User"
git config --global user.email >/dev/null || git config --global user.email "new@example.invalid"

top=$HOME
claude_bin=$(command -v claude) codex_bin=$(command -v codex)
new_home() {
    export HOME="$top/$1"
    export PATH="$HOME/.local/bin:$PATH"
    if ! { mkdir -p "$HOME/.local/bin" && ln -s "$claude_bin" "$HOME/.local/bin/claude" && ln -s "$codex_bin" "$HOME/.local/bin/codex" &&
        git config --global user.name "New User" && git config --global user.email "new@example.invalid"; }; then
        echo "cannot make another home folder"
        exit 3
    fi
}

bad=0 stage=""
check() {
    local what=$1 log
    shift
    log="$here/$stage-$(printf '%s' "$what" | tr -c 'A-Za-z0-9' '-').log"
    if "$@" >"$log" 2>&1 </dev/null; then
        echo "CHECK ok   $stage: $what"
    else
        echo "CHECK FAIL $stage: $what"
        tail -20 "$log"
        bad=1
    fi
}
listing() { find "$HOME" -xdev \( -type f -o -type l \) ! -path "$HOME/himmel/*" ! -path "$HOME/himmel-trial/*" ! -path "$here/*" ! -path "$HOME/Library/Caches/*" 2>/dev/null | sort >"$here/home.$1"; }
delta() {
    local sign
    for sign in + -; do
        if [ "$sign" = + ]; then comm -13 "$here/home.$1" "$here/home.$2"; else comm -23 "$here/home.$1" "$here/home.$2"; fi |
            sed "s|^$HOME|~|" | awk -F/ -v s="$sign" '{ if (NF > 4) n[$1 "/" $2 "/" $3 "/" $4]++; else print s " " $0 } END { for (k in n) print s " " k "/... (" n[k] " files)" }' | sort
    done
}

git clone -q --bare "$url" "$here/origin.git" || { echo "cannot clone $url"; exit 3; }
[ ! -f "$here/new.bundle" ] || git -C "$here/origin.git" fetch -q "$here/new.bundle" '+refs/*:refs/*' || { echo "cannot read the bundle"; exit 3; }
git -C "$here/origin.git" cat-file -e "$commit^{commit}" || { echo "the commit did not arrive: $commit"; exit 3; }
git -C "$here/origin.git" symbolic-ref HEAD refs/heads/main

fresh() {
    local p="$HOME/himmel-trial" h="$HOME/himmel"
    git -C "$here/origin.git" update-ref refs/heads/main "$commit"
    listing before
    if ! { git clone -q "$here/origin.git" "$h" && git init -q -b main "$p" && git -C "$p" commit -q --allow-empty -m "chore: initial commit"; }; then
        echo "cannot make the checkout and the spare project"
        exit 3
    fi
    cd "$p" || exit 3
    check "install at project scope" node "$h/scripts/himmelctl/bin.js" install --scope project
    git commit --allow-empty -m "chore: try main #1" >"$here/refusal.txt" 2>&1 && echo "the commit went through" >"$here/refusal.txt"
    check "a commit on main is refused" grep "Committing directly on 'main' is not allowed" "$here/refusal.txt"
    check "status" node "$h/scripts/himmelctl/bin.js" status
    listing installed
    echo "--- home folder, before the install -> after it"
    delta before installed
    check "uninstall" node "$h/scripts/himmelctl/bin.js" uninstall --yes
    cd "$HOME" || exit 3
    listing removed
    echo "--- home folder, before the install -> after the uninstall"
    delta before removed
    rm -rf "$p" "$h"
}

update() {
    new_home himmel-e2e-update
    local p="$HOME/himmel-trial" h="$HOME/himmel"
    git -C "$here/origin.git" update-ref refs/heads/main "$old"
    if ! { git clone -q "$here/origin.git" "$h" && git init -q -b main "$p" && git -C "$p" commit -q --allow-empty -m "chore: initial commit"; }; then
        echo "cannot make the checkout and the spare project"
        exit 3
    fi
    cd "$p" || exit 3
    check "install of the old version" node "$h/scripts/himmelctl/bin.js" install --scope project
    git -C "$here/origin.git" update-ref refs/heads/main "$commit"
    listing old
    check "git pull --ff-only" git -C "$h" pull -q --ff-only
    check "himmel update" himmel update
    check "the checkout stands on the new commit" test "$(git -C "$h" rev-parse HEAD)" = "$commit"
    listing new
    echo "--- home folder, old version -> updated"
    delta old new
    check "uninstall after the update" node "$h/scripts/himmelctl/bin.js" uninstall --yes
    check "no himmel command is left" test -z "$(find "$HOME/.local/bin" -name 'himmel*' 2>/dev/null)"
    check "no marketplace or himmel plugin is left in the settings" jq -e \
        '(.extraKnownMarketplaces // {}) == {} and ([(.enabledPlugins // {}) | keys[] | select(endswith("@himmel"))] == [])' "$HOME/.claude/settings.json"
    check "no himmel plugin is left installed" jq -e '[(.plugins // {}) | keys[] | select(endswith("@himmel"))] == []' "$HOME/.claude/plugins/installed_plugins.json"
}

stage=fresh
echo "=== STAGE $stage"
fresh
stage=update
echo "=== STAGE $stage"
update
[ "$bad" = 0 ] && { echo "E2E GOOD"; exit 0; }
echo "E2E NOT GOOD"
exit 1
