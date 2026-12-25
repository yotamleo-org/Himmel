#!/usr/bin/env bash
# evidence: a purge uninstall removes the qmd checkout at the default fork path and still refuses one beside it.
# not-shown: a real install, a real qmd binary or server, the plugin, hook and task legs, and macOS
# not-shown: the symlinked-path refusal, which the qmd provenance suite covers
set -u

tree=$PWD
w="$(mktemp -d "${TMPDIR:?}/ev-11859.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
unset QMD_FORK_DIR HIMMEL_PROVENANCE_DIR CLAUDE_CONFIG_DIR HIMMEL_USER_SETTINGS HIMMELCTL_CACHE_DIR

[ -f "$tree/scripts/lib/qmd-bin.sh" ] || { echo "EVIDENCE-CLAIM fails: run this driver from the repository root"; exit 1; }
# shellcheck disable=SC1091
. "$tree/scripts/lib/provenance.sh"
# shellcheck disable=SC1091
. "$tree/scripts/lib/qmd-bin.sh"

bad=""

run_case() {
    export HOME="$w/$1"
    mkdir -p "$HOME/.claude"
    printf '{}\n' >"$HOME/.claude/settings.json"
    fork="$(_qmd_fork_dir)"
    [ "$1" = default ] || fork="$(dirname "$fork")/other-fork"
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
        prov_end ok >/dev/null
    )
    out="$(cd "$w" && QMD_FORK_DIR="$fork" bash "$tree/scripts/uninstall.sh" \
        --yes --purge-state --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1)"
    rc=$?
    printf '%s\n' "$out" | grep 'qmd fork checkout\|suspicious' | sed "s|$HOME|~|g; s|^|   |"
    state=removed
    [ ! -e "$fork" ] || state=present
    echo "   exit $rc, checkout $state"
}

echo "1. the default fork path"
run_case default
{ [ "$rc" -eq 0 ] && [ "$state" = removed ]; } || bad="$bad default-path"

echo "2. a checkout beside the default path"
run_case beside
{ [ "$rc" -eq 2 ] && [ "$state" = present ] && printf '%s\n' "$out" | grep -q 'refusing suspicious path'; } || bad="$bad beside-path"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
