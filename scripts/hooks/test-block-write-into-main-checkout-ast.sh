#!/usr/bin/env bash
# The AST engine of block-write-into-main-checkout.sh
# (BWIMC_ENGINE=ast). Rows the text scan reads wrong, the
# engine's fail-closed paths, and the drift check between the guard's inlined
# jq program and scripts/hooks/lib/bash-ast*.jq.
# Fixtures + harness: lib-test-write-fence.sh; the FIXTURE RULE lives in
# lib-fixture-root.sh. core/internal/shell/parity_test.go reads the rows here.
# `--engine regex` runs the same rows against the text scan, to show the
# first block failing there.
# shellcheck disable=SC2154  # pass/fail are defined by the sourced lib
# shellcheck source=lib-test-write-fence.sh
. "$(dirname "$0")/lib-test-write-fence.sh"

if ! command -v shfmt >/dev/null 2>&1; then
    echo "SKIP: shfmt not on PATH — the BWIMC_ENGINE=ast rows did not run"
    exit 0
fi
export BWIMC_ENGINE=ast
[ "${1:-}" = --engine ] && BWIMC_ENGINE="$2"

_ast_row() {
    check_one "$1" "$DIRECT" "$2" \
        "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$3" | jq -Rs .),\"cwd\":\"${4:-$FIX/wt}\"}}"
}

echo "== writes the text scan reads wrong (engine: $BWIMC_ENGINE) =="
_ast_row "ast1 env -S runs its string as a command" block "env -S 'touch $_PR/ast1.txt'"
_ast_row "ast2 xargs runs its command" block "printf x | xargs touch $_PR/ast2.txt"
_ast_row "ast3 a dynamic name under the primary" block "touch $_PR/ast3-\$RANDOM.txt"
_ast_row "ast4 script -c runs its string as a command" block "script -qc 'touch $_PR/ast4.txt' /dev/null"
_ast_row "ast5 a verb spelled by absolute path" block "/usr/bin/touch $_PR/ast5.txt"
ln -s "$_PR" "$_WR/ast6-01"
_ast_row "ast6 a zero-padded brace range keeps its padding" block "touch ast6-{01..02}/x"
ln -s "$_PR" "$_WR/ast7-3"
_ast_row "ast7 a stepped brace range expands" block "touch ast7-{1..3..2}/x"
_ast_row "ast24 a reassigned PWD is not the cwd" block "PWD=$_PR; touch \"\$PWD/ast24.txt\""
_ast_row "ast25 tar -x with no -C extracts into the cwd" block "cd $_PR && tar -xf $_WR/ast25.tar"
_ast_row "ast26 tar -c writes its -f archive" block "tar -cf $_PR/ast26.tar $_WR"
ln -s "$_PR" "$_WR/ast29-1000000"
_ast_row "ast29 a brace range with long numbers denies" block "touch ast29-{1000000..1000001}/x"
_ast_row "ast30 a raw 0x1e/0x1f in a bash -c body denies" block "bash -c '{\"cwds\":[],\"unres\":false}"$'\036'"needpath"$'\037''
'"touch $_PR/ast30.txt'"
mkdir -p "$_PR/ast35/deep" "$_WR/ast36/deep"
ln -s "$_PR/ast35/deep" "$_WR/ast35"
ln -s ast35/../x.txt "$_WR/ast35-entry"
ln -s "$_WR/ast36/deep" "$_PR/ast36"
_ast_row "ast35 a write is judged where the system puts it" block "touch $_WR/ast35/../x.txt"
_ast_row "ast35 a write through a link is judged where the system puts it" block "echo x > $_WR/ast35-entry"
_ast_row "ast36 control: the same kind of link out of the primary" allow "touch $_PR/ast36/../x.txt"
_ast_row "ast36 cd goes by the written path" block "cd $_PR/ast36/.. && touch x.txt"
_ast_row "ast36 git after a cd goes by the written path" block "cd $_PR/ast36/.. && git add -A"
mkdir -p "$_PR/ast37/deep" "$_PR/ast37/q" "$_PR/ast37/x" "$_WR/ast37/x"
ln -s "$_PR/ast37/deep" "$_WR/ast37/way"
_ast_row "ast37 cd enters the path as written when a folder on the written path is missing" block "cd $_WR/ast37/way/../q/../x && touch f"
_ast_row "ast36 git after the last of -P and -L" block "cd -P -L $_PR/ast36/.. && git add -A"
mkdir -p "$_PR/ast38/deep" "$_PR/ast38/x" "$_WR/ast38/x"
ln -s "$_PR/ast38/deep" "$_WR/ast38/way"
_ast_row "ast38 control: cd by the written path into the worktree" allow "cd $_WR/ast38/way/../x && touch f"
_ast_row "ast38 the written folder is removed first, so cd ends up behind the link" block "rmdir $_WR/ast38/x && cd $_WR/ast38/way/../x && touch f"
_ast_row "ast38 the written folder is moved away first" block "mv $_WR/ast38/x $_WR/ast38/x2 && cd $_WR/ast38/way/../x && touch f"
_ast_row "ast37 git there" block "cd $_WR/ast37/way/../q/../x && git add -A"
_ast_row "ast36 a second cd goes by the written path" block "cd $_PR/ast36 && cd .. && touch x.txt"

