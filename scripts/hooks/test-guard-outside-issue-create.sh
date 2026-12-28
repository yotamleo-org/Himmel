#!/usr/bin/env bash
# Promise: an issue create on an outside github.com repo is refused unless a fresh search record chose a new issue and matches the literal title, and a fresh reproduction witness sits next to it.
# shellcheck disable=SC2016
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REAL="$(cd "$HERE/../.." && pwd)"
BASE="${HIMMEL_TEST_TMP:-$HOME/himmel_tmp/guard-outside-issue-create-test}"
mkdir -p "$BASE" || exit 2
tmp="$(mktemp -d "$BASE/t.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
fails=0
REAL_DATE=$(command -v date)
BASH_BIN=$(command -v bash)

check() {
    if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi
}
has() {
    case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$3] not in [$2]"; fails=$((fails + 1)) ;; esac
}
hasnt() {
    case "$2" in *"$3"*) echo "FAIL - $1: [$3] found in [$2]"; fails=$((fails + 1)) ;; *) echo "ok - $1" ;; esac
}

OWN=ownorg
TT='link_issue rejects a browse URL'
MQ='link_issue rejects browse URL'

mkfix() {
    local d=$1
    mkdir -p "$d/scripts/hooks/lib" "$d/scripts/lib"
    cp "$REAL/scripts/hooks/guard-outside-issue-create.sh" "$d/scripts/hooks/"
    cp "$REAL/scripts/hooks/lib/guard-unwrap.sh" "$REAL/scripts/hooks/lib/shell-tokenize.sh" "$REAL/scripts/hooks/lib/hook-jq.sh" "$d/scripts/hooks/lib/"
    cp "$REAL/scripts/lib/nwo.sh" "$REAL/scripts/lib/outside-issue-search.sh" "$REAL/scripts/lib/prim.sh" "$REAL/scripts/lib/git-clean.sh" "$d/scripts/lib/"
    git -C "$d" init -q . 2>/dev/null
    git -C "$d" remote add origin "https://github.com/$OWN/Himmel.git"
}

mkclone() {
    local d=$1
    shift
    mkdir -p "$d"
    git -C "$d" init -q .
    while [ $# -gt 1 ]; do
        git -C "$d" remote add "$1" "$2"
        shift 2
    done
}

mkdir -p "$tmp/bin" "$tmp/datebin" "$tmp/work"
cat >"$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >>"${GH_STUB_LOG:-/dev/null}"
case "$1 $2" in
    "search issues" | "search prs") echo '[]' ;;
    "api --hostname") echo "$GH_STUB_HEAD" ;;
    *) exit 9 ;;
esac
STUB
chmod +x "$tmp/bin/gh"
cat >"$tmp/datebin/date" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = "+%s" ]; then echo \$(( \$($REAL_DATE +%s) + \${DATE_STUB_OFFSET:-0} )); else exec $REAL_DATE "\$@"; fi
STUB
chmod +x "$tmp/datebin/date"
export GH_STUB_HEAD=0123456789abcdef0123456789abcdef01234567
export PATH="$tmp/bin:$PATH" GH_STUB_LOG="$tmp/gh.log" HIMMEL_STATE_DIR="$tmp/state"
unset GH_REPO GH_HOST OUTSIDE_ISSUE_SEARCH_OK OIC_CWD OIC_GH_ENV_SEEN GIT_DIR

FIX="$tmp/fix"
mkfix "$FIX"
GUARD="$FIX/scripts/hooks/guard-outside-issue-create.sh"
HELPER_PATH="$FIX/scripts/hooks/../lib/outside-issue-search.sh"
FIXHELPER="$FIX/scripts/lib/outside-issue-search.sh"
CWD="$tmp/work"

RC=0
ERR=""
g() {
    local payload
    payload=$(jq -cn --arg c "$2" --arg d "$1" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}')
    ERR=$(printf '%s' "$payload" | bash "$GUARD" 2>&1 >/dev/null)
    RC=$?
}

rec() {
    bash "$FIXHELPER" --repo "${3:-pingdotgg/t3code}" --ticket "${4:-TICKET_A}" --query "$1" --action "$2" >/dev/null 2>&1
}

wit() {
    bash "$FIXHELPER" --witness --repo "${1:-pingdotgg/t3code}" --ticket "${2:-TICKET_A}" --sha "$GH_STUB_HEAD" --command 'node repro.js' --failure 'browse URL rejected' >/dev/null 2>&1
}

