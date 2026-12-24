#!/usr/bin/env bash
# shellcheck disable=SC2034 # the CASE_* values and lib are read by run_uninstall in the sourced fixture
# test-uninstall-provenance-qmd-ask.sh -- the RED38-RED41 cases (the question before the qmd checkout goes, what stays and is named).
set -u
here="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$here/.." && pwd)"
lib="$repo_root/scripts/lib"

# shellcheck source=lib/tests/testlib-uninstall-provenance.sh
# shellcheck disable=SC1091
. "$here/lib/tests/testlib-uninstall-provenance.sh"

echo "==== RED38: the checkout goes only on a yes to its own question ===="
_red38_seed() {
  new_case "$1"
  CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
  _red_seed_git_fork "$CASE_QMD_FORK_DIR"
  ( prov_begin --writer install.sh -- "seed-$1" >/dev/null
    prov_record create file "$CASE_QMD_FORK_DIR/.himmel-build-ok" --pre-absent --post-file "$CASE_QMD_FORK_DIR/.himmel-build-ok" \
      --scope machine --class code --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
    prov_end ok >/dev/null )
}
_red38_there() { [ -e "$CASE_QMD_FORK_DIR" ] && echo yes || echo no; }
_red38_asked() { printf '%s\n' "$1" | grep -c 'Remove the qmd search tool himmel installed at'; }
_red38_args=(--purge-state --skip-tasks --skip-plugins --skip-hooks)

_red38_seed red38a
out38=$(run_uninstall --yes "${_red38_args[@]}"); rc38=$?
check "RED38a: --purge-state --yes exit status" "$rc38" "0"
check "RED38a: --yes is not a yes: the clean checkout stays" "$(_red38_there)" "yes"
check "RED38a: its path is printed" "$(printf '%s\n' "$out38" | grep -c -F "kept: $CASE_QMD_FORK_DIR (not confirmed)")" "1"
check "RED38a: nothing is asked" "$(_red38_asked "$out38")" "0"

_red38_seed red38b-yes
out38=$(run_uninstall_ask yes "${_red38_args[@]}"); rc38=$?
check "RED38b yes: exit status" "$rc38" "0"
check "RED38b yes: asked once" "$(_red38_asked "$out38")" "1"
check "RED38b yes: removed" "$(_red38_there)" "no"

for _c in "no:n" "empty:" "eof:"$'\004' "other:yep"; do
  _l="${_c%%:*}"
  _red38_seed "red38b-$_l"
  out38=$(run_uninstall_ask "${_c#*:}" "${_red38_args[@]}"); rc38=$?
  check "RED38b $_l: exit status" "$rc38" "0"
  check "RED38b $_l: asked once" "$(_red38_asked "$out38")" "1"
  check "RED38b $_l: the checkout stays" "$(_red38_there)" "yes"
  check "RED38b $_l: its path is printed" "$(printf '%s\n' "$out38" | grep -c -F "kept: $CASE_QMD_FORK_DIR (not confirmed)")" "1"
done

_red38_seed red38c
out38=$(run_uninstall_ask y --yes "${_red38_args[@]}"); rc38=$?
check "RED38c: --yes at a terminal: exit status" "$rc38" "0"
check "RED38c: --yes at a terminal: nothing is asked" "$(_red38_asked "$out38")" "0"
check "RED38c: --yes at a terminal: the checkout stays" "$(_red38_there)" "yes"

