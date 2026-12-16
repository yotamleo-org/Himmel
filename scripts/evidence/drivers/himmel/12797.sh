#!/usr/bin/env bash
# evidence: the PR lint selector does not select the files that source data.sh when a new a.sh is added, and still selects every caller of a changed lib together with what those callers source.
# not-shown: the shellcheck run itself and its memory use (the selection is what this driver reads, with --dry-run), the cgroup wrapper in prepublish, macOS
# mutate: scripts/ci/shellcheck-pr-range.sh:442
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
sel="$PWD/scripts/ci/shellcheck-pr-range.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-range.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w"
export GIT_CONFIG_NOSYSTEM=1
unset GITHUB_EVENT_NAME
git init -q "$w/repo" || fail "no fixture repository"
cd "$w/repo" || fail "no fixture repository"

put() { mkdir -p "$(dirname "$1")" && printf '%s\n' '#!/usr/bin/env bash' "${@:2}" > "$1"; }
commit() {
  git add -A || fail "fixture add $1"
  git -c user.name=probe -c user.email=probe -c commit.gpgsign=false commit -q -m "$1" || fail "fixture commit $1"
}

put lib/shared.sh 'X=1'
put lib/other.sh 'Y=1'
put caller-one.sh '. lib/shared.sh' '. lib/other.sh'
put caller-two.sh '. lib/shared.sh'
commit base
base=$(git rev-parse HEAD)

bad=""
check() {
  local out want got
  echo "$1"
  out=$(bash "$sel" --dry-run "$base" 2>/dev/null) || fail "the selector exited non-zero"
  got=$(printf '%s\n' "$out" | sed 1d | LC_ALL=C sort | tr '\n' ' ')
  want=$(printf '%s\n' "${@:2}" | LC_ALL=C sort | tr '\n' ' ')
  echo "   selected: $got"
  echo "   expected: $want"
  [ "$got" = "$want" ] || bad="$bad [$1]"
}

put new.sh ". \"\$HERE/lib/shared.sh\""
commit new-script
check "1. a new script sources an unchanged lib" new.sh lib/shared.sh

git reset -q --hard "$base" || fail "fixture reset"
echo '# touched' >> lib/shared.sh
commit lib-change
check "2. the shared lib itself changes" lib/shared.sh lib/other.sh caller-one.sh caller-two.sh

git reset -q --hard "$base" || fail "fixture reset"
put del/lib.lock 'X=1'
put del/a.sh '. del/lib.lock'
put cs/lib.sh 'X=1'
put root.sh 'X=1'
put rel/root.sh 'X=2'
put "my dir/spaced.sh" 'X=1'
put "my #dir/hashed.sh" 'X=1'
commit edge-base
base=$(git rev-parse HEAD)

git rm -q del/lib.lock || fail "fixture delete"
commit delete-shell
check "3. a deleted shell file without a shell extension still selects its caller" del/a.sh

git reset -q --hard "$base" || fail "fixture reset"
git rm -q del/lib.lock || fail "fixture delete"
mkdir -p del/lib.lock || fail "fixture directory"
printf 'plain\n' > del/lib.lock/keep.txt || fail "fixture file"
commit replaced-by-directory
check "3b. a deleted shell file replaced by a directory still selects its caller" del/a.sh del/lib.lock/keep.txt

git reset -q --hard "$base" || fail "fixture reset"
put cs/a.sh "out=\$(. cs/lib.sh && true)"
commit cmdsub
check "4. a source inside a command substitution" cs/a.sh cs/lib.sh

git reset -q --hard "$base" || fail "fixture reset"
put rel/a.sh '. ./root.sh'
commit relative
check "5. an ambiguous relative source keeps both candidates" rel/a.sh rel/root.sh root.sh

git reset -q --hard "$base" || fail "fixture reset"
put sp.sh '. "my dir/spaced.sh"'
commit spaced
check "6. a quoted source path with a space" sp.sh "my dir/spaced.sh"

git reset -q --hard "$base" || fail "fixture reset"
put hs.sh '. "my #dir/hashed.sh"'
commit hashed
check "6b. a quoted source path holding a hash is not cut as a comment" hs.sh "my #dir/hashed.sh"

git reset -q --hard "$base" || fail "fixture reset"
echo '# touched' >> cs/lib.sh
commit index-failure
mkdir -p "$w/shim" || fail "no shim directory"
printf '#!/bin/sh\nexit 2\n' > "$w/shim/cut" || fail "no shim"
chmod +x "$w/shim/cut" || fail "no shim"
echo "7. a failing source index stage lints everything"
out=$(PATH="$w/shim:$PATH" bash "$sel" --dry-run "$base" 2>/dev/null) || fail "the selector exited non-zero"
echo "   verdict: $out"
case "$out" in "ALL "*) ;; *) bad="$bad [index stage]" ;; esac

git reset -q --hard "$base" || fail "fixture reset"
put lib/data.sh 'X=1'
put reader.sh '. lib/data.sh'
commit suffix-base
base=$(git rev-parse HEAD)
put a.sh '. lib/shared.sh'
commit suffix-name
check "8. a new name that ends other file names selects only itself and its lib" a.sh lib/shared.sh

[ -z "$bad" ] || fail "wrong selection in$bad"
echo "EVIDENCE-CLAIM holds"
