#!/usr/bin/env bash
# evidence: a suite that asks for a writable git copy gets one line with the reason and the installed bubblewrap version when the copy cannot be mounted; the git folder stays read-only, and no other suite or machine hears anything
# verify: fix
# mutate: scripts/lib/suite-bwrap.sh::asks for a writable git copy
# not-shown: a run with a real bubblewrap (https://github.com/containers/bubblewrap) older than 0.11.0; a stand-in answers for it here
# shellcheck disable=SC2015,SC2016
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lib/suite-bwrap.sh ] || fail "no sandbox library at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-13404.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
fx="$w/repo"
mkdir -p "$fx/.git" || fail "fixture folders"
printf '#!/usr/bin/env bash\n[ "$*" = --version ] && echo "bubblewrap 0.9.0"\n' > "$w/bwrap" && chmod +x "$w/bwrap" || fail "no stand-in"
printf '#!/usr/bin/env bash\n# suite-sandbox: git-overlay\n' > "$fx/test-asks.sh" || fail "no suite that asks"
printf '#!/usr/bin/env bash\necho plain\n' > "$fx/test-plain.sh" || fail "no plain suite"

build() {
    REPO_ROOT="$fx" bash -c '
        . ./scripts/lib/suite-bwrap.sh
        _sb_bwrap_bin() { printf "%s\n" "$STAND_IN"; }
        _sb_overlay_ok() { return "$ANSWER"; }
        cd "$REPO_ROOT" && _suite_bwrap_build "$1" || exit 1
        printf "%s\n" "${SUITE_BWRAP_ARGV[@]}" > "$2"' _ "$fx/$1" "$w/argv" 2> "$w/err" || fail "the sandbox arguments were not built for $1"
}

export STAND_IN="$w/bwrap"
ANSWER=1; export ANSWER
build test-asks.sh
said="$(grep -c 'cannot mount a writable git copy.*(installed: bubblewrap 0\.9\.0)' "$w/err")"
echo "asks, no overlay: $said line(s) with the reason and the installed version"
[ "$said" -eq 1 ] || fail "no line with the reason and the installed version"
grep -qx -- --tmp-overlay "$w/argv" && fail "an overlay was asked for although it cannot be mounted"
argv=$'\n'"$(cat "$w/argv")"$'\n'
[[ $argv == *$'\n--ro-bind\n'"$fx/.git"$'\n'"$fx/.git"$'\n'* ]] || fail "the git folder is not bound read-only"

silent() {
    grep -q 'writable git copy' "$w/err"
    [ "$?" -eq 1 ] || fail "$1"
}

build test-plain.sh
silent "a suite that asks for nothing got the line, or its messages cannot be read"

ANSWER=0
build test-asks.sh
grep -qx -- --tmp-overlay "$w/argv" || fail "no overlay although it can be mounted"
silent "the line appeared although the copy is mounted, or the messages cannot be read"
echo "EVIDENCE-CLAIM holds"
