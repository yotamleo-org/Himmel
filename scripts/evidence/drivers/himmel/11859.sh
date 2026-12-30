#!/usr/bin/env bash
# evidence: a purge uninstall keeps the qmd checkout under --yes, asks under himmelctl at a terminal and keeps it on n, removes it after a y to its own question, never takes a collection out of the index, still refuses a checkout beside the default path, and keeps the himmelctl cache folder when INDEX_PATH leads into it.
# verify: fix
# mutate: scripts/uninstall.sh::case "$_ans" in [yY]|[yY][eE][sS]) return 0 ;; esac
set -u
# not-shown: a real install or a real qmd binary, index or server (https://github.com/tobi/qmd), the plugin, hook and task legs (himmelctl runs uninstall.sh through a shim that skips them), and the refusals the qmd provenance suite covers (n, empty, end of input, kept user work, symlinked path)

tree=$PWD
w="$(mktemp -d "${TMPDIR:?}/ev-11859.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd -P -- "$w" && pwd)" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; }
unset QMD_FORK_DIR HIMMEL_PROVENANCE_DIR CLAUDE_CONFIG_DIR HIMMEL_USER_SETTINGS HIMMELCTL_CACHE_DIR

[ -f "$tree/scripts/lib/qmd-bin.sh" ] || { echo "EVIDENCE-CLAIM fails: run this driver from the repository root"; exit 1; }
# shellcheck disable=SC1091
. "$tree/scripts/lib/provenance.sh"
# shellcheck disable=SC1091
. "$tree/scripts/lib/qmd-bin.sh"
# The recorder's tree is an archive without .git, and uninstall.sh stops when it cannot name its own checkout.
[ -e "$tree/.git" ] || git -C "$tree" init -q || { echo "EVIDENCE-CLAIM fails: the tree cannot be made a checkout"; exit 1; }

mkdir -p "$w/bin"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "$*" >>"%s"\n[ "$2" != show ] || printf "Collection: %%s\\n  Path:     %%s\\n  Pattern:  **/*.md\\n" "$3" /vault\n' "$w/qmd.log" >"$w/bin/qmd"
printf '#!/bin/sh\nexit 97\n' >"$w/bin/claude"
chmod 755 "$w/bin/qmd" "$w/bin/claude"
export PATH="$w/bin:$PATH" BUN_INSTALL="$w/no-bun"

bad=""

type_on() {
    local i=0
    until grep -q -F -- "$1" "$w/ctl.out" 2>/dev/null || [ "$i" -ge 30 ]; do sleep 1; i=$((i + 1)); done
    sleep 1
    printf '%s\n' "$2"
}
run_himmelctl() {
    local c=(env "QMD_FORK_DIR=$fork" "HIMMELCTL_REPO_ROOT=$w/ctl-repo" "HIMMELCTL_BIN_DIR=$w/ctl-bin" node "$tree/scripts/himmelctl/bin.js" uninstall --purge-state)
    local rc
    : >"$w/ctl.out"
    { type_on 'Proceed? [y/N]' y; type_on 'Remove the qmd search tool' n; sleep 2; } | {
        if script --version >/dev/null 2>&1; then
            script -qefc "$(printf '%q ' "${c[@]}")" /dev/null >"$w/ctl.out" 2>&1
        else
            script -q /dev/null "${c[@]}" >"$w/ctl.out" 2>&1
        fi
    }
    rc=$?
    cat "$w/ctl.out"
    return "$rc"
}
mkdir -p "$w/ctl-repo/scripts" "$w/ctl-bin"
printf '#!/usr/bin/env bash\nexec bash %q "$@" --skip-tasks --skip-plugins --skip-hooks\n' "$tree/scripts/uninstall.sh" >"$w/ctl-repo/scripts/uninstall.sh"