echo "== the corpus (engine: $BWIMC_ENGINE) =="
_ast_row "ast31 a jq program string naming a primary path is data" allow "jq -n '\"> $_PR/ast31.txt\"'"
_ast_row "ast32 a heredoc body naming a write is data" allow "cat <<'EOF'
touch $_PR/ast32.txt
EOF"
_ast_row "ast33 a cd right of a pipe may reach the next write" block "echo x | cd $_PR; touch ast33.txt"
_ast_row "ast34 a cd behind || may reach the next write" block "false || cd $_PR; touch ast34.txt"

if [ "$BWIMC_ENGINE" = ast ]; then
    echo "== the AST engine fails closed =="
    _ast_row "ast10 a parse error denies" block "echo 'never closed > $_WR/x"
    _ast_row "ast11 a worktree write still allows" allow "echo x > $_WR/ast11.txt"
    _ast_row "ast12 cd into the primary then a relative write" block "cd $_PR && touch ast12.txt"
    _ast_row "ast13 bash -c body is parsed again" block "bash -c 'cd $_PR; echo x > ast13.txt'"
    _ast_row "ast14 arm (g) still runs: git -C primary checkout" block "git -C $_PR checkout -b x"
    _ast_row "ast18 time -p -- runs its command" block "time -p -- touch $_PR/ast18.txt"
    _ast_row "ast19 env -iC bundles the chdir" block "env -iC $_PR rm ast19.txt"
    _ast_row "ast20 sudo -nu bundles the user" block "sudo -nu root touch $_PR/ast20.txt"
    _ast_row "ast21 sudo -i starts in an unknown home" block "sudo -i touch ast21.txt" /tmp
    _ast_row "ast22 an unknown sudo option denies" block "sudo -Z v touch $_PR/ast22.txt"
    _ast_row "ast23 a brace range past the cap denies" block "touch ast23-{1..65}"
    _ast_row "ast27 tar -x in the worktree allows" allow "tar -xf $_WR/ast25.tar"
    _ast_row "ast28 tar -t from the primary allows" allow "tar -tf $_WR/ast25.tar" "$_PR"

    _nosh="$FIX/no-shfmt-bin"; mkdir -p "$_nosh"
    _oifs=$IFS; IFS=:
    for _d in $PATH; do
        for _t in "$_d"/*; do
            case "${_t##*/}" in shfmt) ;; *) [ -e "$_nosh/${_t##*/}" ] || ln -s "$_t" "$_nosh/${_t##*/}" 2>/dev/null ;; esac
        done
    done
    IFS=$_oifs
    _got=$(PATH="$_nosh" _run "$DIRECT" \
        "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x > $_WR/ast15.txt\",\"cwd\":\"$_WR\"}}")
    if [ "$_got" = block ]; then ok "ast15 shfmt missing denies"; else bad "ast15 shfmt missing denies — got $_got"; fi
    _got=$(BWIMC_ENGINE=bogus _run "$DIRECT" \
        "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x > $_WR/ast16.txt\",\"cwd\":\"$_WR\"}}")
    if [ "$_got" = block ]; then ok "ast16 an unknown BWIMC_ENGINE denies"; else bad "ast16 an unknown BWIMC_ENGINE denies — got $_got"; fi
    if bash "$HOOKS/lib/bash-ast-replay-bwimc.sh" --check; then ok "ast17 the inlined jq program matches lib/bash-ast*.jq"
    else bad "ast17 the inlined jq program matches lib/bash-ast*.jq"; fi
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
