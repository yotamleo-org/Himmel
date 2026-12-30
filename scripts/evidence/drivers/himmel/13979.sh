#!/usr/bin/env bash
# evidence: with no language set the main-checkout check gives its helpers a neutral one, and a language that is set stays as it is.
# verify: fix
# mutate: scripts/hooks/block-write-into-main-checkout.sh::export LANG=C
# not-shown: the check read in by the terminal fence, and a locale other than the sandbox's; only the language the helper receives is read (https://www.gnu.org/software/bash/manual/bash.html#Locale-Translation)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
hook="$PWD/scripts/hooks/block-write-into-main-checkout.sh"
[ -f "$hook" ] || fail "no check"
w="$(mktemp -d "${HOME:?}/ev-13979.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

export HOME="$w/u"
export GIT_CONFIG_NOSYSTEM="1"
export GIT_CONFIG_GLOBAL="/dev/null"
export GIT_AUTHOR_NAME="ev" GIT_COMMITTER_NAME="ev"
export GIT_AUTHOR_EMAIL="ev@localhost"
export GIT_COMMITTER_EMAIL="ev@localhost"
mkdir -p "$HOME" "$w/bin" || fail "cannot build fixtures"

git init --quiet -b main "$w/primary" || fail "cannot make the checkout"
git -C "$w/primary" commit --quiet --allow-empty -m init || fail "cannot commit"
git -C "$w/primary" worktree add --quiet -b feat "$w/wt" || fail "cannot add the worktree"

seen="$w/seen"
real="$(command -v git)" || fail "no git"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "LC_ALL=${LC_ALL-unset} LANG=${LANG-unset}" >> "%s"\nexec "%s" "$@"\n' "$seen" "$real" > "$w/bin/git"
chmod +x "$w/bin/git" || fail "cannot make the recording git"

call="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x > $w/primary/f\"},\"cwd\":\"$w/wt\"}"
check() {
    local label="$1" want="$2" got
    shift 2
    : > "$seen"
    printf '%s' "$call" | env -u LC_ALL -u LANG "$@" PATH="$w/bin:$PATH" bash "$hook" >/dev/null 2>&1
    rc=$?
    got="$(sort -u "$seen")"
    echo "$label -> rc $rc, the helper saw $got"
    [ "$rc" = 2 ] || fail "$label: the write was not refused"
    [ "$got" = "$want" ] || fail "$label: expected the helper to see $want"
}

check "1. LANG set" "LC_ALL=unset LANG=en_US.UTF-8" LANG=en_US.UTF-8
check "2. only LC_ALL set" "LC_ALL=en_US.UTF-8 LANG=unset" LC_ALL=en_US.UTF-8
check "3. no language set" "LC_ALL=unset LANG=C"
check "4. LANG set but empty" "LC_ALL=unset LANG=C" LANG=

echo "EVIDENCE-CLAIM holds"
