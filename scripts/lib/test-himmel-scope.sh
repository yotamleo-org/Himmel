#!/usr/bin/env bash
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd -P)
REPO=$(cd "$HERE/../.." && pwd -P)
LIB=$HERE/himmel-scope.sh
# shellcheck source=/dev/null
. "$HERE/timeout-bin.sh"
SHELLS=${SCOPE_SH:-"sh dash"}

PASS=0
FAILN=0
ok() { PASS=$((PASS + 1)); }
bad() { FAILN=$((FAILN + 1)); echo "FAIL $1: $2"; }
expect() {
    if [ "$2" = "$3" ]; then ok; else bad "$1" "want [$2] got [$3]"; fi
}

if [ ! -f "$LIB" ]; then
    echo "FAIL setup: $LIB is missing"
    exit 1
fi

# shellcheck source=/dev/null
. "$REPO/scripts/lib/fixture-tempdir.sh"
T=$(fixture_mktemp_dir) || exit 2
trap 'rm -rf "$T"' EXIT
export HIMMEL_PROVENANCE_DIR="$T/provenance"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY \
    GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
export HOME="$T/home"
mkdir -p "$HOME"

git_() {
    local d=$1
    shift
    git -C "$d" -c user.email=t@example.invalid -c user.name=t -c commit.gpgsign=false -c protocol.file.allow=always "$@"
}
mkrepo() {
    mkdir -p "$1"
    git_ "$1" init -q
    git_ "$1" commit -q --allow-empty -m init
}

HOOKED='{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"node scripts/hooks/run-hook-with-bash.js x.sh"}]}]}}'
DENYONLY='{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"echo hi"}]}]},"permissions":{"deny":["Bash(node scripts/hooks/run-hook-with-bash.js:*)"]}}'

PRIMARY=$T/primary
mkrepo "$PRIMARY"
mkdir -p "$PRIMARY/.claude" "$PRIMARY/sub/deep"
printf '%s\n' "$HOOKED" > "$PRIMARY/.claude/settings.json"
git_ "$PRIMARY" worktree add -q -b wt-in "$PRIMARY/wt-in"
git_ "$PRIMARY" worktree add -q -b wt-out "$T/wt-out"

FOREIGN=$T/foreign
mkrepo "$FOREIGN"
mkdir -p "$FOREIGN/sub"
UPSTREAM=$T/upstream
mkrepo "$UPSTREAM"
HOST=$T/host
mkrepo "$HOST"
git_ "$HOST" submodule add -q "$UPSTREAM" subm >/dev/null 2>&1
BARE=$T/bare.git
git init -q --bare "$BARE"
PLAIN=$T/plain
mkdir -p "$PLAIN/sub"
RUNHOOK=$T/runhook
mkrepo "$RUNHOOK"
mkdir -p "$RUNHOOK/.claude"
printf '%s\n' "$HOOKED" > "$RUNHOOK/.claude/settings.json"
DENY=$T/deny
mkrepo "$DENY"
mkdir -p "$DENY/.claude"
printf '%s\n' "$DENYONLY" > "$DENY/.claude/settings.json"
MINI=$T/mini
mkrepo "$MINI"
mkdir -p "$MINI/.claude"
printf '%s' "$HOOKED" | tr -d '\n' > "$MINI/.claude/settings.json"
SHOWN=$T/display
mkrepo "$SHOWN"
mkdir -p "$SHOWN/.claude"
printf '%s\n' '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"echo hi","statusMessage":"run-hook-with-bash.js"}]}]}}' > "$SHOWN/.claude/settings.json"
BADGIT=$T/badgit
mkdir -p "$BADGIT/.git"
FIFO=$T/fifo
mkrepo "$FIFO"
mkdir -p "$FIFO/.claude"
mkfifo "$FIFO/.claude/settings.json"

ADOPTED=$T/adopted
mkrepo "$ADOPTED"
(
    # shellcheck source=/dev/null
    . "$REPO/scripts/lib/wire-pretooluse-hooks.sh"
    set +eu +o pipefail
    # shellcheck disable=SC2016
    wire_pretooluse_hooks "$ADOPTED/.claude/settings.json" '$CLAUDE_PROJECT_DIR' >/dev/null
) || { echo "FAIL setup: wire_pretooluse_hooks"; exit 1; }
TRIO=$T/trio
mkrepo "$TRIO"
(
    # shellcheck source=/dev/null
    . "$REPO/scripts/lib/wire-pretooluse-hooks.sh"
    set +eu +o pipefail
    wire_anchor_trio "$TRIO/.claude/settings.local.json" "$PRIMARY" /usr/bin/node /bin/bash >/dev/null
) || { echo "FAIL setup: wire_anchor_trio"; exit 1; }

