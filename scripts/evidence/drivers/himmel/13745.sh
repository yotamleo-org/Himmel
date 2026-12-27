#!/usr/bin/env bash
# evidence: the ready check's fetch survives a lock that clears and an answer after 15 s, and a fetch that stays failed or never ends FAILs with the reason
# verify: fix
# mutate: scripts/handover/chief-kit/ready-check.sh::pr_fetch_why="${words:-git exit $rc}"
# not-shown: the cause of the failures seen on a real pull request (git's words were discarded) and a fetch over the network (https://git-scm.com/docs/git-fetch)
set -uo pipefail
umask 077

sut="$PWD/scripts/handover/chief-kit/ready-check.sh"
# shellcheck source=scripts/lib/timeout-bin.sh
. "$PWD/scripts/lib/timeout-bin.sh" || exit 2
[ -n "$_TIMEOUT_BIN" ] || exit 2
work=$(mktemp -d "${TMPDIR:?}/ev-13745.XXXXXX") || exit 2 # prim-ok: throwaway repositories in the recorder sandbox
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME"
eval "$(awk '/^pr_mb_git\(\)/{f=1} /^pr_merge_base\(\)/{f=0} f' "$sut")"
g() { git -c user.name=fixture -c user.email=fixture -c commit.gpgsign=false "$@"; }
g init -q --bare -b main "$work/origin.git" || exit 2
g init -q -b main "$work/seed" || exit 2
advance() { g -C "$work/seed" commit -q --allow-empty -m c && g -C "$work/seed" push -q "$work/origin.git" main; }
advance || exit 2
fails="" n=0
run_case() {
    n=$((n + 1))
    g clone -q "$work/origin.git" "$work/c$n" && advance || exit 2
    cd "$work/c$n" || exit 2
    lock="$work/c$n/.git/refs/remotes/origin/main.lock"
    export pr_mb_err="" pr_fetch_done=0 pr_fetch_spent=0 PR=1
    SHA=$(git rev-parse HEAD) && export SHA
}
want() {
    local what="$1" want_rc="$2" want_text="$3" rc=0 start=$SECONDS
    pr_fetch || rc=1
    printf '%s -> rc %s after %s s: %s\n' "$what" "$rc" "$((SECONDS - start))" "${pr_mb_err//"$work"/<tmp>}"
    [ "$rc" = "$want_rc" ] && case "$pr_mb_err" in *"$want_text"*) return 0 ;; esac
    echo "  failed: $what"
    fails="${fails:+$fails; }$what"
}

real_sleep=$(command -v sleep)
mkdir -p "$work/shim"
pause() { printf '#!/usr/bin/env bash\n%s\n' "$1" > "$work/shim/sleep" && chmod +x "$work/shim/sleep"; }
export PATH="$work/shim:$PATH"
run_case; mkdir -p "${lock%/*}"; : > "$lock"
pause "rm -f $(printf '%q' "$lock")"
want "a lock released after the first try" 0 ""
pause ':'
run_case; mkdir -p "${lock%/*}"; : > "$lock"
want "a lock held for good" 1 "cannot lock ref"
run_case; git config remote.origin.uploadpack "$real_sleep 600; git-upload-pack"
export READY_CHECK_FETCH_LIMIT=2
want "a fetch that never ends" 1 "timed out, limit 2 s"
unset READY_CHECK_FETCH_LIMIT
run_case; git config remote.origin.uploadpack "$real_sleep 17; git-upload-pack"
want "a fetch that answers after 17 s" 0 ""

[ -z "$fails" ] || { echo "EVIDENCE-CLAIM fails: $fails"; exit 1; }
echo "EVIDENCE-CLAIM holds"
