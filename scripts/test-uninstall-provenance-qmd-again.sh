#!/usr/bin/env bash
# shellcheck disable=SC2034 # the CASE_* values and lib are read by run_uninstall in the sourced fixture
# test-uninstall-provenance-qmd-again.sh -- the RED41 cases (the question comes again after uninstall, reinstall and uninstall; a user's own checkout is never asked about).
# feature: install
set -u
here="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$here/.." && pwd)"
lib="$repo_root/scripts/lib"

# shellcheck source=lib/tests/testlib-uninstall-provenance.sh
# shellcheck disable=SC1091
. "$here/lib/tests/testlib-uninstall-provenance.sh"

echo "==== RED41: a checkout Himmel made is still known after its install record is gone ===="
_args41=(--purge-state --skip-tasks --skip-plugins --skip-hooks)
_has41() { printf '%s\n' "$1" | grep -c -F -- "$2"; }
_mark41() { git -C "$CASE_QMD_FORK_DIR" config --local --get himmel.created 2>/dev/null || echo none; }
_link41() { [ -L "$LINK41" ] && echo yes || echo no; }
_link_seed41() {
  CASE_BUN_INSTALL="$CASE_DIR/bun"
  LINK41="$CASE_BUN_INSTALL/install/global/node_modules/@tobilu/qmd"
  mkdir -p "$(dirname "$LINK41")" "$CASE_DIR/.cache/qmd"
  ln -s "$CASE_QMD_FORK_DIR" "$LINK41"
  printf 'the user index\n' > "$CASE_DIR/.cache/qmd/index.sqlite"
  cp "$CASE_DIR/.cache/qmd/index.sqlite" "$SUITE_TMP/index41"
}
_reinstall41() {
  (
    export QMD_FORK_DIR="$CASE_QMD_FORK_DIR" BUN_INSTALL="$CASE_BUN_INSTALL"
    QMD_FORK_REF="$(git -C "$QMD_FORK_DIR" rev-parse HEAD)"; export QMD_FORK_REF
    # shellcheck disable=SC1091
    . "$lib/qmd-bin.sh"
    # shellcheck disable=SC2329 # qmd_install calls it
    _qmd_sqlite_binding_ok() { return 0; }
    # shellcheck disable=SC2329 # qmd_install calls it
    qmd_cmd() { echo "qmd 2.6.3"; }
    printf '%s\n' "$QMD_FORK_REF" > "$(_qmd_build_stamp)"
    prov_begin --writer install.sh -- "again-41" >/dev/null || exit 1
    qmd_install >/dev/null; rc=$?
    prov_end ok >/dev/null || exit 1
    exit "$rc"
  )
  check "RED41 reinstall: qmd_install succeeds" "$?" "0"
}
_purged41() {
  _red38_seed "$1"
  _link_seed41
  out41=$(run_uninstall --yes "${_args41[@]}"); rc41=$?
  check "RED41 $1 first purge: exit status" "$rc41" "0"
  check "RED41 $1 first purge: the checkout stays and is named" "$(_has41 "$out41" "kept: $CASE_QMD_FORK_DIR (not confirmed)")" "1"
  check "RED41 $1 first purge: the record is gone" "$([ -e "$HIMMEL_PROVENANCE_DIR/provenance.jsonl" ] && echo there || echo gone)" "gone"
  check "RED41 $1 first purge: the checkout has the mark" "$(_mark41)" "true"
}
_gone41() {
  check "RED41 $1: exit status" "$rc41" "0"
  check "RED41 $1: asked once" "$(_red38_asked "$out41")" "1"
  check "RED41 $1: the checkout and its symlink go" "$(_red38_there)$(_link41)" "nono"
  check "RED41 $1: the index is byte-identical" "$(cmp -s "$CASE_DIR/.cache/qmd/index.sqlite" "$SUITE_TMP/index41" && echo same || echo differs)" "same"
}

for _rec in new none; do
  _purged41 "red41-y-$_rec"
  [ "$_rec" = none ] || _reinstall41
  out41=$(run_uninstall_ask y "${_args41[@]}"); rc41=$?
  _gone41 "y, $_rec record"
done

_purged41 red41-own
mkdir -p "$LINK41.pre-fork-backup"
printf 'the users own\n' > "$LINK41.pre-fork-backup/marker.txt"
echo 'moved aside by himmel install' > "$LINK41.pre-fork-backup/.himmel-moved-aside"
for _n41 in 9 10; do
  mkdir -p "$LINK41.pre-fork-backup.$_n41"
  printf 'copy %s\n' "$_n41" > "$LINK41.pre-fork-backup.$_n41/marker.txt"
  echo 'moved aside by himmel install' > "$LINK41.pre-fork-backup.$_n41/.himmel-moved-aside"
