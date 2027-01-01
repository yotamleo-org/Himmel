#!/usr/bin/env bash
# Smoke test for scripts/hooks/block-git-stash.sh.
#
# Usage: bash scripts/hooks/test-block-git-stash.sh
#
# Exit codes:
#   0 - all cases passed
#   1 - at least one case failed
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/block-git-stash.sh"
[ -x "$HOOK" ] || chmod +x "$HOOK" 2>/dev/null || true

FAILED=0

run_case() {
    local input="$1"
    local env_assign="${2:-}"
    if [ -n "$env_assign" ]; then
        printf '%s' "$input" | env "$env_assign" bash "$HOOK" >/dev/null 2>&1
    else
        printf '%s' "$input" | bash "$HOOK" >/dev/null 2>&1
    fi
    echo "$?"
}

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label - expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}

j_bash() { printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(printf '%s' "$1" | jq -Rs .)"; }

lang_dir=$(mktemp -d "${TMPDIR:-$HOME}/lang.XXXXXX") || exit 1
cat > "$lang_dir/lang-probe.sh" <<'PROBE'
trap 'case $BASH_COMMAND in *LC_ALL:-*LANG:-*|"export LANG=C") ;; *) [ -s "$LANG_SEEN" ] || { printenv LANG || echo unset; } >"$LANG_SEEN" ;; esac' DEBUG
PROBE
lang_seen=''
for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    : > "$lang_dir/lang-seen"
    env -u LC_ALL -u LANG -u LC_CTYPE ${lang_set:+"$lang_set"} BASH_ENV="$lang_dir/lang-probe.sh" LANG_SEEN="$lang_dir/lang-seen" \
        bash "$HOOK" >/dev/null 2>&1 </dev/null || :
    lang_seen="$lang_seen$(cat "$lang_dir/lang-seen")|"
done
rm -rf "$lang_dir"
assert_rc "14008 every check starts with a language" 'C|en_US.UTF-8|unset|' "$lang_seen"

assert_rc "bare git stash"            2 "$(run_case "$(j_bash 'git stash')")"
for w in 'rtk' 'rtk proxy' 'rtk run' 'rtk bypass'; do
    assert_rc "13321 $w git stash pop" 2 "$(run_case "$(j_bash "$w git stash pop")")"
done
assert_rc "13321 rtk git stash list" 0 "$(run_case "$(j_bash 'rtk git stash list')")"
assert_rc "git stash push"            2 "$(run_case "$(j_bash 'git stash push -m wip')")"
assert_rc "git stash save"            2 "$(run_case "$(j_bash 'git stash save wip')")"
assert_rc "git stash pop"             2 "$(run_case "$(j_bash 'git stash pop')")"
assert_rc "git stash drop"            2 "$(run_case "$(j_bash 'git stash drop stash@{0}')")"
assert_rc "git stash clear"           2 "$(run_case "$(j_bash 'git stash clear')")"
assert_rc "git stash branch"          2 "$(run_case "$(j_bash 'git stash branch wip stash@{0}')")"
assert_rc "git stash store"           2 "$(run_case "$(j_bash 'git stash store -m x deadbeef')")"
assert_rc "git stash -u"              2 "$(run_case "$(j_bash 'git stash -u')")"
assert_rc "git stash --all"           2 "$(run_case "$(j_bash 'git stash --all')")"
assert_rc "git stash -- path"         2 "$(run_case "$(j_bash 'git stash -- scripts/x.sh')")"
assert_rc "git stash >file"           2 "$(run_case "$(j_bash 'git stash >/tmp/out')")"
assert_rc "git stash 2>&1"            2 "$(run_case "$(j_bash 'git stash 2>&1 | cat')")"
assert_rc "git stash # comment"       2 "$(run_case "$(j_bash 'git stash # save wip')")"
assert_rc "(git stash)"               2 "$(run_case "$(j_bash '(git stash)')")"
assert_rc "git -C <path> stash drop"  2 "$(run_case "$(j_bash 'git -C /c/repo/.claude/worktrees/other stash drop')")"
assert_rc "git --git-dir= stash pop"  2 "$(run_case "$(j_bash 'git --git-dir=/c/repo/.git stash pop')")"
assert_rc "git --git-dir <d> stash"   2 "$(run_case "$(j_bash 'git --git-dir /c/repo/.git stash')")"
assert_rc "git -c k=v stash pop"      2 "$(run_case "$(j_bash 'git -c core.pager=cat stash pop')")"
assert_rc "git -c 'q=a b' stash drop"  2 "$(run_case "$(j_bash "git -c 'foo.bar=a b' stash drop")")"
assert_rc "git -c \"q=a b\" stash drop" 2 "$(run_case "$(j_bash 'git -c "foo.bar=a b" stash drop')")"
assert_rc "git -C 'p with space' pop"  2 "$(run_case "$(j_bash "git -C '/c/re po' stash pop")")"
assert_rc "chained ; git stash drop"  2 "$(run_case "$(j_bash 'git status; git stash drop')")"
assert_rc "git.exe stash pop"         2 "$(run_case "$(j_bash 'git.exe stash pop')")"
assert_rc "/usr/bin/git stash clear"  2 "$(run_case "$(j_bash '/usr/bin/git stash clear')")"
assert_rc "env prefix git stash pop"  2 "$(run_case "$(j_bash 'GIT_PAGER=cat git stash pop')")"
assert_rc "uppercase GIT STASH DROP"  2 "$(run_case "$(j_bash 'GIT STASH DROP')")"
assert_rc "stash list; stash drop"    2 "$(run_case "$(j_bash 'git stash list; git stash drop')")"
assert_rc "continuation before stash" 2 "$(run_case "$(j_bash 'git \
stash drop')")"
assert_rc "continuation before verb"  2 "$(run_case "$(j_bash 'git stash \
pop')")"
assert_rc "continuation before flag"  2 "$(run_case "$(j_bash 'git stash \
-u')")"
assert_rc "continuation in -C value"  2 "$(run_case "$(j_bash 'git -C \
/c/repo stash clear')")"

assert_rc "update-ref -d refs/stash"   2 "$(run_case "$(j_bash 'git update-ref -d refs/stash')")"
assert_rc "update-ref write refs/stash" 2 "$(run_case "$(j_bash 'git update-ref refs/stash deadbeef')")"
assert_rc "symbolic-ref -d refs/stash" 2 "$(run_case "$(j_bash 'git symbolic-ref -d refs/stash')")"
assert_rc "update-ref -d via -C worktree" 2 "$(run_case "$(j_bash 'git -C /c/repo/.claude/worktrees/other update-ref -d refs/stash')")"
assert_rc "update-ref --stdin (refs/stash via piped data)" 2 "$(run_case "$(j_bash "printf 'delete refs/stash\n' | git update-ref --stdin")")"
assert_rc "update-ref --stdin (unrelated target, still refused)" 2 "$(run_case "$(j_bash "printf 'delete refs/heads/foo\n' | git update-ref --stdin")")"
assert_rc 'update-ref -d refs/sta\sh' 2 "$(run_case "$(j_bash 'git update-ref -d refs/sta\sh')")"
assert_rc 'update-ref -d refs/"stash"' 2 "$(run_case "$(j_bash 'git update-ref -d refs/"stash"')")"
assert_rc 'update-ref --st"d"in' 2 "$(run_case "$(j_bash 'printf "delete refs/stash\n" | git update-ref --st"d"in')")"

assert_rc "git stash list"            0 "$(run_case "$(j_bash 'git stash list')")"
assert_rc "git stash show -p"         0 "$(run_case "$(j_bash 'git stash show -p stash@{0}')")"
assert_rc "git stash apply"           0 "$(run_case "$(j_bash 'git stash apply stash@{0}')")"
assert_rc "git stash create"          0 "$(run_case "$(j_bash 'git stash create')")"
assert_rc "git stash --help"          0 "$(run_case "$(j_bash 'git stash --help')")"
assert_rc "git -C <path> stash list"  0 "$(run_case "$(j_bash 'git -C /c/repo stash list')")"
assert_rc "git -c 'q=a b' stash list" 0 "$(run_case "$(j_bash "git -c 'foo.bar=a b' stash list")")"
# shellcheck disable=SC2016  # the literal $(...) is the payload under test
assert_rc "tag \"$(git stash create)\""  0 "$(run_case "$(j_bash 'git tag wip-leg16 "$(git stash create)"')")"
assert_rc "git stash apply <tag>"     0 "$(run_case "$(j_bash 'git stash apply wip-leg16')")"
assert_rc "continuation before list"  0 "$(run_case "$(j_bash 'git stash \
list')")"
assert_rc "git ; stash drop"          0 "$(run_case "$(j_bash 'git status; stash drop')")"
assert_rc "grep for 'git stash'"      0 "$(run_case "$(j_bash 'grep -rn "git stash" scripts/')")"
assert_rc "grep for git stash drop"   0 "$(run_case "$(j_bash 'grep -rn "git stash drop" scripts/hooks/')")"
assert_rc "comment mentions git stash" 0 "$(run_case "$(j_bash 'echo "# never git stash pop here"')")"
assert_rc "cat the guard itself"      0 "$(run_case "$(j_bash 'cat scripts/hooks/block-git-stash.sh')")"
assert_rc "git status"                0 "$(run_case "$(j_bash 'git status -sb')")"
assert_rc "git push"                  0 "$(run_case "$(j_bash 'git push')")"
assert_rc "gitk stash"                0 "$(run_case "$(j_bash 'gitk stash')")"
assert_rc "checkpoint ref update"     0 "$(run_case "$(j_bash 'git update-ref refs/checkpoints/leg16 HEAD')")"
assert_rc "Read tool payload"         0 "$(run_case '{"tool_name":"Read","tool_input":{"command":"git stash drop"}}')"

assert_rc "truncated JSON + stash drop" 2 "$(run_case '{"tool_name":"Bash","tool_input":{"command":"git stash drop"')"

assert_rc "empty stdin"      2 "$(run_case '')"
assert_rc "whitespace-only stdin" 2 "$(run_case '   ')"

assert_rc "array command + stash drop" 2 "$(run_case '{"tool_name":"Bash","tool_input":{"command":["git stash drop"]}}')"
assert_rc "command:false + cmd:ls" 2 "$(run_case '{"tool_name":"Bash","tool_input":{"command":false,"cmd":"ls"}}')"
assert_rc "command:null + cmd:stash drop" 2 "$(run_case '{"tool_name":"Bash","tool_input":{"command":null,"cmd":"git stash drop"}}')"

assert_rc "bash -c 'git stash'"  2 "$(run_case "$(j_bash "bash -c 'git stash'")")"
assert_rc "g'i't stash"          2 "$(run_case "$(j_bash "g'i't stash")")"
assert_rc "command git stash drop" 2 "$(run_case "$(j_bash 'command git stash drop')")"
assert_rc "exec git stash pop"   2 "$(run_case "$(j_bash 'exec git stash pop')")"
assert_rc "nohup git stash"      2 "$(run_case "$(j_bash 'nohup git stash')")"
assert_rc "time git stash clear" 2 "$(run_case "$(j_bash 'time git stash clear')")"
assert_rc "timeout 5 git stash drop" 2 "$(run_case "$(j_bash 'timeout 5 git stash drop')")"
assert_rc "xargs git stash drop" 2 "$(run_case "$(j_bash 'echo x | xargs git stash drop')")"
assert_rc "find -exec git stash drop" 2 "$(run_case "$(j_bash 'find . -maxdepth 0 -exec git stash drop \;')")"
assert_rc "eval 'git stash pop'" 2 "$(run_case "$(j_bash "eval 'git stash pop'")")"
# shellcheck disable=SC2016  # the literal $v is the payload under test
assert_rc "git stash \$v (a verb the model cannot read)" 2 "$(run_case "$(j_bash 'v=drop; git stash $v')")"
assert_rc "5745 echo 'git stash' (data)"              0 "$(run_case "$(j_bash "echo 'git stash'")")"

# shellcheck disable=SC2046 # one word per repeat is the point
printf -v pad_o '(%.0s' $(seq 1 20000)
printf -v pad_a 'a%.0s' $(seq 1 20000)
now_ms() { local n; n=$(date +%s%N 2>/dev/null); case "$n" in ''|*[!0-9]*) echo $((SECONDS * 1000)) ;; *) echo $((n / 1000000)) ;; esac; }
t0=$(now_ms)
run_case "$(j_bash "echo hi$pad_a; git stash drop")" >/dev/null
t1=$(now_ms)
assert_rc 'open-paren run x20000 then git stash drop (linear)' 2 "$(run_case "$(j_bash "echo hi$pad_o; git stash drop")")"
t2=$(now_ms)
if [ $((t2 - t1)) -gt $(( (t1 - t0) * 3 + 500 )) ]; then
    echo "FAIL open-paren run x20000 took $((t2 - t1))ms (control $((t1 - t0))ms, budget 3x + 500ms)"; FAILED=$((FAILED + 1)); fi