HOMEDIR=$T/home
mkdir -p "$HOMEDIR/Documents/luna/handovers/x" "$HOMEDIR/Documents/luna/notes"
HANDOVERS=$T/hand/handovers
mkdir -p "$HANDOVERS/sub"
OTHER=$T/other-primary
mkdir -p "$OTHER"

NOJQ=$T/nojq-bin
mkdir -p "$NOJQ"
for tool in git grep; do ln -s "$(command -v "$tool")" "$NOJQ/$tool"; done
NOGIT=$T/nogit-bin
mkdir -p "$NOGIT"
for tool in jq grep; do ln -s "$(command -v "$tool")" "$NOGIT/$tool"; done

scope_of() {
    local shell=$1 dir=$2
    shift 2
    env HOME="$HOMEDIR" "$@" "$(command -v "$shell")" "$LIB" scope "$dir" 2>/dev/null
}

check_table() {
    local shell=$1 label want got
    row() {
        label=$1
        want=$2
        shift 2
        got=$(scope_of "$shell" "$@")
        expect "L1[$shell] $label" "$want" "$got"
    }
    local P="HIMMEL_REPO=$PRIMARY"
    row "primary root" himmel "$PRIMARY" "$P"
    row "primary subdir" himmel "$PRIMARY/sub/deep" "$P"
    row "worktree inside the primary" himmel "$PRIMARY/wt-in" "$P"
    row "worktree outside the primary" himmel "$T/wt-out" "$P"
    row "shared common dir (primary is a linked worktree)" himmel "$PRIMARY" "HIMMEL_REPO=$T/wt-out"
    row "luna" himmel "$HOMEDIR/Documents/luna/notes" "$P"
    row "luna handovers" himmel "$HOMEDIR/Documents/luna/handovers/x" "$P"
    row "HANDOVER_DIR itself" himmel "$HANDOVERS/sub" "$P" "HANDOVER_DIR=$HANDOVERS"
    mkdir -p "$T/hand/work"
    row "HANDOVER_DIR parent" himmel "$T/hand/work" "$P" "HANDOVER_DIR=$HANDOVERS"
    row "foreign repo" out "$FOREIGN/sub" "$P"
    row "submodule of a foreign repo" out "$HOST/subm" "$P"
    row "run-hook marker repo" adopted "$RUNHOOK" "$P"
    row "adopt chain marker in settings.json" adopted "$ADOPTED" "$P"
    row "adopt trio marker in settings.local.json" adopted "$TRIO" "$P"
    row "marker only in a deny rule (jq)" out "$DENY" "$P"
    row "minified one-line settings with a hook marker (jq)" adopted "$MINI" "$P"
    row "plain dir" out "$PLAIN/sub" "$P"
    row "marker only in hook display text (jq)" out "$SHOWN" "$P"
    row "jq off PATH, marker only in hook display text" out "$SHOWN" "$P" "PATH=$NOJQ"
    row "jq off PATH, adopt chain marker" adopted "$ADOPTED" "$P" "PATH=$NOJQ"
    row "jq off PATH, adopt trio marker" adopted "$TRIO" "$P" "PATH=$NOJQ"
    row "HIMMEL_REPO not a checkout, foreign repo" unknown "$FOREIGN" "HIMMEL_REPO=$OTHER"
    row "HIMMEL_REPO not a checkout, plain dir" unknown "$PLAIN/sub" "HIMMEL_REPO=$OTHER"
    row "invalid .git directory" unknown "$BADGIT" "$P"
    row "bare repo" unknown "$BARE" "$P"
    row "dir inside .git" unknown "$FOREIGN/.git/hooks" "$P"
    row "HIMMEL_REPO unset, marker" adopted "$RUNHOOK" "HIMMEL_REPO="
    row "HIMMEL_REPO unset, no marker" unknown "$FOREIGN" "HIMMEL_REPO="
    row "HIMMEL_REPO unset, plain dir" unknown "$PLAIN/sub" "HIMMEL_REPO="
    row "HIMMEL_REPO not a dir, plain dir" unknown "$PLAIN/sub" "HIMMEL_REPO=$T/absent"
    row "HIMMEL_REPO not a dir" unknown "$FOREIGN" "HIMMEL_REPO=$T/absent"
    row "HIMMEL_REPO relative" unknown "$FOREIGN" "HIMMEL_REPO=rel/dir"
    row "relative path" unknown "rel/dir" "$P"
    row "control character in the path" unknown "$(printf '%s/x\001y' "$T")" "$P"
    row "missing dir" unknown "$T/does-not-exist" "$P"
    row "git off PATH, ordinary foreign repo" out "$FOREIGN" "$P" "PATH=$NOGIT"
    row "git off PATH, submodule" unknown "$HOST/subm" "$P" "PATH=$NOGIT"
    row "jq off PATH, marker only in a deny rule" out "$DENY" "$P" "PATH=$NOJQ"
    row "jq off PATH, minified with a hook marker" adopted "$MINI" "$P" "PATH=$NOJQ"
    row "jq off PATH, plain foreign repo" out "$FOREIGN" "$P" "PATH=$NOJQ"
    local start end
    start=$(date +%s)
    local bound=()
    [ -n "$_TIMEOUT_BIN" ] && bound=("$_TIMEOUT_BIN" 5)
    got=$(env HOME="$HOMEDIR" "$P" ${bound[@]+"${bound[@]}"} "$(command -v "$shell")" "$LIB" scope "$FIFO" 2>/dev/null)
    end=$(date +%s)
    expect "L1[$shell] settings is a FIFO" out "$got"
    if [ $((end - start)) -gt 2 ]; then bad "L1[$shell] FIFO" "took $((end - start))s"; else ok; fi
}

