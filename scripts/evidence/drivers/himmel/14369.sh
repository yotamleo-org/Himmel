#!/usr/bin/env bash
# evidence: the write fence reads the options of tar, cpio and unzip as the programs do (shortened long options, joined values, words after --, the last of contrary switches), so those spellings are refused from the primary checkout and the listing and pipe-only calls stay allowed.
# verify: fix
# mutate: scripts/hooks/block-write-into-main-checkout.sh::"$g"*) if [ "${#g}" -ge "$m" ]; then _BWIMC_LONG=${e##*:}; return 0; fi ;;
# not-shown: a live Claude Code session; the hook reads the PreToolUse payload the harness would send (https://code.claude.com/docs/en/hooks); nothing is unpacked
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
tree="$(pwd -P)"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE EDIT_ON_MAIN_OK
# shellcheck source=/dev/null
. scripts/hooks/lib-fixture-root.sh
root=$(fixture_root) || exit 2
w=$(mktemp -d "$root/.ev14369-XXXXXX") || exit 2 # prim-ok: the fixture must not lie under a temp root the fence exempts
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

for c in 'tar --extrac -f /outside/x.tar' 'cpio --extrac' 'tar -xf /outside/x.tar -- --to-stdout' \
    'unzip -l --l /outside/x.zip' 'unzip -Ocp936 /outside/x.zip' "bash <<< 'cpio -id'" \
    'tar -xf /outside/x.tar --to-command=cat' 'tar --exclude -- -xf /outside/x.tar' 'cpio -id -- -o' \
    'unzip /outside/a:-b.zip'; do
    want 2 "$w/primary" "$c"
    want 0 "$w/wt" "$c"
done
want 2 "$w/wt" "find . | cpio -pdm $w/primary/sub"
want 2 "$w/wt" "cpio -o -O $w/primary/x.cpio"
want 2 "$w/wt" "tar -xf /outside/x.tar --direc=$w/primary"
want 0 "$w/primary" 'tar -xf /outside/x.tar --to-stdo'
want 0 "$w/primary" 'tar -tf /outside/x.tar -- -x'
want 0 "$w/primary" 'unzip --l -l /outside/x.zip'
want 0 "$w/primary" "bash <<< 'cpio -t'"

if [ "$bad" = 0 ]; then
    echo 'EVIDENCE-CLAIM holds'
    exit 0
fi
echo 'EVIDENCE-CLAIM fails: a spelling is read otherwise than the program reads it'
exit 1