assert_rc 'path with (b) then git stash drop'         2 "$(run_case "$(j_bash '/tmp/a(b)/git stash drop')")"
assert_rc 'quoted path with (b) git stash drop' 2 "$(run_case "$(j_bash '"/tmp/a(b)/git" stash drop')")"
assert_rc 'path with ) then git stash drop'           2 "$(run_case "$(j_bash '/tmp/a)/git stash drop')")"
assert_rc 'path with )) then git stash drop'          2 "$(run_case "$(j_bash '/tmp/a))/git stash drop')")"
assert_rc 'path with ){ then git stash drop'          2 "$(run_case "$(j_bash '/tmp/a){/git stash drop')")"
assert_rc 'c: path with (x86) then git stash drop'    2 "$(run_case "$(j_bash 'c:/p(x86)/git stash drop')")"
assert_rc 'sudo path with (b) then git stash drop'    2 "$(run_case "$(j_bash 'sudo /tmp/a(b)/git stash drop')")"
assert_rc 'path with (b) then git stash list allowed' 0 "$(run_case "$(j_bash '/tmp/a(b)/git stash list')")"

assert_rc "jq string '.[] | git stash drop' is data" 0 "$(run_case "$(j_bash "jq '.[] | git stash drop' notes.json")")"
assert_rc "gh --jq string with a pipe and git stash" 0 "$(run_case "$(j_bash "gh run view 5 --json jobs --jq '(.jobs | git stash pop)'")")"
assert_rc "heredoc body naming git stash drop is data" 0 "$(run_case "$(j_bash "cat <<'EOF' > notes.txt
git stash drop
EOF")")"
assert_rc "heredoc body feeding wc is data" 0 "$(run_case "$(j_bash "wc -l <<EOF
git stash pop
EOF")")"
assert_rc "heredoc into bash runs git stash drop" 2 "$(run_case "$(j_bash "bash <<'EOF'
git stash drop
EOF")")"
assert_rc "heredoc into sh -s runs git stash drop" 2 "$(run_case "$(j_bash "sh -s <<EOF
git stash drop
EOF")")"
assert_rc "eval of a command substitution runs git stash drop" 2 "$(run_case "$(j_bash "eval \"\$(cat <<'EOF'
git stash drop
EOF
)\"")")"
assert_rc "bash --rcfile heredoc runs git stash drop" 2 "$(run_case "$(j_bash "bash --rcfile /dev/null <<'EOF'
git stash drop
EOF")")"
assert_rc "zsh --emulate sh heredoc runs git stash drop" 2 "$(run_case "$(j_bash "zsh --emulate sh <<'EOF'
git stash drop
EOF")")"
assert_rc "bash --init-file -c body runs git stash drop" 2 "$(run_case "$(j_bash "bash --init-file /dev/null -c 'true; git stash drop'")")"
assert_rc "rbash --rcfile heredoc runs git stash drop" 2 "$(run_case "$(j_bash "rbash --rcfile /dev/null <<'EOF'
git stash drop
EOF")")"
assert_rc "rbash --init-file -c body runs git stash drop" 2 "$(run_case "$(j_bash "rbash --init-file /dev/null -c 'true; git stash drop'")")"
# shellcheck disable=SC2016  # the literal expansion is the payload under test
assert_rc "git --git-dir=expansion stash drop" 2 "$(run_case "$(j_bash 'git --git-dir="$d" stash drop')")"
# shellcheck disable=SC2016  # the literal expansion is the payload under test
assert_rc "git --work-tree=expansion stash pop" 2 "$(run_case "$(j_bash 'git --work-tree="$W" stash pop')")"
# shellcheck disable=SC2016  # the literal expansion is the payload under test
assert_rc "git -C expansion glued stash clear" 2 "$(run_case "$(j_bash 'git -C"$wt" stash clear')")"
# shellcheck disable=SC2016  # the literal expansion is the payload under test
assert_rc "git -c expansion glued stash drop" 2 "$(run_case "$(j_bash 'git -c"$k" stash drop')")"
# shellcheck disable=SC2016  # the literal expansion is the payload under test
assert_rc "git --git-dir=expansion update-ref -d refs/stash" 2 "$(run_case "$(j_bash 'git --git-dir="$d" update-ref -d refs/stash')")"
# shellcheck disable=SC2016  # the literal expansion is the payload under test
assert_rc "git --git-dir=expansion stash list stays allowed" 0 "$(run_case "$(j_bash 'git --git-dir="$d" stash list')")"
drift=""
for sh_name in $(sed -n 's/^def _shells: \[\(.*\)\];$/\1/p' "$(dirname "$HOOK")/../lib/bash-ast.sh" | tr -d '"' | tr ',' ' '); do
    for guard in block-git-stash.sh block-graphify-egress.sh; do
        grep -q "def interp:.*[(|]${sh_name}[|)]" "$(dirname "$HOOK")/$guard" || drift="$drift $guard:$sh_name"
    done