setstate() {
    rm -rf "$tmp/state"
    case "$1" in
        none) ;;
        link) rec "$MQ" link ;;
        nomatch) rec "zebra giraffe habitat" new ;;
        match) rec "$MQ" new; wit ;;
        nowit) rec "$MQ" new ;;
    esac
}

expect() {
    local name=$1 cmd=$2 rc=$3 needle=${4:-}
    g "$CWD" "$cmd"
    check "$name: exit" "$RC" "$rc"
    [ -z "$needle" ] || has "$name: message" "$ERR" "$needle"
}

M1='no fresh duplicate search for pingdotgg/t3code that chose a new issue and matches this title'
M2='chose link: comment on or link the matching report'
M5='no fresh reproduction witness for pingdotgg/t3code'

C1FORMS=(
    "gh issue create -R pingdotgg/t3code -t '$TT'"
    "gh issue create --repo pingdotgg/t3code --title '$TT'"
    "gh issue create --repo=pingdotgg/t3code --title='$TT'"
    "gh issue create -Rpingdotgg/t3code -t '$TT'"
    "rtk gh issue create -R pingdotgg/t3code -t '$TT'"
    "rtk proxy gh issue create -R pingdotgg/t3code -t '$TT'"
    "/usr/bin/gh issue create -R pingdotgg/t3code -t '$TT'"
    "gh issue -R pingdotgg/t3code create -t '$TT'"
    "gh issue new -R pingdotgg/t3code -t '$TT'"
    "bash -c \"gh issue create -R pingdotgg/t3code -t '$TT'\""
    "env X=1 gh issue create -R pingdotgg/t3code -t '$TT'"
    "gh is''sue create -R pingdotgg/t3code -t '$TT'"
    "gh iss\"ue\" new -R pingdotgg/t3code -t '$TT'"
    "gh issue create -R $OWN/x -R pingdotgg/t3code -t '$TT'"
)
C2FORMS=(
    "gh api -X POST repos/pingdotgg/t3code/issues -f title='$TT'"
    "gh api -XPOST repos/pingdotgg/t3code/issues -f title='$TT'"
    "gh api --method=post repos/pingdotgg/t3code/issues -f title='$TT'"
    "gh api repos/pingdotgg/t3code/issues -f title='$TT'"
    "gh api https://api.github.com/repos/pingdotgg/t3code/issues -f title='$TT'"
    "gh api repos/pingdotgg/t3code/iss\"\"ues -f title='$TT'"
)

for form in "${C1FORMS[@]}" "${C2FORMS[@]}"; do
    setstate none
    expect "I1 no record: $form" "$form" 2 "$M1"
    has "I1 no record: helper path: $form" "$ERR" "$HELPER_PATH"
    setstate link
    expect "I1 link record: $form" "$form" 2 "$M2"
    has "I1 link record: helper path: $form" "$ERR" "$HELPER_PATH"
    setstate nomatch
    expect "I1 non-matching new record: $form" "$form" 2 "$M1"
    setstate nowit
    expect "I6 new record with no witness: $form" "$form" 2 "$M5"
    setstate match
    expect "I3 fresh matching record allows: $form" "$form" 0
done

setstate nowit
g "$CWD" "${C1FORMS[0]}"
has "I6 the refusal prints the witness command" "$ERR" "bash $HELPER_PATH --witness --repo pingdotgg/t3code --ticket TICKET_A --sha <HEAD sha you tested> --command"
rm -rf "$tmp/state"
rec "$MQ" new
rec "$MQ" new pingdotgg/other
wit pingdotgg/other || { echo "FAIL - setup: witness for another repo not written"; exit 1; }
expect "I6 a witness for another repo does not count" "${C1FORMS[0]}" 2 "$M5"
rm -rf "$tmp/state"
rec "$MQ" new
rec "$MQ" link pingdotgg/t3code TICKET_B
wit pingdotgg/t3code TICKET_B || { echo "FAIL - setup: witness under another ticket not written"; exit 1; }
expect "I6 a witness under another ticket does not count" "${C1FORMS[0]}" 2 "$M5"

setstate match
expect "I3 api header flag before the endpoint" "gh api -H 'Accept: application/vnd.github+json' repos/pingdotgg/t3code/issues -f title='$TT'" 0
setstate none
expect "I1 api header flag, no record" "gh api -H 'Accept: application/vnd.github+json' repos/pingdotgg/t3code/issues -f title='$TT'" 2 "$M1"

