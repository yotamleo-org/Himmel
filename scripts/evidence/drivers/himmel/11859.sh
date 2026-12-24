#!/usr/bin/env bash
# evidence: a purge uninstall keeps the qmd checkout under --yes, removes it after a y to its own question, never takes a collection out of the index, and still refuses a checkout beside the default path.
# verify: fix
# mutate: scripts/uninstall.sh::qmd_fork_removal_confirmed "$resolved" ||
set -u
# not-shown: a real install or a real qmd binary, index or server (https://github.com/yotamleo-org/qmd), the plugin, hook and task legs, and the refusals the qmd provenance suite covers (n, empty, end of input, kept user work, symlinked path)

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

mkdir -p "$w/bin"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "$*" >>"%s"\n[ "$2" != show ] || printf "Collection: %%s\\n  Path:     %%s\\n  Pattern:  **/*.md\\n" "$3" /vault\n' "$w/qmd.log" >"$w/bin/qmd"
chmod 755 "$w/bin/qmd"
export PATH="$w/bin:$PATH" BUN_INSTALL="$w/no-bun"

bad=""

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
    git -C "$fork" -c user.email=evidence-driver -c user.name=ev -c core.hooksPath=/dev/null commit -qm seed
    git init -q --bare "$w/$1-origin.git"
    git -C "$fork" remote add origin "$w/$1-origin.git"
    git -C "$fork" -c core.hooksPath=/dev/null push -q origin HEAD:refs/heads/main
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
    if [ "$2" = yes ]; then
        out="$(cd "$w" && "${cmd[@]}" --yes </dev/null 2>&1)"
    elif script --version >/dev/null 2>&1; then
        out="$(cd "$w" && printf 'y\ny\n' | script -qec "$(printf '%q ' "${cmd[@]}")" /dev/null 2>&1)"
    else
        out="$(cd "$w" && { sleep 3; echo y; sleep 1; echo y; sleep 2; } | script -q /dev/null "${cmd[@]}" 2>&1)"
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
printf '%s\n' "$out" | grep -q -F 'kept: ev-vault (your search index is never changed)' || bad="$bad collection-not-named"
[ "$state" = present ] || bad="$bad yes-removed-the-checkout"
printf '%s\n' "$out" | grep -q -F "kept: $fork (not confirmed)" || bad="$bad checkout-not-named"

echo "2. --purge-state at a terminal, y to the checkout question"
run_case answered tty
{ [ "$rc" -eq 0 ] && [ "$state" = removed ]; } || bad="$bad y-did-not-remove"
printf '%s\n' "$out" | grep -q -F "Remove the qmd search tool himmel installed at $fork?" || bad="$bad not-asked"
[ "$removes" -eq 0 ] || bad="$bad collection-removed-after-y"

echo "3. a checkout beside the default path"
run_case beside yes
{ [ "$rc" -eq 2 ] && [ "$state" = present ] && printf '%s\n' "$out" | grep -q 'refusing suspicious path'; } || bad="$bad beside-path"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