done
if [ -z "$drift" ]; then echo "PASS every bash-ast _shells name is in both guards' interp list"; else echo "FAIL interp list drifted from bash-ast _shells:$drift"; FAILED=$((FAILED + 1)); fi
assert_rc "python3 heredoc os.system runs git stash drop" 2 "$(run_case "$(j_bash "python3 - <<'EOF'
import os
os.system('git stash drop')
EOF")")"
assert_rc "perl -e system runs git stash drop" 2 "$(run_case "$(j_bash "perl -e 'system(q(git stash drop))'")")"
assert_rc "node -e execSync runs git stash drop" 2 "$(run_case "$(j_bash "node -e 'require(\"child_process\").execSync(\"git stash drop\")'")")"
assert_rc "awk system runs git stash drop" 2 "$(run_case "$(j_bash "awk 'BEGIN { system(\"git stash drop\") }'")")"
assert_rc "bash --rcfile heredoc, no stash in it" 0 "$(run_case "$(j_bash "bash --rcfile /dev/null <<'EOF'
git stash list
EOF")")"
assert_rc "heredoc into bash, no stash in it" 0 "$(run_case "$(j_bash "bash <<'EOF'
git stash list
EOF")")"
assert_rc "cd right of a pipe, then git stash drop" 2 "$(run_case "$(j_bash 'echo x | cd sub && git stash drop')")"
assert_rc "cd behind ||, then git stash drop" 2 "$(run_case "$(j_bash 'cd R || cd V && git stash drop')")"
assert_rc "cd right of a pipe, then git stash list" 0 "$(run_case "$(j_bash 'echo x | cd sub && git stash list')")"
assert_rc "cd behind ||, then git stash list" 0 "$(run_case "$(j_bash 'cd R || cd V && git stash list')")"