B1FORMS=(
    "gh -R pingdotgg/t3code issue create -t '$TT'"
    "gh --repo pingdotgg/t3code issue create -t '$TT'"
    "gh --repo=pingdotgg/t3code issue create -t '$TT'"
    "gh -R pingdotgg/t3code issue new -t '$TT'"
    "rtk gh -R pingdotgg/t3code issue create -t '$TT'"
    "rtk proxy gh -R pingdotgg/t3code issue create -t '$TT'"
    "gh -Rpingdotgg/t3code issue create -t '$TT'"
    "gh -X POST api repos/pingdotgg/t3code/issues -f title='$TT'"
    "gh -f title='$TT' api repos/pingdotgg/t3code/issues"
    "gh -H 'Accept: x' -R pingdotgg/t3code issue create -t '$TT'"
)
B2FORMS=(
    "gh api 'repos/pingdotgg/t3code/issues?x=1' -f title='$TT'"
    "gh api 'repos/pingdotgg/t3code/issues#x' -f title='$TT'"
    "gh api 'https://api.github.com/repos/pingdotgg/t3code/issues?a=b' -f title='$TT'"
    "gh api 'repos/pingdotgg/t3code/issues?x=1#y' -f title='$TT'"
    "gh api 'repos/pingdotgg/t3code/issues//' -f title='$TT'"
    "gh api 'repos//pingdotgg/t3code/issues' -f title='$TT'"
)
for form in "${B1FORMS[@]}" "${B2FORMS[@]}"; do
    setstate none
    expect "I1 no record: $form" "$form" 2 "$M1"
    setstate link
    expect "I1 link record: $form" "$form" 2 "$M2"
    setstate match
    expect "I3 fresh matching record allows: $form" "$form" 0
done
setstate none
expect "I4 unresolved id endpoint with a query" "gh api 'repositories/1/issues?x=1' -X POST -f title='$TT'" 2 "repo not literal"
expect "I4 unresolved id endpoint with a fragment" "gh api 'repositories/1/issues#x' -f title='$TT'" 2 "repo not literal"
expect "I4 unresolved dot-segment repo" "gh api 'repos/$OWN/x/../../pingdotgg/t3code/issues' -f title='$TT'" 2 "repo not literal"
expect "I4 unknown option before the subcommand" "gh --bogus x -R pingdotgg/t3code issue create -t '$TT'" 2 "unrecognised option before the gh subcommand"
expect "I4 unknown short option before the subcommand" "gh -Z x issue create -R pingdotgg/t3code -t '$TT'" 2 "unrecognised option before the gh subcommand"
expect "I4 substitution before the subcommand" "gh \$(echo -R pingdotgg/t3code) issue create -t '$TT'" 2 "unrecognised option before the gh subcommand"
expect "I4 repo from a variable before the subcommand" 'gh -R "$REPO" issue create -t x' 2 "repo not literal"
expect "I4 repo flag with no value before the subcommand" "gh -R" 0
for f in --attach --blocked-by --blocking --parent --type; do
    setstate none
    expect "I1 N1 $f consumes a repo-looking value" "gh issue create -R pingdotgg/t3code $f --repo=$OWN/x -t '$TT'" 2 "$M1"
    setstate match
    expect "I3 N1 $f with a matching record allows" "gh issue create -R pingdotgg/t3code $f --repo=$OWN/x -t '$TT'" 0
done

setstate none
OUTSIDE="gh issue create -R pingdotgg/t3code -t '$TT'"
OWNC="gh issue create -R $OWN/x -t t"
for sep in '&&' ';'; do
    expect "I1 compound own $sep outside" "$OWNC $sep $OUTSIDE" 2 "pingdotgg/t3code"
    expect "I1 compound outside $sep own" "$OUTSIDE $sep $OWNC" 2 "pingdotgg/t3code"
done