done
mkdir -p "$LINK41.pre-fork-backup.11"
: > "$LINK41.pre-fork-backup.11/.himmel-moved-aside"
out41=$(run_uninstall_ask y "${_args41[@]}"); rc41=$?
check "RED41 own qmd, second purge: exit status" "$rc41" "0"
check "RED41 own qmd, second purge: the highest numbered marked copy is back" "$(cat "$LINK41/marker.txt" 2>/dev/null)" "copy 10"
check "RED41 own qmd, a marker himmel did not write: its folder stays" "$([ -d "$LINK41.pre-fork-backup.11" ] && echo yes || echo no)" "yes"
check "RED41 own qmd, second purge: it is a folder again" "$(_link41)" "no"

_purged41 red41-n
_reinstall41
out41=$(run_uninstall_ask n "${_args41[@]}"); rc41=$?
check "RED41 n: exit status" "$rc41" "0"
check "RED41 n: asked once" "$(_red38_asked "$out41")" "1"
check "RED41 n: the checkout and its symlink stay" "$(_red38_there)$(_link41)" "yesyes"
check "RED41 n: the checkout is named" "$(_has41 "$out41" "kept: $CASE_QMD_FORK_DIR (not confirmed)")" "1"
check "RED41 n: the symlink is named" "$(_has41 "$out41" "kept: $LINK41 (the qmd global symlink")" "1"

new_case red41-user
CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
_red_seed_git_fork "$CASE_QMD_FORK_DIR"
_link_seed41
_reinstall41
out41=$(run_uninstall_ask y "${_args41[@]}"); rc41=$?
check "RED41 user's own: exit status" "$rc41" "0"
check "RED41 user's own: no question" "$(_red38_asked "$out41")" "0"
check "RED41 user's own: it and its symlink stay" "$(_red38_there)$(_link41)" "yesyes"
check "RED41 user's own: gets no mark" "$(_mark41)" "none"

_red38_seed red41-unpushed
rm -f "$HIMMEL_PROVENANCE_DIR/provenance.jsonl"
git -C "$CASE_QMD_FORK_DIR" config --local himmel.created true
printf 'local work\n' > "$CASE_QMD_FORK_DIR/tracked.txt"
git -C "$CASE_QMD_FORK_DIR" commit -q -am "local unpushed commit"
out41=$(run_uninstall_ask y "${_args41[@]}"); rc41=$?
check "RED41 marked, unpushed: exit status" "$rc41" "0"
check "RED41 marked, unpushed: stays" "$(_red38_there)" "yes"
check "RED41 marked, unpushed: named with its reason" "$(_has41 "$out41" "kept: $CASE_QMD_FORK_DIR (user-modified: unpushed local commits)")" "1"
check "RED41 marked, unpushed: no question" "$(_red38_asked "$out41")" "0"

_red38_seed red41-readonly
: > "$CASE_QMD_FORK_DIR/.git/config.lock"
out41=$(run_uninstall --yes "${_args41[@]}"); rc41=$?
check "RED41 mark cannot be written: exit status" "$rc41" "0"
check "RED41 mark cannot be written: stays and is named" "$(_red38_there)$(_has41 "$out41" "kept: $CASE_QMD_FORK_DIR (not confirmed)")" "yes1"
check "RED41 mark cannot be written: no mark" "$(_mark41)" "none"
check "RED41 mark cannot be written: the run says so" "$(_has41 "$out41" "note: could not mark $CASE_QMD_FORK_DIR as installed by himmel")" "1"

_red38_seed red41-dry
out41=$(run_uninstall --dry-run "${_args41[@]}"); rc41=$?
check "RED41 dry run: writes no mark" "$rc41 $(_mark41)" "0 none"

_red38_seed red41-linked
rm -f "$HIMMEL_PROVENANCE_DIR/provenance.jsonl"
git -C "$CASE_QMD_FORK_DIR" config --local himmel.created true
mv "$CASE_QMD_FORK_DIR" "$CASE_DIR/elsewhere"
ln -s "$CASE_DIR/elsewhere" "$CASE_QMD_FORK_DIR"
out41=$(run_uninstall_ask y "${_args41[@]}"); rc41=$?
check "RED41 marked, reached through a link: exit status" "$rc41" "0"
check "RED41 marked, reached through a link: no question, both stay" "$(_red38_asked "$out41") $([ -L "$CASE_QMD_FORK_DIR" ] && [ -d "$CASE_DIR/elsewhere/.git" ] && echo yes || echo no)" "0 yes"

_red38_seed red41-gitdir
printf 'local work\n' > "$CASE_QMD_FORK_DIR/tracked.txt"
git -C "$CASE_QMD_FORK_DIR" commit -q -am "local unpushed commit"
_red_seed_git_fork "$CASE_DIR/other"
out41=$(export GIT_DIR="$CASE_DIR/other/.git" GIT_WORK_TREE="$CASE_DIR/other"; run_uninstall_ask y "${_args41[@]}"); rc41=$?
check "RED41 another repository in GIT_DIR: exit status" "$rc41" "0"
check "RED41 another repository in GIT_DIR: a checkout with an unpushed commit stays" "$(_red38_there)" "yes"
check "RED41 another repository in GIT_DIR: named with its reason" "$(_has41 "$out41" "kept: $CASE_QMD_FORK_DIR (user-modified: unpushed local commits)")" "1"
unset out41 rc41 _rec _args41 LINK41

uninstall_prov_finish