assert_rc "backslash-split verb (s\\tash drop)" 2 "$(run_case "$(j_bash 'git s\tash drop')")"
assert_rc "empty single quotes in the verb (sta''sh drop)" 2 "$(run_case "$(j_bash "git sta''sh drop")")"
assert_rc "empty double quotes in the verb (sta\"\"sh pop)" 2 "$(run_case "$(j_bash 'git sta""sh pop')")"
assert_rc "empty single quotes in the program (g''it stash drop)" 2 "$(run_case "$(j_bash "g''it stash drop")")"
assert_rc "line continuation inside the verb (sta\\<newline>sh drop)" 2 "$(run_case "$(j_bash "git sta\\
sh drop")")"
assert_rc "quote-split verb with an allowed subcommand (sta''sh list)" 0 "$(run_case "$(j_bash "git sta''sh list")")"

assert_rc "env NAME='x; git stash drop' prog"        2 "$(run_case "$(j_bash "env NAME='x; git stash drop' prog")")"
assert_rc "env -i NAME='x; git stash drop' prog"     2 "$(run_case "$(j_bash "env -i NAME='x; git stash drop' prog")")"
assert_rc "command env NAME='x; git stash drop' prog" 2 "$(run_case "$(j_bash "command env NAME='x; git stash drop' prog")")"
assert_rc "timeout env NAME='x; git stash drop' prog" 2 "$(run_case "$(j_bash "timeout 5 env NAME='x; git stash drop' prog")")"
assert_rc "env NAME='x; update-ref refs/stash' prog"  2 "$(run_case "$(j_bash "env NAME='x; git update-ref refs/stash HEAD' prog")")"
assert_rc "bash -c env NAME='x; git stash drop' prog" 2 "$(run_case "$(j_bash "bash -c \"env NAME='x; git stash drop' prog\"")")"
assert_rc "env NAME=1 git stash still denies"         2 "$(run_case "$(j_bash 'env NAME=1 git stash')")"
assert_rc "env NAME='git stash' printenv stays allowed" 0 "$(run_case "$(j_bash "env NAME='git stash' printenv NAME")")"
assert_rc "env NAME='x; git stash list' prog stays allowed" 0 "$(run_case "$(j_bash "env NAME='x; git stash list' prog")")"