setstate none
expect "I1 heredoc body before the repo" "gh issue create --body \"\$(cat <<'EOF'
body text
EOF
)\" --repo pingdotgg/t3code --title '$TT'" 2 "$M1"
expect "I1 quoted backtick body" "gh issue create --body \"\`cat f\`\" --repo pingdotgg/t3code --title '$TT'" 2 "$M1"
expect "I1 api header substitution" "gh api -H \"\$(echo x)\" repos/pingdotgg/t3code/issues -f title='$TT'" 2 "$M1"
expect "I1 title with substitutions is not literal" "gh issue create -t \"link_issue rejects \$(echo a)\" --body \"\$(cat f)\" -R pingdotgg/t3code" 2 "title not literal"
expect "I1 two body substitutions and a label" "gh issue create --body \"\$(cat f) \$(cat g)\" --label \"\$(echo x)\" -R pingdotgg/t3code -t '$TT'" 2 "$M1"
expect "I1 nested body substitution" "gh issue create --body \"\$(cat \"\$(echo f)\")\" -R pingdotgg/t3code -t '$TT'" 2 "$M1"

setstate none
expect "I1 empty expansion before the gh word" "\${V:-}gh issue create -R pingdotgg/t3code -t '$TT'" 2 "$M1"
expect "I1 an unset name as its own word before gh" "\$V gh issue create -R pingdotgg/t3code -t '$TT'" 2 "$M1"
expect "I1 empty expansion between gh and issue" "gh \${V:-} issue create -R pingdotgg/t3code -t '$TT'" 2 "$M1"
expect "review: web form outside" "gh issue create -R pingdotgg/t3code --web" 2 "title not literal"
expect "review: url form repo" "gh issue create -R https://github.com/pingdotgg/t3code -t '$TT'" 2 "repo not literal"
expect "review: piped create" "printf x | gh issue create -R pingdotgg/t3code -t '$TT'" 2 "$M1"
expect "review: non-ascii title" "gh issue create -R pingdotgg/t3code -t 'ошибка ссылка'" 2 "title has no keyword"
pad=$(printf 'a%.0s' $(seq 1 9000))
expect "review: over the tokenizer cap" "gh issue create -R pingdotgg/t3code -t x --body $pad" 2 "cannot be read, so it is treated as an issue create"

FIX2="$tmp/fix2"
mkfix "$FIX2"
cat >"$FIX2/scripts/lib/outside-issue-search.sh" <<'STUB'
#!/usr/bin/env bash
echo called >>"$HELPER_STUB_LOG"
exit 0
STUB
export HELPER_STUB_LOG="$tmp/helper.log"
: >"$HELPER_STUB_LOG"
CLONE_OWN="$tmp/clone-own"
mkclone "$CLONE_OWN" origin "https://github.com/$OWN/x.git"

g2() {
    local payload
    payload=$(jq -cn --arg c "$2" --arg d "$1" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}')
    ERR=$(printf '%s' "$payload" | bash "$FIX2/scripts/hooks/guard-outside-issue-create.sh" 2>&1 >/dev/null)
    RC=$?
}
allow2() {
    local name=$1 cmd=$2 cwd=${3:-$CWD}
    : >"$HELPER_STUB_LOG"
    g2 "$cwd" "$cmd"
    check "I2 $name: exit" "$RC" 0
    check "I2 $name: no helper call" "$(wc -l <"$HELPER_STUB_LOG" | tr -d ' ')" 0
}
allow2 "own with GH_REPO echoed, three segments" "echo GH_REPO; gh issue create -R github.com/$OWN/x -t t"
allow2 "own plain" "gh issue create -R $OWN/x -t t"
allow2 "own upper case" "gh issue create -R OWNORG/x -t t"
allow2 "own env prefix" "env X=1 gh issue create -R $OWN/x -t t"
allow2 "own quote-split" "gh is''sue create -R $OWN/x -t t"
allow2 "own cwd clone" "gh issue create -t t" "$CLONE_OWN"
allow2 "own cwd clone in bash -c" "bash -c 'gh issue create -t t'" "$CLONE_OWN"
allow2 "own heredoc body" "gh issue create --body \"\$(cat <<'EOF'
body
EOF
)\" -R $OWN/x -t t"
allow2 "gh issue list" "gh issue list -R pingdotgg/t3code"
allow2 "gh issue comment" "gh issue comment 1 -R pingdotgg/t3code"
allow2 "api GET" "gh api repos/pingdotgg/t3code/issues"
allow2 "api explicit GET with a field" "gh api -X GET repos/pingdotgg/t3code/issues -f state=open"
allow2 "api comments path" "gh api repos/pingdotgg/t3code/issues/1/comments -f body=x"
allow2 "own repo flag before the subcommand" "gh -R $OWN/x issue create -t t"
allow2 "own repo long flag before the subcommand" "gh --repo $OWN/x issue create -t t"
allow2 "own repo equals flag before the subcommand" "gh --repo=$OWN/x issue new -t t"
allow2 "own repo flag before the subcommand through rtk" "rtk gh -R $OWN/x issue create -t t"
allow2 "own api method flag before the subcommand" "gh -X POST api repos/$OWN/x/issues -f title=t"
allow2 "own api field flag before the subcommand" "gh -f title=t api repos/$OWN/x/issues"
allow2 "own api endpoint with a query" "gh api 'repos/$OWN/x/issues?x=1' -f title=t"
allow2 "own api endpoint with a fragment" "gh api 'repos/$OWN/x/issues#x' -f title=t"
allow2 "own api endpoint with a full url and a query" "gh api 'https://api.github.com/repos/$OWN/x/issues?a=b' -f title=t"
allow2 "own api endpoint with a doubled slash" "gh api 'repos/$OWN/x/issues//' -f title=t"
allow2 "outside issue list with a repo flag before the subcommand" "gh -R pingdotgg/t3code issue list"
allow2 "outside issue list with a long repo flag before the subcommand" "gh --repo pingdotgg/t3code issue list"
allow2 "outside api GET with a query" "gh api 'repos/pingdotgg/t3code/issues?per_page=1'"
allow2 "outside api explicit GET with a query and a field" "gh api -X GET 'repos/pingdotgg/t3code/issues?per_page=1' -f state=open"
allow2 "outside api GET before the subcommand" "gh -X GET api repos/pingdotgg/t3code/issues"
allow2 "outside api comments path with a query" "gh api 'repos/pingdotgg/t3code/issues/1/comments?x=1' -f body=x"
allow2 "outside pr create with a repo flag before the subcommand" "gh -R pingdotgg/t3code pr create -t t"
allow2 "help before the subcommand" "gh --help issue"
allow2 "echoed text" 'echo "gh issue create -R a/b"'
allow2 "no issue text" "ls -la"
allow2 "unreadable text with through and issue" 'echo through issue "unterminated'