run_case() {
    export HOME="$w/$1"
    mkdir -p "$HOME/.claude"
    printf '{}\n' >"$HOME/.claude/settings.json"
    fork="$(_qmd_fork_dir)"
    [ "$1" != beside ] || fork="$(dirname "$fork")/other-fork"
    case "$fork" in "$HOME"/*) ;; *) echo "EVIDENCE-CLAIM fails: the fork path is not under the scratch home"; exit 1 ;; esac
    mkdir -p "$fork"
    git -C "$fork" init -q
    printf 'fork file\n' >"$fork/tracked.txt"
    git -C "$fork" add -A
    git -C "$fork" -c user.email=evidence-driver -c user.name=ev commit -qm seed || { echo "EVIDENCE-CLAIM fails: no fixture commit"; exit 1; }
    git init -q --bare "$w/$1-origin.git"
    git -C "$fork" remote add origin "$w/$1-origin.git"
    git -C "$fork" push -q origin HEAD:refs/heads/main || { echo "EVIDENCE-CLAIM fails: no fixture push"; exit 1; }
    stamp="$(QMD_FORK_DIR="$fork" _qmd_build_stamp)"
    printf 'ok\n' >"$stamp"
    (
        prov_begin --writer install.sh -- "ev-$1" >/dev/null
        prov_record create file "$stamp" --pre-absent --post-file "$stamp" \
            --scope machine --class code --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
        prov_record register collection - --unit ev-vault --post-text /vault --scope machine --class code \
            --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
        prov_end ok >/dev/null
    )
    : >"$w/qmd.log"
    cmd=(env "QMD_FORK_DIR=$fork" bash "$tree/scripts/uninstall.sh" --purge-state --skip-tasks --skip-plugins --skip-hooks)
    if [ "$2" = himmelctl ]; then
        out="$(cd "$HOME" && run_himmelctl)"
    elif [ "$2" = yes ]; then
        out="$(cd "$HOME" && "${cmd[@]}" --yes </dev/null 2>&1)"
    elif script --version >/dev/null 2>&1; then
        out="$(cd "$HOME" && printf 'y\ny\n' | script -qec "$(printf '%q ' "${cmd[@]}")" /dev/null 2>&1)"
    else
        out="$(cd "$HOME" && { sleep 3; echo y; sleep 1; echo y; sleep 2; } | script -q /dev/null "${cmd[@]}" 2>&1)"
    fi
    rc=$?
    out="$(printf '%s\n' "$out" | tr -d '\r\004\010')"
    printf '%s\n' "$out" | grep 'kept: .*qmd-fork\|kept: .*other-fork\|Remove the qmd search tool\|removed: .*qmd\|qmd collection\|search index\|suspicious' | sed "s|$HOME|~|g; s|^|   |"
    state=removed
    [ ! -e "$fork" ] || state=present
    removes=$(grep -c 'collection remove' "$w/qmd.log")
    echo "   exit $rc, checkout $state, 'collection remove' calls: $removes"
}

echo "1. --purge-state --yes: the collection and the checkout"
run_case yes-run yes
[ "$rc" -eq 0 ] || bad="$bad yes-exit-$rc"
[ "$removes" -eq 0 ] || bad="$bad collection-removed"
grep -q -F 'kept: ev-vault (your search index is never changed)' <<<"$out" || bad="$bad collection-not-named"
[ "$state" = present ] || bad="$bad yes-removed-the-checkout"
grep -q -F "kept: $fork (not confirmed)" <<<"$out" || bad="$bad checkout-not-named"

echo "2. --purge-state at a terminal, y to the checkout question"
run_case answered tty
{ [ "$rc" -eq 0 ] && [ "$state" = removed ]; } || bad="$bad y-did-not-remove"
grep -q -F "Remove the qmd search tool himmel installed at $fork?" <<<"$out" || bad="$bad not-asked"
[ "$removes" -eq 0 ] || bad="$bad collection-removed-after-y"

echo "3. himmelctl uninstall --purge-state at a terminal, n to the checkout question"
run_case usual himmelctl
[ "$rc" -eq 0 ] || bad="$bad usual-exit-$rc"
grep -q -F "Remove the qmd search tool himmel installed at $fork?" <<<"$out" || bad="$bad usual-not-asked"
[ "$state" = present ] || bad="$bad usual-removed"
[ "$removes" -eq 0 ] || bad="$bad usual-collection-removed"

echo "4. a checkout beside the default path"
run_case beside yes
{ [ "$rc" -eq 2 ] && [ "$state" = present ] && grep -q 'refusing suspicious path' <<<"$out"; } || bad="$bad beside-path"

echo "5. INDEX_PATH leads into ~/.claude/himmel, a folder every uninstall removes"
mkdir -p "$w/index/.claude/himmel"
export INDEX_PATH="$w/index/.claude/himmel/index.sqlite"
printf 'the user index\n' >"$INDEX_PATH"
run_case index yes
{ [ "$rc" -eq 0 ] && [ "$(cat "$INDEX_PATH" 2>/dev/null)" = "the user index" ]; } || bad="$bad index-in-a-removed-folder"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