NOSH=$(mktemp -d "${TMPDIR:-/tmp}/block-git-stash-nosh.XXXXXX") || exit 1
trap 'rm -rf "$NOSH"' EXIT
oifs=$IFS; IFS=:
for d in $PATH; do
    for t in "$d"/*; do
        case "${t##*/}" in shfmt) ;; *) [ -e "$NOSH/${t##*/}" ] || ln -s "$t" "$NOSH/${t##*/}" 2>/dev/null ;; esac
    done
done
IFS=$oifs
# shellcheck disable=SC2069
nosh_case() { printf '%s' "$(j_bash "$1")" | PATH="$NOSH" bash "$HOOK" 2>&1 >/dev/null; echo "rc=$?"; }
out=$(nosh_case 'git stash drop')
case "$out" in *shfmt*"rc=2") echo "PASS no shfmt: the verb is denied and the message names shfmt" ;; *) echo "FAIL no shfmt: the verb is denied and the message names shfmt - $out"; FAILED=$((FAILED + 1)) ;; esac
out=$(nosh_case 'git status')
case "$out" in "rc=0") echo "PASS no shfmt: a command without the verb is not denied" ;; *) echo "FAIL no shfmt: a command without the verb is not denied - $out"; FAILED=$((FAILED + 1)) ;; esac

# shellcheck disable=SC2016 # $1/$5 belong to the stub
mkdir -p "$NOSH/slow-model" && printf '#!/bin/sh\ncase "$1" in --version) exit 0 ;; esac\ncase "$5" in jq) exit 124 ;; esac\nexit 0\n' >"$NOSH/slow-model/timeout" && chmod +x "$NOSH/slow-model/timeout"
# shellcheck disable=SC2069
out=$(printf '%s' "$(j_bash 'git stash list')" | XDG_STATE_HOME="$NOSH/state" PATH="$NOSH/slow-model:$PATH" bash "$HOOK" 2>&1 >/dev/null; echo "rc=$?")
case "$out" in *"timed out"*"rc=2") echo "PASS a timed-out command model denies a command that names the verb" ;; *) echo "FAIL a timed-out command model denies a command that names the verb - $out"; FAILED=$((FAILED + 1)) ;; esac

assert_rc "GIT_STASH_OK bypass"       0 "$(run_case "$(j_bash 'git stash drop')" "GIT_STASH_OK=1")"

echo ""
if [ "$FAILED" -eq 0 ]; then
    echo "All cases passed."
    exit 0
else
    echo "$FAILED case(s) failed."
    exit 1
fi