skip_rc() {
    local shell=$1 project=$2 pwd_dir=$3 flag=$4
    shift 4
    local arg=()
    [ -n "$flag" ] && arg=("$flag")
    local envs=("$@")
    (cd "$pwd_dir" && env -u HIMMEL_CONSOLE -u CLAUDE_PROJECT_DIR HOME="$HOMEDIR" HIMMEL_REPO="$PRIMARY" ${project:+CLAUDE_PROJECT_DIR="$project"} ${envs[@]+"${envs[@]}"} "$shell" "$LIB" skip ${arg[@]+"${arg[@]}"} >/dev/null 2>&1)
    echo $?
}

check_verbs() {
    local shell=$1
    expect "L2[$shell] skip foreign/foreign" 0 "$(skip_rc "$shell" "$FOREIGN" "$FOREIGN" '')"
    expect "L2[$shell] skip foreign project, himmel cwd" 1 "$(skip_rc "$shell" "$FOREIGN" "$PRIMARY" '')"
    expect "L2[$shell] skip himmel/himmel" 1 "$(skip_rc "$shell" "$PRIMARY" "$PRIMARY" '')"
    expect "L2[$shell] skip himmel project, foreign cwd" 1 "$(skip_rc "$shell" "$PRIMARY" "$FOREIGN" '')"
    expect "L2[$shell] skip no CLAUDE_PROJECT_DIR" 1 "$(skip_rc "$shell" '' "$FOREIGN" '')"
    expect "L2[$shell] skip adopted project" 1 "$(skip_rc "$shell" "$RUNHOOK" "$RUNHOOK" '')"
    expect "L2[$shell] skip flag set" 1 "$(skip_rc "$shell" "$FOREIGN" "$FOREIGN" HIMMEL_CONSOLE=1 HIMMEL_CONSOLE=1)"
    expect "L2[$shell] skip flag unset" 0 "$(skip_rc "$shell" "$FOREIGN" "$FOREIGN" HIMMEL_CONSOLE=1)"
    expect "L2[$shell] skip flag other value" 0 "$(skip_rc "$shell" "$FOREIGN" "$FOREIGN" HIMMEL_CONSOLE=1 HIMMEL_CONSOLE=0)"
    expect "L2[$shell] skip bad flag shape" 1 "$(skip_rc "$shell" "$FOREIGN" "$FOREIGN" 'bad flag')"
    expect "L2[$shell] skip unknown scope" 1 "$(cd "$FOREIGN" && env HOME="$HOMEDIR" HIMMEL_REPO= CLAUDE_PROJECT_DIR="$FOREIGN" "$shell" "$LIB" skip >/dev/null 2>&1; echo $?)"
    expect "L2[$shell] skip unknown scope, plain dir" 1 "$(cd "$PLAIN" && env HOME="$HOMEDIR" HIMMEL_REPO= CLAUDE_PROJECT_DIR="$PLAIN" "$shell" "$LIB" skip >/dev/null 2>&1; echo $?)"
    expect "L2[$shell] skip relative project dir" 1 "$(cd "$FOREIGN" && env HOME="$HOMEDIR" HIMMEL_REPO="$PRIMARY" CLAUDE_PROJECT_DIR=rel "$shell" "$LIB" skip >/dev/null 2>&1; echo $?)"
    expect "L2[$shell] primary-hooked hooked" 0 "$(env HOME="$HOMEDIR" "$shell" "$LIB" primary-hooked "$PRIMARY" >/dev/null 2>&1; echo $?)"
    expect "L2[$shell] primary-hooked env default" 0 "$(env HOME="$HOMEDIR" HIMMEL_REPO="$PRIMARY" "$shell" "$LIB" primary-hooked >/dev/null 2>&1; echo $?)"
    expect "L2[$shell] primary-hooked no settings" 1 "$(env HOME="$HOMEDIR" "$shell" "$LIB" primary-hooked "$FOREIGN" >/dev/null 2>&1; echo $?)"
    expect "L2[$shell] primary-hooked deny-only settings" 1 "$(env HOME="$HOMEDIR" "$shell" "$LIB" primary-hooked "$DENY" >/dev/null 2>&1; echo $?)"
    if [ -n "$_TIMEOUT_BIN" ]; then
      expect "L2[$shell] primary-hooked FIFO settings" 1 "$("$_TIMEOUT_BIN" 5 env HOME="$HOMEDIR" "$shell" "$LIB" primary-hooked "$FIFO" >/dev/null 2>&1; echo $?)"
    else
      echo "SKIP L2[$shell] primary-hooked FIFO settings: no timeout binary"
    fi
    expect "L2[$shell] primary-hooked display text only" 1 "$(env HOME="$HOMEDIR" "$shell" "$LIB" primary-hooked "$SHOWN" >/dev/null 2>&1; echo $?)"
    expect "L2[$shell] primary-hooked relative" 1 "$(env HOME="$HOMEDIR" "$shell" "$LIB" primary-hooked rel >/dev/null 2>&1; echo $?)"
    expect "L2[$shell] primary-hooked unset" 1 "$(env HOME="$HOMEDIR" HIMMEL_REPO= "$shell" "$LIB" primary-hooked >/dev/null 2>&1; echo $?)"
    expect "L2[$shell] guard-skip has no kinds yet" 1 "$(env HOME="$HOMEDIR" "$shell" "$LIB" guard-skip project x.sh >/dev/null 2>&1; echo $?)"
    expect "L2[$shell] unknown verb is non-zero" 2 "$(env HOME="$HOMEDIR" "$shell" "$LIB" nope >/dev/null 2>&1; echo $?)"
}

check_source() {
    local shell=$1 out
    # shellcheck disable=SC2016
    out=$(env HOME="$HOMEDIR" "$shell" -c 'lib=$1; set -- skip x; . "$lib"; type himmel_scope >/dev/null 2>&1 && type himmel_scope_skip >/dev/null 2>&1 && echo defined' probe.sh "$LIB" 2>&1)
    expect "L4[$shell] sourcing prints nothing but the probe" defined "$out"
    # shellcheck disable=SC2016
    out=$(env HOME="$HOMEDIR" "$shell" -c 'lib=$1; set -- scope /; . "$lib"; echo after' probe.sh "$LIB" 2>&1)
    expect "L4[$shell] sourcing does not exit" after "$out"
}

for s in $SHELLS; do
    if ! command -v "$s" >/dev/null 2>&1; then
        echo "skip $s: not installed"
        continue
    fi
    check_table "$s"
    check_verbs "$s"
    check_source "$s"
done

if command -v dash >/dev/null 2>&1; then
    if dash -n "$LIB"; then ok; else bad "dash -n" "syntax"; fi
fi

echo "himmel-scope: $PASS passed, $FAILN failed"
[ "$FAILN" -eq 0 ]
