#!/usr/bin/env bash
# evidence: an extracting tar, cpio or unzip with no destination, run from the primary checkout, is refused by the write fence; the same call from a worktree, with a destination there, or only listing stays allowed.
# verify: fix
# mutate: scripts/hooks/block-write-into-main-checkout.sh::if [ "${#_bwimc_dirs[@]}" = 0 ] && [ "$_bwimc_so" = 0 ]; then _bwimc_dirs=(.); fi
# not-shown: a live Claude Code session; the hook reads the PreToolUse payload the harness would send (https://code.claude.com/docs/en/hooks); nothing is unpacked
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
tree="$(pwd -P)"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE EDIT_ON_MAIN_OK
# shellcheck source=/dev/null
. scripts/hooks/lib-fixture-root.sh
root=$(fixture_root) || exit 2
w=$(mktemp -d "$root/.ev11888-XXXXXX") || exit 2 # prim-ok: the fixture must not lie under a temp root the fence exempts
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" || exit 2
g() { git -C "$w/primary" -c user.email=t -c user.name=t -c commit.gpgsign=false "$@"; }
git init -q -b main "$w/primary" && g commit -q --allow-empty -m base && g worktree add -q "$w/wt" -b feat/x || exit 2
bad=0

want() {
    local want_rc=$1 cwd=$2 cmd=$3 rc
    jq -cn --arg c "$cmd" --arg d "$cwd" '{tool_name:"Bash",tool_input:{command:$c,cwd:$d}}' \
        | (cd "$cwd" && HOME="$w/home" bash "$tree/scripts/hooks/block-write-into-main-checkout.sh" >/dev/null 2>&1)
    rc=$?
    local shown=${cmd//$w/<scratch>}
    if [ "$rc" = "$want_rc" ]; then
        echo "ok   rc=$rc  [${cwd##*/}] '$shown'"
    else
        echo "BAD  rc=$rc (want $want_rc)  [${cwd##*/}] '$shown'"
        bad=1
    fi
}

for c in 'tar -xzf /outside/x.tgz' 'cpio -id' 'unzip /outside/x.zip'; do
    want 2 "$w/primary" "$c"
    want 0 "$w/wt" "$c"
done
want 0 "$w/primary" "tar -xzf /outside/x.tgz -C $w/wt"
want 0 "$w/primary" "cpio -id -D $w/wt"
want 0 "$w/primary" "unzip /outside/x.zip -d $w/wt"
want 0 "$w/primary" 'tar -tf /outside/x.tar'
want 0 "$w/primary" 'cpio -t'
want 0 "$w/primary" 'unzip -l /outside/x.zip'

if [ "$bad" = 0 ]; then
    echo 'EVIDENCE-CLAIM holds'
    exit 0
fi
echo 'EVIDENCE-CLAIM fails: a no-destination extract from the primary checkout is allowed, or a control is refused'
exit 1
