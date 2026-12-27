#!/usr/bin/env bash
# Promise: HIMMEL_CHECK_PROJECT changes an answer only for a file that lies in a copy under the account's own home.
# Usage: bash scripts/lib/test-check-project.sh
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY

ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
. "$ROOT/scripts/lib/himmel-tmp.sh" || exit 1
W=$(himmel_tmp_mkdir check-project) || exit 1
W=$(cd "$W" && pwd -P)
MADE=()
cleanup() {
    local d
    for d in ${MADE[@]+"${MADE[@]}"}; do rm -rf "$d"; done
    rm -rf "$W"
}
trap cleanup EXIT
unset HIMMEL_REPO HIMMEL_CHECK_PROJECT HANDOVER_DIR CLAUDE_CONFIG_DIR
export HIMMEL_SECRETS_KEYRING=off GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$W"

FAILED=0
eq() {
    if [ "$2" = "$3" ]; then
        echo "PASS $1"
    else
        echo "FAIL $1: expected '$2', got '$3'"
        FAILED=$((FAILED + 1))
    fi
}
g() { git -c user.name=x -c user.email=x@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
newkey() { od -An -N32 -tx1 /dev/urandom | tr -d ' \n'; }

place() {
    local f
    mkdir -p "$1/scripts/lib" "$1/scripts/hooks/lib" || exit 1
    for f in scripts/lib/check-project.sh scripts/lib/chokepoint-seam-guard.sh scripts/lib/load-dotenv.sh \
        scripts/lib/pr-head-reviewed.sh scripts/hooks/lib/hook-jq.sh; do
        [ ! -f "$ROOT/$f" ] || cp "$ROOT/$f" "$1/$f" || exit 1
    done
}

mkdir -p "$W/h" "$W/nogit" "$W/other" "$W/nocache"
P=$W/project
place "$P"
printf '%s\n' '{"scripts/probe.sh":{"seam_env_vars":["CP_PROBE_SEAM"]}}' > "$P/scripts/chokepoints.json"
printf '.env\n' > "$P/.gitignore"
g init -q -b main "$P" && g -C "$P" add -A && g -C "$P" commit -qm first && g -C "$P" worktree add -q -b topic "$W/tree" || exit 1
printf 'HANDOVER_DIR=%s\n' "$W/from-project-env" > "$P/.env"

PROC=$W/proc
mkproc() {
    mkdir -p "$PROC/$1"
    printf '%s (%s) S %s 1 1 0\n' "$1" "$3" "$2" > "$PROC/$1/stat"
    printf '%s\0' "$3" > "$PROC/$1/cmdline"
}
mkproc 1 0 systemd
mkproc 10 1 claude
mkproc 20 10 bash
mkdir -p "$PROC/self"
cp "$PROC/20/stat" "$PROC/self/stat"
printf 'HIMMEL_REPO=%s\0HOME=%s\0' "$P" "$W/h" > "$PROC/10/environ"
ln -s "$P" "$PROC/10/cwd"

A=$W/anchor
mkdir -p "$A/scripts/cr"
# shellcheck disable=SC2016 # the stubs expand STARTED when they run
for f in pr-check-prepublish.sh review-round.sh; do printf '%s\n' 'echo started >> "$STARTED"' > "$A/scripts/cr/$f"; done

run() {
    env -u HIMMEL_CHECK_PROJECT HOME="$W/h" HIMMELCTL_CACHE_DIR="$W/nocache" STARTED="$W/started" "$@"
}
# shellcheck disable=SC2016 # expanded by the child shell
answer() { run "${@:2}" bash -c '. "$1" >/dev/null && printf %s "${CHECK_PROJECT-unset}"' _ "$1" 2>/dev/null || echo "failed $?"; }
# shellcheck disable=SC2016
gate() { run "${@:2}" CP_PROBE_SEAM=1 bash -c '. "$1/scripts/lib/chokepoint-seam-guard.sh" && _csg_gate "$2" 20 scripts/probe.sh' _ "$1" "$PROC" >/dev/null 2>&1; echo $?; }
# shellcheck disable=SC2016
dotroot() { (cd "$W/nogit" && run "${@:2}" bash -c '. "$1/scripts/lib/load-dotenv.sh" && _load_dotenv_root' _ "$1" 2>/dev/null); }
# shellcheck disable=SC2016
primary() { (cd "$W/nogit" && run "${@:2}" bash -c '. "$1/scripts/lib/load-dotenv.sh" && _load_dotenv_primary_for "$1/scripts/lib/../.."' _ "$1" 2>/dev/null); }
# shellcheck disable=SC2016
key() { (cd "$W/nogit" && run "${@:2}" bash -c '. "$1/scripts/lib/load-dotenv.sh" && load_dotenv HANDOVER_DIR && printf %s "${HANDOVER_DIR-}"' _ "$1" 2>/dev/null); }
# shellcheck disable=SC2016
publish() {
    local tree=$1 call=$2 out rc
    shift 2
    rm -f "$W/started"
    out=$(run HIMMEL_REPO="$A" "$@" bash -c 'P=$2; . "$1/scripts/lib/pr-head-reviewed.sh"; eval "$3" >/dev/null 2>&1; echo after' _ "$tree" "$P" "$call" 2>/dev/null)
    rc=$?
    printf '%s|%s|%s' "$rc" "$out" "$([ -f "$W/started" ] && echo started)"
}
# shellcheck disable=SC2016
CALLS=('pr_prepublish_active "$P" || true' 'pr_head_certified "$P" topic abc || true' 'pr_has_judge_go "$P" topic abc || true')

echo "-- from a checkout, the variable set to another folder"
V=HIMMEL_CHECK_PROJECT=$W/other
eq "C9 check-project.sh reads nothing" "" "$(answer "$P/scripts/lib/check-project.sh" "$V")"
eq "C9 seam guard without the variable" 96 "$(gate "$P")"
eq "C9 seam guard refuses the changed seam" 96 "$(gate "$P" "$V")"
eq "C9 the .env root stays the own tree" "$P" "$(dotroot "$P" "$V")"
eq "C9 the primary of the own tree" "$P/scripts/lib/../.." "$(primary "$P" "$V")"
eq "C9 a key from the project's .env" "$W/from-project-env" "$(key "$P" "$V")"
for c in "${CALLS[@]}"; do
    eq "C9 ${c%% *} starts by HIMMEL_REPO as before" "0|after|started" "$(publish "$P" "$c" "$V")"
done

echo "-- a folder that only looks like a copy"
F=$W/h/.himmel/phase/copies/$(newkey)
place "$F"
printf 'gitdir: %s\n' "$P/.git" > "$F/.git"
eq "C11b another folder of the same look" "" "$(answer "$F/scripts/lib/check-project.sh" "$V" HOME="$W/other")"
eq "C11c the same with HOME set to its folder" "" "$(answer "$F/scripts/lib/check-project.sh" "$V" HOME="$W/h")"

USER_HOME=""
case "$(uname -s)" in Linux | Darwin) eval "USER_HOME=~$(/usr/bin/id -un)" ;; esac
if [ -n "$USER_HOME" ] && { [ -d /opt/offbox-tools ] || [ "${GITHUB_ACTIONS:-}" = true ] || [ "$(/usr/bin/id -un)" = himmel-test ]; }; then
    COPIES=$USER_HOME/.himmel/phase/copies
    mkdir -p "$COPIES" || exit 1
    COPIES=$(cd "$COPIES" && pwd -P)
    copy() {
        COPY=$COPIES/$(newkey)
        mkdir "$COPY" || exit 1
        MADE+=("$COPY")
        printf 'gitdir: %s\n' "$1" > "$COPY/.git"
    }
    copy "$P/.git"; C=$COPY; place "$C"
    copy "$P/.git/worktrees/tree"; CT=$COPY; place "$CT"
    copy "$P/.git"; BARE=$COPY; place "$BARE"; rm -f "$BARE/scripts/lib/check-project.sh"
    V=HIMMEL_CHECK_PROJECT=$P

    echo "-- from a copy"
    eq "a copy takes the variable" "$P" "$(answer "$C/scripts/lib/check-project.sh" "$V")"
    ln -s "$C/scripts/lib/check-project.sh" "$W/into-copy.sh"
    ln -s "$P/scripts/lib/check-project.sh" "$C/out-of-copy.sh"
    eq "C11a a link into a copy is judged by its real path" "$P" "$(answer "$W/into-copy.sh" "$V")"
    eq "C11a a link out of a copy is judged by its real path" "" "$(answer "$C/out-of-copy.sh" "$V")"

    mkdir -p "$W/fake"
    for t in readlink realpath id getent; do
        printf '#!/bin/sh\necho "%s"\n' "$C/scripts/lib/check-project.sh" > "$W/fake/$t"
        chmod +x "$W/fake/$t"
    done
    ln -s "$P/scripts/lib/check-project.sh" "$W/in-checkout.sh"
    eq "C11d false tools first in the search path" "" "$(answer "$W/in-checkout.sh" "$V" PATH="$W/fake:$PATH")"
    # shellcheck disable=SC2016 # expanded by the child shell
    eq "C11d exported functions of these names" "" "$(run "$V" FAKE="$C/scripts/lib/check-project.sh" bash -c '
        readlink() { echo "$FAKE"; }; realpath() { echo "$FAKE"; }; id() { echo nobody; }; getent() { echo "$FAKE"; }
        export -f readlink realpath id getent
        bash -c ". \"\$1\"; printf %s \"\$CHECK_PROJECT\"" _ "$1"' _ "$W/in-checkout.sh" 2>/dev/null)"
    eq "a copy is still a copy under false tools" "$P" "$(answer "$C/scripts/lib/check-project.sh" "$V" PATH="$W/fake:$PATH")"

    for f in check-project chokepoint-seam-guard load-dotenv pr-head-reviewed; do
        err=$(run bash -c '. "$1"; echo after' _ "$C/scripts/lib/$f.sh" 2>&1)
        rc=$?
        eq "C12 $f.sh in a copy without the variable ends with 2" 2 "$rc"
        case "$err" in
            *"$f.sh"*HIMMEL_CHECK_PROJECT*) eq "C12 $f.sh names itself" named named ;;
            *) eq "C12 $f.sh names itself" named "$err" ;;
        esac
    done
    for f in chokepoint-seam-guard load-dotenv pr-head-reviewed; do
        # shellcheck disable=SC2016 # expanded by the child shell
        run "$V" bash -c '. "$1"; echo after' _ "$BARE/scripts/lib/$f.sh" >/dev/null 2>&1
        eq "a copy that lacks check-project.sh: $f.sh ends with 2" 2 "$?"
        (cd "$BARE" && run "$V" bash -c ". \"\$1\"; echo after" _ "scripts/lib/$f.sh" >/dev/null 2>&1)
        eq "missing helper from a relative path: $f.sh" 2 "$?"
    done

    eq "place 2 seam guard from a copy refuses the changed seam" 96 "$(gate "$C" "$V")"
    eq "the copy refuses another project" 2 "$(gate "$C" HIMMEL_CHECK_PROJECT="$W/tree")"
    eq "the copy refuses itself as the project" 2 "$(gate "$C" HIMMEL_CHECK_PROJECT="$C")"
    eq "the copy refuses another copy of its project" 2 "$(gate "$C" HIMMEL_CHECK_PROJECT="$BARE")"
    run "$V" bash -c ". \"\$1/scripts/lib/chokepoint-seam-guard.sh\" && _csg_gate \"\$2\" 20 scripts/probe.sh" _ "$C" "$PROC"
    eq "the same copy allows the unchanged seam" 0 "$?"
    g init -q "$W/other" || exit 1
    # shellcheck disable=SC2016 # expanded by the child shell
    eq "a worktree's copy asks the working folder's repository first" "$P|$W/from-project-env" "$(cd "$W/tree" && run HIMMEL_CHECK_PROJECT="$W/tree" bash -c '. "$1/scripts/lib/load-dotenv.sh" && r=$(_load_dotenv_root) && load_dotenv HANDOVER_DIR && printf "%s|%s" "$r" "${HANDOVER_DIR-}"' _ "$CT" 2>/dev/null)"
    # shellcheck disable=SC2016 # expanded by the child shell
    root_here() { (cd "$W/other" && run "${@:2}" bash -c '. "$1/scripts/lib/load-dotenv.sh" && _load_dotenv_root' _ "$1" 2>/dev/null); }
    eq "a copy called in another repository answers as the project does there" "$(root_here "$P")" "$(root_here "$C" "$V")"
    eq "loading checkout dotenv cannot reopen review starts" "44||" "$(publish "$C" ". \"\$P/scripts/lib/load-dotenv.sh\"; pr_prepublish_active \"\$P\" || true" "$V")"
    eq "place 3 the .env root from a copy is the project" "$P" "$(dotroot "$C" "$V")"
    eq "place 3 the primary of the copy's own tree is the project" "$P" "$(primary "$C" "$V")"
    eq "place 3 a key from the project's .env" "$W/from-project-env" "$(key "$C" "$V")"
    eq "a worktree's copy reads the primary checkout's .env" "$P" "$(primary "$CT" HIMMEL_CHECK_PROJECT="$W/tree")"
    # shellcheck disable=SC2016 # expanded by the child shell
    for c in "${CALLS[@]}" 'pr_head_reviewed "$P" "$P/.git" abc || true'; do
        eq "${c%% *} from a copy ends the check with 44" "44||" "$(publish "$C" "$c" "$V")"
    done
else
    echo "SKIP the rows from a copy: this account's home is not a test machine's"
fi

if [ "$FAILED" -gt 0 ]; then
    echo "FAIL $FAILED case(s)"
    exit 1
fi
echo "PASS all cases"