for _c in "unpushed:unpushed local commits" "changed:uncommitted changes" "unknown:uncommitted changes" "ignored:ignored files outside the build output"; do
  _l="${_c%%:*}"
  _red38_seed "red38d-$_l"
  case "$_l" in
    unpushed) printf 'local work\n' > "$CASE_QMD_FORK_DIR/tracked.txt"; git -C "$CASE_QMD_FORK_DIR" commit -q -am "local unpushed commit" ;;
    changed) printf 'edited by the user\n' > "$CASE_QMD_FORK_DIR/tracked.txt" ;;
    unknown) printf 'new file\n' > "$CASE_QMD_FORK_DIR/untracked.txt" ;;
    ignored) mkdir -p "$CASE_QMD_FORK_DIR/notes"; printf 'note\n' > "$CASE_QMD_FORK_DIR/notes/mine.txt" ;;
  esac
  out38=$(run_uninstall_ask y "${_red38_args[@]}"); rc38=$?
  check "RED38d $_l: exit status" "$rc38" "0"
  check "RED38d $_l: stays even with a y waiting" "$(_red38_there)" "yes"
  check "RED38d $_l: path and reason are printed" \
    "$(printf '%s\n' "$out38" | grep -c -F "kept: $CASE_QMD_FORK_DIR (user-modified: ${_c#*:})")" "1"
  check "RED38d $_l: never asked" "$(_red38_asked "$out38")" "0"
done

for _c in "plain:--dry-run" "yes:--dry-run --yes"; do
  _l="${_c%%:*}"
  _red38_seed "red38e-$_l"
  # shellcheck disable=SC2086 # the flags are two words on purpose
  out38=$(run_uninstall ${_c#*:} "${_red38_args[@]}"); rc38=$?
  check "RED38e $_l: dry run exit status" "$rc38" "0"
  check "RED38e $_l: dry run keeps the checkout" "$(_red38_there)" "yes"
  check "RED38e $_l: dry run says it would ask" \
    "$(printf '%s\n' "$out38" | grep -c -F "DRY: would ask before removing $CASE_QMD_FORK_DIR")" "1"
  check "RED38e $_l: dry run asks nothing" "$(_red38_asked "$out38")" "0"
done
unset out38 rc38 _c _l

echo "==== RED39: himmelctl asks, every kept checkout is named, the global symlink follows the checkout ===="
CTL_REPO="$SUITE_TMP/ctl-repo"; mkdir -p "$CTL_REPO/scripts"
printf '#!/usr/bin/env bash\nexec bash %q "$@" --skip-tasks --skip-plugins --skip-hooks\n' \
  "$repo_root/scripts/uninstall.sh" > "$CTL_REPO/scripts/uninstall.sh"
Q39='Remove the qmd search tool himmel installed at'
ADVICE39='To remove the search tool yourself, delete this folder; your search index is not in it.'
HINT39='To be asked whether to remove the search tool, run'
_type39() {
  local i=0
  until grep -q -F -- "$2" "$1" 2>/dev/null || [ "$i" -ge 60 ]; do sleep 1; i=$((i + 1)); done
  sleep 1
  printf '%s\n' "$3"
}
_tty39() {
  local o="$CASE_DIR/tty39.out" rc
  : > "$o"
  { set -- "${ASK39[@]}"; while [ $# -ge 2 ]; do _type39 "$o" "$1" "$2"; shift 2; done; sleep 2; } | {
    if script --version >/dev/null 2>&1; then
      script -qefc "$(printf '%q ' "${CMD39[@]}")" /dev/null > "$o" 2>&1
    else
      script -q /dev/null "${CMD39[@]}" > "$o" 2>&1
    fi
  }
  rc=$?
  tr -d '\r\004\010' < "$o"
  return "$rc"
}
run_ctl39() {
  # shellcheck disable=SC2329 # run_uninstall calls it
  ( _run_uninstall_inner() {
      CMD39=(node "$repo_root/scripts/himmelctl/bin.js" uninstall "$@")
      if [ "${#ASK39[@]}" -gt 0 ]; then _tty39; else "${CMD39[@]}" </dev/null 2>&1; fi
    }
    export HIMMELCTL_REPO_ROOT="$CTL_REPO" HIMMELCTL_BIN_DIR="$CASE_DIR/.local/bin"
    run_uninstall "$@" )
}
_red39_link() {
  CASE_BUN_INSTALL="$CASE_DIR/bun"
  LINK39="$CASE_BUN_INSTALL/install/global/node_modules/@tobilu/qmd"
  mkdir -p "$(dirname "$LINK39")"
  ln -s "$CASE_QMD_FORK_DIR" "$LINK39"
  prov_record create symlink "$LINK39" --post-text "$CASE_QMD_FORK_DIR" --scope machine --class code \
    --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
}
_red39_seed() {
  new_case "$1"
  CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
  _red_seed_git_fork "$CASE_QMD_FORK_DIR"
  ( prov_begin --writer install.sh -- "seed-$1" >/dev/null
    [ "${2:-}" != link-first ] || _red39_link
    prov_record create file "$CASE_QMD_FORK_DIR/.himmel-build-ok" --pre-absent --post-file "$CASE_QMD_FORK_DIR/.himmel-build-ok" \
      --scope machine --class code --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
    [ "${2:-}" = link-first ] || _red39_link
    prov_record register collection - --unit qmd-vault --post-text "$CASE_QMD_FORK_DIR" --scope machine --class code \
      --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
    prov_end ok >/dev/null )
  CASE_BUN_INSTALL="$CASE_DIR/bun"
  LINK39="$CASE_BUN_INSTALL/install/global/node_modules/@tobilu/qmd"
}
_has39() { printf '%s\n' "$1" | grep -c -F -- "$2"; }
_link39() { [ -L "$LINK39" ] && echo yes || echo no; }
_norem39() { check "RED39 $1: qmd collection remove is never called" "$(cat "$CASE_DIR/qmd.log" 2>/dev/null | grep -c 'collection remove')" "0"; }
_named39() {
  check "RED39 $1: the checkout stays" "$(_red38_there)" "yes"
  check "RED39 $1: its symlink stays" "$(_link39)" "yes"
  check "RED39 $1: the checkout is named with the way to remove it" \
    "$(_has39 "$2" "kept: $CASE_QMD_FORK_DIR (not confirmed). $ADVICE39")" "1"
  check "RED39 $1: the symlink is named" "$(_has39 "$2" "kept: $LINK39 (")" "1"
}

for _o in file-first link-first; do
  _red39_seed "red39a-$_o" "$_o"
  ASK39=('Proceed? [y/N]' y "$Q39" y)
  out39=$(run_ctl39 --purge-state); rc39=$?
  check "RED39a $_o: exit status" "$rc39" "0"
  check "RED39a $_o: himmelctl asks" "$(_has39 "$out39" "$Q39 $CASE_QMD_FORK_DIR?")" "1"
  check "RED39a $_o: y then y removes the checkout" "$(_red38_there)" "no"
  check "RED39a $_o: and its symlink" "$(_link39)" "no"
  _norem39 "a $_o"
done

for _c in "n:n" "empty:" "eof:"$'\004'; do
  _l="${_c%%:*}"
  _red39_seed "red39b-$_l" link-first
  ASK39=('Proceed? [y/N]' y "$Q39" "${_c#*:}")
  out39=$(run_ctl39 --purge-state); rc39=$?
  check "RED39b $_l: exit status" "$rc39" "0"
  check "RED39b $_l: asked once" "$(_has39 "$out39" "$Q39")" "1"
  _named39 "b $_l" "$out39"
  _norem39 "b $_l"
done

_red39_seed red39c-pipe
ASK39=()
out39=$(run_ctl39 --yes --purge-state); rc39=$?
check "RED39c no terminal: exit status" "$rc39" "0"
check "RED39c no terminal: no question" "$(_has39 "$out39" "$Q39")" "0"
_named39 "c no terminal" "$out39"
_norem39 "c no terminal"
_red39_seed red39c-tty
ASK39=('derived:' y)
out39=$(run_ctl39 --yes --purge-state); rc39=$?
check "RED39c --yes at a terminal: exit status" "$rc39" "0"
check "RED39c --yes at a terminal: no question" "$(_has39 "$out39" "$Q39")" "0"
_named39 "c --yes at a terminal" "$out39"
_red39_seed red39c-refused
ASK39=()
out39=$(run_ctl39 --purge-state); rc39=$?
check "RED39c no terminal, no --yes: refused" "$rc39" "2"
check "RED39c no terminal, no --yes: nothing removed" "$(_red38_there)$(_link39)" "yesyes"

_red39_seed red39d
ASK39=('Proceed? [y/N]' y)
out39=$(run_ctl39); rc39=$?
check "RED39d without --purge-state: exit status" "$rc39" "0"
check "RED39d without --purge-state: no question" "$(_has39 "$out39" "$Q39")" "0"
check "RED39d without --purge-state: the checkout and symlink stay" "$(_red38_there)$(_link39)" "yesyes"
check "RED39d without --purge-state: named" "$(_has39 "$out39" "kept: $CASE_QMD_FORK_DIR. $HINT39")" "1"
_norem39 d
cmd39="$(printf '%s\n' "$out39" | tr -d '\r' | sed -n 's/^.*(it also removes operator state): //p')"
check "RED39d the printed command names this run's uninstall.sh" "$(_has39 "$cmd39" "bash $(printf '%q' "$repo_root/scripts/uninstall.sh") --purge-state")" "1"
ASK39=('Proceed? [y/N]' y "$Q39" y)
# shellcheck disable=SC2329 # run_uninstall calls it
out39=$( _run_uninstall_inner() { CMD39=(env bash -c "$cmd39 --skip-tasks --skip-plugins --skip-hooks"); _tty39; }
         run_uninstall ); rc39=$?
check "RED39d printed command: exit status" "$rc39" "0"
check "RED39d printed command: asks" "$(_has39 "$out39" "$Q39")" "1"
check "RED39d printed command: y removes the checkout and symlink" "$(_red38_there)$(_link39)" "nono"

_red39_seed red39e
out39=$(run_uninstall --yes --ask-search-tool "${_red38_args[@]}"); rc39=$?
check "RED39e --ask-search-tool without a terminal: exit status" "$rc39" "0"
check "RED39e --ask-search-tool without a terminal: no question" "$(_has39 "$out39" "$Q39")" "0"
_named39 "e --ask-search-tool without a terminal" "$out39"

for _c in "purge:--purge-state" "plain:"; do
  _l="${_c%%:*}"
  new_case "red39f-$_l"
  CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
  _red_seed_git_fork "$CASE_QMD_FORK_DIR"
  ( prov_begin --writer install.sh -- "seed-red39f-$_l" >/dev/null
    prov_record noop file "$CASE_QMD_FORK_DIR/.himmel-build-ok" --pre-file "$CASE_QMD_FORK_DIR/.himmel-build-ok" \
      --post-file "$CASE_QMD_FORK_DIR/.himmel-build-ok" --scope machine --class code \
      --row qmd-fork --writer qmd-bin.sh --field preexisted=true >/dev/null
    prov_end ok >/dev/null )
  ASK39=('Proceed? [y/N]' y)
  # shellcheck disable=SC2086 # empty means no flag
  out39=$(run_ctl39 ${_c#*:}); rc39=$?
  check "RED39f $_l: not installed by himmel: exit status" "$rc39" "0"
  check "RED39f $_l: no question" "$(_has39 "$out39" "$Q39")" "0"
  check "RED39f $_l: stays" "$(_red38_there)" "yes"
  check "RED39f $_l: no advice to remove it" "$(_has39 "$out39" 'delete this folder')$(_has39 "$out39" "$HINT39")" "00"
done

_red39_seed red39g
DEST39="$CASE_DIR/cwd/scripts/red39g.sh"
seed_modified_unit "$DEST39"
ASK39=('Proceed? [y/N]' y "$Q39" n)
out39=$(run_ctl39 --purge-state); rc39=$?
check "RED39g a file changed since install: exit status" "$rc39" "2"
check "RED39g the run says it refused to purge" "$(_has39 "$out39" "refusing --purge-state")" "1"
check "RED39g no keep/restore question" "$(_has39 "$out39" '[k]eep')" "0"
check "RED39g the search tool question still comes" "$(_has39 "$out39" "$Q39")" "1"
check "RED39g the changed file is left alone" "$(cat "$DEST39")" "$(printf '#!/bin/sh\necho operator-edited-after-install')"

_red39_seed red39h
printf 'edited by the user\n' > "$CASE_QMD_FORK_DIR/tracked.txt"
ASK39=('Proceed? [y/N]' y)
out39=$(run_ctl39 --purge-state); rc39=$?
check "RED39h changed checkout: exit status" "$rc39" "0"
check "RED39h changed checkout: never asked" "$(_has39 "$out39" "$Q39")" "0"
check "RED39h changed checkout: stays with its symlink" "$(_red38_there)$(_link39)" "yesyes"
check "RED39h changed checkout: keeps its reason line" "$(_has39 "$out39" "kept: $CASE_QMD_FORK_DIR (user-modified: uncommitted changes)")" "1"
check "RED39h changed checkout: no advice to delete it" "$(_has39 "$out39" 'delete this folder')" "0"
unset out39 rc39 cmd39 ASK39 CMD39 LINK39 DEST39 _c _l _o _red38_args

echo "==== RED40: an index inside the checkout keeps it; a symlink to a checkout already gone is removed ===="
_args40=(--purge-state --skip-tasks --skip-plugins --skip-hooks)
_index40() { mkdir -p "$(dirname "$1")"; printf 'the user index %s\n' "$2" > "$1"; cp "$1" "$SUITE_TMP/index40-$2"; }
_kept40() {
  local f="$2" o="$3"
  check "RED40 $1: exit status" "$4" "0"
  check "RED40 $1: the checkout stays" "$(_red38_there)" "yes"
  check "RED40 $1: the index is byte-identical" "$(cmp -s "$f" "$SUITE_TMP/index40-$1" && echo same || echo differs)" "same"
  check "RED40 $1: the reason is printed" "$(_has39 "$o" "kept: $CASE_QMD_FORK_DIR (a search index lies inside it)")" "1"
  check "RED40 $1: nothing is asked" "$(_red38_asked "$o")" "0"
  check "RED40 $1: no advice to delete it" "$(_has39 "$o" 'delete this folder')" "0"
}
for _c in "modules:node_modules/x/index.sqlite" "dist:dist/index.sqlite"; do
  _l="${_c%%:*}"
  _red38_seed "red40-$_l"
  _index40 "$CASE_QMD_FORK_DIR/${_c#*:}" "$_l"
  out40=$(run_uninstall_ask y "${_args40[@]}"); rc40=$?
  _kept40 "$_l" "$CASE_QMD_FORK_DIR/${_c#*:}" "$out40" "$rc40"
done

_red38_seed red40-env
_index40 "$CASE_QMD_FORK_DIR/dist/my.db" env
out40=$(INDEX_PATH="$CASE_QMD_FORK_DIR/dist/my.db" run_uninstall_ask y "${_args40[@]}"); rc40=$?
_kept40 env "$CASE_QMD_FORK_DIR/dist/my.db" "$out40" "$rc40"

_red38_seed red40-link
_index40 "$CASE_QMD_FORK_DIR/dist/my.db" link
ln -s "$CASE_QMD_FORK_DIR/dist" "$CASE_DIR/by-another-name"
out40=$(INDEX_PATH="$CASE_DIR/by-another-name/my.db" run_uninstall_ask y "${_args40[@]}"); rc40=$?
_kept40 link "$CASE_QMD_FORK_DIR/dist/my.db" "$out40" "$rc40"

_red38_seed red40-unreadable
_index40 "$CASE_QMD_FORK_DIR/dist/locked/data" unreadable
chmod 000 "$CASE_QMD_FORK_DIR/dist/locked"
out40=$(run_uninstall_ask y "${_args40[@]}"); rc40=$?
chmod 755 "$CASE_QMD_FORK_DIR/dist/locked" 2>/dev/null
_kept40 unreadable "$CASE_QMD_FORK_DIR/dist/locked/data" "$out40" "$rc40"

_red38_seed red40-dry
_index40 "$CASE_QMD_FORK_DIR/dist/index.sqlite" dry
out40=$(run_uninstall --dry-run "${_args40[@]}"); rc40=$?
_kept40 dry "$CASE_QMD_FORK_DIR/dist/index.sqlite" "$out40" "$rc40"
check "RED40 dry: does not say it would ask" "$(_has39 "$out40" 'DRY: would ask')" "0"

_red38_seed red40-record
_index40 "$CASE_QMD_FORK_DIR/dist/index.sqlite" record
out40=$(run_uninstall --yes "${_args40[@]}"); rc40=$?
_kept40 record "$CASE_QMD_FORK_DIR/dist/index.sqlite" "$out40" "$rc40"
check "RED40 record: the report counts it under its reason" "$(_has39 "$out40" 'index-inside 1')" "1"

_red38_seed red40-outside
_index40 "$CASE_DIR/.cache/qmd/index.sqlite" outside
mkdir -p "$CASE_QMD_FORK_DIR/dist"; printf 'build\n' > "$CASE_QMD_FORK_DIR/dist/cli.js"
out40=$(INDEX_PATH="$CASE_DIR/.cache/qmd/index.sqlite" run_uninstall_ask y "${_args40[@]}"); rc40=$?
check "RED40 outside: exit status" "$rc40" "0"
check "RED40 outside: still asked" "$(_red38_asked "$out40")" "1"
check "RED40 outside: a y removes the checkout" "$(_red38_there)" "no"
check "RED40 outside: the index is byte-identical" "$(cmp -s "$CASE_DIR/.cache/qmd/index.sqlite" "$SUITE_TMP/index40-outside" && echo same || echo differs)" "same"

_red39_seed red40-gone
mv "$CASE_QMD_FORK_DIR" "$CASE_DIR/deleted-by-hand"
out40=$(run_uninstall --yes "${_args40[@]}"); rc40=$?
check "RED40 gone: exit status" "$rc40" "0"
check "RED40 gone: the dead symlink is removed" "$(_link39)" "no"
check "RED40 gone: and said so" "$(_has39 "$out40" "removed: $LINK39 (qmd global symlink)")" "1"
unset out40 rc40 _c _l _args40 LINK39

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
    prov_begin --writer install.sh -- "again-41" >/dev/null
    qmd_install >/dev/null
    prov_end ok >/dev/null
  )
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
unset out41 rc41 _rec _args41 LINK41

uninstall_prov_finish