setstate none
for off in -60 -90000 600; do
    rm -rf "$tmp/state"
    PATH="$tmp/datebin:$PATH" DATE_STUB_OFFSET=$off bash "$FIXHELPER" --repo pingdotgg/t3code --ticket TICKET_A --query "$MQ" --action new >/dev/null 2>&1
    PATH="$tmp/datebin:$PATH" DATE_STUB_OFFSET=$off wit
    case "$off" in
        -60) expect "I3 record 60 s old allows" "$OUTSIDE" 0 ;;
        -90000) expect "I3 record 90000 s old denies" "$OUTSIDE" 2 "$M1" ;;
        600) expect "I3 record dated now+600 denies" "$OUTSIDE" 2 "$M1" ;;
    esac
done
rm -rf "$tmp/state"
rec "$MQ" new pingdotgg/t3code TICKET_A
wit
sleep 1
rec "$MQ" link pingdotgg/t3code TICKET_B
expect "I3 newer link record for another ticket does not hide a new record" "$OUTSIDE" 0

setstate match
expect "I4 repo flag with no value" "gh issue create -t t -R" 2 "repo not literal"
expect "I4 empty repo value" "gh issue create --repo= -t t" 2 "repo not literal"
expect "I4 api hostname" "gh api --hostname ghe.example.com repos/a/b/issues -f title=t" 2 "host is not github.com"
export GH_HOST=ghe.example.com
expect "I3 api --hostname github.com beats an inherited GH_HOST" "gh api --hostname github.com -X POST repos/pingdotgg/t3code/issues -f title='$TT'" 0
expect "I4 api inherited GH_HOST with no --hostname" "gh api -X POST repos/pingdotgg/t3code/issues -f title='$TT'" 2 "host is not github.com"
setstate none
expect "I1 api --hostname github.com with an inherited GH_HOST still needs a record" "gh api --hostname github.com -X POST repos/pingdotgg/t3code/issues -f title='$TT'" 2 "$M1"
setstate match
unset GH_HOST
expect "I3 api typed title is the one gh sends over a later raw title" "gh api -X POST repos/pingdotgg/t3code/issues -F title='$TT' -f title='zebra giraffe habitat'" 0
expect "I1 api raw title a typed title overrides is not the one searched" "gh api -X POST repos/pingdotgg/t3code/issues -f title='$TT' -F title='zebra giraffe habitat'" 2 "$M1"
expect "I4 api by repository id" "gh api -X POST repositories/1/issues -f title=t" 2 "repo not literal"
expect "I4 repo from a variable" 'gh issue create -R "$REPO" -t x' 2 "repo not literal"
expect "I4 title from a variable" 'gh issue create -R a/b -t "$T"' 2 "title not literal"
expect "I4 GH_REPO prefix" "GH_REPO=a/b gh issue create -t x" 2 "GH_REPO or GH_HOST in the command"
expect "I4 exported GH_REPO" "export GH_REPO=pingdotgg/t3code && gh issue create -t '$TT'" 2 "GH_REPO or GH_HOST in the command"
expect "I4 GH_HOST prefix" "GH_HOST=h gh issue create -R a/b -t '$TT'" 2 "GH_REPO or GH_HOST in the command"
expect "I4 GH_REPO echoed beside a two-segment own create" "echo GH_REPO; gh issue create -R $OWN/x -t t" 2 "GH_REPO or GH_HOST in the command"
expect "I4 api title from a file" "gh api repos/pingdotgg/t3code/issues -F title=@t.txt" 2 "title not literal"
expect "I4 api title from a file, long flag" "gh api repos/pingdotgg/t3code/issues --field title=@t.txt" 2 "title not literal"
expect "I4 api --input" "gh api -X POST repos/pingdotgg/t3code/issues --input t.json" 2 "title not literal"
expect "I4 other host" "gh issue create -R ghe.example.com/a/b -t t" 2 "host is not github.com"
for st in match none; do
    setstate $st
    expect "I4 stop-word title ($st)" "gh issue create -R pingdotgg/t3code -t 'the and for'" 2 "title has no keyword"
