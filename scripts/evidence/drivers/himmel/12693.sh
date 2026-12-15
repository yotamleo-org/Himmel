#!/usr/bin/env bash
# Promise: a CI bash 3.2 parse gate that can pass without proving its parser or finishing its sweep would let macOS breakage land.
# evidence: check-bash32-parse.sh exits 2 for every parser or sweep it cannot prove, and names a tracked unparseable file with exit 1.
# not-shown: the real bash 3.2 parse and the two workflow steps (the sandbox has no bash 3.2; the suite, ci.yml and macos-cadence prove them)
# shellcheck disable=SC2016 # single-quoted text is fixture source, expanded later
set -u

gate=$PWD/scripts/ci/check-bash32-parse.sh
[ -f "$gate" ] || { echo "EVIDENCE-CLAIM fails: the parse gate is absent at this commit"; exit 1; }
# shellcheck source=../../../lib/prim.sh
. scripts/lib/prim.sh || { echo "EVIDENCE-CLAIM fails: cannot load prim.sh"; exit 1; }
d=$(tmpdir) || { echo "EVIDENCE-CLAIM fails: no scratch dir"; exit 1; }
trap 'rm -rf "$d"' EXIT

stub() { { echo '#!/bin/sh'; cat; } >"$d/$1" && chmod +x "$d/$1"; }
stub stub5 <<'EOF'
[ "$1" = -c ] && { echo 5.3; exit 0; }
exit 0
EOF
stub stub-accept <<'EOF'
[ "$1" = -c ] && echo 3.2
exit 0
EOF
stub stub-127 <<'EOF'
[ "$1" = -c ] && { echo 3.2; exit 0; }
exit 127
EOF
stub stub-smart <<'EOF'
[ "$1" = -c ] && { echo 3.2; exit 0; }
for f in "$@"; do :; done
[ -f "$f" ] || exit 127
grep -qF 'case a in a)' "$f" || exit 0
echo "$f: line 1: syntax error near unexpected token" >&2
exit 2
EOF

mkdir "$d/plain" "$d/empty" "$d/gone" "$d/red" "$d/garbage" "$d/shim" "$d/synerr"
for r in empty gone red synerr; do git -C "$d/$r" init -q; done
echo ':' >"$d/synerr/syntax error.sh"
git -C "$d/synerr" add "syntax error.sh" && rm "$d/synerr/syntax error.sh"
echo ':' >"$d/gone/missing.sh"
git -C "$d/gone" add missing.sh && rm "$d/gone/missing.sh"
echo ':' >"$d/red/ok.sh"
printf '%s\n' 'x=$''(case a in a) echo;; esac)' >"$d/red/red.sh"
git -C "$d/red" add ok.sh red.sh
echo garbage >"$d/garbage/bash-3.2.57.tar.gz"
printf '#!/bin/sh\ncase "$1" in ls-files) exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" >"$d/shim/git"
chmod +x "$d/shim/git"

bad=""
run() {
    local name=$1 want=$2 text=$3 dir=$4 out rc
    shift 4
    out=$(cd "$d/$dir" && GIT_CEILING_DIRECTORIES=$d /bin/bash "$gate" "$@" 2>&1)
    rc=$?
    if [ "$rc" = "$want" ] && printf '%s\n' "$out" | grep -qF -- "$text"; then
        echo "$name: exit $rc, '$text'"
    else
        echo "$name: exit $rc, wanted $want with '$text'"
        bad="$bad $name"
    fi
}

run bash5 2 "not bash 3.2: 5.3" empty --bash "$d/stub5"
run accept-all 2 "accepted the RED control" empty --bash "$d/stub-accept"
run broken-127 2 "rejected the valid control" empty --bash "$d/stub-127"
run tampered-tarball 2 "sha256 mismatch" empty --build "$d/garbage"
run not-a-repo 2 "cannot list tracked files" plain --bash "$d/stub-smart"
PATH="$d/shim:$PATH" run failed-ls-files 2 "cannot list tracked files" empty --bash "$d/stub-smart"
run empty-repo 0 "checked=0 bad=0" empty --bash "$d/stub-smart"
run unreadable-file 2 "cannot read tracked file missing.sh" gone --bash "$d/stub-smart"
run syntax-named-missing-file 2 "cannot read tracked file syntax error.sh" synerr --bash "$d/stub-smart"
GIT_LITERAL_PATHSPECS=1 run literal-pathspec-env 1 "checked=2 bad=1" red --bash "$d/stub-smart"
run red-file 1 "FAIL red.sh" red --bash "$d/stub-smart"
run red-count 1 "checked=2 bad=1" red --bash "$d/stub-smart"

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