done
setstate match
CLONE_UP="$tmp/clone-up"
mkclone "$CLONE_UP" origin https://github.com/a/x.git upstream https://github.com/b/x.git
CLONE_TWO="$tmp/clone-two"
mkclone "$CLONE_TWO" origin https://github.com/a/x.git other https://github.com/a/y.git
g "$CLONE_UP" "gh issue create -t t"
check "I4 fork-shaped clone: exit" "$RC" 2
has "I4 fork-shaped clone: names --repo" "$ERR" "no --repo in a multi-remote or moved checkout"
g "$CLONE_TWO" "gh issue create -t t"
check "I4 two remotes on one owner: exit" "$RC" 2
has "I4 two remotes on one owner: reason" "$ERR" "no --repo in a multi-remote or moved checkout"
g "$CLONE_OWN" "cd ../other && gh issue create -t t"
check "I4 moved cwd: exit" "$RC" 2
has "I4 moved cwd: reason" "$ERR" "no --repo in a multi-remote or moved checkout"
CLONE_OUT="$tmp/clone-out"
mkclone "$CLONE_OUT" origin https://github.com/pingdotgg/t3code.git
setstate none
g "$CLONE_OUT" "gh issue create -t '$TT'"
check "I4 outside-origin cwd with no flag and no record: exit" "$RC" 2
has "I4 outside-origin cwd: M1" "$ERR" "$M1"
setstate match
g "$CLONE_OUT" "gh issue create -t '$TT'"
check "I4 outside-origin cwd with a matching record allows" "$RC" 0

FIX3="$tmp/fix3"
mkfix "$FIX3"
printf '#!/usr/bin/env bash\nexit 7\n' >"$FIX3/scripts/lib/outside-issue-search.sh"
payload=$(jq -cn --arg c "$OUTSIDE" --arg d "$CWD" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}')
ERR=$(printf '%s' "$payload" | bash "$FIX3/scripts/hooks/guard-outside-issue-create.sh" 2>&1 >/dev/null)
check "I4 helper exits 7: exit" "$?" 2
has "I4 helper exits 7: reason" "$ERR" "helper failed (exit 7)"
rm -f "$FIX3/scripts/lib/outside-issue-search.sh"
ERR=$(printf '%s' "$payload" | bash "$FIX3/scripts/hooks/guard-outside-issue-create.sh" 2>&1 >/dev/null)
check "I4 no helper file: exit" "$?" 2
has "I4 no helper file: reason" "$ERR" "helper failed"

setstate match
expect "I4 title from a file substitution" "gh issue create --title \"\$(cat t.txt)\" -R pingdotgg/t3code" 2 "title not literal"
expect "I4 title with a substitution part" "gh issue create -t \"link_issue rejects \$(date)\" -R pingdotgg/t3code" 2 "title not literal"
expect "I4 repo from a substitution" "gh issue create -R \"\$(echo a/b)\" -t t" 2 "repo not literal"
expect "I4 unquoted substitution glued to a title" "gh issue create -t x\$(date) -R pingdotgg/t3code" 2 "unquoted substitution"
expect "I4 unquoted substitution as a title" "gh issue create -t \$(b) -R pingdotgg/t3code" 2 "unquoted substitution"
expect "I4 unquoted substitution as flags" "gh issue create \$(echo -R pingdotgg/t3code) -t t" 2 "unquoted substitution"
expect "I4 unquoted backtick" "gh issue create \`echo -R pingdotgg/t3code\` -t t" 2 "unquoted substitution"

printf 'not json' | bash "$GUARD" >/dev/null 2>"$tmp/err"
check "I5 malformed payload: exit" "$?" 0
has "I5 malformed payload: warns" "$(cat "$tmp/err")" "unreadable payload"
mkdir -p "$tmp/nojq"
ln -sf "$BASH_BIN" "$tmp/nojq/bash"
payload=$(jq -cn --arg c "$OUTSIDE" --arg d "$CWD" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}')
printf '%s' "$payload" | env PATH="$tmp/nojq" "$tmp/nojq/bash" "$GUARD" >/dev/null 2>"$tmp/err"
check "I5 no jq: exit" "$?" 0
has "I5 no jq: warns" "$(cat "$tmp/err")" "jq missing"
setstate none
payload=$(jq -cn --arg c "$OUTSIDE" --arg d "$CWD" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}')
printf '%s' "$payload" | OUTSIDE_ISSUE_SEARCH_OK=1 bash "$GUARD" >/dev/null 2>&1
check "I5 bypass on an M1 row" "$?" 0
FIX4="$tmp/fix4"
mkfix "$FIX4"
printf 'exit 2\n' >"$FIX4/scripts/hooks/lib/guard-unwrap.sh"
printf '%s' "$payload" | bash "$FIX4/scripts/hooks/guard-outside-issue-create.sh" >/dev/null 2>&1
check "I5 broken guard-unwrap denies" "$?" 2
printf '%s' "$payload" | OUTSIDE_ISSUE_SEARCH_OK=1 bash "$FIX4/scripts/hooks/guard-outside-issue-create.sh" >/dev/null 2>&1
check "I5 bypass escapes a broken guard-unwrap" "$?" 0
OUTREPO="$tmp/outrepo"
mkclone "$OUTREPO" origin https://github.com/pingdotgg/t3code.git
payload=$(jq -cn --arg c "gh issue create -R $OWN/x -t t" --arg d "$CWD" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}')
printf '%s' "$payload" | GIT_DIR="$OUTREPO/.git" bash "$GUARD" >/dev/null 2>&1
check "I5 GIT_DIR on an outside checkout keeps the own owner" "$?" 0

FIX5="$tmp/fix5"
mkfix "$FIX5"
{
    sed -n 1p "$GUARD"
    echo 'echo entry >>"$ENTRY_LOG"'
    sed -n '2,$p' "$GUARD"
} >"$FIX5/scripts/hooks/guard.new"
mv "$FIX5/scripts/hooks/guard.new" "$FIX5/scripts/hooks/guard-outside-issue-create.sh"
cp "$FIX2/scripts/lib/outside-issue-search.sh" "$FIX5/scripts/lib/outside-issue-search.sh"
export ENTRY_LOG="$tmp/entry.log"
: >"$ENTRY_LOG" && : >"$HELPER_STUB_LOG" && : >"$GH_STUB_LOG"
payload=$(jq -cn --arg c "git status" --arg d "$CWD" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}')
printf '%s' "$payload" | bash "$FIX5/scripts/hooks/guard-outside-issue-create.sh" >/dev/null 2>&1
check "I5 git status: exit" "$?" 0
check "I5 git status: one guard entry" "$(wc -l <"$ENTRY_LOG" | tr -d ' ')" 1
check "I5 git status: no helper call" "$(wc -l <"$HELPER_STUB_LOG" | tr -d ' ')" 0
check "I5 git status: no gh call" "$(wc -l <"$GH_STUB_LOG" | tr -d ' ')" 0

if [ -f "$REAL/.claude/settings.json" ] && [ -f "$REAL/.codex/hooks.json" ]; then
    payload=$(jq -cn --arg c "$OUTSIDE" --arg d "$CWD" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d}')
    line=$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command | select(contains("guard-outside-issue-create.sh"))' "$REAL/.claude/settings.json")
    check "I5 settings.json names the guard in one Bash chain" "$(printf '%s\n' "$line" | grep -c .)" 1
    branch1=${line%%; else *}
    branch2=${line#*; else }
    n=0
    for branch in "$branch1" "$branch2"; do
        n=$((n + 1))
        members=()
        while IFS= read -r m; do
            members[${#members[@]}]="$REAL/${m#\$CLAUDE_PROJECT_DIR/}"
        done < <(printf '%s\n' "$branch" | grep -o '\$CLAUDE_PROJECT_DIR/scripts/hooks/[A-Za-z0-9._-]*\.sh')
        check "I5 branch $n lists the guard" "$(printf '%s\n' "${members[@]}" | grep -c 'guard-outside-issue-create.sh')" 1
        setstate none
        ERR=$(printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$REAL" node "$REAL/scripts/hooks/run-hook-with-bash.js" --chain --entry-timeout-s=180 "${members[@]}" 2>&1 >/dev/null)
        check "I5 Claude chain branch $n denies with no record: exit" "$?" 2
        has "I5 Claude chain branch $n denies with no record: M1" "$ERR" "no fresh duplicate search for pingdotgg/t3code"
        setstate match
        printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$REAL" node "$REAL/scripts/hooks/run-hook-with-bash.js" --chain --entry-timeout-s=180 "${members[@]}" >/dev/null 2>&1
        check "I5 Claude chain branch $n allows with a matching record" "$?" 0
    done
    codex_cmd=$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command | select(contains("guard-outside-issue-create.sh"))' "$REAL/.codex/hooks.json")
    check "I5 hooks.json names the guard in one Bash chain" "$(printf '%s\n' "$codex_cmd" | grep -c .)" 1
    codex_list=${codex_cmd##*--sandbox }
    setstate none
    out=$(printf '%s' "$payload" | bash "$REAL/.codex/run-hook.sh" --sandbox "$codex_list" 2>/dev/null)
    has "I5 Codex chain denies with no record" "$out" '"permissionDecision":"deny"'
    has "I5 Codex chain denies with no record: M1" "$out" "no fresh duplicate search for pingdotgg/t3code"
    setstate match
    out=$(printf '%s' "$payload" | bash "$REAL/.codex/run-hook.sh" --sandbox "$codex_list" 2>/dev/null)
    check "I5 Codex chain allows with a matching record: adapter exit" "$?" 0
    hasnt "I5 Codex chain allows with a matching record" "$out" '"permissionDecision":"deny"'

    PROJ="$tmp/proj"
    mkdir -p "$PROJ/.codex" "$PROJ/scripts/hooks"
    cp "$REAL/.codex/run-hook.sh" "$REAL/.codex/codex-hook-adapter.sh" "$PROJ/.codex/"
    printf '#!/usr/bin/env bash\necho entry >>"$ENTRY_LOG"\nexit 3\n' >"$PROJ/scripts/hooks/guard-outside-issue-create.sh"
    chmod +x "$PROJ/scripts/hooks/guard-outside-issue-create.sh"
    : >"$ENTRY_LOG"
    printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$PROJ" node "$REAL/scripts/hooks/run-hook-with-bash.js" --chain --entry-timeout-s=180 "$PROJ/scripts/hooks/guard-outside-issue-create.sh" >/dev/null 2>&1
    check "I5 a crashing guard denies through the Claude chain: exit" "$?" 2
    check "I5 a crashing guard denies through the Claude chain: one entry" "$(wc -l <"$ENTRY_LOG" | tr -d ' ')" 1
    : >"$ENTRY_LOG"
    out=$(printf '%s' "$payload" | bash "$PROJ/.codex/run-hook.sh" --sandbox guard-outside-issue-create.sh 2>/dev/null)
    check "I5 a crashing guard denies through the Codex adapter: exit" "$?" 0
    has "I5 a crashing guard denies through the Codex adapter: deny" "$out" '"permissionDecision":"deny"'
    has "I5 a crashing guard denies through the Codex adapter: named" "$out" 'no verdict from guard-outside-issue-create.sh (exit 3)'
    check "I5 a crashing guard denies through the Codex adapter: one entry" "$(wc -l <"$ENTRY_LOG" | tr -d ' ')" 1
fi

[ "$fails" -eq 0 ] || { echo "$fails failure(s)"; exit 1; }
echo "all passed"
